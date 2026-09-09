import Foundation
import GRDB
import XCTest

@testable import TranscriberCore

/// Non-régression de la recherche par le sens : elle doit honorer les mêmes filtres que la
/// recherche plein texte, et les appliquer avant le tri et la limite.
final class SearchRegressionTests: XCTestCase {

    private func makeStore() throws -> LibraryStore {
        LibraryStore(database: try AppDatabase.inMemory())
    }

    /// Deux enregistrements en français, l'un rangé dans un dossier, l'autre non.
    private func seed(_ store: LibraryStore) throws -> (folderId: Int64, inside: Int64, outside: Int64) {
        let folder = try store.createFolder(name: "Presse", parentId: nil)
        let folderId = try XCTUnwrap(folder.id)

        func add(_ title: String, folderId: Int64?, texts: [String]) throws -> Int64 {
            var recording = Recording(
                sourcePath: "/tmp/\(title).wav", title: title, duration: 60)
            recording.language = "fr"
            recording.folderId = folderId
            let inserted = try store.insert(recording)
            let id = try XCTUnwrap(inserted.id)
            let speaker = Speaker(
                recordingId: id, engineLabel: "S1", displayName: "Marie", isNamed: true,
                colorIndex: 0)
            let segments = texts.enumerated().map { index, text in
                (
                    segment: Segment(
                        recordingId: id, start: Double(index) * 3, end: Double(index) * 3 + 2.5,
                        text: text, orderIndex: index),
                    words: [Word]()
                )
            }
            let labels = Dictionary(
                uniqueKeysWithValues: segments.indices.map { ($0, Optional("S1")) })
            try store.replaceTranscript(
                recordingId: id, speakers: [speaker], segments: segments,
                labelForSegment: labels)
            return id
        }

        let inside = try add(
            "Dossier de presse", folderId: folderId,
            texts: ["Le financement des tramways sera voté en juin."])
        let outside = try add(
            "Réunion interne", folderId: nil,
            texts: ["Le financement des tramways sera voté en juin."])
        return (folderId, inside, outside)
    }

    func testSemanticSearchKeepsOnlyTheSelectedFolder() throws {
        let store = try makeStore()
        let seeded = try seed(store)
        let index = SemanticIndex(store: store)
        // L'indexation peut échouer si le modèle linguistique du système est absent : le
        // test porte sur le filtrage, pas sur la disponibilité de NaturalLanguage.
        guard (try? index.index(recordingId: seeded.inside)) ?? 0 > 0,
            (try? index.index(recordingId: seeded.outside)) ?? 0 > 0
        else {
            throw XCTSkip("Le modèle linguistique nécessaire à l'indexation est indisponible ici.")
        }

        let unfiltered = try index.search("financement des tramways")
        XCTAssertEqual(
            Set(unfiltered.map(\.recordingId)), [seeded.inside, seeded.outside],
            "Sans filtre, les deux enregistrements doivent ressortir.")

        var filters = SearchFilters()
        filters.query = "financement des tramways"
        filters.folderId = seeded.folderId
        let filtered = try index.search(filters.query, filters: filters)
        XCTAssertFalse(filtered.isEmpty, "Le passage du dossier retenu doit rester trouvable.")
        XCTAssertEqual(
            Set(filtered.map(\.recordingId)), [seeded.inside],
            "Un dossier écarté à l'écran ne doit plus fournir de résultat.")
    }

    func testSemanticSearchKeepsOnlyTheSelectedSpeaker() throws {
        let store = try makeStore()
        let seeded = try seed(store)
        let index = SemanticIndex(store: store)
        guard (try? index.index(recordingId: seeded.inside)) ?? 0 > 0 else {
            throw XCTSkip("Le modèle linguistique nécessaire à l'indexation est indisponible ici.")
        }

        var filters = SearchFilters()
        filters.query = "financement des tramways"
        filters.speakerName = "Quelqu'un d'autre"
        XCTAssertTrue(
            try index.search(filters.query, filters: filters).isEmpty,
            "Un locuteur qui n'existe pas ne doit rapporter aucun passage.")
    }

    /// La restriction SQL est le point commun des deux recherches : si elle divergeait, la
    /// recherche par le sens et la recherche plein texte ne montreraient pas le même corpus.
    func testBothSearchesShareTheSameRestriction() throws {
        var filters = SearchFilters()
        filters.folderId = 3
        filters.speakerName = "Marie"
        filters.language = "fr"
        filters.onlyLowConfidence = true
        let restriction = filters.sqlRestriction()
        XCTAssertEqual(restriction.clauses.count, 4)
        XCTAssertEqual(restriction.arguments.count, 3, "Le filtre de confiance n'a pas d'argument.")
        XCTAssertTrue(restriction.clauses.contains("recording.folderId = ?"))
        XCTAssertTrue(restriction.clauses.contains("speaker.displayName = ?"))
        XCTAssertTrue(restriction.clauses.contains("recording.language = ?"))
    }

