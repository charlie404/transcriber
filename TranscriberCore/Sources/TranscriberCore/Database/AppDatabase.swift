import Foundation
import GRDB

/// Accès à la base SQLite locale (GRDB, mode WAL, FTS5).
///
/// Toute la persistance de l'application passe par ici. La base vit dans l'espace de travail
/// choisi par l'utilisateur, par défaut `~/Library/Application Support/<bundle-id>/`.
public final class AppDatabase: Sendable {

    public let writer: any DatabaseWriter
    /// Fichier de la base, nil pour une base en mémoire. Il situe l'espace de travail, où
    /// vivent les instantanés de transcription mis de côté avant un retraitement.
    public let fileURL: URL?

    public init(writer: any DatabaseWriter, fileURL: URL? = nil) throws {
        self.writer = writer
        self.fileURL = fileURL
        try AppDatabase.migrator.migrate(writer)
    }

    /// Réglages de chaque connexion, en lecture comme en écriture.
    ///
    /// Le tokeniseur doit être connu de toute connexion qui écrit un segment : les index plein
    /// texte se tiennent à jour par déclencheurs, et un déclencheur qui ne trouve pas son
    /// tokeniseur fait échouer l'écriture.
    static func prepare(_ db: Database) throws {
        try db.execute(sql: "PRAGMA foreign_keys = ON")
        // Une ligne supprimée est recouverte de zéros plutôt que laissée dans la page libérée :
        // « supprimer définitivement » ne doit pas laisser des mots d'un entretien lisibles
        // dans le fichier de la base.
        try db.execute(sql: "PRAGMA secure_delete = ON")
        // GRDB arrête le processus si l'enregistrement du tokeniseur ne peut pas préparer sa
        // requête, ce qui arrive sur un fichier qui n'est pas une base : lire le schéma avant
        // transforme ce cas en erreur, que l'ouverture rapporte comme une base abîmée.
        _ = try Int.fetchOne(db, sql: "SELECT count(*) FROM sqlite_master")
        db.add(tokenizer: FullTextTokenizer.self)
    }

