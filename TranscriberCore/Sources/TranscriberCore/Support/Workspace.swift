import Foundation

/// Emplacements de l'archive locale. Rien n'est écrit hors de cet espace de travail (C6).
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

    /// Taille occupée par l'archive, détaillée par nature.
    public struct Usage: Sendable, Hashable {
        public let databaseBytes: Int64
        public let mediaBytes: Int64
        public let recordingsBytes: Int64
        public var totalBytes: Int64 { databaseBytes + mediaBytes + recordingsBytes }
    }

    public func usage() -> Usage {
        func size(of url: URL) -> Int64 {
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
        return Usage(
            databaseBytes: size(of: databaseURL), mediaBytes: size(of: mediaDirectory),
            recordingsBytes: size(of: recordingsDirectory))
    }

    /// SET-02 · Déplace l'archive complète vers un nouvel emplacement.
    ///
    /// Le déplacement est fait par copie puis suppression : une interruption laisse
    /// l'ancien emplacement intact plutôt qu'une archive à moitié transférée.
    public func move(to newRoot: URL) throws -> Workspace {
        let destination = Workspace(root: newRoot)
        guard destination.root.standardizedFileURL != root.standardizedFileURL else {
            return destination
        }
        if FileManager.default.fileExists(atPath: destination.databaseURL.path) {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "error.libraryAlreadyExists", bundle: .module,
                    value: "a library already exists at this location", comment: ""))
        }
        try destination.prepare()

        let manager = FileManager.default
        for item in try manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        {
            let target = destination.root.appendingPathComponent(item.lastPathComponent)
            if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
            try manager.copyItem(at: item, to: target)
        }
        // Les fichiers annexes du mode WAL doivent suivre la base.
        for suffix in ["-wal", "-shm"] {
            let source = URL(fileURLWithPath: databaseURL.path + suffix)
            guard manager.fileExists(atPath: source.path) else { continue }
            let target = URL(fileURLWithPath: destination.databaseURL.path + suffix)
            if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
            try manager.copyItem(at: source, to: target)
        }

        try manager.removeItem(at: root)
        return destination
    }

    /// Les chemins d'audio normalisé sont absolus : ils suivent l'archive après déplacement.
    public func repointRecordings(_ store: LibraryStore, from previous: Workspace) throws {
        let recordings = try store.allRecordings()
        for var recording in recordings {
            guard let path = recording.normalizedAudioPath,
                path.hasPrefix(previous.root.path)
            else { continue }
            recording.normalizedAudioPath = path.replacingOccurrences(
                of: previous.root.path, with: root.path)
            try store.update(recording)
        }
    }
}
