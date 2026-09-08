import Foundation
import GRDB

/// Bibliothèque de voix : les empreintes vocales stockées localement permettent de
/// reconnaître automatiquement une personne déjà nommée dans un nouveau fichier (VOX-02).
/// Rien ne quitte la machine ; tout est effaçable d'un geste (VOX-07).
public struct VoiceLibrary: Sendable {

    /// Personne enrichie de ses statistiques d'apparition (VOX-03).
    public struct PersonSummary: Sendable, Hashable, Identifiable {
        public var id: Int64 { person.id ?? 0 }
        public let person: Person
        public let embeddingCount: Int
        public let recordingCount: Int
        public let totalSpeakingTime: Double
    }

    public let store: LibraryStore
    /// Similarité cosinus minimale pour rattacher un locuteur à une personne connue.
    public var similarityThreshold: Float
    /// Écart minimal entre les deux meilleures personnes pour trancher tout seul.
    public var ambiguityMargin: Float

    public init(
        store: LibraryStore, similarityThreshold: Float = 0.6, ambiguityMargin: Float = 0.05
    ) {
        self.store = store
        self.similarityThreshold = similarityThreshold
        self.ambiguityMargin = ambiguityMargin
    }

    // MARK: - Personnes

    public func allPeople() throws -> [PersonSummary] {
        try store.database.read { db in
            let people = try Person.order(Column("name")).fetchAll(db)
            return try people.map { person in
                let personId = person.id ?? 0
                let embeddings = try VoiceEmbedding
                    .filter(Column("personId") == personId).fetchCount(db)
                let speakers = try Speaker.filter(Column("personId") == personId).fetchAll(db)
                let recordings = Set(speakers.map(\.recordingId)).count
                let time = speakers.reduce(0) { $0 + $1.speakingTime }
                return PersonSummary(
                    person: person, embeddingCount: embeddings, recordingCount: recordings,
                    totalSpeakingTime: time)
            }
        }
    }

    @discardableResult
    public func createPerson(name: String, notes: String? = nil) throws -> Person {
        try store.database.write { db in
            var person = Person(name: name, notes: notes)
            try person.insert(db)
            return person
        }
    }

    public func updatePerson(_ person: Person) throws {
        try store.database.write { db in try person.update(db) }
    }

    /// VOX-05 · Fusion de deux fiches.
    public func mergePeople(_ sourceIds: [Int64], into targetId: Int64) throws {
        let sources = sourceIds.filter { $0 != targetId }
        guard !sources.isEmpty else { return }
        try store.database.write { db in
            let placeholders = sources.map { _ in "?" }.joined(separator: ",")
            try db.execute(
                sql: "UPDATE voiceEmbedding SET personId = ? WHERE personId IN (\(placeholders))",
                arguments: StatementArguments([targetId] + sources))
            try db.execute(
                sql: "UPDATE speaker SET personId = ? WHERE personId IN (\(placeholders))",
                arguments: StatementArguments([targetId] + sources))
            try Person.filter(sources.contains(Column("id"))).deleteAll(db)
        }
    }

    public func deletePerson(_ personId: Int64) throws {
        try store.database.write { db in _ = try Person.deleteOne(db, key: personId) }
    }

    /// VOX-07 · Purge complète de la bibliothèque de voix, en une action.
    public func purgeAll() throws {
        try store.database.write { db in
            try VoiceEmbedding.deleteAll(db)
            try db.execute(sql: "UPDATE speaker SET personId = NULL")
            try Person.deleteAll(db)
        }
    }

    // MARK: - Enrôlement

    /// VOX-04 · Déclare qu'un locuteur détecté est une personne donnée, et mémorise sa voix.
    public func enroll(speakerId: Int64, personId: Int64) throws {
        try store.database.write { db in
            guard var speaker = try Speaker.fetchOne(db, key: speakerId),
                let person = try Person.fetchOne(db, key: personId)
            else {
                throw TranscriberError.notFound(
                    NSLocalizedString(
                        "error.subject.speakerOrPerson", bundle: .module,
                        value: "speaker or person", comment: ""))
            }

            speaker.personId = personId
            speaker.displayName = person.name
            speaker.isNamed = true
            try speaker.update(db)

            if let vector = speaker.embedding, !vector.isEmpty {
                var embedding = VoiceEmbedding(
                    personId: personId, vector: vector,
                    sourceRecordingId: speaker.recordingId, duration: Double(speaker.speakingTime))
                try embedding.insert(db)
            }
        }
    }

