import Foundation
import FluidAudio

/// Gestionnaire de modèles (ASR-02) : présence, taille sur disque, téléchargement explicite,
/// suppression. Aucun téléchargement n'est déclenché sans action de l'utilisateur (C3).
public struct ModelDescriptor: Sendable, Identifiable, Hashable {
    public enum Role: String, Sendable {
        case transcription
        case diarization
        case voiceActivity
    }

    public let id: String
    public let name: String
    public let role: Role
    public let details: String
    public let approximateSizeMB: Int
    public let directory: URL
}

public struct ModelState: Sendable, Hashable, Identifiable {
    public var id: String { descriptor.id }
    public let descriptor: ModelDescriptor
    public let isInstalled: Bool
    public let sizeOnDiskBytes: Int64
}

public enum ModelCatalog {

    public static var descriptors: [ModelDescriptor] {
        [
            ModelDescriptor(
                id: "parakeet-tdt-0.6b-v3",
                name: "Parakeet TDT 0.6B v3",
                role: .transcription,
                details: NSLocalizedString(
                    "model.parakeet.details", bundle: .module,
                    value:
                        "25 European languages including French. Native punctuation, casing and word-level timestamps. Almost no hallucination on silence.",
                    comment: ""),
                approximateSizeMB: 1200,
                directory: AsrModels.defaultCacheDirectory(for: .v3)),
            ModelDescriptor(
                id: "parakeet-tdt-ctc-110m",
                name: "Parakeet TDT-CTC 110M",
                role: .transcription,
                details: NSLocalizedString(
                    "model.parakeet110m.details", bundle: .module,
                    value:
                        "Lightweight model: fast download and faster processing, at a small cost in accuracy.",
                    comment: ""),
                approximateSizeMB: 220,
                directory: AsrModels.defaultCacheDirectory(for: .tdtCtc110m)),
            ModelDescriptor(
                id: "parakeet-tdt-0.6b-v2",
                name: "Parakeet TDT 0.6B v2",
                role: .transcription,
                details: NSLocalizedString(
                    "model.parakeetV2.details", bundle: .module,
                    value: "English-only version, faster on pure English.", comment: ""),
                approximateSizeMB: 1100,
                directory: AsrModels.defaultCacheDirectory(for: .v2)),
            ModelDescriptor(
                id: "pyannote-community-1",
                name: "Pyannote community-1",
                role: .diarization,
                details: NSLocalizedString(
                    "model.diarizer.details", bundle: .module,
                    value:
                        "Segmentation, voice embeddings and VBx clustering. The default diarization engine.",
                    comment: ""),
                approximateSizeMB: 25,
                // `defaultModelsDirectory()` désigne le dossier commun à tous les modèles :
                // il faut cibler le sous-dossier du diariseur pour mesurer la bonne taille.
                directory: OfflineDiarizerModels.defaultModelsDirectory()
                    .appendingPathComponent("speaker-diarization", isDirectory: true)),
            ModelDescriptor(
                id: "silero-vad",
                name: "Silero VAD",
                role: .voiceActivity,
                details: NSLocalizedString(
                    "model.vad.details", bundle: .module,
                    value:
                        "Speech detection: lets silence be skipped before transcription, for faster processing.",
                    comment: ""),
                approximateSizeMB: 3,
                directory: FileManager.default.urls(
                    for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("FluidAudio/Models/silero-vad", isDirectory: true)),
        ]
    }

    public static func state(of descriptor: ModelDescriptor) -> ModelState {
        let size = directorySize(descriptor.directory)
        return ModelState(
            descriptor: descriptor,
            isInstalled: size > 0,
            sizeOnDiskBytes: size)
    }

    public static func states() -> [ModelState] {
        descriptors.map(state(of:))
    }

    /// Téléchargement explicite d'un modèle.
    public static func install(_ descriptor: ModelDescriptor) async throws {
        switch descriptor.id {
        case "parakeet-tdt-0.6b-v3":
            _ = try await AsrModels.download(version: .v3)
        case "parakeet-tdt-0.6b-v2":
            _ = try await AsrModels.download(version: .v2)
        case "parakeet-tdt-ctc-110m":
            _ = try await AsrModels.download(version: .tdtCtc110m)
        case "pyannote-community-1":
            let manager = OfflineDiarizerManager()
            try await manager.prepareModels()
        case "silero-vad":
            _ = try await VadManager()
        default:
            throw TranscriberError.modelUnavailable(descriptor.name)
        }
    }

    public static func remove(_ descriptor: ModelDescriptor) throws {
        guard FileManager.default.fileExists(atPath: descriptor.directory.path) else { return }
        try FileManager.default.removeItem(at: descriptor.directory)
    }

    public static func directorySize(_ url: URL) -> Int64 {
        guard
            let enumerator = FileManager.default.enumerator(
                at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey],
                options: [.skipsHiddenFiles])
        else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [
                .totalFileAllocatedSizeKey, .fileSizeKey,
            ])
            total += Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        return total
    }
}
