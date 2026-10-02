import Foundation
import GRDB
import NaturalLanguage

/// Recherche sémantique locale (ORG-06).
///
/// Les termes de chaque passage sont extraits par l'étiqueteur du système, et leur proximité
/// est mesurée par son plongement de mots : aucun service distant, aucun modèle à télécharger.
/// La recherche par mots-clés reste la voie principale ; celle-ci retrouve un passage dont on
/// ne se rappelle plus les termes exacts.
///
/// Chaque plongement est propre à une langue : deux termes ne se comparent que dans la même.
/// L'indexation comme la recherche s'en tiennent donc à la langue du contenu, jamais à celle
/// de l'interface.
///
/// L'index ne stocke plus de vecteur de phrase. Mesuré sur le corpus de l'audit, le plongement
/// de phrase classait mal (passage attendu en tête 3 fois sur 12) et coûtait 13 à 30 ms par
/// passage à l'indexation, soit 209 s pour 51 heures de bibliothèque ; l'extraction des termes
/// coûte 0,5 ms par passage, et c'est elle qui classe bien (voir `SemanticTerms`).
public struct SemanticIndex: Sendable {

    public struct Result: Sendable, Hashable, Identifiable {
        public var id: Int64 { segmentId }
        public let segmentId: Int64
        public let recordingId: Int64
        public let recordingTitle: String
        public let speakerName: String?
        public let start: Double
        public let text: String
        /// Score d'appariement, entre 0 et 1, autour de 0,3 pour une reformulation fidèle et
        /// sous 0,2 pour un passage sans rapport. Son maximum, atteint quand chaque mot de la
        /// requête figure dans le passage, baisse avec la longueur de celui-ci :
        /// 1 / (1 + 0,1 ln n) pour n termes, soit 1 pour un terme et environ 0,8 pour dix. Il
        /// se lit donc comme un rang, ou rapporté au meilleur résultat, pas comme un
        /// pourcentage de ressemblance.
        public let similarity: Float
    }

    /// Pourquoi une recherche ne rend rien, dit à l'utilisateur au lieu d'un conseil
    /// d'indexer qui n'y changerait rien.
    public enum EmptyReason: Sendable, Equatable {
        /// Moins de trois caractères : rien à chercher.
        case queryTooShort
        /// Aucun passage n'est indexé.
        case nothingIndexed
        /// La langue demandée, ou celle de la requête, n'est pas couverte par le système.
        case languageNotSupported(String)
        /// La langue est couverte, mais aucun enregistrement indexé n'est dans cette langue.
        case languageNotIndexed(String)
        /// La requête ne contient que des mots outils (« de la », « ce que »).
        case noMeaningfulWords
        /// Des passages ont été comparés, aucun n'est assez proche.
        case noCloseMatch

        /// Phrase à afficher, dans la langue de l'interface.
        public var message: String {
            switch self {
            case .queryTooShort:
                return NSLocalizedString(
                    "search.semantic.empty.tooShort", bundle: .module,
                    value: "Type at least three characters to search by meaning.", comment: "")
            case .nothingIndexed:
                return NSLocalizedString(
                    "search.semantic.empty.nothingIndexed", bundle: .module,
                    value: "No transcript is indexed for search by meaning yet.", comment: "")
            case .languageNotSupported(let code):
                return String(
                    format: NSLocalizedString(
                        "search.semantic.empty.languageNotSupported", bundle: .module,
                        value: "Search by meaning does not cover %1$@. Covered languages: %2$@.",
                        comment: ""),
                    SemanticIndex.displayName(for: code),
                    SemanticIndex.supportedLanguagesList())
            case .languageNotIndexed(let code):
                return String(
                    format: NSLocalizedString(
                        "search.semantic.empty.languageNotIndexed", bundle: .module,
                        value: "No indexed transcript is in %@.", comment: ""),
                    SemanticIndex.displayName(for: code))
            case .noMeaningfulWords:
                return NSLocalizedString(
                    "search.semantic.empty.noMeaningfulWords", bundle: .module,
                    value: "Describe what you are looking for with a few meaningful words.",
                    comment: "")
            case .noCloseMatch:
                return NSLocalizedString(
                    "search.semantic.empty.noCloseMatch", bundle: .module,
                    value: "No passage is close enough in meaning.", comment: "")
            }
        }
    }

