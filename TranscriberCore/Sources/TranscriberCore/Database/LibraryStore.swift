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
    /// Espace de travail de la base, où vivent les instantanés de transcription. Nil pour
    /// une base en mémoire à laquelle aucun espace n'a été donné : rien n'est alors écrit sur
    /// le disque.
    public let workspace: Workspace?

    /// - Parameter workspace: espace de travail des fichiers annexes. Par défaut, celui dont
    ///   la base est le fichier `library.sqlite`, ce qui est le cas de l'application comme de
    ///   la ligne de commande.
    public init(database: AppDatabase, workspace: Workspace? = nil) {
        self.database = database
        self.workspace = workspace ?? database.fileURL.flatMap(Self.workspace(holding:))
    }

    /// Espace de travail dont `url` est la base, s'il en est un.
    private static func workspace(holding url: URL) -> Workspace? {
        let candidate = Workspace(root: url.deletingLastPathComponent())
        return candidate.databaseURL.standardizedFileURL == url.standardizedFileURL
            ? candidate : nil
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
        try deleteRecordings(ids: [id], workspace: workspace)
    }

    /// Supprime des enregistrements, leurs dérivés, et ce que l'index gardait de leur texte.
    ///
    /// Une suppression laissait des mots de la transcription lisibles dans `library.sqlite` :
    /// SQLite libère la page sans l'effacer, et FTS5 n'inscrit qu'une marque de suppression
    /// dans son index, sans retirer les termes. L'effacement sûr des pages, la réorganisation
    /// des deux index et la troncature du journal les font disparaître du fichier.
    public func deleteRecordings(ids: [Int64], workspace: Workspace) throws {
        guard !ids.isEmpty else { return }
        let recordings = try database.read { db in try Recording.fetchAll(db, keys: ids) }
        try database.write { db in _ = try Recording.deleteAll(db, keys: ids) }
        // Une fois les lignes supprimées, plus rien ne désigne ces fichiers : ils partent avant
        // la réorganisation des index, qui peut échouer, et l'échec sur un enregistrement
        // n'interrompt pas le nettoyage des suivants.
        var failure: (any Error)?
        for recording in recordings {
            guard let id = recording.id else { continue }
            do {
                // Suppression définitive et vérifiable des dérivés (PRI-05).
                let directory = workspace.directory(forRecording: id)
                if FileManager.default.fileExists(atPath: directory.path) {
                    try FileManager.default.removeItem(at: directory)
                }
                // Un fichier capté ou téléchargé par l'application vit dans l'espace de travail
                // et n'a plus aucune référence une fois la ligne supprimée : le laisser
                // contredirait la suppression définitive, et rien ne pourrait plus l'atteindre.
                try removeCapturedSource(recording.sourcePath, in: workspace)
            } catch {
                failure = failure ?? error
            }
        }
        eraseDeletedText()
        if let failure { throw failure }
    }

    /// Retire des index plein texte les termes des lignes supprimées, puis vide le journal.
    ///
    /// Rien ici ne fait échouer la suppression, déjà faite. La réorganisation réécrit l'index
    /// entier et peut manquer de place sur un disque presque plein ; la suivante reprendra tout,
    /// puisqu'elle porte elle aussi sur l'index entier. Chaque index a sa transaction : le petit
    /// index des titres et des notes n'a pas à échouer avec celui des segments.
    private func eraseDeletedText() {
        for table in ["segment_ft", "recording_ft"] {
            _ = try? database.write { db in
                try db.execute(sql: "INSERT INTO \(table)(\(table)) VALUES('optimize')")
            }
        }
        // Les anciennes versions des pages restent dans le journal tant qu'il n'est pas
        // tronqué. Un lecteur en cours peut l'empêcher : l'effacement se refera à la
        // suppression suivante.
        guard database.fileURL != nil else { return }
        _ = try? database.writer.writeWithoutTransaction { db in try db.checkpoint(.truncate) }
    }

    /// Supprime la source d'un enregistrement, mais seulement si l'application l'a produite
    /// elle-même dans `Recordings/` : un fichier importé appartient à l'utilisateur et n'est
    /// jamais touché (C6).
    ///
    /// - Parameter excluding: enregistrement à ignorer dans le décompte des références. Le
    ///   même fichier peut porter deux lignes quand la détection de doublon est désactivée,
    ///   et le supprimer casserait l'autre enregistrement.
    /// - Returns: le nombre d'octets libérés.
    @discardableResult
    private func removeCapturedSource(
        _ path: String, in workspace: Workspace, excluding recordingId: Int64? = nil
    ) throws -> Int64 {
        guard workspace.ownsCapture(at: path) else { return 0 }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let stillReferenced = try database.read { db in
            var request = Recording.filter(Column("sourcePath") == path)
            if let recordingId { request = request.filter(Column("id") != recordingId) }
            return try request.fetchCount(db) > 0
        }
        guard !stillReferenced else { return 0 }
        let size = Self.fileSize(url)
        try? FileManager.default.removeItem(at: url)
        return size
    }

    /// Observation continue de la bibliothèque, pour rafraîchir l'interface pendant les traitements.
    ///
    /// La région observée est constante (la table entière) : GRDB relit alors les valeurs sur
    /// une connexion de lecture, sans bloquer l'écriture qui vient d'aboutir.
    public func observeRecordings() -> AsyncValueObservation<[Recording]> {
        ValueObservation
            .trackingConstantRegion { db in
                try Recording.order(Column("importedAt").desc).fetchAll(db)
            }
            .values(in: database.writer)
    }

    // MARK: - Document

    public func loadDocument(recordingId: Int64) throws -> TranscriptDocument? {
        try database.read { db in try Self.fetchDocument(db, recordingId: recordingId) }
    }

    /// Observation du document ouvert dans l'éditeur.
    ///
    /// En région variable, GRDB relisait le document sur la connexion d'écriture pendant la
    /// validation : sur une réunion de trois heures, chaque correction attendait sa relecture
    /// complète, 35 à 70 ms sur le fil principal, et le double sur six heures. La région est
    /// constante par construction (mêmes tables, même enregistrement, quel que soit le
    /// contenu), ce qui permet la relecture concurrente.
    public func observeDocument(recordingId: Int64) -> AsyncValueObservation<TranscriptDocument?> {
        ValueObservation
            .trackingConstantRegion { db in try Self.fetchDocument(db, recordingId: recordingId) }
            .values(in: database.writer)
    }

    /// Lecture commune au chargement et à l'observation : l'éditeur ignore la valeur observée
    /// qui égale celle qu'il a chargée, les deux doivent donc être identiques à l'octet près.
    ///
    /// Toutes les tables sont lues, même sans enregistrement : la région observée ne doit pas
    /// dépendre de ce que contient la base au premier passage, faute de quoi un document
    /// ouvert avant la fin de son traitement ne verrait jamais arriver ses segments.
    private static func fetchDocument(_ db: Database, recordingId: Int64) throws
        -> TranscriptDocument?
    {
        let recording = try Recording.fetchOne(db, key: recordingId)
        let speakers = try Speaker
            .filter(Column("recordingId") == recordingId)
            .order(Column("colorIndex"))
            .fetchAll(db)
        let segments = try Segment
            .filter(Column("recordingId") == recordingId)
            .order(Column("orderIndex"))
            .fetchAll(db)
        let words = try Word.fetchAll(
            db,
            sql: """
                SELECT word.* FROM word
                  JOIN segment ON segment.id = word.segmentId
                 WHERE segment.recordingId = ?
                 ORDER BY word.segmentId, word.orderIndex
                """,
            arguments: [recordingId])
        // Le résumé voyage avec le document : sans cela, la première observation reçue après
        // l'ouverture effacerait de l'écran un résumé que la lecture initiale avait affiché.
        let summary = try RecordingSummary.fetchOne(db, key: recordingId)?.text
        guard let recording else { return nil }
        return TranscriptDocument(
            recording: recording, speakers: speakers, segments: segments,
            words: Dictionary(grouping: words, by: \.segmentId), summary: summary)
    }

    /// Remplace intégralement le contenu transcrit d'un enregistrement, en une transaction.
    ///
    /// Les corrections manuelles vivent dans les lignes remplacées : un retraitement les
    /// effaçait sans avertissement ni retour possible. La transcription en place est donc
    /// d'abord mise de côté dans le dossier de l'enregistrement, restaurable par
    /// `restoreSnapshot(recordingId:)`, et le registre des corrections repart de zéro. Si
    /// l'instantané ne peut pas être écrit, rien n'est remplacé.
    public func replaceTranscript(
        recordingId: Int64,
        speakers: [Speaker],
        segments: [(segment: Segment, words: [Word])],
        labelForSegment: [Int: String?]
    ) throws {
        try database.write { db in
            try self.snapshotTranscript(db, recordingId: recordingId)
            try ManualEdit.filter(Column("recordingId") == recordingId).deleteAll(db)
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
        guard FullTextTokenizer.isSearchable(trimmed),
            let pattern = FTS5Pattern(matchingAllPrefixesIn: trimmed)
        else { return [] }
        let length = FullTextTokenizer.snippetLength(for: trimmed)

        return try database.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT recording.id AS recordingId,
                           recording.title AS recordingTitle,
                           snippet(recording_ft, 1, '⟦', '⟧', '…', \(length)) AS snippet,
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
        guard FullTextTokenizer.isSearchable(trimmed),
            let pattern = FTS5Pattern(matchingAllPrefixesIn: trimmed)
        else { return [] }
        let length = FullTextTokenizer.snippetLength(for: trimmed)

        return try database.read { db in
            var sql = """
                SELECT segment.id AS segmentId,
                       segment.recordingId AS recordingId,
                       recording.title AS recordingTitle,
                       speaker.displayName AS speakerName,
                       speaker.isNamed AS speakerIsNamed,
                       speaker.colorIndex AS speakerColorIndex,
                       segment.start AS start,
                       snippet(segment_ft, 0, '⟦', '⟧', '…', \(length)) AS snippet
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

    /// Dossiers rangés comme le Finder les range : sans accent ni casse, « 9 » avant « 10 ».
    /// Le tri par octets mettait « Équipe produit » après « Rue commune ».
    public func allFolders() throws -> [Folder] {
        try database.read { db in
            try Folder.order(Column("name").collating(.localizedStandardCompare), Column("id"))
                .fetchAll(db)
        }
    }

    @discardableResult
    public func createFolder(name: String, parentId: Int64? = nil) throws -> Folder {
        try database.write { db in
            var folder = Folder(name: name, parentId: parentId)
            try folder.insert(db)
            return folder
        }
    }

    /// Étiquettes rangées comme les dossiers.
    public func allTags() throws -> [Tag] {
        try database.read { db in
            try Tag.order(Column("name").collating(.localizedStandardCompare), Column("id"))
                .fetchAll(db)
        }
    }

    // MARK: - Corrections manuelles

    /// Vrai si la transcription porte des corrections de l'utilisateur, qu'un retraitement
    /// remplacerait.
    public func hasManualEdits(recordingId: Int64) throws -> Bool {
        try database.read { db in
            try ManualEdit.filter(Column("recordingId") == recordingId).fetchCount(db) > 0
        }
    }

    /// Nombre de corrections par nature, pour dire avant un retraitement ce qu'il emporterait.
    public func manualEditCounts(recordingId: Int64) throws -> [ManualEdit.Kind: Int] {
        try database.read { db in
            try ManualEdit.filter(Column("recordingId") == recordingId).fetchAll(db)
                .reduce(into: [ManualEdit.Kind: Int]()) { $0[$1.kind, default: 0] += 1 }
        }
    }

    // MARK: - Confidentialité

    /// Supprime les copies de travail de l'audio en conservant la transcription (PRI-02).
    ///
    /// Le traitement laisse plusieurs dérivés dans le dossier de l'enregistrement : audio
    /// normalisé, version traitée, version compactée sans les silences, voies séparées. Tous
    /// partent, et l'interface ne promet pas autre chose que « seuls les fichiers audio
    /// normalisés sont supprimés ».
    ///
    /// L'original d'un enregistrement fait avec l'application (sous `Recordings/`) reste, sauf
    /// demande explicite : c'est la seule trace de la réunion, et un clic dans un menu, ou la
    /// rétention automatique, l'effaçait pour de bon. Un fichier de l'utilisateur n'est jamais
    /// touché, même si un ancien chemin d'audio normalisé le désigne.
    public func discardAudio(
        recordingId: Int64, workspace: Workspace, includingCapturedOriginal: Bool = false
    ) throws {
        _ = try discardAudioFreeingSpace(
            recordingId: recordingId, workspace: workspace,
            includingCapturedOriginal: includingCapturedOriginal)
    }

    /// `discardAudio`, en rendant le nombre d'octets libérés.
    func discardAudioFreeingSpace(
        recordingId: Int64, workspace: Workspace, includingCapturedOriginal: Bool = false
    ) throws -> Int64 {
        guard let recording = try recording(id: recordingId) else { return 0 }
        let manager = FileManager.default
        let source = URL(fileURLWithPath: recording.sourcePath).standardizedFileURL
        var freed: Int64 = 0
        func remove(_ url: URL) {
            let url = url.standardizedFileURL
            guard url != source, manager.fileExists(atPath: url.path) else { return }
            let size = Self.fileSize(url)
            if (try? manager.removeItem(at: url)) != nil { freed += size }
        }

        let directory = workspace.directory(forRecording: recordingId)
        if let contents = try? manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)
        {
            for file in contents
            where ["wav", "peaks", "m4a", "caf"].contains(file.pathExtension.lowercased()) {
                remove(file)
            }
        }
        // L'audio a pu être écrit ailleurs dans `Media/` par une version antérieure, jamais
        // hors de l'espace de travail : un chemin qui en sort désigne un fichier qui n'est pas
        // à l'application.
        if let path = recording.normalizedAudioPath {
            let url = URL(fileURLWithPath: path)
            if Workspace.path(url.path, isInside: workspace.mediaDirectory) {
                remove(url)
                remove(url.deletingPathExtension().appendingPathExtension("peaks"))
            }
        }
        if includingCapturedOriginal {
            freed += try removeCapturedSource(
                recording.sourcePath, in: workspace, excluding: recordingId)
        }
        // Colonne seule : réécrire la ligne entière depuis la copie lue plus haut effacerait
        // ce qu'un traitement ou l'utilisateur y écrit au même moment.
        try database.write { db in
            try db.execute(
                sql: "UPDATE recording SET normalizedAudioPath = NULL WHERE id = ?",
                arguments: [recordingId])
        }
        return freed
    }

    static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }
}

extension Workspace {

    /// Vrai si le fichier a été produit par l'application dans `Recordings/` : une capture du
    /// micro ou du son du système, ou un média téléchargé. Pour l'interface, c'est ce qui
    /// distingue un original sans autre copie d'un fichier importé que l'utilisateur garde
    /// ailleurs.
    public func ownsCapture(at path: String) -> Bool {
        Self.path(path, isInside: recordingsDirectory)
    }

    /// Vrai si `path` désigne un élément du dossier `directory`, à n'importe quelle profondeur.
    static func path(_ path: String, isInside directory: URL) -> Bool {
        // Le séparateur final évite qu'un dossier voisin (« Recordings-old ») passe pour interne.
        let root = directory.standardizedFileURL.path + "/"
        return URL(fileURLWithPath: path).standardizedFileURL.path.hasPrefix(root)
    }
}
