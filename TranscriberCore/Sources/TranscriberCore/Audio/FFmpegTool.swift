import Foundation

/// Appel du binaire FFmpeg embarqué, utilisé uniquement pour les conteneurs qu'AVFoundation
/// ne sait pas ouvrir (MKV, WebM, AVI, WMV, FLV, OGG/Opus…). Aucune requête réseau (C1).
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

    /// Binaire livré dans le bundle, sinon celui du système (utile en développement).
    public static var executableURL: URL? {
        if let bundled = Bundle.main.url(forAuxiliaryExecutable: "ffmpeg") {
            return bundled
        }
        if let resource = Bundle.main.url(forResource: "ffmpeg", withExtension: nil, subdirectory: "bin") {
            return resource
        }
        for candidate in ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
    }

    public static var probeExecutableURL: URL? {
        if let bundled = Bundle.main.url(forAuxiliaryExecutable: "ffprobe") { return bundled }
        for candidate in ["/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe", "/usr/bin/ffprobe"] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
    }

    public static var isAvailable: Bool { executableURL != nil }

    // MARK: - Sondage

    public static func probe(_ url: URL) async throws -> ProbeResult {
        guard let ffprobe = probeExecutableURL else {
            // Sans ffprobe, on se rabat sur une durée inconnue et une piste unique.
            guard isAvailable else {
                throw TranscriberError.audioDecodingFailed(
                    String(
                        format: NSLocalizedString(
                            "audio.ffmpegMissing", bundle: .module,
                            value: "FFmpeg is required to read %@ but was not found.", comment: ""),
                        url.lastPathComponent))
            }
            return ProbeResult(
                duration: 0,
                audioTracks: [
                    AudioTrackInfo(
                        id: 0, trackID: 0, languageCode: nil, channelCount: 1, sampleRate: 16000,
                        title: nil)
                ])
        }

        let output = try await run(
            ffprobe,
            arguments: [
                "-v", "quiet", "-print_format", "json", "-show_format", "-show_streams",
                "-select_streams", "a", url.path,
            ])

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

        let decoded = try JSONDecoder().decode(Probe.self, from: Data(output.utf8))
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
        guard let ffmpeg = executableURL else {
            throw TranscriberError.audioDecodingFailed(
                String(
                    format: NSLocalizedString(
                        "audio.ffmpegMissing", bundle: .module,
                        value: "FFmpeg is required to read %@ but was not found.", comment: ""),
                    source.lastPathComponent))
        }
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

    @discardableResult
    static func run(_ executable: URL, arguments: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr
            // Isolation : pas d'héritage d'environnement inutile.
            process.environment = ["PATH": "/usr/bin:/bin"]

            process.terminationHandler = { proc in
                let out = String(
                    data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let err = String(
                    data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                if proc.terminationStatus == 0 {
                    continuation.resume(returning: out)
                } else {
                    continuation.resume(
                        throwing: TranscriberError.audioDecodingFailed(
                            err.isEmpty ? "code \(proc.terminationStatus)" : err))
                }
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: TranscriberError.audioDecodingFailed(error.localizedDescription))
            }
        }
    }
}
