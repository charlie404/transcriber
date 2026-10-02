import Foundation
import GRDB

/// Provenance de l'audio d'une sélection, pour dire dans une confirmation ce qui sera perdu.
///
/// Un fichier importé reste à sa place sur le disque de l'utilisateur quoi qu'on fasse dans
/// la bibliothèque ; l'original d'un enregistrement fait avec l'application vit dans
/// l'espace de travail, et c'est souvent la seule trace de la réunion. Les dialogues
/// disaient la même phrase dans les deux cas : « l'audio est effacé » pour un import dont
/// l'original restait, rien pour une capture dont l'original partait.
public struct AudioOwnership: Sendable, Equatable {
    /// Enregistrés ou téléchargés par l'application, dans `Recordings/`.
    public let captured: [Int64]
    /// Importés : l'original appartient à l'utilisateur et n'est jamais touché.
    public let imported: [Int64]

    public static func classify(_ recordings: [Recording], in workspace: Workspace)
        -> AudioOwnership
    {
        var captured: [Int64] = []
        var imported: [Int64] = []
        for recording in recordings {
            guard let id = recording.id else { continue }
            if workspace.ownsCapture(at: recording.sourcePath) {
                captured.append(id)
            } else {
                imported.append(id)
            }
        }
        return AudioOwnership(captured: captured, imported: imported)
    }
}

// MARK: - Corrections d'un lot avant un retraitement

extension ReprocessRules {

    /// Corrections qu'un nouveau traitement remplacerait dans un lot de fichiers.
    public struct BatchEdits: Sendable {
        /// Fichiers dont la transcription porte des corrections, dans l'ordre de la demande.
        public let correctedRecordings: [Int64]
        /// Corrections additionnées sur tout le lot, dans l'ordre de `ManualEdit.summary`.
        public let edits: [(kind: ManualEdit.Kind, count: Int)]

        public init(correctedRecordings: [Int64], edits: [(kind: ManualEdit.Kind, count: Int)]) {
            self.correctedRecordings = correctedRecordings
            self.edits = edits
        }
    }

    /// La règle du fichier seul (`editsToConfirm(recordingId:in:)`), additionnée sur un lot.
    ///
    /// La bibliothèque tenait sa propre règle, avec ses propres regroupements : le même
    /// fichier ne citait pas les mêmes corrections selon qu'on le retraitait depuis la liste
    /// ou depuis son volet. Le registre seul décide, ici comme là, et le statut n'y entre pas.
    public static func editsToConfirm(recordingIds: [Int64], in store: LibraryStore) throws
        -> BatchEdits
    {
        guard !recordingIds.isEmpty else { return BatchEdits(correctedRecordings: [], edits: []) }
        let edits = try store.database.read { db in
            try ManualEdit.filter(recordingIds.contains(Column("recordingId"))).fetchAll(db)
        }
        let corrected = Set(edits.map(\.recordingId))
        let counts = edits.reduce(into: [ManualEdit.Kind: Int]()) { $0[$1.kind, default: 0] += 1 }
        return BatchEdits(
            correctedRecordings: recordingIds.filter(corrected.contains),
            edits: ManualEdit.summary(of: counts))
    }

    /// Vrai si la demande de traitement doit être confirmée.
    ///
    /// Sans correction à perdre, elle part tout de suite. Une base qui n'a pas pu répondre
    /// (nil) compte comme des corrections possibles : on demande plutôt que de risquer le
    /// travail de relecture.
    public static func needsConfirmation(_ batch: BatchEdits?) -> Bool {
        guard let batch else { return true }
        return !batch.edits.isEmpty
    }
}

/// De quoi défaire la suppression d'une étiquette.
public struct TagDeletion: Sendable, Hashable {
    public let tag: Tag
    /// Enregistrements qui la portaient.
    public let recordingIds: [Int64]
}

extension LibraryStore {

    /// Supprime une étiquette en gardant de quoi la reposer ; nil si elle n'existe plus.
    ///
    /// La suppression la retirait de tous ses fichiers sans retour : un clic de travers
    /// obligeait à retrouver chacun d'eux pour la reposer.
    public func deleteTagKeepingUndo(id: Int64) throws -> TagDeletion? {
        try database.write { db in
            guard let tag = try Tag.fetchOne(db, key: id) else { return nil }
            let recordingIds = try Int64.fetchAll(
                db, sql: "SELECT recordingId FROM recordingTag WHERE tagId = ? ORDER BY recordingId",
                arguments: [id])
            _ = try Tag.deleteOne(db, key: id)
            return TagDeletion(tag: tag, recordingIds: recordingIds)
        }
    }

    /// Repose une étiquette supprimée sur les enregistrements qui la portaient encore.
    ///
    /// Une étiquette du même nom créée entre-temps est reprise : deux étiquettes homonymes
    /// dans la barre latérale ne se distingueraient pas. Un enregistrement supprimé depuis
    /// est ignoré.
    @discardableResult
    public func restoreTag(_ deletion: TagDeletion) throws -> Tag {
        try database.write { db in
            var tag: Tag
            if let existing = try Tag.filter(Column("name") == deletion.tag.name).fetchOne(db) {
                tag = existing
            } else {
                tag = deletion.tag
                if let id = tag.id, try Tag.exists(db, key: id) { tag.id = nil }
                try tag.insert(db)
            }
            guard let tagId = tag.id else { return tag }
            for recordingId in deletion.recordingIds {
                guard try Recording.exists(db, key: recordingId) else { continue }
                try db.execute(
                    sql: "INSERT OR IGNORE INTO recordingTag (recordingId, tagId) VALUES (?, ?)",
                    arguments: [recordingId, tagId])
            }
            return tag
        }
    }
}
