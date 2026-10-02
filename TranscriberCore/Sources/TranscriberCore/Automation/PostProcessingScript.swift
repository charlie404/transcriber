import Darwin
import Foundation

/// Script déclenché en fin de transcription (AUT-05).
///
/// L'utilisateur désigne lui-même un exécutable : rien n'est lancé sans qu'il l'ait ajouté.
/// Le script reçoit le contexte par les variables de `environmentVariables`, le JSON complet
/// sur son entrée standard (celui de l'export JSON), et s'exécute depuis son propre dossier.
public struct PostProcessingScript: Sendable, Hashable, Codable, Identifiable {

    /// Variable reçue par un script, documentée dans les réglages et l'aide.
    public struct EnvironmentVariable: Sendable, Hashable, Identifiable {
        public var id: String { name }
        public let name: String
        /// Ce que la variable contient, dans la langue de l'interface.
        public let summary: String
    }

    /// Variables propres à Transcriber. Les noms de la langue et des locuteurs ne reprennent
    /// pas ceux que lit `transcriber` (TRANSCRIBER_LANGUAGE, TRANSCRIBER_SPEAKERS) : un
    /// script qui lançait la ligne de commande lui imposait sinon la langue du fichier
    /// précédent et une liste de noms prise pour un nombre de locuteurs.
    public static var environmentVariables: [EnvironmentVariable] {
        [
            EnvironmentVariable(
                name: "TRANSCRIBER_RECORDING_ID",
                summary: NSLocalizedString(
                    "script.variable.recordingId", bundle: .module,
                    value: "Identifier of the recording in the library", comment: "")),
            EnvironmentVariable(
                name: "TRANSCRIBER_TITLE",
                summary: NSLocalizedString(
                    "script.variable.title", bundle: .module, value: "Title of the recording",
                    comment: "")),
            EnvironmentVariable(
                name: "TRANSCRIBER_SOURCE",
                summary: NSLocalizedString(
                    "script.variable.source", bundle: .module, value: "Path of the original file",
                    comment: "")),
            EnvironmentVariable(
                name: "TRANSCRIBER_DURATION",
                summary: NSLocalizedString(
                    "script.variable.duration", bundle: .module, value: "Duration in seconds",
                    comment: "")),
            EnvironmentVariable(
                name: "TRANSCRIBER_RECORDING_LANGUAGE",
                summary: NSLocalizedString(
                    "script.variable.language", bundle: .module,
                    value: "Language of the transcript, as an ISO code", comment: "")),
            EnvironmentVariable(
                name: "TRANSCRIBER_SPEAKER_NAMES",
                summary: NSLocalizedString(
                    "script.variable.speakers", bundle: .module,
                    value: "Names of the speakers, separated by commas", comment: "")),
            EnvironmentVariable(
                name: "TRANSCRIBER_WORKSPACE",
                summary: NSLocalizedString(
                    "script.variable.workspace", bundle: .module,
                    value: "Folder of the Transcriber library", comment: "")),
        ]
    }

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

