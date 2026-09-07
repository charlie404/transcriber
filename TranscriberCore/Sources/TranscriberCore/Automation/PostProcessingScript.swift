import Darwin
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

        var payload = Data()
        if script.providesJSON, let data = try? TranscriptExporter.render(document, format: .json) {
            payload = data
        }

        do {
            try process.run()
        } catch {
            return Outcome(
                script: script, exitCode: -1, output: "", errorOutput: error.localizedDescription)
        }

        // Un script qui ne lit pas son entrée standard casse le tube en se terminant. Sans
        // cette option, l'écriture reçoit SIGPIPE, dont la disposition par défaut tue
        // l'application entière avant que l'erreur ne puisse être rattrapée.
        let inputDescriptor = input.fileHandleForWriting.fileDescriptor
        _ = fcntl(inputDescriptor, F_SETNOSIGPIPE, 1)
        // Les trois tubes passent en écriture et lecture non bloquantes : le JSON d'une
        // réunion dépasse les 64 Kio d'un tube Unix, et attendre qu'un script le consomme
        // avant d'armer le garde-temps le rendrait inopérant. Même raison pour la sortie :
        // un script bavard se bloquerait faute de lecteur, puis serait tué pour un dépassement
        // de délai dont il n'est pas responsable.
        setNonBlocking(inputDescriptor)
        setNonBlocking(output.fileHandleForReading.fileDescriptor)
        setNonBlocking(errorPipe.fileHandleForReading.fileDescriptor)

        var pending = payload
        var inputClosed = false
        var collectedOutput = Data()
        var collectedError = Data()

        func closeInput() {
            guard !inputClosed else { return }
            inputClosed = true
            try? input.fileHandleForWriting.close()
        }

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            if !inputClosed {
                if pending.isEmpty {
                    closeInput()
                } else if !write(&pending, to: inputDescriptor) {
                    // Tube cassé : le script a renoncé à lire, ce n'est pas un échec.
                    closeInput()
                }
            }
            drain(output.fileHandleForReading.fileDescriptor, into: &collectedOutput)
            drain(errorPipe.fileHandleForReading.fileDescriptor, into: &collectedError)
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        closeInput()

        if process.isRunning {
            process.terminate()
            drain(output.fileHandleForReading.fileDescriptor, into: &collectedOutput)
            drain(errorPipe.fileHandleForReading.fileDescriptor, into: &collectedError)
            let notice = String(
                format: NSLocalizedString(
                    "script.timedOut", bundle: .module,
                    value: "The script ran longer than %lld seconds and was stopped.",
                    comment: ""), Int64(timeout))
            // La sortie déjà produite est conservée : c'est souvent elle qui explique
            // pourquoi le script n'a pas fini.
            return Outcome(
                script: script, exitCode: -1,
                output: String(decoding: collectedOutput, as: UTF8.self),
                errorOutput: [String(decoding: collectedError, as: UTF8.self), notice]
                    .filter { !$0.isEmpty }.joined(separator: "\n"))
        }

        drain(output.fileHandleForReading.fileDescriptor, into: &collectedOutput)
        drain(errorPipe.fileHandleForReading.fileDescriptor, into: &collectedError)
        return Outcome(
            script: script, exitCode: process.terminationStatus,
            output: String(decoding: collectedOutput, as: UTF8.self),
            errorOutput: String(decoding: collectedError, as: UTF8.self))
    }

    // MARK: - Tubes non bloquants

    private func setNonBlocking(_ descriptor: Int32) {
        let flags = fcntl(descriptor, F_GETFL)
        guard flags != -1 else { return }
        _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
    }

    /// Écrit ce qui peut l'être sans attendre et retire du tampon la part consommée.
    /// Rend faux quand le tube est cassé et qu'il n'y a plus rien à espérer.
    private func write(_ pending: inout Data, to descriptor: Int32) -> Bool {
        while !pending.isEmpty {
            let written = pending.withUnsafeBytes { buffer -> Int in
                guard let base = buffer.baseAddress else { return 0 }
                return Darwin.write(descriptor, base, buffer.count)
            }
            if written > 0 {
                pending.removeFirst(written)
            } else if written < 0, errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                return true
            } else {
                return false
            }
        }
        return true
    }

    private func drain(_ descriptor: Int32, into buffer: inout Data) {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return read(descriptor, base, raw.count)
            }
            guard count > 0 else { return }
            buffer.append(contentsOf: chunk[0..<count])
        }
    }
}
