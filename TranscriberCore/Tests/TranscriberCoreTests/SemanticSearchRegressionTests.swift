import Foundation
import GRDB
import NaturalLanguage
import XCTest

@testable import TranscriberCore

/// Recherche par le sens : classement mesurable, seuil, index qui suit la bibliothèque, et
/// motifs dits quand rien ne sort.
///
/// Le corpus français est celui de l'audit : deux entretiens transcrits par l'application
/// (un jardin partagé, les transports urbains), seize passages. Les requêtes reformulent un
/// passage sans en reprendre les mots, sauf trois qui en reprennent un ou deux. Avant cette
/// correction, le passage attendu sortait en tête 3 fois sur 12, et chaque requête rendait
/// tout le corpus, scores groupés entre 0,73 et 0,89.
final class SemanticSearchRegressionTests: XCTestCase {

    static let gardenFR = [
        "Bonjour et bienvenue dans cette émission consacrée au jardin partagé. Aujourd'hui, je reçois un jardinier qui s'occupe d'une parcelle collective au bord du canal depuis plusieurs années, avec une équipe de bénévoles.",
        "Merci de m'accueillir. Notre jardin est né de l'idée simple. Transformez en terrain wagon potager ouvert à tous les habitants du quartier, Sans distinctionnage ni d'expérience.",
        "Comment avez-vous convaincu la mairie de vous confier ce terrain ? J'imagine que les démarches administratives ont été longues et parfois franchement décourageantes pour les habitants.",
        "Elles ont duré presque deux ans. Nous avons présenté un dossier complet avec un plan d'arrosage, une charte de bon voisinage et une liste de bénévoles prêts à s'engager.",
        "Et aujourd'hui, combien de personnes viennent cultiver la parcelle? Est-ce que les familles du quartier participent vraiment, ou seulement quelques passionnés de jardinage",
        "? Une quarantaine de foyers sont inscrits. Le mercredi après-midi, les enfants de l'école voisine viennent planter des tomates, des courgettes et des fleurs pour attirer les abeilles.",
        "Vous parlez des abeilles, avez-vous installé des ruches, ou bien laissez-vous simplement les insectes pollinisateurs trouvaient leur chemin jusqu'au jardin au fil des saisons.",
        "Un apiculteur amateur a posé deux ruches l'an dernier. La première école de miel a été partagée lors de la fête de fin d'été, et tout le monde en garde un excellent souvenir.",
        "Pour terminer, quels conseils donneriez-vous à des habitants qui voudraient créer leur propre jardin partagé dans une autre ville, sans connaître personne au départ",
        "? Comment c'est parti, réunissez des voisins motivés et parlez-toi avec les services municipaux ? Un jardin qui fonctionne, c'est d'abord une communauté qui se retrouve chaque semaine.",
    ]

    static let transportFR = [
        "Bonjour et merci de me recevoir. Je voulais vous parler du rapport sur les transports urbains publié la semaine dernière.",
        "Avec plaisir. Ce rapport a fait beaucoup de bruit, notamment le chapitre sur le financement des lignes de tramway.",
        "Exactement. Selon les chiffres, la fréquentation a augmenté de 17% en deux ans, ce qui est considérable.",
        "Et pourtant, les budgets d'entretien n'ont pas suivi, c'est le paradoxe que nous dénonçons depuis longtemps.",
        "Quelles seraient vos préconisations concrètes pour les collectivités qui nous écoutent aujourd'hui ?",
        "D'abord sanctuariser une part du budget, ensuite mutualiser les achats entre agglomérations voisines.",
    ]