    /// Base sur disque, en mode WAL, résistante à une coupure brutale.
    ///
    /// Un échec est rendu sous la forme d'une `DatabaseOpeningError`, qui dit la cause (disque
    /// débranché, droits, place, base abîmée, mise à niveau) : l'application peut alors
    /// proposer l'issue qui convient au lieu d'afficher un message système brut.
    public static func open(at url: URL) throws -> AppDatabase {
        // Créer les dossiers d'une bibliothèque rangée sur un disque débranché écrirait sous
        // /Volumes, sur le disque de démarrage : la vérification passe avant toute création.
        if let problem = DatabaseOpeningError.locationProblem(for: url) { throw problem }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw DatabaseOpeningError.diagnose(error, at: url, duringMigration: false)
        }
        var config = Configuration()
        config.prepareDatabase { db in
            try AppDatabase.prepare(db)
            try db.execute(sql: "PRAGMA journal_mode = WAL")
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
        }
        config.busyMode = .timeout(5)
        let pool: DatabasePool
        do {
            pool = try DatabasePool(path: url.path, configuration: config)
        } catch {
            throw DatabaseOpeningError.diagnose(error, at: url, duringMigration: false)
        }
        do {
            return try AppDatabase(writer: pool, fileURL: url)
        } catch {
            throw DatabaseOpeningError.diagnose(error, at: url, duringMigration: true)
        }
    }

    /// Base en mémoire, pour les tests.
    public static func inMemory() throws -> AppDatabase {
        var config = Configuration()
        config.prepareDatabase { db in try AppDatabase.prepare(db) }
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

        // MARK: Version 1.0

        // Les identifiants des migrations qui suivent (`rel-c1-…`, `rel-c4-…`, `rel-c2-…`)
        // sont figés, préfixes compris. GRDB tient une migration pour appliquée d'après son
        // seul nom, et des bibliothèques portent déjà ces noms avec ce schéma : une migration
        // renommée serait rejouée sur une base qui l'a déjà reçue, échouerait sur une table ou
        // une colonne existante, et bloquerait toutes les suivantes.

        // Registre des corrections manuelles : un retraitement remplace la transcription, et
        // ce registre dit, avant de le lancer, ce qu'il emporterait. La cascade l'efface avec
        // l'enregistrement.
        migrator.registerMigration("rel-c1-manualEdits") { db in
            try db.create(table: "manualEdit") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("recordingId", .integer).notNull()
                    .references("recording", onDelete: .cascade).indexed()
                t.column("kind", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
        }

        // Passage relu : sans cet état, la file de relecture ne se vidait jamais.
        migrator.registerMigration("rel-c1-segmentReview") { db in
            try db.alter(table: "segment") { t in
                t.add(column: "isReviewed", .boolean).notNull().defaults(to: false)
            }
        }

        // Les deux index plein texte passent au tokeniseur qui découpe le japonais et le
        // chinois ; leur reconstruction réindexe ce qui existe déjà.
        //
        // Le déclencheur de mise à jour ne réagit plus qu'aux colonnes indexées. Celui de GRDB
        // réécrivait l'entrée de l'index à toute modification de la ligne : chaque changement
        // d'état du traitement réindexait le titre et les notes, chaque renumérotation après
        // une scission réindexait tous les segments suivants. Les colonnes non indexées d'une
        // table à contenu externe ne sont pas copiées dans l'index, elles se relisent dans la
        // table elle-même : rien ne se désynchronise.
        migrator.registerMigration("rel-c1-fullTextSearch") { db in
            try db.dropFTS5SynchronizationTriggers(forTable: "segment_ft")
            try db.drop(table: "segment_ft")
            try db.create(virtualTable: "segment_ft", using: FTS5()) { t in
                t.synchronize(withTable: "segment")
                t.tokenizer = FullTextTokenizer.tokenizerDescriptor()
                t.column("text")
                t.column("recordingId").notIndexed()
                t.column("speakerId").notIndexed()
                t.column("start").notIndexed()
            }
            try narrowUpdateTrigger(
                db, ftsTable: "segment_ft", contentTable: "segment",
                columns: ["text", "recordingId", "speakerId", "start"], watched: ["text"])

            try db.dropFTS5SynchronizationTriggers(forTable: "recording_ft")
            try db.drop(table: "recording_ft")
            try db.create(virtualTable: "recording_ft", using: FTS5()) { t in
                t.synchronize(withTable: "recording")
                t.tokenizer = FullTextTokenizer.tokenizerDescriptor()
                t.column("title")
                t.column("notes")
            }
            try narrowUpdateTrigger(
                db, ftsTable: "recording_ft", contentTable: "recording",
                columns: ["title", "notes"], watched: ["title", "notes"])
        }

        // Recherche par le sens fondée sur les termes de chaque passage.
        //
        // Chaque ligne garde le texte qu'elle décrit et la langue de ses termes : une
        // correction, une scission, une fusion ou un retraitement se détectent alors par une
        // simple comparaison en SQL, et seul le passage touché est recalculé. Les lignes
        // écrites avant cette migration n'ont pas de termes : elles comptent comme à
        // réindexer, ce qui est vrai, leur vecteur de phrase n'étant plus lu.
        migrator.registerMigration("rel-c4-semanticTerms") { db in
            try db.alter(table: "segmentEmbedding") { t in
                t.add(column: "terms", .text)
                t.add(column: "sourceText", .text)
                t.add(column: "language", .text)
            }
        }

        // File de traitement persistée. La file ne vivait qu'en mémoire : ⌘Q ou un plantage
        // au milieu d'un lot de vingt fichiers n'en laissait proposer qu'un à la reprise, et
        // les dix-neuf autres gardaient l'horloge « en attente » sans plus jamais être traités.
        // Une ligne par travail en file, emportée avec l'enregistrement qu'elle désigne.
        // Des passes de tests de développement ont pu appliquer cette migration à une
        // bibliothèque réelle. `ifNotExists` couvre le cas où elle serait renommée malgré
        // tout : une base portant déjà la table échouerait sinon sur elle, et ne recevrait
        // plus aucune migration suivante.
        migrator.registerMigration("rel-c2-jobQueue") { db in
            try db.create(table: "queuedJob", options: .ifNotExists) { t in
                t.primaryKey("recordingId", .integer)
                    .references("recording", onDelete: .cascade)
                t.column("kind", .text).notNull()
                t.column("rank", .integer).notNull()
                t.column("options", .blob)
                t.column("enqueuedAt", .datetime).notNull()
            }
        }

        return migrator
    }

    /// Remplace le déclencheur de mise à jour posé par GRDB par un déclencheur limité aux
    /// colonnes dont l'index dépend.
    private static func narrowUpdateTrigger(
        _ db: Database, ftsTable: String, contentTable: String, columns: [String],
        watched: [String]
    ) throws {
        let trigger = "__\(ftsTable)_au".quotedDatabaseIdentifier
        let fts = ftsTable.quotedDatabaseIdentifier
        let ftsColumns = (["rowid"] + columns).map(\.quotedDatabaseIdentifier)
            .joined(separator: ", ")
        let oldValues = (["id"] + columns).map { "old.\($0.quotedDatabaseIdentifier)" }
            .joined(separator: ", ")
        let newValues = (["id"] + columns).map { "new.\($0.quotedDatabaseIdentifier)" }
            .joined(separator: ", ")
        let watchedColumns = (["id"] + watched).map(\.quotedDatabaseIdentifier)
            .joined(separator: ", ")
        try db.execute(sql: "DROP TRIGGER IF EXISTS \(trigger)")
        try db.execute(
            sql: """
                CREATE TRIGGER \(trigger) AFTER UPDATE OF \(watchedColumns) ON \(contentTable.quotedDatabaseIdentifier) BEGIN
                    INSERT INTO \(fts)(\(fts), \(ftsColumns)) VALUES('delete', \(oldValues));
                    INSERT INTO \(fts)(\(ftsColumns)) VALUES (\(newValues));
                END
                """)
    }

    /// Répare les lignes rattachées à une ligne parente qui n'existe plus.
    ///
    /// Une bibliothèque ayant perdu la cascade par le passé porte des segments rattachés à un
    /// enregistrement disparu. Ces lignes sont inatteignables depuis l'application, mais GRDB
    /// vérifie la base entière à la fin de chaque migration : elles empêchaient donc toute
    /// évolution ultérieure du schéma.
    ///
    /// La réparation suit ce que la clé étrangère aurait fait si elle avait joué : une clé en
    /// `SET NULL` est remise à nil, seule une clé en cascade emporte sa ligne. Supprimer dans
    /// tous les cas faisait disparaître un enregistrement entier parce que son dossier avait
    /// disparu, puis ses segments à la passe suivante.
    ///
    /// La vérification de SQLite renvoie la table, le `rowid` et la clé fautifs : réparer par
    /// `rowid` évite d'énumérer les clés étrangères à la main. Plusieurs passes sont
    /// nécessaires, une suppression rendant orphelines les lignes qui en dépendaient, les clés
    /// étrangères étant désactivées pendant une migration.
    @discardableResult
    static func purgeOrphans(_ db: Database) throws -> Int {
        var repaired = 0
        var removedSegments = false
        var keysByTable: [String: [Int: (column: String, setsNull: Bool)]] = [:]
        for _ in 0..<8 {
            let violations = try Row.fetchAll(db, sql: "PRAGMA foreign_key_check")
            guard !violations.isEmpty else { break }
            var deletions: [String: Set<Int64>] = [:]
            var nullings: [String: [String: Set<Int64>]] = [:]
            for row in violations {
                guard let table = row["table"] as String?, let rowid = row["rowid"] as Int64?
                else { continue }
                if keysByTable[table] == nil {
                    keysByTable[table] = try foreignKeys(db, table: table)
                }
                let fkid = row["fkid"] as Int? ?? -1
                if let key = keysByTable[table]?[fkid], key.setsNull {
                    nullings[table, default: [:]][key.column, default: []].insert(rowid)
                } else {
                    deletions[table, default: []].insert(rowid)
                }
            }
            for (table, rowids) in deletions {
                let list = rowids.map(String.init).joined(separator: ",")
                try db.execute(
                    sql: "DELETE FROM \(table.quotedDatabaseIdentifier) WHERE rowid IN (\(list))")
                repaired += db.changesCount
                if table == "segment" { removedSegments = true }
            }
            for (table, columns) in nullings {
                let doomed = deletions[table] ?? []
                for (column, rowids) in columns {
                    let kept = rowids.subtracting(doomed)
                    guard !kept.isEmpty else { continue }
                    let list = kept.map(String.init).joined(separator: ",")
                    try db.execute(
                        sql: """
                            UPDATE \(table.quotedDatabaseIdentifier)
                               SET \(column.quotedDatabaseIdentifier) = NULL
                             WHERE rowid IN (\(list))
                            """)
                    repaired += db.changesCount
                }
            }
        }
        // L'index plein texte est synchronisé par déclencheurs : une suppression faite les
        // clés étrangères désactivées l'a laissé pointer sur des segments disparus.
        if removedSegments, try db.tableExists("segment_ft") {
            try db.execute(sql: "INSERT INTO segment_ft(segment_ft) VALUES('rebuild')")
        }
        return repaired
    }

    /// Clés étrangères d'une table, par identifiant, avec la colonne qui les porte.
    private static func foreignKeys(_ db: Database, table: String) throws
        -> [Int: (column: String, setsNull: Bool)]
    {
        var keys: [Int: (column: String, setsNull: Bool)] = [:]
        let rows = try Row.fetchAll(
            db, sql: "PRAGMA foreign_key_list(\(table.quotedDatabaseIdentifier))")
        for row in rows {
            guard let id = row["id"] as Int?, let column = row["from"] as String? else { continue }
            let action = (row["on_delete"] as String? ?? "").uppercased()
            keys[id] = (column, action == "SET NULL")
        }
        return keys
    }
}

