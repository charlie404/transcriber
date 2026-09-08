import Foundation
import Security

/// Connexion facultative à un modèle de langue externe (LLM-05).
///
/// Désactivée par défaut, et jamais utilisée implicitement : c'est la seule fonction de
/// l'application qui fait sortir du contenu de la machine, et l'utilisateur doit l'activer
/// explicitement après avoir vu l'avertissement.
public struct ExternalIntelligence: Sendable {

    public enum Provider: String, Sendable, CaseIterable, Codable, Identifiable {
        case ollama
        case anthropic
        case openAI
        /// Claude Code, authentifié par l'abonnement de l'utilisateur.
        case claudeSubscription
        /// Codex CLI, authentifié par le compte ChatGPT de l'utilisateur.
        case codexSubscription

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .ollama:
                return NSLocalizedString(
                    "intelligence.provider.ollama", bundle: .module,
                    value: "Ollama (on your Mac or network)", comment: "")
            case .anthropic:
                return NSLocalizedString(
                    "intelligence.provider.anthropic", bundle: .module,
                    value: "Claude (Anthropic API key)", comment: "")
            case .openAI:
                return NSLocalizedString(
                    "intelligence.provider.openAI", bundle: .module,
                    value: "OpenAI (API key)", comment: "")
            case .claudeSubscription:
                return NSLocalizedString(
                    "intelligence.provider.claudeSubscription", bundle: .module,
                    value: "Claude Code (your subscription)", comment: "")
            case .codexSubscription:
                return NSLocalizedString(
                    "intelligence.provider.codexSubscription", bundle: .module,
                    value: "Codex CLI (your ChatGPT subscription)", comment: "")
            }
        }

        /// Ollama tourne en local : c'est le seul fournisseur qui ne fait pas sortir les
        /// données de la machine, à condition de pointer sur localhost.
        public var leavesMachineByDefault: Bool { self != .ollama }

        /// Vrai quand le fournisseur passe par un programme installé sur la machine plutôt
        /// que par un appel HTTP : ni adresse ni clé à saisir, mais une commande à trouver.
        public var usesCommandLine: Bool {
            self == .claudeSubscription || self == .codexSubscription
        }

        /// Vrai quand le fournisseur réclame une clé d'API.
        public var needsAPIKey: Bool { self == .anthropic || self == .openAI }

        public var defaultEndpoint: String {
            switch self {
            case .ollama: return "http://127.0.0.1:11434/api/chat"
            case .anthropic: return "https://api.anthropic.com/v1/messages"
            case .openAI: return "https://api.openai.com/v1/chat/completions"
            case .claudeSubscription, .codexSubscription: return ""
            }
        }

        /// Commande à lancer, quand le fournisseur en est une.
        public var defaultCommand: String {
            switch self {
            case .claudeSubscription: return "claude"
            case .codexSubscription: return "codex"
            case .ollama, .anthropic, .openAI: return ""
            }
        }

        public var defaultModel: String {
            switch self {
            case .ollama: return "llama3.2"
            case .anthropic: return "claude-sonnet-5"
            case .openAI: return "gpt-4o-mini"
            // Vide : l'outil applique alors le modèle que l'utilisateur a réglé chez lui,
            // et n'échoue pas sur un nom que son abonnement ne couvre pas.
            case .claudeSubscription, .codexSubscription: return ""
            }
        }
    }

    public struct Configuration: Sendable, Hashable, Codable {
        public var isEnabled: Bool
        public var provider: Provider
        public var endpoint: String
        public var model: String
        /// Programme à lancer quand le fournisseur est une ligne de commande.
        public var command: String
        /// La clé n'est jamais écrite dans les préférences : elle vit dans le trousseau.
        public var apiKey: String

        public init(
            isEnabled: Bool = false, provider: Provider = .ollama, endpoint: String = "",
            model: String = "", command: String = "", apiKey: String = ""
        ) {
            self.isEnabled = isEnabled
            self.provider = provider
            self.endpoint = endpoint.isEmpty ? provider.defaultEndpoint : endpoint
            self.model = model.isEmpty ? provider.defaultModel : model
            self.command = command.isEmpty ? provider.defaultCommand : command
            self.apiKey = apiKey
        }

        /// Décodage tolérant à un champ absent.
        ///
        /// Les réglages enregistrés avant l'arrivée d'un champ n'en portent pas la clé. Le
        /// décodage synthétisé échouerait alors, et l'appelant, qui retombe sur la
        /// configuration par défaut, effacerait en silence le fournisseur, l'adresse et le
        /// modèle que l'utilisateur avait choisis.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
            provider = try container.decodeIfPresent(Provider.self, forKey: .provider) ?? .ollama
            endpoint = try container.decodeIfPresent(String.self, forKey: .endpoint) ?? ""
            model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
            command = try container.decodeIfPresent(String.self, forKey: .command) ?? ""
            apiKey = try container.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
            if endpoint.isEmpty { endpoint = provider.defaultEndpoint }
            if model.isEmpty { model = provider.defaultModel }
            if command.isEmpty { command = provider.defaultCommand }
        }

        /// Vrai quand l'usage de cette configuration enverrait des données hors de la machine.
        public var sendsDataOutside: Bool {
            // Une ligne de commande n'a pas d'adresse à examiner : elle parle à l'éditeur de
            // l'outil, donc les données sortent, exactement comme avec une clé.
            if provider.usesCommandLine { return true }
            guard let url = URL(string: endpoint), let host = url.host else { return true }
            let localHosts: Set<String> = ["127.0.0.1", "localhost", "::1", "0.0.0.0"]
            return !localHosts.contains(host)
        }

        public var warning: String {
            if provider.usesCommandLine {
                return String(
                    format: NSLocalizedString(
                        "intelligence.warning.subscriptionTool", bundle: .module,
                        value:
                            "The %@ tool installed on this Mac will send transcript content to its maker, signed in with your subscription. This data leaves your Mac.",
                        comment: ""), command.isEmpty ? provider.defaultCommand : command)
            }
            return sendsDataOutside
                ? String(
                    format: NSLocalizedString(
                        "intelligence.warning.dataLeavesMac", bundle: .module,
                        value: "Transcript content will be sent to %@. This data leaves your Mac.",
                        comment: ""), URL(string: endpoint)?.host ?? endpoint)
                : NSLocalizedString(
                    "intelligence.warning.staysOnMac", bundle: .module,
                    value: "The model runs on your Mac. No data is sent anywhere.", comment: "")
        }
    }

    public let configuration: Configuration

    public init(configuration: Configuration) {
        self.configuration = configuration
    }

    /// Envoie une consigne préparée par `IntelligencePrompts`.
    ///
    /// La voie externe partage ainsi exactement les mêmes invites que le modèle local : même
    /// marqueurs de structure, et même règle de langue, la réponse suivant la langue de la
    /// transcription analysée et non celle de l'interface. Les invites ne sont pas des textes
    /// d'interface : elles restent en anglais et ne sont jamais localisées.
    public func complete(_ request: IntelligencePrompts.Request, timeout: TimeInterval = 120)
        async throws -> String
    {
        try await complete(
            instructions: request.instructions, prompt: request.prompt, timeout: timeout)
    }

    public func complete(instructions: String, prompt: String, timeout: TimeInterval = 120)
        async throws -> String
    {
        guard configuration.isEnabled else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "intelligence.error.externalDisabled", bundle: .module,
                    value: "the connection to an external model is turned off", comment: ""))
        }
        // Une ligne de commande ne se joint pas par HTTP : l'aiguillage se fait ici, pour que
        // l'appelant n'ait qu'un seul point d'entrée quel que soit le fournisseur choisi.
        if configuration.provider.usesCommandLine {
            return try await CommandLineIntelligence(configuration: configuration)
                .complete(instructions: instructions, prompt: prompt, timeout: max(timeout, 300))
        }
        guard let url = URL(string: configuration.endpoint) else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "intelligence.error.invalidEndpoint", bundle: .module,
                    value: "invalid service address", comment: ""))
        }

        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body: [String: Any]
        switch configuration.provider {
        case .ollama:
            body = [
                "model": configuration.model,
                "stream": false,
                "messages": [
                    ["role": "system", "content": instructions],
                    ["role": "user", "content": prompt],
                ],
            ]
        case .anthropic:
            request.setValue(configuration.apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body = [
                "model": configuration.model,
                "max_tokens": 2048,
                "system": instructions,
                "messages": [["role": "user", "content": prompt]],
            ]
        case .openAI:
            request.setValue(
                "Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
            body = [
                "model": configuration.model,
                "messages": [
                    ["role": "system", "content": instructions],
                    ["role": "user", "content": prompt],
                ],
            ]
        case .claudeSubscription, .codexSubscription:
            // Écarté plus haut : ces fournisseurs ne passent pas par HTTP.
            body = [:]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let detail = String(decoding: data.prefix(400), as: UTF8.self)
            throw TranscriberError.engineFailure(
                String(
                    format: NSLocalizedString(
                        "intelligence.error.serviceResponse", bundle: .module,
                        value: "service response: %@", comment: ""), detail))
        }
        return try Self.extractText(from: data, provider: configuration.provider)
    }

    static func extractText(from data: Data, provider: Provider) throws -> String {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TranscriberError.engineFailure(
                NSLocalizedString(
                    "intelligence.error.unreadableResponse", bundle: .module,
                    value: "unreadable response", comment: ""))
        }
        switch provider {
        case .ollama:
            if let message = object["message"] as? [String: Any],
                let content = message["content"] as? String
            {
                return content
            }
        case .anthropic:
            if let content = object["content"] as? [[String: Any]] {
                return content.compactMap { $0["text"] as? String }.joined()
            }
        case .openAI:
            if let choices = object["choices"] as? [[String: Any]],
                let message = choices.first?["message"] as? [String: Any],
                let content = message["content"] as? String
            {
                return content
            }
        case .claudeSubscription, .codexSubscription:
            break
        }
        throw TranscriberError.engineFailure(
            NSLocalizedString(
                "intelligence.error.unexpectedResponse", bundle: .module,
                value: "unexpected response format", comment: ""))
    }
}

/// Stockage de la clé d'API dans le trousseau, jamais dans les préférences.
public enum SecretStore {

    private static let service = Workspace.bundleIdentifier

    public static func set(_ value: String, for account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var attributes = query
        attributes[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(attributes as CFDictionary, nil)
    }

    public static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
            let data = item as? Data
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func remove(_ account: String) {
        SecItemDelete(
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ] as CFDictionary)
    }
}
