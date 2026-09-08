import Foundation
import XCTest

@testable import TranscriberCore

/// Déduction des noms de locuteurs : ce qui protège l'utilisateur d'un modèle inventif.
///
/// Le modèle sur l'appareil est petit et propose volontiers un nom plausible qui n'a jamais
/// été prononcé. Les cas ci-dessous portent moins sur l'analyse de la réponse que sur les
/// refus : nom absent du texte, nom hors de la liste des participants, nom donné deux fois.
final class IntelligenceRegressionTests: XCTestCase {

    private func makeDocument() -> TranscriptDocument {
        let recording = Recording(id: 1, sourcePath: "/tmp/reunion.wav", title: "Réunion")
        let speakers = [
            Speaker(id: 10, recordingId: 1, engineLabel: "S1", displayName: "", colorIndex: 0),
            Speaker(id: 11, recordingId: 1, engineLabel: "S2", displayName: "", colorIndex: 1),
        ]
        let segments = [
            Segment(
                id: 100, recordingId: 1, speakerId: 10, start: 0, end: 3,
                text: "Bonjour, je suis Marie Dupont.", orderIndex: 0),
            Segment(
                id: 101, recordingId: 1, speakerId: 11, start: 3, end: 6,
                text: "Enchanté Marie, moi c'est Paul.", orderIndex: 1),
        ]
        return TranscriptDocument(
            recording: recording, speakers: speakers, segments: segments, words: [:])
    }

    func testPromptUsesInvariantLabelsInsteadOfInterfaceNames() {
        let document = makeDocument()
        let labels = SpeakerNameInference.labels(for: document)
        let transcript = SpeakerNameInference.transcript(document, labels: labels)

        XCTAssertEqual(labels.map(\.label), ["SPEAKER_01", "SPEAKER_02"])
        XCTAssertTrue(transcript.hasPrefix("SPEAKER_01: Bonjour"))
        XCTAssertFalse(
            transcript.contains("Locuteur") || transcript.contains("Speaker 1"),
            "un nom affiché suit la langue de l'interface : l'analyse casserait en japonais")
    }

    func testParsesNamesDespiteMarkdownFullWidthColonsAndInvertedPairs() {
        let labels: Set<String> = ["SPEAKER_01", "SPEAKER_02", "SPEAKER_03"]
        let answer = """
            Here are the speakers:
            - **SPEAKER_01**: Marie Dupont
            SPEAKER_02：Paul
            Claire = SPEAKER_03
            """
        let parsed = SpeakerNameInference.parse(answer, labels: labels)
        XCTAssertEqual(parsed["SPEAKER_01"], "Marie Dupont")
        XCTAssertEqual(parsed["SPEAKER_02"], "Paul")
        XCTAssertEqual(
            parsed["SPEAKER_03"], "Claire", "le modèle inverse parfois la paire malgré la consigne")
    }

    func testDropsPlaceholderAnswersAndEchoedLabels() {
        XCTAssertNil(SpeakerNameInference.clean("UNKNOWN"))
        XCTAssertNil(SpeakerNameInference.clean("n/a"))
        XCTAssertNil(SpeakerNameInference.clean("SPEAKER_02"))
        XCTAssertNil(SpeakerNameInference.clean("   "))
        XCTAssertEqual(SpeakerNameInference.clean("**Marie Dupont**"), "**Marie Dupont**")
    }

    func testStripsRoleAndParenthesesFromNames() {
        XCTAssertEqual(SpeakerNameInference.clean("Marie Dupont (interviewer)"), "Marie Dupont")
        XCTAssertEqual(SpeakerNameInference.clean("Paul, journaliste"), "Paul")
        XCTAssertEqual(SpeakerNameInference.clean("\"Claire\""), "Claire")
    }

    func testRejectsNameThatWasNeverSaidInTheTranscript() {
        let document = makeDocument()
        let labels = SpeakerNameInference.labels(for: document)
        let transcript = SpeakerNameInference.transcript(document, labels: labels)
        let parsed = ["SPEAKER_01": "Marie Dupont", "SPEAKER_02": "Jean-Michel Bernard"]

        let proposals = SpeakerNameInference.proposals(
            from: parsed, labels: labels, transcript: transcript)

        XCTAssertEqual(proposals.map(\.name), ["Marie Dupont"])
        XCTAssertFalse(
            proposals.contains { $0.name.contains("Jean-Michel") },
            "un nom absent du texte est une invention du modèle, pas une déduction")
    }

