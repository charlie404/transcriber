import Foundation
import GRDB
import NaturalLanguage

/// Recherche sémantique locale (ORG-06).
///
/// Les empreintes de phrases sont calculées par le moteur linguistique du système : aucun
/// service distant, aucun modèle à télécharger. La recherche par mots-clés reste la voie
/// principale ; celle-ci retrouve un passage dont on ne se rappelle plus les termes exacts.
///
/// Chaque modèle d'empreintes est propre à une langue : deux vecteurs calculés par deux
/// modèles différents ne veulent rien dire l'un pour l'autre. L'indexation comme la recherche
/// s'en tiennent donc à la langue du contenu, jamais à celle de l'interface.
public struct SemanticIndex: Sendable {

    public struct Result: Sendable, Hashable, Identifiable {
        public var id: Int64 { segmentId }
        public let segmentId: Int64
        public let recordingId: Int64
        public let recordingTitle: String
        public let speakerName: String?
        public let start: Double
        public let text: String
        public let similarity: Float
    }

    public let store: LibraryStore

    public init(store: LibraryStore) {
        self.store = store
    }

    /// Le moteur ne couvre pas toutes les langues ; on retombe alors sur la recherche mot-clé.
    /// Une langue inconnue (nil) n'est pas exploitable non plus : il n'existe pas de modèle
    /// par défaut sur lequel se rabattre.
    public static func isAvailable(for language: String?) -> Bool {
        embedding(for: language) != nil
    }

