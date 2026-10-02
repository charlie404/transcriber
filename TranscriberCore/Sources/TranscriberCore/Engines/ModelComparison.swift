import Foundation
import CoreML

/// Comparaison A/B de deux modèles sur le même fichier (ASR-09), sans réimport ni perte
/// de la transcription en place.
public struct ModelComparison: Sendable {

    public struct Side: Sendable, Hashable {
        public let modelId: String
        public let modelName: String
        public let text: String
        public let wordCount: Int
        public let averageConfidence: Double
        public let processingSeconds: Double
    }

    public struct Result: Sendable, Hashable {
        public let recordingId: Int64
        public let left: Side
        public let right: Side
        /// Part de mots identiques entre les deux sorties, alignement simple mot à mot.
        public let agreement: Double

        public var faster: Side {
            left.processingSeconds <= right.processingSeconds ? left : right
        }
    }

    private let store: LibraryStore

    public init(store: LibraryStore) {
        self.store = store
    }

    public func compare(
        recordingId: Int64,
        modelIds: (String, String),
        language: String? = nil,
        computeUnits: MLComputeUnits? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Result {
        guard let recording = try store.recording(id: recordingId),
            let path = recording.normalizedAudioPath,
            FileManager.default.fileExists(atPath: path)
        else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "error.missingNormalizedAudio", bundle: .module,
                    value: "the normalized audio is missing, run a full processing pass first",
                    comment: ""))
        }
        let audioURL = URL(fileURLWithPath: path)

        // Lot C3 : les deux modèles sont vérifiés avant tout travail. Un identifiant inconnu
        // retombait en silence sur la v3, et un modèle manquant n'échouait qu'après la
        // transcription complète par le premier.
        let descriptors = try [modelIds.0, modelIds.1].map {
            try ModelCatalog.transcriptionDescriptor(id: $0)
        }
        try await ModelCatalog.ensureInstalled(descriptors)

        let first = try await run(
            modelId: modelIds.0, audioURL: audioURL, language: language ?? recording.language,
            computeUnits: computeUnits,
            progress: { progress?($0 * 0.5) })
        let second = try await run(
            modelId: modelIds.1, audioURL: audioURL, language: language ?? recording.language,
            computeUnits: computeUnits,
            progress: { progress?(0.5 + $0 * 0.5) })

        return Result(
            recordingId: recordingId, left: first, right: second,
            agreement: Self.agreement(first.text, second.text))
    }

    private func run(
        modelId: String, audioURL: URL, language: String?, computeUnits: MLComputeUnits?,
        progress: @Sendable @escaping (Double) -> Void
    ) async throws -> Side {
        let engine = ParakeetEngine(modelId: modelId, computeUnits: computeUnits)
        let started = Date()
        let output = try await engine.transcribe(
            audioURL: audioURL, language: language, progress: progress)
        await engine.release()

        let confidences = output.words.map(\.confidence)
        return Side(
            modelId: modelId,
            modelName: await engine.displayName,
            text: output.text,
            wordCount: output.words.count,
            averageConfidence: confidences.isEmpty
                ? output.confidence : confidences.reduce(0, +) / Double(confidences.count),
            processingSeconds: Date().timeIntervalSince(started))
    }

    /// Proportion de mots communs, en normalisant casse et ponctuation.
    static func agreement(_ left: String, _ right: String) -> Double {
        func tokens(_ text: String) -> [String] {
            text.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
        }
        let a = tokens(left)
        let b = tokens(right)
        guard !a.isEmpty, !b.isEmpty else { return a.isEmpty && b.isEmpty ? 1 : 0 }

        var counts: [String: Int] = [:]
        for token in a { counts[token, default: 0] += 1 }
        var common = 0
        for token in b {
            if let remaining = counts[token], remaining > 0 {
                counts[token] = remaining - 1
                common += 1
            }
        }
        return Double(common * 2) / Double(a.count + b.count)
    }
}