    func testKeepsOnlyTheNamesTheUserListedKeepingTheirCasing() {
        let document = makeDocument()
        let labels = SpeakerNameInference.labels(for: document)
        let transcript = SpeakerNameInference.transcript(document, labels: labels)
        let parsed = ["SPEAKER_01": "marie dupont", "SPEAKER_02": "Paul"]

        let proposals = SpeakerNameInference.proposals(
            from: parsed, labels: labels, transcript: transcript, candidates: ["Marie Dupont"])

        XCTAssertEqual(proposals.count, 1)
        XCTAssertEqual(
            proposals.first?.name, "Marie Dupont",
            "la casse retenue est celle que l'utilisateur a saisie")
        XCTAssertEqual(proposals.first?.speakerId, 10)
    }

    func testGivesTheSameNameToOnlyOneSpeaker() {
        let document = makeDocument()
        let labels = SpeakerNameInference.labels(for: document)
        let transcript = SpeakerNameInference.transcript(document, labels: labels)
        let parsed = ["SPEAKER_01": "Marie Dupont", "SPEAKER_02": "Marie Dupont"]

        let proposals = SpeakerNameInference.proposals(
            from: parsed, labels: labels, transcript: transcript)

        XCTAssertEqual(proposals.count, 1)
        XCTAssertEqual(proposals.first?.speakerId, 10, "le premier à parler garde le nom")
    }

    // MARK: - Instants cités par le modèle

    func testTurnsCitedMomentsIntoPlayablePieces() {
        let text = "Le budget est arrêté [1:30], la date reste ouverte [0:10]."
        let citations = CitedMoments.citations(
            in: text, segmentStarts: [0, 10, 90, 150], duration: 200)

        XCTAssertEqual(citations.map(\.time), [90, 10])
        XCTAssertEqual(citations.map(\.label), ["1:30", "0:10"])
    }

    func testDropsACitedMomentBeyondTheRecordingDuration() {
        let citations = CitedMoments.citations(
            in: "Il le dit à [45:00].", segmentStarts: [0, 30, 60], duration: 120)

        XCTAssertTrue(
            citations.isEmpty,
            "un clic vers un instant inexistant ruine la confiance dans tout le panneau")
    }

    func testSnapsACitedMomentToTheNearestSegmentStart() {
        let citations = CitedMoments.citations(
            in: "Vers [0:32] ils tranchent.", segmentStarts: [0, 30, 90], duration: 200)

        XCTAssertEqual(
            citations.first?.time, 30,
            "le modèle cite le début d'une idée, pas la trame exacte")
    }

    func testRejectsACitedMomentTooFarFromAnySegment() {
        let citations = CitedMoments.citations(
            in: "Vers [2:00] ils tranchent.", segmentStarts: [0, 30], duration: 300)

        XCTAssertTrue(
            citations.isEmpty, "aucun segment autour : le modèle a composé un horodatage")
    }

    func testReadsFullWidthBracketsAndColonsFromAnAsianAnswer() {
        let citations = CitedMoments.citations(
            in: "予算は【1：30】で決まりました。", segmentStarts: [0, 90], duration: 200)

        XCTAssertEqual(
            citations.first?.time, 90,
            "un modèle qui rédige en japonais écrit des crochets pleine chasse")
    }

    func testIgnoresBracketsThatAreNotTimecodes() {
        let citations = CitedMoments.citations(
            in: "Voir [note 3], [12:99] et [abc].", segmentStarts: [0, 60], duration: 300)

        XCTAssertTrue(citations.isEmpty)
    }

    func testKeepsTimecodesInTheTranscriptSentToTheModel() {
        let document = makeDocument()
        let plain = LocalIntelligence().transcriptText(document)
        let stamped = LocalIntelligence().transcriptText(document, includeTimecodes: true)

        XCTAssertFalse(plain.contains("[0:00]"))
        XCTAssertTrue(
            stamped.hasPrefix("[0:00] "),
            "sans horodatage dans l'invite, le modèle ne peut citer aucun instant")
        XCTAssertTrue(stamped.contains("[0:03]"))
    }

    func testEachAnalysisGetsABudgetSmallEnoughForItsAnswer() {
        // Mesuré sur le modèle de macOS : une invite de 4 800 caractères rend un compte
        // rendu complet, à 6 800 la réponse est tronquée, à 8 800 l'appel échoue. Le budget
        // doit donc décroître quand la réponse attendue s'allonge.
        XCTAssertLessThan(
            LocalIntelligence.Budget.digest, LocalIntelligence.Budget.summary,
            "le compte rendu rend la réponse la plus longue : c'est lui qui doit le moins lire")
        XCTAssertLessThanOrEqual(LocalIntelligence.Budget.summary, 7000)
        XCTAssertLessThanOrEqual(LocalIntelligence.Budget.answer, LocalIntelligence.Budget.summary)
    }

