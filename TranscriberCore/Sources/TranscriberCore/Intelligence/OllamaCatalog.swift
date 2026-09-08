import Foundation

/// Modèles de langue servis par Ollama : ce qui est déjà là, et comment en poser un de plus.
///
/// Le catalogue de `ModelCatalog` couvre la transcription et la diarisation, dont
/// l'application maîtrise le format et l'emplacement. Un modèle de langue, lui, se compte en
/// gigaoctets et se sert par un démon que l'utilisateur a déjà installé : le tirer à part dans
/// l'espace de travail signifierait le télécharger deux fois et le charger nous-mêmes. On
/// s'adresse donc au démon, qui sait le faire, et on se contente de montrer et de demander.
///
/// Tout passe par l'adresse configurée, `127.0.0.1` par défaut : l'application ne joint jamais
/// le registre d'Ollama elle-même. C'est le démon, sur la machine, qui va chercher le modèle.
public enum OllamaCatalog {

    public struct Model: Sendable, Hashable, Identifiable, Comparable {
        public var id: String { name }
        /// Nom complet, étiquette comprise : « qwen2.5:14b ».
        public let name: String
        public let sizeBytes: Int64
        public let modifiedAt: Date?

        public init(name: String, sizeBytes: Int64 = 0, modifiedAt: Date? = nil) {
            self.name = name
            self.sizeBytes = sizeBytes
            self.modifiedAt = modifiedAt
        }

        public static func < (lhs: Model, rhs: Model) -> Bool {
            lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// Étape d'un téléchargement, telle qu'on peut l'afficher.
    public struct Progress: Sendable, Hashable {
        /// Phrase du démon : « pulling manifest », « downloading », « success ».
        public let status: String
        public let completedBytes: Int64
        public let totalBytes: Int64

        public var fraction: Double? {
            guard totalBytes > 0 else { return nil }
            return min(1, Double(completedBytes) / Double(totalBytes))
        }

        public var isFinished: Bool { status.lowercased() == "success" }
    }

    /// Racine du service, déduite de l'adresse de dialogue enregistrée dans les réglages.
    ///
    /// L'utilisateur saisit l'adresse complète (« …/api/chat ») parce que c'est elle qui sert
    /// à converser ; les autres routes se déduisent, pour ne pas lui demander deux adresses
    /// qui ne peuvent pas diverger.
    public static func baseURL(fromChatEndpoint endpoint: String) -> URL? {
        guard var components = URLComponents(string: endpoint), components.host != nil else {
            return nil
        }
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.url
    }

    /// Modèles présents sur la machine, du plus récent au plus ancien.
    public static func installedModels(chatEndpoint: String) async throws -> [Model] {
        guard let base = baseURL(fromChatEndpoint: chatEndpoint) else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "intelligence.error.invalidEndpoint", bundle: .module,
                    value: "invalid service address", comment: ""))
        }
        var request = URLRequest(url: base.appendingPathComponent("api/tags"), timeoutInterval: 15)
        request.httpMethod = "GET"
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw Self.serviceUnreachable
        }
        return parseTags(data)
    }

    /// Lecture de la réponse de `/api/tags`, séparée de l'appel pour être vérifiable.
    static func parseTags(_ data: Data) -> [Model] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let models = object["models"] as? [[String: Any]]
        else { return [] }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        return
            models
            .compactMap { entry -> Model? in
                guard let name = entry["name"] as? String, !name.isEmpty else { return nil }
                let size = (entry["size"] as? NSNumber)?.int64Value ?? 0
                let stamp = entry["modified_at"] as? String
                let date = stamp.flatMap { formatter.date(from: $0) ?? plain.date(from: $0) }
                return Model(name: name, sizeBytes: size, modifiedAt: date)
            }
            .sorted { left, right in
                switch (left.modifiedAt, right.modifiedAt) {
                case let (l?, r?): return l > r
                case (nil, _?): return false
                case (_?, nil): return true
                case (nil, nil): return left < right
                }
            }
    }

    /// Télécharge un modèle, en rendant compte de l'avancement.
    ///
    /// La réponse est un flux d'objets JSON, un par ligne : la lire ligne à ligne est ce qui
    /// permet d'afficher une progression au lieu d'un sablier de plusieurs minutes sur
    /// plusieurs gigaoctets.
    public static func pull(
        _ name: String, chatEndpoint: String, onProgress: @Sendable (Progress) -> Void
    ) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "intelligence.error.noModelName", bundle: .module,
                    value: "no model name given", comment: ""))
        }
        guard let base = baseURL(fromChatEndpoint: chatEndpoint) else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "intelligence.error.invalidEndpoint", bundle: .module,
                    value: "invalid service address", comment: ""))
        }
        var request = URLRequest(url: base.appendingPathComponent("api/pull"), timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(
            withJSONObject: ["model": trimmed, "stream": true])

        let (stream, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw Self.serviceUnreachable
        }
        for try await line in stream.lines {
            guard let step = parseProgressLine(line) else { continue }
            if let failure = step.failure {
                throw TranscriberError.engineFailure(failure)
            }
            if let progress = step.progress { onProgress(progress) }
        }
    }

    /// Une ligne du flux de téléchargement : une étape, une erreur, ou rien d'exploitable.
    static func parseProgressLine(_ line: String) -> (progress: Progress?, failure: String?)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        if let error = object["error"] as? String, !error.isEmpty {
            return (nil, error)
        }
        guard let status = object["status"] as? String else { return nil }
        return (
            Progress(
                status: status,
                completedBytes: (object["completed"] as? NSNumber)?.int64Value ?? 0,
                totalBytes: (object["total"] as? NSNumber)?.int64Value ?? 0),
            nil
        )
    }

    private static var serviceUnreachable: TranscriberError {
        TranscriberError.invalidOperation(
            NSLocalizedString(
                "intelligence.error.ollamaUnreachable", bundle: .module,
                value: "Ollama does not answer at this address. Start it, then try again.",
                comment: ""))
    }
}
