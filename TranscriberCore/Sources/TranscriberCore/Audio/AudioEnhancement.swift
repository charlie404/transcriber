import AVFoundation
import Accelerate
import Foundation

/// Prétraitement optionnel du signal : mise à niveau du volume (PRE-03) et réduction de
/// bruit (PRE-04). Les deux opèrent hors ligne, sur le fichier normalisé.
public enum AudioEnhancement {

    public struct Options: Sendable, Hashable, Codable {
        public var normalizeLoudness: Bool
        public var reduceNoise: Bool
        /// Niveau visé en dBFS pour la normalisation.
        public var targetLevelDb: Double
        /// Agressivité de la soustraction spectrale : au-delà de 2, la voix se dégrade.
        public var noiseReductionStrength: Double

        public static let `default` = Options()

        public init(
            normalizeLoudness: Bool = false, reduceNoise: Bool = false,
            targetLevelDb: Double = -16, noiseReductionStrength: Double = 1.4
        ) {
            self.normalizeLoudness = normalizeLoudness
            self.reduceNoise = reduceNoise
            self.targetLevelDb = targetLevelDb
            self.noiseReductionStrength = noiseReductionStrength
        }

        public var isIdentity: Bool { !normalizeLoudness && !reduceNoise }
    }

    /// Applique le traitement demandé et écrit le résultat. Retourne nil si rien à faire.
    ///
    /// Le nombre de voies du fichier est conservé : le réduire à une seule ferait retomber
    /// la diarisation par canal sur un traitement global et perdrait les libellés de source.
    ///
    /// Le fichier est traité en flux, bloc par bloc. Chargé entier, il coexistait avec une
    /// copie traitée par voie : 1,40 Go pour trois heures en mono, 2,79 Go en deux voies,
    /// dans le même processus que l'interface et que les modèles.
    public static func process(audioURL: URL, destination: URL, options: Options) throws -> URL? {
        guard !options.isIdentity else { return nil }
        let reader = try ChannelBlockReader(url: audioURL)
        guard reader.length > 0 else { return nil }

        let manager = FileManager.default
        try? manager.removeItem(at: destination)
        if options.reduceNoise {
            // Débruité seul, le résultat va droit à destination ; suivi d'une mise à niveau,
            // il passe par un fichier intermédiaire, le gain dépendant du signal débruité.
            let target =
                options.normalizeLoudness
                ? destination.deletingLastPathComponent()
                    .appendingPathComponent(".debruitage-\(UUID().uuidString).wav")
                : destination
            defer { if target != destination { try? manager.removeItem(at: target) } }
            try denoise(
                reader, to: target, strength: Float(options.noiseReductionStrength))
            if options.normalizeLoudness {
                try normalize(
                    ChannelBlockReader(url: target), to: destination,
                    targetDb: Float(options.targetLevelDb))
            }
        } else {
            try normalize(reader, to: destination, targetDb: Float(options.targetLevelDb))
        }
        return destination
    }

    // MARK: - PRE-03 · Mise à niveau

    /// Aligne le niveau efficace du signal sur la cible, sans jamais saturer.
    public static func normalize(_ samples: [Float], targetDb: Float = -16) -> [Float] {
        guard !samples.isEmpty else { return samples }
        var meanSquare: Float = 0
        vDSP_measqv(samples, 1, &meanSquare, vDSP_Length(samples.count))
        let rms = meanSquare.squareRoot()
        guard rms > 0.000_01 else { return samples }

        let currentDb = 20 * log10(rms)
        var gain = pow(10, (targetDb - currentDb) / 20)

        // Le gain ne doit pas pousser la crête au-delà de -1 dBFS.
        var peak: Float = 0
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(samples.count))
        if peak > 0 {
            let maximumGain = 0.891 / peak  // -1 dBFS
            gain = min(gain, maximumGain)
        }
        guard abs(gain - 1) > 0.01 else { return samples }

