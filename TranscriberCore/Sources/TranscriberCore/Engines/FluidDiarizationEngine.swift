import CoreML
import Foundation
import FluidAudio
import os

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

    /// FluidAudio expose un gestionnaire hors-ligne qui n'est pas marqué `Sendable`. Chaque
    /// diarisation construit le sien et ne le partage avec personne : il ne sert qu'à la
    /// tâche qui l'a reçu.
    private struct ManagerBox: @unchecked Sendable {
        let manager: OfflineDiarizerManager
    }

    private let modelsDirectory: URL?
    private let computeUnits: MLComputeUnits?
    /// Modèles chargés une fois pour toutes. La configuration du diariseur est figée à la
    /// construction de son gestionnaire : changer un seuil en construit un autre, mais sur
    /// les mêmes modèles, sans les recharger ni repayer leur compilation.
    private var models: OfflineDiarizerModels?
    /// Chargement en cours. Un préchauffage lancé au démarrage et un premier traitement qui
    /// arrivent ensemble attendent le même chargement au lieu d'en lancer deux.
    private var loading: Task<OfflineDiarizerModels, Error>?

    public init(modelsDirectory: URL? = nil, computeUnits: MLComputeUnits? = nil) {
        self.modelsDirectory = modelsDirectory
        self.computeUnits = computeUnits
    }

    public var isPrepared: Bool { models != nil }

    /// Le diariseur du catalogue, quand aucun dossier n'est imposé.
    public nonisolated var requiredModels: [ModelDescriptor] {
        guard modelsDirectory == nil, let descriptor = ModelCatalog.descriptor(id: identifier)
        else { return [] }
        return [descriptor]
    }

    public func prepare() async throws {
        _ = try await loadedModels()
    }

    private func loadedModels() async throws -> OfflineDiarizerModels {
        if let models { return models }
        let task: Task<OfflineDiarizerModels, Error>
        if let loading {
            task = loading
        } else {
            let directory = modelsDirectory
            let units = computeUnits
            task = Task { try await Self.loadModels(directory: directory, computeUnits: units) }
            loading = task
        }
        do {
            let loaded = try await task.value
            models = loaded
            loading = nil
            return loaded
        } catch {
            loading = nil
            // Même règle que le moteur de transcription : l'échec nomme le modèle et le remède.
            throw ModelCatalog.engineLoadError(error, modelId: identifier, displayName: displayName)
        }
    }

    private static func loadModels(directory: URL?, computeUnits: MLComputeUnits?) async throws
        -> OfflineDiarizerModels
    {
        func configuration() -> MLModelConfiguration? {
            guard let computeUnits else { return nil }
            let custom = MLModelConfiguration()
            custom.computeUnits = computeUnits
            return custom
        }
        // Dossier du catalogue résolu au chargement, installé s'il manque quand l'utilisateur
        // l'a permis. Pas de repli par `prepareModels` : il efface le dossier du modèle quand le
        // chargement échoue, pour le retélécharger ; le verrou hors ligne interdisant ce
        // téléchargement, il ne restait que la perte du modèle, jusque dans l'ancien dossier
        // commun de FluidAudio, que d'autres applications utilisent.
        let resolved = try await ModelCatalog.diarizationModelsRoot(explicitDirectory: directory)
        return try await OfflineDiarizerModels.load(from: resolved, configuration: configuration())
    }

    public func diarize(
        audioURL: URL,
        options: DiarizationOptions,
        progress: @Sendable @escaping (Double) -> Void
    ) async throws -> [DiarizedSegment] {
        try await diarize(audioURL: audioURL, options: options, report: { progress($0.fraction) })
    }

    public func diarize(
        audioURL: URL,
        options: DiarizationOptions,
        report: @Sendable @escaping (EngineProgress) -> Void
    ) async throws -> [DiarizedSegment] {
        let models = try await loadedModels()
        let config = Self.makeConfig(from: options)
        let manager = OfflineDiarizerManager(config: config)
        manager.initialize(models: models)
        let box = ManagerBox(manager: manager)
        let stop = StopSignal()
        let sampleRate = config.segmentation.sampleRate
        report(EngineProgress(fraction: 0.02))

        // FluidAudio travaille dans ses propres tâches détachées : annuler la tâche qui
        // l'attend ne les atteint pas, et « Annuler » restait sans effet jusqu'à la fin de
        // la diarisation. La source d'échantillons, elle, est lue à chaque fenêtre : refuser
        // de livrer la suivante interrompt la segmentation et l'extraction des empreintes.
        // Mesuré sur une réunion de 36 minutes : la diarisation rendait la main 8 s après la
        // demande d'annulation, au bout de son calcul, et la rend désormais en 0,1 à 0,3 s.
        let work = Task.detached(priority: .userInitiated) { () throws -> DiarizationResult in
            let (source, loadingSeconds) = try AudioSourceFactory().makeDiskBackedSource(
                from: audioURL, targetSampleRate: sampleRate)
            defer { source.cleanup() }
            let guarded = StoppableSampleSource(base: source, stop: stop)
            let prepared = try await box.manager.prepare(
                audioSource: guarded, audioLoadingSeconds: loadingSeconds,
                progressCallback: { done, total in
                    guard total > 0 else { return }
                    if done >= total {
                        // Segmentation finie : restent la fin des empreintes et le
                        // regroupement, qui ne publient rien.
                        report(EngineProgress(fraction: 0.85, activity: .groupingVoices))
                    } else {
                        report(EngineProgress(fraction: 0.02 + Double(done) / Double(total) * 0.83))
                    }
                })
            try stop.check()
            report(EngineProgress(fraction: 0.9, activity: .groupingVoices))
            return try box.manager.cluster(prepared)
        }

        let result: DiarizationResult
        do {
            result = try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                stop.raise()
                work.cancel()
            }
        } catch {
            if stop.isRaised || error is CancellationError { throw CancellationError() }
            if Self.meansNoSpeech(error) {
                // Pas d'empreinte, donc personne à regrouper. Ce n'est pas une panne : un
                // mémo de trois secondes, ou la voie muette d'une capture micro et système,
                // portent souvent un texte que la transcription sait rendre.
                report(EngineProgress(fraction: 1))
                return []
            }
            throw TranscriberError.engineFailure("\(displayName): \(error.localizedDescription)")
        }
        try Task.checkCancellation()
        report(EngineProgress(fraction: 1))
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
    }

    public func release() async {
        loading?.cancel()
        loading = nil
        models = nil
    }

    /// Erreur par laquelle le diariseur dit n'avoir trouvé aucune parole.
    static func meansNoSpeech(_ error: any Error) -> Bool {
        if case .noSpeechDetected = error as? OfflineDiarizationError { return true }
        return false
    }

    static func makeConfig(from options: DiarizationOptions) -> OfflineDiarizerConfig {
        var config = OfflineDiarizerConfig.default
        config.clustering.threshold = options.clusteringThreshold
        config.clustering.numSpeakers = options.numberOfSpeakers
        config.clustering.minSpeakers = options.minSpeakers
        config.clustering.maxSpeakers = options.maxSpeakers
        config.segmentation.minDurationOn = options.minDurationOn
        config.segmentation.minDurationOff = options.minDurationOff
        // Le tri des tours trop courts prend le plus grand de deux planchers, celui de la
        // segmentation et celui des empreintes, ce dernier à une seconde par défaut : régler
        // le premier seul laissait « Tour de parole minimal » sans aucun effet sur toute sa
        // plage. Le plancher des empreintes ne sert ailleurs qu'à choisir le masque d'une
        // empreinte, et une fenêtre n'en produit qu'au-delà de deux secondes de parole : le
        // baisser ne change rien à leur extraction.
        config.embedding.minSegmentDurationSeconds = options.minimumTurnDuration
        // Les tours sont rendus tels quels, superposés quand deux voix parlent ensemble :
        // c'est le seul endroit où la superposition existe encore. Aplatis ici, ils ne
        // laissaient jamais rien à signaler « Voix superposées » sur un fichier importé. Le
        // traitement les aplatit lui-même pour attribuer les mots (`exclusiveTurns`).
        config.postProcessing.exclusiveSegments = false
        return config
    }
}

/// Demande d'arrêt partagée entre l'acteur et les tâches de FluidAudio.
final class StopSignal: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)

    func raise() { state.withLock { $0 = true } }

    var isRaised: Bool { state.withLock { $0 } }

    func check() throws {
        if isRaised { throw CancellationError() }
    }
}

/// Source d'échantillons qui cesse de livrer dès que l'arrêt est demandé.
struct StoppableSampleSource: AudioSampleSource {
    let base: DiskBackedAudioSampleSource
    let stop: StopSignal

    var sampleCount: Int { base.sampleCount }

    func copySamples(into destination: UnsafeMutablePointer<Float>, offset: Int, count: Int) throws
    {
        try stop.check()
        try base.copySamples(into: destination, offset: offset, count: count)
    }
}
