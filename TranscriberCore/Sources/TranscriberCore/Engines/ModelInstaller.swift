import CryptoKit
import Foundation

/// Avancement de l'installation d'un modèle, en octets réellement reçus.
public struct ModelInstallProgress: Sendable, Hashable {
    public enum Stage: Sendable, Hashable {
        case downloading
        case verifying
        case finishing
    }

    public let stage: Stage
    public let completedBytes: Int64
    public let totalBytes: Int64

    public init(stage: Stage, completedBytes: Int64, totalBytes: Int64) {
        self.stage = stage
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
    }

    public var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(completedBytes) / Double(totalBytes)))
    }
}

/// Téléchargement d'un modèle figé : chaque fichier vient de la révision du manifeste, est
/// vérifié par son empreinte, puis le modèle entier est posé d'un seul geste.
///
/// Les fichiers s'accumulent dans un dossier d'attente (`.downloads/<modèle>`), hors de la vue
/// de FluidAudio. Le dossier final n'apparaît qu'une fois tout vérifié : un téléchargement
/// coupé ne peut plus passer pour un modèle installé, ce que permettait l'ancien test « le
/// dossier pèse plus de zéro octet », FluidAudio écrivant ses fichiers partiels au même
/// endroit que les fichiers finis. Un fichier interrompu reprend où il s'était arrêté.
struct ModelInstaller: Sendable {

    /// Accès au réseau, remplacé dans les tests.
    struct Transport: Sendable {
        /// Télécharge `url` dans `destination`, en reprenant après `offset` octets déjà
        /// présents quand le serveur le permet, et rend compte du nombre d'octets du fichier.
        var fetch:
            @Sendable (
                _ url: URL, _ destination: URL, _ offset: Int64,
                _ onBytes: @escaping @Sendable (Int64) -> Void
            ) async throws -> Void

        static let live = Transport { url, destination, offset, onBytes in
            try await ResumableDownload.fetch(
                url, to: destination, resumingAt: offset, onBytes: onBytes)
        }
    }

    var transport: Transport = .live
    /// Nombre d'essais par fichier quand la connexion lâche en cours de route.
    var attempts = 3

    /// Dossier d'attente d'un modèle sous une racine.
    static func stagingDirectory(for manifest: ModelManifest, in root: URL) -> URL {
        root.appendingPathComponent(".downloads", isDirectory: true)
            .appendingPathComponent(manifest.folder, isDirectory: true)
    }

    func install(
        _ manifest: ModelManifest, into root: URL,
        progress: (@Sendable (ModelInstallProgress) -> Void)?
    ) async throws {
        let staging = Self.stagingDirectory(for: manifest, in: root)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let total = manifest.totalBytes
        let reporter = ProgressThrottle(total: total, report: progress)

        var finishedBytes: Int64 = 0
        for file in manifest.files {
            try Task.checkCancellation()
            let staged = staging.appendingPathComponent(file.path)
            // Un fichier n'est rangé sous son nom qu'après vérification : sa présence à la
            // bonne taille dit qu'il est bon, inutile de le recalculer à la reprise.
            if let size = Self.fileSize(staged), size == file.size {
                finishedBytes += file.size
                reporter.update(.downloading, finishedBytes)
                continue
            }
            try await fetchVerified(
                file, of: manifest, to: staged,
                onBytes: { [finishedBytes] bytes in
                    reporter.update(.downloading, finishedBytes + bytes)
                })
            finishedBytes += file.size
            reporter.update(.downloading, finishedBytes)
        }

        reporter.update(.finishing, total, force: true)
        try Self.place(staging, as: root.appendingPathComponent(manifest.folder, isDirectory: true))
        // Le dossier d'attente commun disparaît quand plus rien n'y attend.
        let downloads = staging.deletingLastPathComponent()
        if (try? FileManager.default.contentsOfDirectory(atPath: downloads.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: downloads)
        }
    }

