import Foundation

/// Script déclenché en fin de transcription (AUT-05).
///
/// L'utilisateur désigne lui-même un exécutable : rien n'est lancé sans qu'il l'ait ajouté.
/// Le script reçoit le contexte par variables d'environnement et le JSON complet sur son
/// entrée standard.
public struct PostProcessingScript: Sendable, Hashable, Codable, Identifiable {

    public var id: String
    public var name: String
    public var path: String
    public var isEnabled: Bool
    /// Passe la transcription complète au format JSON sur l'entrée standard.
    public var providesJSON: Bool

    public init(
        id: String = UUID().uuidString, name: String, path: String, isEnabled: Bool = true,
        providesJSON: Bool = true
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.isEnabled = isEnabled
        self.providesJSON = providesJSON
    }

    public var url: URL { URL(fileURLWithPath: path) }

    public var isExecutable: Bool {
        FileManager.default.isExecutableFile(atPath: path)
    }
}

public struct ScriptRunner: Sendable {

    public struct Outcome: Sendable, Hashable {
        public let script: PostProcessingScript
        public let exitCode: Int32
        public let output: String
        public let errorOutput: String
        public var succeeded: Bool { exitCode == 0 }
    }

    public init() {}

    /// Exécute les scripts actifs, l'un après l'autre. Un échec est rapporté sans jamais
    /// interrompre le traitement des autres fichiers.
    @discardableResult
    public func run(
        _ scripts: [PostProcessingScript], for document: TranscriptDocument, workspace: Workspace,
        timeout: TimeInterval = 120
    ) async -> [Outcome] {
        var outcomes: [Outcome] = []
        for script in scripts where script.isEnabled {
            guard script.isExecutable else {
                outcomes.append(
                    Outcome(
                        script: script, exitCode: -1, output: "",
                        errorOutput: String(
                            format: NSLocalizedString(
                                "script.notExecutable", bundle: .module,
                                value: "File is not executable: %@", comment: ""), script.path)))
                continue
            }
            outcomes.append(
                await execute(script, document: document, workspace: workspace, timeout: timeout))
        }
        return outcomes
    }

    private func execute(
        _ script: PostProcessingScript, document: TranscriptDocument, workspace: Workspace,
        timeout: TimeInterval
    ) async -> Outcome {
        let process = Process()
        process.executableURL = script.url
        process.environment = [
            "PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin",
            "TRANSCRIBER_RECORDING_ID": String(document.recording.id ?? 0),
            "TRANSCRIBER_TITLE": document.recording.title,
            "TRANSCRIBER_SOURCE": document.recording.sourcePath,
            "TRANSCRIBER_DURATION": String(format: "%.3f", document.duration),
            "TRANSCRIBER_LANGUAGE": document.recording.language ?? "",
            "TRANSCRIBER_SPEAKERS": document.speakers.map(\.resolvedName).joined(separator: ", "),
            "TRANSCRIBER_WORKSPACE": workspace.root.path,
        ]

        let input = Pipe()
        let output = Pipe()
        let errorPipe = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errorPipe

        do {
            try process.run()
        } catch {
            return Outcome(
                script: script, exitCode: -1, output: "", errorOutput: error.localizedDescription)
        }

        if script.providesJSON,
            let data = try? TranscriptExporter.render(document, format: .json)
        {
            try? input.fileHandleForWriting.write(contentsOf: data)
        }
        try? input.fileHandleForWriting.close()

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if process.isRunning {
            process.terminate()
            return Outcome(
                script: script, exitCode: -1, output: "",
                errorOutput: String(
                    format: NSLocalizedString(
                        "script.timedOut", bundle: .module,
                        value: "The script ran longer than %lld seconds and was stopped.",
                        comment: ""), Int64(timeout)))
        }

        let stdout = String(
            decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let stderr = String(
            decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return Outcome(
            script: script, exitCode: process.terminationStatus, output: stdout,
            errorOutput: stderr)
    }
}