    static let bakeryEN = [
        "Welcome back to the show. Today my guest runs a small bakery downtown and has been baking bread for almost twenty years.",
        "Thanks for having me. We opened the shop in a former garage, and the first winter was really tough because the oven kept breaking down.",
        "How did you get the bank to lend you the money to start? I imagine it took a while to convince them.",
        "It took about eight months. We had to show a detailed business plan, three quotes for the equipment and letters from future customers.",
        "These days, how many people come through the door on a typical Saturday morning?",
        "Around three hundred customers. Kids from the primary school next door stop by after class to buy croissants and chocolate rolls.",
        "You mentioned sourcing earlier. Where does your flour come from, and do you work with local farmers?",
        "We buy our wheat from a cooperative of growers forty kilometres away, and they deliver every Tuesday in their own truck.",
        "To wrap up, what advice would you give someone who dreams of opening their own bakery in another town?",
        "Start small, get to know your neighbours, and talk to the town hall early. A shop that lasts is first of all a community.",
    ]

    static let meetingEN = [
        "Next item on the agenda is the quarterly budget for the marketing team, which came in fifteen percent over plan.",
        "Most of the overspend came from the trade show in Berlin; the booth cost twice what we expected.",
        "Ridership on the new bus line doubled in two years, which nobody predicted.",
        "Yet maintenance funding hasn't kept up, and the depot is short of mechanics.",
        "Sarah will send the revised timeline to the client by Friday, and Tom will book the meeting room.",
        "We agreed to postpone the product launch until the security audit is finished.",
    ]

    // MARK: - Corpus

    private func makeStore() throws -> LibraryStore {
        LibraryStore(database: try AppDatabase.inMemory())
    }

    @discardableResult
    private func addRecording(
        _ store: LibraryStore, title: String, language: String?, texts: [String],
        status: RecordingStatus = .done
    ) throws -> Int64 {
        var recording = Recording(sourcePath: "/tmp/\(title).wav", title: title, duration: 60)
        recording.language = language
        recording.status = status
        let inserted = try store.insert(recording)
        let id = try XCTUnwrap(inserted.id)
        let speakers = [
            Speaker(recordingId: id, engineLabel: "S1", displayName: "", colorIndex: 0),
            Speaker(recordingId: id, engineLabel: "S2", displayName: "", colorIndex: 1),
        ]
        let segments = texts.enumerated().map { index, text in
            (
                segment: Segment(
                    recordingId: id, start: Double(index) * 8, end: Double(index) * 8 + 7,
                    text: text, orderIndex: index),
                words: [Word]()
            )
        }
        // Deux voix qui alternent, comme dans les entretiens du corpus.
        let labels: [Int: String?] = Dictionary(
            uniqueKeysWithValues: segments.indices.map { ($0, $0 % 2 == 0 ? "S1" : "S2") })
        try store.replaceTranscript(
            recordingId: id, speakers: speakers, segments: segments, labelForSegment: labels)
        return id
    }

    private func requireLanguages(_ codes: String...) throws {
        for code in codes where !SemanticIndex.isAvailable(for: code) {
            throw XCTSkip("Le plongement de mots \(code) du système est indisponible ici.")
        }
    }

    /// Rang du premier passage attendu, à partir de 1, ou nil s'il ne sort pas.
    private func rank(of expected: Set<String>, in results: [SemanticIndex.Result]) -> Int? {
        results.firstIndex { expected.contains($0.text) }.map { $0 + 1 }
    }

    // MARK: - Classement

