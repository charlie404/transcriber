import AVFoundation
import Accelerate
import CryptoKit
import Foundation

/// Résultat de la normalisation : un WAV PCM 16 bits, mono, 16 kHz, dans l'espace de travail.
public struct NormalizedAudio: Sendable, Hashable {
    public let url: URL
    public let duration: Double
    public let sampleCount: Int
    public let waveformURL: URL?
}

/// Étape 1 et 2 du pipeline : démultiplexage, extraction de la piste audio et conversion (PRE-01).
public enum AudioNormalizer {

    public static let targetSampleRate: Double = 16000
    /// Nombre de crêtes calculées pour la timeline.
    public static let waveformBuckets = 4000

    /// Convertit n'importe quelle source acceptée en WAV 16 kHz mono, en flux, sans tout charger.
    public static func normalize(
        source: URL,
        info: MediaInfo,
        trackIndex: Int = 0,
        destination: URL,
        preserveChannels: Bool = false,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> NormalizedAudio {
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        let channels = preserveChannels ? max(1, info.audioTracks.first?.channelCount ?? 1) : 1

        if info.needsFFmpeg {
            try await FFmpegTool.decodeToWav(
                source: source, destination: destination, trackIndex: trackIndex,
                channels: channels)
            progress?(1.0)
            return try finalize(destination: destination)
        }

        do {
            try await convertWithAVFoundation(
                source: source, trackIndex: trackIndex, destination: destination,
                expectedDuration: info.duration, channels: channels, progress: progress)
            // Garde-fou : un décodage tronqué est plus dangereux qu'une erreur franche,
            // car il produirait une transcription silencieusement incomplète.
            if info.duration > 1 {
                let produced = (try? AVAudioFile(forReading: destination)).map {
                    Double($0.length) / $0.fileFormat.sampleRate
                } ?? 0
                if produced < info.duration * 0.9 {
                    throw TranscriberError.audioDecodingFailed(
                        String(
                            format: NSLocalizedString(
                                "audio.incompleteExtraction", bundle: .module,
                                value: "Incomplete extraction (%.1f s out of %.1f s expected)",
                                comment: ""),
                            produced, info.duration))
                }
            }
        } catch {
            guard FFmpegTool.isAvailable else { throw error }
            try await FFmpegTool.decodeToWav(
                source: source, destination: destination, trackIndex: trackIndex,
                channels: channels)
        }
        progress?(1.0)
        return try finalize(destination: destination)
    }

    private static func finalize(destination: URL) throws -> NormalizedAudio {
        let file = try AVAudioFile(forReading: destination)
        let frames = Int(file.length)
        let duration = Double(frames) / file.fileFormat.sampleRate
        let waveURL = destination.deletingPathExtension().appendingPathExtension("peaks")
        if let peaks = try? computeWaveform(fileURL: destination, buckets: waveformBuckets) {
            try? VectorCodec.encode(peaks).write(to: waveURL)
            return NormalizedAudio(
                url: destination, duration: duration, sampleCount: frames, waveformURL: waveURL)
        }
        return NormalizedAudio(
            url: destination, duration: duration, sampleCount: frames, waveformURL: nil)
    }

    // MARK: - AVFoundation

    private static func convertWithAVFoundation(
        source: URL,
        trackIndex: Int,
        destination: URL,
        expectedDuration: Double,
        channels: Int = 1,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        let asset = AVURLAsset(url: source)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard trackIndex < tracks.count else { throw TranscriberError.noAudioTrack(source) }
        let track = tracks[trackIndex]

        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: targetSampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: settings)
        guard reader.canAdd(output) else {
            throw TranscriberError.audioDecodingFailed(
                NSLocalizedString(
                    "audio.unreadableTrack", bundle: .module, value: "Unreadable audio track",
                    comment: ""))
        }
        reader.add(output)

        guard
            let readFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: targetSampleRate,
                channels: AVAudioChannelCount(channels), interleaved: true)
        else {
            throw TranscriberError.audioDecodingFailed(
                NSLocalizedString(
                    "audio.invalidOutputFormat", bundle: .module, value: "Invalid output format",
                    comment: ""))
        }

        let fileSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: targetSampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        try? FileManager.default.removeItem(at: destination)
        let file = try AVAudioFile(
            forWriting: destination, settings: fileSettings, commonFormat: .pcmFormatFloat32,
            interleaved: true)

        guard reader.startReading() else {
            throw TranscriberError.audioDecodingFailed(
                reader.error?.localizedDescription
                    ?? NSLocalizedString(
                        "audio.readFailed", bundle: .module, value: "Could not start reading",
                        comment: ""))
        }

        let totalFrames = expectedDuration > 0 ? expectedDuration * targetSampleRate : 0
        var written: Double = 0

        // Les échantillons sont recopiés dans un tampon local : le bloc rendu par le lecteur
        // n'est pas garanti contigu, et il appartient au lecteur tant qu'il l'utilise.
        var scratch = [Float]()