    /// Télécharge un fichier, le vérifie, puis le range sous son nom.
    private func fetchVerified(
        _ file: ModelManifest.File, of manifest: ModelManifest, to staged: URL,
        onBytes: @escaping @Sendable (Int64) -> Void
    ) async throws {
        guard let url = manifest.url(for: file) else {
            throw TranscriberError.invalidOperation(file.path)
        }
        try FileManager.default.createDirectory(
            at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = staged.appendingPathExtension("partial")

        // Un fichier entièrement reçu mais pas encore rangé (coupure juste après la fin du
        // téléchargement) n'a pas à être redemandé : la vérification tranche.
        if Self.fileSize(partial) == file.size,
            (try? Self.sha256(ofFileAt: partial)) == file.sha256
        {
            try? FileManager.default.removeItem(at: staged)
            try FileManager.default.moveItem(at: partial, to: staged)
            return
        }

        var attempt = 0
        while true {
            attempt += 1
            let offset = Self.fileSize(partial).map { $0 < file.size ? $0 : 0 } ?? 0
            if offset == 0 { try? FileManager.default.removeItem(at: partial) }
            do {
                try await transport.fetch(url, partial, offset, onBytes)
                break
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                guard attempt < attempts, Self.isTransient(error) else { throw error }
                try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
            }
        }

        guard Self.fileSize(partial) == file.size,
            try Self.sha256(ofFileAt: partial) == file.sha256
        else {
            try? FileManager.default.removeItem(at: partial)
            throw TranscriberError.invalidOperation(
                String(
                    format: NSLocalizedString(
                        "model.checksumMismatch", bundle: .module,
                        value:
                            "A downloaded model file does not match the expected checksum (%@). Nothing was installed; try again.",
                        comment: "%@: file name inside the model."),
                    file.path))
        }
        try? FileManager.default.removeItem(at: staged)
        try FileManager.default.moveItem(at: partial, to: staged)
    }

    /// Pose le dossier vérifié à sa place. Un exemplaire déjà là (incomplet, ou plus ancien)
    /// est écarté d'abord, puis effacé une fois le nouveau en place.
    static func place(_ staging: URL, as destination: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        var discarded: URL?
        if manager.fileExists(atPath: destination.path) {
            let aside = destination.deletingLastPathComponent()
                .appendingPathComponent(".replaced-\(UUID().uuidString)", isDirectory: true)
            try manager.moveItem(at: destination, to: aside)
            discarded = aside
        }
        do {
            try manager.moveItem(at: staging, to: destination)
        } catch {
            if let discarded { try? manager.moveItem(at: discarded, to: destination) }
            throw error
        }
        if let discarded { try? manager.removeItem(at: discarded) }
    }

    static func fileSize(_ url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            (attributes[.type] as? FileAttributeType) == .typeRegular
        else { return nil }
        return (attributes[.size] as? NSNumber)?.int64Value
    }

    /// Empreinte calculée par blocs : l'encodeur de la v3 pèse 445 Mo.
    static func sha256(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func isTransient(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .networkConnectionLost, .timedOut, .cannotConnectToHost, .dnsLookupFailed,
            .cannotFindHost, .resourceUnavailable, .notConnectedToInternet:
            return true
        default:
            return false
        }
    }
}

/// Installations en cours, une par dossier de modèle.
///
/// Le bouton Télécharger des réglages, un traitement qui installe un modèle manquant et une
/// comparaison pouvaient lancer ensemble deux installations du même modèle. Elles écrivaient
/// le même fichier partiel : l'empreinte ne correspondait plus, l'une effaçait le travail de
/// l'autre, et l'échec se résumait à « réessayez ». Une demande qui trouve une installation
/// en cours s'y joint : elle en reçoit l'avancement et l'issue, sans rien télécharger de plus.
/// Celui qui renonce cesse d'attendre ; l'installation ne s'arrête qu'avec le dernier de ceux
/// qui l'ont demandée, et les fichiers déjà reçus restent pour la reprise.
///
/// Une demande qui ne fait qu'attendre (traitement sans accord pour les téléchargements
/// automatiques) ne compte pas parmi eux : quand l'utilisateur annule le téléchargement qu'il
/// avait lancé, le transfert s'arrête, au lieu de continuer pour le compte d'un traitement qui
/// n'avait pas le droit de le commencer.
final class ModelInstallations: @unchecked Sendable {

