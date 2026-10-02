import Foundation
import GRDB

/// Lectures et écritures propres au traitement et à sa file.
///
/// Comme `updateProcessingState`, elles ne touchent qu'aux colonnes qu'elles concernent :
/// l'utilisateur continue d'écrire sur la même ligne pendant un traitement.
extension LibraryStore {

    /// Écrit le seuil de regroupement et le nombre de locuteurs propres à un enregistrement.
    ///
    /// Ces deux colonnes n'étaient écrites nulle part : la feuille de relance de la
    /// diarisation se rouvrait sur le réglage général, et un nombre de locuteurs imposé un
    /// jour l'emportait encore sur un « automatique » choisi ensuite.
    func updateDiarizationOverrides(
        recordingId: Int64, clusteringThreshold: Double?, forcedSpeakerCount: Int?
    ) throws {
        try database.write { db in
            try db.execute(
                sql: "UPDATE recording SET clusteringThreshold = ?, forcedSpeakerCount = ? WHERE id = ?",
                arguments: [clusteringThreshold, forcedSpeakerCount, recordingId])
        }
    }

    /// Locuteurs et segments d'un enregistrement, sans les mots : de quoi savoir qui parlait
    /// quand, à moindre coût sur un fichier de trois heures.
    func transcriptLayout(recordingId: Int64) throws -> (speakers: [Speaker], segments: [Segment]) {
        try database.read { db in
            let speakers = try Speaker.filter(Column("recordingId") == recordingId).fetchAll(db)
            let segments = try Segment
                .filter(Column("recordingId") == recordingId)
                .order(Column("orderIndex"))
                .fetchAll(db)
            return (speakers, segments)
        }
    }

    /// Enregistrement qui porte déjà une transcription, du moins des segments.
    func hasTranscript(recordingId: Int64) throws -> Bool {
        try database.read { db in
            try Segment.filter(Column("recordingId") == recordingId).fetchCount(db) > 0
        }
    }

    // MARK: - File persistée

    /// Ligne de la table `queuedJob`.
    struct QueuedJobRow: Sendable {
        let recordingId: Int64
        let kind: JobKind
        let rank: Int
        let options: ProcessingOptions?
        let diarizationChoice: DiarizationOptions?
    }

    /// Contenu de la colonne `options` : les options du travail, et les réglages choisis dans
    /// la feuille de relance de la diarisation, qu'une reprise après fermeture perdait sinon.
    /// Une ligne écrite avec les seules options se relit encore.
    private struct QueuedJobPayload: Codable {
        let options: ProcessingOptions
        let diarizationChoice: DiarizationOptions?
    }

    /// Inscrit ou réinscrit un travail en file, en dernière position.
    func saveQueuedJob(
        recordingId: Int64, kind: JobKind, options: ProcessingOptions,
        diarizationChoice: DiarizationOptions? = nil
    ) throws {
        let payload = try? JSONEncoder().encode(
            QueuedJobPayload(options: options, diarizationChoice: diarizationChoice))
        try database.write { db in
            let last = try Int.fetchOne(db, sql: "SELECT MAX(rank) FROM queuedJob") ?? 0
            try db.execute(
                sql: """
                    INSERT INTO queuedJob (recordingId, kind, rank, options, enqueuedAt)
                    VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(recordingId) DO UPDATE SET
                        kind = excluded.kind, rank = excluded.rank,
                        options = excluded.options, enqueuedAt = excluded.enqueuedAt
                    """,
                arguments: [recordingId, kind.rawValue, last + 1, payload, Date()])
        }
    }

    func removeQueuedJobs(_ recordingIds: [Int64]) throws {
        guard !recordingIds.isEmpty else { return }
        try database.write { db in
            for id in recordingIds {
                try db.execute(sql: "DELETE FROM queuedJob WHERE recordingId = ?", arguments: [id])
            }
        }
    }

    /// Réécrit l'ordre de la file d'après la liste reçue.
    func reorderQueuedJobs(_ recordingIds: [Int64]) throws {
        try database.write { db in
            for (rank, id) in recordingIds.enumerated() {
                try db.execute(
                    sql: "UPDATE queuedJob SET rank = ? WHERE recordingId = ?",
                    arguments: [rank + 1, id])
            }
        }
    }

    func queuedJobs() throws -> [QueuedJobRow] {
        try database.read { db in
            try Row.fetchAll(
                db, sql: "SELECT recordingId, kind, rank, options FROM queuedJob ORDER BY rank"
            ).map { row in
                let data: Data? = row["options"]
                let decoder = JSONDecoder()
                let payload = data.flatMap { try? decoder.decode(QueuedJobPayload.self, from: $0) }
                return QueuedJobRow(
                    recordingId: row["recordingId"],
                    kind: JobKind(rawValue: row["kind"]) ?? .transcription,
                    rank: row["rank"],
                    options: payload?.options
                        ?? data.flatMap { try? decoder.decode(ProcessingOptions.self, from: $0) },
                    diarizationChoice: payload?.diarizationChoice)
            }
        }
    }
}
