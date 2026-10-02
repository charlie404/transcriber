import Foundation

/// Appel des binaires FFmpeg (`ffmpeg`, `ffprobe`), utilisés pour les conteneurs
/// qu'AVFoundation ne sait pas ouvrir (MKV, WebM, AVI, WMV, FLV…). Aucune requête réseau (C1).
public enum FFmpegTool {

    public struct ProbeResult: Sendable {
        public let duration: Double
        public let audioTracks: [AudioTrackInfo]
        /// Date de prise de vue ou d'enregistrement déclarée par le conteneur.
        public let creationDate: Date?

        public init(duration: Double, audioTracks: [AudioTrackInfo], creationDate: Date? = nil) {
            self.duration = duration
            self.audioTracks = audioTracks
            self.creationDate = creationDate
        }
    }

    // MARK: - Emplacement

    /// Dossiers du système, après le bundle : Homebrew sur puce Apple, Homebrew sur Intel,
    /// MacPorts. `/usr/bin` n'en fait pas partie, macOS n'y livre aucun FFmpeg.
    public static let systemDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]

    /// Sous-dossiers d'une application où l'outil peut être embarqué : `Resources/bin`, où la
    /// distribution le dépose, puis `MacOS`, l'emplacement des exécutables auxiliaires.
    static let bundledSubdirectories = ["Contents/Resources/bin", "Contents/MacOS"]

    /// Recherche commune aux deux outils.
    ///
    /// Les deux suivaient des listes différentes : `ffprobe` n'était pas cherché dans
    /// `Resources/bin`, là où la distribution le dépose, et un FFmpeg livré avec
    /// l'application aurait laissé les MKV à une durée nulle et une piste unique.
    static func locate(
        _ tool: String,
        applications: [@Sendable () -> URL?] = CoreResources.candidateApplications(),
        systemDirectories: [String] = systemDirectories
    ) -> URL? {
        for application in applications {
            guard let root = application() else { continue }
            for subdirectory in bundledSubdirectories {
                let candidate = root.appendingPathComponent(subdirectory)
                    .appendingPathComponent(tool, isDirectory: false)
                if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
            }
        }
        for directory in systemDirectories {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent(tool)
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    /// Binaire livré dans l'application, sinon celui du système.
    public static var executableURL: URL? { locate("ffmpeg") }

    public static var probeExecutableURL: URL? { locate("ffprobe") }

    public static var isAvailable: Bool { executableURL != nil }

    /// État de FFmpeg, pour l'afficher avant qu'un import n'échoue.
    public struct Installation: Sendable, Hashable {
        public let ffmpeg: URL?
        public let ffprobe: URL?

        /// Vrai quand `ffmpeg` vient d'une application et non d'un gestionnaire de paquets.
        public var isBundled: Bool {
            guard let path = ffmpeg?.path else { return false }
            return path.contains(".app/Contents/")
        }
    }

    public static var installation: Installation {
        Installation(ffmpeg: executableURL, ffprobe: probeExecutableURL)
    }

    /// Message d'absence : il dit ce qui manque, pourquoi c'est anormal pour une application
    /// livrée avec FFmpeg, et où une copie installée à part est aussi cherchée.
    ///
    /// L'ancien message se contentait de « FFmpeg est requis » : l'utilisateur ne savait ni
    /// quoi installer ni où le poser, et un FFmpeg de MacPorts restait invisible.
    static func missingMessage(for file: URL) -> String {
        String(
            format: NSLocalizedString(
                "audio.ffmpegNotFound", bundle: .module,
                value:
                    "FFmpeg is needed to read “%1$@” and was not found. It normally ships inside Transcriber, and reinstalling the app restores it. A copy installed with Homebrew or MacPorts is also used when it is in one of these folders: %2$@.",
                comment:
                    "Error shown when FFmpeg cannot be found. %1$@: file name. %2$@: list of folders, such as /opt/homebrew/bin, /usr/local/bin, /opt/local/bin."
            ),
            file.lastPathComponent, systemDirectories.joined(separator: ", "))
    }

    // MARK: - Sondage

    /// Arguments de `ffprobe`. Le niveau « error » et non « quiet » : en silence, un fichier
    /// abîmé ne laissait comme explication que « code 1 ».
    static func probeArguments(for url: URL) -> [String] {
        [
            "-v", "error", "-print_format", "json", "-show_format", "-show_streams",
            "-select_streams", "a", url.path,
        ]
    }

    public static func probe(_ url: URL) async throws -> ProbeResult {
        guard let ffprobe = probeExecutableURL else {
            // Sans ffprobe, on se rabat sur une durée inconnue et une piste unique.
            guard isAvailable else { throw TranscriberError.ffmpegMissing(url) }
            return ProbeResult(
                duration: 0,
                audioTracks: [
                    AudioTrackInfo(
                        id: 0, trackID: 0, languageCode: nil, channelCount: 1, sampleRate: 16000,
                        title: nil)
                ])
        }

        let result = try await ProcessRunner.run(ffprobe, arguments: probeArguments(for: url))
        guard result.succeeded else {
            throw TranscriberError.unreadableMedia(
                url, detail: Self.firstMeaningfulLine(of: result.standardError))
        }

        struct Probe: Decodable {
            struct Format: Decodable {
                let duration: String?
                let tags: [String: String]?
            }
            struct Stream: Decodable {
                let index: Int
                let channels: Int?
                let sample_rate: String?
                let tags: [String: String]?
            }
            let format: Format?
            let streams: [Stream]?
        }

        guard let decoded = try? JSONDecoder().decode(Probe.self, from: Data(result.standardOutput.utf8))
        else {
            throw TranscriberError.unreadableMedia(url, detail: nil)
        }
        let duration = Double(decoded.format?.duration ?? "") ?? 0
        let tracks = (decoded.streams ?? []).enumerated().map { offset, stream in
            AudioTrackInfo(
                id: offset,
                trackID: Int32(stream.index),
                languageCode: stream.tags?["language"],
                channelCount: stream.channels ?? 1,
                sampleRate: Double(stream.sample_rate ?? "") ?? 16000,
                title: stream.tags?["title"])
        }
        // La date vit tantôt dans les tags du conteneur, tantôt dans ceux du premier flux
        // selon le format et le logiciel qui a écrit le fichier.
        let dateTags = ["creation_time", "date", "encoded_date", "com.apple.quicktime.creationdate"]
        var creation: Date?
        for key in dateTags {
            if let raw = decoded.format?.tags?[key], let date = parseMediaDate(raw) {
                creation = date
                break
            }
        }
        if creation == nil {
            for stream in decoded.streams ?? [] {
                for key in dateTags {
                    if let raw = stream.tags?[key], let date = parseMediaDate(raw) {
                        creation = date
                        break
                    }
                }
                if creation != nil { break }
            }
        }
        return ProbeResult(duration: duration, audioTracks: tracks, creationDate: creation)
    }

    /// Lit une date de conteneur, et écarte celles qui ne veulent rien dire.
    ///
    /// Un fichier issu d'un appareil mal réglé porte souvent l'époque QuickTime (1904) ou
    /// une date dans le futur : les afficher serait pire que de n'afficher que la date
    /// d'import.
    static func parseMediaDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        var date: Date?
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        date = iso.date(from: trimmed)
        if date == nil {
            iso.formatOptions = [.withInternetDateTime]
            date = iso.date(from: trimmed)
        }
        if date == nil {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd", "yyyy"] {
                formatter.dateFormat = format
                if let parsed = formatter.date(from: trimmed) {
                    date = parsed
                    break
                }
            }
        }
        guard let date else { return nil }
        let lowerBound = Date(timeIntervalSince1970: 0)
        let upperBound = Date().addingTimeInterval(86400)
        return (lowerBound...upperBound).contains(date) ? date : nil
    }

    // MARK: - Décodage

    /// Décode la piste demandée en WAV PCM 16 bits, mono, 16 kHz.
    public static func decodeToWav(
        source: URL, destination: URL, trackIndex: Int = 0, channels: Int = 1
    ) async throws {
        guard let ffmpeg = executableURL else { throw TranscriberError.ffmpegMissing(source) }
        try? FileManager.default.removeItem(at: destination)
        _ = try await run(
            ffmpeg,
            arguments: [
                "-nostdin", "-hide_banner", "-loglevel", "error",
                "-i", source.path,
                "-map", "0:a:\(trackIndex)",
                "-vn", "-ac", "\(max(1, channels))", "-ar", "16000",
                "-c:a", "pcm_s16le", "-f", "wav",
                destination.path,
            ])
    }

    // MARK: - Exécution

    /// Lance l'outil et rend sa sortie standard.
    ///
    /// Passe par `ProcessRunner`, qui lit les tubes pendant l'exécution : lire stdout et
    /// stderr seulement à la fin du processus bloquait FFmpeg dès que son journal dépassait
    /// les 64 Kio d'un tube, ce qu'un fichier abîmé produit en une seconde, et figeait toute
    /// la file de traitement. L'annulation de la tâche arrête aussi le processus.
    @discardableResult
    static func run(_ executable: URL, arguments: [String]) async throws -> String {
        let result: ProcessRunner.Result
        do {
            result = try await ProcessRunner.run(executable, arguments: arguments)
        } catch let error as CancellationError {
            throw error
        } catch {
            throw TranscriberError.audioDecodingFailed(error.localizedDescription)
        }
        guard result.succeeded else {
            throw TranscriberError.audioDecodingFailed(failureSummary(result))
        }
        return result.standardOutput
    }

    /// Nombre de lignes du journal gardées pour expliquer un échec.
    static let keptErrorLines = 3

    /// Les dernières lignes du journal d'erreur, qui disent pourquoi l'outil s'est arrêté.
    ///
    /// Le journal entier remontait comme raison d'échec : plus d'une centaine de lignes pour
    /// un MP3 abîmé, illisibles dans une alerte.
    static func failureSummary(_ result: ProcessRunner.Result) -> String {
        let lines = result.standardError
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else {
            return String(
                format: NSLocalizedString(
                    "audio.toolExitCode", bundle: .module,
                    value: "the decoder stopped with code %lld",
                    comment: "Reason of a decoding failure when FFmpeg printed nothing. %lld: exit code."),
                Int64(result.exitCode))
        }
        let kept = lines.suffix(keptErrorLines).map { line in
            line.count > 300 ? String(line.prefix(300)) + "…" : line
        }
        return kept.joined(separator: "\n")
    }

    /// Première ligne utile d'un journal d'erreur, sans le préfixe du fichier que `ffprobe`
    /// répète en tête de chaque message.
    static func firstMeaningfulLine(of log: String) -> String? {
        guard
            let line = log.split(whereSeparator: \.isNewline)
                .map({ $0.trimmingCharacters(in: .whitespaces) })
                .first(where: { !$0.isEmpty })
        else { return nil }
        // « /chemin/fichier.mp4: Invalid data found when processing input »
        if let range = line.range(of: ": ", options: .backwards) {
            let message = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if !message.isEmpty { return String(message.prefix(300)) }
        }
        return String(line.prefix(300))
    }
}
