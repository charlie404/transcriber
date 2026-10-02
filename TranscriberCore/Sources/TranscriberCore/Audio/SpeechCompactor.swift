import AVFoundation
import Foundation
import FluidAudio

/// Correspondance entre le temps de l'audio compacté et celui du fichier d'origine.
public struct SpeechTimeline: Sendable, Hashable, Codable {

    public struct Span: Sendable, Hashable, Codable {
        public let compactStart: Double
        public let originalStart: Double
        public let duration: Double

        public init(compactStart: Double, originalStart: Double, duration: Double) {
            self.compactStart = compactStart
            self.originalStart = originalStart
            self.duration = duration
        }
    }

    public let spans: [Span]
    /// Durée de parole conservée, rapportée à la durée totale.
    public let keptRatio: Double

    public init(spans: [Span], keptRatio: Double) {
        self.spans = spans
        self.keptRatio = keptRatio
    }

    /// Convertit un instant de l'audio compacté vers l'instant correspondant de l'original.
    ///
    /// Les intervalles sont contigus dans le temps compacté : un instant tombant exactement
    /// sur une frontière appartient à l'intervalle qui commence, sauf pour une borne de fin
    /// (`preferringEnd`), qui doit rester rattachée au passage qui se termine.
    public func originalTime(for compactTime: Double, preferringEnd: Bool = false) -> Double {
        guard let first = spans.first, let last = spans.last else { return compactTime }
        if compactTime <= first.compactStart { return first.originalStart }

        var low = 0
        var high = spans.count - 1
        var index = 0
        while low <= high {
            let middle = (low + high) / 2
            let start = spans[middle].compactStart
            let matches = preferringEnd ? start < compactTime : start <= compactTime
            if matches {
                index = middle
                low = middle + 1
            } else {
                high = middle - 1
            }
        }

        let span = spans[index]
        let offset = min(max(0, compactTime - span.compactStart), span.duration)
        // Au-delà du dernier intervalle, on ne dépasse jamais la fin de la parole connue.
        if index == spans.count - 1, compactTime > last.compactStart + last.duration {
            return last.originalStart + last.duration
        }
        return span.originalStart + offset
    }

    public func remap(_ words: [TranscribedWord]) -> [TranscribedWord] {
        words.map { word in
            var word = word
            let start = originalTime(for: word.start)
            let end = originalTime(for: word.end, preferringEnd: true)
            word.start = start
            word.end = max(start, end)
            return word
        }
    }
}

/// PRE-02 · Détection d'activité vocale : les silences sont retirés avant la transcription,
/// ce qui réduit le temps de traitement et, avec un décodeur génératif, les hallucinations.
/// Les horodatages sont ensuite replacés sur la timeline d'origine.
///
/// Tout se fait en flux. Le fichier était chargé entier, puis recopié en tranches par le
/// détecteur : deux copies de l'audio à la fois, soit 2,15 Go d'empreinte pour trois heures
/// contre 1,24 Go sans l'option, et 3,77 Go pour six heures. La détection lit désormais le
/// fichier par blocs, et l'écriture relit la source plage par plage.
public enum SpeechCompactor {