    static let shared = ModelInstallations()

    /// Une installation et ceux qui l'attendent, touchés sous le verrou seulement.
    private final class Run: @unchecked Sendable {
        var task: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
        var observers: [UUID: @Sendable (ModelInstallProgress) -> Void] = [:]
        /// Ceux qui ont demandé l'installation, et non seulement son issue.
        var requesters: Set<UUID> = []
        var latest: ModelInstallProgress?
        /// Plus personne ne la demande : la tâche s'arrête, et une nouvelle demande en relance
        /// une autre après elle.
        var abandoned = false
    }

    /// Levée quand une demande qui ne fait qu'attendre ne trouve aucune installation en cours.
    struct NothingToJoin: Error {}

    private let lock = NSLock()
    private var runs: [String: Run] = [:]

    func isRunning(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return runs[key].map { !$0.abandoned } ?? false
    }

    /// Lance `operation` sous la clé donnée, ou rejoint l'installation qui y tourne déjà.
    ///
    /// Sans `operation`, la demande ne fait qu'attendre : faute d'installation en cours, elle
    /// lève `NothingToJoin` au lieu d'en lancer une. C'est le cas d'un traitement sans accord
    /// pour les téléchargements automatiques, qui peut attendre le téléchargement lancé par
    /// l'utilisateur mais jamais en commencer un, même si celui-ci vient d'échouer.
    func join(
        _ key: String,
        progress: (@Sendable (ModelInstallProgress) -> Void)?,
        operation: (@Sendable (
            _ report: @escaping @Sendable (ModelInstallProgress) -> Void
        ) async throws -> Void)?
    ) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                // Annulé avant d'avoir rejoint : il n'y a rien à attendre.
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let run: Run
                if let current = runs[key], !current.abandoned {
                    run = current
                } else {
                    guard let operation else {
                        lock.unlock()
                        continuation.resume(throwing: NothingToJoin())
                        return
                    }
                    run = Run()
                    let stopping = runs[key]?.task
                    runs[key] = run
                    run.task = Task {
                        // Une installation abandonnée finit d'abord de s'arrêter : deux tâches
                        // n'écrivent jamais ensemble les mêmes fichiers partiels.
                        await stopping?.value
                        let outcome: Result<Void, Error>
                        do {
                            try await operation { value in self.broadcast(value, to: run) }
                            outcome = .success(())
                        } catch {
                            outcome = .failure(error)
                        }
                        self.finish(run, key: key, outcome: outcome)
                    }
                }
                run.waiters[id] = continuation
                if operation != nil { run.requesters.insert(id) }
                var replay: ModelInstallProgress?
                if let progress {
                    run.observers[id] = progress
                    replay = run.latest
                }
                lock.unlock()
                if let replay { progress?(replay) }
            }
        } onCancel: {
            self.leave(key: key, id: id)
        }
    }

    private func broadcast(_ value: ModelInstallProgress, to run: Run) {
        lock.lock()
        run.latest = value
        let observers = Array(run.observers.values)
        lock.unlock()
        for observer in observers { observer(value) }
    }

    private func finish(_ run: Run, key: String, outcome: Result<Void, Error>) {
        lock.lock()
        if runs[key] === run { runs[key] = nil }
        let waiters = Array(run.waiters.values)
        run.waiters.removeAll()
        run.observers.removeAll()
        lock.unlock()
        for waiter in waiters { waiter.resume(with: outcome) }
    }

    private func leave(key: String, id: UUID) {
        lock.lock()
        guard let run = runs[key], let waiter = run.waiters.removeValue(forKey: id) else {
            lock.unlock()
            return
        }
        run.observers[id] = nil
        run.requesters.remove(id)
        var stopping: Task<Void, Never>?
        // Ceux qui ne font qu'attendre recevront l'issue de l'arrêt par `finish`.
        if run.requesters.isEmpty, !run.abandoned {
            run.abandoned = true
            stopping = run.task
        }
        lock.unlock()
        stopping?.cancel()
        waiter.resume(throwing: CancellationError())
    }
}

