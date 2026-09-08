import Foundation

/// Analyse confiée à un assistant en ligne de commande déjà installé sur la machine.
///
/// Les abonnements grand public (Claude, ChatGPT) ne donnent pas accès aux API : celles-ci se
/// paient à part, à la clé. En revanche, les outils en ligne de commande des deux éditeurs
/// s'authentifient avec l'abonnement lui-même. Les appeler en sous-processus est donc le seul
/// moyen honnête de se servir de ce qu'on paie déjà : rien n'est contourné, c'est l'outil
/// officiel qui parle à son éditeur, avec les identifiants qu'il a lui-même posés.
///
/// Deux conséquences à assumer. Le contenu part chez l'éditeur, exactement comme avec une clé,
/// d'où la même déclaration dans `NetworkDisclosure` et le même avertissement. Et ce sont des
/// outils de développement : leurs options peuvent changer, et les limites d'usage de
/// l'abonnement s'appliquent.
public struct CommandLineIntelligence: Sendable {

    public let configuration: ExternalIntelligence.Configuration

    public init(configuration: ExternalIntelligence.Configuration) {
        self.configuration = configuration
    }

    /// Dossiers fouillés quand la commande est donnée par son nom seul.
    ///
    /// L'application n'hérite pas du `PATH` d'un terminal : lancée depuis le Finder, elle ne
    /// voit ni Homebrew ni les installations personnelles. Chercher soi-même évite le
    /// « commande introuvable » que l'utilisateur ne peut pas comprendre, puisque la même
    /// commande répond dans son terminal.
    static let searchPaths = [
        "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin",
        NSHomeDirectory() + "/.local/bin", NSHomeDirectory() + "/.bun/bin",
        NSHomeDirectory() + "/.npm-global/bin",
    ]

