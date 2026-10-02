import AppKit
import Foundation
import Observation
import SwiftUI
import GRDB
import TranscriberCore

/// État global de l'application : bibliothèque, file d'attente, moteurs.
///
/// Les blocs qui ont grandi vivent dans des extensions à part : moteurs
/// (`AppModel+Engines`), captures et appels (`AppModel+Capture`), entretien de la
/// bibliothèque et de l'espace de travail (`AppModel+Maintenance`). L'état stocké reste ici,
/// une extension ne pouvant pas en déclarer.
@MainActor
@Observable
final class AppModel {

    // MARK: - Infrastructure

    let settings: AppSettings
    var workspace: Workspace
    var store: LibraryStore?
    var pipeline: TranscriptionPipeline?
    var jobQueue: JobQueue?

    /// Cause d'un démarrage impossible (bibliothèque illisible, disque débranché), avec ses
    /// issues. Présentée par `StartupProblemView` au-dessus de la fenêtre.
    var startupProblem: StartupProblem?

    /// Ancien bandeau d'erreur de démarrage, qui affichait le message brut sans issue. Il
    /// reste nul : `startupProblem` le remplace.
    var startupError: String? { nil }

    /// Faux tant que la bibliothèque n'est pas ouverte : importer ne ferait rien.
    var isLibraryAvailable: Bool { store != nil && !isMovingWorkspace }

    var speakerOperations: SpeakerOperations? {
        store.map { SpeakerOperations(store: $0) }
    }

    var voiceLibrary: VoiceLibrary? {
        store.map { VoiceLibrary(store: $0, similarityThreshold: Float(settings.similarityThreshold)) }
    }

    // MARK: - Navigation

    enum SidebarItem: Hashable {
        case library, queue, people, search, recorder
        case folder(Int64)
        case tag(Int64)
    }

    /// Commande de lecture envoyée par les menus et la pédale à la vue de détail.
    enum PlaybackCommand: Equatable {
        case toggle
        /// Pause seulement : la pédale réglée sur « Pause » relançait la lecture arrêtée.
        case pause
        case skip(Double)
        case rate(Bool)
    }

    var sidebarSelection: SidebarItem? = .library

    /// Ce que le panneau d'ouverture doit laisser choisir.
    ///
    /// Un seul état pour les deux imports, parce que deux `.fileImporter` posés sur la même
    /// vue s'annulent : SwiftUI n'en retient qu'un, le dernier appliqué. Le bouton « + »
    /// basculait alors son booléen sans que rien ne s'ouvre, sans erreur ni journal.
    enum ImportTarget: Identifiable {
        case files
        case folders

        var id: Self { self }
    }

    var importTarget: ImportTarget?
    var presentResumePrompt = false
    var presentStreamImport = false
    var folderTree: [FolderNode] = []
    var tags: [(tag: Tag, count: Int)] = []
    var playbackCommand: PlaybackCommand?

    /// Commandes envoyées par les menus à l'éditeur ouvert.
    enum EditorCommand: Equatable {
        case findReplace
        case compareModels
        case addBookmark
    }

    var editorCommand: EditorCommand?

    var activeJobCount: Int {
        jobs.filter { !$0.state.isFinished }.count
    }

    // MARK: - État observable

    var recordings: [Recording] = []
    var jobs: [JobItem] = []

    /// Enregistrements désignés dans la bibliothèque, pour les actions en lot (ORG-01).
    var selectedRecordingIds: Set<Int64> = []

    /// Enregistrement unique désigné, `nil` dès que la sélection en compte plusieurs.
    ///
    /// Les commandes qui ouvrent un fichier (lecture, remplacement, comparaison de modèles)
    /// n'ont pas de sens sur un lot : les laisser actives ferait porter le geste sur un seul
    /// élément arbitraire du lot. Le calcul depuis l'ensemble évite de tenir deux vérités,
    /// qui divergeraient au premier changement de sélection venu de la file d'attente ou d'un
    /// raccourci Siri.
    var selection: Int64? {
        get { selectedRecordingIds.count == 1 ? selectedRecordingIds.first : nil }
        set { selectedRecordingIds = newValue.map { [$0] } ?? [] }
    }

    /// Enregistrements sélectionnés, dans l'ordre de la bibliothèque.
    var selectedRecordings: [Recording] {
        recordings.filter { selectedRecordingIds.contains($0.id ?? -1) }
    }

    var searchText: String = ""
    var searchResults: [SearchHit] = []
    var isSearching = false
    var alert: AlertItem?
    /// Cible de navigation demandée par la recherche : (enregistrement, instant).
    var pendingSeek: (recordingId: Int64, time: Double)?

    struct AlertItem: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    @ObservationIgnored var observationTask: Task<Void, Never>?
    @ObservationIgnored var queueTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    // MARK: - Moteurs (voir AppModel+Engines)

    /// Réglages avec lesquels les moteurs en service ont été construits.
    @ObservationIgnored var engineConfiguration: EngineConfiguration?
    /// Dernier remplacement de pipeline confié à la file : les suivants s'enchaînent derrière
    /// lui, pour que la file finisse sur le dernier réglage choisi.
    @ObservationIgnored var engineSwapTask: Task<Void, Never>?
    @ObservationIgnored var memoryPressureSource: DispatchSourceMemoryPressure?
    @ObservationIgnored var idleReleaseTask: Task<Void, Never>?

    // MARK: - Entretien (voir AppModel+Maintenance)

    @ObservationIgnored var folderWatcher: FolderWatcher?
    @ObservationIgnored var folderWatchActivity: ActivityGuard.Token?
    /// Raison pour laquelle la surveillance du dossier ne tourne pas, montrée dans les
    /// réglages avec ses issues plutôt que par une alerte à chaque lancement.
    var folderWatchProblem: FolderWatcher.Failure?
    @ObservationIgnored var pedal: FootPedalController?
    var pedalStatus: FootPedalController.Status = .stopped
    var pedalLastButton: Int?
    @ObservationIgnored var retentionScheduler: NSBackgroundActivityScheduler?
    /// Dernier passage de la durée de conservation de l'audio, dans cette session.
    var lastRetention: RetentionRun?
    var isMovingWorkspace = false
    /// Avancement de l'indexation sémantique, de 0 à 1.
    var indexingProgress: Double = 0

    // MARK: - Captures (voir AppModel+Capture)

    /// Porté par le modèle d'application et non par la vue : quitter le volet « Enregistrer »
    /// détruisait sa vue, donc son @State, donc la session, sans jamais appeler stop().
    /// Le fichier n'était alors ni vide ni refermé, et l'enregistrement disparaissait
    /// sans qu'aucun écran ne le signale.
    let recorder = RecordingModel()