        var output = [Float](repeating: 0, count: samples.count)
        vDSP_vsmul(samples, 1, &gain, &output, 1, vDSP_Length(samples.count))
        return output
    }

    /// Mise à niveau d'un fichier multicanal. Le gain est calculé sur l'ensemble des voies
    /// puis appliqué à toutes : le calculer voie par voie égaliserait le micro et l'audio
    /// système, et effacerait l'écart de niveau qui distingue les deux sources.
    public static func normalize(channels: [[Float]], targetDb: Float = -16) -> [[Float]] {
        guard channels.count > 1 else { return channels.map { normalize($0, targetDb: targetDb) } }

        var totalSquares: Float = 0
        var totalCount = 0
        var peak: Float = 0
        for channel in channels where !channel.isEmpty {
            var meanSquare: Float = 0
            vDSP_measqv(channel, 1, &meanSquare, vDSP_Length(channel.count))
            totalSquares += meanSquare * Float(channel.count)
            totalCount += channel.count
            var channelPeak: Float = 0
            vDSP_maxmgv(channel, 1, &channelPeak, vDSP_Length(channel.count))
            peak = max(peak, channelPeak)
        }
        guard totalCount > 0 else { return channels }
        let rms = (totalSquares / Float(totalCount)).squareRoot()
        guard let gain = gain(rms: rms, peak: peak, targetDb: targetDb) else { return channels }

        return channels.map { channel in
            var output = [Float](repeating: 0, count: channel.count)
            var factor = gain
            vDSP_vsmul(channel, 1, &factor, &output, 1, vDSP_Length(channel.count))
            return output
        }
    }

    /// Gain qui amène le niveau efficace à la cible sans dépasser -1 dBFS en crête, nil
    /// quand il n'y a rien à changer.
    static func gain(rms: Float, peak: Float, targetDb: Float) -> Float? {
        guard rms > 0.000_01 else { return nil }
        var gain = pow(10, (targetDb - 20 * log10(rms)) / 20)
        if peak > 0 { gain = min(gain, 0.891 / peak) }  // -1 dBFS
        guard abs(gain - 1) > 0.01 else { return nil }
        return gain
    }

    /// Mise à niveau en deux passes sur le fichier : mesure du niveau et de la crête de
    /// toutes les voies, puis application du même gain à chacune.
    static func normalize(_ reader: ChannelBlockReader, to destination: URL, targetDb: Float)
        throws
    {
        let block = 1 << 18
        var squares: Double = 0
        var peak: Float = 0
        var position = 0
        while position < reader.length {
            let channels = try reader.read(from: position, count: block)
            guard let count = channels.first?.count, count > 0 else { break }
            for channel in channels {
                var meanSquare: Float = 0
                vDSP_measqv(channel, 1, &meanSquare, vDSP_Length(count))
                squares += Double(meanSquare) * Double(count)
                var channelPeak: Float = 0
                vDSP_maxmgv(channel, 1, &channelPeak, vDSP_Length(count))
                peak = max(peak, channelPeak)
            }
            position += count
        }
        let total = Double(reader.length * reader.channelCount)
        let rms = total > 0 ? Float((squares / total).squareRoot()) : 0
        let factor = gain(rms: rms, peak: peak, targetDb: targetDb)

        let writer = try ChannelBlockWriter(url: destination, channelCount: reader.channelCount)
        position = 0
        while position < reader.length {
            var channels = try reader.read(from: position, count: block)
            guard let count = channels.first?.count, count > 0 else { break }
            if var factor {
                for index in channels.indices {
                    vDSP_vsmul(channels[index], 1, &factor, &channels[index], 1, vDSP_Length(count))
                }
            }
            try writer.write(channels)
            position += count
        }
    }

    /// Niveau efficace du fichier, en dBFS, pour l'afficher avant traitement.
    public static func loudness(of samples: [Float]) -> Float {
        guard !samples.isEmpty else { return -120 }
        var meanSquare: Float = 0
        vDSP_measqv(samples, 1, &meanSquare, vDSP_Length(samples.count))
        return 20 * log10(max(meanSquare.squareRoot(), 0.000_001))
    }

    // MARK: - PRE-04 · Réduction de bruit

    /// Soustraction spectrale : le spectre du bruit est estimé sur les trames les plus
    /// calmes, puis retiré de chaque trame, avec un plancher qui évite l'effet « métallique ».
    public static func spectralDenoise(
        _ samples: [Float], strength: Float = 1.4, frameSize: Int = 1024
    ) -> [Float] {
        guard let denoiser = SpectralDenoiser(
            length: samples.count, strength: strength, frameSize: frameSize)
        else { return samples }
        let span = denoiser.frameBlock
        func slice(_ frames: Range<Int>) -> [Float] {
            let range = denoiser.sampleRange(of: frames)
            return Array(samples[range])
        }
        for frames in denoiser.frameBlocks(of: span) { denoiser.measure(slice(frames), frames: frames) }
        denoiser.selectQuietFrames()
        for frames in denoiser.frameBlocks(of: span) where denoiser.needsProfile(frames) {
            denoiser.accumulateProfile(slice(frames), frames: frames)
        }
        denoiser.finishProfile()
        var output: [Float] = []
        output.reserveCapacity(samples.count)
        for frames in denoiser.frameBlocks(of: span) {
            output.append(contentsOf: denoiser.synthesize(slice(frames), frames: frames))
        }
        let remainder = denoiser.coveredLength..<samples.count
        output.append(contentsOf: denoiser.finish(remainder: Array(samples[remainder])))
        return output
    }

    /// Réduction de bruit en flux sur un fichier, voie par voie mais en un seul parcours :
    /// trois passes, chacune lisant le fichier par blocs.
    static func denoise(_ reader: ChannelBlockReader, to destination: URL, strength: Float) throws {
        let writer = try ChannelBlockWriter(url: destination, channelCount: reader.channelCount)
        var denoisers: [SpectralDenoiser] = []
        for _ in 0..<reader.channelCount {
            guard let denoiser = SpectralDenoiser(length: reader.length, strength: strength) else {
                // Trop court pour estimer un bruit : le signal passe tel quel.
                try copy(reader, to: writer)
                return
            }
            denoisers.append(denoiser)
        }
        let span = denoisers[0].frameBlock
        let blocks = denoisers[0].frameBlocks(of: span)

        for frames in blocks {
            let channels = try reader.read(range: denoisers[0].sampleRange(of: frames))
            for index in denoisers.indices { denoisers[index].measure(channels[index], frames: frames) }
        }
        for index in denoisers.indices { denoisers[index].selectQuietFrames() }
        for frames in blocks where denoisers.contains(where: { $0.needsProfile(frames) }) {
            let channels = try reader.read(range: denoisers[0].sampleRange(of: frames))
            for index in denoisers.indices where denoisers[index].needsProfile(frames) {
                denoisers[index].accumulateProfile(channels[index], frames: frames)
            }
        }
        for index in denoisers.indices { denoisers[index].finishProfile() }
        for frames in blocks {
            let channels = try reader.read(range: denoisers[0].sampleRange(of: frames))
            try writer.write(
                denoisers.indices.map { denoisers[$0].synthesize(channels[$0], frames: frames) })
        }
        let covered = denoisers[0].coveredLength
        let rest = try reader.read(range: covered..<reader.length)
        try writer.write(
            denoisers.indices.map {
                denoisers[$0].finish(remainder: rest.indices.contains($0) ? rest[$0] : [])
            })
    }

    private static func copy(_ reader: ChannelBlockReader, to writer: ChannelBlockWriter) throws {
        var position = 0
        while position < reader.length {
            let channels = try reader.read(from: position, count: 1 << 18)
            guard let count = channels.first?.count, count > 0 else { break }
            try writer.write(channels)
            position += count
        }
    }

    // MARK: - Écriture

    static func write(_ samples: [Float], to destination: URL) throws {
        try write([samples], to: destination)
    }

    static func write(_ channels: [[Float]], to destination: URL) throws {
        guard !channels.isEmpty else { return }
        try? FileManager.default.removeItem(at: destination)
        let writer = try ChannelBlockWriter(url: destination, channelCount: channels.count)
        let frames = channels[0].count
        let chunk = 1 << 18
        var offset = 0
        while offset < frames {
            let count = min(chunk, frames - offset)
            try writer.write(
                channels.map { $0.count >= offset + count ? Array($0[offset..<(offset + count)]) : [] })
            offset += count
        }
    }
}

