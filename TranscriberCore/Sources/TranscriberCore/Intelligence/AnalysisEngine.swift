import Foundation

/// Moteur qui répond aux demandes d'analyse, et raison quand aucun ne le peut.
///
/// Le choix vit ici, en un seul endroit, plutôt qu'en quatre branches recopiées dans la
/// couche d'interface : le résumé, le compte rendu, la question et la déduction des noms
/// doivent tous répondre à la même règle, sans quoi le réglage vaudrait pour l'un et pas
/// pour l'autre.
public enum AnalysisEngine: Sendable, Equatable {
    /// Le modèle de langue de macOS, sur l'appareil.
    case systemModel
    /// Le service choisi par l'utilisateur : Ollama, une API, ou une ligne de commande.
    case externalService
    /// Personne ne peut répondre, avec le motif à afficher.
    case none(String)

    /// Le service externe activé l'emporte sur le modèle du système.
    ///
    /// L'ancien branchement n'essayait le service externe que si le modèle du système était
    /// absent : sur un Mac où Apple Intelligence fonctionne, activer le service, choisir
    /// Ollama et nommer un modèle ne changeait rien, et rien ne le disait. C'est le défaut
    /// type du réglage qui n'atteint pas le code qui l'utilise : l'interface promet un choix,
    /// le code applique un repli. Activer le service est une décision explicite, elle
    /// commande donc, et le modèle du système reprend la main dès qu'on la décoche.
    public static func choice(
        externalIsEnabled: Bool, systemAvailability: LocalIntelligence.Availability
    ) -> AnalysisEngine {
        if externalIsEnabled { return .externalService }
        if systemAvailability.isAvailable { return .systemModel }
        return .none(systemAvailability.explanation)
    }

    /// Vrai quand une analyse peut être lancée, ce qui commande l'état des boutons.
    public var canRun: Bool {
        switch self {
        case .systemModel, .externalService: return true
        case .none: return false
        }
    }

    /// Motif à afficher quand aucun moteur ne peut répondre.
    public var unavailabilityReason: String? {
        if case .none(let reason) = self { return reason }
        return nil
    }
}

// MARK: - Moteur effectif et confidentialité

extension AnalysisEngine {

    /// Moteur retenu, réglages qui l'accompagnent, et ce que devient le contenu analysé.
    ///
    /// La déclaration de confidentialité est calculée ici, par le même choix que le routage,
    /// et nulle part ailleurs. La feuille « Nommer par le contexte » tirait la sienne d'une
    /// condition recopiée (« modèle du système absent et service activé ») : quand le service
    /// activé l'a emporté sur le modèle du système, elle a continué d'afficher « Rien n'est
    /// envoyé nulle part » pendant que la transcription partait chez Anthropic ou OpenAI. Une
    /// interface qui lit `privacy` ne peut plus dire autre chose que ce que fait le routage.
    public struct Route: Sendable, Equatable {
        public let engine: AnalysisEngine
        /// Réglages du service externe, employés quand `engine` vaut `.externalService`.
        public let configuration: ExternalIntelligence.Configuration
        public let privacy: Privacy
    }

    /// Ce que devient le contenu envoyé au moteur, dit dans la langue de l'interface.
    public struct Privacy: Sendable, Equatable {

        public enum Destination: Sendable, Equatable {
            /// Rien ne quitte le Mac : modèle de macOS, ou service qui tourne sur cette machine.
            case thisMac
            /// Le contenu part vers cet hôte.
            case host(String)
            /// Le contenu est confié à un outil installé, qui le transmet à son éditeur.
            case tool(command: String, maker: String)
            /// Aucun moteur ne peut répondre : rien n'est envoyé, rien n'est analysé.
            case nowhere
        }

        public let destination: Destination
        /// Moteur qui répond, tel qu'on l'affiche : « Modèle de langue de macOS »,
        /// « Ollama (qwen2.5:14b) », « Claude Code ». Vide quand aucun moteur ne répond.
        public let engineName: String
        /// Phrase complète, à montrer au moment de lancer une analyse.
        public let statement: String
        /// Forme courte, pour un badge permanent.
        public let badge: String

