import Foundation
import GRDB

/// Emplacements de l'archive locale. Rien n'est écrit hors de cet espace de travail (C6),
/// modèles compris : ils vivent dans `Models/` (voir `ModelCatalog`).
///
/// Une exception, qui n'est pas une donnée : macOS tient lui-même un cache de compilation
/// CoreML (`~/Library/Caches/com.boldhouse.transcriber/com.apple.e5rt.e5bundlecache`). Il se
/// reconstruit seul, et le système le purge quand la place manque.
public struct Workspace: Sendable, Hashable {

    /// Identifiant de bundle figé : il porte les préférences, le conteneur, les autorisations TCC
    /// et le trousseau. Le changer après distribution ferait perdre micro, capture et réglages.
    public static let bundleIdentifier = "com.boldhouse.transcriber"

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// Espace de travail par défaut : `~/Library/Application Support/com.boldhouse.transcriber/`.
    public static func `default`() -> Workspace {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return Workspace(root: base.appendingPathComponent(bundleIdentifier, isDirectory: true))
    }

    public var databaseURL: URL { root.appendingPathComponent("library.sqlite") }
    public var mediaDirectory: URL { root.appendingPathComponent("Media", isDirectory: true) }
    public var modelsDirectory: URL { root.appendingPathComponent("Models", isDirectory: true) }
    public var exportsDirectory: URL { root.appendingPathComponent("Exports", isDirectory: true) }
    public var recordingsDirectory: URL { root.appendingPathComponent("Recordings", isDirectory: true) }
    /// Outils externes que l'application installe elle-même, yt-dlp aujourd'hui. Ils vivent
    /// dans l'espace de travail comme le reste : rien n'est écrit ailleurs (C6), et une
    /// archive déplacée emporte ses outils.
    public var toolsDirectory: URL { root.appendingPathComponent("Tools", isDirectory: true) }
    /// Mémoire du dossier surveillé : les fichiers déjà traités, pour qu'un fichier arrivé
    /// pendant que l'application était fermée soit reconnu comme nouveau (`FolderWatcher`).
    public var watchedFolderStateURL: URL { root.appendingPathComponent("watched-folder.json") }

    /// Fichiers de la base : le fichier principal et les deux annexes du mode WAL.
    var databaseFiles: [URL] {
        [databaseURL] + ["-wal", "-shm"].map { URL(fileURLWithPath: databaseURL.path + $0) }
    }

