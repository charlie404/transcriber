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
        // Le dossier seul, sans ses sous-dossiers : la clause reste une simple égalité.
        filters.includesSubfolders = false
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

    // MARK: - D5-16 · Japonais et chinois

    private func insertTranscript(_ store: LibraryStore, title: String, text: String) throws -> Int64 {
        let recording = try store.insert(Recording(sourcePath: "/tmp/\(title).wav", title: title))
        let id = try XCTUnwrap(recording.id)
        try store.replaceTranscript(
            recordingId: id, speakers: [],
            segments: [(Segment(recordingId: id, start: 0, end: 3, text: text), [])],
            labelForSegment: [:])
        return id
    }

    /// unicode61 ne coupe une suite d'idéogrammes qu'aux espaces et à la ponctuation : un
    /// mot n'était trouvé que s'il ouvrait une phrase.
    func testFindsAJapaneseWordInTheMiddleOfASentence() throws {
        let store = try makeStore()
        let id = try insertTranscript(store, title: "会議", text: "今日は東京で会議があります。")

        XCTAssertEqual(try store.search("東京").map(\.recordingId), [id])
        XCTAssertEqual(try store.search("会議").map(\.recordingId), [id])
    }

    func testFindsAChineseWordInTheMiddleOfASentence() throws {
        let store = try makeStore()
        let id = try insertTranscript(store, title: "预算", text: "我们明天开会讨论预算。")

        XCTAssertEqual(try store.search("预算").map(\.recordingId), [id])
        var filters = SearchFilters()
        filters.query = "开会"
        XCTAssertEqual(try store.search(filters: filters).map(\.recordingId), [id])
    }

    /// Un seul idéogramme est un mot à part entière (猫, le chat).
    func testASingleIdeographIsAValidQuery() throws {
        let store = try makeStore()
        let id = try insertTranscript(store, title: "猫", text: "うちの猫はよく眠る。")

        XCTAssertEqual(try store.search("猫").map(\.recordingId), [id])
        XCTAssertTrue(SearchFilters.isSearchable("猫"))
        XCTAssertFalse(SearchFilters.isSearchable("a"), "une lettre latine seule n'est pas cherchée")
        XCTAssertTrue(SearchFilters.isSearchable("ab"))
    }

    func testFindsAJapaneseWordInTheNotes() throws {
        let store = try makeStore()
        let recording = try store.insert(Recording(sourcePath: "/tmp/n.wav", title: "メモ"))
        let id = try XCTUnwrap(recording.id)
        try store.updateNotes(recordingId: id, notes: "来週は大阪で予算を確認する。")

        XCTAssertEqual(try store.searchNotes("大阪").map(\.recordingId), [id])
    }

    /// Le découpage des idéogrammes ne doit rien changer aux langues à espaces.
    func testLatinSearchIsUnchanged() throws {
        let store = try makeStore()
        let id = try insertTranscript(store, title: "Été", text: "L'été dernier, nous avons voté.")

        XCTAssertEqual(try store.search("ete").map(\.recordingId), [id])
        XCTAssertEqual(try store.search("vot").map(\.recordingId), [id])
    }

    /// Le découpage par idéogramme ne doit pas abîmer l'extrait surligné qui accompagne un
    /// résultat.
    func testAJapaneseSnippetKeepsTheSentenceReadable() throws {
        let store = try makeStore()
        _ = try insertTranscript(store, title: "会議", text: "今日は東京で会議があります。")

        let snippet = try XCTUnwrap(store.search("東京").first?.snippet)

        XCTAssertEqual(
            snippet, "今日は⟦東京⟧で会議があります。",
            "le surlignage désigne le mot cherché, pas toute la phrase qui le contient")
    }

    // MARK: - D5-09 · Filtres par étiquette et par période

    func testPeriodFilterFollowsTheRecordingDateThenTheImportDate() throws {
        let store = try makeStore()
        let march = Date(timeIntervalSince1970: 1_772_323_200)  // 1er mars 2026
        let september = Date(timeIntervalSince1970: 1_788_220_800)  // 1er septembre 2026
        var spring = Recording(
            sourcePath: "/tmp/mars.wav", title: "Mars", importedAt: september, recordedAt: march)
        spring = try store.insert(spring)
        let autumn = try store.insert(
            Recording(sourcePath: "/tmp/sept.wav", title: "Septembre", importedAt: september))
        for (recording, text) in [(spring, "budget de printemps"), (autumn, "budget d'automne")] {
            let id = try XCTUnwrap(recording.id)
            try store.replaceTranscript(
                recordingId: id, speakers: [],
                segments: [(Segment(recordingId: id, start: 0, end: 2, text: text), [])],
                labelForSegment: [:])
        }

        var filters = SearchFilters()
        filters.query = "budget"
        filters.periodStart = march.addingTimeInterval(-86_400)
        filters.periodEnd = march.addingTimeInterval(86_400 * 30)

        XCTAssertEqual(
            try store.search(filters: filters).map(\.recordingId), [spring.id],
            "un entretien de mars importé en septembre reste un entretien de mars")
    }

    func testTagFilterKeepsOnlyTaggedRecordings() throws {
        let store = try makeStore()
        let seeded = try seed(store)
        let tag = try XCTUnwrap(try store.createTag(name: "Presse").id)
        try store.addTag(tag, to: [seeded.outside])

        var filters = SearchFilters()
        filters.query = "tramways"
        filters.tagIds = [tag]

        XCTAssertEqual(try store.search(filters: filters).map(\.recordingId), [seeded.outside])
    }

    // MARK: - D5-11 · Retrouver un enregistrement par son titre

    func testFindsARecordingByItsTitleEvenIfTheWordIsNeverSpoken() throws {
        let store = try makeStore()
        let seeded = try seed(store)

        var filters = SearchFilters()
        filters.query = "presse"
        let hits = try store.searchTitles(filters: filters)

        XCTAssertEqual(hits.map(\.recordingId), [seeded.inside])
        XCTAssertTrue(hits.first?.snippet.contains("⟦") ?? false)
        XCTAssertTrue(try store.search(filters: filters).isEmpty, "le mot n'est prononcé nulle part")
    }

    func testTitleSearchHonoursTheFolderFilter() throws {
        let store = try makeStore()
        let seeded = try seed(store)

        var filters = SearchFilters()
        filters.query = "réunion"
        filters.folderId = seeded.folderId
        XCTAssertTrue(try store.searchTitles(filters: filters).isEmpty)

        filters.folderId = nil
        XCTAssertEqual(try store.searchTitles(filters: filters).map(\.recordingId), [seeded.outside])
    }

    func testTitleSearchFindsAJapaneseTitle() throws {
        let store = try makeStore()
        let id = try insertTranscript(store, title: "東京支社の定例会議", text: "こんにちは")

        var filters = SearchFilters()
        filters.query = "定例"
        XCTAssertEqual(try store.searchTitles(filters: filters).map(\.recordingId), [id])
    }

    /// Une bibliothèque créée par la version précédente passe au nouveau tokeniseur sans rien
    /// perdre : sa mise à niveau réindexe le texte déjà transcrit.
    func testUpgradingAnExistingLibraryReindexesItsText() throws {
        var config = Configuration()
        config.prepareDatabase { db in try AppDatabase.prepare(db) }
        let queue = try DatabaseQueue(configuration: config)
        try AppDatabase.migrator.migrate(queue, upTo: "v7.conversations")
        try queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO recording (id, sourcePath, title, mediaKind, importedAt, status, stage, notes)
                    VALUES (1, '/tmp/ancien.wav', 'Ancien entretien', 'audio', '2026-01-01 10:00:00', 'done', 'completed', '大阪の予算')
                    """)
            try db.execute(
                sql: """
                    INSERT INTO segment (id, recordingId, start, end, text)
                    VALUES (1, 1, 0, 2, '今日は東京で会議があります。'), (2, 1, 2, 4, 'Le budget est voté.')
                    """)
        }

        let store = LibraryStore(database: try AppDatabase(writer: queue))

        XCTAssertEqual(try store.search("東京").map(\.segmentId), [1])
        XCTAssertEqual(try store.search("budget").map(\.segmentId), [2])
        XCTAssertEqual(try store.searchNotes("予算").map(\.recordingId), [1])
        XCTAssertEqual(
            try store.loadDocument(recordingId: 1)?.segments.map(\.isReviewed), [false, false])
    }

    /// Le déclencheur ne réindexe plus qu'au changement de texte : il doit continuer de suivre
    /// le texte, et seulement lui.
    func testTheIndexFollowsTextChangesAndOnlyThem() throws {
        let store = try makeStore()
        let id = try insertTranscript(store, title: "Suivi", text: "le chalutier rentre")
        let segmentId = try XCTUnwrap(store.loadDocument(recordingId: id)?.segments.first?.id)
        let ops = SpeakerOperations(store: store)

        try ops.updateText(segmentId: segmentId, text: "le caboteur rentre")
        XCTAssertTrue(try store.search("chalutier").isEmpty)
        XCTAssertEqual(try store.search("caboteur").map(\.segmentId), [segmentId])

        try ops.markReviewed(segmentIds: [segmentId], reviewed: false)
        try ops.reassign(segmentIds: [segmentId], to: nil)
        XCTAssertEqual(try store.search("caboteur").map(\.segmentId), [segmentId])

        var recording = try XCTUnwrap(store.recording(id: id))
        recording.title = "Port de pêche"
        try store.update(recording)
        var filters = SearchFilters()
        filters.query = "pêche"
        XCTAssertEqual(try store.searchTitles(filters: filters).map(\.recordingId), [id])
        filters.query = "suivi"
        XCTAssertTrue(try store.searchTitles(filters: filters).isEmpty)
    }

    // MARK: - D5-08 · Le filtre de dossier descend dans les sous-dossiers

    func testFolderFilterIncludesSubfolders() throws {
        let store = try makeStore()
        let clients = try store.createFolder(name: "Clients")
        let clientA = try store.createFolder(name: "Client A", parentId: clients.id)
        let id = try insertTranscript(store, title: "Entretien A", text: "Le budget du client.")
        try store.move(recordingIds: [id], toFolder: clientA.id)

        var filters = SearchFilters()
        filters.query = "budget"
        filters.folderId = clients.id
        XCTAssertEqual(
            try store.search(filters: filters).map(\.recordingId), [id],
            "filtrer sur « Clients » doit trouver ce qui est rangé dans ses sous-dossiers")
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