    /// Résultat complet d'une recherche : les passages, et de quoi expliquer un vide ou un
    /// index incomplet.
    public struct Outcome: Sendable {
        public var results: [Result]
        /// Langue de la partition interrogée.
        public var language: String?
        public var emptyReason: EmptyReason?
        /// Enregistrements indexés juste avant la recherche, parce qu'ils étaient nouveaux ou
        /// modifiés.
        public var refreshedRecordings: Int
        /// Enregistrements encore à indexer : trop nombreux pour l'être pendant la recherche.
        public var pendingRecordings: Int

        public init(
            results: [Result] = [], language: String? = nil, emptyReason: EmptyReason? = nil,
            refreshedRecordings: Int = 0, pendingRecordings: Int = 0
        ) {
            self.results = results
            self.language = language
            self.emptyReason = emptyReason
            self.refreshedRecordings = refreshedRecordings
            self.pendingRecordings = pendingRecordings
        }
    }

    /// État de l'index par rapport à la bibliothèque.
    public struct Status: Sendable, Equatable {
        /// Enregistrements terminés dont chaque passage est indexé sur son texte actuel.
        public var upToDateRecordings: Int
        /// Enregistrements à (ré)indexer : nouveaux, retraités, ou dont un passage a été corrigé,
        /// scindé ou fusionné depuis.
        public var staleRecordingIds: [Int64]
        /// Passages à recalculer dans ces enregistrements.
        public var staleSegments: Int
        /// Enregistrements dans une langue que le système ne couvre pas, par code de langue.
        public var unsupportedRecordings: [String: Int]
        /// Enregistrements dont la langue n'a pu être déterminée.
        public var undeterminedRecordings: Int

        public var isUpToDate: Bool { staleRecordingIds.isEmpty }

        public init(
            upToDateRecordings: Int = 0, staleRecordingIds: [Int64] = [], staleSegments: Int = 0,
            unsupportedRecordings: [String: Int] = [:], undeterminedRecordings: Int = 0
        ) {
            self.upToDateRecordings = upToDateRecordings
            self.staleRecordingIds = staleRecordingIds
            self.staleSegments = staleSegments
            self.unsupportedRecordings = unsupportedRecordings
            self.undeterminedRecordings = undeterminedRecordings
        }
    }

    /// Bilan d'un rafraîchissement.
    public struct RefreshReport: Sendable, Equatable {
        /// Enregistrements remis à jour.
        public var indexedRecordings: Int = 0
        /// Passages dont les termes ont été (re)calculés ; les autres ont été gardés.
        public var computedSegments: Int = 0
        /// Enregistrements écartés, avec le code de leur langue (vide quand elle n'a pu être
        /// déterminée).
        public var skipped: [Int64: String] = [:]

        public init() {}
    }

    public let store: LibraryStore

    public init(store: LibraryStore) {
        self.store = store
    }

    // MARK: - Langues

    /// Le moteur ne couvre pas toutes les langues ; on retombe alors sur la recherche mot-clé.
    /// Une langue inconnue (nil) n'est pas exploitable non plus : il n'existe pas de modèle
    /// par défaut sur lequel se rabattre.
    public static func isAvailable(for language: String?) -> Bool {
        SemanticTerms.isSupported(resolvedLanguageCode(for: language))
    }

    /// Langues couvertes parmi celles que l'application transcrit.
    ///
    /// Mesuré sur macOS 27 : anglais, allemand, espagnol, français, italien et portugais, soit
    /// six des vingt-cinq langues de transcription. La liste est calculée et non écrite en
    /// dur : une version de macOS qui en ajoute une l'ouvre sans mise à jour de l'application.
    public static func supportedLanguages(
        among codes: [String] = LanguageDetector.supportedCodes
    ) -> [String] {
        codes.filter { SemanticTerms.isSupported($0) }
    }

