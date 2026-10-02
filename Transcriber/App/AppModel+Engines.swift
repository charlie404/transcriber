import Foundation
import TranscriberCore

/// Moteurs de transcription et de diarisation : construction, changement de réglages,
/// préparation au lancement et libération de la mémoire.
extension AppModel {

    /// File vide depuis ce délai : les modèles sont libérés. Leur rechargement coûte une
    /// seconde et demie, le cache de compilation du système restant sur le disque.
    static let idleReleaseDelay: Duration = .seconds(10 * 60)

    /// Construit le pipeline et sa file avec les réglages présents.
    func buildEngines(store: LibraryStore) {
        let pipeline = makePipeline(store: store)
        let queue = JobQueue(pipeline: pipeline, store: store)
        self.pipeline = pipeline
        self.jobQueue = queue
        engineConfiguration = EngineConfiguration(settings)
        observeQueue(queue)
        prepareEngines(pipeline)
    }

    private func makePipeline(store: LibraryStore) -> TranscriptionPipeline {
        TranscriptionPipeline(
            store: store,
            workspace: workspace,
            transcriptionEngine: ParakeetEngine(
                modelId: settings.defaultASRModel, computeUnits: settings.computeUnits),
            diarizationEngine: FluidDiarizationEngine(computeUnits: settings.computeUnits))
    }

    /// Applique un changement de modèle par défaut ou d'unités de calcul au fichier suivant.
    ///
    /// Le pipeline était construit une fois au lancement : choisir le modèle léger, ou la v2
    /// pour un fichier anglais, ne changeait rien aux fichiers traités ensuite, et l'en-tête
    /// du document affichait l'ancien modèle jusqu'à la relance. La file reçoit un nouveau
    /// pipeline pour les travaux qui démarreront ensuite ; le fichier en cours garde le sien,
    /// libéré à sa fin.
    ///
    /// Pendant une capture avec texte en direct, le changement attend la fin de celui-ci : le
    /// direct emprunte le moteur de transcription du pipeline, et la file libère tout de suite
    /// un pipeline retiré quand elle est vide. Le moteur était alors démonté en pleine capture,
    /// rechargé à la tranche suivante (une seconde et demie, mémoire doublée par le
    /// préchargement du nouveau), et une tranche en cours de décodage pouvait arrêter le direct.
    /// La fin du direct rappelle cette fonction (`RecordingModel.onLiveTranscriptionEnded`).
    func applyEngineSettingsIfNeeded() {
        guard let store, let queue = jobQueue,
            engineConfiguration != EngineConfiguration(settings),
            !recorder.isLiveTranscribing
        else { return }
        let pipeline = makePipeline(store: store)
        self.pipeline = pipeline
        engineConfiguration = EngineConfiguration(settings)
        let previousSwap = engineSwapTask
        engineSwapTask = Task {
            await previousSwap?.value
            await queue.replacePipeline(with: pipeline)
            // Préchargé seulement file vide : pendant un traitement, deux modèles chargés
            // ensemble ralentiraient le fichier en cours, et le suivant charge le sien.
            if self.activeJobCount == 0, self.pipeline === pipeline {
                self.prepareEngines(pipeline)
            }
        }
    }

    /// Charge les modèles en tâche de fond, s'ils sont installés.
    ///
    /// La première compilation par le système prend une trentaine de secondes après une
    /// installation ou une mise à jour : payée au lancement, elle ne retombe plus sur le
    /// premier fichier, qui paraissait sinon traité trente fois plus lentement qu'annoncé.
    func prepareEngines(_ pipeline: TranscriptionPipeline) {
        let required =
            pipeline.transcriptionEngine.requiredModels + pipeline.diarizationEngine.requiredModels
        guard ModelCatalog.missingModels(among: required).isEmpty else { return }
        Task.detached {
            try? await pipeline.prepareEngines()
            await MainActor.run { self.scheduleIdleRelease() }
        }
    }

    func queueBecameBusy() {
        idleReleaseTask?.cancel()
        idleReleaseTask = nil
    }

    func queueBecameIdle() {
        scheduleIdleRelease()
    }

    /// Libère les modèles quand la file reste vide quelques minutes : ils restaient chargés
    /// jusqu'à la fermeture de l'application, près d'un demi-gigaoctet au repos.
    func scheduleIdleRelease() {
        idleReleaseTask?.cancel()
        idleReleaseTask = Task { [weak self] in
            try? await Task.sleep(for: AppModel.idleReleaseDelay)
            guard !Task.isCancelled, let self else { return }
            await self.releaseEnginesIfPossible()
        }
    }

    /// Une capture en cours peut transcrire en direct avec le moteur du pipeline : on ne le
    /// démonte pas sous ses pieds.
    func releaseEnginesIfPossible() async {
        guard !isRecordingAnywhere, let jobQueue else { return }
        await jobQueue.releaseEnginesIfIdle()
    }

    /// Libère les modèles sur alerte de pression mémoire, quand rien ne tourne.
    func watchMemoryPressure() {
        guard memoryPressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in await self?.releaseEnginesIfPossible() }
        }
        source.resume()
        memoryPressureSource = source
    }
}
