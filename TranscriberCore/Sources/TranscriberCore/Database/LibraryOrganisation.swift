import Foundation
import GRDB

/// Nœud de l'arborescence des dossiers (ORG-02).
public struct FolderNode: Sendable, Hashable, Identifiable {
    public let folder: Folder
    public var children: [FolderNode]
    public var recordingCount: Int

    public var id: Int64 { folder.id ?? 0 }
    public var name: String { folder.name }

    /// `OutlineGroup` attend nil pour une feuille, pas un tableau vide.
    public var optionalChildren: [FolderNode]? { children.isEmpty ? nil : children }
}

/// Critères de recherche combinés (ORG-05).
public struct SearchFilters: Sendable, Hashable {
    public var query: String = ""
    public var folderId: Int64?
    public var tagIds: Set<Int64> = []
    public var speakerName: String?
    public var personId: Int64?
    public var language: String?
    public var importedAfter: Date?
    public var importedBefore: Date?
    public var minimumDuration: Double?
    public var maximumDuration: Double?
    public var onlyLowConfidence = false

    public static let empty = SearchFilters()

    public init() {}

    public var isEmpty: Bool {
        query.trimmingCharacters(in: .whitespaces).isEmpty && folderId == nil && tagIds.isEmpty
            && speakerName == nil && personId == nil && language == nil && importedAfter == nil
            && importedBefore == nil && minimumDuration == nil && maximumDuration == nil
            && !onlyLowConfidence
    }
}

extension SearchFilters {

    /// Clauses SQL communes à la recherche plein texte et à la recherche par le sens.
    ///
    /// Les deux interrogent les mêmes tables `segment`, `recording` et `speaker` : sans ce
    /// partage, la recherche par le sens ignorait les filtres affichés à l'écran et
    /// rapportait des passages venus de dossiers que l'utilisateur avait écartés.
    public func sqlRestriction() -> (clauses: [String], arguments: [any DatabaseValueConvertible]) {
        var clauses: [String] = []
        var arguments: [any DatabaseValueConvertible] = []
        if let folderId {
            clauses.append("recording.folderId = ?")
            arguments.append(folderId)
        }
        if !tagIds.isEmpty {
            let placeholders = tagIds.map { _ in "?" }.joined(separator: ",")
            clauses.append(
                "recording.id IN (SELECT recordingId FROM recordingTag WHERE tagId IN (\(placeholders)))"
            )
            arguments.append(contentsOf: tagIds.map { $0 as any DatabaseValueConvertible })
        }
        if let speakerName {
            clauses.append("speaker.displayName = ?")
            arguments.append(speakerName)
        }
        if let personId {
            clauses.append("speaker.personId = ?")
            arguments.append(personId)
        }
        if let language {
            clauses.append("recording.language = ?")
            arguments.append(language)
        }
        if let importedAfter {
            clauses.append("recording.importedAt >= ?")
            arguments.append(importedAfter)
        }
        if let importedBefore {
            clauses.append("recording.importedAt <= ?")
            arguments.append(importedBefore)
        }
        if let minimumDuration {
            clauses.append("recording.duration >= ?")
            arguments.append(minimumDuration)
        }
        if let maximumDuration {
            clauses.append("recording.duration <= ?")
            arguments.append(maximumDuration)
        }
        if onlyLowConfidence {
            clauses.append("(segment.averageConfidence < 0.6 OR segment.speakerQuality < 0.5)")
        }
        return (clauses, arguments)
    }
}


extension LibraryStore {

    // MARK: - Dossiers (ORG-02)

    /// Arborescence complète, avec le nombre d'enregistrements par dossier.
    public func folderTree() throws -> [FolderNode] {
        try database.read { db in
            let folders = try Folder.order(Column("name")).fetchAll(db)
            let counts = try Row.fetchAll(
                db, sql: "SELECT folderId, COUNT(*) AS n FROM recording WHERE folderId IS NOT NULL GROUP BY folderId"
            ).reduce(into: [Int64: Int]()) { result, row in
                result[row["folderId"]] = row["n"]
            }
            func build(parent: Int64?) -> [FolderNode] {
                folders
                    .filter { $0.parentId == parent }
                    .map { folder in
                        FolderNode(
                            folder: folder, children: build(parent: folder.id),
                            recordingCount: counts[folder.id ?? -1] ?? 0)
                    }
            }
            return build(parent: nil)
        }
    }

