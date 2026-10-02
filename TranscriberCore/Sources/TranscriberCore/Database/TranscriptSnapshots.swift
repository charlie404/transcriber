import Foundation
import GRDB

/// Transcription mise de côté avant d'être remplacée par un retraitement (D3-01).
///
/// Retraiter recalculait tout et remplaçait segments, mots et locuteurs : le texte corrigé,
/// les noms donnés, les fusions, les scissions et les rattachements aux fiches disparaissaient
/// à la fin du traitement, sans avertissement ni retour possible. Chaque remplacement garde
/// désormais la version précédente dans le dossier de l'enregistrement, avec tout ce qu'il
/// faut pour la remettre en place.
public struct TranscriptSnapshot: Sendable, Hashable, Identifiable {
    /// Nom du fichier, qui sert d'identifiant.
    public let id: String
    public let recordingId: Int64
    public let createdAt: Date
    public let segmentCount: Int
    public let speakerCount: Int
    /// Corrections manuelles que portait la transcription mise de côté.
    public let manualEditCount: Int

    public var hasManualEdits: Bool { manualEditCount > 0 }
}

extension LibraryStore {

    /// Instantanés gardés par enregistrement, les plus récents. Le dernier qui portait des
    /// corrections est gardé en plus : deux retraitements d'affilée, le temps d'essayer deux
    /// réglages, ne doivent pas emporter le travail de relecture.
    static let snapshotLimit = 3

    /// Vrai si une version précédente de la transcription peut être restaurée.
    public func hasSnapshot(recordingId: Int64) -> Bool {
        !snapshotFiles(recordingId: recordingId).isEmpty
    }

    /// Versions précédentes de la transcription, la plus récente en tête.
    public func transcriptSnapshots(recordingId: Int64) -> [TranscriptSnapshot] {
        snapshotFiles(recordingId: recordingId).reversed().compactMap { url in
            guard let file = try? Self.readSnapshot(at: url) else { return nil }
            return file.summary(id: url.lastPathComponent)
        }
    }

    /// Remet en place une version précédente de la transcription : segments, mots, locuteurs,
    /// noms, rattachements aux fiches et registre des corrections.
    ///
    /// La transcription remplacée est mise de côté à son tour : restaurer s'annule en
    /// restaurant de nouveau. Un rattachement à une fiche supprimée depuis est abandonné, le
    /// nom affiché restant celui que portait le locuteur.
    ///
    /// - Parameter snapshotId: l'instantané voulu ; par défaut le plus récent.
    @discardableResult
    public func restoreSnapshot(recordingId: Int64, snapshotId: String? = nil) throws
        -> TranscriptSnapshot
    {
        let files = snapshotFiles(recordingId: recordingId)
        let chosen: URL?
        if let snapshotId {
            chosen = files.first { $0.lastPathComponent == snapshotId }
        } else {
            chosen = files.last
        }
        guard let url = chosen else {
            throw TranscriberError.notFound(
                NSLocalizedString(
                    "error.subject.snapshot", bundle: .module,
                    value: "previous version of the transcript", comment: ""))
        }
        let file = try Self.readSnapshot(at: url)
        try database.write { db in
            guard try Recording.exists(db, key: recordingId) else {
                throw TranscriberError.notFound(
                    String(
                        format: NSLocalizedString(
                            "pipeline.recordingNotFound", bundle: .module, value: "recording %lld",
                            comment: ""), recordingId))
            }
            try self.snapshotTranscript(db, recordingId: recordingId, protecting: url.lastPathComponent)
            try ManualEdit.filter(Column("recordingId") == recordingId).deleteAll(db)
            try Segment.filter(Column("recordingId") == recordingId).deleteAll(db)
            try Speaker.filter(Column("recordingId") == recordingId).deleteAll(db)
            try file.insert(into: db, recordingId: recordingId)
            try db.execute(
                sql: "UPDATE recording SET language = ?, asrModel = ?, diarizationModel = ? WHERE id = ?",
                arguments: [file.language, file.asrModel, file.diarizationModel, recordingId])
        }
        // La version restaurée est de nouveau la transcription en place : la garder aussi en
        // instantané ferait deux copies du même état.
        try? FileManager.default.removeItem(at: url)
        return file.summary(id: url.lastPathComponent)
    }

    // MARK: - Écriture

