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
    public static func process(audioURL: URL, destination: URL, options: Options) throws -> URL? {
        guard !options.isIdentity else { return nil }
        var samples = try AudioNormalizer.loadSamples(audioURL)
        guard !samples.isEmpty else { return nil }

        if options.reduceNoise {
            samples = spectralDenoise(samples, strength: Float(options.noiseReductionStrength))
        }
        if options.normalizeLoudness {
            samples = normalize(samples, targetDb: Float(options.targetLevelDb))
        }
        try write(samples, to: destination)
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
        var magnitudes = [[Float]](repeating: [Float](repeating: 0, count: halfSize), count: frameCount)
        var phasesReal = magnitudes
        var phasesImaginary = magnitudes
        var frameEnergy = [Float](repeating: 0, count: frameCount)

        var real = [Float](repeating: 0, count: halfSize)
        var imaginary = [Float](repeating: 0, count: halfSize)

        // Analyse
        for frame in 0..<frameCount {
            let offset = frame * hop
            var windowed = [Float](repeating: 0, count: frameSize)
            vDSP_vmul(Array(samples[offset..<offset + frameSize]), 1, window, 1, &windowed, 1, vDSP_Length(frameSize))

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
                    var amplitudes = [Float](repeating: 0, count: halfSize)
                    vDSP_zvabs(&split, 1, &amplitudes, 1, vDSP_Length(halfSize))
                    magnitudes[frame] = amplitudes
                }
            }
            phasesReal[frame] = real
            phasesImaginary[frame] = imaginary
            frameEnergy[frame] = magnitudes[frame].reduce(0, +)
        }

        // Le bruit est estimé sur le décile le plus calme : ces trames ne contiennent
        // pratiquement que le fond sonore.
        let quietCount = max(1, frameCount / 10)
        let quietFrames = frameEnergy.enumerated().sorted { $0.element < $1.element }
            .prefix(quietCount).map(\.offset)
        var noiseProfile = [Float](repeating: 0, count: halfSize)
        for frame in quietFrames {
            for bin in 0..<halfSize { noiseProfile[bin] += magnitudes[frame][bin] }
        }
        let inverse = 1 / Float(quietFrames.count)
        for bin in 0..<halfSize { noiseProfile[bin] *= inverse }

        // Synthèse par recouvrement-addition
        var output = [Float](repeating: 0, count: samples.count)
        var normalisation = [Float](repeating: 0, count: samples.count)

        for frame in 0..<frameCount {
            var amplitudes = magnitudes[frame]
            for bin in 0..<halfSize {
                let cleaned = amplitudes[bin] - strength * noiseProfile[bin]
                // Plancher spectral : on garde une fraction du signal d'origine plutôt que
                // de le mettre à zéro, ce qui produirait des artefacts audibles.
                amplitudes[bin] = max(cleaned, 0.08 * amplitudes[bin])
            }

            var frameReal = phasesReal[frame]
            var frameImaginary = phasesImaginary[frame]
            for bin in 0..<halfSize {
                let original = magnitudes[frame][bin]
                let ratio = original > 0 ? amplitudes[bin] / original : 0
                frameReal[bin] *= ratio
                frameImaginary[bin] *= ratio
            }

            var reconstructed = [Float](repeating: 0, count: frameSize)
            frameReal.withUnsafeMutableBufferPointer { realPointer in
                frameImaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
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
                normalisation[offset + index] += window[index] * window[index]
            }
        }

        for index in 0..<output.count where normalisation[index] > 0.0001 {
            output[index] /= normalisation[index]
        }
        // Les bords non couverts par une trame complète gardent le signal d'origine.
        let covered = (frameCount - 1) * hop + frameSize
        if covered < samples.count {
            output.replaceSubrange(covered..<samples.count, with: samples[covered..<samples.count])
        }
        return output
    }

    // MARK: - Écriture

    static func write(_ samples: [Float], to destination: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: AudioNormalizer.targetSampleRate,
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
                commonFormat: .pcmFormatFloat32, sampleRate: AudioNormalizer.targetSampleRate,
                channels: 1, interleaved: false)
        else {
            throw TranscriberError.audioDecodingFailed(
                NSLocalizedString(
                    "audio.invalidFormat", bundle: .module, value: "Invalid format", comment: ""))
        }

        let chunk = 1 << 18
        var offset = 0
        while offset < samples.count {
            let count = min(chunk, samples.count - offset)
            guard
                let buffer = AVAudioPCMBuffer(
                    pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
            else { break }
            buffer.frameLength = AVAudioFrameCount(count)
            samples.withUnsafeBufferPointer { source in
                buffer.floatChannelData?[0].update(from: source.baseAddress! + offset, count: count)
            }
            try file.write(from: buffer)
            offset += count
        }
    }
}