/// Soustraction spectrale en trois passes, chacune nourrie par blocs de trames.
///
/// Le calcul est celui d'autrefois, trame pour trame : même fenêtre, mêmes transformées,
/// même recouvrement-addition et même normalisation par la somme des carrés de la fenêtre.
/// Seul le profil de bruit s'accumule désormais dans l'ordre des trames et en double
/// précision, au lieu de l'ordre de leur énergie : un écart de l'ordre du dix-millionième.
final class SpectralDenoiser {
    let frameSize: Int
    let hop: Int
    let halfSize: Int
    let strength: Float
    let length: Int
    let frameCount: Int
    /// Trames traitées par bloc : environ deux minutes d'audio à 16 kHz, quelques mégaoctets.
    let frameBlock = 4096

    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private var window: [Float]
    private var overlapSquares: [Float]
    private var windowed: [Float]
    private var real: [Float]
    private var imaginary: [Float]
    private var amplitudes: [Float]
    private var reconstructed: [Float]
    private var frameEnergy: [Float]
    private var quiet: [Bool] = []
    private var quietCount = 0
    private var profileSums: [Double]
    private var noiseProfile: [Float]
    /// Contribution de la trame précédente à la moitié de trame qui commence la suivante.
    private var tail: [Float]

    init?(length: Int, strength: Float, frameSize: Int = 1024) {
        let hop = frameSize / 2
        guard length > frameSize * 4 else { return nil }
        let log2n = vDSP_Length(log2(Float(frameSize)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
        self.frameSize = frameSize
        self.hop = hop
        self.halfSize = frameSize / 2
        self.strength = strength
        self.length = length
        self.frameCount = (length - frameSize) / hop + 1
        self.log2n = log2n
        self.setup = setup
        var window = [Float](repeating: 0, count: frameSize)
        vDSP_hann_window(&window, vDSP_Length(frameSize), Int32(vDSP_HANN_DENORM))
        self.window = window
        // La somme des carrés de la fenêtre ne dépend que de la position dans le saut : deux
        // trames se recouvrent partout, sauf sur la première et la dernière demi-trame.
        var squares = [Float](repeating: 0, count: hop)
        for index in 0..<hop {
            squares[index] = window[index + hop] * window[index + hop] + window[index] * window[index]
        }
        self.overlapSquares = squares
        self.windowed = [Float](repeating: 0, count: frameSize)
        self.real = [Float](repeating: 0, count: frameSize / 2)
        self.imaginary = [Float](repeating: 0, count: frameSize / 2)
        self.amplitudes = [Float](repeating: 0, count: frameSize / 2)
        self.reconstructed = [Float](repeating: 0, count: frameSize)
        self.frameEnergy = [Float](repeating: 0, count: (length - frameSize) / hop + 1)
        self.profileSums = [Double](repeating: 0, count: frameSize / 2)
        self.noiseProfile = [Float](repeating: 0, count: frameSize / 2)
        self.tail = [Float](repeating: 0, count: hop)
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
    }

    /// Blocs de trames successifs couvrant tout le signal.
    func frameBlocks(of size: Int) -> [Range<Int>] {
        stride(from: 0, to: frameCount, by: size).map { $0..<min($0 + size, frameCount) }
    }

    /// Échantillons dont ont besoin les trames d'un bloc.
    func sampleRange(of frames: Range<Int>) -> Range<Int> {
        let start = frames.lowerBound * hop
        let end = (frames.upperBound - 1) * hop + frameSize
        return start..<min(end, length)
    }

    /// Fin de la dernière trame complète : au-delà, le signal d'origine est gardé.
    var coveredLength: Int { min((frameCount - 1) * hop + frameSize, length) }

    /// Analyse une trame : remplit `amplitudes`, `real` et `imaginary`.
    private func analyse(_ block: [Float], offset: Int) {
        block.withUnsafeBufferPointer { input in
            vDSP_vmul(
                input.baseAddress! + offset, 1, window, 1, &windowed, 1, vDSP_Length(frameSize))
        }
        let setup = self.setup
        let log2n = self.log2n
        let halfSize = self.halfSize
        real.withUnsafeMutableBufferPointer { realPointer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                var split = DSPSplitComplex(
                    realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfSize) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(halfSize))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                amplitudes.withUnsafeMutableBufferPointer { output in
                    vDSP_zvabs(&split, 1, output.baseAddress!, 1, vDSP_Length(halfSize))
                }
            }
        }
    }

