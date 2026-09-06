import Foundation

/// Import depuis une adresse en ligne via yt-dlp (IMP-09).
///
/// Désactivé par défaut, et sans effet tant que l'utilisateur n'a pas installé yt-dlp
/// lui-même : l'application n'embarque aucun téléchargeur.
public struct StreamImporter: Sendable {

    public struct MediaInformation: Sendable, Hashable {
        public let title: String
        public let duration: Double
        public let uploader: String?
    }

    public init() {}

    public static var executableURL: URL? {
        for candidate in [
            "/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp", "/opt/homebrew/bin/youtube-dl",
            "/usr/local/bin/youtube-dl",
        ] where FileManager.default.isExecutableFile(atPath: candidate) {
            return URL(fileURLWithPath: candidate)
        }
        return nil
    }

    public static var isAvailable: Bool { executableURL != nil }

    public static let installationHint = NSLocalizedString(
        "import.stream.installationHint", bundle: .module,
        value:
            "Install yt-dlp (for example, run “brew install yt-dlp”) to import from a web address.",
        comment: "")

    public func information(of address: String) async throws -> MediaInformation {
        guard let executable = Self.executableURL else {
            throw TranscriberError.invalidOperation(Self.installationHint)
        }
        let output = try await FFmpegTool.run(
            executable, arguments: ["--no-warnings", "--dump-single-json", "--skip-download", address])
        guard let data = output.data(using: .utf8),
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw TranscriberError.invalidOperation(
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

    /// Télécharge la piste audio dans le dossier indiqué et renvoie le fichier obtenu.
    public func download(_ address: String, into directory: URL) async throws -> URL {
        guard let executable = Self.executableURL else {
            throw TranscriberError.invalidOperation(Self.installationHint)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let template = directory.appendingPathComponent("%(title).120B.%(ext)s").path

        _ = try await FFmpegTool.run(
            executable,
            arguments: [
                "--no-warnings", "--no-playlist", "-x", "--audio-format", "m4a",
                "-o", template, address,
            ])

        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        guard
            let newest = files
                .filter({ MediaFormats.isSupported($0) })
                .max(by: { lhs, rhs in
                    let left = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]))?
                        .contentModificationDate ?? .distantPast
                    let right = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]))?
                        .contentModificationDate ?? .distantPast
                    return left < right
                })
        else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "import.stream.noAudioFile", bundle: .module,
                    value: "no audio file was retrieved", comment: ""))
        }
        return newest
    }
}