    /// Code de langue exploitable, ou nil quand aucune langue n'est connue. Une langue connue
    /// n'est jamais remplacée par une autre, et une langue inconnue n'est jamais remplacée par
    /// celle de l'interface : ce serait encoder le texte avec le modèle d'une autre langue.
    static func resolvedLanguageCode(for language: String?) -> String? {
        guard let language else { return nil }
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Code de base d'une langue (« pt-BR » donne « pt »), pour rapprocher deux langues sans
    /// tenir compte de la région.
    static func baseLanguageCode(for language: String?) -> String? {
        guard let code = resolvedLanguageCode(for: language) else { return nil }
        return Locale.Language(identifier: code).languageCode?.identifier ?? code
    }

    /// Identifiants à essayer pour un code donné : la valeur telle quelle, puis sa forme avec
    /// script, puis sa forme nue (« pt-BR » donne « pt »). `NLEmbedding` normalise déjà la
    /// région de son côté, « pt-BR » et « pt » renvoyant le même modèle : ces formes réduites
    /// ne débloquent donc aucune langue de plus, elles servent de filet pour un identifiant
    /// que le moteur ne reconnaîtrait pas tel quel. Le script passe avant la forme nue car il
    /// distingue bien deux modèles (« zh-Hans » et « zh-Hant »).
    static func embeddingCandidates(for code: String) -> [String] {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var candidates = [trimmed]
        let language = Locale.Language(identifier: trimmed)
        if let base = language.languageCode?.identifier {
            let script =
                language.script?.identifier
                ?? Locale.Language(identifier: language.maximalIdentifier).script?.identifier
            if let script { candidates.append("\(base)-\(script)") }
            candidates.append(base)
        }
        var seen = Set<String>()
        return candidates.filter { seen.insert($0).inserted }
    }

    /// Langue devinée sur le début du texte, quand l'enregistrement n'en porte aucune.
    static func detectedLanguage(in segments: [Segment]) -> String? {
        detectedLanguage(inTexts: segments.map(\.text))
    }

    /// Même détection, à partir des seuls textes de segments : la recherche rejoue ainsi
    /// exactement le choix fait à l'indexation, sans recharger le document entier.
    static func detectedLanguage(inTexts texts: [String]) -> String? {
        var sample = ""
        for text in texts {
            sample += text + " "
            if sample.count >= 600 { break }
        }
        return LanguageDetector.detect(in: sample)
    }

    /// Modèle d'empreintes d'une langue, avec l'identifiant sous lequel il a été obtenu.
    /// Cet identifiant est la clé de comparaison : deux textes ne se comparent que s'ils ont
    /// été encodés par le même modèle.
    static func embeddingModel(for language: String?)
        -> (identifier: String, embedding: NLEmbedding)?
    {
        guard let code = resolvedLanguageCode(for: language) else { return nil }
        for candidate in embeddingCandidates(for: code) {
            if let embedding = NLEmbedding.sentenceEmbedding(for: NLLanguage(rawValue: candidate)) {
                return (candidate, embedding)
            }
        }
        return nil
    }

    static func embedding(for language: String?) -> NLEmbedding? {
        embeddingModel(for: language)?.embedding
    }

    static func embeddingIdentifier(for language: String?) -> String? {
        embeddingModel(for: language)?.identifier
    }

    static func vector(for text: String, embedding: NLEmbedding) -> [Float]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return nil }
        guard let raw = embedding.vector(for: trimmed) else { return nil }
        var values = raw.map { Float($0) }
        // Normalisation : la similarité cosinus se réduit alors à un produit scalaire.
        let norm = values.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0 else { return nil }
        values = values.map { $0 / norm }
        return values
    }

    // MARK: - Indexation

    /// Calcule et stocke les empreintes des segments d'un enregistrement.
    @discardableResult
    public func index(recordingId: Int64, progress: (@Sendable (Double) -> Void)? = nil) throws
        -> Int
    {
        guard let document = try store.loadDocument(recordingId: recordingId) else { return 0 }
        // La langue du contenu prime : faute de langue enregistrée, on la devine sur le texte
        // déjà transcrit. Si la détection ne répond pas non plus, on refuse d'indexer plutôt
        // que de retomber sur la langue de l'interface, qui calculerait les empreintes avec
        // le modèle d'une langue étrangère au contenu.
        let storedLanguage = Self.resolvedLanguageCode(for: document.recording.language)
        guard let contentLanguage = storedLanguage ?? Self.detectedLanguage(in: document.segments)
        else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "search.semanticLanguageUndetermined", bundle: .module,
                    value: "The language of this recording could not be determined.", comment: ""))
        }
        guard let embedding = Self.embedding(for: contentLanguage) else {
            // Langue non couverte par le moteur : on saute l'enregistrement en le signalant,
            // plutôt que de l'indexer avec le modèle d'une autre langue.
            let name = LanguageDetector.displayName(
                for: Self.baseLanguageCode(for: contentLanguage) ?? contentLanguage)
            throw TranscriberError.invalidOperation(
                String(
                    format: NSLocalizedString(
                        "search.semanticLanguageUnsupportedFor", bundle: .module,
                        value: "Semantic search does not support %@.", comment: ""),
                    name))
        }

        var rows: [SegmentEmbedding] = []
        let total = max(1, document.segments.count)
        for (index, segment) in document.segments.enumerated() {
            guard let segmentId = segment.id else { continue }
            if let values = Self.vector(for: segment.text, embedding: embedding) {
                rows.append(
                    SegmentEmbedding(
                        segmentId: segmentId, recordingId: recordingId,
                        vector: VectorCodec.encode(values)))
            }
            if index % 25 == 0 { progress?(Double(index) / Double(total)) }
        }

        let prepared = rows
        try store.database.write { db in
            try SegmentEmbedding.filter(Column("recordingId") == recordingId).deleteAll(db)
            for row in prepared { try row.insert(db) }
        }
        progress?(1)
        return rows.count
    }

    public func indexedRecordingIds() throws -> Set<Int64> {
        try store.database.read { db in
            Set(try Int64.fetchAll(db, sql: "SELECT DISTINCT recordingId FROM segmentEmbedding"))
        }
    }

    public func isIndexed(recordingId: Int64) throws -> Bool {
        try store.database.read { db in
            try SegmentEmbedding.filter(Column("recordingId") == recordingId).fetchCount(db) > 0
        }
    }

    public func clear(recordingId: Int64? = nil) throws {
        try store.database.write { db in
            if let recordingId {
                _ = try SegmentEmbedding.filter(Column("recordingId") == recordingId).deleteAll(db)
            } else {
                _ = try SegmentEmbedding.deleteAll(db)
            }
        }
    }

    // MARK: - Recherche

    /// Modèle d'empreintes utilisé pour chaque enregistrement indexé, par identifiant de
    /// modèle. La langue retenue est celle de l'indexation : celle de l'enregistrement quand
    /// elle est renseignée, sinon la même détection rejouée sur le même texte, qui donne donc
    /// la même réponse.
    static func indexedEmbeddingIdentifiers(_ db: Database) throws -> [Int64: String] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT recording.id AS recordingId, recording.language AS language
                  FROM recording
                 WHERE recording.id IN (SELECT DISTINCT recordingId FROM segmentEmbedding)
                """)
        var identifiers: [Int64: String] = [:]
        // Charger un modèle coûte cher : une langue n'est résolue qu'une fois.
        var cache: [String: String?] = [:]
        for row in rows {
            let recordingId: Int64 = row["recordingId"]
            var language = Self.resolvedLanguageCode(for: row["language"] as String?)
            if language == nil {
                // L'échantillon s'arrête à 600 caractères et chaque segment en apporte au
                // moins un (le séparateur) : 600 segments suffisent toujours à le remplir.
                let texts = try String.fetchAll(
                    db,
                    sql: """
                        SELECT text FROM segment WHERE recordingId = ?
                         ORDER BY orderIndex LIMIT 600
                        """,
                    arguments: [recordingId])
                language = Self.detectedLanguage(inTexts: texts)
            }
            guard let language else { continue }
            let identifier: String?
            if let cached = cache[language] {
                identifier = cached
            } else {
                identifier = Self.embeddingIdentifier(for: language)
                cache[language] = identifier
            }
            if let identifier { identifiers[recordingId] = identifier }
        }
        return identifiers
    }

    /// Clé du modèle derrière un identifiant de langue. Deux identifiants qui désignent le
    /// même modèle doivent tomber dans le même groupe, sans quoi la recherche découperait
    /// l'index en partitions qui n'existent pas : « pt » et « pt-BR » sont le même modèle
    /// (`NLEmbedding` ignore la région), « zh-Hans » et « zh-Hant » non (le script, lui,
    /// change de modèle).
    static func modelKey(for identifier: String) -> String {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let language = Locale.Language(identifier: trimmed)
        guard let base = language.languageCode?.identifier else { return trimmed }
        let script =
            language.script?.identifier
            ?? Locale.Language(identifier: language.maximalIdentifier).script?.identifier
        guard let script else { return base }
        return "\(base)-\(script)"
    }

    /// Découpe l'index en partitions comparables : à chaque enregistrement sa clé de modèle,
    /// et à chaque clé un identifiant concret avec lequel recharger ce modèle. Le plus petit
    /// identifiant est retenu, pour que deux recherches identiques rechargent le même.
    static func partitionedIndex(_ identifiers: [Int64: String])
        -> (byRecording: [Int64: String], samples: [String: String])
    {
        var byRecording: [Int64: String] = [:]
        var samples: [String: String] = [:]
        for (recordingId, identifier) in identifiers {
            let key = modelKey(for: identifier)
            byRecording[recordingId] = key
            if let current = samples[key], current <= identifier { continue }
            samples[key] = identifier
        }
        return (byRecording, samples)
    }

    /// Partition la plus fournie de l'index. À égalité, la clé la plus petite : le repli est
    /// alors le même d'une recherche à l'autre.
    static func dominantKey(in byRecording: [Int64: String]) -> String? {
        var counts: [String: Int] = [:]
        for key in byRecording.values { counts[key, default: 0] += 1 }
        return counts.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key
    }

    /// Langue de la requête, cherchée parmi les seules partitions présentes dans l'index.
    /// Sur quelques mots, `NLLanguageRecognizer` propose volontiers une langue voisine qui
    /// n'est pas indexée : on lit donc ses hypothèses plutôt que sa seule réponse dominante,
    /// et on garde la mieux notée parmi les langues réellement indexées.
    static func queryKey(for query: String, among keys: Set<String>) -> String? {
        // En dessous, l'hypothèse est trop incertaine pour trancher : la langue dominante de
        // l'index est un repli plus sûr qu'une partition choisie de justesse.
        let minimumProbability = 0.3
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(query)
        var best: (key: String, probability: Double)?
        for (language, probability) in recognizer.languageHypotheses(withMaximum: 6) {
            let key = modelKey(for: language.rawValue)
            guard keys.contains(key) else { continue }
            // Les hypothèses arrivent dans un ordre quelconque : à égalité de score, la clé
            // la plus petite tranche, sans quoi la réponse changerait d'un appel à l'autre.
            if let best,
                best.probability > probability
                    || (best.probability == probability && best.key <= key)
            {
                continue
            }
            best = (key, probability)
        }
        guard let best, best.probability >= minimumProbability else { return nil }
        return best.key
    }

    /// Partition interrogée par une recherche. Une recherche n'en interroge qu'une seule :
    /// c'est la condition pour que les scores se comparent entre eux et que le seuil de
    /// similarité veuille dire quelque chose.
    static func searchKey(
        requested language: String?, query: String, byRecording: [Int64: String],
        among keys: Set<String>
    ) -> String? {
        // Langue demandée : elle prime. Si l'index ne contient rien dans cette langue, la
        // recherche ne renvoie rien plutôt que d'aller chercher dans une autre.
        if let code = resolvedLanguageCode(for: language) {
            let key = modelKey(for: code)
            return keys.contains(key) ? key : nil
        }
        // Langue automatique : celle dans laquelle la requête est écrite.
        if let key = queryKey(for: query, among: keys) { return key }
        // Requête trop courte ou trop ambiguë pour la reconnaître : faute de mieux, la langue
        // la plus représentée dans l'index.
        return dominantKey(in: byRecording)
    }

    /// Recherche par le sens.
    ///
    /// Les empreintes stockées ont été calculées avec le modèle de la langue de chaque
    /// enregistrement, et deux modèles ne notent pas sur la même échelle : mêler leurs scores
    /// dans un seul classement ne donnerait qu'un ordre arbitraire, où un mauvais résultat
    /// dans une langue passerait devant un bon dans une autre, et où un seuil unique ne
    /// conviendrait à aucun des deux. Ces modèles sont d'ailleurs monolingues : encoder une
    /// requête française avec le modèle anglais ne produit rien qui ait un sens.
    ///
    /// Une recherche ne porte donc que sur une langue à la fois, choisie dans cet ordre :
    ///
    /// 1. la langue demandée par `language` ; si l'index ne contient rien dans cette langue,
    ///    la recherche ne renvoie rien ;
    /// 2. en langue automatique, la langue dans laquelle la requête est écrite, pour autant
    ///    qu'elle soit indexée ;
    /// 3. si la requête est trop courte ou trop ambiguë pour la reconnaître, la langue la
    ///    plus représentée dans l'index.
    ///
    /// Tous les scores renvoyés viennent ainsi du même modèle : leur classement et le seuil
    /// `minimumSimilarity` sont enfin comparables.
    /// Les filtres de l'écran de recherche sont appliqués en SQL, avant le tri et la
    /// limite : les écarter après coup aurait vidé la liste dès que les meilleurs scores de
    /// la bibliothèque entière viennent d'un dossier que l'utilisateur avait exclu.
    public func search(
        _ query: String, filters: SearchFilters = .empty, language: String? = nil,
        limit: Int = 40, minimumSimilarity: Float = 0.35
    ) throws -> [Result] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return [] }

        let identifiers = try store.database.read { db in
            try Self.indexedEmbeddingIdentifiers(db)
        }
        guard !identifiers.isEmpty else { return [] }

        // Partitions et vecteur de requête sont des valeurs immuables : la fermeture de
        // lecture qui les capture s'exécute en concurrence.
        let (partitions, samples) = Self.partitionedIndex(identifiers)
        guard
            let searchedKey = Self.searchKey(
                requested: language, query: trimmed, byRecording: partitions,
                among: Set(samples.keys)),
            let identifier = samples[searchedKey],
            let embedding = Self.embedding(for: identifier),
            let queryVector = Self.vector(for: trimmed, embedding: embedding)
        else { return [] }

        // Clauses et arguments sont figés avant la lecture : le tuple de `sqlRestriction`
        // n'est pas Sendable, la fermeture de lecture ne doit capturer que des valeurs.
        let restriction = filters.sqlRestriction()
        let whereClause =
            restriction.clauses.isEmpty
            ? "" : "WHERE " + restriction.clauses.joined(separator: " AND ")
        let restrictionArguments = StatementArguments(restriction.arguments) ?? StatementArguments()

        return try store.database.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT segmentEmbedding.vector AS vector,
                           segment.id AS segmentId, segment.start AS start, segment.text AS text,
                           segment.recordingId AS recordingId, recording.title AS recordingTitle,
                           speaker.displayName AS speakerName, speaker.isNamed AS speakerIsNamed,
                           speaker.colorIndex AS speakerColorIndex
                      FROM segmentEmbedding
                      JOIN segment ON segment.id = segmentEmbedding.segmentId
                      JOIN recording ON recording.id = segment.recordingId
                      LEFT JOIN speaker ON speaker.id = segment.speakerId
                    \(whereClause)
                    """,
                arguments: restrictionArguments)

            var results: [Result] = []
            results.reserveCapacity(min(rows.count, limit))
            for row in rows {
                // Le tri par modèle se fait ici, avant de décoder quoi que ce soit : un
                // enregistrement d'une autre partition n'est pas comparable, on l'ignore.
                let recordingId: Int64 = row["recordingId"]
                guard partitions[recordingId] == searchedKey else { continue }
                guard let data = row["vector"] as Data?,
                    let vector = VectorCodec.decode(data), vector.count == queryVector.count
                else { continue }
                var score: Float = 0
                for index in 0..<vector.count { score += vector[index] * queryVector[index] }
                guard score >= minimumSimilarity else { continue }
                results.append(
                    Result(
                        segmentId: row["segmentId"], recordingId: recordingId,
                        recordingTitle: row["recordingTitle"],
                        speakerName: (row["speakerName"] as String?).map {
                            SpeakerNaming.resolve(
                                displayName: $0, isNamed: row["speakerIsNamed"] ?? false,
                                colorIndex: row["speakerColorIndex"] ?? 0)
                        },
                        start: row["start"], text: row["text"], similarity: score))
            }
            return Array(results.sorted { $0.similarity > $1.similarity }.prefix(limit))
        }
    }
}