    /// Passe 1 : l'énergie de chaque trame, seule mesure à conserver pour tout le fichier.
    func measure(_ block: [Float], frames: Range<Int>) {
        for frame in frames {
            analyse(block, offset: (frame - frames.lowerBound) * hop)
            frameEnergy[frame] = amplitudes.reduce(0, +)
        }
    }

    /// Le bruit est estimé sur le décile le plus calme : ces trames ne contiennent
    /// pratiquement que le fond sonore.
    func selectQuietFrames() {
        quietCount = max(1, frameCount / 10)
        quiet = [Bool](repeating: false, count: frameCount)
        for frame in frameEnergy.enumerated().sorted(by: { $0.element < $1.element })
            .prefix(quietCount).map(\.offset)
        {
            quiet[frame] = true
        }
    }

    func needsProfile(_ frames: Range<Int>) -> Bool {
        frames.contains { quiet[$0] }
    }

    /// Passe 2 : spectre moyen des trames calmes.
    func accumulateProfile(_ block: [Float], frames: Range<Int>) {
        for frame in frames where quiet[frame] {
            analyse(block, offset: (frame - frames.lowerBound) * hop)
            for bin in 0..<halfSize { profileSums[bin] += Double(amplitudes[bin]) }
        }
    }

    func finishProfile() {
        let inverse = 1 / Double(quietCount)
        for bin in 0..<halfSize { noiseProfile[bin] = Float(profileSums[bin] * inverse) }
    }