    func testCondensedTranscriptStaysWithinItsBudget() {
        let recording = Recording(id: 1, sourcePath: "/tmp/a.wav", title: "Long", duration: 7200)
        var segments: [Segment] = []
        for index in 0..<800 {
            segments.append(
                Segment(
                    id: Int64(index + 1), recordingId: 1, start: Double(index) * 9,
                    end: Double(index) * 9 + 8,
                    text: "Une phrase de longueur ordinaire prononcée dans la réunion.",
                    orderIndex: index))
        }
        let document = TranscriptDocument(recording: recording, segments: segments)

        let text = LocalIntelligence().transcriptText(
            document, limit: LocalIntelligence.Budget.digest, includeTimecodes: true)

        XCTAssertLessThanOrEqual(
            text.count, LocalIntelligence.Budget.digest + 200,
            "un entretien de deux heures doit être condensé, sinon l'appel échoue sur la fenêtre")
        XCTAssertTrue(text.contains("[0:00]"))
    }

    func testLinkedAnswerKeepsEveryWordOfTheOriginalText() {
        let document = TranscriptDocument(
            recording: Recording(id: 1, sourcePath: "/tmp/a.wav", title: "R", duration: 400),
            segments: [
                Segment(id: 1, recordingId: 1, start: 0, end: 60, text: "un"),
                Segment(id: 2, recordingId: 1, start: 73, end: 130, text: "deux"),
                Segment(id: 3, recordingId: 1, start: 182, end: 240, text: "trois"),
            ])
        let raw = "Décision prise [1:13] par le comité, appliquée dès [3:02] selon la note."

        let attributed = CitedMoments.attributed(raw, document: document)

        XCTAssertEqual(
            String(attributed.characters), raw,
            "reconstruire le texte morceau par morceau ne doit en perdre aucun : la puce afficherait alors le seul horodatage")
        let links = attributed.runs.compactMap { $0.link }
        XCTAssertEqual(links.count, 2)
        XCTAssertEqual(CitedMoments.time(fromLink: links[0]), 73)
        XCTAssertEqual(CitedMoments.time(fromLink: links[1]), 182)
    }

    func testTextWithoutAnyCitedMomentComesBackUnchanged() {
        let document = TranscriptDocument(
            recording: Recording(id: 1, sourcePath: "/tmp/a.wav", title: "R", duration: 100),
            segments: [Segment(id: 1, recordingId: 1, start: 0, end: 100, text: "un")])
        let raw = "Aucun instant cité ici."

        let attributed = CitedMoments.attributed(raw, document: document)

        XCTAssertEqual(String(attributed.characters), raw)
        XCTAssertTrue(attributed.runs.allSatisfy { $0.link == nil })
    }

    func testAnyOtherLinkIsLeftToTheSystem() throws {
        let external = try XCTUnwrap(URL(string: "https://example.com"))
        XCTAssertNil(
            CitedMoments.time(fromLink: external),
            "une adresse ordinaire doit suivre son chemin normal, pas déplacer la lecture")
    }

    // MARK: - Écriture

    func testRenamingManySpeakersIsOneUndoableStep() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recording = try store.insert(
            Recording(sourcePath: "/tmp/a.wav", title: "Réunion", duration: 10))
        let id = try XCTUnwrap(recording.id)
        try store.replaceTranscript(
            recordingId: id,
            speakers: [
                Speaker(recordingId: id, engineLabel: "S1", displayName: "", colorIndex: 0),
                Speaker(recordingId: id, engineLabel: "S2", displayName: "", colorIndex: 1),
            ],
            segments: [
                (Segment(recordingId: id, start: 0, end: 5, text: "un", orderIndex: 0), []),
                (Segment(recordingId: id, start: 5, end: 10, text: "deux", orderIndex: 1), []),
            ],
            labelForSegment: [0: "S1", 1: "S2"])

        let document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let first = try XCTUnwrap(document.speakers.first?.id)
        let second = try XCTUnwrap(document.speakers.last?.id)

        let operations = SpeakerOperations(store: store)
        let token = try operations.renameSpeakers([first: "Marie Dupont", second: "Paul"])

        let named = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(named.speakers.compactMap { $0.isNamed ? $0.displayName : nil }.sorted(),
            ["Marie Dupont", "Paul"])

        try operations.revert(token)
        let reverted = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertTrue(
            reverted.speakers.allSatisfy { !$0.isNamed },
            "l'annulation doit rendre les locuteurs à leur étiquette recalculée")
    }
}
