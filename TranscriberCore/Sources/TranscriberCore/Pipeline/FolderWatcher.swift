import CoreServices
import Foundation
import OSLog

/// Surveillance d'un dossier : tout nouveau fichier déposé est signalé pour traitement (IMP-07).
///
/// Trois manques faisaient perdre des enregistrements sans un mot. Les fichiers arrivés
/// pendant que l'application était fermée étaient rangés parmi les fichiers connus au
/// lancement suivant, donc jamais importés : la liste des fichiers déjà traités est
/// désormais gardée d'une session à l'autre. Un fichier écrit en direct pendant plus d'une
/// demi-heure (Audio Hijack, OBS) était abandonné, même une fois terminé : il est désormais
/// attendu tant qu'il grandit. Et les sous-dossiers, où certains logiciels rangent chaque
/// séance, n'étaient pas vus : la surveillance passe par FSEvents, qui couvre toute
/// l'arborescence.
///
/// La récursion a deux garde-fous. L'espace de travail n'est jamais parcouru : logé dans le
/// dossier surveillé (espace déplacé dans Documents, dossier parent choisi), il voyait chaque
/// traitement y écrire des WAV que la surveillance importait, puis traitait, et qui en
/// produisaient d'autres, sans fin. Et un événement ne relit que ce qu'il désigne : relire
/// toute l'arborescence à chaque écriture dans un enregistrement en cours occupait un cœur
/// pendant des heures sur un gros dossier.
public final class FolderWatcher: @unchecked Sendable {

    /// Raison pour laquelle la surveillance ne peut pas démarrer, ou s'arrête.
    ///
    /// Un seul message, « dossier illisible », couvrait un dossier supprimé comme un accès
    /// refusé : l'utilisateur ne savait pas s'il devait choisir un autre dossier ou ouvrir
    /// les réglages de confidentialité de macOS.
    public enum Failure: LocalizedError, Sendable, Equatable {
        /// Le dossier n'existe plus : supprimé, renommé, déplacé, ou disque débranché.
        case folderMissing(String)
        /// macOS refuse la lecture du dossier à l'application.
        case notPermitted(String)
        /// Autre échec de lecture, avec la raison du système.
        case unreadable(String, String)
        /// Le dossier est dans l'espace de travail : ce que Transcriber y écrit serait importé
        /// de nouveau, sans fin.
        case insideWorkspace(String)

        public var errorDescription: String? {
            switch self {
            case .folderMissing(let path):
                return String(
                    format: NSLocalizedString(
                        "pipeline.watchedFolderMissing", bundle: .module,
                        value:
                            "The watched folder no longer exists: %@. It was moved, renamed or deleted, or its disk is not connected.",
                        comment: "%@: folder path."),
                    path)
            case .notPermitted(let path):
                return String(
                    format: NSLocalizedString(
                        "pipeline.watchedFolderNotPermitted", bundle: .module,
                        value:
                            "Transcriber is not allowed to read the watched folder %@. Allow it in System Settings ▸ Privacy & Security ▸ Files and Folders.",
                        comment: "%@: folder path."),
                    path)
            case .unreadable(let path, let reason):
                return String(
                    format: NSLocalizedString(
                        "pipeline.watchedFolderUnreadable", bundle: .module,
                        value: "The watched folder %1$@ cannot be read: %2$@",
                        comment: "%1$@: folder path. %2$@: reason given by macOS."),
                    path, reason)
            case .insideWorkspace(let path):
                return String(
                    format: NSLocalizedString(
                        "pipeline.watchedFolderInsideWorkspace", bundle: .module,
                        value:
                            "The folder %@ is inside Transcriber's workspace: the files Transcriber writes there would be imported over and over. Choose a folder outside the workspace.",
                        comment: "%@: folder path."),
                    path)
            }
        }
    }

    /// Fichier repéré dont on attend que l'écriture se termine.
    private struct Candidate {
        var size: Int64
        var modifiedAt: Date
        /// Nombre de relevés consécutifs identiques.
        var stableChecks: Int
        var firstSeen: Date

        static func new(at date: Date) -> Candidate {
            Candidate(size: -1, modifiedAt: .distantPast, stableChecks: 0, firstSeen: date)
        }
    }

    /// Ce qui survit d'une session à l'autre : les fichiers déjà traités, relatifs au dossier.
    private struct State: Codable {
        var folder: String
        var known: [String]
    }

