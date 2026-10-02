import AppKit
import Foundation
import TranscriberCore

/// Entretien de la bibliothèque et de l'espace de travail : conservation de l'audio, index
/// de la recherche par le sens, dossier surveillé, pédale, déplacement et réouverture.
extension AppModel {

    // MARK: - Conservation de l'audio (PRI-03)

    /// Applique la durée de conservation au lancement, puis une fois par jour.
    ///
    /// Le réglage n'était appliqué que par « Appliquer maintenant » : qui réglait 30 jours
    /// pour ne pas garder l'audio de ses entretiens le gardait indéfiniment, contre ce que
    /// dit l'aide.
    func startRetentionSchedule() {
        retentionScheduler?.invalidate()
        Task { await applyRetention() }
        let scheduler = NSBackgroundActivityScheduler(
            identifier: "\(Workspace.bundleIdentifier).audio-retention")
        scheduler.repeats = true
        scheduler.interval = 24 * 60 * 60
        scheduler.tolerance = 60 * 60
        scheduler.qualityOfService = .utility
        scheduler.schedule { [weak self] completion in
            Task { @MainActor in
                await self?.applyRetention()
                completion(.finished)
            }
        }
        retentionScheduler = scheduler
    }

    /// Passe la durée de conservation, hors du fil principal. Sans durée réglée, rien.
    ///
    /// Seules les copies de travail partent : l'original d'un enregistrement fait avec
    /// Transcriber, souvent le seul exemplaire de l'audio, n'est jamais supprimé sans un geste
    /// de l'utilisateur. Rien non plus pendant un déplacement de l'espace de travail, dont la
    /// base a déjà été sauvegardée.
    @discardableResult
    func applyRetention() async -> RetentionRun? {
        guard let store, settings.purgeAudioAfterDays > 0, !isMovingWorkspace else { return nil }
        let days = settings.purgeAudioAfterDays
        let workspace = self.workspace
        let outcome: Result<AudioRetentionReport, Error> = await Task.detached {
            Result { try store.applyAudioRetention(days: days, workspace: workspace) }
        }.value
        let run: RetentionRun
        switch outcome {
        case .success(let report):
            run = RetentionRun(date: Date(), report: report, failure: nil)
        case .failure(let error):
            run = RetentionRun(date: Date(), report: nil, failure: error.localizedDescription)
        }
        lastRetention = run
        return run
    }

    // MARK: - Index de la recherche par le sens

    /// Met l'index à jour : seuls les fichiers nouveaux, retraités ou corrigés depuis la
    /// dernière indexation sont recalculés.
    ///
    /// Chaque clic recalculait toute la bibliothèque, un quart d'heure à 200 heures pour
    /// quelques fichiers nouveaux.
    func buildSemanticIndex() async -> String {
        guard let store else { return "" }
        indexingProgress = 0
        defer { indexingProgress = 0 }
        let outcome: Result<(SemanticIndex.RefreshReport, SemanticIndex.Status), Error> =
            await Task.detached {
                Result {
                    let index = SemanticIndex(store: store)
                    let report = try index.refresh { fraction in
                        Task { @MainActor in self.indexingProgress = fraction }
                    }
                    return (report, try index.status())
                }
            }.value
        switch outcome {
        case .failure(let error):
            return error.localizedDescription
        case .success(let (report, status)):
            let uncovered = status.unsupportedRecordings.values.reduce(0, +)
            var parts: [String] = []
            parts.append(
                report.indexedRecordings == 0
                    ? String(localized: "The index is already up to date.")
                    : String(localized: "Files indexed: \(report.indexedRecordings)."))
            if uncovered > 0 {
                parts.append(String(localized: "Files in a language not covered: \(uncovered)."))
            }
            return parts.joined(separator: " ")
        }
    }

    /// Ce que l'index sait de la bibliothèque : fichiers à indexer, langues non couvertes.
    func semanticIndexStatus() async -> SemanticIndex.Status? {
        guard let store else { return nil }
        return await Task.detached { try? SemanticIndex(store: store).status() }.value
    }