    public func renameFolder(id: Int64, to name: String) throws {
        try database.write { db in
            guard var folder = try Folder.fetchOne(db, key: id) else { return }
            folder.name = name
            try folder.update(db)
        }
    }

    /// Déplace un dossier sous un autre, en refusant les cycles.
    public func moveFolder(id: Int64, under parentId: Int64?) throws {
        if let parentId, try isDescendant(folderId: parentId, of: id) {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "library.folderCycle", bundle: .module,
                    value: "A folder cannot contain its own parent", comment: ""))
        }
        try database.write { db in
            guard var folder = try Folder.fetchOne(db, key: id) else { return }
            folder.parentId = parentId
            try folder.update(db)
        }
    }

    func isDescendant(folderId: Int64, of ancestorId: Int64) throws -> Bool {
        if folderId == ancestorId { return true }
        return try database.read { db in
            var current = try Folder.fetchOne(db, key: folderId)
            while let parentId = current?.parentId {
                if parentId == ancestorId { return true }
                current = try Folder.fetchOne(db, key: parentId)
            }
            return false
        }
    }

    public func deleteFolder(id: Int64) throws {
        try database.write { db in _ = try Folder.deleteOne(db, key: id) }
    }

    public func move(recordingIds: [Int64], toFolder folderId: Int64?) throws {
        guard !recordingIds.isEmpty else { return }
        try database.write { db in
            let placeholders = recordingIds.map { _ in "?" }.joined(separator: ",")
            if let folderId {
                try db.execute(
                    sql: "UPDATE recording SET folderId = ? WHERE id IN (\(placeholders))",
                    arguments: StatementArguments([folderId] + recordingIds))
            } else {
                try db.execute(
                    sql: "UPDATE recording SET folderId = NULL WHERE id IN (\(placeholders))",
                    arguments: StatementArguments(recordingIds))
            }
        }
    }

    // MARK: - Étiquettes (ORG-03)

    @discardableResult
    public func createTag(name: String, colorIndex: Int = 0) throws -> Tag {
        try database.write { db in
            if let existing = try Tag.filter(Column("name") == name).fetchOne(db) { return existing }
            var tag = Tag(name: name, colorIndex: colorIndex)
            try tag.insert(db)
            return tag
        }
    }

    public func deleteTag(id: Int64) throws {
        try database.write { db in _ = try Tag.deleteOne(db, key: id) }
    }

    public func setTags(_ tagIds: Set<Int64>, on recordingId: Int64) throws {
        try database.write { db in
            try RecordingTag.filter(Column("recordingId") == recordingId).deleteAll(db)
            for tagId in tagIds {
                try RecordingTag(recordingId: recordingId, tagId: tagId).insert(db)
            }
        }
    }

    public func tags(of recordingId: Int64) throws -> [Tag] {
        try database.read { db in
            try Tag.fetchAll(
                db,
                sql: """
                    SELECT tag.* FROM tag
                      JOIN recordingTag ON recordingTag.tagId = tag.id
                     WHERE recordingTag.recordingId = ?
                     ORDER BY tag.name
                    """,
                arguments: [recordingId])
        }
    }

    public func tagUsage() throws -> [(tag: Tag, count: Int)] {
        try database.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT tag.*, (SELECT COUNT(*) FROM recordingTag WHERE tagId = tag.id) AS usage
                      FROM tag ORDER BY tag.name
                    """)
            return try rows.map { (try Tag(row: $0), $0["usage"] ?? 0) }
        }
    }

    // MARK: - Recherche filtrée (ORG-05)

    public func search(filters: SearchFilters, limit: Int = 300) throws -> [SearchHit] {
        let trimmed = filters.query.trimmingCharacters(in: .whitespacesAndNewlines)

        return try database.read { db in
            var clauses: [String] = []
            var arguments: [any DatabaseValueConvertible] = []
            var source = """
                FROM segment
                JOIN recording ON recording.id = segment.recordingId
                LEFT JOIN speaker ON speaker.id = segment.speakerId
                """

            // Une requête faite uniquement de ponctuation ne produit aucun jeton indexable :
            // l'initialiseur du motif renvoie nil, la table FTS n'entre pas dans le FROM, et
            // plus rien ne doit la nommer ailleurs dans la requête.
            var usesFullText = false
            if trimmed.count >= 2, let pattern = try? FTS5Pattern(matchingAllPrefixesIn: trimmed) {
                usesFullText = true
                source = """
                    FROM segment_ft
                    JOIN segment ON segment.rowid = segment_ft.rowid
                    JOIN recording ON recording.id = segment.recordingId
                    LEFT JOIN speaker ON speaker.id = segment.speakerId
                    """
                clauses.append("segment_ft MATCH ?")
                arguments.append(pattern)
            }
            let restriction = filters.sqlRestriction()
            clauses.append(contentsOf: restriction.clauses)
            arguments.append(contentsOf: restriction.arguments)

            // Sans jeton indexable ni filtre, il ne reste plus aucune clause : la requête
            // parcourait `segment` et déversait la bibliothèque entière, passage par passage,
            // sous un champ resté vide. Un filtre seul reste une recherche légitime
            // (« tous les passages incertains »), l'absence de tout critère n'en est pas une.
            guard !clauses.isEmpty else { return [] }

            let whereClause = "WHERE " + clauses.joined(separator: " AND ")
            let snippet =
                usesFullText
                ? "snippet(segment_ft, 0, '⟦', '⟧', '…', 12)" : "substr(segment.text, 1, 220)"
            let order =
                usesFullText
                ? "bm25(segment_ft), segment.start" : "recording.importedAt DESC, segment.start"

            let sql = """
                SELECT segment.id AS segmentId, segment.recordingId AS recordingId,
                       recording.title AS recordingTitle, speaker.displayName AS speakerName,
                       speaker.isNamed AS speakerIsNamed, speaker.colorIndex AS speakerColorIndex,
                       segment.start AS start, \(snippet) AS snippet
                \(source)
                \(whereClause)
                ORDER BY \(order)
                LIMIT ?
                """
            arguments.append(limit)

            return try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments)).map { row in
                SearchHit(
                    segmentId: row["segmentId"], recordingId: row["recordingId"],
                    recordingTitle: row["recordingTitle"],
                    speakerName: (row["speakerName"] as String?).map {
                        SpeakerNaming.resolve(
                            displayName: $0, isNamed: row["speakerIsNamed"] ?? false,
                            colorIndex: row["speakerColorIndex"] ?? 0)
                    },
                    start: row["start"], snippet: row["snippet"])
            }
        }
    }

    /// Valeurs disponibles pour alimenter les menus de filtre.
    public func filterOptions() throws -> (languages: [String], speakers: [String]) {
        try database.read { db in
            let languages = try String.fetchAll(
                db, sql: "SELECT DISTINCT language FROM recording WHERE language IS NOT NULL ORDER BY language")
            let speakers = try String.fetchAll(
                db,
                sql: "SELECT DISTINCT displayName FROM speaker WHERE isNamed = 1 ORDER BY displayName")
            return (languages, speakers)
        }
    }

    // MARK: - Annotations et chapitres (EDI-08, EDI-09)

    @discardableResult
    public func addAnnotation(_ annotation: Annotation) throws -> Annotation {
        try database.write { db in
            var value = annotation
            try value.insert(db)
            return value
        }
    }

    public func updateAnnotation(_ annotation: Annotation) throws {
        try database.write { db in try annotation.update(db) }
    }

    public func deleteAnnotation(id: Int64) throws {
        try database.write { db in _ = try Annotation.deleteOne(db, key: id) }
    }

    public func annotations(recordingId: Int64, kind: AnnotationKind? = nil) throws -> [Annotation] {
        try database.read { db in
            var request = Annotation.filter(Column("recordingId") == recordingId)
            if let kind { request = request.filter(Column("kind") == kind.rawValue) }
            return try request.order(Column("start")).fetchAll(db)
        }
    }

    /// EDI-09 · Découpage automatique en chapitres : on coupe sur les silences les plus longs
    /// afin d'obtenir des sections d'une durée cible.
    @discardableResult
    public func generateChapters(recordingId: Int64, targetDuration: Double = 300) throws
        -> [Annotation]
    {
        let document = try loadDocument(recordingId: recordingId)
        guard let document, document.segments.count > 1 else { return [] }

        var gaps: [(index: Int, gap: Double)] = []
        for index in 1..<document.segments.count {
            let gap = document.segments[index].start - document.segments[index - 1].end
            gaps.append((index, gap))
        }
        let desiredCount = max(1, Int((document.duration / targetDuration).rounded())) - 1
        guard desiredCount > 0 else { return [] }

        let cuts = gaps.sorted { $0.gap > $1.gap }.prefix(desiredCount)
            .map { document.segments[$0.index].start }
            .sorted()

        try database.write { db in
            _ = try Annotation
                .filter(Column("recordingId") == recordingId && Column("kind") == AnnotationKind.chapter.rawValue)
                .deleteAll(db)
        }

        var created: [Annotation] = []
        let starts = [0.0] + cuts
        for (index, start) in starts.enumerated() {
            let end = index + 1 < starts.count ? starts[index + 1] : document.duration
            // Le titre reste du contenu, tiré du transcript. Un libellé de repli traduit
            // serait figé en base dans la langue de l'interface du jour, au milieu de titres
            // dans la langue du fichier, et n'en bougerait plus. Les appelants composent le
            // leur à l'affichage, à partir du rang du chapitre.
            let title = document.segments.first { $0.start >= start }?.text.prefix(60) ?? ""
            created.append(
                try addAnnotation(
                    Annotation(
                        recordingId: recordingId, kind: .chapter, start: start, end: end,
                        text: String(title))))
        }
        return created
    }

    // MARK: - Confidentialité (PRI-03, PRI-04)

    /// Supprime les audios normalisés plus anciens que la durée donnée, en gardant les textes.
    @discardableResult
    public func purgeAudio(olderThan days: Int, workspace: Workspace) throws -> Int {
        guard days > 0 else { return 0 }
        let limit = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
        let candidates = try database.read { db in
            try Recording
                .filter(Column("importedAt") < limit && Column("normalizedAudioPath") != nil)
                .fetchAll(db)
        }
        for recording in candidates {
            guard let id = recording.id else { continue }
            try discardAudio(recordingId: id, workspace: workspace)
        }
        return candidates.count
    }

    /// PRI-04 · Rassemble tout ce que la base contient au sujet d'une personne.
    public func exportPersonalData(personId: Int64) throws -> Data {
        let payload = try database.read { db -> [String: Any] in
            guard let person = try Person.fetchOne(db, key: personId) else { return [:] }
            let speakers = try Speaker.filter(Column("personId") == personId).fetchAll(db)
            let embeddings = try VoiceEmbedding.filter(Column("personId") == personId).fetchAll(db)

            var appearances: [[String: Any]] = []
            for speaker in speakers {
                guard let speakerId = speaker.id else { continue }
                let segments = try Segment.filter(Column("speakerId") == speakerId)
                    .order(Column("start")).fetchAll(db)
                let recording = try Recording.fetchOne(db, key: speaker.recordingId)
                appearances.append([
                    "recording": recording?.title ?? "",
                    "sourcePath": recording?.sourcePath ?? "",
                    "importedAt": ISO8601DateFormatter().string(
                        from: recording?.importedAt ?? Date()),
                    "speakingTime": speaker.speakingTime,
                    "segments": segments.map {
                        ["start": $0.start, "end": $0.end, "text": $0.text] as [String: Any]
                    },
                ])
            }

            return [
                "person": [
                    "name": person.name,
                    "notes": person.notes ?? "",
                    "createdAt": ISO8601DateFormatter().string(from: person.createdAt),
                ],
                "voiceEmbeddings": embeddings.map {
                    [
                        "createdAt": ISO8601DateFormatter().string(from: $0.createdAt),
                        "dimensions": $0.floats.count,
                        "sourceRecordingId": $0.sourceRecordingId ?? 0,
                    ] as [String: Any]
                },
                "appearances": appearances,
            ]
        }
        return try JSONSerialization.data(
            withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
    }
}
