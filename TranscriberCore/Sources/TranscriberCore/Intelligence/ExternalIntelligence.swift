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
        /// Claude Code installé par l'utilisateur, avec le compte Anthropic qu'il y a connecté.
        /// Le nom du cas, enregistré dans les réglages, reste celui des versions précédentes.
        case claudeSubscription
        /// Codex CLI installé par l'utilisateur, avec le compte OpenAI qu'il y a connecté.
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
            // Le libellé nomme le compte de l'éditeur, donc celui qui reçoit la transcription,
            // sans promettre l'usage d'un abonnement que l'éditeur n'a pas confirmé pour une
            // application tierce. « Installé sur ce Mac » aurait été lu, à côté d'Ollama, comme
            // une analyse faite sur la machine.
            case .claudeSubscription:
                return NSLocalizedString(
                    "intelligence.provider.claudeCode", bundle: .module,
                    value: "Claude Code (your Anthropic account)", comment: "")
            case .codexSubscription:
                return NSLocalizedString(
                    "intelligence.provider.codexCLI", bundle: .module,
                    value: "Codex CLI (your OpenAI account)", comment: "")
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

        /// Avertissement montré à l'activation et dans les réglages.
        ///
        /// Pour un outil en ligne de commande, il dit les conditions dans lesquelles l'éditeur
        /// admet cet usage : la page « Legal and compliance » de Claude Code autorise
        /// l'utilisateur à se connecter à l'outil officiel non modifié avec son propre
        /// abonnement, et interdit à une application tierce de proposer la connexion à
        /// Claude.ai ou de faire passer des requêtes par les identifiants d'un abonnement pour
        /// le compte de ses utilisateurs. Transcriber lance l'outil que l'utilisateur a
        /// installé, tel quel, avec la session qu'il y a ouverte, sans jamais toucher à ses
        /// identifiants : le dire évite de promettre plus que ce que l'éditeur accorde.
        public var warning: String {
            if provider.usesCommandLine {
                return String(
                    format: NSLocalizedString(
                        "intelligence.warning.subscriptionTerms", bundle: .module,
                        value:
                            "Transcriber runs the official %1$@ tool you installed on this Mac, unmodified, with the account you signed in to it, and never handles your credentials. The transcript is sent to %2$@ under that account's terms and usage limits. This data leaves your Mac.",
                        comment: ""), command.isEmpty ? provider.defaultCommand : command,
                    CommandLineIntelligence.maker(of: provider))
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
        try await completion(request, timeout: timeout).text
    }

    public func complete(instructions: String, prompt: String, timeout: TimeInterval = 120)
        async throws -> String
    {
        try await completion(
            IntelligencePrompts.Request(instructions: instructions, prompt: prompt),
            timeout: timeout
        ).text
    }

    /// Réponse et indicateur de troncature. Le délai porte sur l'inactivité de la connexion,
    /// pas sur la durée totale : une longue génération qui avance n'est pas coupée.
    public func completion(_ request: IntelligencePrompts.Request, timeout: TimeInterval = 120)
        async throws -> AnalysisCompletion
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
            return AnalysisCompletion(
                text: try await CommandLineIntelligence(configuration: configuration)
                    .complete(
                        instructions: request.instructions, prompt: request.prompt,
                        timeout: max(timeout, 300)))
        }
        let urlRequest = try Self.httpRequest(
            for: configuration, instructions: request.instructions, prompt: request.prompt,
            timeout: timeout)
        let host = urlRequest.url?.host ?? configuration.endpoint
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: urlRequest)
        } catch let error as URLError {
            throw Self.connectionError(error, provider: configuration.provider, host: host)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
        guard let http = response as? HTTPURLResponse else {
            throw Self.unreadableResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw Self.serviceError(
                status: http.statusCode, data: data, provider: configuration.provider,
                model: configuration.model)
        }
        return try Self.extractCompletion(from: data, provider: configuration.provider)
    }

    /// Fenêtre demandée à Ollama, en jetons.
    ///
    /// Sans `num_ctx`, Ollama applique sa fenêtre par défaut (2 048 ou 4 096 jetons selon la
    /// version) et retire le début de l'invite qui dépasse, sans erreur : la transcription
    /// disparaissait en silence. 8 192 jetons tiennent les 16 000 caractères du budget
    /// d'Ollama et la réponse, et restent dans la fenêtre d'entraînement des modèles courants,
    /// y compris ceux qui ne vont pas au-delà de 8 192.
    public static let ollamaContextTokens = 8192

    /// Longueur maximale d'une réponse d'Anthropic. 2 048 jetons suffisaient pour un résumé de
    /// 180 mots, pas pour le compte rendu d'une réunion d'une heure maintenant lue d'un bloc.
    static let anthropicMaximumTokens = 4096

    /// Requête HTTP d'un appel, séparée de l'envoi pour être vérifiable.
    static func httpRequest(
        for configuration: Configuration, instructions: String, prompt: String,
        timeout: TimeInterval
    ) throws -> URLRequest {
        guard let url = URL(string: configuration.endpoint), url.host != nil else {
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
                "options": ["num_ctx": ollamaContextTokens],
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
                "max_tokens": anthropicMaximumTokens,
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
            // Ces fournisseurs ne passent pas par HTTP.
            body = [:]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func extractText(from data: Data, provider: Provider) throws -> String {
        try extractCompletion(from: data, provider: provider).text
    }

    /// Texte de la réponse, et si le service l'a arrêtée sur sa limite de longueur
    /// (`stop_reason` chez Anthropic, `finish_reason` chez OpenAI, `done_reason` chez Ollama).
    static func extractCompletion(from data: Data, provider: Provider) throws -> AnalysisCompletion {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw unreadableResponse
        }
        switch provider {
        case .ollama:
            if let message = object["message"] as? [String: Any],
                let content = message["content"] as? String
            {
                return AnalysisCompletion(
                    text: content, isTruncated: (object["done_reason"] as? String) == "length")
            }
        case .anthropic:
            if let content = object["content"] as? [[String: Any]] {
                return AnalysisCompletion(
                    text: content.compactMap { $0["text"] as? String }.joined(),
                    isTruncated: (object["stop_reason"] as? String) == "max_tokens")
            }
        case .openAI:
            if let choices = object["choices"] as? [[String: Any]],
                let message = choices.first?["message"] as? [String: Any],
                let content = message["content"] as? String
            {
                return AnalysisCompletion(
                    text: content,
                    isTruncated: (choices.first?["finish_reason"] as? String) == "length")
            }
        case .claudeSubscription, .codexSubscription:
            break
        }
        throw TranscriberError.engineFailure(
            NSLocalizedString(
                "intelligence.error.unexpectedResponse", bundle: .module,
                value: "unexpected response format", comment: ""))
    }

    private static var unreadableResponse: TranscriberError {
        TranscriberError.engineFailure(
            NSLocalizedString(
                "intelligence.error.unreadableResponse", bundle: .module,
                value: "unreadable response", comment: ""))
    }

    // MARK: Erreurs

    /// Explication tirée du corps d'une réponse d'erreur : `error.message` chez Anthropic et
    /// OpenAI, `error` chez Ollama. Le JSON lui-même ne s'affiche jamais.
    static func serviceMessage(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let message: String?
        if let error = object["error"] as? [String: Any] {
            message = error["message"] as? String
        } else {
            message = object["error"] as? String ?? object["message"] as? String
        }
        guard let message = message?.trimmingCharacters(in: .whitespacesAndNewlines),
            !message.isEmpty
        else { return nil }
        return message.count > 240 ? String(message.prefix(240)) + "…" : message
    }

    /// Erreur HTTP traduite en ce que l'utilisateur peut faire.
    ///
    /// Une clé refusée ou un modèle mal nommé affichait « Échec du moteur : réponse du
    /// service : » suivi de 400 octets de JSON en anglais. Les cas courants ont leur phrase,
    /// qui nomme le service ; les autres gardent l'explication du service, sans son JSON.
    static func serviceError(status: Int, data: Data, provider: Provider, model: String)
        -> Error
    {
        let service = CommandLineIntelligence.maker(of: provider)
        let explanation = serviceMessage(from: data)
        switch status {
        case 401, 403:
            return AnalysisServiceError(
                kind: .keyRefused,
                message: String(
                    format: NSLocalizedString(
                        "intelligence.error.keyRefused", bundle: .module,
                        value: "%@ refused the API key. Check it in Settings ▸ Analysis.",
                        comment: ""), service))
        case 404:
            if provider == .ollama {
                return AnalysisServiceError(
                    kind: .unknownModel,
                    message: String(
                        format: NSLocalizedString(
                            "intelligence.error.ollamaUnknownModel", bundle: .module,
                            value:
                                "Ollama has no model named “%@”. Download it in Settings ▸ Analysis, or choose an installed one.",
                            comment: ""), model))
            }
            return AnalysisServiceError(
                kind: .unknownModel,
                message: String(
                    format: NSLocalizedString(
                        "intelligence.error.unknownModel", bundle: .module,
                        value: "%1$@ does not know the model “%2$@”. Check its name in Settings ▸ Analysis.",
                        comment: ""), service, model))
        case 429:
            return AnalysisServiceError(
                kind: .rateLimited,
                message: String(
                    format: NSLocalizedString(
                        "intelligence.error.rateLimited", bundle: .module,
                        value:
                            "%@ is limiting requests for now (rate or quota limit). Try again later.",
                        comment: ""), service))
        case 500...599:
            return AnalysisServiceError(
                kind: .unavailable,
                message: String(
                    format: NSLocalizedString(
                        "intelligence.error.serviceUnavailable", bundle: .module,
                        value: "%1$@ is unavailable for now (error %2$lld). Try again later.",
                        comment: ""), service, status))
        default:
            if let explanation {
                return AnalysisServiceError(
                    kind: .rejected,
                    message: String(
                        format: NSLocalizedString(
                            "intelligence.error.serviceRejected", bundle: .module,
                            value: "%1$@ refused the request: %2$@", comment: ""),
                        service, explanation))
            }
            return AnalysisServiceError(
                kind: .rejected,
                message: String(
                    format: NSLocalizedString(
                        "intelligence.error.serviceStatus", bundle: .module,
                        value: "%1$@ answered with error %2$lld.", comment: ""),
                    service, status))
        }
    }

    /// Erreur de connexion traduite en nommant le service. Une requête annulée n'est pas une
    /// panne : elle rend `CancellationError`.
    static func connectionError(_ error: URLError, provider: Provider, host: String) -> Error {
        let service = CommandLineIntelligence.maker(of: provider)
        switch error.code {
        case .cancelled:
            return CancellationError()
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return AnalysisServiceError(
                kind: .offline,
                message: String(
                    format: NSLocalizedString(
                        "intelligence.error.offline", bundle: .module,
                        value: "This Mac is not connected to the internet, so %@ cannot be reached.",
                        comment: ""), service))
        case .timedOut:
            return AnalysisServiceError(
                kind: .timedOut,
                message: String(
                    format: NSLocalizedString(
                        "intelligence.error.timedOut", bundle: .module,
                        value: "%@ did not answer in time. Try again in a moment.", comment: ""),
                    service))
        default:
            if provider == .ollama {
                return AnalysisServiceError(
                    kind: .unreachable,
                    message: NSLocalizedString(
                        "intelligence.error.ollamaUnreachable", bundle: .module,
                        value: "Ollama does not answer at this address. Start it, then try again.",
                        comment: ""))
            }
            return AnalysisServiceError(
                kind: .unreachable,
                message: String(
                    format: NSLocalizedString(
                        "intelligence.error.unreachable", bundle: .module,
                        value: "%1$@ cannot be reached at %2$@. Check the address and the connection.",
                        comment: ""), service, host))
        }
    }
}