        while let sampleBuffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let length = CMBlockBufferGetDataLength(blockBuffer)
            let frameCount = length / (MemoryLayout<Float>.size * channels)
            guard frameCount > 0 else { continue }

            let valueCount = frameCount * channels
            if scratch.count < valueCount {
                scratch = [Float](repeating: 0, count: valueCount)
            }
            let status = scratch.withUnsafeMutableBytes { raw -> OSStatus in
                CMBlockBufferCopyDataBytes(
                    blockBuffer, atOffset: 0, dataLength: length,
                    destination: raw.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { continue }

            guard
                let buffer = AVAudioPCMBuffer(
                    pcmFormat: readFormat, frameCapacity: AVAudioFrameCount(frameCount))
            else { continue }
            buffer.frameLength = AVAudioFrameCount(frameCount)
            scratch.withUnsafeBufferPointer { source in
                // Format entrelacé : le canal 0 pointe sur l'ensemble des valeurs.
                buffer.floatChannelData?[0].update(from: source.baseAddress!, count: valueCount)
            }
            try file.write(from: buffer)
            written += Double(frameCount)
            if totalFrames > 0 { progress?(min(0.99, written / totalFrames)) }
        }

        if reader.status == .failed {
            throw TranscriberError.audioDecodingFailed(
                reader.error?.localizedDescription
                    ?? NSLocalizedString(
                        "audio.readInterrupted", bundle: .module, value: "Read interrupted",
                        comment: ""))
        }
    }

