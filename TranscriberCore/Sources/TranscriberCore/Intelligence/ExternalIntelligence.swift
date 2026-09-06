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
                    value: "Claude (Anthropic)", comment: "")
            case .openAI:
                return NSLocalizedString(
                    "intelligence.provider.openAI", bundle: .module, value: "OpenAI", comment: "")
            }
        }

        /// Ollama tourne en local : c'est le seul fournisseur qui ne fait pas sortir les
        /// données de la machine, à condition de pointer sur localhost.
        public var leavesMachineByDefault: Bool { self != .ollama }

        public var defaultEndpoint: String {
            switch self {
            case .ollama: return "http://127.0.0.1:11434/api/chat"
            case .anthropic: return "https://api.anthropic.com/v1/messages"
            case .openAI: return "https://api.openai.com/v1/chat/completions"
            }
        }

        public var defaultModel: String {
            switch self {
            case .ollama: return "llama3.2"
            case .anthropic: return "claude-sonnet-5"
            case .openAI: return "gpt-4o-mini"
            }
        }
    }

    public struct Configuration: Sendable, Hashable, Codable {
        public var isEnabled: Bool
        public var provider: Provider
        public var endpoint: String
        public var model: String
        /// La clé n'est jamais écrite dans les préférences : elle vit dans le trousseau.
        public var apiKey: String

        public init(
            isEnabled: Bool = false, provider: Provider = .ollama, endpoint: String = "",
            model: String = "", apiKey: String = ""
        ) {
            self.isEnabled = isEnabled
            self.provider = provider
            self.endpoint = endpoint.isEmpty ? provider.defaultEndpoint : endpoint
            self.model = model.isEmpty ? provider.defaultModel : model
            self.apiKey = apiKey
        }

        /// Vrai quand l'usage de cette configuration enverrait des données hors de la machine.
        public var sendsDataOutside: Bool {
            guard let url = URL(string: endpoint), let host = url.host else { return true }
            let localHosts: Set<String> = ["127.0.0.1", "localhost", "::1", "0.0.0.0"]
            return !localHosts.contains(host)
        }

        public var warning: String {
            sendsDataOutside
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
