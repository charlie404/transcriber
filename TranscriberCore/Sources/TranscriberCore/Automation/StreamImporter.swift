import Foundation

/// Import depuis une adresse en ligne via yt-dlp (IMP-09).
///
/// Désactivé par défaut, et sans effet tant qu'un téléchargeur n'est pas installé :
/// l'application n'en embarque aucun, elle sait seulement en poser un dans l'espace de
/// travail à la demande (voir `YtDlp`).
public struct StreamImporter: Sendable {

    public struct MediaInformation: Sendable, Hashable {
        public let title: String
        public let duration: Double
        public let uploader: String?
    }

    /// Étape en cours, telle que la sortie du téléchargeur la donne.
    public enum Stage: Sendable, Hashable {
        case preparing
        case downloading
        case converting
    }

    public struct Progress: Sendable, Hashable {
        public let stage: Stage
        /// Part accomplie, quand le téléchargeur la donne.
        public let fraction: Double?

        public init(stage: Stage, fraction: Double? = nil) {
            self.stage = stage
            self.fraction = fraction
        }
    }

    /// Dossier des outils de l'espace de travail, où vit le binaire que l'application gère.
    public let toolsDirectory: URL?

    public init(toolsDirectory: URL? = nil) {
        self.toolsDirectory = toolsDirectory
    }

    public static let installationHint = NSLocalizedString(
        "import.stream.installationHint", bundle: .module,
        value:
            "Install yt-dlp to import from a web address. Transcriber can download it for you, or you can install it yourself with “brew install yt-dlp”.",
        comment: "")

    public func installation() async -> YtDlp.Installation? {
        await YtDlp.resolve(managedIn: toolsDirectory)
    }

    public var isAvailable: Bool { YtDlp.isInstalled(managedIn: toolsDirectory) }

    // MARK: - Interrogation