    /// Met de côté la transcription en place, s'il y en a une.
    ///
    /// Appelé dans la transaction qui va la remplacer : aucune correction ne peut se glisser
    /// entre la lecture et la suppression. Une erreur d'écriture fait échouer le remplacement.
    func snapshotTranscript(_ db: Database, recordingId: Int64, protecting kept: String? = nil)
        throws
    {
        guard let directory = snapshotDirectory(recordingId: recordingId) else { return }
        let speakers = try Speaker
            .filter(Column("recordingId") == recordingId)
            .order(Column("colorIndex"), Column("id"))
            .fetchAll(db)
        let segments = try Segment
            .filter(Column("recordingId") == recordingId)
            .order(Column("orderIndex"), Column("id"))
            .fetchAll(db)
        guard !speakers.isEmpty || !segments.isEmpty else { return }
        let words = try Word.fetchAll(
            db,
            sql: """
                SELECT word.* FROM word
                  JOIN segment ON segment.id = word.segmentId
                 WHERE segment.recordingId = ?
                 ORDER BY word.segmentId, word.orderIndex
                """,
            arguments: [recordingId])
        let edits = try ManualEdit
            .filter(Column("recordingId") == recordingId)
            .order(Column("id"))
            .fetchAll(db)
        let recording = try Recording.fetchOne(db, key: recordingId)

        let file = SnapshotFile(
            recordingId: recordingId, createdAt: Date(), language: recording?.language,
            asrModel: recording?.asrModel, diarizationModel: recording?.diarizationModel,
            speakers: speakers.map(SnapshotFile.SpeakerRecord.init),
            segments: segments.map(SnapshotFile.SegmentRecord.init),
            words: words.map(SnapshotFile.WordRecord.init),
            edits: edits.map(SnapshotFile.EditRecord.init))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = Self.snapshotName(date: file.createdAt, editCount: edits.count)
        try JSONEncoder().encode(file).write(
            to: directory.appendingPathComponent(name), options: .atomic)
        pruneSnapshots(in: directory, keeping: [name, kept].compactMap { $0 })
    }

    // MARK: - Fichiers

    private func snapshotDirectory(recordingId: Int64) -> URL? {
        workspace?.directory(forRecording: recordingId)
            .appendingPathComponent("Snapshots", isDirectory: true)
    }

    /// Instantanés d'un enregistrement, du plus ancien au plus récent : le nom commence par
    /// la date, à la milliseconde.
    private func snapshotFiles(recordingId: Int64) -> [URL] {
        guard let directory = snapshotDirectory(recordingId: recordingId),
            let contents = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil)
        else { return [] }
        return contents
            .filter { $0.lastPathComponent.hasPrefix("transcript-") && $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func pruneSnapshots(in directory: URL, keeping kept: [String]) {
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)
        else { return }
        let names = contents.map(\.lastPathComponent)
            .filter { $0.hasPrefix("transcript-") && $0.hasSuffix(".json") }
            .sorted()
        var keep = Set(names.suffix(Self.snapshotLimit)).union(kept)
        if let lastEdited = names.last(where: { Self.editCount(inSnapshotName: $0) > 0 }) {
            keep.insert(lastEdited)
        }
        for name in names where !keep.contains(name) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// `transcript-20261002T091500123-e3-1A2B3C4D.json` : la date, le nombre de corrections
    /// (lu sans décoder le fichier quand on fait le ménage), et un suffixe qui départage deux
    /// instantanés de la même milliseconde.
    private static func snapshotName(date: Date, editCount: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmssSSS"
        let suffix = UUID().uuidString.prefix(8)
        return "transcript-\(formatter.string(from: date))-e\(editCount)-\(suffix).json"
    }

    private static func editCount(inSnapshotName name: String) -> Int {
        let parts = name.split(separator: "-")
        guard parts.count >= 3, parts[2].hasPrefix("e") else { return 0 }
        return Int(parts[2].dropFirst()) ?? 0
    }

    private static func readSnapshot(at url: URL) throws -> SnapshotFile {
        try JSONDecoder().decode(SnapshotFile.self, from: Data(contentsOf: url))
    }
}

// MARK: - Format du fichier

/// Contenu d'un instantané.
///
/// Le format est découplé des enregistrements de la base : un champ ajouté plus tard à un
/// segment ne doit pas rendre illisibles les instantanés déjà écrits. Chaque champ qui a une
/// valeur par défaut se lit donc avec elle quand il manque.
struct SnapshotFile: Codable, Sendable {
    var format = 1
    var recordingId: Int64
    var createdAt: Date
    var language: String?
    var asrModel: String?
    var diarizationModel: String?
    var speakers: [SpeakerRecord]
    var segments: [SegmentRecord]
    var words: [WordRecord]
    var edits: [EditRecord]