    /// Événement FSEvents, chemin tel que le système l'écrit.
    private struct Event {
        let path: String
        let flags: FSEventStreamEventFlags
    }

    /// Relais tenu par le flux FSEvents : il ne retient pas la surveillance, dont la
    /// disparition laisse alors le flux sans destinataire au lieu d'un pointeur pendant.
    private final class Relay: @unchecked Sendable {
        weak var watcher: FolderWatcher?
        init(_ watcher: FolderWatcher) { self.watcher = watcher }
    }

    /// Journal de l'application, joint à un signalement : la surveillance tourne sans
    /// fenêtre, et rien d'autre ne dit après coup si un fichier lui a échappé. Le chemin du
    /// dossier y reste masqué.
    private static let log = Logger(
        subsystem: DiagnosticLog.applicationSubsystem, category: "folder-watch")

    private let url: URL
    private let queue = DispatchQueue(label: "com.boldhouse.transcriber.folderwatcher")
    private let pollInterval: Double
    private let requiredStableChecks: Int
    private let maximumWait: Double
    private let stateURL: URL?
    private let excluded: [URL]
    private let latency: Double
    private let onNewFiles: @Sendable ([URL]) -> Void
    private let onFailure: (@Sendable (Failure) -> Void)?

    // État de l'analyse, touché sur `queue` seulement.
    private var known: Set<String> = []
    private var pending: [String: Candidate] = [:]
    private var isPolling = false
    /// Racine telle que FSEvents l'écrit : liens résolus, `/private/var/…` pour `/var/…`.
    private var eventRoot = ""
    /// Dossiers exclus situés sous la racine, écrits comme la racine de la surveillance.
    private var excludedPaths: [String] = []
    /// Parcours complets de l'arborescence depuis le démarrage.
    private var scans = 0

    // Cycle de vie, protégé par le verrou : `stop()` peut venir de n'importe quel fil.
    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private var stopped = true

    /// - Parameters:
    ///   - pollInterval: intervalle entre deux relevés de taille, en secondes.
    ///   - requiredStableChecks: nombre de relevés identiques avant de signaler un fichier.
    ///   - maximumWait: au-delà, un fichier qui s'écrit encore est relevé moins souvent. Il
    ///     n'est plus abandonné : un enregistrement de plusieurs heures écrit en direct dans
    ///     le dossier doit entrer dans la bibliothèque une fois terminé.
    ///   - stateURL: fichier où garder la liste des fichiers déjà traités. Sans lui, tout ce
    ///     que le dossier contient au démarrage passe pour connu, et un fichier arrivé
    ///     pendant que l'application était fermée n'est jamais importé.
    ///   - excluding: dossiers jamais parcourus, la racine de l'espace de travail d'abord. Un
    ///     espace de travail se reconnaît aussi à son contenu (`Workspace.looksLikeWorkspace`),
    ///     même absent de cette liste.
    ///   - latency: délai de regroupement des événements FSEvents, en secondes.
    ///   - onFailure: appelé une fois si le dossier disparaît en cours de surveillance, qui
    ///     s'arrête alors.
    public init(
        url: URL,
        pollInterval: Double = 1,
        requiredStableChecks: Int = 3,
        maximumWait: Double = 1800,
        stateURL: URL? = nil,
        excluding: [URL] = [],
        latency: Double = 0.5,
        onFailure: (@Sendable (Failure) -> Void)? = nil,
        onNewFiles: @escaping @Sendable ([URL]) -> Void
    ) {
        self.url = url.standardizedFileURL
        self.pollInterval = max(0.01, pollInterval)
        self.requiredStableChecks = max(1, requiredStableChecks)
        self.maximumWait = max(pollInterval, maximumWait)
        self.stateURL = stateURL
        self.excluded = excluding
        self.latency = max(0.01, latency)
        self.onFailure = onFailure
        self.onNewFiles = onNewFiles
    }

    deinit { stop() }

    /// Nombre de parcours complets de l'arborescence depuis le démarrage.
    var fullScanCount: Int { queue.sync { scans } }

    // MARK: - Cycle de vie