    /// Les langues couvertes, nommées dans la langue de l'interface et triées.
    public static func supportedLanguagesList(
        among codes: [String] = LanguageDetector.supportedCodes
    ) -> String {
        let names = supportedLanguages(among: codes).map { displayName(for: $0) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return ListFormatter.localizedString(byJoining: names)
    }

    static func displayName(for code: String) -> String {
        LanguageDetector.displayName(for: baseLanguageCode(for: code) ?? code)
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
    /// script, puis sa forme nue (« pt-BR » donne « pt »). Le script passe avant la forme nue
    /// car il distingue bien deux modèles (« zh-Hans » et « zh-Hant »).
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

    static func detectedLanguage(inTexts texts: [String]) -> String? {
        var sample = ""
        for text in texts {
            sample += text + " "
            if sample.count >= 600 { break }
        }
        return LanguageDetector.detect(in: sample)
    }

    /// Clé du modèle derrière un identifiant de langue. Deux identifiants qui désignent le
    /// même modèle doivent tomber dans le même groupe : « pt » et « pt-BR » sont le même
    /// modèle (`NLEmbedding` ignore la région), « zh-Hans » et « zh-Hant » non.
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

    // MARK: - Indexation

    /// Indexe un enregistrement et rend le nombre de ses passages indexés.
    ///
    /// Seuls les passages nouveaux ou modifiés sont recalculés : un passage dont le texte n'a
    /// pas bougé depuis la dernière indexation garde ses termes. Une langue non couverte ou
    /// indéterminable est signalée par une erreur, plutôt que d'indexer avec le modèle d'une
    /// autre langue.
    @discardableResult
    public func index(recordingId: Int64, progress: (@Sendable (Double) -> Void)? = nil) throws
        -> Int
    {
        try indexRecording(recordingId, progress: progress).indexed
    }

    /// Met l'index à jour : chaque enregistrement terminé qui a des passages nouveaux ou
    /// modifiés est réindexé, les autres ne coûtent rien.
    ///
    /// `recordingIds` restreint le travail, par exemple au fichier qui vient d'être transcrit.
    /// Une tâche annulée s'arrête entre deux enregistrements.
    @discardableResult
    public func refresh(
        recordingIds: [Int64]? = nil, progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> RefreshReport {
        let state = try status()
        var targets = state.staleRecordingIds
        if let recordingIds {
            let wanted = Set(recordingIds)
            targets = targets.filter { wanted.contains($0) }
        }
        var report = RefreshReport()
        for (position, recordingId) in targets.enumerated() {
            if Task.isCancelled { break }
            do {
                let outcome = try indexRecording(recordingId, progress: nil)
                report.indexedRecordings += 1
                report.computedSegments += outcome.computed
            } catch let failure as LanguageFailure {
                report.skipped[recordingId] = failure.code ?? ""
            }
            progress?(Double(position + 1) / Double(max(targets.count, 1)))
        }
        return report
    }

    /// Ce qui reste à indexer, ce qui ne le sera jamais, et ce qui est à jour.
    public func status() throws -> Status {
        let rows = try store.database.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT recording.id AS recordingId, recording.language AS language,
                           COUNT(segment.id) AS total,
                           SUM(CASE WHEN e.segmentId IS NULL OR e.terms IS NULL
                                     OR e.sourceText IS NOT segment.text THEN 1 ELSE 0 END)
                               AS stale,
                           MAX(e.language) AS indexedLanguage
                      FROM recording
                      JOIN segment ON segment.recordingId = recording.id
                      LEFT JOIN segmentEmbedding e ON e.segmentId = segment.id
                     WHERE recording.status = ?
                     GROUP BY recording.id
                     ORDER BY recording.id
                    """,
                arguments: [RecordingStatus.done.rawValue])
        }
        var status = Status()
        var support: [String: Bool] = [:]
        func supported(_ code: String) -> Bool {
            if let known = support[code] { return known }
            let value = SemanticTerms.isSupported(code)
            support[code] = value
            return value
        }
        for row in rows {
            let recordingId: Int64 = row["recordingId"]
            let stale: Int = row["stale"] ?? 0
            var language = Self.resolvedLanguageCode(for: row["language"] as String?)
            if language == nil {
                language = Self.resolvedLanguageCode(for: row["indexedLanguage"] as String?)
            }
            if language == nil, stale > 0 {
                language = try detectLanguage(recordingId: recordingId)
            }
            guard let language else {
                status.undeterminedRecordings += 1
                continue
            }
            guard supported(language) else {
                let base = Self.baseLanguageCode(for: language) ?? language
                status.unsupportedRecordings[base, default: 0] += 1
                continue
            }
            if stale > 0 {
                status.staleRecordingIds.append(recordingId)
                status.staleSegments += stale
            } else {
                status.upToDateRecordings += 1
            }
        }
        return status
    }

    public func indexedRecordingIds() throws -> Set<Int64> {
        try store.database.read { db in
            Set(
                try Int64.fetchAll(
                    db,
                    sql: "SELECT DISTINCT recordingId FROM segmentEmbedding WHERE terms IS NOT NULL"
                ))
        }
    }

    public func isIndexed(recordingId: Int64) throws -> Bool {
        try store.database.read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) FROM segmentEmbedding
                     WHERE recordingId = ? AND terms IS NOT NULL
                    """,
                arguments: [recordingId]) ?? 0 > 0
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

    /// Langue non couverte ou indéterminable, distinguée des autres erreurs pour que le
    /// rafraîchissement d'une bibliothèque la note et passe au suivant.
    struct LanguageFailure: LocalizedError {
        let code: String?
        let message: String
        var errorDescription: String? { message }
    }

    private func detectLanguage(recordingId: Int64) throws -> String? {
        let texts = try store.database.read { db in
            // L'échantillon s'arrête à 600 caractères et chaque segment en apporte au moins
            // un : 600 segments suffisent toujours à le remplir.
            try String.fetchAll(
                db,
                sql: "SELECT text FROM segment WHERE recordingId = ? ORDER BY orderIndex LIMIT 600",
                arguments: [recordingId])
        }
        return Self.detectedLanguage(inTexts: texts)
    }

    private func indexRecording(
        _ recordingId: Int64, progress: (@Sendable (Double) -> Void)?
    ) throws -> (indexed: Int, computed: Int) {
        struct Existing {
            let sourceText: String?
            let language: String?
            let hasTerms: Bool
        }
        let snapshot = try store.database.read { db -> (String?, [(Int64, String)], [Int64: Existing])? in
            guard
                let recording = try Row.fetchOne(
                    db, sql: "SELECT language FROM recording WHERE id = ?",
                    arguments: [recordingId])
            else { return nil }
            let segments = try Row.fetchAll(
                db,
                sql: "SELECT id, text FROM segment WHERE recordingId = ? ORDER BY orderIndex",
                arguments: [recordingId]
            ).map { ($0["id"] as Int64, $0["text"] as String) }
            var existing: [Int64: Existing] = [:]
            for row in try Row.fetchAll(
                db,
                sql: """
                    SELECT segmentId, sourceText, language, terms IS NOT NULL AS hasTerms
                      FROM segmentEmbedding WHERE recordingId = ?
                    """,
                arguments: [recordingId])
            {
                existing[row["segmentId"]] = Existing(
                    sourceText: row["sourceText"], language: row["language"],
                    hasTerms: row["hasTerms"] ?? false)
            }
            return (recording["language"] as String?, segments, existing)
        }
        guard let (storedLanguage, segments, existing) = snapshot else { return (0, 0) }

        // La langue du contenu prime : faute de langue enregistrée, on la devine sur le texte
        // déjà transcrit. Si la détection ne répond pas non plus, on refuse d'indexer plutôt
        // que de retomber sur la langue de l'interface.
        guard
            let contentLanguage = Self.resolvedLanguageCode(for: storedLanguage)
                ?? Self.detectedLanguage(inTexts: segments.map(\.1))
        else {
            throw LanguageFailure(
                code: nil,
                message: NSLocalizedString(
                    "search.semanticLanguageUndetermined", bundle: .module,
                    value: "The language of this recording could not be determined.", comment: ""))
        }
        guard let identifier = SemanticTerms.resolvedIdentifier(for: contentLanguage),
            let embedding = SemanticTerms.embedding(for: identifier)
        else {
            let base = Self.baseLanguageCode(for: contentLanguage) ?? contentLanguage
            throw LanguageFailure(
                code: base,
                message: String(
                    format: NSLocalizedString(
                        "search.semanticLanguageUnsupportedFor", bundle: .module,
                        value: "Semantic search does not support %@.", comment: ""),
                    LanguageDetector.displayName(for: base)))
        }

        let language = NLLanguage(rawValue: identifier)
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        var computed: [(segmentId: Int64, terms: String, text: String)] = []
        let total = max(1, segments.count)
        for (position, (segmentId, text)) in segments.enumerated() {
            if let row = existing[segmentId], row.hasTerms, row.sourceText == text,
                row.language == identifier
            {
                continue
            }
            let terms = SemanticTerms.terms(
                in: text, language: language, embedding: embedding, tagger: tagger)
            computed.append((segmentId, SemanticTerms.joined(terms), text))
            if position % 25 == 0 { progress?(Double(position) / Double(total)) }
        }

        let prepared = computed
        if !prepared.isEmpty {
            try store.database.write { db in
                for row in prepared {
                    // Le passage peut avoir été supprimé entre la lecture et l'écriture (une
                    // fusion faite pendant l'indexation) : la ligne n'est écrite que s'il
                    // existe encore, faute de quoi la clé étrangère ferait échouer le lot.
                    // Le vecteur de phrase n'est plus calculé ; la colonne, obligatoire depuis
                    // sa création, reçoit un bloc vide.
                    try db.execute(
                        sql: """
                            INSERT OR REPLACE INTO segmentEmbedding
                                (segmentId, recordingId, vector, terms, sourceText, language)
                            SELECT ?, ?, X'', ?, ?, ?
                             WHERE EXISTS (SELECT 1 FROM segment WHERE id = ?)
                            """,
                        arguments: [
                            row.segmentId, recordingId, row.terms, row.text, identifier,
                            row.segmentId,
                        ])
                }
            }
        }
        progress?(1)
        let indexed = try store.database.read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) FROM segmentEmbedding
                     WHERE recordingId = ? AND terms IS NOT NULL
                    """,
                arguments: [recordingId]) ?? 0
        }
        return (indexed, prepared.count)
    }

    // MARK: - Recherche

    /// Seuil relatif : un passage doit atteindre cette fraction du meilleur score.
    ///
    /// Calibré sur les deux corpus de mesure : à 0,6, « élevage d'insectes producteurs de
    /// miel » garde le passage de l'apiculteur et celui des ruches, « financement des
    /// tramways » ne garde que le bon passage, et les requêtes hors sujet (« recette de la
    /// ratatouille ») ne gardent rien. Un seuil absolu seul ne suffisait pas : les scores d'un
    /// passage pertinent vont de 0,25 à 0,8 selon que la requête reprend ou non ses mots.
    public static let relativeThreshold: Float = 0.6

    /// Score en dessous duquel aucun passage n'est rendu, si bon soit-il relativement aux
    /// autres. Mesuré : les requêtes hors sujet plafonnent à 0,19, les passages pertinents
    /// commencent à 0,25.
    public static let defaultMinimumSimilarity: Float = 0.2

    /// Recherche par le sens, sans toucher à l'index.
    ///
    /// Une recherche ne porte que sur une langue à la fois, choisie dans cet ordre : la langue
    /// demandée par `language` (si l'index ne contient rien dans cette langue, la recherche ne
    /// renvoie rien) ; en langue automatique, la langue dans laquelle la requête est écrite,
    /// pour autant qu'elle soit indexée ; à défaut, la langue la plus représentée dans l'index.
    ///
    /// Les filtres de l'écran de recherche sont appliqués en SQL, avant le tri et la limite :
    /// les écarter après coup aurait vidé la liste dès que les meilleurs scores de la
    /// bibliothèque entière viennent d'un dossier que l'utilisateur avait exclu.
    public func search(
        _ query: String, filters: SearchFilters = .empty, language: String? = nil,
        limit: Int = 40, minimumSimilarity: Float = SemanticIndex.defaultMinimumSimilarity
    ) throws -> [Result] {
        try run(
            query, filters: filters, language: language, limit: limit,
            minimumSimilarity: minimumSimilarity
        ).results
    }

    /// Recherche par le sens à appeler hors du fil principal, qui met d'abord l'index à jour.
    ///
    /// Les enregistrements nouveaux ou modifiés depuis la dernière indexation sont indexés
    /// avant de chercher, tant que leurs passages à recalculer ne dépassent pas
    /// `refreshLimit` (environ 0,5 ms par passage) : un fichier transcrit ou corrigé depuis
    /// ressort ainsi sans qu'il faille penser à réindexer. Au-delà, la recherche porte sur ce
    /// qui est indexé et `pendingRecordings` dit ce qui reste.
    public func searchOutcome(
        _ query: String, filters: SearchFilters = .empty, language: String? = nil,
        limit: Int = 40, refreshLimit: Int = 4000
    ) async throws -> Outcome {
        var refreshed = 0
        var pending = 0
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 3, refreshLimit > 0 {
            let state = try status()
            if state.staleSegments <= refreshLimit {
                refreshed = try refresh(recordingIds: state.staleRecordingIds).indexedRecordings
            } else {
                pending = state.staleRecordingIds.count
            }
        }
        try Task.checkCancellation()
        var outcome = try run(
            query, filters: filters, language: language, limit: limit,
            minimumSimilarity: Self.defaultMinimumSimilarity)
        outcome.refreshedRecordings = refreshed
        outcome.pendingRecordings = pending
        return outcome
    }

    /// Partitions indexées : identifiants de langue présents, groupés par modèle, avec le
    /// nombre d'enregistrements de chacune.
    private func partitions() throws -> [String: (identifiers: [String], recordings: Int)] {
        let rows = try store.database.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT language, COUNT(DISTINCT recordingId) AS recordings
                      FROM segmentEmbedding
                     WHERE terms IS NOT NULL AND language IS NOT NULL
                     GROUP BY language
                    """)
        }
        var result: [String: (identifiers: [String], recordings: Int)] = [:]
        for row in rows {
            let identifier: String = row["language"]
            let key = Self.modelKey(for: identifier)
            var entry = result[key] ?? ([], 0)
            entry.identifiers.append(identifier)
            entry.recordings += row["recordings"] as Int
            result[key] = entry
        }
        return result
    }

