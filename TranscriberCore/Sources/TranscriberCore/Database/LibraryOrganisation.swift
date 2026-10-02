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

    /// L'arborescence à plat, dans l'ordre d'affichage.
    ///
    /// « Déplacer vers » et le filtre de la recherche ne parcouraient que les dossiers racine :
    /// un sous-dossier n'y était jamais proposé. Une liste à plat avec sa profondeur et son
    /// chemin remplit un menu ou un sélecteur sans rien perdre de l'arborescence.
    public static func flattened(_ nodes: [FolderNode]) -> [FolderEntry] {
        var result: [FolderEntry] = []
        func visit(_ nodes: [FolderNode], path: [String]) {
            for node in nodes {
                let nodePath = path + [node.name]
                result.append(FolderEntry(folder: node.folder, depth: path.count, path: nodePath))
                visit(node.children, path: nodePath)
            }
        }
        visit(nodes, path: [])
        return result
    }
}

/// Un dossier dans la liste à plat de l'arborescence.
public struct FolderEntry: Sendable, Hashable, Identifiable {
    public let folder: Folder
    /// Zéro pour un dossier racine.
    public let depth: Int
    /// Noms des dossiers de la racine jusqu'à celui-ci compris.
    public let path: [String]

    public var id: Int64 { folder.id ?? 0 }
}

/// Critères de recherche combinés (ORG-05).
public struct SearchFilters: Sendable, Hashable {
    public var query: String = ""
    public var folderId: Int64?
    /// Le filtre de dossier couvre ses sous-dossiers, comme une recherche du Finder dans un
    /// dossier : filtrer sur « Clients » ne trouvait rien quand tout était rangé dans
    /// « Clients ▸ Client A ».
    public var includesSubfolders = true
    public var tagIds: Set<Int64> = []
    public var speakerName: String?
    public var personId: Int64?
    public var language: String?
    public var importedAfter: Date?
    public var importedBefore: Date?
    /// Période de prise de son, bornes comprises : la date d'enregistrement quand on la
    /// connaît, sinon la date d'import, comme dans la bibliothèque.
    public var periodStart: Date?
    public var periodEnd: Date?
    public var minimumDuration: Double?
    public var maximumDuration: Double?
    /// Passages incertains qui restent à relire : un passage relu n'y figure plus.
    public var onlyLowConfidence = false

    public static let empty = SearchFilters()

    public init() {}

    public var isEmpty: Bool {
        query.trimmingCharacters(in: .whitespaces).isEmpty && folderId == nil && tagIds.isEmpty
            && speakerName == nil && personId == nil && language == nil && importedAfter == nil
            && importedBefore == nil && periodStart == nil && periodEnd == nil
            && minimumDuration == nil && maximumDuration == nil && !onlyLowConfidence
    }
}

extension SearchFilters {

    /// Vrai si la requête sera réellement cherchée dans l'index plein texte.
    ///
    /// Une lettre latine seule n'est pas cherchée, un idéogramme seul l'est. L'interface peut
    /// ainsi demander un caractère de plus au lieu d'annoncer « aucun passage ne correspond »
    /// pour une recherche qui n'a pas eu lieu.
    public static func isSearchable(_ query: String) -> Bool {
        FullTextTokenizer.isSearchable(query)
    }

    /// Clauses SQL communes à la recherche plein texte et à la recherche par le sens.
    ///
    /// Les deux interrogent les mêmes tables `segment`, `recording` et `speaker` : sans ce
    /// partage, la recherche par le sens ignorait les filtres affichés à l'écran et
    /// rapportait des passages venus de dossiers que l'utilisateur avait écartés.
    public func sqlRestriction() -> (clauses: [String], arguments: [any DatabaseValueConvertible]) {
        var (clauses, arguments) = recordingRestriction()
        if let speakerName {
            clauses.append("speaker.displayName = ?")
            arguments.append(speakerName)
        }
        if let personId {
            clauses.append("speaker.personId = ?")
            arguments.append(personId)
        }
        if onlyLowConfidence {
            clauses.append(
                "(segment.isReviewed = 0 AND (segment.averageConfidence < 0.6 OR segment.speakerQuality < 0.5))"
            )
        }
        return (clauses, arguments)
    }

