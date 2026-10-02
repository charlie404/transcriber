import CryptoKit
import Foundation

/// Le téléchargeur yt-dlp : où il se trouve, s'il est encore d'actualité, et comment
/// l'installer sans passer par un gestionnaire de paquets (IMP-09).
///
/// L'application n'embarque pas yt-dlp : il change trop vite pour être figé dans une version
/// livrée. Les sites qu'il interroge modifient régulièrement leur distribution des flux, et
/// une version de plus de quelques mois se fait refuser, en général par un « HTTP Error 403 »
/// qui accuse le réseau alors que la cause est l'âge du téléchargeur. C'est pourquoi l'âge
/// est traité ici comme une donnée de premier plan, montrée avant l'échec plutôt qu'après.
public enum YtDlp {

    /// Qui a la charge du binaire, donc qui peut le mettre à jour.
    public enum Origin: String, Sendable, Hashable, Codable {
        /// Installé par l'application dans l'espace de travail : elle sait le remplacer.
        case managed
        /// Installé par l'utilisateur (Homebrew, MacPorts, à la main) : l'application n'y
        /// touche pas, elle se contente d'indiquer la commande de mise à jour.
        case external
    }

    public struct Installation: Sendable, Hashable {
        public let url: URL
        public let origin: Origin
        /// Telle que le binaire la rend, par exemple `2026.08.19`. Absente si l'exécution a
        /// échoué : le fichier est là mais ne répond pas.
        public let version: String?

        public init(url: URL, origin: Origin, version: String?) {
            self.url = url
            self.origin = origin
            self.version = version
        }

        public var releaseDate: Date? { YtDlp.releaseDate(ofVersion: version) }

        public func isStale(now: Date = Date()) -> Bool {
            YtDlp.isStale(version: version, now: now)
        }

        /// Commande à lancer soi-même pour une installation dont l'application n'a pas la
        /// charge. Nulle pour le binaire géré, qui se met à jour depuis l'application.
        public var manualUpdateCommand: String? {
            guard origin == .external else { return nil }
            if url.path.hasPrefix("/opt/homebrew/") || url.path.hasPrefix("/usr/local/") {
                return "brew upgrade yt-dlp"
            }
            return "\(url.path) -U"
        }
    }

    // MARK: - Emplacement

    /// Installations faites par l'utilisateur, dans l'ordre où elles sont cherchées.
    static let externalCandidates = [
        "/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp", "/opt/local/bin/yt-dlp",
        "/opt/homebrew/bin/youtube-dl", "/usr/local/bin/youtube-dl",
    ]

    public static func managedExecutable(in toolsDirectory: URL) -> URL {
        toolsDirectory.appendingPathComponent("yt-dlp", isDirectory: false)
    }

    /// Binaires présents, sans les exécuter.
    ///
    /// Le contrôle reste un test de fichier : une vue peut l'appeler pendant sa construction,
    /// alors que lire la version demande de lancer un processus et n'a rien à faire là.
    public static func candidates(managedIn toolsDirectory: URL?) -> [(URL, Origin)] {
        var found: [(URL, Origin)] = []
        if let toolsDirectory {
            let managed = managedExecutable(in: toolsDirectory)
            if FileManager.default.isExecutableFile(atPath: managed.path) {
                found.append((managed, .managed))
            }
        }
        for path in externalCandidates
        where FileManager.default.isExecutableFile(atPath: path) {
            found.append((URL(fileURLWithPath: path), .external))
        }
        return found
    }

    public static func isInstalled(managedIn toolsDirectory: URL?) -> Bool {
        !candidates(managedIn: toolsDirectory).isEmpty
    }

    /// Installation retenue : la plus récente des versions présentes.
    ///
    /// Prendre la plus récente plutôt que la première trouvée évite le piège où l'application
    /// installe un binaire à jour et continue pourtant d'échouer, parce qu'un exemplaire plus
    /// ancien restait prioritaire. À versions égales, celui que l'application gère l'emporte :
    /// c'est le seul qu'elle sait mettre à jour.
    public static func resolve(managedIn toolsDirectory: URL?) async -> Installation? {
        var installations: [Installation] = []
        for (url, origin) in candidates(managedIn: toolsDirectory) {
            installations.append(
                Installation(url: url, origin: origin, version: await version(of: url)))
        }
        return preferred(among: installations)
    }