    var isMenuBarRecording = false
    var menuBarElapsed: Double = 0
    /// Une capture de barre des menus démarre : elle compte déjà comme une capture.
    var isMenuBarStarting = false
    /// La capture de barre des menus en cours a été lancée par un appel.
    var menuBarStartedByCall = false
    /// Une fin d'appel arrivée pendant le démarrage de la capture qu'il avait lancée.
    @ObservationIgnored var menuBarStopRequested = false
    @ObservationIgnored var menuBarSession: RecordingSession?
    @ObservationIgnored var menuBarTimer: Task<Void, Never>?
    @ObservationIgnored var menuBarWatch: Task<Void, Never>?
    @ObservationIgnored var microphoneMonitor: MicrophoneActivityMonitor?
    /// Anomalie relevée pendant une capture lancée depuis la barre des menus.
    var menuBarWarning: String?
    /// Capture du son du système impossible : l'appel s'enregistre au micro seul.
    var menuBarFallbackNote: String?
    /// Échec du dernier démarrage ou du dernier arrêt depuis la barre des menus. Montré dans
    /// le menu lui-même : l'alerte de la fenêtre principale restait invisible en mode discret.
    var menuBarError: String?

    // MARK: - Initialisation

    init(settings: AppSettings = AppSettings()) {
        self.settings = settings
        self.workspace = settings.workspace
        start()
    }

    func start() {
        startupProblem = nil
        // Avant toute construction de moteur : les modèles vivent dans l'espace de travail,
        // et l'accord de téléchargement est refusé tant que l'application ne l'a pas donné.
        ModelCatalog.useModelsDirectory(workspace.modelsDirectory)
        ModelCatalog.setDownloadsAllowed(settings.allowModelDownloads)
        do {
            try workspace.prepare()
            let database = try AppDatabase.open(at: workspace.databaseURL)
            let store = LibraryStore(database: database)
            self.store = store

            buildEngines(store: store)
            observeLibrary(store)
            restoreInterruptedWork(store)
            restoreAbandonedRecordings()
            startWatchingIfNeeded()
            // Relevé au démarrage seulement si la fonction est autorisée : lancer un
            // processus pour un réglage éteint ne renseignerait personne.
            if settings.allowStreamImport { refreshDownloader() }
            configurePedal()
            armCallMonitor(settings.automaticCallRecording)
            startRetentionSchedule()
            watchMemoryPressure()
        } catch {
            startupProblem = StartupProblem(error)
        }
    }

