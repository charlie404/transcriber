import Foundation

/// Lancement d'un programme externe dont on veut la sortie pendant qu'il tourne.
///
/// Un tube Unix retient 64 Kio : un programme bavard se bloque dès que personne ne lit sa
/// sortie, et l'appelant qui attend la fin du processus avant de lire attend alors pour
/// toujours. D'où des descripteurs non bloquants et une lecture faite pendant l'exécution.
enum ProcessRunner {

    struct Result: Sendable {
        let exitCode: Int32
        let standardOutput: String
        let standardError: String

        var succeeded: Bool { exitCode == 0 }
    }

    /// Environnement minimal : rien n'est hérité de la session qui a lancé l'application.
    static let isolatedEnvironment = ["PATH": "/usr/bin:/bin"]

    static func setNonBlocking(_ descriptor: Int32) {
        let flags = fcntl(descriptor, F_GETFL, 0)
        guard flags >= 0 else { return }
        _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
    }

    /// Vide ce qui est disponible sans jamais attendre, un descripteur non bloquant rendant
    /// -1/EAGAIN quand il n'y a rien à lire.
    static func drain(_ descriptor: Int32, into buffer: inout Data) {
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

    /// Exécute le programme et rend compte de chaque ligne produite, au fil de l'eau.
    ///
    /// Les lignes sont découpées sur `\n` comme sur `\r` : les programmes qui affichent une
    /// progression réécrivent leur ligne courante avec un retour chariot seul, et les
    /// attendre par `\n` ne rendrait la progression qu'une fois terminée, donc jamais.
    ///
    /// L'annulation de la tâche appelante arrête le processus : sans cela, fermer une fenêtre
    /// laisserait un téléchargement tourner sans que rien ne puisse plus l'atteindre.
    @discardableResult
    static func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String] = isolatedEnvironment,
        workingDirectory: URL? = nil,
        onOutputLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> Result {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        // Un programme qui lit le dossier d'où on le lance ne doit pas hériter de celui de
        // l'application : l'appelant choisit ce qu'il lui donne à voir.
        if let workingDirectory { process.currentDirectoryURL = workingDirectory }

        let output = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = output
        process.standardError = errorPipe
        // Sans entrée, un programme qui interroge son terminal reçoit une fin de fichier
        // plutôt que d'attendre une réponse qui ne viendra pas.
        process.standardInput = FileHandle.nullDevice

        try process.run()

        let outputDescriptor = output.fileHandleForReading.fileDescriptor
        let errorDescriptor = errorPipe.fileHandleForReading.fileDescriptor
        setNonBlocking(outputDescriptor)
        setNonBlocking(errorDescriptor)

        var collectedOutput = Data()
        var collectedError = Data()
        var reported = 0

        func reportNewLines() {
            guard let onOutputLine else { return }
            let text = String(decoding: collectedOutput, as: UTF8.self)
            var lines = text.split(omittingEmptySubsequences: false, whereSeparator: {
                $0 == "\n" || $0 == "\r"
            })
            // La dernière tranche peut être une ligne encore en cours d'écriture : elle
            // attend le prochain tour plutôt que d'être rendue tronquée.
            guard lines.count > 1 else { return }
            lines.removeLast()
            while reported < lines.count {
                let line = lines[reported].trimmingCharacters(in: .whitespaces)
                reported += 1
                if !line.isEmpty { onOutputLine(line) }
            }
        }

        var cancelled = false
        while process.isRunning {
            if Task.isCancelled {
                cancelled = true
                process.terminate()
                break
            }
            drain(outputDescriptor, into: &collectedOutput)
            drain(errorDescriptor, into: &collectedError)
            reportNewLines()
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        // La fin est constatée par `isRunning`, jamais par `waitUntilExit` : interroger
        // l'état d'un processus récolte son statut, et l'attente posée ensuite guette une
        // notification déjà consommée, donc ne rend plus la main. Le blocage est de surcroît
        // intermittent, puisqu'il dépend de l'instant où la boucle voit la transition.
        if cancelled {
            let deadline = Date().addingTimeInterval(2)
            while process.isRunning, Date() < deadline {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            // Un programme qui ignore la demande d'arrêt n'immobilise pas l'appelant.
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            while process.isRunning {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }

        // Ce qui restait dans les tubes après la sortie du processus : c'est souvent là que
        // se trouve le message d'erreur final.
        drain(outputDescriptor, into: &collectedOutput)
        drain(errorDescriptor, into: &collectedError)
        reportNewLines()

        try Task.checkCancellation()

        return Result(
            exitCode: process.terminationStatus,
            standardOutput: String(decoding: collectedOutput, as: UTF8.self),
            standardError: String(decoding: collectedError, as: UTF8.self))
    }
}