    /// Partition la plus fournie. À égalité, la clé la plus petite : le repli est alors le
    /// même d'une recherche à l'autre.
    static func dominantKey(in recordings: [String: Int]) -> String? {
        recordings.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key
    }

    /// Langue de la requête, cherchée parmi les seules partitions présentes dans l'index.
    /// Sur quelques mots, `NLLanguageRecognizer` propose volontiers une langue voisine qui
    /// n'est pas indexée : on lit donc ses hypothèses plutôt que sa seule réponse dominante.
    static func queryKey(for query: String, among keys: Set<String>) -> String? {
        let minimumProbability = 0.3
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(query)
        var best: (key: String, probability: Double)?
        for (language, probability) in recognizer.languageHypotheses(withMaximum: 6) {
            let key = modelKey(for: language.rawValue)
            guard keys.contains(key) else { continue }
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

    /// Langue dans laquelle la requête est écrite sans doute possible, indexée ou non. Sert à
    /// expliquer une recherche vide : une requête néerlandaise sur un index français ne peut
    /// rien trouver, et le dire vaut mieux qu'un « aucun résultat ».
    static func confidentQueryLanguage(_ query: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(query)
        guard let language = recognizer.dominantLanguage,
            (recognizer.languageHypotheses(withMaximum: 1)[language] ?? 0) >= 0.9
        else { return nil }
        return language.rawValue
    }

    private func run(
        _ query: String, filters: SearchFilters, language: String?, limit: Int,
        minimumSimilarity: Float
    ) throws -> Outcome {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return Outcome(emptyReason: .queryTooShort) }

        let partitions = try partitions()
        let requested = Self.resolvedLanguageCode(for: language)
        if let requested {
            let key = Self.modelKey(for: requested)
            guard partitions[key] != nil else {
                let reason: EmptyReason =
                    SemanticTerms.isSupported(requested)
                    ? .languageNotIndexed(requested) : .languageNotSupported(requested)
                return Outcome(language: requested, emptyReason: reason)
            }
        }
        guard !partitions.isEmpty else { return Outcome(emptyReason: .nothingIndexed) }

        let keys = Set(partitions.keys)
        let searchedKey: String
        if let requested {
            searchedKey = Self.modelKey(for: requested)
        } else if let key = Self.queryKey(for: trimmed, among: keys) {
            searchedKey = key
        } else if let key = Self.dominantKey(in: partitions.mapValues(\.recordings)) {
            searchedKey = key
        } else {
            return Outcome(emptyReason: .nothingIndexed)
        }
        guard let identifiers = partitions[searchedKey]?.identifiers,
            let identifier = identifiers.min(),
            let embedding = SemanticTerms.embedding(for: identifier)
        else { return Outcome(emptyReason: .nothingIndexed) }

        // Une requête écrite sans ambiguïté dans une langue absente de l'index est cherchée
        // quand même dans la partition dominante, mais un résultat vide est alors expliqué
        // par la langue et non par l'absence de passage proche.
        var languageReason: EmptyReason?
        if requested == nil, let written = Self.confidentQueryLanguage(trimmed),
            !keys.contains(Self.modelKey(for: written))
        {
            languageReason =
                SemanticTerms.isSupported(written)
                ? .languageNotIndexed(written) : .languageNotSupported(written)
        }

        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        let queryTerms = SemanticTerms.terms(
            in: trimmed, language: NLLanguage(rawValue: identifier), embedding: embedding,
            tagger: tagger)
        guard !queryTerms.isEmpty else {
            return Outcome(
                language: identifier, emptyReason: languageReason ?? .noMeaningfulWords)
        }

        let ranked = try rank(
            queryTerms: queryTerms, identifiers: identifiers, embedding: embedding,
            filters: filters, limit: limit, minimumSimilarity: minimumSimilarity)
        guard !ranked.isEmpty else {
            return Outcome(language: identifier, emptyReason: languageReason ?? .noCloseMatch)
        }
        return Outcome(results: try details(for: ranked), language: identifier)
    }

    /// Classe les passages d'une partition, filtres appliqués, et garde ceux qui passent les
    /// deux seuils.
    ///
    /// Seuls l'identifiant et les termes de chaque passage sont lus : le texte, le titre et le
    /// locuteur ne le sont que pour les passages retenus. Relire tout le texte et décoder un
    /// vecteur de 640 nombres par passage coûtait 0,42 s et 237 Mo par recherche à 200 heures
    /// de bibliothèque.
    private func rank(
        queryTerms: [String], identifiers: [String], embedding: NLEmbedding,
        filters: SearchFilters, limit: Int, minimumSimilarity: Float
    ) throws -> [(segmentId: Int64, score: Float)] {
        // Clauses et arguments sont figés avant la lecture : le tuple de `sqlRestriction`
        // n'est pas Sendable, la fermeture de lecture ne doit capturer que des valeurs.
        let restriction = filters.sqlRestriction()
        var clauses = restriction.clauses
        clauses.append("e.terms IS NOT NULL")
        // Un passage corrigé depuis son indexation n'est pas comparé sur un texte qu'il n'a
        // plus : il sera réindexé, d'ici là il ne ressort pas.
        clauses.append("e.sourceText IS segment.text")
        clauses.append("e.language IN (\(identifiers.map { _ in "?" }.joined(separator: ",")))")
        var arguments = restriction.arguments
        arguments.append(contentsOf: identifiers.map { $0 as any DatabaseValueConvertible })
        let statementArguments = StatementArguments(arguments) ?? StatementArguments()
        let whereClause = "WHERE " + clauses.joined(separator: " AND ")
        // Les jointures ne sont posées que si un filtre les demande : lire 62 779 lignes
        // jointes à l'enregistrement et au locuteur, en matérialisant chaque ligne, coûtait
        // à lui seul plus que tout le reste de la recherche.
        var joins = "JOIN segment ON segment.id = e.segmentId"
        if restriction.clauses.contains(where: { $0.contains("recording.") }) {
            joins += " JOIN recording ON recording.id = segment.recordingId"
        }
        if restriction.clauses.contains(where: { $0.contains("speaker.") }) {
            joins += " LEFT JOIN speaker ON speaker.id = segment.speakerId"
        }
        let sql = "SELECT e.segmentId, e.terms FROM segmentEmbedding e \(joins) \(whereClause)"

        // Les termes sont lus sur les octets que rend SQLite, sans créer de chaîne par passage.
        let (vocabulary, passages) = try store.database.read { db in
            var vocabulary = TermVocabulary()
            var passages: [(segmentId: Int64, termIds: [Int32])] = []
            let cursor = try Row.fetchCursor(db, sql: sql, arguments: statementArguments)
            while let row = try cursor.next() {
                let segmentId: Int64 = row[0]
                let ids = try row.withUnsafeData(atIndex: 1) { data in
                    data.map { vocabulary.ids(utf8: $0) } ?? []
                }
                passages.append((segmentId, ids))
            }
            return (vocabulary, passages)
        }
        guard !passages.isEmpty else { return [] }

        let scorer = SoftTermScorer(
            queryTerms: queryTerms, vocabulary: vocabulary.terms,
            documentFrequency: vocabulary.documentFrequency, documentCount: passages.count,
            embedding: embedding)

        var scored: [(segmentId: Int64, score: Float)] = []
        scored.reserveCapacity(passages.count)
        for passage in passages {
            let score = Float(scorer.score(passage.termIds))
            if score > 0 { scored.append((passage.segmentId, score)) }
        }
        guard let best = scored.map(\.score).max() else { return [] }
        let threshold = max(minimumSimilarity, best * Self.relativeThreshold)
        return Array(
            scored.filter { $0.score >= threshold }
                .sorted { $0.score == $1.score ? $0.segmentId < $1.segmentId : $0.score > $1.score }
                .prefix(limit))
    }

    /// Texte, titre et locuteur des seuls passages retenus, dans l'ordre du classement.
    private func details(for ranked: [(segmentId: Int64, score: Float)]) throws -> [Result] {
        let ids = ranked.map(\.segmentId)
        let rows = try store.database.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT segment.id AS segmentId, segment.start AS start, segment.text AS text,
                           segment.recordingId AS recordingId, recording.title AS recordingTitle,
                           speaker.displayName AS speakerName, speaker.isNamed AS speakerIsNamed,
                           speaker.colorIndex AS speakerColorIndex
                      FROM segment
                      JOIN recording ON recording.id = segment.recordingId
                      LEFT JOIN speaker ON speaker.id = segment.speakerId
                     WHERE segment.id IN (\(ids.map { _ in "?" }.joined(separator: ",")))
                    """,
                arguments: StatementArguments(ids))
        }
        var byId: [Int64: Row] = [:]
        for row in rows { byId[row["segmentId"]] = row }
        return ranked.compactMap { entry in
            guard let row = byId[entry.segmentId] else { return nil }
            return Result(
                segmentId: entry.segmentId, recordingId: row["recordingId"],
                recordingTitle: row["recordingTitle"],
                speakerName: (row["speakerName"] as String?).map {
                    SpeakerNaming.resolve(
                        displayName: $0, isNamed: row["speakerIsNamed"] ?? false,
                        colorIndex: row["speakerColorIndex"] ?? 0)
                },
                start: row["start"], text: row["text"], similarity: entry.score)
        }
    }
}