    /// Écrit un WAV ne contenant que la parole et renvoie la table de correspondance.
    /// Retourne nil si l'audio est essentiellement de la parole : compacter n'apporterait rien.
    public static func compact(
        audioURL: URL,
        destination: URL,
        minimumGain: Double = 0.1,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> SpeechTimeline? {
        let reader = try MonoBlockReader(url: audioURL)
        guard reader.length > 0 else { return nil }
        let sampleRate = reader.sampleRate
        let totalDuration = Double(reader.length) / sampleRate

        let manager: VadManager
        do {
            // Lot C3 : le détecteur est lu là où le catalogue l'installe, sans passer par le
            // téléchargeur de FluidAudio.
            manager = try await ModelCatalog.makeVoiceActivityManager()
        } catch let error as TranscriberError {
            throw error
        } catch {
            throw TranscriberError.modelUnavailable(
                String(
                    format: NSLocalizedString(
                        "model.vad.unavailable", bundle: .module, value: "Speech detector (%@)",
                        comment: ""), error.localizedDescription))
        }

        // Mêmes tranches, dans le même ordre et avec le même état que le traitement d'un
        // tableau entier par le détecteur : les probabilités, donc les passages retenus, sont
        // identiques à ceux d'autrefois.
        let results = try await probabilities(
            reader: reader, manager: manager, progress: progress)

        // Les tronçons restent sous la fenêtre du modèle de transcription.
        let segments = await manager.segmentSpeech(
            from: results, totalSamples: reader.length, config: .default)
        guard !segments.isEmpty else { return nil }

        let speechDuration = segments.reduce(0) { $0 + $1.duration }
        let ratio = totalDuration > 0 ? speechDuration / totalDuration : 1
        // Compacter ne vaut la peine que si l'on retire une part significative de silence.
        guard ratio < 1 - minimumGain else { return nil }

        let ranges = segments.map { segment in
            (
                start: max(0, Int(segment.startTime * sampleRate)),
                end: min(reader.length, Int(segment.endTime * sampleRate))
            )
        }
        let spans = try writeSpeech(ranges, from: reader, to: destination)
        guard !spans.isEmpty else { return nil }
        return SpeechTimeline(spans: spans, keptRatio: ratio)
    }

    /// Probabilité de parole de chaque tranche du détecteur, lue bloc par bloc.
    private static func probabilities(
        reader: MonoBlockReader, manager: VadManager,
        progress: (@Sendable (Double) -> Void)?
    ) async throws -> [VadResult] {
        let chunk = VadManager.chunkSize
        // La découpe en segments ne lit que la probabilité : un même état vide, partagé,
        // évite de garder 1,3 Ko d'état par tranche, 55 Mo pour trois heures.
        let placeholder = VadState.initial()
        var state = await manager.makeStreamState()
        var results: [VadResult] = []
        results.reserveCapacity(reader.length / chunk + 1)
        var pending: [Float] = []
        pending.reserveCapacity(chunk * 2)
        var position = 0

        func feed(_ piece: [Float]) async throws {
            let result = try await manager.processStreamingChunk(piece, state: state)
            state = result.state
            results.append(
                VadResult(
                    probability: result.probability, isVoiceActive: result.probability >= 0.5,
                    processingTime: 0, outputState: placeholder))
        }

        while position < reader.length {
            try Task.checkCancellation()
            let block = try reader.read(from: position, count: chunk * 64)
            guard !block.isEmpty else { break }
            position += block.count
            pending.append(contentsOf: block)
            var offset = 0
            while pending.count - offset >= chunk {
                try await feed(Array(pending[offset..<(offset + chunk)]))
                offset += chunk
            }
            pending.removeFirst(offset)
            progress?(Double(position) / Double(reader.length))
        }
        // La dernière tranche, plus courte, est complétée par le détecteur comme autrefois.
        if !pending.isEmpty { try await feed(pending) }
        return results
    }

    /// Écrit les passages de parole bout à bout, en relisant la source plage par plage.
    static func writeSpeech(
        _ ranges: [(start: Int, end: Int)], from reader: MonoBlockReader, to destination: URL
    ) throws -> [SpeechTimeline.Span] {
        let sampleRate = reader.sampleRate
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        try? FileManager.default.removeItem(at: destination)
        let file = try AVAudioFile(
            forWriting: destination, settings: settings, commonFormat: .pcmFormatFloat32,
            interleaved: false)
        guard
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1,
                interleaved: false)
        else {
            throw TranscriberError.audioDecodingFailed(
                NSLocalizedString(
                    "audio.invalidOutputFormat", bundle: .module, value: "Invalid output format",
                    comment: ""))
        }

        var spans: [SpeechTimeline.Span] = []
        var compactCursor: Double = 0
        let blockSize = 1 << 18
        for range in ranges where range.end > range.start {
            var position = range.start
            while position < range.end {
                let samples = try reader.read(from: position, count: min(blockSize, range.end - position))
                guard !samples.isEmpty,
                    let buffer = AVAudioPCMBuffer(
                        pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
                else { break }
                buffer.frameLength = AVAudioFrameCount(samples.count)
                samples.withUnsafeBufferPointer { source in
                    buffer.floatChannelData?[0].update(from: source.baseAddress!, count: samples.count)
                }
                try file.write(from: buffer)
                position += samples.count
            }
            let count = range.end - range.start
            let duration = Double(count) / sampleRate
            spans.append(
                SpeechTimeline.Span(
                    compactStart: compactCursor, originalStart: Double(range.start) / sampleRate,
                    duration: duration))
            compactCursor += duration
        }
        return spans
    }
}

/// Lecture par blocs d'un fichier normalisé, ses voies mélangées comme le fait
/// `AudioNormalizer.loadSamples`, sans jamais tenir le fichier entier en mémoire.
final class MonoBlockReader {
    let url: URL
    let length: Int
    let sampleRate: Double
    private let file: AVAudioFile
    private let channels: Int

    init(url: URL) throws {
        self.url = url
        file = try AVAudioFile(forReading: url)
        length = Int(file.length)
        sampleRate = file.processingFormat.sampleRate
        channels = Int(file.processingFormat.channelCount)
    }

    /// Lit au plus `count` trames à partir de `start`, voies mélangées.
    func read(from start: Int, count: Int) throws -> [Float] {
        let available = min(count, length - start)
        guard available > 0,
            let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(available))
        else { return [] }
        file.framePosition = AVAudioFramePosition(start)
        try file.read(into: buffer, frameCount: AVAudioFrameCount(available))
        let frames = Int(buffer.frameLength)
        guard frames > 0, let data = buffer.floatChannelData else { return [] }
        var mixed = Array(UnsafeBufferPointer(start: data[0], count: frames))
        guard channels > 1 else { return mixed }
        // Même ordre d'opérations que le chargement complet : somme des voies, puis échelle.
        for channel in 1..<channels {
            let source = data[channel]
            for index in 0..<frames { mixed[index] += source[index] }
        }
        let scale = 1 / Float(channels)
        for index in 0..<frames { mixed[index] *= scale }
        return mixed
    }
}
