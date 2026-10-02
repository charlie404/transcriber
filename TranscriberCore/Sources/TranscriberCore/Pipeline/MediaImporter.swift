import Foundation
import GRDB

/// Import des fichiers : glisser-déposer, panneau d'ouverture, dossier récursif (IMP-01, IMP-06).
public struct MediaImporter: Sendable {

    public struct ImportResult: Sendable {
        public var imported: [Recording] = []
        public var duplicates: [Recording] = []
        public var rejected: [(url: URL, reason: String)] = []
    }

    /// Sélection développée : les fichiers à importer, et ce qui a été écarté avec sa raison.
    public struct Expansion: Sendable {
        public var files: [URL] = []
        public var rejected: [(url: URL, reason: String)] = []
    }

    public let store: LibraryStore
    public let workspace: Workspace

    public init(store: LibraryStore, workspace: Workspace) {
        self.store = store
        self.workspace = workspace
    }

    /// Date du fichier, quand le conteneur n'en déclare aucune.
    ///
    /// La date de création est préférée à celle de modification : copier un fichier remet
    /// souvent la seconde à aujourd'hui, ce qui ferait passer un entretien ancien pour un
    /// enregistrement du jour.
    static func fileDate(of url: URL) -> Date? {
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return values?.creationDate ?? values?.contentModificationDate
    }

    /// Développe une sélection : les dossiers sont parcourus récursivement.
    public static func expand(_ urls: [URL]) -> [URL] {
        expandReportingRejections(urls).files
    }

    /// Développe une sélection en gardant trace de ce qui est écarté.
    ///
    /// Un chemin absent, un format non pris en charge ou un dossier sans média disparaissaient
    /// sans un mot : déposer un .mxf ne produisait aucune réaction, et l'utilisateur ne savait
    /// pas si l'application avait refusé, ignoré ou planté. Dans un dossier qui contient des
    /// médias, les autres fichiers (photos, notes) sont laissés sans le signaler : demander
    /// l'import d'un dossier, c'est demander ses médias.
    public static func expandReportingRejections(_ urls: [URL]) -> Expansion {
        // Les raisons ne répètent pas le nom du fichier : l'application et la ligne de
        // commande l'affichent déjà devant chacune.
        var expansion = Expansion()
        for url in urls {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                expansion.rejected.append(
                    (
                        url,
                        NSLocalizedString(
                            "import.notFound", bundle: .module,
                            value:
                                "file not found: it was moved, renamed or deleted, or its disk is not connected",
                            comment: "Import rejection, shown after the file name.")
                    ))
                continue
            }
            if isDirectory.boolValue {
                // L'espace de travail n'est jamais importé : ses WAV intermédiaires et ses
                // captures, déjà dans la bibliothèque, y entreraient une seconde fois.
                if Workspace.enclosingWorkspace(of: url) != nil {
                    expansion.rejected.append(
                        (
                            url,
                            NSLocalizedString(
                                "import.workspaceFolder", bundle: .module,
                                value:
                                    "this folder belongs to Transcriber's workspace, whose files are already in the library",
                                comment: "Import rejection for a folder, shown after its name.")
                        ))
                    continue
                }
                var found: [URL] = []
                let enumerator = FileManager.default.enumerator(
                    at: url, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let child = enumerator?.nextObject() as? URL {
                    if (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                        if Workspace.looksLikeWorkspace(at: child) { enumerator?.skipDescendants() }
                        continue
                    }
                    if MediaFormats.isSupported(child) { found.append(child) }
                }
                if found.isEmpty {
                    expansion.rejected.append(
                        (
                            url,
                            NSLocalizedString(
                                "import.emptyFolder", bundle: .module,
                                value: "no supported audio or video file in this folder",
                                comment: "Import rejection for a folder, shown after its name.")
                        ))
                }
                expansion.files.append(contentsOf: found)
            } else if MediaFormats.isSupported(url) {
                expansion.files.append(url)
            } else {
                expansion.rejected.append(
                    (
                        url,
                        NSLocalizedString(
                            "import.unsupported", bundle: .module, value: "unsupported format",
                            comment: "")
                    ))
            }
        }
        expansion.files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return expansion
    }