    /// Départage les exemplaires trouvés. Séparé de `resolve` pour être vérifiable sans
    /// dépendre de ce qui est installé sur la machine qui exécute les tests.
    static func preferred(among installations: [Installation]) -> Installation? {
        installations.max { left, right in
            let leftDate = left.releaseDate ?? .distantPast
            let rightDate = right.releaseDate ?? .distantPast
            if leftDate != rightDate { return leftDate < rightDate }
            // À égalité, `max` garde le dernier des deux : le géré doit donc être « le plus
            // grand », ce que dit ce test lu dans ce sens.
            return right.origin == .managed && left.origin != .managed
        }
    }

    public static func version(of executable: URL) async -> String? {
        guard
            let result = try? await ProcessRunner.run(executable, arguments: ["--version"]),
            result.succeeded
        else { return nil }
        let version = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        return version.isEmpty ? nil : version
    }

    // MARK: - Fraîcheur

    /// Seuil retenu par yt-dlp lui-même pour avertir qu'une version est dépassée.
    public static let staleAfterDays = 90

    /// Date de publication déduite du numéro de version, de la forme `2026.08.19`.
    public static func releaseDate(ofVersion version: String?) -> Date? {
        guard let version else { return nil }
        let numbers = version.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard numbers.count >= 3, numbers[0] >= 2000, (1...12).contains(numbers[1]),
            (1...31).contains(numbers[2])
        else { return nil }
        var components = DateComponents()
        components.year = numbers[0]
        components.month = numbers[1]
        components.day = numbers[2]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar.date(from: components)
    }

    /// Une version illisible n'est pas déclarée périmée : mieux vaut ne rien affirmer que
    /// pousser à réinstaller un binaire qui fonctionne.
    public static func isStale(version: String?, now: Date = Date()) -> Bool {
        guard let date = releaseDate(ofVersion: version) else { return false }
        let days = Calendar(identifier: .gregorian).dateComponents([.day], from: date, to: now).day
        return (days ?? 0) > staleAfterDays
    }

    // MARK: - Installation

    static let releasesLatestURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest")!

    /// Nom du binaire universel autonome publié pour macOS, qui n'exige ni Python ni
    /// gestionnaire de paquets.
    static let assetName = "yt-dlp_macos"

    static func downloadURL(version: String, asset: String) -> URL? {
        URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/\(version)/\(asset)")
    }

