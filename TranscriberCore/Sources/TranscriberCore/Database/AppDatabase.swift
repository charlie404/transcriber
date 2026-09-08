import Foundation
import GRDB

/// Accès à la base SQLite locale (GRDB, mode WAL, FTS5).
///
/// Toute la persistance de l'application passe par ici. La base vit dans l'espace de travail
/// choisi par l'utilisateur, par défaut `~/Library/Application Support/<bundle-id>/`.
public final class AppDatabase: Sendable {

    public let writer: any DatabaseWriter

    public init(writer: any DatabaseWriter) throws {
        self.writer = writer
        try AppDatabase.migrator.migrate(writer)
    }

    /// Base sur disque, en mode WAL, résistante à une coupure brutale.
    public static func open(at url: URL) throws -> AppDatabase {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            try db.execute(sql: "PRAGMA journal_mode = WAL")
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
        }
        config.busyMode = .timeout(5)
        let pool = try DatabasePool(path: url.path, configuration: config)
        return try AppDatabase(writer: pool)
    }

    /// Base en mémoire, pour les tests.
    public static func inMemory() throws -> AppDatabase {
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
        }
        return try AppDatabase(writer: DatabaseQueue(configuration: config))
    }

    public func read<T>(_ block: @Sendable (Database) throws -> T) throws -> T {
        try writer.read(block)
    }

    public func write<T>(_ block: @Sendable (Database) throws -> T) throws -> T {
        try writer.write(block)
    }

    // MARK: - Migrations

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        #if DEBUG
        migrator.eraseDatabaseOnSchemaChange = false
        #endif

        migrator.registerMigration("v1.schema") { db in
            try db.create(table: "folder") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                t.column("parentId", .integer).references("folder", onDelete: .cascade)
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "person") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                t.column("notes", .text)
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "recording") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("sourcePath", .text).notNull()
                t.column("sourceBookmark", .blob)
                t.column("checksum", .text).indexed()
                t.column("title", .text).notNull()
                t.column("duration", .double).notNull().defaults(to: 0)
                t.column("mediaKind", .text).notNull()
                t.column("fileFormat", .text).notNull().defaults(to: "")
                t.column("importedAt", .datetime).notNull()
                t.column("language", .text)
                t.column("asrModel", .text)
                t.column("diarizationModel", .text)
                t.column("status", .text).notNull()
                t.column("stage", .text).notNull()
                t.column("errorMessage", .text)
                t.column("folderId", .integer).references("folder", onDelete: .setNull)
                t.column("normalizedAudioPath", .text)
                t.column("forcedSpeakerCount", .integer)
                t.column("clusteringThreshold", .double)
                t.column("notes", .text)
            }

            try db.create(table: "speaker") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("recordingId", .integer).notNull()
                    .references("recording", onDelete: .cascade).indexed()
                t.column("engineLabel", .text).notNull()
                t.column("displayName", .text).notNull()
                t.column("personId", .integer).references("person", onDelete: .setNull).indexed()
                t.column("colorIndex", .integer).notNull().defaults(to: 0)
                t.column("embedding", .blob)
                t.column("speakingTime", .double).notNull().defaults(to: 0)
            }

            try db.create(table: "segment") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("recordingId", .integer).notNull()
                    .references("recording", onDelete: .cascade).indexed()
                t.column("speakerId", .integer).references("speaker", onDelete: .setNull).indexed()
                t.column("start", .double).notNull()
                t.column("end", .double).notNull()
                t.column("text", .text).notNull()
                t.column("averageConfidence", .double).notNull().defaults(to: 1)
                t.column("speakerQuality", .double).notNull().defaults(to: 1)
                t.column("orderIndex", .integer).notNull().defaults(to: 0)
            }
            try db.create(index: "segment_on_recording_order", on: "segment", columns: ["recordingId", "orderIndex"])

            try db.create(table: "word") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("segmentId", .integer).notNull()
                    .references("segment", onDelete: .cascade).indexed()
                t.column("start", .double).notNull()
                t.column("end", .double).notNull()
                t.column("text", .text).notNull()
                t.column("confidence", .double).notNull().defaults(to: 1)
                t.column("orderIndex", .integer).notNull().defaults(to: 0)
            }

            try db.create(table: "voiceEmbedding") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("personId", .integer).notNull()
                    .references("person", onDelete: .cascade).indexed()
                t.column("vector", .blob).notNull()
                t.column("sourceRecordingId", .integer).references("recording", onDelete: .setNull)
                t.column("duration", .double).notNull().defaults(to: 0)
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "tag") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull().unique()
                t.column("colorIndex", .integer).notNull().defaults(to: 0)
            }

            try db.create(table: "recordingTag") { t in
                t.column("recordingId", .integer).notNull()
                    .references("recording", onDelete: .cascade)
                t.column("tagId", .integer).notNull().references("tag", onDelete: .cascade)
                t.primaryKey(["recordingId", "tagId"])
            }

            try db.create(table: "annotation") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("recordingId", .integer).notNull()
                    .references("recording", onDelete: .cascade).indexed()
                t.column("kind", .text).notNull()
                t.column("start", .double).notNull()
                t.column("end", .double)
                t.column("text", .text).notNull().defaults(to: "")
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "checkpoint") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("recordingId", .integer).notNull()
                    .references("recording", onDelete: .cascade).indexed()
                t.column("stage", .text).notNull()
                t.column("payload", .blob).notNull()
                t.column("createdAt", .datetime).notNull()
            }
        }

        // Recherche plein texte (ORG-04). Les colonnes de filtrage ne sont pas indexées.
        migrator.registerMigration("v1.fts") { db in
            try db.create(virtualTable: "segment_ft", using: FTS5()) { t in
                t.synchronize(withTable: "segment")
                t.tokenizer = .unicode61(diacritics: .remove)
                t.column("text")
                t.column("recordingId").notIndexed()
                t.column("speakerId").notIndexed()
                t.column("start").notIndexed()
            }
        }

        // Un locuteur porte désormais l'information « a-t-il été nommé », pour que
        // l'étiquette par défaut suive la langue de l'interface.
        migrator.registerMigration("v2.speakerNaming") { db in
            try db.alter(table: "speaker") { t in
                t.add(column: "isNamed", .boolean).notNull().defaults(to: false)
            }
            // Les locuteurs déjà rattachés à une personne ont un nom voulu.
            try db.execute(sql: "UPDATE speaker SET isNamed = 1 WHERE personId IS NOT NULL")
        }

        // Sources séparées par canal, chevauchements de parole et passages inaudibles.
        migrator.registerMigration("v3.channelsAndOverlap") { db in
            try db.alter(table: "recording") { t in
                t.add(column: "channelMode", .text).notNull().defaults(to: ChannelMode.mixed.rawValue)
            }
            try db.alter(table: "segment") { t in
                t.add(column: "hasOverlap", .boolean).notNull().defaults(to: false)
                t.add(column: "isInaudible", .boolean).notNull().defaults(to: false)
            }
        }

        // Recherche sémantique locale : une empreinte par segment.
        migrator.registerMigration("v4.semanticIndex") { db in
            try db.create(table: "segmentEmbedding") { t in
                t.primaryKey("segmentId", .integer)
                    .references("segment", onDelete: .cascade)
                t.column("recordingId", .integer).notNull()
                    .references("recording", onDelete: .cascade).indexed()
                t.column("vector", .blob).notNull()
            }
        }

        // Piste audio choisie dans un conteneur multipiste : le reglage existait a l'ecran
        // mais n'etait ecrit nulle part, et le traitement transcrivait toujours la premiere.
        //
        // Le nettoyage des orphelins passe d'abord : GRDB desactive les cles etrangeres
        // pendant une migration puis verifie la base entiere a la fin. Une bibliotheque
        // ayant perdu la cascade par le passe porte des segments rattaches a un
        // enregistrement disparu, et cette verification refusait alors d'ouvrir la base.
        migrator.registerMigration("v5.audioTrack") { db in
            _ = try purgeOrphans(db)
            try db.alter(table: "recording") { t in
                t.add(column: "audioTrackIndex", .integer).notNull().defaults(to: 0)
            }
        }

        // Le résumé devient un livrable : il vit en base, se rouvre avec le fichier et se
        // modifie. Jusqu'ici il n'était qu'un `@State` de vue, perdu au changement de
        // sélection, et il fallait le régénérer pour le relire.
        migrator.registerMigration("v6.summary") { db in
            _ = try purgeOrphans(db)
            try db.create(table: "recordingSummary") { t in
                t.primaryKey("recordingId", .integer)
                    .references("recording", onDelete: .cascade)
                t.column("text", .text).notNull()
                t.column("isEdited", .boolean).notNull().defaults(to: false)
                t.column("updatedAt", .datetime).notNull()
            }
        }

        // Les notes libres d'un enregistrement deviennent cherchables au même titre que la
        // transcription. L'index porte aussi le titre : chercher un mot du titre ne
        // renvoyait jusqu'ici que les segments qui le prononçaient.
        migrator.registerMigration("v6.notesIndex") { db in
            try db.create(virtualTable: "recording_ft", using: FTS5()) { t in
                t.synchronize(withTable: "recording")
                t.tokenizer = .unicode61(diacritics: .remove)
                t.column("title")
                t.column("notes")
            }
        }

        // Date de prise de son, distincte de la date d'import. Nullable : les
        // enregistrements déjà en bibliothèque n'en ont pas, et l'affichage retombe sur la
        // date d'import plutôt que d'inventer une valeur.
        migrator.registerMigration("v6.recordedAt") { db in
            try db.alter(table: "recording") { t in
                t.add(column: "recordedAt", .datetime)
            }
        }

        // Chemin de la note écrite par l'export automatique : la retrouver permet de la
        // réécrire au lieu d'en semer une seconde après un renommage.
        migrator.registerMigration("v6.noteExport") { db in
            try db.alter(table: "recording") { t in
                t.add(column: "exportedNotePath", .text)
            }
        }

        // Fils de discussion tenus sur un enregistrement. La cascade emporte les messages avec
        // le fil, et le fil avec l'enregistrement : une bibliothèque nettoyée ne garde pas des
        // conversations rattachées à un fichier disparu.
        migrator.registerMigration("v7.conversations") { db in
            try db.create(table: "conversation") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("recordingId", .integer).notNull()
                    .references("recording", onDelete: .cascade)
                t.column("title", .text).notNull().defaults(to: "")
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(
                index: "conversation_on_recording", on: "conversation",
                columns: ["recordingId", "updatedAt"])

            try db.create(table: "chatMessage") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("conversationId", .integer).notNull()
                    .references("conversation", onDelete: .cascade)
                t.column("role", .text).notNull()
                t.column("text", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(
                index: "chatMessage_on_conversation", on: "chatMessage",
                columns: ["conversationId", "id"])
        }

        return migrator
    }

    /// Supprime les lignes rattachees a une ligne parente qui n'existe plus.
    ///
    /// Une bibliotheque ayant perdu la cascade par le passe porte des segments rattaches a
    /// un enregistrement disparu. Ces lignes sont inatteignables depuis l'application, mais
    /// GRDB verifie la base entiere a la fin de chaque migration : elles empechaient donc
    /// toute evolution ulterieure du schema.
    ///
    /// La verification de SQLite renvoie la table et le `rowid` fautifs : supprimer par
    /// `rowid` evite d'enumerer les cles etrangeres a la main. Plusieurs passes sont
    /// necessaires, une suppression rendant orphelines les lignes qui en dependaient, les
    /// cles etrangeres etant desactivees pendant une migration.
    @discardableResult
    static func purgeOrphans(_ db: Database) throws -> Int {
        var removed = 0
        for _ in 0..<8 {
            let violations = try Row.fetchAll(db, sql: "PRAGMA foreign_key_check")
            guard !violations.isEmpty else { break }
            var byTable: [String: Set<Int64>] = [:]
            for row in violations {
                guard let table = row["table"] as String?, let rowid = row["rowid"] as Int64?
                else { continue }
                byTable[table, default: []].insert(rowid)
            }
            guard !byTable.isEmpty else { break }
            for (table, rowids) in byTable {
                let list = rowids.map(String.init).joined(separator: ",")
                try db.execute(sql: "DELETE FROM \(table) WHERE rowid IN (\(list))")
                removed += db.changesCount
            }
        }
        // L'index plein texte est synchronise par declencheurs : une suppression faite les
        // cles etrangeres desactivees l'a laisse pointer sur des segments disparus.
        if removed > 0, try db.tableExists("segment_ft") {
            try db.execute(sql: "INSERT INTO segment_ft(segment_ft) VALUES('rebuild')")
        }
        return removed
    }
}
