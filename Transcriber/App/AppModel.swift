import Foundation
import Observation
import SwiftUI
import GRDB
import TranscriberCore
import UserNotifications

/// État global de l'application : bibliothèque, file d'attente, moteurs.
@MainActor
@Observable
final class AppModel {

    // MARK: - Infrastructure

    let settings: AppSettings
    private(set) var workspace: Workspace
    private(set) var store: LibraryStore?
    private(set) var pipeline: TranscriptionPipeline?
    private(set) var jobQueue: JobQueue?
    private(set) var startupError: String?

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

    /// Commande de lecture envoyée par les menus à la vue de détail.
    enum PlaybackCommand: Equatable {
        case toggle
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

    private var observationTask: Task<Void, Never>?
    private var queueTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var folderWatcher: FolderWatcher?
    private var pedal: FootPedalController?

    // MARK: - Initialisation

    init(settings: AppSettings = AppSettings()) {
        self.settings = settings
        self.workspace = settings.workspace
        start()
    }

    private func start() {
        // Repose avant toute construction de moteur : l'ordre compte, le verrou doit etre
        // en place avant que FluidAudio ne touche un chargeur.
        ModelCatalog.setDownloadsAllowed(settings.allowModelDownloads)
        do {
            try workspace.prepare()
            let database = try AppDatabase.open(at: workspace.databaseURL)
            let store = LibraryStore(database: database)
            self.store = store

            let pipeline = TranscriptionPipeline(
                store: store,
                workspace: workspace,
                transcriptionEngine: ParakeetEngine(
                    modelId: settings.defaultASRModel, computeUnits: settings.computeUnits),
                diarizationEngine: FluidDiarizationEngine(computeUnits: settings.computeUnits))
            self.pipeline = pipeline
            let queue = JobQueue(pipeline: pipeline, store: store)
            self.jobQueue = queue

            observeLibrary(store)
            observeQueue(queue)
            restoreInterruptedWork(store)
            restoreAbandonedRecordings()
            startWatchingIfNeeded()
            // Relevé au démarrage seulement si la fonction est autorisée : lancer un
            // processus pour un réglage éteint ne renseignerait personne.
            if settings.allowStreamImport { refreshDownloader() }
            configurePedal()
            if settings.automaticCallRecording { setAutomaticCallRecording(true) }
        } catch {
            startupError = error.localizedDescription
        }
    }