    /// Un écran de recherche sans critère ne montre rien.
    ///
    /// Sans jeton indexable, la recherche filtrée retombe sur un parcours de `segment` :
    /// utile quand un filtre restreint le corpus (« tous les passages incertains »), faux
    /// quand aucun filtre n'est posé, car elle déversait alors toute la bibliothèque
    /// segment par segment. Une lettre seule et la ponctuation ne produisent pas plus de
    /// jeton qu'un champ vide : les trois doivent se taire pareillement.
    func testUnconstrainedSearchReturnsNothing() throws {
        let store = try makeStore()
        _ = try seed(store)

        for query in ["", "   ", "a", "??"] {
            var filters = SearchFilters()
            filters.query = query
            XCTAssertTrue(
                try store.search(filters: filters).isEmpty,
                "« \(query) » sans filtre ne doit rapporter aucun passage.")
        }
    }

    /// Contrepartie du test précédent : un filtre seul reste une recherche légitime.
    func testEmptyQueryWithAFilterStillBrowses() throws {
        let store = try makeStore()
        let seeded = try seed(store)

        var filters = SearchFilters()
        filters.folderId = seeded.folderId
        let hits = try store.search(filters: filters)
        XCTAssertEqual(hits.count, 1, "Le parcours par filtre ne doit pas disparaître.")
        XCTAssertEqual(hits.first?.recordingId, seeded.inside)
    }
}

/// Non-régression de la piste audio : le choix fait dans « Piste et canaux » doit survivre
/// à l'écriture en base, sans quoi le traitement retombe sur la première piste.
final class AudioTrackRegressionTests: XCTestCase {

    func testStoresTheChosenAudioTrack() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        var recording = try store.insert(
            Recording(sourcePath: "/tmp/film.mkv", title: "Film", duration: 120))
        XCTAssertEqual(recording.audioTrackIndex, 0, "La première piste est le défaut.")

        recording.audioTrackIndex = 1
        recording.channelMode = .separatedSources
        try store.update(recording)

        let reread = try XCTUnwrap(store.recording(id: try XCTUnwrap(recording.id)))
        XCTAssertEqual(reread.audioTrackIndex, 1)
        XCTAssertEqual(reread.channelMode, .separatedSources)
    }

    func testExistingRecordingsMigrateToTheFirstTrack() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recording = try store.insert(
            Recording(sourcePath: "/tmp/ancien.wav", title: "Ancien", duration: 30))
        XCTAssertEqual(
            try XCTUnwrap(store.recording(id: try XCTUnwrap(recording.id))).audioTrackIndex, 0,
            "La migration doit donner zéro aux enregistrements déjà en base.")
    }
}

/// Non-régression de l'intégrité référentielle : une base qui a perdu la cascade dans le
/// passé porte des segments orphelins, et toute migration ultérieure échouait sur eux.
final class DatabaseIntegrityRegressionTests: XCTestCase {

    func testDeletingARecordingRemovesItsSegmentsAndSpeakers() throws {
        let database = try AppDatabase.inMemory()
        let store = LibraryStore(database: database)
        let recording = try store.insert(
            Recording(sourcePath: "/tmp/a.wav", title: "A", duration: 10))
        let id = try XCTUnwrap(recording.id)
        let speaker = Speaker(
            recordingId: id, engineLabel: "S1", displayName: "Marie", isNamed: true, colorIndex: 0)
        try store.replaceTranscript(
            recordingId: id, speakers: [speaker],
            segments: [(segment: Segment(recordingId: id, start: 0, end: 1, text: "Bonjour"), words: [])],
            labelForSegment: [0: "S1"])

        try database.write { db in _ = try Recording.deleteOne(db, key: id) }

        try database.read { db in
            XCTAssertEqual(try Segment.fetchCount(db), 0, "La cascade doit emporter les segments.")
            XCTAssertEqual(try Speaker.fetchCount(db), 0, "La cascade doit emporter les locuteurs.")
        }
    }

    func testMigrationSurvivesLegacyOrphans() throws {
        // Une base qui contient déjà des orphelins ne doit pas empêcher l'ouverture :
        // la migration v5 les nettoie avant de vérifier les clés étrangères.
        let database = try AppDatabase.inMemory()
        // SQLite ignore ce PRAGMA a l'interieur d'une transaction : il faut donc ecrire
        // hors transaction pour reproduire une base ayant perdu la cascade.
        try database.writer.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA foreign_keys = OFF")
            try db.execute(
                sql: """
                    INSERT INTO segment (recordingId, start, end, text)
                    VALUES (9999, 0, 1, 'orphelin')
                    """)
            try db.execute(
                sql: """
                    INSERT INTO speaker (recordingId, engineLabel, displayName)
                    VALUES (9999, 'S1', 'Orphelin')
                    """)
        }
        try database.writer.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            XCTAssertEqual(try AppDatabase.purgeOrphans(db), 2)
            XCTAssertTrue(
                try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty,
                "Plus aucune violation après nettoyage.")
        }
    }
}