        public var leavesTheMac: Bool {
            switch destination {
            case .host, .tool: return true
            case .thisMac, .nowhere: return false
            }
        }
    }

    /// Choix complet : le moteur, et la déclaration qui en découle.
    public static func resolve(
        configuration: ExternalIntelligence.Configuration,
        systemAvailability: LocalIntelligence.Availability
    ) -> Route {
        let engine = choice(
            externalIsEnabled: configuration.isEnabled, systemAvailability: systemAvailability)
        return Route(
            engine: engine, configuration: configuration,
            privacy: privacy(of: engine, configuration: configuration))
    }

    static func privacy(
        of engine: AnalysisEngine, configuration: ExternalIntelligence.Configuration
    ) -> Privacy {
        switch engine {
        case .none(let reason):
            return Privacy(
                destination: .nowhere, engineName: "", statement: reason, badge: onMacBadge)
        case .systemModel:
            return Privacy(
                destination: .thisMac,
                engineName: NSLocalizedString(
                    "analysis.engine.systemModel", bundle: .module,
                    value: "macOS language model", comment: ""),
                statement: NSLocalizedString(
                    "analysis.privacy.systemModel", bundle: .module,
                    value:
                        "The macOS language model analyzes the transcript on this Mac. Nothing is sent anywhere.",
                    comment: ""),
                badge: onMacBadge)
        case .externalService:
            let name = engineName(of: configuration)
            if configuration.provider.usesCommandLine {
                let command =
                    configuration.command.isEmpty
                    ? configuration.provider.defaultCommand : configuration.command
                let tool = URL(fileURLWithPath: command).lastPathComponent
                let maker = CommandLineIntelligence.maker(of: configuration.provider)
                return Privacy(
                    destination: .tool(command: tool, maker: maker), engineName: name,
                    statement: String(
                        format: NSLocalizedString(
                            "analysis.privacy.tool", bundle: .module,
                            value:
                                "%1$@ analyzes the transcript: the tool installed on this Mac sends it to %2$@ with your account. This data leaves your Mac.",
                            comment: ""), name, maker),
                    badge: leavingBadge(maker))
            }
            guard configuration.sendsDataOutside else {
                return Privacy(
                    destination: .thisMac, engineName: name,
                    statement: String(
                        format: NSLocalizedString(
                            "analysis.privacy.localService", bundle: .module,
                            value: "%@ analyzes the transcript on this Mac. Nothing leaves your Mac.",
                            comment: ""), name),
                    badge: onMacBadge)
            }
            let host = URL(string: configuration.endpoint)?.host ?? configuration.endpoint
            return Privacy(
                destination: .host(host), engineName: name,
                statement: String(
                    format: NSLocalizedString(
                        "analysis.privacy.remoteHost", bundle: .module,
                        value:
                            "%1$@ analyzes the transcript: it is sent to %2$@. This data leaves your Mac.",
                        comment: ""), name, host),
                badge: leavingBadge(host))
        }
    }

    /// Nom du service tel qu'on l'affiche, modèle compris quand il est choisi.
    static func engineName(of configuration: ExternalIntelligence.Configuration) -> String {
        let model = configuration.model.trimmingCharacters(in: .whitespaces)
        func named(_ base: String) -> String { model.isEmpty ? base : "\(base) (\(model))" }
        switch configuration.provider {
        case .ollama:
            return named("Ollama")
        case .anthropic:
            return named(
                NSLocalizedString(
                    "analysis.engine.anthropic", bundle: .module, value: "Anthropic API",
                    comment: ""))
        case .openAI:
            return named(
                NSLocalizedString(
                    "analysis.engine.openAI", bundle: .module, value: "OpenAI API", comment: ""))
        case .claudeSubscription:
            return named("Claude Code")
        case .codexSubscription:
            return named("Codex CLI")
        }
    }

    private static var onMacBadge: String {
        NSLocalizedString(
            "analysis.badge.onMac", bundle: .module, value: "No data leaves your Mac", comment: "")
    }

    private static func leavingBadge(_ destination: String) -> String {
        String(
            format: NSLocalizedString(
                "analysis.badge.leaves", bundle: .module, value: "Analysis sent to %@",
                comment: ""), destination)
    }
}