    func testParaphrasedQueriesFindTheExpectedPassageFirstInFrench() throws {
        try requireLanguages("fr")
        let store = try makeStore()
        let garden = try addRecording(store, title: "Jardin", language: "fr", texts: Self.gardenFR)
        let transport = try addRecording(
            store, title: "Transports", language: "fr", texts: Self.transportFR)
        let index = SemanticIndex(store: store)
        try index.index(recordingId: garden)
        try index.index(recordingId: transport)

        let g = Self.gardenFR
        let t = Self.transportFR
        let queries: [(String, Set<String>)] = [
            ("écoliers qui sèment des légumes", [g[5]]),
            ("élevage d'insectes producteurs de miel", [g[7]]),
            ("obtenir un terrain auprès de la commune", [g[2]]),
            ("financement des tramways", [t[1]]),
            ("hausse du nombre de voyageurs", [t[2]]),
            ("l'argent pour la maintenance manque", [t[3]]),
            ("conseils pour lancer un potager collectif", [g[8], g[9]]),
            ("combien de familles participent", [g[4], g[5]]),
            ("acheter ensemble entre villes proches", [t[5]]),
            ("la paperasse avec l'administration a pris du temps", [g[2], g[3]]),
            ("quel est le paradoxe dénoncé", [t[3]]),
            ("fête de fin d'été", [g[7]]),
        ]
        var first = 0
        var reciprocal = 0.0
        var ranks: [Int] = []
        for (query, expected) in queries {
            let results = try index.search(query, minimumSimilarity: 0)
            let position = rank(of: expected, in: results)
            ranks.append(position ?? 0)
            if position == 1 { first += 1 }
            reciprocal += position.map { 1 / Double($0) } ?? 0
        }
        let mrr = reciprocal / Double(queries.count)
        XCTAssertGreaterThanOrEqual(
            first, 7, "passage attendu en tête : \(first) sur 12, rangs \(ranks)")
        XCTAssertGreaterThanOrEqual(mrr, 0.65, "rang réciproque moyen \(mrr), rangs \(ranks)")
    }

    func testParaphrasedQueriesFindTheExpectedPassageFirstInEnglish() throws {
        try requireLanguages("en")
        let store = try makeStore()
        let bakery = try addRecording(store, title: "Bakery", language: "en", texts: Self.bakeryEN)
        let meeting = try addRecording(store, title: "Meeting", language: "en", texts: Self.meetingEN)
        let index = SemanticIndex(store: store)
        try index.index(recordingId: bakery)
        try index.index(recordingId: meeting)

        let b = Self.bakeryEN
        let m = Self.meetingEN
        let queries: [(String, Set<String>)] = [
            ("children buying pastries after school", [b[5]]),
            ("getting a loan from the bank", [b[2], b[3]]),
            ("where the grain comes from", [b[6], b[7]]),
            ("how many visitors on weekends", [b[4], b[5]]),
            ("tips for starting a bakery elsewhere", [b[8], b[9]]),
            ("spending more than planned on advertising", [m[0], m[1]]),
            ("more passengers on public transport", [m[2]]),
            ("not enough money to repair the buses", [m[3]]),
            ("delay the release because of security checks", [m[5]]),
            ("the oven was broken in the first winter", [b[1]]),
        ]
        var first = 0
        var ranks: [Int] = []
        for (query, expected) in queries {
            let position = rank(of: expected, in: try index.search(query, minimumSimilarity: 0))
            ranks.append(position ?? 0)
            if position == 1 { first += 1 }
        }
        // Le plongement de phrase en plaçait déjà huit en tête : le seuil exige mieux.
        XCTAssertGreaterThanOrEqual(first, 9, "passage attendu en tête : \(first) sur 10, rangs \(ranks)")
    }

    // MARK: - Seuil

    /// Une requête qui reprend les mots d'un passage ne doit plus rendre le corpus entier.
    func testAPreciseQueryKeepsOnlyTheMatchingPassages() throws {
        try requireLanguages("fr")
        let store = try makeStore()
        let garden = try addRecording(store, title: "Jardin", language: "fr", texts: Self.gardenFR)
        let transport = try addRecording(
            store, title: "Transports", language: "fr", texts: Self.transportFR)
        let index = SemanticIndex(store: store)
        try index.index(recordingId: garden)
        try index.index(recordingId: transport)

        let results = try index.search("financement des tramways")

        XCTAssertEqual(results.first?.text, Self.transportFR[1])
        XCTAssertLessThanOrEqual(
            results.count, 3, "le seuil relatif écarte les passages sans rapport, \(results.count) rendus")
    }

