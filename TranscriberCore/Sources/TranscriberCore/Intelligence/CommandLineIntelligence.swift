import Foundation

/// Analyse confiée à un assistant en ligne de commande déjà installé sur la machine.
///
/// Les abonnements grand public (Claude, ChatGPT) ne donnent pas accès aux API, qui se paient
/// à part, à la clé. Les outils en ligne de commande des deux éditeurs, eux, s'authentifient
/// avec le compte que l'utilisateur y a connecté, abonnement ou clé. Transcriber lance l'outil
/// officiel tel qu'il est installé, sans toucher à ses identifiants : c'est l'outil qui parle à
/// son éditeur, avec la connexion qu'il a lui-même posée. Les conditions d'Anthropic admettent
/// qu'un utilisateur connecte l'outil non modifié à son propre abonnement, et interdisent à une
/// application tierce de proposer la connexion à Claude.ai ou de faire passer des requêtes par
/// les identifiants d'un abonnement pour le compte de ses utilisateurs. Tant que l'éditeur n'a
/// pas confirmé davantage par écrit, les libellés nomment le compte de l'éditeur sans promettre
/// l'usage de l'abonnement.
///
/// Deux conséquences à assumer. Le contenu part chez l'éditeur, exactement comme avec une clé,
/// d'où la même déclaration dans `NetworkDisclosure` et le même avertissement. Et ce sont des
/// outils de développement : leurs options changent d'une version à l'autre, une version trop
/// ancienne refuse celles que Transcriber passe, et les limites d'usage du compte s'appliquent.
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
    /// Le détail compte, et il est vérifié par des tests plutôt que par la mémoire.
    ///
    /// Pour `claude` (options relues dans `claude --help`, version 2.1.270) : la session n'est
    /// pas enregistrée, pour ne pas semer des conversations dans l'historique de l'utilisateur ;
    /// `--tools ""` retire tous les outils, si bien qu'un texte dicté dans une vidéo importée
    /// ne peut rien faire lire ni exécuter au modèle ; `--safe-mode` écarte le CLAUDE.md, les
    /// crochets, les compétences, les extensions et les serveurs MCP de l'utilisateur, qui
    /// s'appliquaient sinon à chaque analyse (un CLAUDE.md qui impose une langue de réponse
    /// l'emportait sur la langue de la transcription), tout en gardant la connexion par
    /// abonnement. `--bare` aurait aussi écarté tout cela, mais il ne lit jamais la connexion
    /// enregistrée dans le trousseau : l'abonnement ne servirait plus.
    ///
    /// Pour `codex` : bac à sable en lecture seule, option documentée de `codex exec`, et
    /// `--ephemeral` pour qu'aucune copie de la transcription ne reste dans ses sessions.
    ///
    /// L'invite vient après « -- » : une transcription qui commence par un tiret serait sinon
    /// lue comme une option, et la liste variadique de `--tools` l'avalerait comme un nom
    /// d'outil. Le modèle n'est imposé que lorsqu'il a été choisi, faute de quoi on passerait
    /// une chaîne vide que l'outil refuse.
    static func arguments(
        for provider: ExternalIntelligence.Provider, instructions: String, prompt: String,
        model: String
    ) -> [String] {
        let model = model.trimmingCharacters(in: .whitespaces)
        switch provider {
        case .claudeSubscription:
            var arguments = [
                "--print", "--output-format", "text",
                "--tools", "",
                "--safe-mode",
                "--system-prompt", instructions,
                "--no-session-persistence", "--strict-mcp-config",
            ]
            if !model.isEmpty { arguments += ["--model", model] }
            arguments += ["--", prompt]
            return arguments
        case .codexSubscription:
            // Codex n'a pas de consigne système séparée : les deux textes sont donnés
            // ensemble, la consigne d'abord, comme le modèle les recevrait de toute façon.
            var arguments = [
                "exec", "--skip-git-repo-check", "--sandbox", "read-only", "--ephemeral",
            ]
            if !model.isEmpty { arguments += ["--model", model] }
            arguments += ["--", instructions + "\n\n" + prompt]
            return arguments
        case .ollama, .anthropic, .openAI:
            return []
        }
    }

    /// Éditeur qui reçoit le texte confié à l'outil.
    static func maker(of provider: ExternalIntelligence.Provider) -> String {
        switch provider {
        case .claudeSubscription, .anthropic: return "Anthropic"
        case .codexSubscription, .openAI: return "OpenAI"
        case .ollama: return "Ollama"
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
            let detail = result.standardError.isEmpty ? result.standardOutput : result.standardError
            throw Self.failure(
                detail: detail, command: configuration.command, model: configuration.model,
                sent: instructions + "\n" + prompt)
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

    /// Messages par lesquels un analyseur d'arguments refuse une option qu'il ne connaît pas :
    /// clap pour codex (« unexpected argument », « wasn't expected » avant sa version 4),
    /// commander pour claude (« unknown option »), et les formes voisines d'argparse et de
    /// yargs.
    static let rejectedOptionMarkers = [
        "unexpected argument", "wasn't expected", "unknown option", "unrecognized option",
        "unrecognized argument", "unrecognized subcommand", "unknown argument",
    ]

    /// Vrai pour la ligne par laquelle l'analyseur d'arguments refuse une option. Elle se dit
    /// erreur avant de nommer le refus (« error: unknown option '--tools' », ou « prog: error:
    /// unrecognized arguments » chez argparse), sauf chez yargs (« Unknown argument: tools ») ;
    /// une phrase qui parlerait d'option inconnue au détour d'un texte n'en est pas une.
    static func isRejectedOptionLine(_ line: String) -> Bool {
        let lowered = line.lowercased()
        if lowered.hasPrefix("unknown argument") { return true }
        guard let error = lowered.range(of: "error:") else { return false }
        let rest = lowered[error.upperBound...]
        return rejectedOptionMarkers.contains { rest.contains($0) }
    }

    /// Échec de l'outil traduit en ce que l'utilisateur peut faire.
    ///
    /// La sortie d'erreur d'un outil de développement mêle codes de couleur, traces et
    /// avertissements : en afficher 400 caractères bruts ne disait rien. Les motifs fréquents
    /// ont leur phrase (option refusée par une version trop ancienne, pas de compte connecté,
    /// limite d'usage atteinte, modèle refusé) ; sinon la ligne d'erreur est gardée, codes de
    /// couleur et JSON retirés.
    ///
    /// `sent` est le texte confié à l'outil. Ses lignes sont écartées avant toute lecture : un
    /// outil qui reprend l'invite dans sa sortie d'erreur ferait sinon passer une transcription
    /// qui parle de quota pour une limite d'usage atteinte, ou l'une de ses lignes pour le
    /// message d'erreur.
    static func failure(detail: String, command: String, model: String, sent: String = "")
        -> Error
    {
        let cleaned = detail.replacingOccurrences(
            of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
        let echoed = Set(
            sent.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty })
        let lines = cleaned.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !echoed.contains($0) }
        let lowered = lines.joined(separator: "\n").lowercased()
        let tool = URL(fileURLWithPath: command).lastPathComponent
        // Les options passées à l'outil (`--tools ""`, `--safe-mode`, `--sandbox read-only`,
        // `--ephemeral`) n'existent pas dans toutes ses versions. Une version qui en ignore une
        // échoue avant tout appel, et la dernière ligne de sa sortie est la moins utile qui
        // soit : « For more information, try '--help'. » chez clap, la suggestion « (Did you
        // mean …?) » chez commander. Ce que l'utilisateur doit faire, c'est mettre l'outil à
        // jour ; la ligne refusée reste citée pour qui cherche la cause.
        if let rejected = lines.first(where: isRejectedOptionLine) {
            return AnalysisServiceError(
                kind: .outdatedTool,
                message: String(
                    format: NSLocalizedString(
                        "intelligence.error.commandOutdated", bundle: .module,
                        value:
                            "This version of %1$@ does not accept an option Transcriber needs (%2$@). Update %1$@, then try again.",
                        comment: ""), tool, withoutErrorPrefix(rejected)))
        }
        // Le motif le plus fréquent mérite son message : l'outil est là, mais personne n'y est
        // connecté, et l'utilisateur n'a aucune raison de deviner qu'il doit ouvrir un terminal
        // pour s'y connecter une fois.
        if lowered.contains("not logged in") || lowered.contains("please run /login")
            || lowered.contains("please sign in") || lowered.contains("not authenticated")
        {
            return TranscriberError.invalidOperation(
                String(
                    format: NSLocalizedString(
                        "intelligence.error.commandNotSignedIn", bundle: .module,
                        value:
                            "%@ is installed but no account is signed in. Run it once in Terminal and sign in to your account.",
                        comment: ""), tool))
        }
        if lowered.contains("usage limit") || lowered.contains("rate limit")
            || lowered.contains("limit reached") || lowered.contains("quota")
            || lowered.contains(" 429")
        {
            return AnalysisServiceError(
                kind: .rateLimited,
                message: String(
                    format: NSLocalizedString(
                        "intelligence.error.commandLimit", bundle: .module,
                        value:
                            "%@ reports that the usage limit of your plan is reached. Try again later.",
                        comment: ""), tool))
        }
        let trimmedModel = model.trimmingCharacters(in: .whitespaces)
        if !trimmedModel.isEmpty, lowered.contains("model"),
            lowered.contains("not found") || lowered.contains("does not exist")
                || lowered.contains("not available") || lowered.contains("invalid")
                || lowered.contains("not supported")
        {
            return AnalysisServiceError(
                kind: .unknownModel,
                message: String(
                    format: NSLocalizedString(
                        "intelligence.error.commandModel", bundle: .module,
                        value:
                            "%1$@ does not accept the model “%2$@”. Leave the model empty to use the one set in the tool.",
                        comment: ""), tool, trimmedModel))
        }
        // Une sortie d'erreur s'ouvre en général sur l'erreur elle-même et se clôt sur un
        // conseil générique ou une trace : la première ligne qui se dit erreur (« error: »,
        // « Error: », « API Error: 529 ») est la plus parlante, la dernière ne sert qu'à défaut.
        let errorLine = lines.first {
            $0.range(
                of: #"^(?:[a-z]+ )?error\b"#, options: [.regularExpression, .caseInsensitive])
                != nil
        }
        var summary = readable(errorLine ?? lines.last ?? "")
        if summary.count > 240 { summary = String(summary.prefix(240)) + "…" }
        // Les traductions de ce message commencent par une minuscule : il suit « Échec du
        // moteur : », comme avant.
        return TranscriberError.engineFailure(
            String(
                format: NSLocalizedString(
                    "intelligence.error.commandFailed", bundle: .module,
                    value: "%1$@ failed: %2$@", comment: ""),
                tool, summary))
    }

    /// Ligne d'erreur sans le préfixe « error: », redondant après « échec de … », ni le JSON
    /// qu'un outil recopie de l'API (« API Error: 529 {"type":"error",…} ») : seule
    /// l'explication du service reste, comme pour un appel HTTP direct.
    static func readable(_ line: String) -> String {
        var text = withoutErrorPrefix(line)
        if let brace = text.firstIndex(of: "{"),
            let explanation = ExternalIntelligence.serviceMessage(from: Data(text[brace...].utf8))
        {
            text = text[..<brace].trimmingCharacters(in: .whitespaces) + " " + explanation
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    static func withoutErrorPrefix(_ line: String) -> String {
        guard
            let prefix = line.range(
                of: #"^\s*error\s*:\s*"#, options: [.regularExpression, .caseInsensitive])
        else { return line }
        return String(line[prefix.upperBound...])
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