// MARK: - Erreurs d'ouverture

/// Raison pour laquelle la bibliothèque ne s'ouvre pas.
///
/// Un message système brut (« vous n'avez pas l'autorisation d'enregistrer le fichier dans le
/// dossier Volumes ») ne dit ni la cause ni l'issue. Chaque cas porte ici les deux, et
/// `canRetry` distingue ce qu'un nouvel essai peut résoudre (un disque à rebrancher, de la
/// place à libérer) de ce qui demande un autre emplacement.
public enum DatabaseOpeningError: LocalizedError, Sendable, Equatable {
    /// Le disque qui porte la bibliothèque n'est pas branché.
    case volumeUnavailable(volume: String, path: String)
    case permissionDenied(path: String)
    case diskFull(path: String)
    /// Le fichier n'est pas une base lisible.
    case corrupted(path: String, detail: String)
    /// La base s'ouvre, mais sa mise à niveau vers ce schéma a échoué.
    case migrationFailed(path: String, detail: String)
    case unknown(path: String, detail: String)

    /// Emplacement de la base concernée, pour l'afficher dans le Finder.
    public var path: String {
        switch self {
        case .volumeUnavailable(_, let path), .permissionDenied(let path), .diskFull(let path),
            .corrupted(let path, _), .migrationFailed(let path, _), .unknown(let path, _):
            return path
        }
    }

