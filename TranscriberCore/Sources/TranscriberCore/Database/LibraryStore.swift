import Foundation
import GRDB

/// Document complet chargé pour l'éditeur : l'enregistrement, ses locuteurs, ses segments
/// et les mots horodatés.
public struct TranscriptDocument: Sendable, Hashable {
    public var recording: Recording
    public var speakers: [Speaker]
    public var segments: [Segment]
    /// Mots indexés par identifiant de segment.
    public var words: [Int64: [Word]]
    /// Résumé persisté, quand il en existe un : il voyage avec le document pour que les
    /// exports le portent comme ils portent déjà les notes.
    public var summary: String?

    public init(
        recording: Recording, speakers: [Speaker] = [], segments: [Segment] = [],
        words: [Int64: [Word]] = [:], summary: String? = nil
    ) {
        self.recording = recording
        self.speakers = speakers
        self.segments = segments
        self.words = words
        self.summary = summary
    }

    public func speaker(id: Int64?) -> Speaker? {
        guard let id else { return nil }
        return speakers.first { $0.id == id }
    }

    public var duration: Double {
        max(recording.duration, segments.last?.end ?? 0)
    }
}

/// Résultat de recherche plein texte (ORG-04).
public struct SearchHit: Sendable, Hashable, Identifiable {
    public var id: Int64 { segmentId }
    public let segmentId: Int64
    public let recordingId: Int64
    public let recordingTitle: String
    public let speakerName: String?
    public let start: Double
    public let snippet: String

    public init(
        segmentId: Int64, recordingId: Int64, recordingTitle: String, speakerName: String?,
        start: Double, snippet: String
    ) {
        self.segmentId = segmentId
        self.recordingId = recordingId
        self.recordingTitle = recordingTitle
        self.speakerName = speakerName
        self.start = start
        self.snippet = snippet
    }
}

/// Enregistrement trouvé par son titre ou ses notes, sans instant associé.
///
/// Distinct d'un `SearchHit` : une note ne se situe nulle part dans l'audio, cliquer dessus
/// ouvre le fichier sans déplacer la lecture.
public struct NoteHit: Sendable, Hashable, Identifiable {
    public var id: Int64 { recordingId }
    public let recordingId: Int64
    public let recordingTitle: String
    public let snippet: String

    public init(recordingId: Int64, recordingTitle: String, snippet: String) {
        self.recordingId = recordingId
        self.recordingTitle = recordingTitle
        self.snippet = snippet
    }
}

/// Statistiques de parole par locuteur (DIA-11).
public struct SpeakerStatistics: Sendable, Hashable, Identifiable {
    public var id: Int64 { speakerId }
    public let speakerId: Int64
    public let name: String
    public let colorIndex: Int
    public let speakingTime: Double
    public let turnCount: Int
    public let wordCount: Int

    /// Mots par minute.
    public var wordsPerMinute: Double {
        speakingTime > 0 ? Double(wordCount) / (speakingTime / 60) : 0
    }
}

/// Façade de persistance : toutes les lectures et écritures de l'application passent ici.
public final class LibraryStore: Sendable {

    public let database: AppDatabase

    public init(database: AppDatabase) {
        self.database = database
    }

    // MARK: - Enregistrements

    @discardableResult
    public func insert(_ recording: Recording) throws -> Recording {
        try database.write { db in
            var value = recording
            try value.insert(db)
            return value
        }
    }

    public func update(_ recording: Recording) throws {
        try database.write { db in try recording.update(db) }
    }