    private func observeLibrary(_ store: LibraryStore) {
        observationTask?.cancel()
        observationTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await values in store.observeRecordings() {
                    self.recordings = values
                }
            } catch {
                self.alert = AlertItem(
                    title: String(localized: "Library unavailable"),
                    message: error.localizedDescription)
            }
        }
    }

    private func observeQueue(_ queue: JobQueue) {
        queueTask?.cancel()
        queueTask = Task { [weak self] in
            guard let self else { return }
            for await items in await queue.events() {
                self.jobs = items
                // La décision « quoi annoncer » vit dans le cœur, où elle est testable :
                // la file republie sa liste entière à chaque battement, et un échec doit
                // s'annoncer autant qu'une réussite.
                for notice in self.noticeReducer.notices(for: items) {
                    self.notify(notice)
                }
                // Une anomalie qui n'a pas fait échouer la transcription, comme un export
                // automatique impossible, se voit ici : elle ne remplit pas la colonne
                // d'erreur, qui dirait à tort que le fichier a échoué.
                for item in items {
                    guard case .running(let progress) = item.state,
                        let warning = progress.warning, warning != self.lastProcessingWarning
                    else { continue }
                    self.lastProcessingWarning = warning
                    self.alert = AlertItem(
                        title: String(localized: "Automatic export failed"), message: warning)
                }
            }
        }
    }

    private var noticeReducer = JobNoticeReducer()
    /// Dernière anomalie signalée, pour ne pas rouvrir la même alerte à chaque battement.
    private var lastProcessingWarning: String?

    /// Au lancement, un fichier laissé « en traitement » par une interruption est proposé
    /// à la reprise plutôt que perdu (critère d'acceptation 8).
    private func restoreInterruptedWork(_ store: LibraryStore) {
        guard let interrupted = try? store.allRecordings().filter({ $0.status == .processing }),
            !interrupted.isEmpty
        else { return }
        for var recording in interrupted {
            recording.status = .pending
            try? store.update(recording)
        }
        interruptedRecordings = interrupted
        presentResumePrompt = !interrupted.isEmpty
    }

    var interruptedRecordings: [Recording] = []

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
    /// enregistrements abandonnés, s'il y en a.
    func finishResumePrompt() {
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
    func importRecording(_ result: RecordingResult) {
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
            if settings.autoStartProcessing { enqueue(recording) }
        } catch {
            alert = AlertItem(
                title: String(localized: "Import failed"), message: error.localizedDescription)
        }
    }

    func importFiles(_ urls: [URL]) {
        guard let store else { return }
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

    func enqueue(_ recording: Recording) {
        guard let jobQueue, let id = recording.id else { return }
        var options = settings.processingOptions
        options.resume = true
        Task { await jobQueue.enqueue(recordingId: id, title: recording.title, options: options) }
    }

    func enqueueAll(_ recordings: [Recording]) {
        for recording in recordings { enqueue(recording) }
    }

    /// Met en file un lot désigné dans la bibliothèque, dans l'ordre reçu.
    func enqueue(recordingIds: [Int64]) {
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
        guard let jobQueue else { return }
        Task { await jobQueue.clearFinished() }
    }

    func moveJob(_ recordingId: Int64, to index: Int) {
        guard let jobQueue else { return }
        Task { await jobQueue.move(recordingId: recordingId, to: index) }
    }

    /// DIA-14 · Relance la diarisation seule sur le fichier courant.
    func rediarize(recordingId: Int64, options: DiarizationOptions) {
        guard let pipeline else { return }
        var processingOptions = settings.processingOptions
        processingOptions.diarization = options
        Task {
            do {
                try await pipeline.rediarize(
                    recordingId: recordingId, options: processingOptions, progress: { _ in })
            } catch {
                self.alert = AlertItem(
                    title: String(localized: "Diarization failed"),
                    message: error.localizedDescription)
            }
        }
    }

    func job(for recordingId: Int64) -> JobItem? {
        jobs.first { $0.recordingId == recordingId }
    }

    // MARK: - Bibliothèque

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
            let tag = try store.createTag(name: trimmed)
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
        for id in recordingIds {
            do {
                try store.deleteRecording(id: id, workspace: workspace)
            } catch {
                alert = AlertItem(
                    title: String(localized: "Delete failed"), message: error.localizedDescription)
            }
        }
        if !selectedRecordingIds.isDisjoint(with: removed) {
            // Laisser la sélection vide obligerait à recliquer avant de pouvoir supprimer la
            // ligne suivante, et viderait le volet de détail à chaque suppression.
            selectedRecordingIds = successor.map { [$0] } ?? []
        }
        // Les badges de dossiers et d'etiquettes sont des instantanes : sans ce rappel,
        // ils continuent de compter un enregistrement qui n'existe plus.
        refreshOrganisation()
    }

    func rename(recordingId: Int64, title: String) {
        // Un titre vide donnerait une ligne sans nom dans la bibliotheque et un nom de
        // fichier d'export sans base.
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let store, var recording = try? store.recording(id: recordingId) else { return }
        recording.title = trimmed
        try? store.update(recording)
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

    /// Moteur qui repondra aux analyses, reglage compris.
    ///
    /// Un seul point de decision pour les quatre fonctions : sans cela, le meme reglage
    /// vaudrait pour le resume et pas pour le compte rendu, ce qui ne se voit pas.
    var analysisEngine: AnalysisEngine {
        AnalysisEngine.choice(
            externalIsEnabled: settings.externalIntelligence.isEnabled,
            systemAvailability: LocalIntelligence.availability)
    }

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

    /// PRI-03 : suppression des audios anciens, transcriptions conservees.
    func purgeOldAudio() -> String {
        guard let store, settings.purgeAudioAfterDays > 0 else {
            return String(localized: "No retention period is set.")
        }
        do {
            let count = try store.purgeAudio(
                olderThan: settings.purgeAudioAfterDays, workspace: workspace)
            return String(localized: "Audio files deleted: \(count). Transcripts were kept.")
        } catch {
            return error.localizedDescription
        }
    }

    /// SET-02 : deplacement de l'archive complete.
    func moveWorkspace(to newRoot: URL) -> String {
        let previous = workspace
        do {
            let moved = try previous.move(to: newRoot)
            settings.workspacePath = moved.root.path
            restart(with: moved, previous: previous)
            return String(localized: "Workspace moved to \(moved.root.path).")
        } catch {
            return error.localizedDescription
        }
    }

    /// EDI-05 : pedale de transcription.
    func configurePedal() {
        pedal?.stop()
        pedal = nil
        guard settings.pedalEnabled else { return }
        let controller = FootPedalController(mapping: settings.pedalMapping) { [weak self] action, pressed in
            guard pressed else { return }
            Task { @MainActor in
                switch action {
                case .play: self?.playbackCommand = .toggle
                case .pause: self?.playbackCommand = .toggle
                case .rewind: self?.playbackCommand = .skip(-3)
                case .forward: self?.playbackCommand = .skip(3)
                }
            }
        }
        controller.start()
        pedal = controller
    }

    private func restart(with newWorkspace: Workspace, previous: Workspace) {
        observationTask?.cancel()
        queueTask?.cancel()
        workspace = newWorkspace
        start()
        if let store { try? newWorkspace.repointRecordings(store, from: previous) }
    }

    // MARK: - Export par lot (EXP-12)

    /// Exporte les enregistrements donnes dans un dossier, un fichier par transcription.
    func exportBatch(
        recordingIds: [Int64], format: ExportFormat, options: ExportOptions = .default,
        template: TemplateExporter.Template? = nil, to directory: URL
    ) -> String {
        guard let store else { return "" }
        let documents = recordingIds.compactMap { try? store.loadDocument(recordingId: $0) }
            .compactMap { $0 }
        guard !documents.isEmpty else { return String(localized: "No transcripts to export.") }
        do {
            let urls = try TranscriptExporter.exportBatch(
                documents, format: format, options: options, to: directory, template: template)
            return String(localized: "Files exported: \(urls.count).")
        } catch {
            return error.localizedDescription
        }
    }

    /// Ouvre un selecteur de dossier puis exporte la selection courante.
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
        guard !ids.isEmpty else {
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
        let message = exportBatch(recordingIds: ids, format: format, to: url)
        alert = AlertItem(title: String(localized: "Batch Export"), message: message)
    }

    // MARK: - Enregistrement

    /// Porte par le modele d'application et non par la vue : quitter le volet « Enregistrer »
    /// detruisait sa vue, donc son @State, donc la session, sans jamais appeler stop().
    /// Le fichier n'etait alors ni vide ni referme, et l'enregistrement disparaissait
    /// sans qu'aucun ecran ne le signale.
    let recorder = RecordingModel()

    /// Vrai des qu'une capture tourne, quelle que soit la surface qui l'a lancee.
    var isRecordingAnywhere: Bool { recorder.isRecording || isMenuBarRecording }

    /// Referme proprement la capture en cours avant que l'application ne quitte.
    ///
    /// Sans cela, ⌘Q pendant un entretien laissait le fichier ouvert : l'audio restait sur
    /// le disque, mais son en-tête annonçait une longueur nulle et rien en base ne signalait
    /// son existence. La reprise au lancement suivant le retrouve désormais, mais un arrêt
    /// propre vaut mieux qu'une réparation : il verse l'enregistrement en bibliothèque avec
    /// sa durée exacte.
    func finishRecordingBeforeQuitting() async {
        if isMenuBarRecording { await stopMenuBarRecording() }
        if recorder.isRecording, let result = await recorder.stop() { importRecording(result) }
    }

    // MARK: - Enregistrement depuis la barre des menus (REC-06, REC-08)

    private(set) var isMenuBarRecording = false
    private(set) var menuBarElapsed: Double = 0
    private var menuBarSession: RecordingSession?
    private var menuBarTimer: Task<Void, Never>?
    private var microphoneMonitor: MicrophoneActivityMonitor?

    /// Anomalie relevee pendant une capture lancee depuis la barre des menus.
    private(set) var menuBarWarning: String?
    private var menuBarWatch: Task<Void, Never>?

    func startMenuBarRecording(sources: CaptureSources) async {
        // Deux sessions concurrentes sur le meme micro produisaient deux fichiers rivaux :
        // la barre des menus et le volet « Enregistrer » partagent desormais le meme verrou.
        guard !isRecordingAnywhere else { return }
        // Meme nom par defaut que la fenetre d'enregistrement : horodatage fige, sans
        // convention de langue ni calendrier local, et nom de fichier assaini.
        let destination = workspace.recordingsDirectory
            .appendingPathComponent(RecordingNaming.defaultFileName() + ".wav")

        let session = RecordingSession(destination: destination, sources: sources)
        do {
            try await session.start()
            menuBarSession = session
            isMenuBarRecording = true
            menuBarWarning = nil
            watchMenuBarCapture(session, sources: sources)
            let started = Date()
            menuBarTimer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    self?.menuBarElapsed = Date().timeIntervalSince(started)
                }
            }
        } catch {
            alert = AlertItem(
                title: String(localized: "Recording failed"), message: error.localizedDescription)
        }
    }

    func stopMenuBarRecording() async {
        guard let session = menuBarSession else { return }
        menuBarTimer?.cancel()
        menuBarWatch?.cancel()
        isMenuBarRecording = false
        menuBarElapsed = 0
        menuBarSession = nil
        do {
            importRecording(try await session.stop())
        } catch {
            // Une ecriture qui a echoue en cours de route rend le fichier tronque : sans
            // cette alerte, la barre des menus se contentait de ne rien importer.
            alert = AlertItem(
                title: String(localized: "Recording failed"), message: error.localizedDescription)
        }
        menuBarWarning = nil
    }

    /// Une capture sans fenetre n'a aucun vumetre pour trahir un micro muet ou un flux mort :
    /// on releve donc les diagnostics et on les remonte dans le menu.
    private func watchMenuBarCapture(_ session: RecordingSession, sources: CaptureSources) {
        menuBarWatch?.cancel()
        menuBarWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                let report = await session.captureDiagnostics
                guard let self, self.isMenuBarRecording else { return }
                var problems: [String] = []
                if sources.microphone, report.microphoneRecoveryFailed {
                    problems.append(
                        String(
                            localized:
                                "The microphone was lost and could not be resumed. Recording continues without it."
                        ))
                } else if sources.microphone, !report.microphoneCarriesSignal,
                    report.microphoneFrames == 0
                {
                    problems.append(
                        String(
                            localized:
                                "The microphone is not delivering any samples. Check the selected device."
                        ))
                }
                if sources.systemAudio, let failure = report.systemFailure {
                    problems.append(
                        String(
                            format: String(localized: "System audio capture stopped: %@"), failure))
                }
                self.menuBarWarning = problems.isEmpty ? nil : problems.joined(separator: " · ")
            }
        }
    }

    /// REC-06 · Surveille l'usage du micro par une autre application.
    func setAutomaticCallRecording(_ enabled: Bool) {
        settings.automaticCallRecording = enabled
        microphoneMonitor?.stop()
        microphoneMonitor = nil
        guard enabled else { return }
        let monitor = MicrophoneActivityMonitor { [weak self] inUse in
            Task { @MainActor in
                guard let self else { return }
                if inUse, !self.isMenuBarRecording {
                    await self.startMenuBarRecording(sources: .both)
                } else if !inUse, self.isMenuBarRecording {
                    await self.stopMenuBarRecording()
                }
            }
        }
        monitor.start()
        microphoneMonitor = monitor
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

    /// Avancement de l'indexation sémantique, de 0 à 1.
    private(set) var indexingProgress: Double = 0

    /// Construit l'index sémantique de tous les enregistrements terminés.
    ///
    /// Le calcul est synchrone et long : laisse sur le fil principal, il figeait la fenetre
    /// et empechait meme la roue d'avancement de tourner. La facade prend l'instantane des
    /// identifiants, le calcul part sur l'executeur cooperatif.
    func buildSemanticIndex() async -> String {
        guard let store else { return "" }
        let ids = recordings.filter { $0.status == .done }.compactMap(\.id)
        indexingProgress = 0
        let outcome = await Self.indexAll(store: store, recordingIds: ids) { [weak self] fraction in
            Task { @MainActor in self?.indexingProgress = fraction }
        }
        indexingProgress = 0
        if outcome.failures > 0 {
            return String(
                localized:
                    "Passages indexed: \(outcome.total). Files in an unsupported language: \(outcome.failures)."
            )
        }
        return String(localized: "Passages indexed: \(outcome.total).")
    }

    private nonisolated static func indexAll(
        store: LibraryStore, recordingIds: [Int64],
        progress: @Sendable @escaping (Double) -> Void
    ) async -> (total: Int, failures: Int) {
        let index = SemanticIndex(store: store)
        var total = 0
        var failures = 0
        for (position, id) in recordingIds.enumerated() {
            if Task.isCancelled { break }
            do {
                total += try index.index(recordingId: id)
            } catch {
                failures += 1
            }
            progress(Double(position + 1) / Double(max(recordingIds.count, 1)))
            await Task.yield()
        }
        return (total, failures)
    }

    func open(hit: SearchHit) {
        selection = hit.recordingId
        pendingSeek = (hit.recordingId, hit.start)
    }

    // MARK: - Surveillance de dossier (IMP-07)

    func startWatchingIfNeeded() {
        folderWatcher?.stop()
        folderWatcher = nil
        guard let path = settings.watchedFolderPath, !path.isEmpty else { return }
        let watcher = FolderWatcher(url: URL(fileURLWithPath: path)) { [weak self] urls in
            Task { @MainActor in self?.importFiles(urls) }
        }
        do {
            try watcher.start()
            folderWatcher = watcher
        } catch {
            alert = AlertItem(
                title: String(localized: "Folder watching failed"),
                message: error.localizedDescription)
        }
    }

    // MARK: - Notifications (UI-05)

    /// Poste une annonce décidée par le cœur.
    private func notify(_ notice: JobNotice) {
        guard settings.notifyOnCompletion else { return }
        let content = UNMutableNotificationContent()
        switch notice.kind {
        case .succeeded:
            content.title = String(localized: "Transcription complete")
            content.body = notice.title
        case .failed(let reason):
            // Un échec sans sa raison oblige à rouvrir l'application pour savoir s'il faut
            // réessayer ou convertir le fichier.
            content.title = String(localized: "Transcription failed")
            content.body = "\(notice.title)\n\(reason)"
        case .batchFinished(let succeeded, let failed):
            content.title = String(localized: "Batch finished")
            content.body =
                failed == 0
                ? String(localized: "\(succeeded) transcripts are ready.")
                : String(localized: "\(succeeded) ready, \(failed) failed.")
        }
        if let id = notice.recordingId { content.userInfo = ["recordingId": id] }

        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { status in
            switch status.authorizationStatus {
            case .authorized, .provisional:
                center.add(
                    UNNotificationRequest(
                        identifier: UUID().uuidString, content: content, trigger: nil))
            case .notDetermined:
                // Le réglage est actif par défaut : sans cette demande, l'autorisation
                // restait indéterminée et rien n'était jamais notifié, case cochée.
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    guard granted else { return }
                    center.add(
                        UNNotificationRequest(
                            identifier: UUID().uuidString, content: content, trigger: nil))
                }
            default:
                return
            }
        }
    }

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Ouvre l'enregistrement désigné par une notification cliquée.
    func revealRecording(id: Int64) {
        guard recordings.contains(where: { $0.id == id }) else { return }
        sidebarSelection = .library
        selection = id
    }
}