extension ExternalIntelligence: AnalysisResponder {
    /// Délai d'inactivité selon le service. Ollama ne renvoie rien avant d'avoir fini quand la
    /// réponse n'est pas diffusée, et un grand modèle sur un Mac modeste dépasse les deux
    /// minutes sur une invite de 16 000 caractères ; les API distantes répondent bien avant.
    public func respond(to request: IntelligencePrompts.Request) async throws
        -> AnalysisCompletion
    {
        try await completion(request, timeout: configuration.provider == .ollama ? 600 : 180)
    }
}

/// Échec d'un service d'analyse, dit dans la langue de l'interface et en nommant le service.
///
/// Distinct de `TranscriberError.engineFailure` : « Échec du moteur » faisait chercher un
/// défaut de l'application là où il fallait corriger une clé, un nom de modèle, ou attendre.
public struct AnalysisServiceError: LocalizedError, Sendable, Equatable {

    public enum Kind: Sendable, Equatable {
        case keyRefused
        case unknownModel
        case rateLimited
        case unavailable
        case rejected
        case unreachable
        case offline
        case timedOut
        /// L'outil en ligne de commande refuse une option que Transcriber lui passe : sa
        /// version ne la connaît pas, il faut le mettre à jour.
        case outdatedTool
        case failed
    }

