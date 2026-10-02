import CoreML
import Foundation
import FluidAudio

/// Moteur de transcription Parakeet TDT (NVIDIA, CC-BY-4.0) exécuté en CoreML sur le
/// Neural Engine. Choix par défaut en français : ponctuation et majuscules natives,
/// horodatage au mot, et très peu d'hallucinations sur les silences.
///
/// Les fichiers longs sont traités en flux depuis le disque : la mémoire reste constante
/// quelle que soit la durée.
public actor ParakeetEngine: TranscriptionEngine {

    public nonisolated let identifier: String
    public nonisolated let displayName: String

    private let version: AsrModelVersion
    private let modelsDirectory: URL?
    /// SET-05 · Unités de calcul imposées (Neural Engine, GPU, processeur), nil pour laisser
    /// le moteur choisir.
    private let computeUnits: MLComputeUnits?
    private var manager: AsrManager?

    public init(
        modelId: String = "parakeet-tdt-0.6b-v3", modelsDirectory: URL? = nil,
        computeUnits: MLComputeUnits? = nil
    ) {
        self.version = Self.version(for: modelId)
        self.modelsDirectory = modelsDirectory
        self.computeUnits = computeUnits
        self.identifier = modelId
        self.displayName = Self.displayName(for: self.version)
    }

    static func version(for modelId: String) -> AsrModelVersion {
        switch modelId {
        case "parakeet-tdt-0.6b-v2": return .v2
        case "parakeet-tdt-ctc-110m": return .tdtCtc110m
        case "parakeet-tdt-0.6b-ja": return .tdtJa
        default: return .v3
        }
    }

    static func displayName(for version: AsrModelVersion) -> String {
        switch version {
        case .v3: return "Parakeet TDT 0.6B v3"
        case .v2: return "Parakeet TDT 0.6B v2"
        case .tdtCtc110m: return "Parakeet TDT-CTC 110M"
        case .tdtJa:
            return NSLocalizedString(
                "model.parakeetJa.name", bundle: .module,
                value: "Parakeet TDT 0.6B (Japanese)", comment: "")
        }
    }

    public func prepare() async throws {
        guard manager == nil else { return }
        do {
            // Lot C3 : sans dossier imposé, le modèle est lu là où le catalogue le range,
            // résolu au chargement, et installé s'il manque quand l'utilisateur l'a permis.
            let directory = try await ModelCatalog.transcriptionModelDirectory(
                forModel: identifier, explicitDirectory: modelsDirectory)
            var configuration: MLModelConfiguration?
            if let computeUnits {
                let custom = AsrModels.defaultConfiguration()
                custom.computeUnits = computeUnits
                configuration = custom
            }
            let models = try await AsrModels.downloadAndLoad(
                to: directory, configuration: configuration, version: version)
            manager = AsrManager(config: .default, models: models)
        } catch {
            // Lot C3 : un modèle absent se dit par son nom, avec le remède, et non par le
            // message technique de FluidAudio.
            throw ModelCatalog.engineLoadError(error, modelId: identifier, displayName: displayName)
        }
    }

    public func transcribe(
        audioURL: URL,
        language: String?,
        progress: @Sendable @escaping (Double) -> Void
    ) async throws -> TranscriptionOutput {
        if manager == nil { try await prepare() }
        guard let manager else { throw TranscriberError.modelUnavailable(displayName) }

        // Le flux de progression n'est émis qu'au-delà d'une quinzaine de secondes d'audio.
        let stream = await manager.transcriptionProgressStream
        let watcher = Task {
            for try await value in stream { progress(min(0.99, value)) }
        }
        defer { watcher.cancel() }

        do {
            let layers = await manager.decoderLayerCount
            var decoderState = TdtDecoderState.make(decoderLayers: layers)
            let hint = language.flatMap { Language(rawValue: $0) }
            let result = try await manager.transcribe(
                audioURL, decoderState: &decoderState, language: hint)
            progress(1.0)

            let words = Self.mergeTokensIntoWords(result.tokenTimings ?? [])
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return TranscriptionOutput(
                text: text,
                words: words,
                language: language ?? LanguageDetector.detect(in: text),
                confidence: Double(result.confidence))
        } catch {
            throw TranscriberError.engineFailure("\(displayName): \(error.localizedDescription)")
        }
    }

    /// Transcription d'un tampon en mémoire, utilisée par l'affichage en direct.
    public func transcribe(samples: [Float]) async throws -> String {
        try await transcribeExcerpt(samples: samples, language: nil).text
    }

    /// Re-transcrit un extrait isolé, avec ses horodatages, sur un état de décodeur neuf.
    public func transcribeExcerpt(samples: [Float], language: String?) async throws
        -> TranscriptionOutput
    {
        if manager == nil { try await prepare() }
        guard let manager else { throw TranscriberError.modelUnavailable(displayName) }

        let layers = await manager.decoderLayerCount
        var decoderState = TdtDecoderState.make(decoderLayers: layers)
        let hint = language.flatMap { Language(rawValue: $0) }
        let result = try await manager.transcribe(
            samples, decoderState: &decoderState, language: hint)
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return TranscriptionOutput(
            text: text,
            words: Self.mergeTokensIntoWords(result.tokenTimings ?? []),
            language: language,
            confidence: Double(result.confidence))
    }

    public func release() async {
        await manager?.cleanup()
        manager = nil
    }

    // MARK: - Regroupement des sous-mots

    /// Les modèles SentencePiece produisent des morceaux de mots ; un nouveau mot commence
    /// sur un jeton préfixé d'une espace.
    static func mergeTokensIntoWords(_ timings: [TokenTiming]) -> [TranscribedWord] {
        guard !timings.isEmpty else { return [] }
        var words: [TranscribedWord] = []
        var current = ""
        var start: Double?
        var end: Double = 0
        var confidences: [Double] = []

        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let s = start else { return }
            let mean = confidences.isEmpty ? 1 : confidences.reduce(0, +) / Double(confidences.count)
            words.append(TranscribedWord(text: trimmed, start: s, end: end, confidence: mean))
        }

        for timing in timings {
            let token = timing.token
            if token.hasPrefix(" ") || token.hasPrefix("\n") || token.hasPrefix("\t") {
                flush()
                current = token.trimmingCharacters(in: .whitespacesAndNewlines)
                start = timing.startTime
                end = timing.endTime
                confidences = [Double(timing.confidence)]
            } else {
                if start == nil { start = timing.startTime }
                current += token
                end = timing.endTime
                confidences.append(Double(timing.confidence))
            }
        }
        flush()
        return words
    }
}