    public func start() throws {
        stop()
        do {
            try Self.checkReadable(url)
            try queue.sync {
                scans = 0
                try prepareRoots()
            }
        } catch {
            Self.log.error(
                "Folder watching refused: \(error.localizedDescription, privacy: .private)")
            throw error
        }
        // Les événements sont demandés depuis cet instant, avant le premier parcours : ce qui
        // change pendant qu'il tourne arrive ensuite par FSEvents, rien ne passe entre les deux.
        let since = FSEventsGetCurrentEventId()
        lock.lock()
        stopped = false
        lock.unlock()
        // Le premier parcours tourne sur la file de la surveillance, qui est série : il passe
        // avant tout événement. L'application démarre la surveillance depuis son fil principal,
        // où le parcours d'un gros dossier figeait le lancement.
        queue.async { [weak self] in self?.initialScan() }

        let relay = Relay(self)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(relay).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<Relay>.fromOpaque(info).retain()
                return info
            },
            release: { info in
                guard let info else { return }
                Unmanaged<Relay>.fromOpaque(info).release()
            },
            copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let relay = Unmanaged<Relay>.fromOpaque(info).takeUnretainedValue()
            let list = (Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray)
                as? [String] ?? []
            let events = (0..<count).map { index in
                Event(path: index < list.count ? list[index] : "", flags: flags[index])
            }
            relay.watcher?.handle(events)
        }
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
                | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes)
        guard
            let created = FSEventStreamCreate(
                kCFAllocatorDefault, callback, &context, [url.path] as CFArray, since, latency,
                flags)
        else {
            stop()
            throw Failure.unreadable(url.path, "FSEvents")
        }
        FSEventStreamSetDispatchQueue(created, queue)
        lock.lock()
        stream = created
        lock.unlock()
        FSEventStreamStart(created)
        Self.log.notice("Folder watching started: \(self.url.path, privacy: .private)")
    }

    public func stop() {
        lock.lock()
        let running = stream
        stream = nil
        stopped = true
        lock.unlock()
        guard let running else { return }
        FSEventStreamStop(running)
        FSEventStreamInvalidate(running)
        FSEventStreamRelease(running)
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    /// Qualifie l'échec d'ouverture, au lieu d'un « dossier illisible » unique.
    static func checkReadable(_ url: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            throw Failure.folderMissing(url.path)
        }
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: url.path)
        } catch {
            let nsError = error as NSError
            let posix = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError)
                .flatMap { $0.domain == NSPOSIXErrorDomain ? Int32($0.code) : nil }
            if nsError.code == NSFileReadNoPermissionError || posix == EACCES || posix == EPERM {
                throw Failure.notPermitted(url.path)
            }
            if nsError.code == NSFileReadNoSuchFileError || posix == ENOENT {
                throw Failure.folderMissing(url.path)
            }
            throw Failure.unreadable(url.path, error.localizedDescription)
        }
    }

    /// Racine vue par FSEvents et dossiers exclus, calculés tant que le dossier existe. Un
    /// dossier pris dans un espace de travail est refusé : rien n'y serait signalé sans
    /// réimporter ce que Transcriber écrit.
    private func prepareRoots() throws {
        let root = Self.realPath(url.path) ?? url.path
        var paths: [String] = []
        for folder in excluded {
            let standardized = folder.standardizedFileURL.path
            let excludedRoot = Self.realPath(standardized) ?? standardized
            if root == excludedRoot || root.hasPrefix(excludedRoot + "/") {
                throw Failure.insideWorkspace(url.path)
            }
            if excludedRoot.hasPrefix(root + "/") {
                paths.append(url.path + excludedRoot.dropFirst(root.count))
            }
        }
        if Workspace.enclosingWorkspace(of: url) != nil {
            throw Failure.insideWorkspace(url.path)
        }
        eventRoot = root
        excludedPaths = paths
    }

    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    // MARK: - Analyse

    private func initialScan() {
        guard !isStopped else { return }
        scans += 1
        let current = scan(url)
        let remembered = loadRememberedFiles()
        pending.removeAll()
        isPolling = false
        if let remembered {
            // Ce qui est apparu depuis la dernière session est nouveau ; ce qui a disparu
            // sort de la liste.
            known = remembered.intersection(current)
            let now = Date()
            for path in current.subtracting(remembered) { pending[path] = .new(at: now) }
        } else {
            known = current
        }
        saveState()
        schedulePoll()
    }

    /// Fichiers pris en charge sous `directory`, écrits comme la racine de la surveillance.
    /// Les dossiers cachés, les paquets et l'espace de travail ne sont pas parcourus.
    private func scan(_ directory: URL) -> Set<String> {
        guard
            let enumerator = FileManager.default.enumerator(
                at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }
        var files: Set<String> = []
        while let item = enumerator.nextObject() as? URL {
            let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            if values?.isDirectory == true {
                if isExcluded(item.standardizedFileURL.path) || Workspace.looksLikeWorkspace(at: item) {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard values?.isRegularFile == true, MediaFormats.isSupported(item) else { continue }
            files.insert(item.standardizedFileURL.path)
        }
        return files
    }

    private func isExcluded(_ path: String) -> Bool {
        excludedPaths.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// Vrai pour un chemin sous la racine que la surveillance doit voir : ni caché, ni exclu,
    /// ni rangé dans un paquet ou dans un espace de travail. Pour un dossier, le dossier
    /// lui-même compte ; pour un fichier, ses dossiers parents seulement.
    private func isEligible(_ path: String, isDirectory: Bool) -> Bool {
        let root = url.path
        guard path.hasPrefix(root + "/"), !isExcluded(path) else { return false }
        let components = path.dropFirst(root.count + 1).split(separator: "/")
        guard !components.contains(where: { $0.hasPrefix(".") }) else { return false }
        var current = URL(fileURLWithPath: root, isDirectory: true)
        for component in isDirectory ? components[...] : components.dropLast() {
            current.appendPathComponent(String(component), isDirectory: true)
            if (try? current.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
                || Workspace.looksLikeWorkspace(at: current)
            {
                return false
            }
        }
        return true
    }

    /// Chemin d'événement ramené à la racine telle que la surveillance l'écrit ; nul hors de
    /// la racine.
    private func localPath(forEventPath eventPath: String) -> String? {
        for root in [eventRoot, url.path] where !root.isEmpty {
            if eventPath == root { return url.path }
            if eventPath.hasPrefix(root + "/") { return url.path + eventPath.dropFirst(root.count) }
        }
        return nil
    }

    private func handle(_ events: [Event]) {
        guard !isStopped else { return }
        let rootGone = FSEventStreamEventFlags(
            kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagUnmount)
        if events.contains(where: { $0.flags & rootGone != 0 }) {
            var isDirectory: ObjCBool = false
            if !FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
                || !isDirectory.boolValue
            {
                // Une fois suffit : la surveillance s'arrête plutôt que de relire un chemin
                // qui ne mène plus nulle part. L'arrêt attend la fin de ce rappel, le flux
                // ne se libérant pas sans risque pendant qu'il nous appelle.
                let path = url.path
                queue.async { [weak self] in
                    guard let self, !self.isStopped else { return }
                    self.stop()
                    Self.log.error("Watched folder disappeared, watching stopped")
                    self.onFailure?(.folderMissing(path))
                }
                return
            }
        }

        // Événements perdus ou regroupés par le système : lui seul ne sait plus ce qui a
        // changé, tout est relu.
        let lost = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped)
        let structural = FSEventStreamEventFlags(
            kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
                | kFSEventStreamEventFlagItemRenamed)
        let directory = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)
        let historyDone = FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone)

        var rescanAll = false
        var directories: Set<String> = []
        var files: Set<String> = []
        for event in events where event.flags & historyDone == 0 {
            if event.flags & lost != 0 {
                rescanAll = true
                break
            }
            guard let path = localPath(forEventPath: event.path), path != url.path else {
                continue
            }
            if event.flags & directory != 0 {
                // Un changement d'attributs sur un dossier ne change rien à ce qu'il contient.
                if event.flags & structural != 0 { directories.insert(path) }
            } else {
                files.insert(path)
            }
        }

        let previous = known
        if rescanAll {
            scans += 1
            reconcile(found: scan(url), under: nil)
        } else {
            for path in directories { reconcileDirectory(path) }
            for path in files where !directories.contains(where: { path.hasPrefix($0 + "/") }) {
                reconcileFile(path)
            }
        }
        if known != previous { saveState() }
        schedulePoll()
    }

    /// Relit un dossier créé, déplacé ou supprimé, et ce seul dossier.
    private func reconcileDirectory(_ path: String) {
        var isDirectory: ObjCBool = false
        let found: Set<String>
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
            isDirectory.boolValue, isEligible(path, isDirectory: true)
        {
            found = scan(URL(fileURLWithPath: path, isDirectory: true))
        } else {
            found = []
        }
        reconcile(found: found, under: path + "/")
    }

    /// Un fichier créé ou modifié devient candidat s'il est nouveau ; un fichier supprimé
    /// sort des listes. L'écriture dans un fichier déjà connu ou attendu ne coûte qu'un
    /// relevé : l'attente des fichiers en cours d'écriture est l'affaire des relevés.
    private func reconcileFile(_ path: String) {
        if known.contains(path) || pending[path] != nil {
            if !FileManager.default.fileExists(atPath: path) {
                known.remove(path)
                pending[path] = nil
            }
            return
        }
        let fileURL = URL(fileURLWithPath: path)
        guard MediaFormats.isSupported(fileURL),
            (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
            isEligible(path, isDirectory: false)
        else { return }
        pending[path] = .new(at: Date())
    }

    /// Met les listes à jour d'après ce qu'un parcours a trouvé : sous `prefix` seulement, ou
    /// partout quand il est nul.
    private func reconcile(found: Set<String>, under prefix: String?) {
        func inScope(_ path: String) -> Bool { prefix.map { path.hasPrefix($0) } ?? true }
        known = known.filter { !inScope($0) || found.contains($0) }
        // Un fichier reparti avant d'être signalé cesse d'être attendu.
        pending = pending.filter { !inScope($0.key) || found.contains($0.key) }
        let now = Date()
        for path in found where !known.contains(path) && pending[path] == nil {
            pending[path] = .new(at: now)
        }
    }

    /// L'événement ne dit rien de l'écriture en cours dans un fichier déjà créé : c'est donc
    /// à la surveillance d'aller voir, jusqu'à ce que taille et date de modification se
    /// figent.
    private func schedulePoll() {
        guard !isPolling, !pending.isEmpty, !isStopped else { return }
        isPolling = true
        let now = Date()
        // Un fichier qui s'écrit depuis longtemps est relevé moins souvent : un enregistrement
        // de plusieurs heures n'a pas à réveiller la surveillance chaque seconde.
        let longRunning = pending.values.allSatisfy {
            now.timeIntervalSince($0.firstSeen) > maximumWait
        }
        let delay = longRunning ? pollInterval * 5 : pollInterval
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.poll() }
    }

    private func poll() {
        isPolling = false
        guard !isStopped else { return }
        var ready: [URL] = []

        for (path, candidate) in pending {
            let fileURL = URL(fileURLWithPath: path)
            guard
                let values = try? fileURL.resourceValues(forKeys: [
                    .fileSizeKey, .contentModificationDateKey,
                ]),
                let size = values.fileSize.map(Int64.init),
                let modifiedAt = values.contentModificationDate
            else {
                pending[path] = nil
                continue
            }

            var updated = candidate
            if size == candidate.size, modifiedAt == candidate.modifiedAt {
                updated.stableChecks += 1
            } else {
                updated.size = size
                updated.modifiedAt = modifiedAt
                updated.stableChecks = 0
            }

            // Un fichier créé vide puis rempli passerait pour stable à zéro octet.
            if updated.stableChecks >= requiredStableChecks, size > 0 {
                pending[path] = nil
                known.insert(path)
                ready.append(fileURL)
            } else {
                pending[path] = updated
            }
        }

        if !ready.isEmpty {
            saveState()
            Self.log.notice("New files handed to the import: \(ready.count, privacy: .public)")
            onNewFiles(ready.sorted { $0.path < $1.path })
        }
        schedulePoll()
    }

    // MARK: - Mémoire entre deux sessions

    private func loadRememberedFiles() -> Set<String>? {
        guard let stateURL, let data = try? Data(contentsOf: stateURL),
            let state = try? JSONDecoder().decode(State.self, from: data),
            state.folder == url.path
        else { return nil }
        return Set(state.known.map { url.appendingPathComponent($0).standardizedFileURL.path })
    }

    private func saveState() {
        guard let stateURL else { return }
        let prefix = url.path.hasSuffix("/") ? url.path : url.path + "/"
        let relative = known.compactMap { path in
            path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
        }
        let state = State(folder: url.path, known: relative.sorted())
        // Sans cet état, le lancement suivant ne sait plus quels fichiers ont déjà été
        // importés : l'échec ne bloque rien, mais il doit laisser une trace.
        do {
            let data = try JSONEncoder().encode(state)
            try FileManager.default.createDirectory(
                at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: stateURL, options: .atomic)
        } catch {
            Self.log.error(
                "Watched folder state not saved: \(error.localizedDescription, privacy: .private)")
        }
    }
}