    /// Passe 3 : soustraction puis synthèse par recouvrement-addition. Rend les échantillons
    /// devenus définitifs, contigus depuis le début du bloc.
    func synthesize(_ block: [Float], frames: Range<Int>) -> [Float] {
        var output: [Float] = []
        output.reserveCapacity(frames.count * hop)
        for frame in frames {
            analyse(block, offset: (frame - frames.lowerBound) * hop)
            for bin in 0..<halfSize {
                let original = amplitudes[bin]
                let cleaned = original - strength * noiseProfile[bin]
                // Plancher spectral : on garde une fraction du signal d'origine plutôt que
                // de le mettre à zéro, ce qui produirait des artefacts audibles.
                let kept = max(cleaned, 0.08 * original)
                let ratio = original > 0 ? kept / original : 0
                real[bin] *= ratio
                imaginary[bin] *= ratio
            }
            let setup = self.setup
            let log2n = self.log2n
            let halfSize = self.halfSize
            real.withUnsafeMutableBufferPointer { realPointer in
                imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                    var split = DSPSplitComplex(
                        realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
                    reconstructed.withUnsafeMutableBufferPointer { out in
                        out.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfSize) {
                            vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(halfSize))
                        }
                    }
                }
            }
            var scale = 1 / Float(frameSize)
            vDSP_vsmul(reconstructed, 1, &scale, &reconstructed, 1, vDSP_Length(frameSize))
            vDSP_vmul(reconstructed, 1, window, 1, &reconstructed, 1, vDSP_Length(frameSize))