    func testAnUnrelatedQueryReturnsNothing() throws {
        try requireLanguages("fr")
        let store = try makeStore()
        let garden = try addRecording(store, title: "Jardin", language: "fr", texts: Self.gardenFR)
        let transport = try addRecording(
            store, title: "Transports", language: "fr", texts: Self.transportFR)
        let index = SemanticIndex(store: store)
        try index.index(recordingId: garden)
        try index.index(recordingId: transport)

        for query in ["résultats du match de football", "panne de voiture électrique"] {
            XCTAssertTrue(
                try index.search(query).isEmpty,
                "« \(query) » n'a aucun rapport avec le corpus et ne doit rien rendre")
        }
    }

    // MARK: - Index qui suit la bibliothèque

    /// Un fichier transcrit après l'indexation ressort sans qu'il faille réindexer à la main.
    func testARecordingTranscribedAfterIndexingIsFoundWithoutReindexing() async throws {
        try requireLanguages("fr")
        let store = try makeStore()
        let garden = try addRecording(store, title: "Jardin", language: "fr", texts: Self.gardenFR)
        let index = SemanticIndex(store: store)
        try index.index(recordingId: garden)
        let transport = try addRecording(
            store, title: "Transports", language: "fr", texts: Self.transportFR)

        let outcome = try await index.searchOutcome("financement des tramways")

        XCTAssertEqual(outcome.results.first?.recordingId, transport)
        XCTAssertEqual(outcome.refreshedRecordings, 1)
        XCTAssertEqual(outcome.pendingRecordings, 0)
    }

    /// Trop de passages à indexer pour le faire pendant la recherche : elle porte sur ce qui
    /// l'est déjà, et dit ce qui reste.
    func testALargeBacklogIsReportedInsteadOfIndexedDuringTheSearch() async throws {
        try requireLanguages("fr")
        let store = try makeStore()
        let garden = try addRecording(store, title: "Jardin", language: "fr", texts: Self.gardenFR)
        let index = SemanticIndex(store: store)
        try index.index(recordingId: garden)
        try addRecording(store, title: "Transports", language: "fr", texts: Self.transportFR)

        let outcome = try await index.searchOutcome("écoliers qui sèment des légumes", refreshLimit: 3)

        XCTAssertEqual(outcome.refreshedRecordings, 0)
        XCTAssertEqual(outcome.pendingRecordings, 1)
        XCTAssertEqual(outcome.results.first?.text, Self.gardenFR[5])
    }

    /// Une correction de texte change ce que la recherche compare.
    func testAnEditedPassageIsSearchedOnItsNewText() async throws {
        try requireLanguages("fr")
        let store = try makeStore()
        let transport = try addRecording(
            store, title: "Transports", language: "fr", texts: Self.transportFR)
        let index = SemanticIndex(store: store)
        try index.index(recordingId: transport)
        let document = try XCTUnwrap(store.loadDocument(recordingId: transport))
        let edited = try XCTUnwrap(document.segments[1].id)
        _ = try SpeakerOperations(store: store).updateText(
            segmentId: edited, text: "Le chapitre sur la rénovation des piscines municipales.")

        XCTAssertTrue(
            try index.search("financement des tramways").allSatisfy { $0.segmentId != edited },
            "un passage corrigé ne doit plus ressortir pour un texte qu'il n'a plus")
        let outcome = try await index.searchOutcome("rénovation des piscines")
        XCTAssertEqual(outcome.results.first?.segmentId, edited)
    }

    func testOnlyTheChangedPassageIsRecomputed() throws {
        try requireLanguages("fr")
        let store = try makeStore()
        let garden = try addRecording(store, title: "Jardin", language: "fr", texts: Self.gardenFR)
        let index = SemanticIndex(store: store)
        try index.index(recordingId: garden)
        let document = try XCTUnwrap(store.loadDocument(recordingId: garden))
        _ = try SpeakerOperations(store: store).updateText(
            segmentId: try XCTUnwrap(document.segments[3].id), text: "Deux années de démarches.")

        let report = try index.refresh()

        XCTAssertEqual(report.indexedRecordings, 1)
        XCTAssertEqual(report.computedSegments, 1, "les neuf autres passages gardent leurs termes")
        XCTAssertTrue(try index.status().isUpToDate)
    }