    public func prepare() throws {
        // Un espace rangé sur un disque débranché : créer ses dossiers échouait sur un refus
        // d'autorisation qui accusait les droits de « Volumes », ou, si l'écriture passait,
        // fabriquait une bibliothèque vide sur le disque de démarrage. Le disque absent est
        // nommé avant toute création.
        if let problem = DatabaseOpeningError.locationProblem(for: databaseURL) { throw problem }
        for dir in [
            root, mediaDirectory, modelsDirectory, exportsDirectory, recordingsDirectory,
            toolsDirectory,
        ] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    /// Dossier de travail d'un enregistrement (audio normalisé, artefacts intermédiaires).
    public func directory(forRecording id: Int64) -> URL {
        mediaDirectory.appendingPathComponent("\(id)", isDirectory: true)
    }

    // MARK: - Occupation

    /// Taille occupée par l'archive, détaillée par nature.
    ///
    /// La jauge ne comptait que la base, l'audio et les enregistrements : ni le journal de la
    /// base, ni les modèles, ni les exports, ni les outils. Elle sous-estimait l'espace occupé
    /// de plus d'un gigaoctet.
    public struct Usage: Sendable, Hashable {
        /// Base et son journal (`-wal`, `-shm`).
        public let databaseBytes: Int64
        public let mediaBytes: Int64
        public let recordingsBytes: Int64
        public let modelsBytes: Int64
        /// Exports, outils et tout autre fichier de l'espace de travail.
        public let otherBytes: Int64
        public var totalBytes: Int64 {
            databaseBytes + mediaBytes + recordingsBytes + modelsBytes + otherBytes
        }
    }

    static func logicalSize(of url: URL) -> Int64 {
        guard
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey]),
            values.isDirectory == true
        else {
            return Int64(
                (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
                    .flatMap { $0 } ?? 0)
        }
        var total: Int64 = 0
        let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.fileSizeKey])
        while let child = enumerator?.nextObject() as? URL {
            total += Int64((try? child.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    public func usage() -> Usage {
        let database = databaseFiles.reduce(0) { $0 + Self.logicalSize(of: $1) }
        let named = Set(
            (databaseFiles + [mediaDirectory, recordingsDirectory, modelsDirectory]).map {
                $0.standardizedFileURL.path
            })
        let others =
            (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil))?
            .filter { !named.contains($0.standardizedFileURL.path) } ?? []
        return Usage(
            databaseBytes: database, mediaBytes: Self.logicalSize(of: mediaDirectory),
            recordingsBytes: Self.logicalSize(of: recordingsDirectory),
            modelsBytes: Self.logicalSize(of: modelsDirectory),
            otherBytes: others.reduce(0) { $0 + Self.logicalSize(of: $1) })
    }

    // MARK: - Déplacement

    /// SET-02 · Déplace l'archive complète vers un nouvel emplacement.
    ///
    /// Le déplacement est fait par copie puis suppression : une interruption laisse
    /// l'ancien emplacement intact plutôt qu'une archive à moitié transférée. Ce qui a déjà été
    /// copié est retiré, pour qu'un nouvel essai ne bute pas sur une bibliothèque partielle.
    ///
    /// Quatre défauts sont corrigés ici. La base était copiée comme un fichier alors qu'elle
    /// était ouverte : elle passe par l'API de sauvegarde de SQLite, qui en donne un état
    /// cohérent, vérifié ensuite. Les chemins des enregistrements captés et téléchargés
    /// restaient sur l'ancienne racine, si bien que leur source devenait introuvable et que
    /// leur suppression laissait l'audio sur le disque : tous les chemins sont repointés, ceux
    /// des marqueurs de capture compris. Le déplacement pendant une capture écrivait
    /// l'entretien dans un fichier effacé, et pendant un traitement perdait son résultat : il
    /// est refusé dans ces deux cas. Enfin l'ancien dossier part à la Corbeille plutôt que
    /// d'être effacé.
    public func move(to newRoot: URL) throws -> Workspace {
        try move(to: newRoot, trashingPrevious: true)
    }

    /// `trashingPrevious` à faux efface l'ancien dossier au lieu de le mettre à la Corbeille :
    /// les tests ne doivent pas remplir celle de qui les exécute.
    func move(to newRoot: URL, trashingPrevious: Bool) throws -> Workspace {
        let destination = Workspace(root: newRoot)
        let source = root.resolvingSymlinksInPath().standardizedFileURL
        let target = destination.root.resolvingSymlinksInPath().standardizedFileURL
        guard target.path != source.path else { return destination }

        let manager = FileManager.default
        // Copier l'espace dans l'un de ses sous-dossiers le recopierait sans fin.
        if target.path.hasPrefix(source.path + "/") || source.path.hasPrefix(target.path + "/") {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "workspace.moveInsideItself", bundle: .module,
                    value:
                        "choose a folder outside the current workspace: it cannot be moved into itself",
                    comment: "Reason a workspace move is refused."))
        }
        if manager.fileExists(atPath: destination.databaseURL.path) {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "error.libraryAlreadyExists", bundle: .module,
                    value: "a library already exists at this location", comment: ""))
        }
        if isRecording() {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "workspace.moveDuringRecording", bundle: .module,
                    value: "a recording is in progress; stop it before moving the workspace",
                    comment: "Reason a workspace move is refused."))
        }
        if try isProcessing() {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "workspace.moveDuringProcessing", bundle: .module,
                    value:
                        "a transcription is in progress; wait for it to finish, or cancel it, before moving the workspace",
                    comment: "Reason a workspace move is refused."))
        }

        let rootExisted = manager.fileExists(atPath: destination.root.path)
        let existingItems = Set(
            (try? manager.contentsOfDirectory(atPath: destination.root.path)) ?? [])
        do {
            try copyContents(to: destination)
            try destination.rewritePaths(from: self)
        } catch {
            // Ce qui a été copié disparaît, sans toucher à ce que le dossier choisi contenait.
            if rootExisted {
                for name in (try? manager.contentsOfDirectory(atPath: destination.root.path)) ?? []
                where !existingItems.contains(name) {
                    try? manager.removeItem(at: destination.root.appendingPathComponent(name))
                }
            } else {
                try? manager.removeItem(at: destination.root)
            }
            throw error
        }

        // L'ancien dossier part à la Corbeille : la copie est vérifiée, mais l'utilisateur
        // garde un recours. Faute de Corbeille sur ce volume, il est effacé.
        if !trashingPrevious || (try? manager.trashItem(at: root, resultingItemURL: nil)) == nil {
            try? manager.removeItem(at: root)
        }
        return destination
    }

    /// Une capture tourne quand un marqueur de session appartient à un processus vivant :
    /// l'application elle-même, ou la ligne de commande.
    func isRecording() -> Bool {
        guard
            let entries = try? FileManager.default.contentsOfDirectory(
                at: recordingsDirectory, includingPropertiesForKeys: nil)
        else { return false }
        return entries.contains { marker in
            guard marker.pathExtension == RecordingRecovery.markerExtension,
                let data = try? Data(contentsOf: marker),
                let decoded = try? JSONDecoder().decode(RecordingRecovery.Marker.self, from: data)
            else { return false }
            return RecordingRecovery.isProcessAlive(decoded.processIdentifier)
        }
    }

    /// Un traitement tourne quand un enregistrement est marqué « en cours » : l'application
    /// remet ces marques à zéro au lancement, celles qui restent sont donc vivantes.
    func isProcessing() throws -> Bool {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return false }
        let queue = try DatabaseQueue(path: databaseURL.path, configuration: Self.readerConfiguration)
        return try queue.read { db in
            guard try db.tableExists("recording") else { return false }
            return try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM recording WHERE status = ?",
                arguments: [RecordingStatus.processing.rawValue]) ?? 0 > 0
        }
    }

    private static var readerConfiguration: Configuration {
        var configuration = Configuration()
        configuration.busyMode = .timeout(5)
        return configuration
    }

    /// Copie la base par l'API de sauvegarde, vérifie la copie, puis copie le reste.
    private func copyContents(to destination: Workspace) throws {
        let manager = FileManager.default
        try destination.prepare()

        if manager.fileExists(atPath: databaseURL.path) {
            // Copier le fichier d'une base ouverte en mode WAL peut saisir un état à moitié
            // écrit : la sauvegarde SQLite lit un instantané cohérent, journal compris.
            let source = try DatabaseQueue(path: databaseURL.path, configuration: Self.readerConfiguration)
            let copy = try DatabaseQueue(path: destination.databaseURL.path)
            try source.backup(to: copy)
            let check = try copy.read { db in try String.fetchOne(db, sql: "PRAGMA quick_check") }
            guard check == "ok" else {
                throw TranscriberError.invalidOperation(
                    NSLocalizedString(
                        "workspace.copyCheckFailed", bundle: .module,
                        value: "the copy of the library failed its integrity check",
                        comment: "Reason a workspace move is abandoned."))
            }
        }

        let skipped = Set(databaseFiles.map(\.lastPathComponent))
        for item in try manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        where !skipped.contains(item.lastPathComponent) {
            let target = destination.root.appendingPathComponent(item.lastPathComponent)
            if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
            try manager.copyItem(at: item, to: target)
            // Une copie incomplète (disque plein, volume retiré) ne doit pas faire effacer
            // l'original.
            guard Self.logicalSize(of: target) == Self.logicalSize(of: item) else {
                throw TranscriberError.invalidOperation(
                    String(
                        format: NSLocalizedString(
                            "workspace.copyIncomplete", bundle: .module,
                            value: "the copy of “%@” is incomplete",
                            comment: "Reason a workspace move is abandoned. %@: folder name."),
                        item.lastPathComponent))
            }
        }
    }

    /// Repointe vers cette racine tous les chemins absolus qui désignaient l'ancienne : en
    /// base (source, audio normalisé, note exportée) et dans les marqueurs de capture.
    private func rewritePaths(from previous: Workspace) throws {
        if FileManager.default.fileExists(atPath: databaseURL.path) {
            let store = LibraryStore(database: try AppDatabase.open(at: databaseURL))
            try repointRecordings(store, from: previous)
        }
        guard
            let entries = try? FileManager.default.contentsOfDirectory(
                at: recordingsDirectory, includingPropertiesForKeys: nil)
        else { return }
        for markerURL in entries where markerURL.pathExtension == RecordingRecovery.markerExtension {
            guard let data = try? Data(contentsOf: markerURL),
                var marker = try? JSONDecoder().decode(RecordingRecovery.Marker.self, from: data),
                let moved = Self.rebase(marker.audioPath, from: previous.root, to: root)
            else { continue }
            // Sans cela, la reprise d'une capture abandonnée cherchait l'audio à l'ancien
            // emplacement, et effaçait le marqueur faute de l'y trouver.
            marker.audioPath = moved
            if let encoded = try? JSONEncoder().encode(marker) {
                try encoded.write(to: markerURL, options: .atomic)
            }
        }
    }

    /// Chemin équivalent sous la nouvelle racine, nul s'il ne désignait pas l'ancienne.
    static func rebase(_ path: String, from oldRoot: URL, to newRoot: URL) -> String? {
        let old = oldRoot.standardizedFileURL.path
        guard path == old || path.hasPrefix(old + "/") else { return nil }
        return newRoot.standardizedFileURL.path + path.dropFirst(old.count)
    }

    /// Les chemins absolus des enregistrements suivent l'archive après déplacement : audio
    /// normalisé, mais aussi source des captures et des imports par adresse, rangée dans
    /// `Recordings/`, et note exportée. Seules les colonnes concernées sont réécrites.
    public func repointRecordings(_ store: LibraryStore, from previous: Workspace) throws {
        let newRoot = root
        let oldRoot = previous.root
        try store.database.write { db in
            for var recording in try Recording.fetchAll(db) {
                var columns: [String] = []
                if let moved = Self.rebase(recording.sourcePath, from: oldRoot, to: newRoot) {
                    recording.sourcePath = moved
                    columns.append("sourcePath")
                }
                if let path = recording.normalizedAudioPath,
                    let moved = Self.rebase(path, from: oldRoot, to: newRoot)
                {
                    recording.normalizedAudioPath = moved
                    columns.append("normalizedAudioPath")
                }
                if let path = recording.exportedNotePath,
                    let moved = Self.rebase(path, from: oldRoot, to: newRoot)
                {
                    recording.exportedNotePath = moved
                    columns.append("exportedNotePath")
                }
                guard !columns.isEmpty else { continue }
                try recording.update(db, columns: columns)
            }
        }
    }
}

