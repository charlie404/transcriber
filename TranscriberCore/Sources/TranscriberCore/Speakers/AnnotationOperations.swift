import Foundation
import GRDB

/// Repères, commentaires et chapitres, en version annulable (EDI-08, EDI-09).
///
/// Les mêmes écritures existent sur `LibraryStore` pour la ligne de commande. Celles-ci rendent
/// un jeton d'annulation : « Effacer les chapitres », ou une régénération qui écrase des titres
/// retouchés, ne se défaisaient pas.
extension SpeakerOperations {

    /// Ajoute un repère et rend la ligne créée avec le jeton qui la retire.
    @discardableResult
    public func addAnnotation(_ annotation: Annotation) throws
        -> (annotation: Annotation, undo: UndoToken)
    {
        try store.database.write { db in
            var created = annotation
            created.id = nil
            let token = try Self.capture(db, keys: RowKeys()) { keys in
                try created.insert(db)
                if let id = created.id { keys.annotations.insert(id) }
            }
            return (created, token)
        }
    }

    @discardableResult
    public func updateAnnotation(_ annotation: Annotation) throws -> UndoToken {
        guard let id = annotation.id else { throw annotationNotFound(nil) }
        return try store.database.write { db in
            guard let stored = try Annotation.fetchOne(db, key: id) else {
                throw annotationNotFound(id)
            }
            guard stored != annotation else { return UndoToken.empty }
            return try Self.capture(db, keys: RowKeys(annotations: [id])) { _ in
                try annotation.update(db)
            }
        }
    }

    @discardableResult
    public func deleteAnnotation(id: Int64) throws -> UndoToken {
        try store.database.write { db in
            guard try Annotation.exists(db, key: id) else { throw annotationNotFound(id) }
            return try Self.capture(db, keys: RowKeys(annotations: [id])) { _ in
                _ = try Annotation.deleteOne(db, key: id)
            }
        }
    }

    /// Découpe l'enregistrement en chapitres, à la place de ceux qui existent.
    ///
    /// Les chapitres remplacés, titres retouchés compris, reviennent par l'annulation.
    @discardableResult
    public func generateChapters(recordingId: Int64, targetDuration: Double = 300) throws
        -> (chapters: [Annotation], undo: UndoToken)
    {
        guard let document = try store.loadDocument(recordingId: recordingId) else {
            throw TranscriberError.notFound(
                detail(
                    localized: String(
                        format: NSLocalizedString(
                            "pipeline.recordingNotFound", bundle: .module, value: "recording %lld",
                            comment: ""), recordingId),
                    english: "recording \(recordingId)"))
        }
        let plan = try ChapterPlanner.plan(document, targetDuration: targetDuration)
        return try store.database.write { db in
            let existing = try Self.chapterIds(db, recordingId: recordingId)
            var created: [Annotation] = []
            let token = try Self.capture(db, keys: RowKeys(annotations: existing)) { keys in
                try Annotation.deleteAll(db, keys: existing)
                for chapter in plan {
                    var annotation = Annotation(
                        recordingId: recordingId, kind: .chapter, start: chapter.start,
                        end: chapter.end, text: chapter.title)
                    try annotation.insert(db)
                    if let id = annotation.id { keys.annotations.insert(id) }
                    created.append(annotation)
                }
            }
            return (created, token)
        }
    }

    @discardableResult
    public func clearChapters(recordingId: Int64) throws -> UndoToken {
        try store.database.write { db in
            let existing = try Self.chapterIds(db, recordingId: recordingId)
            guard !existing.isEmpty else { return UndoToken.empty }
            return try Self.capture(db, keys: RowKeys(annotations: existing)) { _ in
                try Annotation.deleteAll(db, keys: existing)
            }
        }
    }

    private static func chapterIds(_ db: Database, recordingId: Int64) throws -> Set<Int64> {
        Set(
            try Int64.fetchAll(
                db,
                sql: "SELECT id FROM annotation WHERE recordingId = ? AND kind = ?",
                arguments: [recordingId, AnnotationKind.chapter.rawValue]))
    }

    private func annotationNotFound(_ id: Int64?) -> TranscriberError {
        let number = id ?? 0
        return .notFound(
            detail(
                localized: String(
                    format: NSLocalizedString(
                        "error.subject.annotation", bundle: .module, value: "annotation %lld",
                        comment: ""), number),
                english: "annotation \(number)"))
    }
}