    /// Écrit les seules colonnes produites par le traitement, sans toucher au reste de la ligne.
    ///
    /// Le pipeline garde une copie de l'enregistrement pendant tout le traitement, alors que
    /// l'utilisateur continue d'écrire sur la même ligne : titre, dossier, mode de canaux,
    /// suppression de l'audio. Réécrire la ligne entière depuis cette copie effacerait ses
    /// modifications sans le moindre avertissement. La relecture a lieu dans la transaction
    /// d'écriture, sinon une modification pourrait encore se glisser entre les deux.
    ///
    /// Les doubles optionnels ne sont pas une coquetterie : ils distinguent « ne pas toucher
    /// à cette colonne » de « y écrire nil ».
    public func updateProcessingState(
        recordingId: Int64,
        status: RecordingStatus? = nil,
        stage: ProcessingStage? = nil,
        language: String?? = nil,
        asrModel: String?? = nil,
        diarizationModel: String?? = nil,
        duration: Double? = nil,
        normalizedAudioPath: String?? = nil,
        errorMessage: String?? = nil
    ) throws {
        try database.write { db in
            guard var row = try Recording.fetchOne(db, key: recordingId) else { return }
            var columns: [String] = []
            if let status { row.status = status; columns.append("status") }
            if let stage { row.stage = stage; columns.append("stage") }
            if let language { row.language = language; columns.append("language") }
            if let asrModel { row.asrModel = asrModel; columns.append("asrModel") }
            if let diarizationModel {
                row.diarizationModel = diarizationModel
                columns.append("diarizationModel")
            }
            if let duration { row.duration = duration; columns.append("duration") }
            if let normalizedAudioPath {
                row.normalizedAudioPath = normalizedAudioPath
                columns.append("normalizedAudioPath")
            }
            if let errorMessage { row.errorMessage = errorMessage; columns.append("errorMessage") }
            guard !columns.isEmpty else { return }
            try row.update(db, columns: columns)
        }
    }

    public func recording(id: Int64) throws -> Recording? {
        try database.read { db in try Recording.fetchOne(db, key: id) }
    }

    public func recordingByChecksum(_ checksum: String) throws -> Recording? {
        try database.read { db in
            try Recording.filter(Column("checksum") == checksum).fetchOne(db)
        }
    }

    public func allRecordings() throws -> [Recording] {
        try database.read { db in
            try Recording.order(Column("importedAt").desc).fetchAll(db)
        }
    }

    public func deleteRecording(id: Int64, workspace: Workspace) throws {
        let recording = try recording(id: id)
        try database.write { db in _ = try Recording.deleteOne(db, key: id) }
        // Suppression définitive et vérifiable des dérivés (PRI-05).
        let directory = workspace.directory(forRecording: id)
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        // Un fichier capté ou téléchargé par l'application vit dans l'espace de travail et
        // n'a plus aucune référence une fois la ligne supprimée : le laisser contredirait la
        // suppression définitive, et rien ne pourrait plus l'atteindre.
        if let path = recording?.sourcePath {
            try removeCapturedSource(path, in: workspace)
        }
    }