    /// Dernière version publiée, lue dans la redirection de l'adresse « latest ».
    ///
    /// Passer par la redirection plutôt que par l'interface de programmation du site évite
    /// son quota par adresse, qu'un réseau d'entreprise partagé épuise sans prévenir.
    public static func latestPublishedVersion() async throws -> String {
        var request = URLRequest(url: releasesLatestURL)
        request.httpMethod = "HEAD"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let finalURL = response.url, finalURL.pathComponents.count >= 2,
            finalURL.pathComponents[finalURL.pathComponents.count - 2] == "tag"
        else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "ytdlp.unknownLatestRelease", bundle: .module,
                    value: "Could not tell which yt-dlp release is the most recent one.",
                    comment: ""))
        }
        return finalURL.lastPathComponent
    }

    public enum InstallStage: Sendable, Hashable {
        case findingRelease
        case downloading(fraction: Double)
        case verifying
        case finishing
    }

    /// Issue d'une installation ou d'une recherche de mise à jour.
    public enum InstallOutcome: Sendable, Hashable {
        /// Une version a été téléchargée, vérifiée et posée.
        case installed(Installation)
        /// L'exemplaire géré est déjà à la dernière version publiée : rien n'a été téléchargé.
        case alreadyUpToDate(Installation)

        public var installation: Installation {
            switch self {
            case .installed(let installation), .alreadyUpToDate(let installation):
                return installation
            }
        }
    }

    /// Accès au réseau de l'installation, remplacé dans les tests.
    struct Transport: Sendable {
        var latestVersion: @Sendable () async throws -> String
        var data: @Sendable (URL) async throws -> Data
        var download: @Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> URL
        /// Vérifie la signature de la liste d'empreintes (document, signature).
        var verifySignature: @Sendable (Data, Data) throws -> Void

        static let live = Transport(
            latestVersion: { try await YtDlp.latestPublishedVersion() },
            data: { url in try await YtDlp.fetchData(url) },
            download: { url, progress in try await YtDlp.download(url, onProgress: progress) },
            verifySignature: { document, signature in
                try YtDlpSignature.verify(document: document, signature: signature)
            })
    }

    /// Télécharge le binaire autonome et le pose dans l'espace de travail, sauf s'il y est
    /// déjà à la dernière version.
    ///
    /// L'empreinte publiée avec la version est vérifiée avant d'écrire quoi que ce soit, et
    /// la liste d'empreintes elle-même doit porter la signature du projet : l'application
    /// installe un exécutable qu'elle lance ensuite elle-même, un fichier tronqué ou
    /// substitué ne doit pas atteindre le disque.
    @discardableResult
    public static func install(
        into toolsDirectory: URL,
        onStage: (@Sendable (InstallStage) -> Void)? = nil
    ) async throws -> Installation {
        try await update(into: toolsDirectory, onStage: onStage).installation
    }

    /// Cherche la dernière version publiée et ne la télécharge que si l'exemplaire géré est
    /// absent, muet, ou d'une autre version.
    ///
    /// « Rechercher une mise à jour » retéléchargeait les quelque 37 Mo du binaire à chaque
    /// clic, y compris sur une connexion mesurée, sans jamais dire qu'il était déjà à jour.
    public static func update(
        into toolsDirectory: URL,
        onStage: (@Sendable (InstallStage) -> Void)? = nil
    ) async throws -> InstallOutcome {
        try await update(into: toolsDirectory, onStage: onStage, transport: .live)
    }

    static func update(
        into toolsDirectory: URL,
        onStage: (@Sendable (InstallStage) -> Void)?,
        transport: Transport
    ) async throws -> InstallOutcome {
        onStage?(.findingRelease)
        let version = try await transport.latestVersion()

        let current = managedExecutable(in: toolsDirectory)
        if FileManager.default.isExecutableFile(atPath: current.path),
            let installedVersion = await self.version(of: current), installedVersion == version
        {
            return .alreadyUpToDate(
                Installation(url: current, origin: .managed, version: installedVersion))
        }

        guard let binaryURL = downloadURL(version: version, asset: assetName),
            let sumsURL = downloadURL(version: version, asset: "SHA2-256SUMS"),
            let signatureURL = downloadURL(version: version, asset: "SHA2-256SUMS.sig")
        else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "ytdlp.unknownLatestRelease", bundle: .module,
                    value: "Could not tell which yt-dlp release is the most recent one.",
                    comment: ""))
        }

        // L'empreinte est prise sur la version exacte téléchargée, jamais sur « latest » :
        // une publication survenant entre les deux requêtes ferait sinon comparer un binaire
        // à l'empreinte d'un autre, et l'installation échouerait sans raison lisible.
        let sumsData = try await transport.data(sumsURL)
        let signatureData = try await transport.data(signatureURL)
        do {
            try transport.verifySignature(sumsData, signatureData)
        } catch {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "ytdlp.badSignature", bundle: .module,
                    value:
                        "The checksum list of this yt-dlp release is not signed by the yt-dlp project key. Nothing was installed.",
                    comment: "Error when the OpenPGP signature of the yt-dlp release does not verify."))
        }
        guard
            let expected = checksum(
                forAsset: assetName, in: String(decoding: sumsData, as: UTF8.self))
        else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "ytdlp.missingChecksum", bundle: .module,
                    value: "The published checksum for this yt-dlp release could not be read.",
                    comment: ""))
        }

        let temporary = try await transport.download(binaryURL) { fraction in
            onStage?(.downloading(fraction: fraction))
        }
        defer { try? FileManager.default.removeItem(at: temporary) }

        onStage?(.verifying)
        let actual = try sha256(ofFileAt: temporary)
        guard actual.caseInsensitiveCompare(expected) == .orderedSame else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "ytdlp.checksumMismatch", bundle: .module,
                    value:
                        "The downloaded file does not match the checksum published with this release. Nothing was installed.",
                    comment: ""))
        }

        onStage?(.finishing)
        try FileManager.default.createDirectory(at: toolsDirectory, withIntermediateDirectories: true)
        let destination = managedExecutable(in: toolsDirectory)
        let staged = toolsDirectory.appendingPathComponent("yt-dlp.\(UUID().uuidString).part")
        try FileManager.default.copyItem(at: temporary, to: staged)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)

        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: staged)
        } else {
            try FileManager.default.moveItem(at: staged, to: destination)
        }

        // Un binaire qui ne répond pas est un binaire inutilisable : le constater ici évite
        // d'annoncer une installation réussie que le premier import démentira.
        guard let installed = await self.version(of: destination) else {
            try? FileManager.default.removeItem(at: destination)
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "ytdlp.doesNotRun", bundle: .module,
                    value: "The downloaded yt-dlp does not run on this Mac.", comment: ""))
        }
        return .installed(Installation(url: destination, origin: .managed, version: installed))
    }

    /// Lit un petit fichier de la publication en exigeant une réponse 200 : une page d'erreur
    /// prise pour une liste d'empreintes ferait échouer la vérification sans dire pourquoi.
    static func fetchData(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw TranscriberError.invalidOperation(
                String(
                    format: NSLocalizedString(
                        "ytdlp.downloadFailed", bundle: .module,
                        value: "Downloading yt-dlp failed (HTTP %lld).", comment: ""),
                    Int64(http.statusCode)))
        }
        return data
    }

    /// Retire le binaire géré. Sans effet sur une installation faite par l'utilisateur.
    public static func removeManaged(in toolsDirectory: URL) throws {
        let managed = managedExecutable(in: toolsDirectory)
        guard FileManager.default.fileExists(atPath: managed.path) else { return }
        try FileManager.default.removeItem(at: managed)
    }

    // MARK: - Empreintes

    /// Lit une ligne « empreinte  nom-de-fichier » du manifeste publié avec la version.
    static func checksum(forAsset asset: String, in manifest: String) -> String? {
        for line in manifest.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 2, fields[fields.count - 1] == asset else { continue }
            return String(fields[0])
        }
        return nil
    }

    /// Empreinte calculée par blocs : le binaire pèse une quarantaine de mégaoctets, le
    /// charger d'un bloc en mémoire pour le hacher n'apporte rien.
    static func sha256(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Téléchargement rendant compte de son avancement

    /// Télécharge le fichier et rend son emplacement, à charge de l'appelant de le retirer.
    ///
    /// Le délégué est posé sur la session, et non passé aux méthodes asynchrones de
    /// `URLSession` : celles-ci acceptent bien un délégué de tâche, mais ne lui transmettent
    /// pas l'avancement d'un téléchargement. Mesuré, il ne recevait aucun appel, et la barre
    /// serait restée à zéro d'un bout à l'autre.
    static func download(_ url: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws
        -> URL
    {
        let reporter = DownloadReporter(onProgress: onProgress)
        let session = URLSession(configuration: .default, delegate: reporter, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { continuation in
            reporter.continuation = continuation
            session.downloadTask(with: url).resume()
        }
    }

    /// Suit un téléchargement : avancement, mise à l'abri du fichier, puis reprise de
    /// l'attente de l'appelant.
    private final class DownloadReporter: NSObject, URLSessionDownloadDelegate, @unchecked Sendable
    {
        private let onProgress: @Sendable (Double) -> Void
        private let lock = NSLock()
        private var pending: CheckedContinuation<URL, Error>?

        init(onProgress: @escaping @Sendable (Double) -> Void) {
            self.onProgress = onProgress
        }

        var continuation: CheckedContinuation<URL, Error>? {
            get { lock.lock(); defer { lock.unlock() }; return pending }
            set { lock.lock(); pending = newValue; lock.unlock() }
        }

        /// Reprend l'attente une seule fois : une erreur suivant une fin de téléchargement
        /// relancerait sinon une continuation déjà consommée, ce qui arrête le programme.
        private func resume(_ result: Result<URL, Error>) {
            lock.lock()
            let waiting = pending
            pending = nil
            lock.unlock()
            waiting?.resume(with: result)
        }

        func urlSession(
            _ session: URLSession, downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            guard totalBytesExpectedToWrite > 0 else { return }
            onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        }

        func urlSession(
            _ session: URLSession, downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            if let response = downloadTask.response as? HTTPURLResponse,
                response.statusCode != 200
            {
                resume(
                    .failure(
                        TranscriberError.invalidOperation(
                            String(
                                format: NSLocalizedString(
                                    "ytdlp.downloadFailed", bundle: .module,
                                    value: "Downloading yt-dlp failed (HTTP %lld).", comment: ""),
                                Int64(response.statusCode)))))
                return
            }
            // Le fichier remis ici disparaît au retour de cette méthode : il faut le mettre
            // de côté maintenant, pas plus tard.
            let kept = FileManager.default.temporaryDirectory
                .appendingPathComponent("yt-dlp-\(UUID().uuidString)")
            do {
                try FileManager.default.moveItem(at: location, to: kept)
                resume(.success(kept))
            } catch {
                resume(.failure(error))
            }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
        ) {
            guard let error else { return }
            resume(.failure(error))
        }
    }
}