    /// Détache un locuteur de la personne à laquelle il avait été rattaché.
    public func detach(speakerId: Int64) throws {
        try store.database.write { db in
            guard var speaker = try Speaker.fetchOne(db, key: speakerId) else { return }
            speaker.personId = nil
            speaker.isNamed = false
            speaker.displayName = SpeakerNaming.defaultName(forColorIndex: speaker.colorIndex)
            try speaker.update(db)
        }
    }

    /// Crée la personne si besoin, puis enrôle le locuteur.
    @discardableResult
    public func enroll(speakerId: Int64, personName: String) throws -> Person {
        let existing = try store.database.read { db in
            try Person.filter(Column("name") == personName).fetchOne(db)
        }
        let person = try existing ?? createPerson(name: personName)
        if let personId = person.id { try enroll(speakerId: speakerId, personId: personId) }
        return person
    }

    // MARK: - Appariement

    public struct Match: Sendable, Hashable {
        public let personId: Int64
        public let personName: String
        public let similarity: Float
        /// Score de la personne arrivée juste derrière, quand il y en a une.
        public let runnerUpSimilarity: Float?

        public init(
            personId: Int64, personName: String, similarity: Float,
            runnerUpSimilarity: Float? = nil
        ) {
            self.personId = personId
            self.personName = personName
            self.similarity = similarity
            self.runnerUpSimilarity = runnerUpSimilarity
        }
    }

    /// Une personne connue et sa ressemblance avec une empreinte donnée.
    public struct Candidate: Sendable, Hashable, Identifiable {
        public var id: Int64 { personId }
        public let personId: Int64
        public let personName: String
        public let similarity: Float

        public init(personId: Int64, personName: String, similarity: Float) {
            self.personId = personId
            self.personName = personName
            self.similarity = similarity
        }
    }

    /// Toutes les personnes connues, classées par ressemblance décroissante.
    ///
    /// Une personne peut porter plusieurs empreintes (plusieurs fichiers, plusieurs micros) :
    /// c'est sa meilleure qui la représente, sinon quelqu'un d'enrôlé dix fois passerait
    /// devant quelqu'un d'enrôlé une seule.
    public func candidates(for embedding: [Float]) throws -> [Candidate] {
        guard !embedding.isEmpty else { return [] }
        return try store.database.read { db in
            var bestByPerson: [Int64: Float] = [:]
            for row in try VoiceEmbedding.fetchAll(db) {
                let score = VectorCodec.cosineSimilarity(embedding, row.floats)
                if score > (bestByPerson[row.personId] ?? -1) { bestByPerson[row.personId] = score }
            }
            var result: [Candidate] = []
            for (personId, score) in bestByPerson {
                guard let person = try Person.fetchOne(db, key: personId) else { continue }
                result.append(
                    Candidate(personId: personId, personName: person.name, similarity: score))
            }
            return result.sorted { $0.similarity > $1.similarity }
        }
    }

    /// Cherche la personne connue la plus proche d'une empreinte.
    ///
    /// Deux voix proches ne sont pas départagées en silence : quand la deuxième personne
    /// suit la première de moins que `ambiguityMargin`, aucun nom n'est attribué. Se tromper
    /// de personne coûte plus cher que ne rien proposer, parce que l'erreur est écrite dans
    /// la transcription et se recopie ensuite dans les exports.
    public func bestMatch(for embedding: [Float]) throws -> Match? {
        let ranked = try candidates(for: embedding)
        guard let best = ranked.first, best.similarity >= similarityThreshold else { return nil }
        let runnerUp = ranked.dropFirst().first?.similarity
        if let runnerUp, best.similarity - runnerUp < ambiguityMargin { return nil }
        return Match(
            personId: best.personId, personName: best.personName, similarity: best.similarity,
            runnerUpSimilarity: runnerUp)
    }

    /// VOX-02 · Nomme automatiquement les locuteurs d'un fichier reconnus dans la bibliothèque.
    @discardableResult
    public func identifySpeakers(recordingId: Int64) throws -> [Int64: Match] {
        let speakers = try store.database.read { db in
            try Speaker.filter(Column("recordingId") == recordingId).fetchAll(db)
        }
        var matches: [Int64: Match] = [:]
        var claimed: Set<Int64> = []
        // Un même individu ne peut pas être attribué à deux locuteurs du même fichier :
        // on traite d'abord ceux qui parlent le plus, qui portent l'empreinte la plus fiable.
        for speaker in speakers.sorted(by: { $0.speakingTime > $1.speakingTime }) {
            guard let speakerId = speaker.id, let vector = speaker.embeddingVector else { continue }
            guard let match = try bestMatch(for: vector), !claimed.contains(match.personId) else {
                continue
            }
            claimed.insert(match.personId)
            matches[speakerId] = match
            try store.database.write { db in
                if var value = try Speaker.fetchOne(db, key: speakerId) {
                    value.personId = match.personId
                    value.displayName = match.personName
                    value.isNamed = true
                    try value.update(db)
                }
            }
        }
        return matches
    }