    /// Chemin réel de la commande, ou nil si elle n'est pas installée.
    public static func resolve(_ command: String) -> URL? {
        let trimmed = command.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("/") {
            let url = URL(fileURLWithPath: trimmed)
            return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
        }
        for directory in searchPaths {
            let url = URL(fileURLWithPath: directory).appendingPathComponent(trimmed)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    /// Arguments d'un appel « une invite, une réponse ».
    ///
    /// Le détail compte, et il est vérifié par des tests plutôt que par la mémoire. La session
    /// n'est pas enregistrée, pour ne pas semer des conversations dans l'historique de
    /// l'utilisateur ; aucun serveur MCP n'est chargé, pour que l'outil ne parte pas explorer
    /// la machine ; et le modèle n'est imposé que lorsqu'il a été choisi, faute de quoi on
    /// passerait une chaîne vide que l'outil refuse.
    static func arguments(
        for provider: ExternalIntelligence.Provider, instructions: String, prompt: String,
        model: String
    ) -> [String] {
        let model = model.trimmingCharacters(in: .whitespaces)
        switch provider {
        case .claudeSubscription:
            var arguments = [
                "--print", "--output-format", "text",
                "--system-prompt", instructions,
                "--no-session-persistence", "--strict-mcp-config",
            ]
            if !model.isEmpty { arguments += ["--model", model] }
            arguments.append(prompt)
            return arguments
        case .codexSubscription:
            // Codex n'a pas de consigne système séparée : les deux textes sont donnés
            // ensemble, la consigne d'abord, comme le modèle les recevrait de toute façon.
            var arguments = ["exec", "--skip-git-repo-check"]
            if !model.isEmpty { arguments += ["--model", model] }
            arguments.append(instructions + "\n\n" + prompt)
            return arguments
        case .ollama, .anthropic, .openAI:
            return []
        }
    }

    /// Environnement transmis au sous-processus.
    ///
    /// Mesuré : avec le seul `PATH` de `ProcessRunner`, l'outil répond « Not logged in » alors
    /// que la même commande fonctionne dans un terminal. Il lui faut de quoi retrouver le
    /// dossier de l'utilisateur et son dossier temporaire ; l'identité de session en découle,
    /// et avec elle l'accès aux identifiants de l'abonnement. Aucun secret ne transite ici :
    /// c'est l'outil qui lit les siens, là où il les a écrits.
    static func environment() -> [String: String] {
        let home = NSHomeDirectory()
        var environment = [
            "HOME": home,
            "PATH": (searchPaths + ["/usr/sbin", "/sbin"]).joined(separator: ":"),
            "TMPDIR": NSTemporaryDirectory(),
            "LANG": "en_US.UTF-8",
            "SHELL": "/bin/zsh",
        ]
        let user = NSUserName()
        environment["USER"] = user
        environment["LOGNAME"] = user
        return environment
    }

    /// Lance l'outil et rend sa réponse.
    public func complete(_ request: IntelligencePrompts.Request, timeout: TimeInterval = 300)
        async throws -> String
    {
        try await complete(
            instructions: request.instructions, prompt: request.prompt, timeout: timeout)
    }

    public func complete(instructions: String, prompt: String, timeout: TimeInterval = 300)
        async throws -> String
    {
        guard let executable = Self.resolve(configuration.command) else {
            throw TranscriberError.invalidOperation(
                String(
                    format: NSLocalizedString(
                        "intelligence.error.commandNotFound", bundle: .module,
                        value: "the command %@ is not installed on this Mac", comment: ""),
                    configuration.command))
        }
        let arguments = Self.arguments(
            for: configuration.provider, instructions: instructions, prompt: prompt,
            model: configuration.model)

        // Le dossier courant est volontairement vide : ces outils lisent le répertoire d'où
        // on les lance, et il n'y a aucune raison de leur donner à voir un projet de
        // l'utilisateur pour résumer un entretien.
        let workingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcriber-analysis", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: workingDirectory, withIntermediateDirectories: true)

        let result = try await Self.run(
            executable, arguments: arguments, workingDirectory: workingDirectory,
            timeout: timeout)

        guard result.succeeded else {
            let detail = (result.standardError.isEmpty ? result.standardOutput : result.standardError)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Le motif le plus fréquent mérite son message : l'outil est là, mais personne
            // n'y est connecté, et l'utilisateur n'a aucune raison de deviner qu'il doit
            // ouvrir un terminal pour s'y connecter une fois.
            if detail.lowercased().contains("not logged in")
                || detail.lowercased().contains("please run /login")
                || detail.lowercased().contains("please sign in")
            {
                throw TranscriberError.invalidOperation(
                    String(
                        format: NSLocalizedString(
                            "intelligence.error.commandNotSignedIn", bundle: .module,
                            value:
                                "%@ is installed but no account is signed in. Run it once in Terminal and sign in with your subscription.",
                            comment: ""), configuration.command))
            }
            throw TranscriberError.engineFailure(
                String(
                    format: NSLocalizedString(
                        "intelligence.error.commandFailed", bundle: .module,
                        value: "%1$@ failed: %2$@", comment: ""),
                    configuration.command, String(detail.prefix(400))))
        }
        let answer = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else {
            throw TranscriberError.engineFailure(
                NSLocalizedString(
                    "intelligence.error.unreadableResponse", bundle: .module,
                    value: "unreadable response", comment: ""))
        }
        return answer
    }

    /// Exécution bornée dans le temps.
    ///
    /// Un assistant en ligne de commande peut attendre un verrou, une mise à jour ou une
    /// réponse qui ne vient pas. Sans borne, le panneau resterait en attente sans fin et sans
    /// rien à dire ; la tâche annulée arrête le processus, `ProcessRunner` s'en charge.
    private static func run(
        _ executable: URL, arguments: [String], workingDirectory: URL, timeout: TimeInterval
    ) async throws -> ProcessRunner.Result {
        try await withThrowingTaskGroup(of: ProcessRunner.Result.self) { group in
            group.addTask {
                try await ProcessRunner.run(
                    executable, arguments: arguments, environment: environment(),
                    workingDirectory: workingDirectory)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw TranscriberError.engineFailure(
                    String(
                        format: NSLocalizedString(
                            "intelligence.error.commandTimeout", bundle: .module,
                            value: "no answer after %d seconds", comment: ""), Int(timeout)))
            }
            guard let first = try await group.next() else {
                throw TranscriberError.engineFailure("")
            }
            group.cancelAll()
            return first
        }
    }
}