    init(
        recordingId: Int64, createdAt: Date, language: String?, asrModel: String?,
        diarizationModel: String?, speakers: [SpeakerRecord], segments: [SegmentRecord],
        words: [WordRecord], edits: [EditRecord]
    ) {
        self.recordingId = recordingId
        self.createdAt = createdAt
        self.language = language
        self.asrModel = asrModel
        self.diarizationModel = diarizationModel
        self.speakers = speakers
        self.segments = segments
        self.words = words
        self.edits = edits
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        format = try container.decodeIfPresent(Int.self, forKey: .format) ?? 1
        recordingId = try container.decode(Int64.self, forKey: .recordingId)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        language = try container.decodeIfPresent(String.self, forKey: .language)
        asrModel = try container.decodeIfPresent(String.self, forKey: .asrModel)
        diarizationModel = try container.decodeIfPresent(String.self, forKey: .diarizationModel)
        speakers = try container.decodeIfPresent([SpeakerRecord].self, forKey: .speakers) ?? []
        segments = try container.decodeIfPresent([SegmentRecord].self, forKey: .segments) ?? []
        words = try container.decodeIfPresent([WordRecord].self, forKey: .words) ?? []
        edits = try container.decodeIfPresent([EditRecord].self, forKey: .edits) ?? []
    }

    func summary(id: String) -> TranscriptSnapshot {
        TranscriptSnapshot(
            id: id, recordingId: recordingId, createdAt: createdAt, segmentCount: segments.count,
            speakerCount: speakers.count, manualEditCount: edits.count)
    }

    /// Insère le contenu de l'instantané à la place de la transcription, déjà retirée.
    ///
    /// Les identifiants d'origine sont repris quand ils sont libres, ce qui est le cas
    /// ordinaire puisque SQLite ne réattribue jamais un identifiant supprimé : un jeton
    /// d'annulation pris avant le retraitement redevient alors applicable, l'état qu'il
    /// connaît étant de retour. Sinon, de nouveaux identifiants sont attribués.
    func insert(into db: Database, recordingId: Int64) throws {
        let keepIds = try !Self.anyExists(db, table: "speaker", ids: speakers.map(\.id))
            && !Self.anyExists(db, table: "segment", ids: segments.map(\.id))
            && !Self.anyExists(db, table: "word", ids: words.map(\.id))
            && !Self.anyExists(db, table: "manualEdit", ids: edits.map(\.id))

        var speakerIds: [Int64: Int64] = [:]
        for record in speakers {
            var speaker = Speaker(
                id: keepIds ? record.id : nil, recordingId: recordingId,
                engineLabel: record.engineLabel, displayName: record.displayName,
                isNamed: record.isNamed, personId: record.personId, colorIndex: record.colorIndex,
                embedding: record.embedding, speakingTime: record.speakingTime)
            if let personId = speaker.personId, try !Person.exists(db, key: personId) {
                speaker.personId = nil
            }
            try speaker.insert(db)
            if let id = speaker.id { speakerIds[record.id] = id }
        }
        var segmentIds: [Int64: Int64] = [:]
        for record in segments {
            var segment = Segment(
                id: keepIds ? record.id : nil, recordingId: recordingId,
                speakerId: record.speakerId.flatMap { speakerIds[$0] }, start: record.start,
                end: record.end, text: record.text, averageConfidence: record.averageConfidence,
                speakerQuality: record.speakerQuality, hasOverlap: record.hasOverlap,
                isInaudible: record.isInaudible, orderIndex: record.orderIndex,
                isReviewed: record.isReviewed)
            try segment.insert(db)
            if let id = segment.id { segmentIds[record.id] = id }
        }
        for record in words {
            guard let segmentId = segmentIds[record.segmentId] else { continue }
            var word = Word(
                id: keepIds ? record.id : nil, segmentId: segmentId, start: record.start,
                end: record.end, text: record.text, confidence: record.confidence,
                orderIndex: record.orderIndex)
            try word.insert(db)
        }
        for record in edits {
            guard let kind = ManualEdit.Kind(rawValue: record.kind) else { continue }
            var edit = ManualEdit(
                id: keepIds ? record.id : nil, recordingId: recordingId, kind: kind,
                createdAt: record.createdAt)
            try edit.insert(db)
        }
        try SpeakerOperations.renumber(db, recordingId: recordingId)
        try SpeakerOperations.refreshSpeakingTimes(db, recordingId: recordingId)
    }