    /// Un retraitement remplace tous les segments, et leurs empreintes partent en cascade :
    /// l'enregistrement doit revenir dans la liste de ce qui reste à indexer.
    func testAReprocessedRecordingIsListedAsStale() throws {
        try requireLanguages("fr")
        let store = try makeStore()
        let garden = try addRecording(store, title: "Jardin", language: "fr", texts: Self.gardenFR)
        let index = SemanticIndex(store: store)
        try index.index(recordingId: garden)
        XCTAssertTrue(try index.status().isUpToDate)

        try store.replaceTranscript(
            recordingId: garden,
            speakers: [Speaker(recordingId: garden, engineLabel: "S1", displayName: "", colorIndex: 0)],
            segments: [
                (Segment(recordingId: garden, start: 0, end: 5, text: Self.gardenFR[0], orderIndex: 0), [])
            ],
            labelForSegment: [0: "S1"])

        XCTAssertEqual(try index.status().staleRecordingIds, [garden])
    }

    func testTheStatusSeparatesStaleFromUnsupportedRecordings() throws {
        try requireLanguages("fr")
        let store = try makeStore()
        let garden = try addRecording(store, title: "Jardin", language: "fr", texts: Self.gardenFR)
        let index = SemanticIndex(store: store)
        try index.index(recordingId: garden)
        let transport = try addRecording(
            store, title: "Transports", language: "fr", texts: Self.transportFR)
        try addRecording(
            store, title: "Tuin", language: "nl",
            texts: ["Welkom bij dit programma over de gedeelde moestuin in de wijk."])
        try addRecording(
            store, title: "En cours", language: "fr", texts: Self.transportFR, status: .processing)

        let status = try index.status()

        XCTAssertEqual(status.upToDateRecordings, 1)
        XCTAssertEqual(status.staleRecordingIds, [transport])
        XCTAssertEqual(status.staleSegments, Self.transportFR.count)
        XCTAssertEqual(
            status.unsupportedRecordings, ["nl": 1],
            "une langue que le système ne couvre pas n'est pas « à indexer » : l'indexer n'y changerait rien")
    }

    /// Un index écrit par la version précédente (vecteur de phrase, sans termes) est à refaire.
    func testAnIndexWrittenByThePreviousVersionIsRebuilt() throws {
        try requireLanguages("fr")
        let store = try makeStore()
        let transport = try addRecording(
            store, title: "Transports", language: "fr", texts: Self.transportFR)
        let document = try XCTUnwrap(store.loadDocument(recordingId: transport))
        try store.database.write { db in
            for segment in document.segments {
                try SegmentEmbedding(
                    segmentId: try XCTUnwrap(segment.id), recordingId: transport,
                    vector: VectorCodec.encode([0.5, 0.5])
                ).insert(db)
            }
        }
        let index = SemanticIndex(store: store)
        XCTAssertEqual(try index.status().staleRecordingIds, [transport])
        XCTAssertTrue(try index.search("financement des tramways").isEmpty)

        try index.refresh()

        XCTAssertEqual(try index.search("financement des tramways").first?.text, Self.transportFR[1])
    }

    // MARK: - Langues

    func testTheCoveredLanguagesAreListed() throws {
        try requireLanguages("fr", "en")
        let covered = SemanticIndex.supportedLanguages()
        XCTAssertTrue(covered.contains("fr"))
        XCTAssertTrue(covered.contains("en"))
        XCTAssertFalse(covered.contains("nl"), "le néerlandais n'a pas de plongement sur ce système")
        XCTAssertTrue(
            SemanticIndex.supportedLanguagesList().contains(LanguageDetector.displayName(for: "fr")))
    }

