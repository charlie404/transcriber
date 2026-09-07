import Foundation

/// Surveillance d'un dossier : tout nouveau fichier déposé est signalé pour traitement (IMP-07).
public final class FolderWatcher: @unchecked Sendable {

    /// Fichier repéré dont on attend que l'écriture se termine.
    private struct Candidate {
        var size: Int64
        var modifiedAt: Date
        /// Nombre de relevés consécutifs identiques.
        var stableChecks: Int
        var firstSeen: Date
    }

    private let url: URL
    private let queue = DispatchQueue(label: "com.boldhouse.transcriber.folderwatcher")
    private let logger = PipelineLogger()
    private var source: DispatchSourceFileSystemObject?
    private var descriptor: CInt = -1
    private var known: Set<String> = []
    private var pending: [String: Candidate] = [:]
    private var isPolling = false
    private let pollInterval: Double
    private let requiredStableChecks: Int
    private let maximumWait: Double
    private let onNewFiles: @Sendable ([URL]) -> Void

    /// - Parameters:
    ///   - pollInterval: intervalle entre deux relevés de taille, en secondes.
    ///   - requiredStableChecks: nombre de relevés identiques avant de signaler un fichier.
    ///   - maximumWait: au-delà, le fichier est abandonné plutôt que signalé.
    public init(
        url: URL,
        pollInterval: Double = 1,
        requiredStableChecks: Int = 3,
        maximumWait: Double = 1800,
        onNewFiles: @escaping @Sendable ([URL]) -> Void
    ) {
        self.url = url
        self.pollInterval = max(0.01, pollInterval)
        self.requiredStableChecks = max(1, requiredStableChecks)
        self.maximumWait = max(pollInterval, maximumWait)
        self.onNewFiles = onNewFiles
    }

    public func start() throws {
        stop()
        descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else {
            throw TranscriberError.invalidOperation(
                String(
                    format: NSLocalizedString(
                        "pipeline.folderUnreadable", bundle: .module, value: "Unreadable folder: %@",
                        comment: ""), url.path))
        }
        known = Set(currentFiles().map(\.path))
        pending.removeAll()

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: queue)
        source.setEventHandler { [weak self] in self?.handleChange() }
        source.setCancelHandler { [weak self] in
            guard let self, self.descriptor >= 0 else { return }
            close(self.descriptor)
            self.descriptor = -1
        }
        self.source = source
        source.resume()
    }

    public func stop() {
        source?.cancel()
        source = nil
    }

    deinit { stop() }

    private func currentFiles() -> [URL] {
        let contents =
            (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles])) ?? []
        return contents.filter { MediaFormats.isSupported($0) }
    }

    private func handleChange() {
        let paths = Set(currentFiles().map(\.path))
        let added = paths.subtracting(known)
        known = paths
        // Un fichier reparti avant d'être signalé cesse d'être attendu.
        pending = pending.filter { paths.contains($0.key) }
        guard !added.isEmpty else { return }
        let now = Date()
        for path in added where pending[path] == nil {
            pending[path] = Candidate(
                size: -1, modifiedAt: .distantPast, stableChecks: 0, firstSeen: now)
        }
        schedulePoll()
    }

    /// L'événement du dossier ne dit rien de l'écriture en cours dans un fichier déjà créé :
    /// une copie de plusieurs minutes ne réveillera plus la surveillance. C'est donc à elle
    /// d'aller voir, jusqu'à ce que taille et date de modification se figent.
    private func schedulePoll() {
        guard !isPolling, !pending.isEmpty else { return }
        isPolling = true
        queue.asyncAfter(deadline: .now() + pollInterval) { [weak self] in self?.poll() }
    }

    private func poll() {
        isPolling = false
        var ready: [URL] = []
        let now = Date()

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
                ready.append(fileURL)
            } else if now.timeIntervalSince(candidate.firstSeen) > maximumWait {
                // Une copie interrompue n'a pas à entrer dans la bibliothèque, mais son
                // abandon ne doit pas être silencieux.
                pending[path] = nil
                logger.warning("dossier surveillé : écriture jamais terminée, ignoré \(path)")
            } else {
                pending[path] = updated
            }
        }

        if !ready.isEmpty { onNewFiles(ready.sorted { $0.path < $1.path }) }
        schedulePoll()
    }
}