    /// Réindexe des enregistrements en tâche de fond, après une restauration de version
    /// dont les empreintes ne font pas partie de l'instantané. La fin de traitement, elle,
    /// est indexée par le pipeline.
    func refreshSemanticIndex(recordingIds: [Int64]) {
        guard let store, !recordingIds.isEmpty else { return }
        Task.detached {
            _ = try? SemanticIndex(store: store).refresh(recordingIds: recordingIds)
        }
    }

    // MARK: - Surveillance de dossier (IMP-07)

    func startWatchingIfNeeded() {
        stopFolderWatcher()
        folderWatchProblem = nil
        guard let path = settings.watchedFolderPath, !path.isEmpty else { return }
        let watcher = makeFolderWatcher(for: URL(fileURLWithPath: path))
        do {
            try watcher.start()
            adoptFolderWatcher(watcher)
        } catch {
            folderWatchingFailed(
                error as? FolderWatcher.Failure ?? .unreadable(path, error.localizedDescription))
        }
    }

    private func makeFolderWatcher(for url: URL) -> FolderWatcher {
        FolderWatcher(
            url: url,
            stateURL: workspace.watchedFolderStateURL,
            excluding: [workspace.root],
            onFailure: { [weak self] failure in
                Task { @MainActor in self?.folderWatchingFailed(failure) }
            },
            onNewFiles: { [weak self] urls in
                Task { @MainActor in self?.importFiles(urls) }
            })
    }

    private func adoptFolderWatcher(_ watcher: FolderWatcher) {
        folderWatcher = watcher
        // Sans fenêtre ouverte, la terminaison automatique de macOS pouvait arrêter
        // l'application, donc la surveillance.
        folderWatchActivity = ActivityGuard.keepAlive(.folderWatch)
    }

    /// Arrête la surveillance sans toucher au réglage, qui la relancera.
    func stopFolderWatcher() {
        folderWatcher?.stop()
        folderWatcher = nil
        folderWatchActivity?.release()
        folderWatchActivity = nil
    }

    /// Signale un dossier surveillé disparu ou illisible, sans alerte modale.
    ///
    /// Une alerte « dossier illisible » revenait à chaque lancement après la suppression ou
    /// le renommage du dossier, sans autre issue que OK. La raison exacte s'affiche dans les
    /// réglages avec « Choisir un autre dossier » et « Arrêter la surveillance », et une
    /// notification propose les mêmes gestes.
    func folderWatchingFailed(_ failure: FolderWatcher.Failure) {
        stopFolderWatcher()
        folderWatchProblem = failure
        AppNotifications.post(
            title: String(localized: "Folder watching stopped"),
            body: failure.localizedDescription, category: AppNotifications.folderCategory)
    }

    func stopWatchingFolder() {
        settings.watchedFolderPath = nil
        startWatchingIfNeeded()
    }

