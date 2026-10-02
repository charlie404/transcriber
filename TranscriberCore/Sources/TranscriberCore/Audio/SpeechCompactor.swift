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
public enum SpeechCompactor {

    /// Écrit un WAV ne contenant que la parole et renvoie la table de correspondance.
    /// Retourne nil si l'audio est essentiellement de la parole : compacter n'apporterait rien.
    public static func compact(
        audioURL: URL,
        destination: URL,
        minimumGain: Double = 0.1
    ) async throws -> SpeechTimeline? {
        let samples = try AudioNormalizer.loadSamples(audioURL)
        guard !samples.isEmpty else { return nil }
        let sampleRate = Double(AudioNormalizer.targetSampleRate)
        let totalDuration = Double(samples.count) / sampleRate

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

        // Les tronçons restent sous la fenêtre du modèle de transcription.
        let segments = try await manager.segmentSpeech(samples, config: .default)
        guard !segments.isEmpty else { return nil }

        let speechDuration = segments.reduce(0) { $0 + $1.duration }
        let ratio = totalDuration > 0 ? speechDuration / totalDuration : 1
        // Compacter ne vaut la peine que si l'on retire une part significative de silence.
        guard ratio < 1 - minimumGain else { return nil }

        var spans: [SpeechTimeline.Span] = []
        var compactCursor: Double = 0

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

        for segment in segments {
            let startSample = max(0, Int(segment.startTime * sampleRate))
            let endSample = min(samples.count, Int(segment.endTime * sampleRate))
            guard endSample > startSample else { continue }
            let count = endSample - startSample

            guard
                let buffer = AVAudioPCMBuffer(
                    pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
            else { continue }
            buffer.frameLength = AVAudioFrameCount(count)
            samples.withUnsafeBufferPointer { source in
                buffer.floatChannelData?[0].update(
                    from: source.baseAddress! + startSample, count: count)
            }
            try file.write(from: buffer)

            let duration = Double(count) / sampleRate
            spans.append(
                SpeechTimeline.Span(
                    compactStart: compactCursor, originalStart: Double(startSample) / sampleRate,
                    duration: duration))
            compactCursor += duration
        }

        guard !spans.isEmpty else { return nil }
        return SpeechTimeline(spans: spans, keptRatio: ratio)
    }
}