    public let kind: Kind
    public let message: String

    public init(kind: Kind, message: String) {
        self.kind = kind
        self.message = message
    }

    public var errorDescription: String? { message }
}

extension ExternalIntelligence.Configuration {

    /// La même configuration pour un autre fournisseur : adresse, modèle et commande par
    /// défaut de celui-ci, et sa propre clé.
    ///
    /// Le changement de fournisseur gardait la clé saisie pour le précédent : passer
    /// d'Anthropic à OpenAI puis tester le service envoyait la clé secrète d'Anthropic aux
    /// serveurs d'OpenAI, et revenir à Anthropic obligeait à ressaisir une clé écrasée.
    public func switched(to provider: ExternalIntelligence.Provider, keys: APIKeyStore = APIKeyStore())
        -> ExternalIntelligence.Configuration
    {
        ExternalIntelligence.Configuration(
            isEnabled: isEnabled, provider: provider, apiKey: keys.key(for: provider))
    }
}

/// Où vivent les secrets : le trousseau pour l'application, une table en mémoire pour les
/// tests, qui ne doivent jamais toucher au trousseau de l'utilisateur.
public protocol SecretBackend: Sendable {
    func secret(for account: String) -> String?
    /// Une valeur vide efface l'entrée.
    func setSecret(_ value: String, for account: String)
}