    /// Enregistre les fichiers dans la bibliothèque sans les copier ailleurs (C6).
    public func `import`(_ urls: [URL], folderId: Int64? = nil, skipDuplicates: Bool = true)
        async -> ImportResult
    {
        var result = ImportResult()
        let expansion = Self.expandReportingRejections(urls)
        result.rejected = expansion.rejected

        for url in expansion.files {
            do {
                guard let kind = MediaFormats.kind(for: url) else { continue }

                let checksum = try? AudioNormalizer.quickChecksum(of: url)
                if skipDuplicates, let checksum,
                    let existing = try store.recordingByChecksum(checksum)
                {
                    result.duplicates.append(existing)
                    continue
                }

                let info = try await MediaInspector.inspect(url)
                let recording = Recording(
                    sourcePath: url.path,
                    sourceBookmark: Self.bookmark(for: url),
                    checksum: checksum,
                    title: url.deletingPathExtension().lastPathComponent,
                    duration: info.duration,
                    mediaKind: kind,
                    fileFormat: info.fileFormat,
                    recordedAt: info.creationDate ?? Self.fileDate(of: url),
                    status: .pending,
                    stage: .imported,
                    folderId: folderId)
                let inserted = try store.insert(recording)
                result.imported.append(inserted)
            } catch {
                result.rejected.append((url, error.localizedDescription))
            }
        }
        return result
    }

    // MARK: - Original déplacé

    /// Signet de l'original, qui le suit quand il est déplacé ou renommé sur le même volume.
    static func bookmark(for url: URL) -> Data? {
        try? url.bookmarkData(
            options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// Emplacement actuel de l'original : le chemin enregistré s'il existe encore, sinon celui
    /// que désigne le signet. Nul quand l'original reste introuvable.
    ///
    /// Le signet était écrit à l'import et jamais relu : ranger ou renommer un fichier dans le
    /// Finder faisait échouer son traitement sur un fichier introuvable, alors que le signet
    /// savait où il était.
    public static func currentSourceURL(of recording: Recording) -> URL? {
        if FileManager.default.fileExists(atPath: recording.sourcePath) {
            return recording.sourceURL
        }
        guard let data = recording.sourceBookmark else { return nil }
        for options: URL.BookmarkResolutionOptions in [
            [.withSecurityScope, .withoutUI, .withoutMounting], [.withoutUI, .withoutMounting],
        ] {
            var stale = false
            guard
                let resolved = try? URL(
                    resolvingBookmarkData: data, options: options, relativeTo: nil,
                    bookmarkDataIsStale: &stale),
                FileManager.default.fileExists(atPath: resolved.path)
            else { continue }
            return resolved
        }
        return nil
    }

    /// Met à jour en base le chemin d'un original déplacé ou renommé, et renouvelle son
    /// signet. Rend l'enregistrement tel qu'il est désormais, ou nil quand l'original reste
    /// introuvable.
    ///
    /// À appeler avant de relire la source : avant un traitement, une lecture ou « Afficher
    /// dans le Finder ».
    @discardableResult
    public func relocateSource(of recordingId: Int64) throws -> Recording? {
        guard let recording = try store.recording(id: recordingId) else { return nil }
        guard let current = Self.currentSourceURL(of: recording) else { return nil }
        guard current.standardizedFileURL.path != recording.sourceURL.standardizedFileURL.path
        else { return recording }
        let path = current.path
        let bookmark = Self.bookmark(for: current) ?? recording.sourceBookmark
        // Seules les deux colonnes de l'original sont réécrites, relues dans la transaction :
        // réécrire la ligne entière effacerait ce qu'un traitement ou l'utilisateur y écrit
        // au même moment.
        return try store.database.write { db in
            guard var row = try Recording.fetchOne(db, key: recordingId) else { return nil }
            row.sourcePath = path
            row.sourceBookmark = bookmark
            try row.update(db, columns: ["sourcePath", "sourceBookmark"])
            return row
        }
    }

    /// Repère tous les originaux déplacés ou renommés depuis leur import et met leur chemin à
    /// jour. Rend les enregistrements corrigés.
    @discardableResult
    public func relocateMovedSources() throws -> [Recording] {
        var relocated: [Recording] = []
        for recording in try store.allRecordings()
        where !FileManager.default.fileExists(atPath: recording.sourcePath) {
            guard let id = recording.id, let updated = try relocateSource(of: id),
                updated.sourcePath != recording.sourcePath
            else { continue }
            relocated.append(updated)
        }
        return relocated
    }
}