            // La première moitié de trame reçoit ici sa dernière contribution.
            for index in 0..<hop {
                var value = tail[index] + reconstructed[index]
                let normalisation =
                    frame == 0 ? window[index] * window[index] : overlapSquares[index]
                if normalisation > 0.0001 { value /= normalisation }
                output.append(value)
                tail[index] = reconstructed[index + hop]
            }
        }
        return output
    }

    /// Dernière demi-trame, que seule la dernière trame couvre, puis le signal d'origine
    /// au-delà de la dernière trame complète.
    func finish(remainder: [Float]) -> [Float] {
        var output: [Float] = []
        output.reserveCapacity(hop + remainder.count)
        let end = coveredLength
        let lastHalfStart = (frameCount - 1) * hop + hop
        for index in 0..<max(0, end - lastHalfStart) {
            var value = tail[index]
            let position = index + hop
            let normalisation = window[position] * window[position]
            if normalisation > 0.0001 { value /= normalisation }
            output.append(value)
        }
        output.append(contentsOf: remainder)
        return output
    }
}

/// Lecture par blocs d'un fichier audio, voie par voie.
final class ChannelBlockReader {
    let length: Int
    let channelCount: Int
    private let file: AVAudioFile

    init(url: URL) throws {
        file = try AVAudioFile(forReading: url)
        length = Int(file.length)
        channelCount = max(1, Int(file.processingFormat.channelCount))
    }

    func read(range: Range<Int>) throws -> [[Float]] {
        try read(from: range.lowerBound, count: range.count)
    }

    /// Lit au plus `count` trames à partir de `start`, une liste d'échantillons par voie.
    func read(from start: Int, count: Int) throws -> [[Float]] {
        let available = min(count, length - start)
        guard available > 0,
            let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(available))
        else { return [] }
        file.framePosition = AVAudioFramePosition(start)
        try file.read(into: buffer, frameCount: AVAudioFrameCount(available))
        let frames = Int(buffer.frameLength)
        guard frames > 0, let data = buffer.floatChannelData else { return [] }
        return (0..<channelCount).map { Array(UnsafeBufferPointer(start: data[$0], count: frames)) }
    }
}

/// Écriture par blocs d'un WAV PCM 16 bits à 16 kHz, voie par voie.
final class ChannelBlockWriter {
    private let file: AVAudioFile
    private let format: AVAudioFormat
    private let channelCount: Int

    init(url: URL, channelCount: Int) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: AudioNormalizer.targetSampleRate,
            AVNumberOfChannelsKey: channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        try? FileManager.default.removeItem(at: url)
        file = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
            interleaved: false)
        guard
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: AudioNormalizer.targetSampleRate,
                channels: AVAudioChannelCount(channelCount), interleaved: false)
        else {
            throw TranscriberError.audioDecodingFailed(
                NSLocalizedString(
                    "audio.invalidFormat", bundle: .module, value: "Invalid format", comment: ""))
        }
        self.format = format
        self.channelCount = channelCount
    }

    /// Écrit un bloc : autant de trames sur chaque voie.
    func write(_ channels: [[Float]]) throws {
        guard let count = channels.first?.count, count > 0,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
        else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        for (index, samples) in channels.enumerated() where index < channelCount && samples.count >= count {
            samples.withUnsafeBufferPointer { source in
                buffer.floatChannelData?[index].update(from: source.baseAddress!, count: count)
            }
        }
        try file.write(from: buffer)
    }
}
