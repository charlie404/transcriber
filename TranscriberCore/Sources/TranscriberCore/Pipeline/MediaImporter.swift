import Foundation

/// Import des fichiers : glisser-déposer, panneau d'ouverture, dossier récursif (IMP-01, IMP-06).
public struct MediaImporter: Sendable {

    public struct ImportResult: Sendable {
        public var imported: [Recording] = []
        public var duplicates: [Recording] = []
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
        var files: [URL] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                continue
            }
            if isDirectory.boolValue {
                let enumerator = FileManager.default.enumerator(
                    at: url, includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let child = enumerator?.nextObject() as? URL {
                    if MediaFormats.isSupported(child) { files.append(child) }
                }
            } else if MediaFormats.isSupported(url) {
                files.append(url)
            }
        }
        return files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// Enregistre les fichiers dans la bibliothèque sans les copier ailleurs (C6).
    public func `import`(_ urls: [URL], folderId: Int64? = nil, skipDuplicates: Bool = true)
        async -> ImportResult
    {
        var result = ImportResult()

        for url in Self.expand(urls) {
            do {
                guard let kind = MediaFormats.kind(for: url) else {
                    result.rejected.append(
                        (url, NSLocalizedString(
                            "import.unsupported", bundle: .module,
                            value: "unsupported format", comment: "")))
                    continue
                }

                let checksum = try? AudioNormalizer.quickChecksum(of: url)
                if skipDuplicates, let checksum,
                    let existing = try store.recordingByChecksum(checksum)
                {
                    result.duplicates.append(existing)
                    continue
                }

                let info = try await MediaInspector.inspect(url)
                let bookmark = try? url.bookmarkData(
                    options: [.withSecurityScope], includingResourceValuesForKeys: nil,
                    relativeTo: nil)

                let recording = Recording(
                    sourcePath: url.path,
                    sourceBookmark: bookmark,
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
}