    public func information(of address: String) async throws -> MediaInformation {
        let tool = try await requireTool()
        let result = try await ProcessRunner.run(
            tool.url,
            arguments: ["--dump-single-json", "--skip-download", address])
        guard result.succeeded else {
            throw failure(result, tool: tool)
        }
        guard let data = result.standardOutput.data(using: .utf8),
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw TranscriberError.streamImportFailed(
                NSLocalizedString(
                    "import.stream.unexpectedResponse", bundle: .module,
                    value: "unexpected response from the downloader", comment: ""))
        }
        return MediaInformation(
            title: object["title"] as? String
                ?? NSLocalizedString(
                    "import.stream.defaultTitle", bundle: .module, value: "Imported Media",
                    comment: ""),
            duration: object["duration"] as? Double ?? 0,
            uploader: object["uploader"] as? String)
    }

    // MARK: - Téléchargement

    /// Récupère la piste audio et rend le fichier obtenu, posé dans le dossier indiqué.
    @discardableResult
    public func download(
        _ address: String, into directory: URL,
        onProgress: (@Sendable (Progress) -> Void)? = nil
    ) async throws -> URL {
        let tool = try await requireTool()

        // yt-dlp confie l'extraction de la piste audio à FFmpeg, qu'il cherche dans le chemin
        // d'exécution. L'application lance ses processus dans un environnement dépouillé :
        // sans cette indication explicite, le média est intégralement téléchargé, puis perdu
        // sur un « ffprobe and ffmpeg not found » survenant après coup. Sans FFmpeg, on
        // demande un flux qu'AVFoundation lit tel quel plutôt que d'échouer d'emblée.
        let ffmpeg = FFmpegTool.executableURL

        onProgress?(Progress(stage: .preparing))

        // Le téléchargeur écrit dans un dossier à lui, vidé ensuite : un média partiel ou un
        // conteneur intermédiaire abandonné par un échec de conversion n'a rien à faire au
        // milieu des enregistrements, où il serait pris pour un fichier importable.
        let staging = directory.appendingPathComponent(
            ".stream-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let template = staging.appendingPathComponent("%(title).120B.%(ext)s").path
        let result = try await ProcessRunner.run(
            tool.url,
            arguments: Self.downloadArguments(
                address: address, template: template,
                ffmpegDirectory: ffmpeg?.deletingLastPathComponent()),
            onOutputLine: { line in
                if let progress = Self.progress(fromLine: line) { onProgress?(progress) }
            })

        guard result.succeeded else {
            throw failure(result, tool: tool, ffmpegAvailable: ffmpeg != nil)
        }

        let files = try FileManager.default.contentsOfDirectory(
            at: staging, includingPropertiesForKeys: [.contentModificationDateKey])
        guard
            let produced = files
                .filter({ MediaFormats.isSupported($0) })
                .max(by: { lhs, rhs in
                    let left = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]))?
                        .contentModificationDate ?? .distantPast
                    let right = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]))?
                        .contentModificationDate ?? .distantPast
                    return left < right
                })
        else {
            throw TranscriberError.streamImportFailed(
                NSLocalizedString(
                    "import.stream.noAudioFile", bundle: .module,
                    value: "no audio file was retrieved", comment: ""))
        }

        return try Self.place(produced, in: directory)
    }

    /// Range le fichier obtenu, sans multiplier les exemplaires d'un même média.
    ///
    /// Un même média redemandé doit retomber sur le fichier déjà là. Le téléchargeur s'en
    /// chargeait tant qu'il écrivait directement dans le dossier des enregistrements ; depuis
    /// qu'il travaille à l'écart, la question se pose ici, et suffixer aveuglément laisserait
    /// un fichier de plus à chaque tentative, pour un enregistrement que la bibliothèque
    /// écarterait ensuite comme doublon.
    ///
    /// Le nom ne suffit pas à conclure, deux médias distincts le partageant parfois : c'est
    /// l'empreinte qui tranche, la même que celle du dédoublonnage de la bibliothèque.
    static func place(_ file: URL, in directory: URL) throws -> URL {
        let destination = directory.appendingPathComponent(file.lastPathComponent)
        guard FileManager.default.fileExists(atPath: destination.path) else {
            try FileManager.default.moveItem(at: file, to: destination)
            return destination
        }
        let existing = try? AudioNormalizer.quickChecksum(of: destination)
        let fresh = try? AudioNormalizer.quickChecksum(of: file)
        if let existing, let fresh, existing == fresh {
            try? FileManager.default.removeItem(at: file)
            return destination
        }
        let free = availableURL(for: destination)
        try FileManager.default.moveItem(at: file, to: free)
        return free
    }

    /// Formats demandés quand FFmpeg manque : un flux audio AAC, ou à défaut une vidéo MP4,
    /// qu'AVFoundation décode sans conversion préalable.
    ///
    /// Aucun repli sur « best » : il acceptait n'importe quel conteneur (WebM, MKV), téléchargé
    /// en entier puis refusé à l'import faute de FFmpeg. Sans format lisible, le téléchargeur
    /// renonce avant tout téléchargement, et l'échec nomme FFmpeg.
    static let formatsReadableWithoutFFmpeg =
        "bestaudio[ext=m4a]/bestaudio[acodec^=mp4a]/best[ext=mp4]"

    /// Explication ajoutée quand le téléchargeur n'a trouvé aucun des formats demandés faute
    /// de FFmpeg : sa propre réponse, « Requested format is not available », ne dit pas ce qui
    /// manque.
    static func missingFFmpegExplanation(for lines: [String], ffmpegAvailable: Bool) -> String? {
        guard !ffmpegAvailable,
            lines.contains(where: {
                $0.localizedCaseInsensitiveContains("Requested format is not available")
            })
        else { return nil }
        return NSLocalizedString(
            "import.stream.needsFFmpeg", bundle: .module,
            value:
                "The site offers no audio format that Transcriber can read without FFmpeg, and FFmpeg was not found. FFmpeg normally ships inside Transcriber: reinstalling the app restores it.",
            comment: "Import from a web address failed because FFmpeg is missing.")
    }

    /// Arguments du téléchargement.
    ///
    /// Aucune option ne réduit la verbosité : les avertissements sont la seule voie par
    /// laquelle le téléchargeur annonce sa propre péremption, et les taire ne laissait de
    /// ses échecs que le symptôme.
    static func downloadArguments(address: String, template: String, ffmpegDirectory: URL?)
        -> [String]
    {
        var arguments = ["--no-playlist"]
        if let ffmpegDirectory {
            arguments += [
                "-x", "--audio-format", "m4a", "--ffmpeg-location", ffmpegDirectory.path,
            ]
        } else {
            // Sans FFmpeg, `-x` échouerait après le téléchargement complet du média.
            arguments += ["-f", formatsReadableWithoutFFmpeg]
        }
        // Une progression réécrite en place ne franchit pas un tube : sans cette option,
        // l'avancement n'arriverait qu'à la fin, quand il ne sert plus.
        arguments += ["--newline", "-o", template, address]
        return arguments
    }

    /// Nom libre voisin, pour un média homonyme mais différent.
    static func availableURL(for url: URL) -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        let directory = url.deletingLastPathComponent()
        for index in 2...999 {
            let candidate = directory
                .appendingPathComponent("\(base) \(index)")
                .appendingPathExtension(ext)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return url
    }

    // MARK: - Lecture de la sortie

    /// Traduit une ligne du téléchargeur en avancement.
    static func progress(fromLine line: String) -> Progress? {
        if line.hasPrefix("[ExtractAudio]") || line.hasPrefix("[Merger]") {
            return Progress(stage: .converting)
        }
        guard line.hasPrefix("[download]") else { return nil }
        guard let percent = line.split(whereSeparator: \.isWhitespace)
            .first(where: { $0.hasSuffix("%") })
            .map({ $0.dropLast() })
            .flatMap({ Double($0) })
        else {
            return Progress(stage: .downloading)
        }
        return Progress(stage: .downloading, fraction: min(1, max(0, percent / 100)))
    }

    /// Message d'échec, construit à partir de ce que le téléchargeur a dit.
    ///
    /// Les lignes d'erreur sont gardées telles quelles, mais l'âge du binaire est ajouté en
    /// tête quand il dépasse le seuil : un refus du site (« HTTP Error 403 ») désigne le
    /// réseau alors que la cause habituelle est un téléchargeur que le site a dépassé.
    private func failure(
        _ result: ProcessRunner.Result, tool: YtDlp.Installation, ffmpegAvailable: Bool = true
    ) -> Error {
        var reasons: [String] = []
        let reported = Self.significantLines(
            standardError: result.standardError, standardOutput: result.standardOutput)
        if let explanation = Self.missingFFmpegExplanation(
            for: reported, ffmpegAvailable: ffmpegAvailable)
        {
            reasons.append(explanation)
        }
        if tool.isStale(), let version = tool.version {
            reasons.append(
                String(
                    format: NSLocalizedString(
                        "import.stream.outdated", bundle: .module,
                        value:
                            "yt-dlp %1$@ is more than %2$lld days old. Sites regularly stop working with older versions, which is the most common cause of this failure.",
                        comment: ""), version, Int64(YtDlp.staleAfterDays)))
        }
        reasons.append(contentsOf: reported)
        if reasons.isEmpty {
            reasons.append(
                String(
                    format: NSLocalizedString(
                        "import.stream.exitCode", bundle: .module,
                        value: "the downloader stopped with code %lld", comment: ""),
                    Int64(result.exitCode)))
        }
        return TranscriberError.streamImportFailed(reasons.joined(separator: "\n"))
    }

    /// Garde les lignes qui expliquent l'échec, et laisse le reste.
    ///
    /// Les avertissements sont retenus au même titre que les erreurs : c'est là que le
    /// téléchargeur signale sa propre péremption, et les taire ne laissait à l'utilisateur
    /// que le symptôme, jamais la cause.
    static func significantLines(standardError: String, standardOutput: String) -> [String] {
        let lines = (standardError + "\n" + standardOutput)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var kept: [String] = []
        for line in lines
        where line.hasPrefix("ERROR:") || line.hasPrefix("WARNING:") || line.hasPrefix("yt-dlp:") {
            let cleaned = line.replacingOccurrences(of: "ERROR: ", with: "")
            if !kept.contains(cleaned) { kept.append(cleaned) }
        }
        return kept
    }

    private func requireTool() async throws -> YtDlp.Installation {
        guard let tool = await installation() else {
            throw TranscriberError.streamImportFailed(Self.installationHint)
        }
        return tool
    }
}