    /// Suit la bibliothèque. Une erreur d'observation l'arrêtait pour de bon : la liste se
    /// figeait sans plus suivre aucun import. L'abonnement est repris, et l'erreur annoncée
    /// si elle persiste.
    func observeLibrary(_ store: LibraryStore) {
        observationTask?.cancel()
        observationTask = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                do {
                    for try await values in store.observeRecordings() {
                        self?.recordings = values
                        failures = 0
                    }
                    return
                } catch {
                    failures += 1
                    if failures == 3 {
                        self?.alert = AlertItem(
                            title: String(localized: "Library unavailable"),
                            message: error.localizedDescription)
                    }
                    try? await Task.sleep(for: .seconds(min(30, 2 * failures)))
                }
            }
        }
    }

    func observeQueue(_ queue: JobQueue) {
        queueTask?.cancel()
        queueTask = Task { [weak self] in
            for await items in await queue.events() {
                guard let self else { return }
                self.jobs = items
                // La décision « quoi annoncer » vit dans le cœur, où elle est testable :
                // la file republie sa liste entière à chaque battement, et un échec doit
                // s'annoncer autant qu'une réussite.
                for notice in self.noticeReducer.notices(for: items) {
                    self.notify(notice)
                }
                self.announceWarnings(in: items)
                if items.contains(where: { !$0.state.isFinished }) {
                    self.queueBecameBusy()
                } else {
                    self.queueBecameIdle()
                }
            }
        }
    }

    @ObservationIgnored private var noticeReducer = JobNoticeReducer()
    /// Travaux dont les avertissements ont déjà été montrés, un par passage dans la file.
    @ObservationIgnored private var announcedWarnings: Set<String> = []

    /// Montre les anomalies d'un travail terminé : export automatique impossible, script en
    /// échec, silences gardés, traitement du son raté.
    ///
    /// Elles se lisaient dans la progression, qu'une progression suivante écrase et que la
    /// file ignore une fois le travail fini : l'alerte se perdait. Elles arrivent désormais
    /// avec l'état final. Le titre suit leur nature : un script en échec s'annonçait comme un
    /// export raté.
    private func announceWarnings(in items: [JobItem]) {
        var titles: [String] = []
        var lines: [String] = []
        for item in items where item.state.isFinished && !item.warnings.isEmpty {
            let key = "\(item.recordingId)-\(item.enqueuedAt.timeIntervalSinceReferenceDate)"
            guard announcedWarnings.insert(key).inserted else { continue }
            titles += item.warnings.map { Self.title(for: $0.kind) }
            lines.append(([item.title] + item.warnings.map(\.message)).joined(separator: "\n"))
        }
        guard !lines.isEmpty else { return }
        let distinct = Array(Set(titles))
        alert = AlertItem(
            title: distinct.count == 1
                ? distinct[0] : String(localized: "Processing finished with warnings"),
            message: lines.joined(separator: "\n\n"))
    }

    static func title(for kind: ProcessingWarning.Kind) -> String {
        switch kind {
        case .noteExport: return String(localized: "Automatic export failed")
        case .postProcessingScript: return String(localized: "Post-processing script failed")
        case .silenceSkipping: return String(localized: "Silences were not skipped")
        case .audioEnhancement: return String(localized: "Audio enhancement failed")
        }
    }

    // MARK: - Reprise des travaux interrompus

    /// Travaux laissés en plan par une fermeture ou un plantage, celui qui tournait d'abord.
    @ObservationIgnored private(set) var interruptedJobs: [InterruptedJob] = []
    var interruptedRecordings: [Recording] = []

    /// Au lancement, toute la file laissée par une interruption est proposée à la reprise :
    /// seuls les fichiers « en traitement » l'étaient, donc un seul, et ceux qui attendaient
    /// leur tour restaient en attente pour toujours.
    private func restoreInterruptedWork(_ store: LibraryStore) {
        let jobs = (try? JobQueue.interruptedJobs(in: store)) ?? []
        interruptedJobs = jobs
        interruptedRecordings = jobs.compactMap { try? store.recording(id: $0.recordingId) }
        presentResumePrompt = !jobs.isEmpty
    }

    /// Remet en file les travaux interrompus, dans leur ordre, avec leur nature (traitement
    /// complet ou nouvelle diarisation) et leurs réglages.
    func resumeInterruptedWork() {
        let jobs = interruptedJobs
        interruptedJobs = []
        guard !jobs.isEmpty else { return }
        let fallback = settings.processingOptions
        withQueue { await $0.restore(jobs, fallbackOptions: fallback) }
    }

    /// Renonce aux travaux interrompus : chaque fichier retrouve l'état que lui vaut son
    /// contenu, et un retraitement interrompu garde sa transcription précédente.
    func dismissInterruptedWork() {
        let ids = interruptedJobs.map(\.recordingId)
        interruptedJobs = []
        guard let store, !ids.isEmpty else { return }
        try? JobQueue.dismissInterruptedJobs(ids, in: store)
    }

    // MARK: - Enregistrements abandonnés

    /// Captures qu'un plantage, une coupure ou un ⌘Q a laissées ouvertes : elles n'ont
    /// aucune ligne en base, seul un marqueur dans l'espace de travail les signale.
    var pendingRecoveries: [RecordingRecovery.Pending] = []
    var presentRecordingRecovery = false

    private func restoreAbandonedRecordings() {
        pendingRecoveries = RecordingRecovery.pendingRecoveries(in: workspace)
        // Deux feuilles ne s'affichent pas ensemble : celle de la reprise de traitement
        // passe d'abord, celle-ci prend la suite à sa fermeture.
        presentRecordingRecovery = !pendingRecoveries.isEmpty && !presentResumePrompt
    }

    /// Referme la proposition de reprise de traitement et laisse la place à celle des
    /// enregistrements abandonnés, s'il y en a. Des travaux encore proposés à ce moment ont
    /// été ignorés : ils quittent la file inscrite en base.
    func finishResumePrompt() {
        dismissInterruptedWork()
        presentResumePrompt = false
        interruptedRecordings = []
        presentRecordingRecovery = !pendingRecoveries.isEmpty
    }

    /// Verse en bibliothèque un enregistrement retrouvé. Le fichier reste où il est : il
    /// vit déjà dans l'espace de travail.
    func restoreRecording(_ pending: RecordingRecovery.Pending) {
        guard let store else { return }
        var recording = Recording(
            sourcePath: pending.audioURL.path,
            title: pending.audioURL.deletingPathExtension().lastPathComponent,
            duration: pending.duration,
            mediaKind: .audio,
            fileFormat: "wav",
            importedAt: pending.marker.startedAt,
            channelMode: pending.marker.isChannelSeparated && settings.diarizeByChannel
                ? .separatedSources : .mixed)
        do {
            recording = try store.insert(recording)
            RecordingRecovery.clearMarker(pending)
            pendingRecoveries.removeAll { $0.id == pending.id }
            selection = recording.id
            sidebarSelection = .library
            if settings.autoStartProcessing { enqueue(recording) }
        } catch {
            alert = AlertItem(
                title: String(localized: "Recovery failed"), message: error.localizedDescription)
        }
    }

    func discardRecovery(_ pending: RecordingRecovery.Pending) {
        RecordingRecovery.discard(pending)
        pendingRecoveries.removeAll { $0.id == pending.id }
    }

    // MARK: - Import

    /// Ajoute à la bibliothèque un enregistrement qui vient d'être capturé.
    ///
    /// - Parameter transcribe: vrai pour transcrire quel que soit le réglage « Lancer la
    ///   transcription dès l'import », comme le demande « Arrêter et transcrire » ; nil pour
    ///   suivre ce réglage.
    func importRecording(_ result: RecordingResult, transcribe: Bool? = nil) {
        guard let store else { return }
        var recording = Recording(
            sourcePath: result.url.path,
            // Sans empreinte, un enregistrement capté échappait au dédoublonnage : le
            // réimporter depuis le Finder en créait un second exemplaire.
            checksum: try? AudioNormalizer.quickChecksum(of: result.url),
            title: result.url.deletingPathExtension().lastPathComponent,
            duration: result.duration,
            mediaKind: .audio,
            fileFormat: "wav",
            recordedAt: result.startedAt,
            // Micro et système sur deux voies : chacune sera diarisée séparément.
            channelMode: result.isChannelSeparated && settings.diarizeByChannel
                ? .separatedSources : .mixed)
        do {
            recording = try store.insert(recording)
            selection = recording.id
            sidebarSelection = .library
            if transcribe ?? settings.autoStartProcessing { enqueue(recording) }
        } catch {
            alert = AlertItem(
                title: String(localized: "Import failed"), message: error.localizedDescription)
        }
    }

    func importFiles(_ urls: [URL]) {
        // Sans bibliothèque ouverte, un dépôt ne faisait rien, sans un mot.
        guard let store, !isMovingWorkspace else {
            alert = AlertItem(
                title: String(localized: "Import failed"),
                message: String(localized: "The library is not available. Nothing was imported."))
            return
        }
        let importer = MediaImporter(store: store, workspace: workspace)
        Task {
            let result = await importer.import(urls)
            if !result.rejected.isEmpty {
                let details = result.rejected.prefix(5)
                    .map { "\($0.url.lastPathComponent): \($0.reason)" }
                    .joined(separator: "\n")
                self.alert = AlertItem(
                    title: String(localized: "Files skipped: \(result.rejected.count)"),
                    message: details)
            }
            // Un fichier déjà en bibliothèque était écarté sans un mot : le dépôt semblait
            // avoir échoué. On le nomme, et on montre l'exemplaire qui existe déjà.
            if !result.duplicates.isEmpty, result.rejected.isEmpty {
                let names = result.duplicates.prefix(5).map(\.title).joined(separator: "\n")
                self.alert = AlertItem(
                    title: String(localized: "Already in the library: \(result.duplicates.count)"),
                    message: names)
            }
            if settings.autoStartProcessing {
                for recording in result.imported { self.enqueue(recording) }
                // Un doublon resté en échec ou jamais traité mérite une nouvelle tentative :
                // c'est probablement pour cela que l'utilisateur le redépose.
                for recording in result.duplicates
                where recording.status == .failed || recording.status == .pending {
                    self.enqueue(recording)
                }
            }
            // Sur l'ensemble et non sur `selection` : un import arrivé pendant qu'un lot est
            // sélectionné remplacerait sinon toute la sélection par le premier fichier reçu.
            if self.selectedRecordingIds.isEmpty {
                self.selection = result.imported.first?.id ?? result.duplicates.first?.id
            }
        }
    }

    // MARK: - Téléchargeur en ligne (IMP-09)

    /// Ce que l'application sait de yt-dlp, relevé une fois puis après chaque installation.
    ///
    /// L'état est gardé ici, et non lu par les vues : connaître la version demande de lancer
    /// le binaire, ce qui n'a rien à faire dans la construction d'une vue, appelée à chaque
    /// battement de l'interface.
    private(set) var downloader: YtDlp.Installation?
    private(set) var downloaderInstall: DownloaderInstallState?
    private(set) var downloaderError: String?
    private var downloaderRefreshTask: Task<Void, Never>?

    enum DownloaderInstallState: Equatable {
        case findingRelease
        case downloading(fraction: Double)
        case verifying
        case finishing

        init(_ stage: YtDlp.InstallStage) {
            switch stage {
            case .findingRelease: self = .findingRelease
            case .downloading(let fraction): self = .downloading(fraction: fraction)
            case .verifying: self = .verifying
            case .finishing: self = .finishing
            }
        }

        var fraction: Double? {
            if case .downloading(let fraction) = self { return fraction }
            return nil
        }

        var label: String {
            switch self {
            case .findingRelease: return String(localized: "Looking up the latest release…")
            case .downloading: return String(localized: "Downloading yt-dlp…")
            case .verifying: return String(localized: "Checking the download…")
            case .finishing: return String(localized: "Installing…")
            }
        }
    }

    var streamImporter: StreamImporter {
        StreamImporter(toolsDirectory: workspace.toolsDirectory)
    }

    var isInstallingDownloader: Bool { downloaderInstall != nil }

    /// Vraie tant que l'état n'est pas connu : afficher « absent » avant d'avoir regardé
    /// ferait clignoter une invite d'installation devant un binaire déjà là.
    var isCheckingDownloader: Bool { downloaderRefreshTask != nil }

    /// Relit l'état du téléchargeur. Sans effet si un relevé est déjà en cours.
    func refreshDownloader() {
        guard downloaderRefreshTask == nil, !isInstallingDownloader else { return }
        downloaderRefreshTask = Task {
            let found = await YtDlp.resolve(managedIn: workspace.toolsDirectory)
            self.downloader = found
            self.downloaderRefreshTask = nil
        }
    }

    /// Installe ou remplace le téléchargeur que l'application gère.
    ///
    /// C'est un téléchargement explicite, du même ordre que celui d'un modèle : demandé par
    /// un bouton, jamais déclenché seul. Rien d'autre ne sort de la machine.
    func installDownloader() {
        guard !isInstallingDownloader else { return }
        downloaderError = nil
        downloaderInstall = .findingRelease
        Task {
            do {
                let installed = try await YtDlp.install(into: workspace.toolsDirectory) { stage in
                    Task { @MainActor in
                        // Une étape arrivée après l'abandon ne doit pas rallumer l'indicateur.
                        if self.downloaderInstall != nil {
                            self.downloaderInstall = DownloaderInstallState(stage)
                        }
                    }
                }
                self.downloader = installed
            } catch {
                self.downloaderError = error.localizedDescription
            }
            self.downloaderInstall = nil
        }
    }

    /// Retire l'exemplaire installé par l'application. Une installation faite par
    /// l'utilisateur n'est jamais touchée : elle ne nous appartient pas.
    func removeManagedDownloader() {
        do {
            try YtDlp.removeManaged(in: workspace.toolsDirectory)
            downloaderError = nil
            downloader = nil
            refreshDownloader()
        } catch {
            downloaderError = error.localizedDescription
        }
    }

    // MARK: - Traitement

    /// Confie une opération à la file en service. Rien ne part pendant un déplacement de
    /// l'espace de travail : la file serait arrêtée avec l'ancienne bibliothèque.
    func withQueue(_ operation: @escaping @Sendable (JobQueue) async -> Void) {
        guard let jobQueue, !isMovingWorkspace else { return }
        Task { await operation(jobQueue) }
    }

    private var queuedOptions: ProcessingOptions {
        var options = settings.processingOptions
        options.resume = true
        return options
    }

    /// Met en file un enregistrement, terminé ou non. C'est le geste de « Retraiter » :
    /// les vues qui l'offrent sur un fichier terminé demandent confirmation avant.
    func enqueue(_ recording: Recording) {
        guard let id = recording.id else { return }
        let options = queuedOptions
        let title = recording.title
        withQueue { await $0.enqueue(recordingId: id, title: title, options: options) }
    }

    /// Met en file et attend que le travail soit arrivé dans la file, pour qui doit en suivre
    /// l'issue (action Raccourcis). Rend la file qui le porte, nil si aucune ne peut le
    /// recevoir.
    ///
    /// Un travail déjà actif pour ce fichier est gardé tel quel : la file refuse le doublon,
    /// et c'est celui-là que l'appelant suivra.
    func enqueueForResult(_ recording: Recording) async -> JobQueue? {
        guard let id = recording.id, let jobQueue, !isMovingWorkspace else { return nil }
        await jobQueue.enqueue(recordingId: id, title: recording.title, options: queuedOptions)
        return jobQueue
    }

    /// Met en file les enregistrements donnés. Ceux de la feuille de reprise reprennent
    /// comme ils avaient été demandés (nature, réglages) ; les autres partent avec les
    /// réglages présents.
    func enqueueAll(_ recordings: [Recording]) {
        let wanted = Set(recordings.compactMap(\.id))
        let resumed = interruptedJobs.filter { wanted.contains($0.recordingId) }
        if !resumed.isEmpty {
            let resumedIds = Set(resumed.map(\.recordingId))
            interruptedJobs.removeAll { resumedIds.contains($0.recordingId) }
            let fallback = settings.processingOptions
            withQueue { await $0.restore(resumed, fallbackOptions: fallback) }
        }
        let resumedIds = Set(resumed.map(\.recordingId))
        for recording in recordings where !resumedIds.contains(recording.id ?? -1) {
            enqueue(recording)
        }
    }

    /// « Transcrire » sur un lot : seuls les fichiers jamais transcrits, en échec ou annulés
    /// partent. Sélectionner un dossier pour traiter ses fichiers nouveaux retranscrivait
    /// aussi ceux qui étaient terminés, et leurs corrections disparaissaient. Retraiter ces
    /// derniers est une autre action (`retranscribe(recordingIds:)`), qui se confirme.
    @discardableResult
    func enqueue(recordingIds: [Int64]) -> RecordingSelection.TranscriptionBatch {
        let batch = RecordingSelection.transcriptionBatch(for: recordingIds, in: recordings)
        for id in batch.toTranscribe {
            if let recording = recording(id: id) { enqueue(recording) }
        }
        // Un clic qui ne met rien en file doit le dire : sans cela, le geste paraissait sans
        // effet.
        if batch.toTranscribe.isEmpty, !batch.alreadyTranscribed.isEmpty {
            alert = AlertItem(
                title: String(localized: "Nothing to Transcribe"),
                message: String(
                    localized:
                        "Already transcribed: \(batch.alreadyTranscribed.count). They were left as they are."))
        }
        return batch
    }

    /// Retraite des fichiers déjà transcrits. Leur transcription en place est mise de côté
    /// par le cœur avant d'être remplacée (`LibraryStore.restoreSnapshot` la rend).
    func retranscribe(recordingIds: [Int64]) {
        for id in recordingIds {
            if let recording = recording(id: id) { enqueue(recording) }
        }
    }

    func cancel(_ recordingId: Int64) {
        guard let jobQueue else { return }
        Task { await jobQueue.cancel(recordingId: recordingId) }
    }

    func cancel(recordingIds: [Int64]) {
        for id in recordingIds { cancel(id) }
    }

    func cancelAll() {
        guard let jobQueue else { return }
        Task { await jobQueue.cancelAll() }
    }

    func clearFinishedJobs() {
        jobs.removeAll { $0.state.isFinished }
        guard let jobQueue else { return }
        Task { await jobQueue.clearFinished() }
    }

    func moveJob(_ recordingId: Int64, to index: Int) {
        guard let jobQueue else { return }
        Task { await jobQueue.move(recordingId: recordingId, to: index) }
    }

    /// DIA-14 · Relance la diarisation seule avec les réglages choisis dans la feuille.
    ///
    /// Elle passait hors de la file : ni progression, ni annulation, et rien n'empêchait un
    /// retraitement simultané du même fichier.
    func rediarize(recordingId: Int64, options: DiarizationOptions) {
        enqueueRediarization(recordingId: recordingId, choice: options)
    }

    /// Relance la diarisation seule avec les réglages que l'enregistrement porte déjà, sans
    /// rien y inscrire : c'est la commande de menu, qui n'a pas de feuille.
    func rediarize(recordingId: Int64) {
        enqueueRediarization(recordingId: recordingId, choice: nil)
    }

    private func enqueueRediarization(recordingId: Int64, choice: DiarizationOptions?) {
        let options = queuedOptions
        let title = recording(id: recordingId)?.title ?? ""
        withQueue {
            await $0.enqueueRediarization(
                recordingId: recordingId, title: title, options: options, choice: choice)
        }
    }

    func job(for recordingId: Int64) -> JobItem? {
        jobs.first { $0.recordingId == recordingId }
    }

    // MARK: - Organisation (ORG-02, ORG-03)

    func refreshOrganisation() {
        guard let store else { return }
        folderTree = (try? store.folderTree()) ?? []
        tags = (try? store.tagUsage()) ?? []
        validateSidebarSelection()
    }

    /// Un dossier supprime emporte ses sous-dossiers (cascade en base) : tester le seul
    /// element supprime laisserait la selection sur un enfant disparu, et la bibliotheque
    /// paraitrait vide sans rien expliquer. On valide donc la selection contre l'arbre relu.
    private func validateSidebarSelection() {
        switch sidebarSelection {
        case .folder(let id):
            if !folderExists(id, in: folderTree) { sidebarSelection = .library }
        case .tag(let id):
            if !tags.contains(where: { $0.tag.id == id }) { sidebarSelection = .library }
        default:
            break
        }
    }

    private func folderExists(_ id: Int64, in nodes: [FolderNode]) -> Bool {
        for node in nodes {
            if node.id == id { return true }
            if folderExists(id, in: node.children) { return true }
        }
        return false
    }

    func createFolder(parentId: Int64? = nil) {
        guard let store else { return }
        _ = try? store.createFolder(name: String(localized: "New Folder"), parentId: parentId)
        refreshOrganisation()
    }

    func renameFolder(_ id: Int64, to name: String) {
        guard let store, !name.isEmpty else { return }
        try? store.renameFolder(id: id, to: name)
        refreshOrganisation()
    }

    func deleteFolder(_ id: Int64) {
        guard let store else { return }
        try? store.deleteFolder(id: id)
        refreshOrganisation()
    }

    func move(recordingIds: [Int64], toFolder folderId: Int64?) {
        guard let store else { return }
        try? store.move(recordingIds: recordingIds, toFolder: folderId)
        refreshOrganisation()
    }

    func deleteTag(_ id: Int64?) {
        guard let store, let id else { return }
        try? store.deleteTag(id: id)
        refreshOrganisation()
    }

    func addTag(named name: String, to recordingId: Int64) {
        guard let store else { return }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        do {
            // Une étiquette nouvelle prend une couleur libre de la palette ; une étiquette
            // existante garde la sienne (`createTag` la rend telle quelle).
            let color = Tag.nextColorIndex(
                existing: ((try? store.tagUsage()) ?? tags).map(\.tag.colorIndex),
                paletteSize: SpeakerPalette.colors.count)
            let tag = try store.createTag(name: trimmed, colorIndex: color)
            var current = Set(try store.tags(of: recordingId).compactMap(\.id))
            current.insert(tag.id ?? -1)
            try store.setTags(current, on: recordingId)
            refreshOrganisation()
        } catch {
            alert = AlertItem(title: String(localized: "Tag"), message: error.localizedDescription)
        }
    }

    /// Étiquette un lot d'un coup : `createTag` rend l'étiquette existante quand le nom est
    /// déjà pris, la boucle ne peut donc pas semer de doublons.
    func addTag(named name: String, to recordingIds: [Int64]) {
        for id in recordingIds { addTag(named: name, to: id) }
    }

    func removeTag(_ tagId: Int64, from recordingId: Int64) {
        guard let store else { return }
        var current = Set((try? store.tags(of: recordingId).compactMap(\.id)) ?? [])
        current.remove(tagId)
        try? store.setTags(current, on: recordingId)
        refreshOrganisation()
    }

    func tags(of recordingId: Int64) -> [Tag] {
        (try? store?.tags(of: recordingId)) ?? []
    }

    /// Enregistrements affichés selon la sélection de la barre latérale.
    var visibleRecordings: [Recording] {
        switch sidebarSelection {
        case .folder(let id):
            return recordings.filter { $0.folderId == id }
        case .tag(let id):
            guard let store else { return recordings }
            let ids = Set(
                (try? store.database.read { db in
                    try Int64.fetchAll(
                        db, sql: "SELECT recordingId FROM recordingTag WHERE tagId = ?",
                        arguments: [id])
                }) ?? [])
            return recordings.filter { ids.contains($0.id ?? -1) }
        default:
            return recordings
        }
    }

    func recording(id: Int64?) -> Recording? {
        guard let id else { return nil }
        return recordings.first { $0.id == id }
    }

    func delete(recordingIds: [Int64]) {
        guard let store else { return }
        // La ligne d'après est choisie avant la suppression : ensuite, l'ordre d'affichage a
        // déjà perdu les lignes qui servaient à la calculer.
        let removed = Set(recordingIds)
        let successor = RecordingSelection.successor(
            after: removed, in: visibleRecordings.compactMap(\.id))
        if !selectedRecordingIds.isDisjoint(with: removed) {
            // Laisser la sélection vide obligerait à recliquer avant de pouvoir supprimer la
            // ligne suivante, et viderait le volet de détail à chaque suppression.
            selectedRecordingIds = successor.map { [$0] } ?? []
        }
        let queue = jobQueue
        let workspace = self.workspace
        Task {
            // Le travail d'un fichier supprimé quitte la file avant la suppression : il
            // occupait sinon le Neural Engine plusieurs minutes, puis la file annonçait
            // l'échec d'un enregistrement qui n'existait plus.
            await queue?.remove(recordingIds: recordingIds)
            do {
                try store.deleteRecordings(ids: recordingIds, workspace: workspace)
            } catch {
                self.alert = AlertItem(
                    title: String(localized: "Delete failed"), message: error.localizedDescription)
            }
            // Les badges de dossiers et d'etiquettes sont des instantanes : sans ce rappel,
            // ils continuent de compter un enregistrement qui n'existe plus.
            self.refreshOrganisation()
        }
    }

    func rename(recordingId: Int64, title: String) {
        // Un titre vide donnerait une ligne sans nom dans la bibliotheque et un nom de
        // fichier d'export sans base.
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let store, var recording = try? store.recording(id: recordingId),
            recording.title != trimmed
        else { return }
        recording.title = trimmed
        try? store.update(recording)
        refreshExportedNote(recordingId: recordingId)
    }

    /// Réécrit la note de l'export automatique d'un enregistrement déjà exporté, sous son
    /// nom présent.
    ///
    /// La note n'était écrite qu'en fin de traitement : renommer l'enregistrement, nommer
    /// ses locuteurs ou corriger le texte ne changeait ni le fichier ni son nom, contre ce
    /// que promettent l'aide et le README. À appeler après chacun de ces gestes.
    func refreshExportedNote(recordingId: Int64) {
        let settings = self.settings.noteExport
        guard settings.isEnabled, let pipeline,
            (try? store?.recording(id: recordingId))?.exportedNotePath != nil
        else { return }
        Task.detached {
            do {
                try pipeline.reexportNote(recordingId: recordingId, settings: settings)
            } catch {
                let message = error.localizedDescription
                await MainActor.run {
                    self.alert = AlertItem(
                        title: String(localized: "Automatic export failed"), message: message)
                }
            }
        }
    }

    func updateChannelMode(_ recordingId: Int64?, mode: ChannelMode, audioTrackIndex: Int? = nil) {
        guard let store, let recordingId, var recording = try? store.recording(id: recordingId)
        else { return }
        recording.channelMode = mode
        // La piste choisie doit repartir avec l'enregistrement : sans elle, la feuille
        // « Piste et canaux » ecrivait dans le vide et le traitement gardait la premiere.
        if let audioTrackIndex { recording.audioTrackIndex = audioTrackIndex }
        try? store.update(recording)
    }

    func discardAudio(recordingId: Int64) {
        guard let store else { return }
        try? store.discardAudio(recordingId: recordingId, workspace: workspace)
    }

    func discardAudio(recordingIds: [Int64]) {
        for id in recordingIds { discardAudio(recordingId: id) }
    }

    // MARK: - Versions précédentes d'une transcription

    /// Rend la version mise de côté avant un retraitement, puis remet l'enregistrement à
    /// jour pour la recherche par le sens et dans la note exportée, qui ne sont pas dans
    /// l'instantané. La version remplacée est à son tour mise de côté.
    @discardableResult
    func restoreTranscriptSnapshot(recordingId: Int64, snapshotId: String? = nil) throws
        -> TranscriptSnapshot?
    {
        guard let store else { return nil }
        let restored = try store.restoreSnapshot(recordingId: recordingId, snapshotId: snapshotId)
        refreshSemanticIndex(recordingIds: [recordingId])
        refreshExportedNote(recordingId: recordingId)
        return restored
    }

    // MARK: - Analyse locale (section 4.10)

    /// Utilise le modele du systeme quand il est disponible, sinon le service externe que
    /// l'utilisateur a explicitement active.
    ///
    /// L'invite est toujours preparee par `IntelligencePrompts` : la voie externe emploie
    /// ainsi exactement les memes consignes et les memes marqueurs de structure que la voie
    /// locale, et la reponse suit la langue de la transcription et non celle de l'interface.
    /// Ces invites ne sont pas des textes d'interface : elles restent en anglais et ne sont
    /// jamais traduites, faute de quoi les marqueurs traduits ne seraient plus reconnus a
    /// la lecture de la reponse.
    private func completeExternally(_ request: IntelligencePrompts.Request) async throws -> String
    {
        let configuration = settings.externalIntelligence
        guard configuration.isEnabled else {
            throw TranscriberError.modelUnavailable(LocalIntelligence.availability.explanation)
        }
        return try await ExternalIntelligence(configuration: configuration).complete(request)
    }

    /// Aller-retour minuscule pour verifier la configuration du service externe.
    ///
    /// Un reglage d'analyse ne se verifie autrement qu'en lançant une analyse complete sur un
    /// vrai fichier : plusieurs dizaines de secondes pour apprendre qu'une commande est
    /// absente ou qu'un modele n'est pas installe.
    func testExternalService() async throws -> String {
        let request = IntelligencePrompts.Request(
            instructions: "You answer in one very short sentence.",
            prompt: "Reply with the single word: ready.")
        let answer = try await completeExternally(request)
        return answer.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Meme garde que la voie locale contre la reponse qui recopie la transcription.
    ///
    /// Un modele plus grand deraille moins, mais rien ne l'en empeche, et une transcription
    /// rendue en guise de compte rendu ne se distingue pas d'une panne.
    private func completeExternallyWithoutQuoting(
        _ request: IntelligencePrompts.Request, transcript: String
    ) async throws -> String {
        let first = try await completeExternally(request)
        guard LocalIntelligence.quotesTheTranscript(first, transcript: transcript) else {
            return first
        }
        let second = try await completeExternally(request)
        return LocalIntelligence.quotesTheTranscript(second, transcript: transcript)
            ? first : second
    }

    /// Moteur qui répondra aux analyses, et ce que devient le contenu envoyé, tirés du même
    /// choix.
    ///
    /// Un seul point de décision pour toutes les surfaces : le badge de la barre latérale, la
    /// ligne « Répond : » des panneaux et la feuille des noms lisent `privacy`, et ne peuvent
    /// plus dire « rien ne quitte le Mac » pendant que la transcription part chez un éditeur.
    var analysisRoute: AnalysisEngine.Route {
        AnalysisEngine.resolve(
            configuration: settings.externalIntelligence,
            systemAvailability: LocalIntelligence.availability)
    }

    /// Moteur qui repondra aux analyses, reglage compris.
    ///
    /// Un seul point de decision pour les quatre fonctions : sans cela, le meme reglage
    /// vaudrait pour le resume et pas pour le compte rendu, ce qui ne se voit pas.
    var analysisEngine: AnalysisEngine { analysisRoute.engine }

    func summarize(_ document: DocumentModel) async throws -> String {
        guard let value = document.document else { return "" }
        switch analysisEngine {
        case .systemModel:
            return try await LocalIntelligence().summarize(value)
        case .externalService:
            return try await completeExternally(
                IntelligencePrompts.summary(
                    transcript: LocalIntelligence().transcriptText(
                        value, limit: LocalIntelligence.Budget.summary),
                    language: value.recording.language))
        case .none(let reason):
            throw TranscriberError.modelUnavailable(reason)
        }
    }

    /// Noms des locuteurs déduits du contenu. Comme le résumé, le modèle local passe en
    /// premier ; le service externe ne prend le relais que si l'utilisateur l'a activé, et
    /// seulement sur son clic.
    func identifySpeakerNames(_ document: DocumentModel, candidates: [String]) async throws
        -> [SpeakerNameInference.Proposal]
    {
        guard let value = document.document else { return [] }
        switch analysisEngine {
        case .systemModel:
            return try await LocalIntelligence().identifySpeakerNames(value, candidates: candidates)
        case .externalService:
            let labels = SpeakerNameInference.labels(for: value)
            guard !labels.isEmpty else { return [] }
            let transcript = SpeakerNameInference.transcript(
                value, labels: labels, limit: LocalIntelligence.Budget.speakerNames)
            let answer = try await completeExternally(
                IntelligencePrompts.speakerNames(
                    transcript: transcript, labels: labels.map(\.label), candidates: candidates))
            let parsed = SpeakerNameInference.parse(answer, labels: Set(labels.map(\.label)))
            return SpeakerNameInference.proposals(
                from: parsed, labels: labels, transcript: transcript, candidates: candidates)
        case .none(let reason):
            throw TranscriberError.modelUnavailable(reason)
        }
    }

    func digest(_ document: DocumentModel) async throws -> LocalIntelligence.MeetingDigest {
        guard let value = document.document else { return .init() }
        switch analysisEngine {
        case .systemModel:
            return try await LocalIntelligence().digest(value)
        case .externalService:
            // Mêmes horodatages et même budget que la voie locale : l'invite demande de citer
            // un instant, une transcription sans horodatage rendrait cette consigne impossible
            // à suivre et les citations cliquables ne fonctionneraient que sur un des deux
            // chemins, sans que rien ne l'explique.
            let transcript = LocalIntelligence().transcriptText(
                value, limit: LocalIntelligence.Budget.digest, includeTimecodes: true)
            let answer = try await completeExternallyWithoutQuoting(
                IntelligencePrompts.digest(
                    transcript: transcript, language: value.recording.language),
                transcript: transcript)
            return LocalIntelligence.parseDigest(answer)
        case .none(let reason):
            throw TranscriberError.modelUnavailable(reason)
        }
    }

    /// Reponse a une question, les tours precedents du fil compris.
    func answer(question: String, in document: DocumentModel, history: [ChatMessage] = [])
        async throws -> String
    {
        guard let value = document.document else { return "" }
        switch analysisEngine {
        case .systemModel:
            return try await LocalIntelligence().answer(
                question: question, in: value, history: history)
        case .externalService:
            // Meme langue de redaction que la voie locale : celle de la question, a defaut
            // celle du fichier. Une question est un echange avec l'utilisateur, pas un
            // document tire de la transcription, mais la langue doit etre nommee pour que le
            // modele la suive. Meme partage du budget aussi : l'historique se prend sur la
            // transcription, il ne s'y ajoute pas.
            let recalled = LocalIntelligence.recalled(history)
            let transcript = LocalIntelligence().transcriptText(
                value, limit: LocalIntelligence.Budget.answer - recalled.count,
                includeTimecodes: true)
            return try await completeExternallyWithoutQuoting(
                IntelligencePrompts.answer(
                    question: question, transcript: transcript, history: recalled,
                    language: LocalIntelligence.answerLanguage(for: question, in: value)),
                transcript: transcript)
        case .none(let reason):
            throw TranscriberError.modelUnavailable(reason)
        }
    }

    // MARK: - Reglages avances

    /// VOX-06 : effet du seuil de similarite sur le fichier selectionne.
    func previewSimilarity() -> VoiceLibrary.ThresholdPreview? {
        guard let library = voiceLibrary, let id = selection else { return nil }
        return try? library.preview(recordingId: id, threshold: Float(settings.similarityThreshold))
    }

    func addScript(_ script: PostProcessingScript) {
        settings.postProcessingScripts.append(script)
    }

    func removeScript(_ script: PostProcessingScript) {
        settings.postProcessingScripts.removeAll { $0.id == script.id }
    }

    func setScript(_ script: PostProcessingScript, enabled: Bool) {
        guard let index = settings.postProcessingScripts.firstIndex(where: { $0.id == script.id })
        else { return }
        settings.postProcessingScripts[index].isEnabled = enabled
    }

    /// Thème de toute l'application, alertes, panneaux d'ouverture et barre des menus
    /// compris : `preferredColorScheme` ne couvrait que les fenêtres qui le posaient.
    func applyAppearance() {
        switch settings.theme {
        case .system: NSApp?.appearance = nil
        case .light: NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp?.appearance = NSAppearance(named: .darkAqua)
        }
    }

    // MARK: - Export par lot (EXP-12)

    /// Exporte les enregistrements donnes dans un dossier, un fichier par transcription.
    func exportBatch(
        recordingIds: [Int64], format: ExportFormat, options: ExportOptions = .default,
        template: TemplateExporter.Template? = nil, to directory: URL,
        existingFiles: ExistingFilePolicy = .keep
    ) -> String {
        guard let store else { return "" }
        let documents = recordingIds.compactMap { try? store.loadDocument(recordingId: $0) }
            .compactMap { $0 }
        guard !documents.isEmpty else { return String(localized: "No transcripts to export.") }
        do {
            let urls = try TranscriptExporter.exportBatch(
                documents, format: format, options: options, to: directory, template: template,
                existingFiles: existingFiles)
            return String(localized: "Files exported: \(urls.count).")
        } catch {
            return error.localizedDescription
        }
    }

    /// Exporte la sélection, ou à défaut ce qui est listé.
    ///
    /// Le menu promet « la sélection » et exportait tout le dossier visible : quelqu'un qui
    /// livre trois entretiens à un client écrivait dans son dossier de livraison toutes les
    /// transcriptions terminées de la bibliothèque, sans que rien ne le signale.
    func exportVisibleRecordings(format: ExportFormat) {
        let selected = selectedRecordingIds.isEmpty
            ? (selection.map { [$0] } ?? [])
            : Array(selectedRecordingIds)
        let candidates = selected.isEmpty
            ? visibleRecordings
            : visibleRecordings.filter { $0.id.map(selected.contains) ?? false }
        let ids = candidates.filter { $0.status == .done }.compactMap(\.id)
        guard !ids.isEmpty, let store else {
            alert = AlertItem(
                title: String(localized: "Batch Export"),
                message: String(localized: "No finished transcript is selected."))
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = String(localized: "Export Here")
        guard panel.runModal() == .OK, let url = panel.url else { return }

        // Un fichier homonyme déjà présent dans le dossier était remplacé sans un mot : une
        // note écrite à la main, une livraison précédente. On demande.
        let documents = ids.compactMap { try? store.loadDocument(recordingId: $0) }
        let existing = TranscriptExporter.existingFiles(for: documents, format: format, in: url)
        var policy = ExistingFilePolicy.keep
        if !existing.isEmpty {
            switch askAboutExistingFiles(existing, in: url) {
            case .replace: policy = .replace
            case .keepBoth: policy = .keep
            case .cancel: return
            }
        }
        let message = exportBatch(recordingIds: ids, format: format, to: url, existingFiles: policy)
        alert = AlertItem(title: String(localized: "Batch Export"), message: message)
    }

    private enum ExistingFilesChoice { case replace, keepBoth, cancel }

    private func askAboutExistingFiles(_ files: [URL], in folder: URL) -> ExistingFilesChoice {
        let names = files.prefix(5).map(\.lastPathComponent).joined(separator: "\n")
        let more = files.count > 5 ? "\n…" : ""
        let alert = NSAlert()
        alert.messageText = String(
            localized: "Files with the same name already exist in “\(folder.lastPathComponent)”: \(files.count)")
        alert.informativeText =
            names + more + "\n\n"
            + String(
                localized:
                    "Replace overwrites these files. Keep Both leaves them untouched and numbers the new files.")
        alert.addButton(withTitle: String(localized: "Keep Both"))
        alert.addButton(withTitle: String(localized: "Replace"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .keepBoth
        case .alertSecondButtonReturn: return .replace
        default: return .cancel
        }
    }

    // MARK: - Recherche

    func runSearch() {
        searchTask?.cancel()
        let query = searchText
        guard let store, query.trimmingCharacters(in: .whitespaces).count >= 2 else {
            searchResults = []
            return
        }
        isSearching = true
        searchTask = Task {
            let results = (try? store.search(query)) ?? []
            guard !Task.isCancelled else { return }
            self.searchResults = results
            self.isSearching = false
        }
    }

    func search(filters: SearchFilters) -> [SearchHit] {
        guard let store else { return [] }
        return (try? store.search(filters: filters)) ?? []
    }

    /// Enregistrements trouvés par leurs notes libres.
    ///
    /// Séparés des passages : une note ne se situe nulle part dans l'audio, cliquer dessus
    /// ouvre le fichier sans déplacer la lecture.
    func searchNotes(_ query: String) -> [NoteHit] {
        guard let store else { return [] }
        return (try? store.searchNotes(query)) ?? []
    }

    func filterOptions() -> (languages: [String], speakers: [String]) {
        (try? store?.filterOptions()) ?? ([], [])
    }

    /// La langue vient du filtre de l'ecran de recherche, jamais du reglage de langue de
    /// transcription : ce dernier decrit la langue des fichiers, pas celle de la question.
    /// Sans argument, `SemanticIndex` detecte la langue de la requete parmi les partitions
    /// reellement indexees.
    func semanticSearch(_ filters: SearchFilters) throws -> [SemanticIndex.Result] {
        guard let store else { return [] }
        return try SemanticIndex(store: store)
            .search(filters.query, filters: filters, language: filters.language)
    }

    func open(hit: SearchHit) {
        selection = hit.recordingId
        pendingSeek = (hit.recordingId, hit.start)
    }

    // MARK: - Notifications (UI-05)

    /// Poste une annonce décidée par le cœur.
    private func notify(_ notice: JobNotice) {
        guard settings.notifyOnCompletion else { return }
        let title: String
        let body: String
        switch notice.kind {
        case .succeeded:
            title = String(localized: "Transcription complete")
            body = notice.title
        case .failed(let reason):
            // Un échec sans sa raison oblige à rouvrir l'application pour savoir s'il faut
            // réessayer ou convertir le fichier.
            title = String(localized: "Transcription failed")
            body = "\(notice.title)\n\(reason)"
        case .batchFinished(let succeeded, let failed):
            title = String(localized: "Batch finished")
            body =
                failed == 0
                ? String(localized: "\(succeeded) transcripts are ready.")
                : String(localized: "\(succeeded) ready, \(failed) failed.")
        }
        AppNotifications.post(title: title, body: body, recordingId: notice.recordingId)
    }

    func requestNotificationPermission() {
        AppNotifications.requestAuthorization()
    }

    /// Ouvre l'enregistrement désigné par une notification cliquée.
    func revealRecording(id: Int64) {
        guard recordings.contains(where: { $0.id == id }) else { return }
        sidebarSelection = .library
        selection = id
    }
}

/// Cause d'un démarrage impossible, et ce que l'utilisateur peut y faire.
struct StartupProblem: Equatable {
    let message: String
    let suggestion: String?
    /// Réessayer peut suffire : disque à rebrancher, place à libérer.
    let canRetry: Bool
    /// Emplacement de la bibliothèque concernée, pour l'afficher dans le Finder.
    let path: String?

    init(_ error: Error) {
        if let opening = error as? DatabaseOpeningError {
            message = opening.errorDescription ?? opening.localizedDescription
            suggestion = opening.recoverySuggestion
            canRetry = opening.canRetry
            path = opening.path
        } else {
            message = error.localizedDescription
            suggestion = nil
            canRetry = true
            path = nil
        }
    }
}

/// Réglages avec lesquels les moteurs ont été construits.
struct EngineConfiguration: Equatable {
    let modelId: String
    let computeUnits: String

    init(_ settings: AppSettings) {
        modelId = settings.defaultASRModel
        computeUnits = settings.computeUnitsName
    }
}

/// Passage de la durée de conservation de l'audio.
struct RetentionRun: Equatable {
    let date: Date
    let report: AudioRetentionReport?
    let failure: String?
}