        /// Une phrase qui dit pourquoi le script a échoué, nil s'il a réussi : le code de
        /// sortie et la première ligne de sa sortie d'erreur. L'échec n'allait qu'au
        /// journal, et la fonction paraissait inerte.
        public var failureSummary: String? {
            guard !succeeded else { return nil }
            let detail =
                errorOutput.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty } ?? ""
            if exitCode < 0 {
                return String(
                    format: NSLocalizedString(
                        "script.failure.notRun", bundle: .module,
                        value: "%1$@ could not run to completion: %2$@", comment: ""),
                    script.name, detail)
            }
            if detail.isEmpty {
                return String(
                    format: NSLocalizedString(
                        "script.failure.code", bundle: .module,
                        value: "%1$@ failed with code %2$lld.", comment: ""),
                    script.name, Int64(exitCode))
            }
            return String(
                format: NSLocalizedString(
                    "script.failure.codeWithDetail", bundle: .module,
                    value: "%1$@ failed with code %2$lld: %3$@", comment: ""),
                script.name, Int64(exitCode), detail)
        }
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
        process.environment = Self.environment(for: document, workspace: workspace)
        // Lancée depuis le Finder, l'application a « / » pour dossier courant : un script qui
        // écrivait un fichier relatif échouait sur un volume en lecture seule. Il s'exécute
        // donc depuis son propre dossier, comme s'il était lancé à côté de lui.
        process.currentDirectoryURL = script.url.deletingLastPathComponent()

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
        ProcessRunner.setNonBlocking(inputDescriptor)
        ProcessRunner.setNonBlocking(output.fileHandleForReading.fileDescriptor)
        ProcessRunner.setNonBlocking(errorPipe.fileHandleForReading.fileDescriptor)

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
            ProcessRunner.drain(output.fileHandleForReading.fileDescriptor, into: &collectedOutput)
            ProcessRunner.drain(errorPipe.fileHandleForReading.fileDescriptor, into: &collectedError)
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        closeInput()

        if process.isRunning {
            process.terminate()
            ProcessRunner.drain(output.fileHandleForReading.fileDescriptor, into: &collectedOutput)
            ProcessRunner.drain(errorPipe.fileHandleForReading.fileDescriptor, into: &collectedError)
            let notice = String(
                format: NSLocalizedString(
                    "script.timedOut", bundle: .module,
                    value: "The script ran longer than %lld seconds and was stopped.",
                    comment: ""), Int64(timeout))
            // La sortie déjà produite est conservée : c'est souvent elle qui explique
            // pourquoi le script n'a pas fini. L'avis passe devant, car le résumé d'un échec
            // en lit la première ligne : il montrait la dernière chose écrite par le script
            // et taisait la cause.
            return Outcome(
                script: script, exitCode: -1,
                output: String(decoding: collectedOutput, as: UTF8.self),
                errorOutput: Self.leading(notice, String(decoding: collectedError, as: UTF8.self)))
        }

        ProcessRunner.drain(output.fileHandleForReading.fileDescriptor, into: &collectedOutput)
        ProcessRunner.drain(errorPipe.fileHandleForReading.fileDescriptor, into: &collectedError)
        let errorText = String(decoding: collectedError, as: UTF8.self)
        // Pour un processus tué par un signal, `terminationStatus` vaut le numéro du signal :
        // le résumé annonçait « code 11 » pour une erreur de segmentation.
        if process.terminationReason == .uncaughtSignal {
            let number = process.terminationStatus
            let notice = String(
                format: NSLocalizedString(
                    "script.signal", bundle: .module,
                    value: "The script was stopped by signal %lld (%@).", comment: ""),
                Int64(number), Self.signalName(number))
            return Outcome(
                script: script, exitCode: -1,
                output: String(decoding: collectedOutput, as: UTF8.self),
                errorOutput: Self.leading(notice, errorText))
        }
        return Outcome(
            script: script, exitCode: process.terminationStatus,
            output: String(decoding: collectedOutput, as: UTF8.self),
            errorOutput: errorText)
    }

    /// Avis de l'application suivi de ce que le script a écrit.
    private static func leading(_ notice: String, _ errorOutput: String) -> String {
        [notice, errorOutput].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Nom conventionnel d'un signal (SIGSEGV), que les auteurs de scripts cherchent plus
    /// facilement que son numéro.
    static func signalName(_ number: Int32) -> String {
        guard number > 0, number < NSIG else { return "SIG\(number)" }
        let name: String? = withUnsafePointer(to: sys_signame) { table in
            table.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: Int(NSIG)) {
                $0[Int(number)].map { "SIG" + String(cString: $0).uppercased() }
            }
        }
        return name ?? "SIG\(number)"
    }

    // MARK: - Environnement

    /// Environnement du script.
    ///
    /// Le seul `PATH` laissait le dossier personnel vide et la locale à C : un script bash
    /// qui écrivait sous son dossier personnel échouait, et `tr` ne reconnaissait pas « é ».
    /// Le dossier personnel, l'identité, le dossier temporaire et une locale UTF-8 sont donc
    /// transmis, comme pour les outils d'abonnement ; rien d'autre de la session n'est hérité.
    static func environment(for document: TranscriptDocument, workspace: Workspace)
        -> [String: String]
    {
        let user = NSUserName()
        return [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin",
            "HOME": NSHomeDirectory(),
            "USER": user,
            "LOGNAME": user,
            "TMPDIR": NSTemporaryDirectory(),
            "LANG": localeVariable(),
            "TRANSCRIBER_RECORDING_ID": String(document.recording.id ?? 0),
            "TRANSCRIBER_TITLE": document.recording.title,
            "TRANSCRIBER_SOURCE": document.recording.sourcePath,
            "TRANSCRIBER_DURATION": String(format: "%.3f", document.duration),
            "TRANSCRIBER_RECORDING_LANGUAGE": document.recording.language ?? "",
            "TRANSCRIBER_SPEAKER_NAMES": document.speakers.map(\.resolvedName)
                .joined(separator: ", "),
            "TRANSCRIBER_WORKSPACE": workspace.root.path,
        ]
    }

    /// Locale UTF-8 de l'utilisateur quand le système la fournit, l'anglais sinon : une
    /// locale inexistante retomberait sur C, et les caractères accentués redeviendraient
    /// des octets isolés.
    static func localeVariable() -> String {
        let current = Locale.current
        if let language = current.language.languageCode?.identifier,
            let region = current.region?.identifier
        {
            let candidate = "\(language)_\(region).UTF-8"
            if FileManager.default.fileExists(atPath: "/usr/share/locale/\(candidate)") {
                return candidate
            }
        }
        return "en_US.UTF-8"
    }

    // MARK: - Tubes non bloquants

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

}