    /// Vrai quand réessayer plus tard peut suffire.
    public var canRetry: Bool {
        switch self {
        case .volumeUnavailable, .diskFull, .unknown: return true
        case .permissionDenied, .corrupted, .migrationFailed: return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .volumeUnavailable(let volume, _):
            return String(
                format: NSLocalizedString(
                    "database.error.volumeUnavailable", bundle: .module,
                    value: "The disk “%@” that holds your library is not connected.", comment: ""),
                volume)
        case .permissionDenied:
            return NSLocalizedString(
                "database.error.permissionDenied", bundle: .module,
                value: "Transcriber is not allowed to read or write the library at this location.",
                comment: "")
        case .diskFull:
            return NSLocalizedString(
                "database.error.diskFull", bundle: .module,
                value: "The disk that holds your library is full.", comment: "")
        case .corrupted:
            return NSLocalizedString(
                "database.error.corrupted", bundle: .module,
                value: "The library file is damaged and cannot be read.", comment: "")
        case .migrationFailed(_, let detail):
            return String(
                format: NSLocalizedString(
                    "database.error.migrationFailed", bundle: .module,
                    value: "The library could not be updated for this version of Transcriber: %@",
                    comment: ""), detail)
        case .unknown(_, let detail):
            return String(
                format: NSLocalizedString(
                    "database.error.unknown", bundle: .module,
                    value: "The library could not be opened: %@", comment: ""), detail)
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .volumeUnavailable:
            return NSLocalizedString(
                "database.recovery.volumeUnavailable", bundle: .module,
                value:
                    "Connect the disk, then try again. You can also choose another location or go back to the default one.",
                comment: "")
        case .permissionDenied:
            return NSLocalizedString(
                "database.recovery.permissionDenied", bundle: .module,
                value: "Choose another location, or go back to the default one.", comment: "")
        case .diskFull:
            return NSLocalizedString(
                "database.recovery.diskFull", bundle: .module,
                value: "Free some space on this disk, then try again.", comment: "")
        case .corrupted, .migrationFailed:
            return NSLocalizedString(
                "database.recovery.damaged", bundle: .module,
                value:
                    "Show the library in the Finder to keep a copy, then choose another location or go back to the default one.",
                comment: "")
        case .unknown:
            return NSLocalizedString(
                "database.recovery.unknown", bundle: .module,
                value: "Try again, or choose another location.", comment: "")
        }
    }