public struct KeychainSecrets: SecretBackend {
    public init() {}

    public func secret(for account: String) -> String? { SecretStore.get(account) }

    public func setSecret(_ value: String, for account: String) {
        SecretStore.set(value, for: account)
    }
}

/// Clés d'API, une entrée de trousseau par fournisseur.
public struct APIKeyStore: Sendable {

    /// Entrée unique des versions précédentes, partagée par les deux fournisseurs à clé.
    public static let legacyAccount = "externalIntelligence"

    let backend: any SecretBackend

    public init(backend: any SecretBackend = KeychainSecrets()) {
        self.backend = backend
    }

    /// Compte de trousseau d'un fournisseur, nil quand il ne prend pas de clé.
    public static func account(for provider: ExternalIntelligence.Provider) -> String? {
        provider.needsAPIKey ? "\(legacyAccount).\(provider.rawValue)" : nil
    }

    public func key(for provider: ExternalIntelligence.Provider) -> String {
        guard let account = Self.account(for: provider) else { return "" }
        return backend.secret(for: account) ?? ""
    }

    public func setKey(_ key: String, for provider: ExternalIntelligence.Provider) {
        guard let account = Self.account(for: provider) else { return }
        backend.setSecret(key.trimmingCharacters(in: .whitespacesAndNewlines), for: account)
    }

    /// Range la clé de l'entrée unique des versions précédentes sous le bon fournisseur.
    ///
    /// Le préfixe de la clé désigne son fournisseur (« sk-ant- » chez Anthropic, « sk- »
    /// chez OpenAI) ; à défaut, elle rejoint le fournisseur configuré s'il prend une clé. Une
    /// clé déjà rangée n'est jamais écrasée. Sans destinataire possible, l'ancienne entrée est
    /// laissée en place plutôt que perdue. Rend le fournisseur retenu, nil si rien n'a bougé.
    @discardableResult
    public func migrateLegacyKey(configuredProvider: ExternalIntelligence.Provider)
        -> ExternalIntelligence.Provider?
    {
        guard
            let legacy = backend.secret(for: Self.legacyAccount)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !legacy.isEmpty
        else { return nil }
        let target: ExternalIntelligence.Provider?
        if legacy.hasPrefix("sk-ant-") {
            target = .anthropic
        } else if legacy.hasPrefix("sk-") {
            target = .openAI
        } else {
            target = configuredProvider.needsAPIKey ? configuredProvider : nil
        }
        guard let target else { return nil }
        if key(for: target).isEmpty { setKey(legacy, for: target) }
        backend.setSecret("", for: Self.legacyAccount)
        return target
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