/// Espace les comptes rendus d'avancement : un fichier de 445 Mo en produit des dizaines de
/// milliers, que l'interface n'a pas à redessiner un par un.
private final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private let total: Int64
    private let report: (@Sendable (ModelInstallProgress) -> Void)?
    private var lastReport = Date.distantPast

    init(total: Int64, report: (@Sendable (ModelInstallProgress) -> Void)?) {
        self.total = total
        self.report = report
    }

    func update(_ stage: ModelInstallProgress.Stage, _ completed: Int64, force: Bool = false) {
        guard let report else { return }
        lock.lock()
        let now = Date()
        let due = force || completed >= total || now.timeIntervalSince(lastReport) >= 0.1
        if due { lastReport = now }
        lock.unlock()
        guard due else { return }
        report(ModelInstallProgress(stage: stage, completedBytes: completed, totalBytes: total))
    }
}

/// Téléchargement HTTP écrit au fil de l'eau dans un fichier, avec reprise par plage
/// d'octets (`Range`) et arrêt à l'annulation de la tâche.
enum ResumableDownload {

    static func fetch(
        _ url: URL, to destination: URL, resumingAt offset: Int64,
        onBytes: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let delegate = Delegate(destination: destination, offset: offset, onBytes: onBytes)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.setContinuation(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private final class Delegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let destination: URL
        private let offset: Int64
        private let onBytes: @Sendable (Int64) -> Void
        private var continuation: CheckedContinuation<Void, Error>?
        private var handle: FileHandle?
        private var written: Int64 = 0
        private var failure: Error?
        /// Issue arrivée avant que l'attente ne soit posée : une annulation immédiate peut
        /// terminer la tâche avant même son démarrage.
        private var earlyOutcome: Result<Void, Error>?

        init(destination: URL, offset: Int64, onBytes: @escaping @Sendable (Int64) -> Void) {
            self.destination = destination
            self.offset = offset
            self.onBytes = onBytes
        }

        func setContinuation(_ continuation: CheckedContinuation<Void, Error>) {
            lock.lock()
            if let earlyOutcome {
                lock.unlock()
                continuation.resume(with: earlyOutcome)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }

        // La plage demandée doit suivre les redirections vers les serveurs de fichiers.
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            var redirected = request
            if offset > 0 { redirected.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
            completionHandler(redirected)
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            lock.lock()
            defer { lock.unlock() }
            do {
                switch status {
                case 206 where offset > 0:
                    let handle = try FileHandle(forWritingTo: destination)
                    try handle.seekToEnd()
                    self.handle = handle
                    written = offset
                case 200:
                    // Le serveur renvoie le fichier entier : on repart de zéro.
                    FileManager.default.createFile(atPath: destination.path, contents: nil)
                    handle = try FileHandle(forWritingTo: destination)
                    written = 0
                default:
                    throw TranscriberError.invalidOperation(
                        String(
                            format: NSLocalizedString(
                                "model.downloadFailed", bundle: .module,
                                value: "Downloading the model failed (HTTP %lld).",
                                comment: "%lld: HTTP status code."),
                            Int64(status)))
                }
                completionHandler(.allow)
            } catch {
                failure = error
                completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data)
        {
            lock.lock()
            do {
                try handle?.write(contentsOf: data)
                written += Int64(data.count)
            } catch {
                failure = error
                dataTask.cancel()
            }
            let total = written
            lock.unlock()
            onBytes(total)
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
        ) {
            let result: Result<Void, Error>
            lock.lock()
            try? handle?.close()
            handle = nil
            if let outcome = failure ?? error {
                result =
                    (outcome as? URLError)?.code == .cancelled
                    ? .failure(CancellationError()) : .failure(outcome)
            } else {
                result = .success(())
            }
            let waiting = continuation
            continuation = nil
            if waiting == nil { earlyOutcome = result }
            lock.unlock()
            waiting?.resume(with: result)
        }
    }
}