    /// Supprime la source d'un enregistrement, mais seulement si l'application l'a produite
    /// elle-même dans `Recordings/` : un fichier importé appartient à l'utilisateur et n'est
    /// jamais touché (C6).
    ///
    /// - Parameter excluding: enregistrement à ignorer dans le décompte des références. Le
    ///   même fichier peut porter deux lignes quand la détection de doublon est désactivée,
    ///   et le supprimer casserait l'autre enregistrement.
    private func removeCapturedSource(
        _ path: String, in workspace: Workspace, excluding recordingId: Int64? = nil
    ) throws {
        // Le séparateur final évite qu'un dossier voisin (« Recordings-old ») passe pour interne.
        let root = workspace.recordingsDirectory.standardizedFileURL.path + "/"
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard url.path.hasPrefix(root) else { return }
        let stillReferenced = try database.read { db in
            var request = Recording.filter(Column("sourcePath") == path)
            if let recordingId { request = request.filter(Column("id") != recordingId) }
            return try request.fetchCount(db) > 0
        }
        guard !stillReferenced else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Observation continue de la bibliothèque, pour rafraîchir l'interface pendant les traitements.
    public func observeRecordings() -> AsyncValueObservation<[Recording]> {
        ValueObservation
            .tracking { db in try Recording.order(Column("importedAt").desc).fetchAll(db) }
            .values(in: database.writer)
    }

    // MARK: - Document

    public func loadDocument(recordingId: Int64) throws -> TranscriptDocument? {
        try database.read { db in
            guard let recording = try Recording.fetchOne(db, key: recordingId) else { return nil }
            let speakers = try Speaker
                .filter(Column("recordingId") == recordingId)
                .order(Column("colorIndex"))
                .fetchAll(db)
            let segments = try Segment
                .filter(Column("recordingId") == recordingId)
                .order(Column("orderIndex"))
                .fetchAll(db)
            let segmentIds = segments.compactMap(\.id)
            let words = try Word
                .filter(segmentIds.contains(Column("segmentId")))
                .order(Column("segmentId"), Column("orderIndex"))
                .fetchAll(db)
            let grouped = Dictionary(grouping: words, by: \.segmentId)
            let summary = try RecordingSummary.fetchOne(db, key: recordingId)?.text
            return TranscriptDocument(
                recording: recording, speakers: speakers, segments: segments, words: grouped,
                summary: summary)
        }
    }

    public func observeDocument(recordingId: Int64) -> AsyncValueObservation<TranscriptDocument?> {
        ValueObservation
            .tracking { db -> TranscriptDocument? in
                guard let recording = try Recording.fetchOne(db, key: recordingId) else { return nil }
                let speakers = try Speaker
                    .filter(Column("recordingId") == recordingId)
                    .order(Column("colorIndex")).fetchAll(db)
                let segments = try Segment
                    .filter(Column("recordingId") == recordingId)
                    .order(Column("orderIndex")).fetchAll(db)
                let segmentIds = segments.compactMap(\.id)
                let words = try Word
                    .filter(segmentIds.contains(Column("segmentId")))
                    .order(Column("segmentId"), Column("orderIndex")).fetchAll(db)
                // Le résumé voyage avec le document ici comme dans `loadDocument` : sans
                // cela, la première observation reçue après l'ouverture effacerait de
                // l'écran un résumé que la lecture initiale avait affiché.
                let summary = try RecordingSummary.fetchOne(db, key: recordingId)?.text
                return TranscriptDocument(
                    recording: recording, speakers: speakers, segments: segments,
                    words: Dictionary(grouping: words, by: \.segmentId), summary: summary)
            }
            .values(in: database.writer)
    }

    /// Remplace intégralement le contenu transcrit d'un enregistrement, en une transaction.
    public func replaceTranscript(
        recordingId: Int64,
        speakers: [Speaker],
        segments: [(segment: Segment, words: [Word])],
        labelForSegment: [Int: String?]
    ) throws {
        try database.write { db in
            try Segment.filter(Column("recordingId") == recordingId).deleteAll(db)
            try Speaker.filter(Column("recordingId") == recordingId).deleteAll(db)

            var labelToId: [String: Int64] = [:]
            for var speaker in speakers {
                speaker.recordingId = recordingId
                try speaker.insert(db)
                labelToId[speaker.engineLabel] = speaker.id
            }

            for (index, pair) in segments.enumerated() {
                var segment = pair.segment
                segment.recordingId = recordingId
                segment.orderIndex = index
                if let label = labelForSegment[index] ?? nil {
                    segment.speakerId = labelToId[label]
                }
                try segment.insert(db)
                guard let segmentId = segment.id else { continue }
                for (wordIndex, var word) in pair.words.enumerated() {
                    word.segmentId = segmentId
                    word.orderIndex = wordIndex
                    try word.insert(db)
                }
            }
        }
    }

    // MARK: - Résumé persisté

    public func summary(recordingId: Int64) throws -> RecordingSummary? {
        try database.read { db in try RecordingSummary.fetchOne(db, key: recordingId) }
    }

    /// Enregistre ou remplace le résumé d'un enregistrement.
    @discardableResult
    public func saveSummary(recordingId: Int64, text: String, isEdited: Bool = false) throws
        -> RecordingSummary
    {
        let summary = RecordingSummary(
            recordingId: recordingId, text: text, isEdited: isEdited, updatedAt: Date())
        try database.write { db in try summary.save(db) }
        return summary
    }

    public func deleteSummary(recordingId: Int64) throws {
        _ = try database.write { db in try RecordingSummary.deleteOne(db, key: recordingId) }
    }

    // MARK: - Fils de discussion

    /// Fils d'un enregistrement, le plus récemment servi en tête.
    ///
    /// L'ordre suit l'identifiant du dernier message, pas la date du fil. Les dates sont
    /// écrites à la milliseconde : deux fils touchés dans la même milliseconde se départagent
    /// alors par leur identifiant, c'est-à-dire par leur date de création, et le fil qu'on
    /// vient de servir peut se retrouver derrière celui qu'on a délaissé. Les identifiants de
    /// messages, eux, sont strictement croissants : le fil qui porte le dernier message écrit
    /// est bien le dernier servi, quelle que soit la vitesse à laquelle on enchaîne.
    public func conversations(recordingId: Int64) throws -> [Conversation] {
        try database.read { db in
            try Conversation.fetchAll(
                db,
                sql: """
                    SELECT c.* FROM conversation c
                    LEFT JOIN (
                        SELECT conversationId, MAX(id) AS lastMessageId
                        FROM chatMessage GROUP BY conversationId
                    ) m ON m.conversationId = c.id
                    WHERE c.recordingId = ?
                    ORDER BY COALESCE(m.lastMessageId, 0) DESC, c.id DESC
                    """,
                arguments: [recordingId])
        }
    }

    public func conversation(id: Int64) throws -> Conversation? {
        try database.read { db in try Conversation.fetchOne(db, key: id) }
    }

    @discardableResult
    public func createConversation(recordingId: Int64, title: String = "") throws -> Conversation {
        try database.write { db in
            var conversation = Conversation(recordingId: recordingId, title: title)
            try conversation.insert(db)
            return conversation
        }
    }

    public func messages(conversationId: Int64) throws -> [ChatMessage] {
        try database.read { db in
            try ChatMessage
                .filter(Column("conversationId") == conversationId)
                .order(Column("id"))
                .fetchAll(db)
        }
    }

    /// Ajoute un tour de parole et fait remonter son fil.
    ///
    /// La date du fil suit son dernier message : sans cela, l'ordre de la liste figerait celui
    /// de la création, et le fil qu'on vient d'utiliser passerait sous ceux qu'on a délaissés.
    /// Le premier message de l'utilisateur donne aussi son intitulé au fil, qui n'en a pas
    /// encore : demander un titre avant la première question serait demander à quelqu'un de
    /// nommer une conversation qu'il n'a pas eue.
    @discardableResult
    public func appendMessage(conversationId: Int64, role: ChatMessage.Role, text: String) throws
        -> ChatMessage
    {
        try database.write { db in
            var message = ChatMessage(conversationId: conversationId, role: role, text: text)
            try message.insert(db)
            if var conversation = try Conversation.fetchOne(db, key: conversationId) {
                conversation.updatedAt = message.createdAt
                if conversation.title.isEmpty, role == .user {
                    conversation.title = Conversation.title(from: text)
                }
                try conversation.update(db)
            }
            return message
        }
    }

    public func renameConversation(id: Int64, title: String) throws {
        try database.write { db in
            try db.execute(
                sql: "UPDATE conversation SET title = ? WHERE id = ?", arguments: [title, id])
        }
    }

    public func deleteConversation(id: Int64) throws {
        _ = try database.write { db in try Conversation.deleteOne(db, key: id) }
    }

    // MARK: - Notes libres

    /// Écrit les notes sans toucher aux autres colonnes.
    ///
    /// Un `update` de la ligne entière écraserait ce que le traitement écrit au même moment
    /// (état, étape, modèle), et ce que l'utilisateur a changé ailleurs : les notes se
    /// saisissent pendant que le fichier est en cours de transcription.
    public func updateNotes(recordingId: Int64, notes: String?) throws {
        try database.write { db in
            try db.execute(
                sql: "UPDATE recording SET notes = ? WHERE id = ?",
                arguments: [notes?.isEmpty == true ? nil : notes, recordingId])
        }
    }

    /// Mémorise le fichier écrit par l'export automatique.
    public func updateExportedNotePath(recordingId: Int64, path: String?) throws {
        try database.write { db in
            try db.execute(
                sql: "UPDATE recording SET exportedNotePath = ? WHERE id = ?",
                arguments: [path, recordingId])
        }
    }

    // MARK: - Recherche plein texte

    /// Enregistrements dont les notes contiennent la requête.
    ///
    /// L'index porte aussi le titre, ce qui améliore le classement, mais un enregistrement
    /// trouvé par son seul titre n'est pas rendu : il est déjà visible dans la bibliothèque,
    /// et l'afficher ici ferait doublon.
    public func searchNotes(_ query: String, limit: Int = 50) throws -> [NoteHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, let pattern = try? FTS5Pattern(matchingAllPrefixesIn: trimmed)
        else { return [] }

        return try database.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT recording.id AS recordingId,
                           recording.title AS recordingTitle,
                           snippet(recording_ft, 1, '⟦', '⟧', '…', 12) AS snippet,
                           recording.notes AS notes
                    FROM recording_ft
                    JOIN recording ON recording.rowid = recording_ft.rowid
                    WHERE recording_ft MATCH ? AND recording.notes IS NOT NULL
                          AND recording.notes != ''
                    ORDER BY bm25(recording_ft) LIMIT ?
                    """,
                arguments: [pattern, limit])
            return rows.compactMap { row in
                // Un enregistrement trouvé par son seul titre est déjà visible dans la
                // bibliothèque : seules les notes justifient une entrée à part.
                guard let notes = row["notes"] as String?, !notes.isEmpty else { return nil }
                return NoteHit(
                    recordingId: row["recordingId"], recordingTitle: row["recordingTitle"],
                    snippet: row["snippet"])
            }
        }
    }

    public func search(_ query: String, limit: Int = 200, recordingId: Int64? = nil) throws
        -> [SearchHit]
    {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        guard let pattern = try? FTS5Pattern(matchingAllPrefixesIn: trimmed) else { return [] }

        return try database.read { db in
            var sql = """
                SELECT segment.id AS segmentId,
                       segment.recordingId AS recordingId,
                       recording.title AS recordingTitle,
                       speaker.displayName AS speakerName,
                       speaker.isNamed AS speakerIsNamed,
                       speaker.colorIndex AS speakerColorIndex,
                       segment.start AS start,
                       snippet(segment_ft, 0, '⟦', '⟧', '…', 12) AS snippet
                FROM segment_ft
                JOIN segment ON segment.rowid = segment_ft.rowid
                JOIN recording ON recording.id = segment.recordingId
                LEFT JOIN speaker ON speaker.id = segment.speakerId
                WHERE segment_ft MATCH ?
                """
            var arguments: [any DatabaseValueConvertible] = [pattern]
            if let recordingId {
                sql += " AND segment.recordingId = ?"
                arguments.append(recordingId)
            }
            sql += " ORDER BY bm25(segment_ft), segment.start LIMIT ?"
            arguments.append(limit)

            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
            return rows.map { row in
                SearchHit(
                    segmentId: row["segmentId"],
                    recordingId: row["recordingId"],
                    recordingTitle: row["recordingTitle"],
                    speakerName: (row["speakerName"] as String?).map {
                        SpeakerNaming.resolve(
                            displayName: $0, isNamed: row["speakerIsNamed"] ?? false,
                            colorIndex: row["speakerColorIndex"] ?? 0)
                    },
                    start: row["start"],
                    snippet: row["snippet"])
            }
        }
    }

    // MARK: - Statistiques

    public func statistics(recordingId: Int64) throws -> [SpeakerStatistics] {
        try database.read { db in
            let sql = """
                SELECT speaker.id AS speakerId,
                       speaker.displayName AS name,
                       speaker.isNamed AS isNamed,
                       speaker.colorIndex AS colorIndex,
                       COALESCE(SUM(segment.end - segment.start), 0) AS speakingTime,
                       COUNT(segment.id) AS turnCount,
                       (SELECT COUNT(*) FROM word
                          JOIN segment s2 ON s2.id = word.segmentId
                         WHERE s2.speakerId = speaker.id) AS wordCount
                FROM speaker
                LEFT JOIN segment ON segment.speakerId = speaker.id
                WHERE speaker.recordingId = ?
                GROUP BY speaker.id
                ORDER BY speakingTime DESC
                """
            let rows = try Row.fetchAll(db, sql: sql, arguments: [recordingId])
            return rows.map { row in
                SpeakerStatistics(
                    speakerId: row["speakerId"],
                    name: SpeakerNaming.resolve(
                        displayName: row["name"], isNamed: row["isNamed"],
                        colorIndex: row["colorIndex"]),
                    colorIndex: row["colorIndex"],
                    speakingTime: row["speakingTime"] ?? 0,
                    turnCount: row["turnCount"] ?? 0,
                    wordCount: row["wordCount"] ?? 0)
            }
        }
    }

    // MARK: - Points de reprise

    public func saveCheckpoint(recordingId: Int64, stage: ProcessingStage, payload: Data) throws {
        try database.write { db in
            try Checkpoint
                .filter(Column("recordingId") == recordingId && Column("stage") == stage.rawValue)
                .deleteAll(db)
            var checkpoint = Checkpoint(recordingId: recordingId, stage: stage, payload: payload)
            try checkpoint.insert(db)
        }
    }

    public func checkpoint(recordingId: Int64, stage: ProcessingStage) throws -> Data? {
        try database.read { db in
            try Checkpoint
                .filter(Column("recordingId") == recordingId && Column("stage") == stage.rawValue)
                .fetchOne(db)?.payload
        }
    }

    /// Efface un point de reprise précis. Quand une étape est refaite avec d'autres
    /// paramètres, ceux des étapes suivantes décrivent un travail qui n'existe plus.
    public func clearCheckpoint(recordingId: Int64, stage: ProcessingStage) throws {
        try database.write { db in
            _ = try Checkpoint
                .filter(Column("recordingId") == recordingId && Column("stage") == stage.rawValue)
                .deleteAll(db)
        }
    }

    public func clearCheckpoints(recordingId: Int64) throws {
        try database.write { db in
            _ = try Checkpoint.filter(Column("recordingId") == recordingId).deleteAll(db)
        }
    }

    // MARK: - Dossiers et étiquettes

    public func allFolders() throws -> [Folder] {
        try database.read { db in try Folder.order(Column("name")).fetchAll(db) }
    }

    @discardableResult
    public func createFolder(name: String, parentId: Int64? = nil) throws -> Folder {
        try database.write { db in
            var folder = Folder(name: name, parentId: parentId)
            try folder.insert(db)
            return folder
        }
    }

    public func allTags() throws -> [Tag] {
        try database.read { db in try Tag.order(Column("name")).fetchAll(db) }
    }

    // MARK: - Confidentialité

    /// Supprime l'audio normalisé en conservant la transcription (PRI-02).
    ///
    /// Le traitement laisse plusieurs dérivés dans le dossier de l'enregistrement : audio
    /// normalisé, version traitée, version compactée sans les silences, voies séparées. Ne
    /// supprimer que le fichier référencé laisserait de l'audio sur le disque alors que
    /// l'utilisateur a demandé qu'il n'en reste rien.
    public func discardAudio(recordingId: Int64, workspace: Workspace) throws {
        guard var recording = try recording(id: recordingId) else { return }
        let manager = FileManager.default
        let directory = workspace.directory(forRecording: recordingId)

        if let contents = try? manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)
        {
            for file in contents where ["wav", "peaks", "m4a", "caf"].contains(file.pathExtension) {
                try? manager.removeItem(at: file)
            }
        }
        // L'audio a pu être écrit hors du dossier de l'enregistrement.
        if let path = recording.normalizedAudioPath {
            let url = URL(fileURLWithPath: path)
            try? manager.removeItem(at: url)
            try? manager.removeItem(at: url.deletingPathExtension().appendingPathExtension("peaks"))
        }
        // Pour un enregistrement capté par l'application, le fichier d'origine est
        // précisément l'audio dont l'utilisateur demande qu'il ne reste rien : le garder
        // viderait la promesse de sa substance. La transcription, elle, reste.
        if let recordingId = recording.id {
            try removeCapturedSource(
                recording.sourcePath, in: workspace, excluding: recordingId)
        }
        recording.normalizedAudioPath = nil
        try update(recording)
    }
}