    /// Une requête écrite dans une langue que le système ne couvre pas reçoit une explication,
    /// pas le conseil d'indexer la bibliothèque.
    func testAQueryInAnUncoveredLanguageExplainsWhy() async throws {
        try requireLanguages("fr")
        let store = try makeStore()
        let garden = try addRecording(store, title: "Jardin", language: "fr", texts: Self.gardenFR)
        try SemanticIndex(store: store).index(recordingId: garden)

        let outcome = try await SemanticIndex(store: store).searchOutcome(
            "Hoeveel gezinnen nemen deel aan de gemeenschappelijke moestuin?")

        XCTAssertTrue(outcome.results.isEmpty)
        XCTAssertEqual(outcome.emptyReason, .languageNotSupported("nl"))
        XCTAssertTrue(
            outcome.emptyReason?.message.contains(LanguageDetector.displayName(for: "fr")) ?? false,
            "le message nomme les langues couvertes")
    }

    func testARequestedLanguageWithoutIndexedRecordingSaysSo() async throws {
        try requireLanguages("fr", "de")
        let store = try makeStore()
        let garden = try addRecording(store, title: "Jardin", language: "fr", texts: Self.gardenFR)
        try SemanticIndex(store: store).index(recordingId: garden)

        let outcome = try await SemanticIndex(store: store).searchOutcome(
            "Gemeinschaftsgarten", language: "de")

        XCTAssertEqual(outcome.emptyReason, .languageNotIndexed("de"))
    }

    func testATooShortQueryIsNotSearched() async throws {
        let store = try makeStore()
        let outcome = try await SemanticIndex(store: store).searchOutcome("ab")
        XCTAssertEqual(outcome.emptyReason, .queryTooShort)
    }

    func testAnEmptyIndexSaysSo() async throws {
        let store = try makeStore()
        let outcome = try await SemanticIndex(store: store).searchOutcome(
            "financement des tramways", refreshLimit: 0)
        XCTAssertEqual(outcome.emptyReason, .nothingIndexed)
    }

    // MARK: - Coût

    /// Recherche sur vingt mille passages : l'ancienne voie relisait tout le texte et décodait
    /// un vecteur de 640 nombres par passage (0,11 s à 51 heures, 0,42 s et 237 Mo à
    /// 200 heures). Les termes sont écrits directement, l'indexation n'étant pas l'objet du test.
    func testSearchingTwentyThousandPassagesStaysQuick() throws {
        try requireLanguages("fr")
        let store = try makeStore()
        let index = SemanticIndex(store: store)
        let base = Self.gardenFR + Self.transportFR
        let model = try XCTUnwrap(SemanticTerms.embedding(for: "fr"))
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        let terms = base.map {
            SemanticTerms.joined(
                SemanticTerms.terms(in: $0, language: .french, embedding: model, tagger: tagger))
        }
        for batch in 0..<20 {
            let texts = (0..<1000).map { base[$0 % base.count] + " \(batch)-\($0)" }
            let id = try addRecording(store, title: "Lot \(batch)", language: "fr", texts: texts)
            let document = try XCTUnwrap(store.loadDocument(recordingId: id))
            try store.database.write { db in
                for (position, segment) in document.segments.enumerated() {
                    try db.execute(
                        sql: """
                            INSERT INTO segmentEmbedding
                                (segmentId, recordingId, vector, terms, sourceText, language)
                            VALUES (?, ?, X'', ?, ?, 'fr')
                            """,
                        arguments: [
                            segment.id, id, terms[position % base.count] + " \(batch)-\(position)",
                            segment.text,
                        ])
                }
            }
        }
        XCTAssertTrue(try index.status().isUpToDate)

        let start = Date()
        let results = try index.search("écoliers qui sèment des légumes")
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(results.first?.text.hasPrefix(Self.gardenFR[5]), true)
        XCTAssertLessThan(elapsed, 1.0, "recherche sur 20 000 passages en \(elapsed) s")
    }
}