    /// Clauses qui ne portent que sur l'enregistrement : dossier, étiquettes, langue, dates,
    /// durée. Elles servent aussi à la recherche par titre, qui ne lit aucun segment.
    func recordingRestriction() -> (clauses: [String], arguments: [any DatabaseValueConvertible]) {
        var clauses: [String] = []
        var arguments: [any DatabaseValueConvertible] = []
        if let folderId {
            if includesSubfolders {
                // UNION et non UNION ALL : une arborescence abîmée qui formerait une boucle
                // s'arrête d'elle-même au lieu de tourner sans fin.
                clauses.append(
                    """
                    recording.folderId IN (WITH RECURSIVE subtree(id) AS (
                        SELECT ? UNION SELECT folder.id FROM folder JOIN subtree ON folder.parentId = subtree.id
                    ) SELECT id FROM subtree)
                    """)
            } else {
                clauses.append("recording.folderId = ?")
            }
            arguments.append(folderId)
        }
        if !tagIds.isEmpty {
            let placeholders = tagIds.map { _ in "?" }.joined(separator: ",")
            clauses.append(
                "recording.id IN (SELECT recordingId FROM recordingTag WHERE tagId IN (\(placeholders)))"
            )
            arguments.append(contentsOf: tagIds.sorted().map { $0 as any DatabaseValueConvertible })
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
        if let periodStart {
            clauses.append("COALESCE(recording.recordedAt, recording.importedAt) >= ?")
            arguments.append(periodStart)
        }
        if let periodEnd {
            clauses.append("COALESCE(recording.recordedAt, recording.importedAt) <= ?")
            arguments.append(periodEnd)
        }
        if let minimumDuration {
            clauses.append("recording.duration >= ?")
            arguments.append(minimumDuration)
        }
        if let maximumDuration {
            clauses.append("recording.duration <= ?")
            arguments.append(maximumDuration)
        }
        return (clauses, arguments)
    }
}

/// Ce que la suppression d'un dossier toucherait, pour le dire avant de la faire.
public struct FolderDeletionImpact: Sendable, Hashable {
    /// Sous-dossiers, à toutes les profondeurs.
    public let subfolderCount: Int
    /// Enregistrements rangés directement dans le dossier.
    public let recordingCount: Int
    /// Enregistrements rangés dans ses sous-dossiers.
    public let nestedRecordingCount: Int
}

/// Sort du contenu d'un dossier supprimé.
public enum FolderDeletionMode: Sendable, Hashable {
    /// Sous-dossiers et enregistrements remontent d'un cran, à la place du dossier : rien
    /// n'est perdu du classement.
    case keepContents
    /// Les sous-dossiers disparaissent aussi ; tous les enregistrements de l'arborescence
    /// rejoignent le dossier parent.
    case deleteSubfolders
}

/// De quoi défaire la suppression d'un dossier.
public struct FolderDeletion: Sendable, Hashable {
    /// Dossiers supprimés, chaque parent avant ses enfants.
    let folders: [Folder]
    /// Dossier parent qu'avait chaque sous-dossier remonté.
    let parents: [Int64: Int64?]
    /// Dossier qu'avait chaque enregistrement déplacé.
    let placements: [Int64: Int64?]

    /// Vrai quand la suppression n'a rien fait.
    public var isEmpty: Bool { folders.isEmpty }
}

/// Présence d'une étiquette sur une sélection d'enregistrements, comme l'état d'une case à
/// cocher.
public enum TagMembership: Sendable, Hashable {
    case off
    /// Posée sur une partie de la sélection seulement : un menu l'affiche en état mixte.
    case mixed
    case on
}

extension LibraryStore {

    // MARK: - Dossiers (ORG-02)