    /// VOX-06 · Effet d'un seuil donné : ce que l'appariement produirait sans rien changer.
    public struct ThresholdPreview: Sendable, Hashable {
        public struct Candidate: Sendable, Hashable, Identifiable {
            public var id: Int64 { speakerId }
            public let speakerId: Int64
            public let speakerName: String
            public let personName: String
            public let similarity: Float
            /// Vrai si ce rattachement se ferait au seuil examiné.
            public let wouldMatch: Bool
        }

        public let threshold: Float
        public let candidates: [Candidate]

        public var matchCount: Int { candidates.filter(\.wouldMatch).count }
        /// Rattachements les plus proches du seuil : ce sont eux qui basculeront d'abord.
        public var borderline: [Candidate] {
            candidates.filter { abs($0.similarity - threshold) < 0.08 }
        }
    }

    /// Simule l'appariement d'un enregistrement à un seuil donné, sans rien écrire.
    public func preview(recordingId: Int64, threshold: Float) throws -> ThresholdPreview {
        let speakers = try store.database.read { db in
            try Speaker.filter(Column("recordingId") == recordingId).fetchAll(db)
        }
        let rows = try store.database.read { db in try VoiceEmbedding.fetchAll(db) }
        let people = try store.database.read { db in
            try Person.fetchAll(db).reduce(into: [Int64: String]()) { result, person in
                if let id = person.id { result[id] = person.name }
            }
        }

        var candidates: [ThresholdPreview.Candidate] = []
        for speaker in speakers {
            guard let speakerId = speaker.id, let vector = speaker.embeddingVector else { continue }
            // Meilleure similarité par personne, comme `candidates(for:)` : quelqu'un
            // d'enrôlé dix fois ne doit pas occuper les dix premières places.
            var bestByPerson: [Int64: Float] = [:]
            for row in rows {
                let score = VectorCodec.cosineSimilarity(vector, row.floats)
                if score > (bestByPerson[row.personId] ?? -1) { bestByPerson[row.personId] = score }
            }
            let ranked = bestByPerson.sorted { $0.value > $1.value }
            guard let best = ranked.first, let name = people[best.key] else { continue }
            // L'aperçu doit montrer ce que l'appariement ferait vraiment : sans la marge
            // d'ambiguïté, il annoncerait un rattachement là où le traitement laisse le
            // locuteur sans nom, et le réglage paraîtrait sans effet.
            let runnerUp = ranked.dropFirst().first?.value
            let ambiguous = runnerUp.map { best.value - $0 < ambiguityMargin } ?? false
            candidates.append(
                ThresholdPreview.Candidate(
                    speakerId: speakerId, speakerName: speaker.resolvedName, personName: name,
                    similarity: best.value, wouldMatch: best.value >= threshold && !ambiguous))
        }
        return ThresholdPreview(
            threshold: threshold, candidates: candidates.sorted { $0.similarity > $1.similarity })
    }

    /// Toutes les interventions d'une personne, tous fichiers confondus (ORG-07).
    public func appearances(personId: Int64) throws -> [SearchHit] {
        try store.database.read { db in
            let sql = """
                SELECT segment.id AS segmentId, segment.recordingId AS recordingId,
                       recording.title AS recordingTitle, speaker.displayName AS speakerName,
                       speaker.isNamed AS speakerIsNamed, speaker.colorIndex AS speakerColorIndex,
                       segment.start AS start, segment.text AS snippet
                  FROM segment
                  JOIN speaker ON speaker.id = segment.speakerId
                  JOIN recording ON recording.id = segment.recordingId
                 WHERE speaker.personId = ?
                 ORDER BY recording.importedAt DESC, segment.start
                 LIMIT 1000
                """
            return try Row.fetchAll(db, sql: sql, arguments: [personId]).map { row in
                SearchHit(
                    segmentId: row["segmentId"], recordingId: row["recordingId"],
                    recordingTitle: row["recordingTitle"],
                    speakerName: SpeakerNaming.resolve(
                        displayName: row["speakerName"] ?? "", isNamed: row["speakerIsNamed"] ?? false,
                        colorIndex: row["speakerColorIndex"] ?? 0),
                    start: row["start"], snippet: row["snippet"])
            }
        }
    }
}