// MARK: - Reconnaître un espace de travail

extension Workspace {

    /// Vrai pour un dossier qui est un espace de travail de Transcriber : sa base et son
    /// dossier `Media/` y sont.
    ///
    /// La surveillance d'un dossier et l'import d'un dossier parcourent les sous-dossiers ; un
    /// espace de travail rangé dedans leur livrait ce que Transcriber écrit lui-même (audio
    /// normalisé, captures), et la surveillance en faisait une boucle sans fin. Le reconnaître
    /// à son contenu protège aussi quand l'application n'a pas dit où était son espace.
    public static func looksLikeWorkspace(at url: URL) -> Bool {
        let workspace = Workspace(root: url)
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: workspace.databaseURL.path)
            && FileManager.default.fileExists(
                atPath: workspace.mediaDirectory.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    /// Espace de travail qui contient `url`, ou que `url` est lui-même ; nul sinon.
    public static func enclosingWorkspace(of url: URL) -> URL? {
        var path = url.standardizedFileURL.path
        while true {
            let candidate = URL(fileURLWithPath: path, isDirectory: true)
            if looksLikeWorkspace(at: candidate) { return candidate }
            let parent = (path as NSString).deletingLastPathComponent
            guard !parent.isEmpty, parent != path else { return nil }
            path = parent
        }
    }
}