    /// Fait choisir le dossier surveillé.
    ///
    /// La surveillance du dossier choisi démarre avant de remplacer celle en place : un
    /// dossier qu'elle refuse (pris dans l'espace de travail, où ce que Transcriber écrit
    /// serait réimporté sans fin, ou illisible) est une erreur du choix, dite par une alerte.
    /// La surveillance en cours, et ce que les réglages en disent, ne changent pas : le refus
    /// rangé dans `folderWatchProblem` affichait un problème sous l'ancien dossier, pourtant
    /// toujours surveillé.
    func chooseWatchedFolder() async {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard let url = await FilePanel.choose(panel) else { return }
        let watcher = makeFolderWatcher(for: url)
        do {
            try watcher.start()
        } catch {
            let failure =
                error as? FolderWatcher.Failure ?? .unreadable(url.path, error.localizedDescription)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "This Folder Cannot Be Watched")
            alert.informativeText = failure.localizedDescription
            alert.runModal()
            return
        }
        stopFolderWatcher()
        folderWatchProblem = nil
        settings.watchedFolderPath = url.path
        adoptFolderWatcher(watcher)
    }

    // MARK: - Pédale de transcription (EDI-05)

    func configurePedal() {
        pedal?.stop()
        pedal = nil
        pedalStatus = .stopped
        pedalLastButton = nil
        guard settings.pedalEnabled else { return }
        let controller = FootPedalController(mapping: settings.pedalMapping) {
            [weak self] action, pressed in
            guard pressed else { return }
            Task { @MainActor in
                guard let self else { return }
                self.pedalLastButton = self.pedal?.lastButton
                switch action {
                case .play: self.playbackCommand = .toggle
                case .pause: self.playbackCommand = .pause
                case .rewind: self.playbackCommand = .skip(-3)
                case .forward: self.playbackCommand = .skip(3)
                }
            }
        }
        controller.statusHandler = { [weak self] status in
            Task { @MainActor in self?.pedalStatus = status }
        }
        pedal = controller
        pedalStatus = controller.start()
    }

    /// Applique une nouvelle affectation des pédales dès la pression suivante : le
    /// contrôleur gardait celle de son démarrage jusqu'à la relance.
    func updatePedalMapping() {
        pedal?.updateMapping(settings.pedalMapping)
    }

    // MARK: - Espace de travail

    /// Ce qui interdit de déplacer l'espace de travail maintenant, nil si rien.
    var workspaceMoveBlocker: String? {
        if isRecordingAnywhere {
            return String(localized: "Stop the recording in progress before moving the workspace.")
        }
        if activeJobCount > 0 {
            return String(
                localized:
                    "Wait for the transcriptions in progress to finish, or cancel them, before moving the workspace.")
        }
        return nil
    }

    /// SET-02 · Déplace l'archive complète, hors du fil principal : la copie de plusieurs
    /// gigaoctets figeait la fenêtre.
    ///
    /// La fenêtre restant vivante, rien ne doit plus écrire dans l'ancien espace pendant la
    /// copie : la base est sauvegardée au début, l'ancien dossier part à la Corbeille à la
    /// fin, et une correction, une capture ou un import faits entre les deux disparaissaient
    /// sans message. Tant que `isMovingWorkspace` est vrai, les fenêtres sont voilées
    /// (`WorkspaceMoveVeil`), les captures et les mises en file refusées, la surveillance du
    /// dossier et la durée de conservation suspendues.
    func moveWorkspace(to newRoot: URL) async -> String {
        if let blocker = workspaceMoveBlocker { return blocker }
        guard !isMovingWorkspace else { return "" }
        isMovingWorkspace = true
        defer { isMovingWorkspace = false }
        stopFolderWatcher()
        let previous = workspace
        do {
            let moved = try await Task.detached { try previous.move(to: newRoot) }.value
            settings.workspacePath = moved.root.path
            restart(with: moved)
            return String(localized: "Workspace moved to \(moved.root.path).")
        } catch {
            startWatchingIfNeeded()
            return error.localizedDescription
        }
    }

    /// Ce que dit une surface qui refuse d'écrire pendant un déplacement de l'espace.
    static var workspaceMoveInProgressMessage: String {
        String(localized: "The library is being moved. Try again once the move is finished.")
    }

    /// Rouvre la bibliothèque à un autre emplacement : file et observations de l'ancienne
    /// sont arrêtées, et les modèles suivent l'espace de travail.
    func restart(with newWorkspace: Workspace) {
        observationTask?.cancel()
        queueTask?.cancel()
        idleReleaseTask?.cancel()
        let previousPipeline = pipeline
        if let previousQueue = jobQueue { Task { await previousQueue.cancelAll() } }
        jobs = []
        recordings = []
        store = nil
        pipeline = nil
        jobQueue = nil
        workspace = newWorkspace
        start()
        refreshOrganisation()
        if let previousPipeline {
            Task.detached { await previousPipeline.releaseEngines() }
        }
    }

    // MARK: - Démarrage impossible

    func retryStart() {
        restart(with: settings.workspace)
    }

    func useDefaultWorkspace() {
        settings.workspacePath = nil
        restart(with: .default())
    }

    var isUsingDefaultWorkspace: Bool {
        workspace.root.standardizedFileURL == Workspace.default().root.standardizedFileURL
    }

    /// Ouvre la bibliothèque rangée dans le dossier choisi, ou en crée une dans un
    /// sous-dossier à son nom.
    func chooseWorkspaceLocation() async {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Use This Location")
        guard let url = await FilePanel.choose(panel) else { return }
        let root =
            Workspace.looksLikeWorkspace(at: url)
            ? url : url.appendingPathComponent(Workspace.bundleIdentifier, isDirectory: true)
        settings.workspacePath = root.path
        restart(with: Workspace(root: root))
    }

    func revealInFinder(path: String) {
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }
}