    /// Arborescence complète, avec le nombre d'enregistrements par dossier.
    public func folderTree() throws -> [FolderNode] {
        try database.read { db in
            // Même ordre que `allFolders()`, celui du Finder, à chaque niveau de l'arbre.
            let folders = try Folder.order(
                Column("name").collating(.localizedStandardCompare), Column("id")
            ).fetchAll(db)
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

    /// Supprime un dossier en faisant remonter son contenu d'un cran.
    ///
    /// La cascade emportait toute la sous-arborescence et renvoyait ses enregistrements à la
    /// racine, sans confirmation ni trace du classement perdu.
    public func deleteFolder(id: Int64) throws {
        try deleteFolder(id: id, mode: .keepContents)
    }

    /// Ce que la suppression d'un dossier toucherait.
    public func folderDeletionImpact(id: Int64) throws -> FolderDeletionImpact {
        try database.read { db in
            let descendants = try Self.descendants(db, of: id).compactMap(\.id)
            let direct = try Recording.filter(Column("folderId") == id).fetchCount(db)
            let nested = try Recording.filter(descendants.contains(Column("folderId"))).fetchCount(db)
            return FolderDeletionImpact(
                subfolderCount: descendants.count, recordingCount: direct,
                nestedRecordingCount: nested)
        }
    }

    /// Supprime un dossier et rend de quoi défaire la suppression.
    @discardableResult
    public func deleteFolder(id: Int64, mode: FolderDeletionMode) throws -> FolderDeletion {
        try database.write { db in
            guard let folder = try Folder.fetchOne(db, key: id) else {
                return FolderDeletion(folders: [], parents: [:], placements: [:])
            }
            let descendants = try Self.descendants(db, of: id)
            let removed: [Folder]
            var parents: [Int64: Int64?] = [:]
            switch mode {
            case .keepContents:
                removed = [folder]
                for child in descendants where child.parentId == id {
                    if let childId = child.id { parents[childId] = id }
                }
            case .deleteSubfolders:
                removed = [folder] + descendants
            }
            let removedIds = removed.compactMap(\.id)
            var placements: [Int64: Int64?] = [:]
            for row in try Row.fetchAll(
                db,
                sql: """
                    SELECT id, folderId FROM recording
                     WHERE folderId IN (\(removedIds.map { _ in "?" }.joined(separator: ",")))
                    """,
                arguments: StatementArguments(removedIds))
            {
                placements.updateValue(row["folderId"], forKey: row["id"])
            }
            // Écritures colonne par colonne : réécrire des lignes entières d'enregistrement
            // effacerait ce que le traitement y écrit au même moment.
            for childId in parents.keys {
                try db.execute(
                    sql: "UPDATE folder SET parentId = ? WHERE id = ?",
                    arguments: [folder.parentId, childId])
            }
            for recordingId in placements.keys {
                try db.execute(
                    sql: "UPDATE recording SET folderId = ? WHERE id = ?",
                    arguments: [folder.parentId, recordingId])
            }
            try Folder.deleteAll(db, keys: removedIds)
            return FolderDeletion(folders: removed, parents: parents, placements: placements)
        }
    }

    /// Défait la suppression d'un dossier : dossiers, sous-dossiers et classement.
    public func restoreFolders(_ deletion: FolderDeletion) throws {
        guard !deletion.isEmpty else { return }
        try database.write { db in
            for var folder in deletion.folders {
                guard let id = folder.id, try !Folder.exists(db, key: id) else { continue }
                if let parentId = folder.parentId, try !Folder.exists(db, key: parentId) {
                    folder.parentId = nil
                }
                try folder.insert(db)
            }
            for (childId, parentId) in deletion.parents {
                try db.execute(
                    sql: "UPDATE folder SET parentId = ? WHERE id = ?", arguments: [parentId, childId])
            }
            for (recordingId, folderId) in deletion.placements {
                if let folderId, try !Folder.exists(db, key: folderId) { continue }
                try db.execute(
                    sql: "UPDATE recording SET folderId = ? WHERE id = ?",
                    arguments: [folderId, recordingId])
            }
        }
    }

    /// Sous-dossiers d'un dossier à toutes les profondeurs, chaque parent avant ses enfants.
    private static func descendants(_ db: Database, of id: Int64) throws -> [Folder] {
        let all = try Folder.fetchAll(db)
        let children = Dictionary(grouping: all, by: \.parentId)
        var result: [Folder] = []
        var queue: [Int64] = [id]
        var seen: Set<Int64> = [id]
        while !queue.isEmpty {
            let current = queue.removeFirst()
            for child in children[current] ?? [] {
                guard let childId = child.id, seen.insert(childId).inserted else { continue }
                result.append(child)
                queue.append(childId)
            }
        }
        return result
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

    /// Pose une étiquette sur des enregistrements, sans toucher à leurs autres étiquettes.
    public func addTag(_ tagId: Int64, to recordingIds: [Int64]) throws {
        guard !recordingIds.isEmpty else { return }
        try database.write { db in
            for recordingId in recordingIds {
                try db.execute(
                    sql: "INSERT OR IGNORE INTO recordingTag (recordingId, tagId) VALUES (?, ?)",
                    arguments: [recordingId, tagId])
            }
        }
    }

    /// Retire une étiquette de certains enregistrements seulement.
    ///
    /// Seule la suppression de l'étiquette existait, qui la retirait de tous les fichiers :
    /// une erreur d'étiquetage sur un seul fichier ne se corrigeait qu'en la reposant à la
    /// main sur tous les autres.
    public func removeTag(_ tagId: Int64, from recordingIds: [Int64]) throws {
        guard !recordingIds.isEmpty else { return }
        try database.write { db in
            let placeholders = recordingIds.map { _ in "?" }.joined(separator: ",")
            try db.execute(
                sql: "DELETE FROM recordingTag WHERE tagId = ? AND recordingId IN (\(placeholders))",
                arguments: StatementArguments([tagId] + recordingIds))
        }
    }

    /// Présence de chaque étiquette sur une sélection, pour cocher un menu.
    public func tagMembership(of recordingIds: [Int64]) throws -> [Int64: TagMembership] {
        let selection = Set(recordingIds)
        return try database.read { db in
            var counts: [Int64: Int] = [:]
            if !selection.isEmpty {
                let placeholders = selection.map { _ in "?" }.joined(separator: ",")
                for row in try Row.fetchAll(
                    db,
                    sql: """
                        SELECT tagId, COUNT(*) AS n FROM recordingTag
                         WHERE recordingId IN (\(placeholders)) GROUP BY tagId
                        """,
                    arguments: StatementArguments(Array(selection)))
                {
                    counts[row["tagId"]] = row["n"]
                }
            }
            var result: [Int64: TagMembership] = [:]
            for tagId in try Int64.fetchAll(db, sql: "SELECT id FROM tag") {
                let count = counts[tagId] ?? 0
                result[tagId] = count == 0 ? .off : (count == selection.count ? .on : .mixed)
            }
            return result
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
                     ORDER BY tag.name COLLATE \(DatabaseCollation.localizedStandardCompare.name), tag.id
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
                      FROM tag
                     ORDER BY tag.name COLLATE \(DatabaseCollation.localizedStandardCompare.name), tag.id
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
            if FullTextTokenizer.isSearchable(trimmed),
                let pattern = FTS5Pattern(matchingAllPrefixesIn: trimmed)
            {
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
            let length = FullTextTokenizer.snippetLength(for: trimmed)
            let snippet =
                usesFullText
                ? "snippet(segment_ft, 0, '⟦', '⟧', '…', \(length))" : "substr(segment.text, 1, 220)"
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

    /// Enregistrements dont le titre contient la requête, avec les mêmes filtres que la
    /// recherche dans les passages.
    ///
    /// Le titre était indexé sans jamais produire de résultat : taper le nom donné à un
    /// fichier répondait « aucun passage ne correspond » dès que ce mot n'était pas prononcé.
    /// Le titre trouvé revient surligné dans `snippet`.
    public func searchTitles(filters: SearchFilters, limit: Int = 50) throws -> [NoteHit] {
        let trimmed = filters.query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Un passage incertain se situe dans l'audio ; un titre, non.
        guard !filters.onlyLowConfidence, FullTextTokenizer.isSearchable(trimmed),
            let pattern = FTS5Pattern(matchingAllPrefixesIn: trimmed)
        else { return [] }

        return try database.read { db in
            var clauses = ["recording_ft MATCH ?"]
            var arguments: [any DatabaseValueConvertible] = ["title : (\(pattern.rawPattern))"]
            let restriction = filters.recordingRestriction()
            clauses.append(contentsOf: restriction.clauses)
            arguments.append(contentsOf: restriction.arguments)
            if let speakerName = filters.speakerName {
                clauses.append(
                    "EXISTS (SELECT 1 FROM speaker WHERE speaker.recordingId = recording.id AND speaker.displayName = ?)"
                )
                arguments.append(speakerName)
            }
            if let personId = filters.personId {
                clauses.append(
                    "EXISTS (SELECT 1 FROM speaker WHERE speaker.recordingId = recording.id AND speaker.personId = ?)"
                )
                arguments.append(personId)
            }
            arguments.append(limit)
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT recording.id AS recordingId, recording.title AS recordingTitle,
                           highlight(recording_ft, 0, '⟦', '⟧') AS snippet
                      FROM recording_ft
                      JOIN recording ON recording.rowid = recording_ft.rowid
                     WHERE \(clauses.joined(separator: " AND "))
                     ORDER BY bm25(recording_ft) LIMIT ?
                    """,
                arguments: StatementArguments(arguments))
            return rows.map { row in
                NoteHit(
                    recordingId: row["recordingId"], recordingTitle: row["recordingTitle"],
                    snippet: row["snippet"])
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

    /// Nombre de chapitres d'un enregistrement, pour confirmer avant de les remplacer.
    public func chapterCount(recordingId: Int64) throws -> Int {
        try database.read { db in
            try Annotation
                .filter(Column("recordingId") == recordingId && Column("kind") == AnnotationKind.chapter.rawValue)
                .fetchCount(db)
        }
    }

    /// EDI-09 · Découpage automatique en chapitres, à la place de ceux qui existent.
    ///
    /// Version sans annulation, pour la ligne de commande ; l'éditeur passe par
    /// `SpeakerOperations.generateChapters`, qui rend les chapitres remplacés à l'annulation.
    @discardableResult
    public func generateChapters(recordingId: Int64, targetDuration: Double = 300) throws
        -> [Annotation]
    {
        guard let document = try loadDocument(recordingId: recordingId) else { return [] }
        let plan = try ChapterPlanner.plan(document, targetDuration: targetDuration)
        return try database.write { db in
            _ = try Annotation
                .filter(Column("recordingId") == recordingId && Column("kind") == AnnotationKind.chapter.rawValue)
                .deleteAll(db)
            return try plan.map { chapter in
                var annotation = Annotation(
                    recordingId: recordingId, kind: .chapter, start: chapter.start,
                    end: chapter.end, text: chapter.title)
                try annotation.insert(db)
                return annotation
            }
        }
    }

    // MARK: - Confidentialité (PRI-03, PRI-04)

    /// Supprime les copies de travail de l'audio plus anciennes que la durée donnée.
    ///
    /// - Returns: le nombre d'enregistrements dont l'audio a été retiré.
    @discardableResult
    public func purgeAudio(olderThan days: Int, workspace: Workspace) throws -> Int {
        try applyAudioRetention(days: days, workspace: workspace).recordingIds.count
    }

    /// Applique la durée de conservation de l'audio choisie dans les réglages.
    ///
    /// À appeler au lancement puis à intervalle régulier : le réglage n'était appliqué que par
    /// le bouton « Appliquer maintenant », et qui avait réglé trente jours gardait l'audio de
    /// ses entretiens indéfiniment. Un fichier en attente ou en cours de traitement est laissé
    /// de côté : le traitement lit cet audio.
    ///
    /// - Parameter includingCapturedOriginals: par défaut, seules les copies de travail partent,
    ///   comme l'annonce la légende du réglage ; l'original d'un enregistrement fait avec
    ///   l'application est sa seule trace. À vrai, ces originaux partent aussi, y compris ceux
    ///   dont la copie de travail avait déjà été retirée. Un fichier importé n'est jamais touché.
    @discardableResult
    public func applyAudioRetention(
        days: Int, workspace: Workspace, includingCapturedOriginals: Bool = false,
        now: Date = Date()
    ) throws -> AudioRetentionReport {
        guard days > 0 else { return AudioRetentionReport(recordingIds: [], freedBytes: 0) }
        let limit = Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now
        let busy = [RecordingStatus.pending.rawValue, RecordingStatus.processing.rawValue]
        let candidates = try database.read { db in
            try Recording
                .filter(Column("importedAt") < limit)
                .filter(!busy.contains(Column("status")))
                .fetchAll(db)
        }
        .filter { recording in
            recording.normalizedAudioPath != nil
                || (includingCapturedOriginals && workspace.ownsCapture(at: recording.sourcePath)
                    && FileManager.default.fileExists(atPath: recording.sourcePath))
        }
        var purged: [Int64] = []
        var freed: Int64 = 0
        for recording in candidates {
            guard let id = recording.id else { continue }
            freed += try discardAudioFreeingSpace(
                recordingId: id, workspace: workspace,
                includingCapturedOriginal: includingCapturedOriginals)
            purged.append(id)
        }
        return AudioRetentionReport(recordingIds: purged, freedBytes: freed)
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

/// Bilan d'un passage de la rétention de l'audio.
public struct AudioRetentionReport: Sendable, Hashable {
    /// Enregistrements dont l'audio a été retiré : les copies de travail, et l'original des
    /// captures quand il a été demandé.
    public let recordingIds: [Int64]
    public let freedBytes: Int64
}

/// Découpage d'un enregistrement en chapitres (EDI-09).
enum ChapterPlanner {

    struct Chapter: Sendable, Hashable {
        var start: Double
        var end: Double
        var title: String
    }

    /// Durée sous laquelle un chapitre ne découpe plus rien d'utile.
    static let minimumChapterLength: Double = 90
    /// Longueur d'un titre tiré de la transcription.
    static let titleLimit = 60

    /// Chapitres d'une durée proche de la cible, coupés sur les silences.
    ///
    /// Sous 7 min 30, rien n'était créé et rien n'était dit ; au-delà, les coupes tombaient
    /// sur les plus longs silences sans regarder la durée visée, d'où un premier chapitre
    /// d'une minute suivi d'un second qui couvrait tout. Chaque coupe se cherche désormais
    /// près de sa position idéale : le plus long silence dans une fenêtre de 20 % d'un
    /// chapitre autour d'elle, sinon la frontière de segment la plus proche.
    static func plan(_ document: TranscriptDocument, targetDuration: Double) throws -> [Chapter] {
        let duration = document.duration
        let segments = document.segments
        let wanted = max(2, Int((duration / max(targetDuration, 1)).rounded()))
        let count = min(wanted, Int(duration / minimumChapterLength))
        guard count >= 2 else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "library.chaptersTooShort", bundle: .module,
                    value: "the recording is too short to be split into chapters (at least 3 minutes)",
                    comment: ""))
        }
        guard segments.count >= 2 else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "library.chaptersTooFewPassages", bundle: .module,
                    value: "the transcript has too few passages to be split into chapters",
                    comment: ""))
        }

        let boundaries = (1..<segments.count).map { index in
            (time: segments[index].start, gap: segments[index].start - segments[index - 1].end)
        }
        let length = duration / Double(count)
        var cuts: [Double] = []
        var lastCut = 0.0
        for rank in 1..<count {
            let ideal = length * Double(rank)
            let window = length * 0.2
            let open = boundaries.filter { $0.time > lastCut && $0.time < duration }
            let near = open.filter { abs($0.time - ideal) <= window }
            let chosen =
                near.max { lhs, rhs in
                    (lhs.gap, -abs(lhs.time - ideal)) < (rhs.gap, -abs(rhs.time - ideal))
                } ?? open.min { abs($0.time - ideal) < abs($1.time - ideal) }
            guard let cut = chosen?.time else { continue }
            cuts.append(cut)
            lastCut = cut
        }

        let starts = [0.0] + cuts
        return starts.enumerated().map { index, start in
            let end = index + 1 < starts.count ? starts[index + 1] : duration
            // Le titre reste du contenu, tiré du transcript. Un libellé de repli traduit
            // serait figé en base dans la langue de l'interface du jour, au milieu de titres
            // dans la langue du fichier, et n'en bougerait plus. Les appelants composent le
            // leur à l'affichage, à partir du rang du chapitre.
            let text = segments.first { $0.start >= start }?.text ?? ""
            return Chapter(start: start, end: end, title: shortened(text))
        }
    }

    /// Titre coupé à la fin d'un mot : « …des orientations budgétaires plurian » se lisait
    /// comme un texte abîmé. Une écriture sans espaces se coupe à la limite.
    static func shortened(_ text: String) -> String {
        let flattened = text.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard flattened.count > titleLimit else { return flattened }
        var cut = String(flattened.prefix(titleLimit))
        if let space = cut.lastIndex(of: " "),
            cut.distance(from: cut.startIndex, to: space) > titleLimit / 3
        {
            cut = String(cut[..<space])
        }
        let trimmed = cut.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: ",;:"))
        return trimmed + "…"
    }
}