    /// Écrit un canal isolé d'un fichier multicanal (DIA-13). Le fichier normalisé garde
    /// tous ses canaux ; chaque voie peut ainsi être diarisée séparément.
    public static func extractChannel(
        _ channel: Int, from url: URL, to destination: URL
    ) throws -> URL {
        let file = try AVAudioFile(forReading: url)
        let channelCount = Int(file.fileFormat.channelCount)
        guard channel < channelCount else {
            throw TranscriberError.invalidOperation(
                String(
                    format: NSLocalizedString(
                        "audio.channelMissing", bundle: .module,
                        value: "Channel %d is missing from the file", comment: ""), channel + 1))
        }
        let rate = file.fileFormat.sampleRate
        guard
            let readFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: rate,
                channels: AVAudioChannelCount(channelCount), interleaved: false),
            let writeFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)
        else {
            throw TranscriberError.audioDecodingFailed(
                NSLocalizedString(
                    "audio.unreadableMultichannelFormat", bundle: .module,
                    value: "Unreadable multichannel format", comment: ""))
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        try? FileManager.default.removeItem(at: destination)
        let output = try AVAudioFile(
            forWriting: destination, settings: settings, commonFormat: .pcmFormatFloat32,
            interleaved: false)

        let chunk: AVAudioFrameCount = 1 << 18
        guard let readBuffer = AVAudioPCMBuffer(pcmFormat: readFormat, frameCapacity: chunk),
            let writeBuffer = AVAudioPCMBuffer(pcmFormat: writeFormat, frameCapacity: chunk)
        else {
            throw TranscriberError.audioDecodingFailed(
                NSLocalizedString(
                    "audio.bufferUnavailable", bundle: .module, value: "Buffer unavailable",
                    comment: ""))
        }

        while file.framePosition < file.length {
            try file.read(into: readBuffer)
            let frames = Int(readBuffer.frameLength)
            if frames == 0 { break }
            guard let source = readBuffer.floatChannelData?[channel],
                let target = writeBuffer.floatChannelData?[0]
            else { break }
            target.update(from: source, count: frames)
            writeBuffer.frameLength = AVAudioFrameCount(frames)
            try output.write(from: writeBuffer)
        }
        return destination
    }

    /// Nombre de canaux d'un fichier audio.
    public static func channelCount(of url: URL) -> Int {
        (try? AVAudioFile(forReading: url)).map { Int($0.fileFormat.channelCount) } ?? 1
    }

    // MARK: - Lecture des échantillons

    /// Charge le fichier normalisé en mémoire, voie par voie.
    ///
    /// Le fichier est multicanal dès que micro et système ont été gardés séparés : lire un
    /// tel fichier dans un tampon mono échoue en -50 sans rien produire.
    public static func loadChannels(_ url: URL) throws -> [[Float]] {
        let file = try AVAudioFile(forReading: url)
        let total = Int(file.length)
        guard total > 0 else { return [] }
        let format = file.processingFormat
        let channelCount = Int(format.channelCount)
        // Lecture par tranches : un tampon de la taille du fichier doublerait le pic mémoire
        // le temps de la recopie, soit 230 Mo par heure et par voie.
        guard
            let buffer = AVAudioPCMBuffer(
                pcmFormat: format, frameCapacity: AVAudioFrameCount(min(total, 1 << 20)))
        else {
            throw TranscriberError.audioDecodingFailed(url.lastPathComponent)
        }

        var voices = [[Float]](repeating: [], count: channelCount)
        for index in voices.indices { voices[index].reserveCapacity(total) }
        while file.framePosition < file.length {
            try file.read(into: buffer)
            let frames = Int(buffer.frameLength)
            if frames == 0 { break }
            guard let data = buffer.floatChannelData else { break }
            for index in 0..<channelCount {
                voices[index].append(
                    contentsOf: UnsafeBufferPointer(start: data[index], count: frames))
            }
        }
        return voices
    }

    /// Charge le fichier normalisé en mémoire sous forme de flottants 16 kHz. Les voies d'un
    /// fichier multicanal sont mélangées : l'appelant veut le signal, pas une source.
    public static func loadSamples(_ url: URL) throws -> [Float] {
        let channels = try loadChannels(url)
        guard var mixed = channels.first else { return [] }
        guard channels.count > 1 else { return mixed }
        for channel in channels.dropFirst() {
            for index in mixed.indices { mixed[index] += channel[index] }
        }
        let scale = 1 / Float(channels.count)
        for index in mixed.indices { mixed[index] *= scale }
        return mixed
    }

    /// Charge une portion du fichier normalisé (enrôlement d'une voix, écoute d'un extrait).
    ///
    /// Le fichier peut être multicanal quand les sources ont été gardées séparées : les
    /// canaux sont alors mélangés, car l'appelant veut entendre le passage, pas une voie.
    public static func loadSamples(_ url: URL, from start: Double, to end: Double) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let rate = file.fileFormat.sampleRate
        let channels = max(1, Int(file.fileFormat.channelCount))
        let startFrame = AVAudioFramePosition(max(0, start) * rate)
        let endFrame = min(file.length, AVAudioFramePosition(max(start, end) * rate))
        let count = AVAudioFrameCount(max(0, endFrame - startFrame))
        guard count > 0 else { return [] }
        guard
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: rate,
                channels: AVAudioChannelCount(channels), interleaved: false),
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)
        else { return [] }
        file.framePosition = startFrame
        try file.read(into: buffer, frameCount: count)
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return [] }

        let frames = Int(buffer.frameLength)
        if channels == 1 {
            return Array(UnsafeBufferPointer(start: data[0], count: frames))
        }
        var mixed = [Float](repeating: 0, count: frames)
        for channel in 0..<channels {
            let source = data[channel]
            for index in 0..<frames { mixed[index] += source[index] }
        }
        let scale = 1 / Float(channels)
        for index in 0..<frames { mixed[index] *= scale }
        return mixed
    }

    // MARK: - Forme d'onde

    /// Crêtes normalisées pour la timeline, calculées en flux.
    public static func computeWaveform(fileURL: URL, buckets: Int) throws -> [Float] {
        let file = try AVAudioFile(forReading: fileURL)
        let total = Int(file.length)
        guard total > 0, buckets > 0 else { return [] }
        let bucketSize = max(1, total / buckets)
        // Le format réel du fichier, et non un mono imposé : un fichier à sources séparées
        // ferait échouer la lecture, et la timeline resterait sans forme d'onde.
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        guard
            let buffer = AVAudioPCMBuffer(
                pcmFormat: format, frameCapacity: AVAudioFrameCount(min(total, 1 << 20)))
        else { return [] }

        var peaks: [Float] = []
        peaks.reserveCapacity(buckets + 1)
        var carry: Float = 0
        var carryCount = 0

        while file.framePosition < file.length {
            try file.read(into: buffer)
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            guard let data = buffer.floatChannelData else { break }
            var index = 0
            while index < n {
                let take = min(bucketSize - carryCount, n - index)
                // La crête d'un seau est celle de la voie la plus forte : une voix ne doit
                // pas disparaître de la timeline parce qu'elle est seule sur son canal.
                for channel in 0..<channels {
                    var localMax: Float = 0
                    vDSP_maxmgv(data[channel] + index, 1, &localMax, vDSP_Length(take))
                    carry = max(carry, localMax)
                }
                carryCount += take
                index += take
                if carryCount >= bucketSize {
                    peaks.append(carry)
                    carry = 0
                    carryCount = 0
                }
            }
        }
        if carryCount > 0 { peaks.append(carry) }
        let maximum = peaks.max() ?? 1
        if maximum > 0 { peaks = peaks.map { $0 / maximum } }
        return peaks
    }

    public static func loadWaveform(at url: URL) -> [Float] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return VectorCodec.decode(data) ?? []
    }

    // MARK: - Empreinte de fichier

    /// Empreinte rapide : taille + SHA-256 des 4 premiers Mo. Suffisant pour repérer un doublon.
    public static func quickChecksum(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 4 * 1024 * 1024) ?? Data()
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? Int) ?? 0
        var hasher = SHA256()
        hasher.update(data: data)
        withUnsafeBytes(of: Int64(size)) { hasher.update(bufferPointer: $0) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