    /// Problème décelable avant toute écriture : une bibliothèque rangée sur un disque qui
    /// n'est pas monté.
    ///
    /// À appeler avant de préparer l'espace de travail : créer ses dossiers sous `/Volumes`
    /// échoue par un refus d'autorisation qui accuse les droits, ou, si l'écriture passe,
    /// fabrique une seconde bibliothèque vide sur le disque de démarrage.
    public static func locationProblem(for url: URL) -> DatabaseOpeningError? {
        let components = url.standardizedFileURL.pathComponents
        guard components.count > 2, components[0] == "/", components[1] == "Volumes" else {
            return nil
        }
        let volume = components[2]
        let mountPoint = URL(fileURLWithPath: "/Volumes", isDirectory: true)
            .appendingPathComponent(volume, isDirectory: true).resolvingSymlinksInPath()
        if (try? mountPoint.resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true {
            return nil
        }
        return .volumeUnavailable(volume: volume, path: url.path)
    }

    /// Range une erreur d'ouverture dans la cause qu'elle trahit.
    static func diagnose(_ error: Error, at url: URL, duringMigration: Bool)
        -> DatabaseOpeningError
    {
        if let known = error as? DatabaseOpeningError { return known }
        if let problem = locationProblem(for: url) { return problem }
        let path = url.path
        if let databaseError = error as? DatabaseError {
            switch databaseError.resultCode {
            case .SQLITE_CORRUPT, .SQLITE_NOTADB:
                return .corrupted(path: path, detail: databaseError.localizedDescription)
            case .SQLITE_FULL:
                return .diskFull(path: path)
            case .SQLITE_PERM, .SQLITE_READONLY, .SQLITE_CANTOPEN, .SQLITE_AUTH:
                return .permissionDenied(path: path)
            default:
                break
            }
        } else if let cause = fileSystemCause(of: error as NSError, path: path) {
            return cause
        }
        let detail = error.localizedDescription
        return duringMigration
            ? .migrationFailed(path: path, detail: detail) : .unknown(path: path, detail: detail)
    }

    private static func fileSystemCause(of error: NSError, path: String) -> DatabaseOpeningError? {
        switch (error.domain, error.code) {
        case (NSCocoaErrorDomain, NSFileWriteNoPermissionError),
            (NSCocoaErrorDomain, NSFileReadNoPermissionError),
            (NSCocoaErrorDomain, NSFileWriteVolumeReadOnlyError),
            (NSPOSIXErrorDomain, Int(EACCES)), (NSPOSIXErrorDomain, Int(EPERM)),
            (NSPOSIXErrorDomain, Int(EROFS)):
            return .permissionDenied(path: path)
        case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError), (NSPOSIXErrorDomain, Int(ENOSPC)):
            return .diskFull(path: path)
        default:
            if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
                return fileSystemCause(of: underlying, path: path)
            }
            return nil
        }
    }
}
