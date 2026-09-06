import Foundation

/// Surveillance d'un dossier : tout nouveau fichier déposé est signalé pour traitement (IMP-07).
public final class FolderWatcher: @unchecked Sendable {

    private let url: URL
    private let queue = DispatchQueue(label: "com.boldhouse.transcriber.folderwatcher")
    private var source: DispatchSourceFileSystemObject?
    private var descriptor: CInt = -1
    private var known: Set<String> = []
    private let onNewFiles: @Sendable ([URL]) -> Void

    public init(url: URL, onNewFiles: @escaping @Sendable ([URL]) -> Void) {
        self.url = url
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
        let files = currentFiles()
        let paths = Set(files.map(\.path))
        let added = paths.subtracting(known)
        known = paths
        guard !added.isEmpty else { return }
        // On laisse le fichier finir d'être écrit avant de le signaler.
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            let stable = added.map(URL.init(fileURLWithPath:)).filter { url in
                (try? url.checkResourceIsReachable()) == true
            }
            if !stable.isEmpty { self.onNewFiles(stable) }
        }
    }
}
