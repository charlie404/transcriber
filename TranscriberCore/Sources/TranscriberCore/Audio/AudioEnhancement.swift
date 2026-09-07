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
    public static func process(audioURL: URL, destination: URL, options: Options) throws -> URL? {
        guard !options.isIdentity else { return nil }
        var channels = try AudioNormalizer.loadChannels(audioURL)
        guard let frames = channels.first?.count, frames > 0 else { return nil }

        if options.reduceNoise {
            channels = channels.map {
                spectralDenoise($0, strength: Float(options.noiseReductionStrength))
            }
        }
        if options.normalizeLoudness {
            channels = normalize(channels: channels, targetDb: Float(options.targetLevelDb))
        }
        try write(channels, to: destination)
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
        guard rms > 0.000_01 else { return channels }

        var gain = pow(10, (targetDb - 20 * log10(rms)) / 20)
        if peak > 0 { gain = min(gain, 0.891 / peak) }  // -1 dBFS
        guard abs(gain - 1) > 0.01 else { return channels }

        return channels.map { channel in
            var output = [Float](repeating: 0, count: channel.count)
            var factor = gain
            vDSP_vsmul(channel, 1, &factor, &output, 1, vDSP_Length(channel.count))
            return output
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
        let hop = frameSize / 2
        guard samples.count > frameSize * 4 else { return samples }
        let log2n = vDSP_Length(log2(Float(frameSize)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return samples }
        defer { vDSP_destroy_fftsetup(setup) }

        let halfSize = frameSize / 2
        var window = [Float](repeating: 0, count: frameSize)
        vDSP_hann_window(&window, vDSP_Length(frameSize), Int32(vDSP_HANN_DENORM))

        let frameCount = (samples.count - frameSize) / hop + 1

        // Un seul jeu de tampons, réutilisé d'une trame à l'autre : conserver le
        // spectrogramme complet coûtait 1,5 Go par heure d'audio, soit 4,6 Go pour une
        // réunion de trois heures, pour trois secondes de calcul. L'analyse est refaite à
        // chaque passe, ce qui rend exactement le même résultat.
        var windowed = [Float](repeating: 0, count: frameSize)
        var real = [Float](repeating: 0, count: halfSize)
        var imaginary = [Float](repeating: 0, count: halfSize)
        var amplitudes = [Float](repeating: 0, count: halfSize)

        /// Analyse une trame : remplit `amplitudes`, `real` et `imaginary`.
        func analyse(_ frame: Int) {
            let offset = frame * hop
            samples.withUnsafeBufferPointer { input in
                vDSP_vmul(
                    input.baseAddress! + offset, 1, window, 1, &windowed, 1,
                    vDSP_Length(frameSize))
            }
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
                    vDSP_zvabs(&split, 1, &amplitudes, 1, vDSP_Length(halfSize))
                }
            }
        }

        // Passe 1 : l'énergie de chaque trame, seule mesure à conserver pour tout le fichier.
        var frameEnergy = [Float](repeating: 0, count: frameCount)
        for frame in 0..<frameCount {
            analyse(frame)
            frameEnergy[frame] = amplitudes.reduce(0, +)
        }

        // Passe 2 · Le bruit est estimé sur le décile le plus calme : ces trames ne
        // contiennent pratiquement que le fond sonore.
        let quietCount = max(1, frameCount / 10)
        let quietFrames = frameEnergy.enumerated().sorted { $0.element < $1.element }
            .prefix(quietCount).map(\.offset)
        var noiseProfile = [Float](repeating: 0, count: halfSize)
        for frame in quietFrames {
            analyse(frame)
            for bin in 0..<halfSize { noiseProfile[bin] += amplitudes[bin] }
        }
        let inverse = 1 / Float(quietFrames.count)
        for bin in 0..<halfSize { noiseProfile[bin] *= inverse }

        // Passe 3 · Soustraction puis synthèse par recouvrement-addition.
        var output = [Float](repeating: 0, count: samples.count)
        var reconstructed = [Float](repeating: 0, count: frameSize)

        for frame in 0..<frameCount {
            analyse(frame)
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

            let offset = frame * hop
            for index in 0..<frameSize where offset + index < output.count {
                output[offset + index] += reconstructed[index]
            }
        }

        // La somme des carrés de la fenêtre ne dépend que de la position dans le saut : deux
        // trames se recouvrent partout, sauf sur la première et la dernière demi-trame. Une
        // table de `hop` entrées remplace un tableau aussi long que l'audio (230 Mo par heure).
        var overlapSquares = [Float](repeating: 0, count: hop)
        for index in 0..<hop {
            overlapSquares[index] =
                window[index + hop] * window[index + hop] + window[index] * window[index]
        }
        let lastOffset = (frameCount - 1) * hop
        let covered = min(lastOffset + frameSize, output.count)
        for index in 0..<covered {
            let normalisation: Float
            if index < hop {
                normalisation = window[index] * window[index]
            } else if index < lastOffset + hop {
                normalisation = overlapSquares[index % hop]
            } else {
                let position = index - lastOffset
                normalisation = window[position] * window[position]
            }
            if normalisation > 0.0001 { output[index] /= normalisation }
        }
        // Les bords non couverts par une trame complète gardent le signal d'origine.
        if covered < samples.count {
            output.replaceSubrange(covered..<samples.count, with: samples[covered..<samples.count])
        }
        return output
    }

    // MARK: - Écriture

    static func write(_ samples: [Float], to destination: URL) throws {
        try write([samples], to: destination)
    }

    static func write(_ channels: [[Float]], to destination: URL) throws {
        guard let frames = channels.first?.count else { return }
        let channelCount = channels.count
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: AudioNormalizer.targetSampleRate,
            AVNumberOfChannelsKey: channelCount,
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
                commonFormat: .pcmFormatFloat32, sampleRate: AudioNormalizer.targetSampleRate,
                channels: AVAudioChannelCount(channelCount), interleaved: false)
        else {
            throw TranscriberError.audioDecodingFailed(
                NSLocalizedString(
                    "audio.invalidFormat", bundle: .module, value: "Invalid format", comment: ""))
        }

        let chunk = 1 << 18
        var offset = 0
        while offset < frames {
            let count = min(chunk, frames - offset)
            guard
                let buffer = AVAudioPCMBuffer(
                    pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
            else { break }
            buffer.frameLength = AVAudioFrameCount(count)
            for (index, samples) in channels.enumerated() where samples.count >= offset + count {
                samples.withUnsafeBufferPointer { source in
                    buffer.floatChannelData?[index].update(
                        from: source.baseAddress! + offset, count: count)
                }
            }
            try file.write(from: buffer)
            offset += count
        }
    }
}
