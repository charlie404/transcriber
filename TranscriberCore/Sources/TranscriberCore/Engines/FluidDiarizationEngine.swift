import CoreML
import Foundation
import FluidAudio

/// Moteur de diarisation : réimplémentation CoreML du pipeline pyannote community-1
/// (segmentation, décodage powerset, embeddings, transformation PLDA, agrégation VBx),
/// exécutée intégralement sur l'appareil.
///
/// C'est le cœur du produit : la qualité d'attribution prime. Le protocole
/// `DiarizationEngine` isole cette implémentation pour pouvoir en changer sans toucher
/// au reste de l'application.
public actor FluidDiarizationEngine: DiarizationEngine {

    public nonisolated let identifier = "pyannote-community-1"
    public nonisolated let displayName = "Pyannote community-1 (CoreML)"

    /// FluidAudio expose un gestionnaire hors-ligne qui n'est pas marqué `Sendable`.
    /// L'accès est entièrement sérialisé par cet acteur : une seule diarisation à la fois.
    private struct ManagerBox: @unchecked Sendable {
        let manager: OfflineDiarizerManager
    }

    private let modelsDirectory: URL?
    private let computeUnits: MLComputeUnits?
    private var box: ManagerBox?
    private var loadedOptions: DiarizationOptions?

    public init(modelsDirectory: URL? = nil, computeUnits: MLComputeUnits? = nil) {
        self.modelsDirectory = modelsDirectory
        self.computeUnits = computeUnits
    }

    public func prepare() async throws {
        _ = try await manager(for: .default)
    }

    private func manager(for options: DiarizationOptions) async throws -> ManagerBox {
        // La configuration est figée à la construction du gestionnaire : on le reconstruit
        // dès que l'utilisateur change un seuil.
        if let box, loadedOptions == options { return box }
        let box = ManagerBox(manager: OfflineDiarizerManager(config: Self.makeConfig(from: options)))
        do {
            // Lot C3 : même règle que le moteur de transcription (dossier du catalogue résolu
            // au chargement, installation consentie, échec qui nomme le modèle).
            let directory = try await ModelCatalog.diarizationModelsRoot(
                explicitDirectory: modelsDirectory)
            var configuration: MLModelConfiguration?
            if let computeUnits {
                let custom = MLModelConfiguration()
                custom.computeUnits = computeUnits
                configuration = custom
            }
            // Lot C3 : chargement direct plutôt que `prepareModels`, qui efface le dossier du
            // modèle quand le chargement échoue, pour le retélécharger. Le verrou hors ligne
            // interdisant ce téléchargement, il ne restait que la perte du modèle, jusque dans
            // l'ancien dossier commun de FluidAudio, que d'autres applications utilisent.
            let models = try await Task.detached {
                try await OfflineDiarizerModels.load(from: directory, configuration: configuration)
            }.value
            box.manager.initialize(models: models)
        } catch {
            throw ModelCatalog.engineLoadError(error, modelId: identifier, displayName: displayName)
        }
        self.box = box
        self.loadedOptions = options
        return box
    }

    public func diarize(
        audioURL: URL,
        options: DiarizationOptions,
        progress: @Sendable @escaping (Double) -> Void
    ) async throws -> [DiarizedSegment] {
        let box = try await manager(for: options)
        progress(0.02)
        do {
            let result = try await Task.detached {
                try await box.manager.process(
                    audioURL,
                    progressCallback: { done, total in
                        guard total > 0 else { return }
                        // Le regroupement final occupe la dernière fraction du travail.
                        progress(min(0.95, Double(done) / Double(total) * 0.95))
                    })
            }.value
            progress(1.0)
            return result.segments
                .map {
                    DiarizedSegment(
                        speakerLabel: $0.speakerId,
                        start: Double($0.startTimeSeconds),
                        end: Double($0.endTimeSeconds),
                        quality: Double($0.qualityScore),
                        embedding: $0.embedding)
                }
                .sorted { $0.start < $1.start }
        } catch {
            throw TranscriberError.engineFailure("\(displayName): \(error.localizedDescription)")
        }
    }

    public func release() async {
        box = nil
        loadedOptions = nil
    }

    static func makeConfig(from options: DiarizationOptions) -> OfflineDiarizerConfig {
        var config = OfflineDiarizerConfig.default
        config.clustering.threshold = options.clusteringThreshold
        config.clustering.numSpeakers = options.numberOfSpeakers
        config.clustering.minSpeakers = options.minSpeakers
        config.clustering.maxSpeakers = options.maxSpeakers
        config.segmentation.minDurationOn = options.minDurationOn
        config.segmentation.minDurationOff = options.minDurationOff
        return config
    }
}