    /// Vrai si l'un des identifiants est déjà pris. Par paquets : une transcription de
    /// plusieurs heures compte des dizaines de milliers de mots, au-delà du nombre de
    /// paramètres qu'une requête accepte.
    private static func anyExists(_ db: Database, table: String, ids: [Int64]) throws -> Bool {
        var start = 0
        while start < ids.count {
            let chunk = ids[start..<min(start + 500, ids.count)]
            let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
            if try Int.fetchOne(
                db,
                sql: "SELECT 1 FROM \(table.quotedDatabaseIdentifier) WHERE id IN (\(placeholders)) LIMIT 1",
                arguments: StatementArguments(Array(chunk))) != nil
            {
                return true
            }
            start += 500
        }
        return false
    }

    struct SpeakerRecord: Codable, Sendable {
        var id: Int64
        var engineLabel: String
        var displayName: String
        var isNamed: Bool
        var personId: Int64?
        var colorIndex: Int
        var embedding: Data?
        var speakingTime: Double

        init(_ speaker: Speaker) {
            id = speaker.id ?? 0
            engineLabel = speaker.engineLabel
            displayName = speaker.displayName
            isNamed = speaker.isNamed
            personId = speaker.personId
            colorIndex = speaker.colorIndex
            embedding = speaker.embedding
            speakingTime = speaker.speakingTime
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(Int64.self, forKey: .id)
            engineLabel = try container.decodeIfPresent(String.self, forKey: .engineLabel) ?? ""
            displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? ""
            isNamed = try container.decodeIfPresent(Bool.self, forKey: .isNamed) ?? false
            personId = try container.decodeIfPresent(Int64.self, forKey: .personId)
            colorIndex = try container.decodeIfPresent(Int.self, forKey: .colorIndex) ?? 0
            embedding = try container.decodeIfPresent(Data.self, forKey: .embedding)
            speakingTime = try container.decodeIfPresent(Double.self, forKey: .speakingTime) ?? 0
        }
    }

    struct SegmentRecord: Codable, Sendable {
        var id: Int64
        var speakerId: Int64?
        var start: Double
        var end: Double
        var text: String
        var averageConfidence: Double
        var speakerQuality: Double
        var hasOverlap: Bool
        var isInaudible: Bool
        var isReviewed: Bool
        var orderIndex: Int

        init(_ segment: Segment) {
            id = segment.id ?? 0
            speakerId = segment.speakerId
            start = segment.start
            end = segment.end
            text = segment.text
            averageConfidence = segment.averageConfidence
            speakerQuality = segment.speakerQuality
            hasOverlap = segment.hasOverlap
            isInaudible = segment.isInaudible
            isReviewed = segment.isReviewed
            orderIndex = segment.orderIndex
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(Int64.self, forKey: .id)
            speakerId = try container.decodeIfPresent(Int64.self, forKey: .speakerId)
            start = try container.decode(Double.self, forKey: .start)
            end = try container.decode(Double.self, forKey: .end)
            text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
            averageConfidence =
                try container.decodeIfPresent(Double.self, forKey: .averageConfidence) ?? 1
            speakerQuality = try container.decodeIfPresent(Double.self, forKey: .speakerQuality) ?? 1
            hasOverlap = try container.decodeIfPresent(Bool.self, forKey: .hasOverlap) ?? false
            isInaudible = try container.decodeIfPresent(Bool.self, forKey: .isInaudible) ?? false
            isReviewed = try container.decodeIfPresent(Bool.self, forKey: .isReviewed) ?? false
            orderIndex = try container.decodeIfPresent(Int.self, forKey: .orderIndex) ?? 0
        }
    }

    struct WordRecord: Codable, Sendable {
        var id: Int64
        var segmentId: Int64
        var start: Double
        var end: Double
        var text: String
        var confidence: Double
        var orderIndex: Int

        init(_ word: Word) {
            id = word.id ?? 0
            segmentId = word.segmentId
            start = word.start
            end = word.end
            text = word.text
            confidence = word.confidence
            orderIndex = word.orderIndex
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(Int64.self, forKey: .id)
            segmentId = try container.decode(Int64.self, forKey: .segmentId)
            start = try container.decode(Double.self, forKey: .start)
            end = try container.decode(Double.self, forKey: .end)
            text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
            confidence = try container.decodeIfPresent(Double.self, forKey: .confidence) ?? 1
            orderIndex = try container.decodeIfPresent(Int.self, forKey: .orderIndex) ?? 0
        }
    }

    struct EditRecord: Codable, Sendable {
        var id: Int64
        /// Gardé en texte : une nature inconnue d'une version antérieure est ignorée plutôt
        /// que de rendre l'instantané illisible.
        var kind: String
        var createdAt: Date

        init(_ edit: ManualEdit) {
            id = edit.id ?? 0
            kind = edit.kind.rawValue
            createdAt = edit.createdAt
        }
    }
}
