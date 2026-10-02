import AVFoundation
import Foundation
import XCTest

@testable import TranscriberCore

/// Le préfixe de locuteur des exports, résolu dans la même table que le code.
/// Écrire « Marie: » en dur ferait échouer la suite sur une machine non anglophone.
private func speakerPrefix(_ name: String) -> String {
    String(
        format: NSLocalizedString(
            "export.speakerPrefix", bundle: CoreResources.bundle, value: "%@: ", comment: ""),
        name)
}

final class TranscriptMergerTests: XCTestCase {

    private func word(_ text: String, _ start: Double, _ end: Double, _ confidence: Double = 1)
        -> TranscribedWord
    {
        TranscribedWord(text: text, start: start, end: end, confidence: confidence)
    }

    func testAssignsWordsToOverlappingSpeakerTurns() {
        let words = [
            word("Bonjour", 0.0, 0.5), word("Marie", 0.5, 1.0),
            word("Bonjour", 2.0, 2.5), word("Paul", 2.5, 3.0),
        ]
        let turns = [
            DiarizedSegment(speakerLabel: "S1", start: 0, end: 1.2),
            DiarizedSegment(speakerLabel: "S2", start: 1.8, end: 3.2),
        ]
        let merged = TranscriptMerger.merge(words: words, diarization: turns)
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].speakerLabel, "S1")
        XCTAssertEqual(merged[0].text, "Bonjour Marie")
        XCTAssertEqual(merged[1].speakerLabel, "S2")
        XCTAssertEqual(merged[1].text, "Bonjour Paul")
    }

    func testBreaksSegmentOnLongPause() {
        let words = [word("un", 0, 0.4), word("deux", 0.5, 0.9), word("trois", 5.0, 5.4)]
        let turns = [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]
        let merged = TranscriptMerger.merge(words: words, diarization: turns)
        XCTAssertEqual(merged.count, 2, "une pause longue doit ouvrir un nouveau segment")
    }

    func testSmoothsIsolatedSpeakerAssignment() {
        // Un mot isolé attribué à un autre locuteur entre deux voisins identiques est
        // presque toujours une erreur de frontière.
        let words = [word("a", 0, 0.2), word("b", 0.25, 0.45), word("c", 0.5, 0.7)]
        let turns = [
            DiarizedSegment(speakerLabel: "S1", start: 0, end: 0.24),
            DiarizedSegment(speakerLabel: "S2", start: 0.24, end: 0.46),
            DiarizedSegment(speakerLabel: "S1", start: 0.46, end: 1),
        ]
        let merged = TranscriptMerger.merge(words: words, diarization: turns)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].speakerLabel, "S1")
    }

    func testFrenchPunctuationSpacing() {
        let words = [word("Vraiment", 0, 0.4), word("?", 0.4, 0.5), word("Oui", 0.6, 0.9), word(",", 0.9, 1.0)]
        let text = TranscriptMerger.joinWords(words)
        XCTAssertEqual(text, "Vraiment\u{202F}? Oui,")
    }

    func testKeepsTurnsWhenNoSpeechRecognized() {
        let turns = [DiarizedSegment(speakerLabel: "S1", start: 0, end: 3)]
        let merged = TranscriptMerger.merge(words: [], diarization: turns)
        XCTAssertEqual(merged.count, 1)
        // Le tour est gardé, marqué inaudible : un segment au texte vide passait pour une
        // transcription.
        XCTAssertEqual(merged[0].text, TranscriptMerger.inaudibleMarker)
        XCTAssertTrue(merged[0].isInaudible)
    }
}

final class TextPostProcessorTests: XCTestCase {

    func testRemovesFillers() {
        let words = [
            TranscribedWord(text: "euh", start: 0, end: 0.2),
            TranscribedWord(text: "bonjour", start: 0.2, end: 0.6),
        ]
        let options = TextPostProcessor.Options(removeFillers: true)
        let result = TextPostProcessor.apply(options, to: words, language: "fr")
        XCTAssertEqual(result.map(\.text), ["bonjour"])
    }

    func testRemovesFillersOfTheTranscriptLanguageOnly() {
        // Sur un transcript anglais, « uh » part et « bah » reste : la liste suit la langue
        // du transcript, jamais celle de l'interface ni un français par défaut.
        let words = [
            TranscribedWord(text: "uh", start: 0, end: 0.2),
            TranscribedWord(text: "bah", start: 0.2, end: 0.4),
            TranscribedWord(text: "hello", start: 0.4, end: 0.8),
        ]
        let options = TextPostProcessor.Options(removeFillers: true)
        let result = TextPostProcessor.apply(options, to: words, language: "en")
        XCTAssertEqual(result.map(\.text), ["bah", "hello"])
    }

    func testKeepsEverythingWhenLanguageIsUnknown() {
        // Langue absente : rien n'est retiré, surtout pas selon une liste choisie au hasard.
        let words = [
            TranscribedWord(text: "euh", start: 0, end: 0.2),
            TranscribedWord(text: "uh", start: 0.2, end: 0.4),
            TranscribedWord(text: "bonjour", start: 0.4, end: 0.8),
        ]
        let options = TextPostProcessor.Options(removeFillers: true)
        XCTAssertEqual(
            TextPostProcessor.apply(options, to: words).map(\.text),
            ["euh", "uh", "bonjour"])
        XCTAssertEqual(
            TextPostProcessor.apply(options, to: words, language: "xx").map(\.text),
            ["euh", "uh", "bonjour"])
    }

    func testRegionalVariantFallsBackToBaseLanguage() {
        XCTAssertEqual(
            TextPostProcessor.Options.fillers(for: "pt-BR"),
            TextPostProcessor.Options.fillers(for: "pt"))
        XCTAssertEqual(
            TextPostProcessor.Options.fillers(for: "zh-Hans"),
            TextPostProcessor.Options.fillers(for: "zh"))
        XCTAssertEqual(
            TextPostProcessor.Options.fillers(for: "en_US"),
            TextPostProcessor.Options.fillers(for: "en"))
        XCTAssertFalse(TextPostProcessor.Options.fillers(for: "pt-BR").isEmpty)
        XCTAssertTrue(TextPostProcessor.Options.fillers(for: nil).isEmpty)
    }

    func testEveryTranscribedLanguageHasFillers() {
        // Sans liste pour une langue transcrite, le réglage « retirer les hésitations »
        // resterait sans effet sans que rien ne le signale.
        for code in LanguageDetector.supportedCodes {
            XCTAssertFalse(
                TextPostProcessor.Options.fillers(for: code).isEmpty,
                "aucune hésitation listée pour \(code)")
        }
    }

    func testKeepsRealWordsThatDifferFromAFillerOnlyByAnAccent() {
        // Le repli des accents supprimait de vrais mots : « îi », clitique roumain
        // (« îi spun »), tombait sur l'hésitation « îî », et « oo », forme parlée de
        // l'impératif finnois « ole » (« oo hiljaa »), sur l'hésitation « öö ».
        let options = TextPostProcessor.Options(removeFillers: true)

        let romanian = [
            TranscribedWord(text: "îi", start: 0, end: 0.2),
            TranscribedWord(text: "îî", start: 0.2, end: 0.4),
            TranscribedWord(text: "spun", start: 0.4, end: 0.8),
        ]
        XCTAssertEqual(
            TextPostProcessor.apply(options, to: romanian, language: "ro").map(\.text),
            ["îi", "spun"])

        let finnish = [
            TranscribedWord(text: "oo", start: 0, end: 0.2),
            TranscribedWord(text: "öö", start: 0.2, end: 0.4),
            TranscribedWord(text: "hiljaa", start: 0.4, end: 0.8),
        ]
        XCTAssertEqual(
            TextPostProcessor.apply(options, to: finnish, language: "fi").map(\.text),
            ["oo", "hiljaa"])
    }

    func testKeepsInterjectionsCloseToAnAccentedFiller() {
        // « öh » ne doit emporter ni le « oh » suédois ou finnois, ni « äh » l'allemand « ah ».
        let options = TextPostProcessor.Options(removeFillers: true)
        let oh = [
            TranscribedWord(text: "oh", start: 0, end: 0.2),
            TranscribedWord(text: "öh", start: 0.2, end: 0.4),
        ]
        XCTAssertEqual(
            TextPostProcessor.apply(options, to: oh, language: "sv").map(\.text), ["oh"])
        XCTAssertEqual(
            TextPostProcessor.apply(options, to: oh, language: "fi").map(\.text), ["oh"])

        let german = [
            TranscribedWord(text: "ah", start: 0, end: 0.2),
            TranscribedWord(text: "äh", start: 0.2, end: 0.4),
            TranscribedWord(text: "ja", start: 0.4, end: 0.6),
        ]
        XCTAssertEqual(
            TextPostProcessor.apply(options, to: german, language: "de").map(\.text),
            ["ah", "ja"])
    }

    func testAccentStrippedFillersSurviveUnlessListedAsSuch() {
        // Garde-fou sur toute la table : si le repli des diacritiques revenait dans la
        // comparaison, la forme sans accent de chaque hésitation serait supprimée alors
        // qu'elle est souvent un vrai mot. Une graphie sans accent ne doit valoir que si
        // elle figure explicitement dans la liste de sa langue.
        let options = TextPostProcessor.Options(removeFillers: true)
        let french = Locale(identifier: "fr")
        for (code, list) in TextPostProcessor.Options.fillersByLanguage {
            let listed = Set(list.map { $0.lowercased() })
            for filler in list {
                let stripped = filler.folding(options: .diacriticInsensitive, locale: french)
                guard stripped.lowercased() != filler.lowercased(),
                    !listed.contains(stripped.lowercased())
                else { continue }
                let words = [TranscribedWord(text: stripped, start: 0, end: 0.2)]
                XCTAssertEqual(
                    TextPostProcessor.apply(options, to: words, language: code).map(\.text),
                    [stripped],
                    "« \(stripped) », forme sans accent de « \(filler) », ne doit pas être "
                        + "retirée en \(code)")
            }
        }
    }

    func testLexiconCorrectsCloseSpelling() async {
        let words = [TranscribedWord(text: "kubernetes", start: 0, end: 1)]
        let options = TextPostProcessor.Options(lexicon: ["Kubernetes"])
        let result = await TextPostProcessor.apply(options, to: words, language: "en")
        XCTAssertEqual(result.first?.text, "Kubernetes")
    }

    func testLexiconKeepsTrailingPunctuation() async {
        let words = [TranscribedWord(text: "kubernets,", start: 0, end: 1)]
        let options = TextPostProcessor.Options(lexicon: ["Kubernetes"])
        let result = await TextPostProcessor.apply(options, to: words, language: "en")
        XCTAssertEqual(result.first?.text, "Kubernetes,")
    }

    func testLexiconLeavesUnrelatedWords() {
        let words = [TranscribedWord(text: "bonjour", start: 0, end: 1)]
        let options = TextPostProcessor.Options(lexicon: ["Kubernetes"])
        XCTAssertEqual(TextPostProcessor.apply(options, to: words).first?.text, "bonjour")
    }

    func testRegexReplacement() {
        let words = [TranscribedWord(text: "SNCF", start: 0, end: 1)]
        let rule = TextPostProcessor.Replacement(
            pattern: "^SNCF$", replacement: "S.N.C.F.", isRegex: true)
        let options = TextPostProcessor.Options(replacements: [rule])
        XCTAssertEqual(TextPostProcessor.apply(options, to: words).first?.text, "S.N.C.F.")
    }
}

final class DatabaseTests: XCTestCase {

    private func makeStore() throws -> LibraryStore {
        LibraryStore(database: try AppDatabase.inMemory())
    }

    private func seed(_ store: LibraryStore) throws -> Int64 {
        let recording = try store.insert(
            Recording(sourcePath: "/tmp/entretien.wav", title: "Entretien", duration: 60))
        let id = try XCTUnwrap(recording.id)
        let speakers = [
            Speaker(
                recordingId: id, engineLabel: "S1", displayName: "Locuteur 1", isNamed: true,
                colorIndex: 0),
            Speaker(
                recordingId: id, engineLabel: "S2", displayName: "Locuteur 2", isNamed: true,
                colorIndex: 1),
        ]
        let segments: [(segment: Segment, words: [Word])] = [
            (
                Segment(recordingId: id, start: 0, end: 2, text: "Bonjour Marie"),
                [
                    Word(segmentId: 0, start: 0, end: 0.8, text: "Bonjour"),
                    Word(segmentId: 0, start: 0.9, end: 2, text: "Marie"),
                ]
            ),
            (
                Segment(recordingId: id, start: 2, end: 4, text: "Parlons du chalutier"),
                [
                    Word(segmentId: 0, start: 2, end: 2.4, text: "Parlons"),
                    Word(segmentId: 0, start: 2.5, end: 2.8, text: "du"),
                    Word(segmentId: 0, start: 2.9, end: 4, text: "chalutier"),
                ]
            ),
        ]
        try store.replaceTranscript(
            recordingId: id, speakers: speakers, segments: segments,
            labelForSegment: [0: "S1", 1: "S2"])
        return id
    }

    func testFullTextSearchFindsRareWord() throws {
        let store = try makeStore()
        _ = try seed(store)
        let hits = try store.search("chalutier")
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.speakerName, "Locuteur 2")
    }

    func testSearchIgnoresDiacriticsAndCase() throws {
        let store = try makeStore()
        _ = try seed(store)
        XCTAssertFalse(try store.search("CHALUTIER").isEmpty)
        XCTAssertFalse(try store.search("Bonjour").isEmpty)
    }

    func testSearchIsFastOnLargeCorpus() throws {
        let store = try makeStore()
        let recording = try store.insert(Recording(sourcePath: "/tmp/x.wav", title: "Corpus"))
        let id = try XCTUnwrap(recording.id)
        var segments: [(segment: Segment, words: [Word])] = []
        for index in 0..<5000 {
            let text = index == 4200 ? "un mot parfaitement rarissime" : "phrase ordinaire numéro \(index)"
            segments.append((Segment(recordingId: id, start: Double(index), end: Double(index) + 1, text: text), []))
        }
        try store.replaceTranscript(
            recordingId: id, speakers: [], segments: segments, labelForSegment: [:])

        let start = Date()
        let hits = try store.search("rarissime")
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(hits.count, 1)
        XCTAssertLessThan(elapsed, 0.1, "la recherche doit rester sous 100 ms")
    }

    func testStatisticsPerSpeaker() throws {
        let store = try makeStore()
        let id = try seed(store)
        let stats = try store.statistics(recordingId: id)
        XCTAssertEqual(stats.count, 2)
        XCTAssertEqual(stats.map(\.turnCount), [1, 1])
        XCTAssertEqual(stats.first?.speakingTime ?? 0, 2, accuracy: 0.001)
    }

    func testCheckpointRoundTrip() throws {
        let store = try makeStore()
        let id = try seed(store)
        try store.saveCheckpoint(recordingId: id, stage: .diarized, payload: Data("x".utf8))
        XCTAssertEqual(try store.checkpoint(recordingId: id, stage: .diarized), Data("x".utf8))
        try store.clearCheckpoints(recordingId: id)
        XCTAssertNil(try store.checkpoint(recordingId: id, stage: .diarized))
    }
}

final class SpeakerOperationsTests: XCTestCase {

    private func makeFixture() throws -> (LibraryStore, SpeakerOperations, Int64) {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recording = try store.insert(Recording(sourcePath: "/tmp/a.wav", title: "A"))
        let id = try XCTUnwrap(recording.id)
        let speakers = [
            Speaker(
                recordingId: id, engineLabel: "S1", displayName: "Locuteur 1", isNamed: true,
                colorIndex: 0),
            Speaker(
                recordingId: id, engineLabel: "S2", displayName: "Locuteur 2", isNamed: true,
                colorIndex: 1),
        ]
        let segments: [(segment: Segment, words: [Word])] = [
            (Segment(recordingId: id, start: 0, end: 2, text: "un deux"),
             [Word(segmentId: 0, start: 0, end: 1, text: "un"),
              Word(segmentId: 0, start: 1, end: 2, text: "deux")]),
            (Segment(recordingId: id, start: 2, end: 4, text: "trois quatre"),
             [Word(segmentId: 0, start: 2, end: 3, text: "trois"),
              Word(segmentId: 0, start: 3, end: 4, text: "quatre")]),
            (Segment(recordingId: id, start: 4, end: 6, text: "cinq six"),
             [Word(segmentId: 0, start: 4, end: 5, text: "cinq"),
              Word(segmentId: 0, start: 5, end: 6, text: "six")]),
        ]
        try store.replaceTranscript(
            recordingId: id, speakers: speakers, segments: segments,
            labelForSegment: [0: "S1", 1: "S2", 2: "S1"])
        return (store, SpeakerOperations(store: store), id)
    }

    func testRenamePropagatesAndUndoes() throws {
        let (store, ops, id) = try makeFixture()
        let document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let speakerId = try XCTUnwrap(document.speakers.first?.id)

        let token = try ops.rename(speakerId: speakerId, to: "Marie")
        XCTAssertEqual(
            try store.loadDocument(recordingId: id)?.speakers.first?.displayName, "Marie")

        try ops.revert(token)
        XCTAssertEqual(
            try store.loadDocument(recordingId: id)?.speakers.first?.displayName, "Locuteur 1")
    }

    func testMergeSpeakersAndUndo() throws {
        let (store, ops, id) = try makeFixture()
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let first = try XCTUnwrap(document.speakers.first?.id)
        let second = try XCTUnwrap(document.speakers.last?.id)

        let token = try ops.merge(speakerIds: [second], into: first, name: "Marie")
        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(document.speakers.count, 1)
        XCTAssertTrue(document.segments.allSatisfy { $0.speakerId == first })
        XCTAssertEqual(document.speakers.first?.displayName, "Marie")

        try ops.revert(token)
        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(document.speakers.count, 2)
        XCTAssertEqual(document.speakers.first?.displayName, "Locuteur 1")
        XCTAssertEqual(Set(document.segments.compactMap(\.speakerId)).count, 2)
    }

    func testSplitSpeakerCreatesNewIdentity() throws {
        let (store, ops, id) = try makeFixture()
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let speakerId = try XCTUnwrap(document.speakers.first?.id)
        let movable = document.segments.filter { $0.speakerId == speakerId }.compactMap(\.id)

        let token = try ops.split(speakerId: speakerId, movingSegments: [movable[1]])
        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(document.speakers.count, 3)

        try ops.revert(token)
        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(document.speakers.count, 2)
    }

    func testSplitSegmentDistributesWords() throws {
        let (store, ops, id) = try makeFixture()
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let segment = try XCTUnwrap(document.segments.first)
        let segmentId = try XCTUnwrap(segment.id)

        let token = try ops.splitSegment(segmentId: segmentId, at: 1.0)
        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(document.segments.count, 4)
        XCTAssertEqual(document.segments[0].text, "un")
        XCTAssertEqual(document.segments[1].text, "deux")

        try ops.revert(token)
        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(document.segments.count, 3)
        XCTAssertEqual(document.segments.first?.text, "un deux")
    }

    func testEditTextKeepsWordTimings() throws {
        let (store, ops, id) = try makeFixture()
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let segmentId = try XCTUnwrap(document.segments.first?.id)

        _ = try ops.updateText(segmentId: segmentId, text: "un DEUX")
        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let words = try XCTUnwrap(document.words[segmentId])
        XCTAssertEqual(words.map(\.text), ["un", "DEUX"])
        XCTAssertEqual(words[0].start, 0, accuracy: 0.001, "le mot inchangé garde son horodatage")
        XCTAssertEqual(words[0].end, 1, accuracy: 0.001)
    }
}

final class ExportTests: XCTestCase {

    private func makeDocument() -> TranscriptDocument {
        var recording = Recording(sourcePath: "/tmp/interview.mp4", title: "Interview", duration: 6)
        recording.id = 1
        recording.language = "fr"
        var marie = Speaker(
            recordingId: 1, engineLabel: "S1", displayName: "Marie", isNamed: true, colorIndex: 0)
        marie.id = 10
        var paul = Speaker(
            recordingId: 1, engineLabel: "S2", displayName: "Paul", isNamed: true, colorIndex: 1)
        paul.id = 11

        var first = Segment(
            recordingId: 1, speakerId: 10, start: 0, end: 2.5, text: "Bonjour et bienvenue")
        first.id = 100
        var second = Segment(
            recordingId: 1, speakerId: 11, start: 3, end: 5, text: "Merci de m'accueillir")
        second.id = 101

        let words: [Int64: [Word]] = [
            100: [
                Word(segmentId: 100, start: 0, end: 0.8, text: "Bonjour", orderIndex: 0),
                Word(segmentId: 100, start: 0.9, end: 1.4, text: "et", orderIndex: 1),
                Word(segmentId: 100, start: 1.5, end: 2.5, text: "bienvenue", orderIndex: 2),
            ],
            101: [
                Word(segmentId: 101, start: 3, end: 3.4, text: "Merci", orderIndex: 0),
                Word(segmentId: 101, start: 3.5, end: 3.9, text: "de", orderIndex: 1),
                Word(segmentId: 101, start: 4.0, end: 5.0, text: "m'accueillir", orderIndex: 2),
            ],
        ]
        return TranscriptDocument(
            recording: recording, speakers: [marie, paul], segments: [first, second], words: words)
    }

    func testSRTStructure() throws {
        let data = try TranscriptExporter.render(makeDocument(), format: .srt)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("1\n00:00:00,000 --> "), text)
        XCTAssertTrue(text.contains("- \(speakerPrefix("Marie"))Bonjour et bienvenue"), text)
        XCTAssertTrue(text.contains("00:00:03,000 --> 00:00:05,000"))
    }

    func testSubtitlesNeverOverlap() throws {
        let document = makeDocument()
        let cues = TranscriptExporter.cues(document, options: .default)
        for index in cues.indices.dropLast() {
            XCTAssertLessThanOrEqual(cues[index].end, cues[index + 1].start)
        }
    }

    func testVTTHeader() throws {
        let text = String(
            decoding: try TranscriptExporter.render(makeDocument(), format: .vtt), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("WEBVTT"))
        XCTAssertTrue(text.contains("<v Marie>"))
    }

    func testJSONContainsWordsAndSpeakers() throws {
        let data = try TranscriptExporter.render(makeDocument(), format: .json)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any])
        let segments = try XCTUnwrap(object["segments"] as? [[String: Any]])
        XCTAssertEqual(segments.count, 2)
        let words = try XCTUnwrap(segments[0]["words"] as? [[String: Any]])
        XCTAssertEqual(words.count, 3)
        XCTAssertEqual(segments[0]["speaker"] as? String, "Marie")
    }

    func testTextWithoutTimecodes() throws {
        var options = ExportOptions.default
        options.includeTimecodes = false
        let text = String(
            decoding: try TranscriptExporter.render(makeDocument(), format: .txt, options: options),
            as: UTF8.self)
        XCTAssertEqual(
            text,
            "\(speakerPrefix("Marie"))Bonjour et bienvenue\n"
                + "\(speakerPrefix("Paul"))Merci de m'accueillir")
    }

    func testRTTMFormat() throws {
        let text = String(
            decoding: try TranscriptExporter.render(makeDocument(), format: .rttm), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("SPEAKER interview 1 0.000 2.500 <NA> <NA> Marie"), text)
    }

    func testCSVEscaping() throws {
        var document = makeDocument()
        document.segments[0].text = "Il a dit \"bonjour\", puis rien"
        let text = String(
            decoding: try TranscriptExporter.render(document, format: .csv), as: UTF8.self)
        XCTAssertTrue(text.contains("\"Il a dit \"\"bonjour\"\", puis rien\""))
    }

    func testSubtitleLineWrapping() {
        let lines = TranscriptExporter.wrap(
            "un deux trois quatre cinq six sept huit neuf dix onze douze", width: 20, maxLines: 2)
        XCTAssertEqual(lines.count, 2)
        XCTAssertLessThanOrEqual(lines[0].count, 20)
    }
}

final class SpeakerNamingTests: XCTestCase {

    func testDefaultNameFollowsInterfaceLanguage() {
        // Un locuteur jamais nommé porte une étiquette recalculée, pas celle figée en base.
        var speaker = Speaker(
            recordingId: 1, engineLabel: "Speaker 3", displayName: "Speaker 42", colorIndex: 2)
        XCTAssertFalse(speaker.isNamed)
        XCTAssertEqual(speaker.resolvedName, SpeakerNaming.defaultName(forColorIndex: 2))
        XCTAssertNotEqual(speaker.resolvedName, "Speaker 42")

        speaker.isNamed = true
        speaker.displayName = "Marie"
        XCTAssertEqual(speaker.resolvedName, "Marie")
    }

    func testRenameMarksSpeakerAsNamedAndUndoRestores() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let operations = SpeakerOperations(store: store)
        let recording = try store.insert(Recording(sourcePath: "/tmp/a.wav", title: "A"))
        let recordingId = try XCTUnwrap(recording.id)
        try store.replaceTranscript(
            recordingId: recordingId,
            speakers: [Speaker(recordingId: recordingId, engineLabel: "S1", displayName: "x")],
            segments: [], labelForSegment: [:])
        let speakerId = try XCTUnwrap(store.loadDocument(recordingId: recordingId)?.speakers.first?.id)

        let token = try operations.rename(speakerId: speakerId, to: "Marie")
        var speaker = try XCTUnwrap(store.loadDocument(recordingId: recordingId)?.speakers.first)
        XCTAssertTrue(speaker.isNamed)
        XCTAssertEqual(speaker.resolvedName, "Marie")

        try operations.revert(token)
        speaker = try XCTUnwrap(store.loadDocument(recordingId: recordingId)?.speakers.first)
        XCTAssertFalse(speaker.isNamed)
        XCTAssertEqual(speaker.resolvedName, SpeakerNaming.defaultName(forColorIndex: 0))
    }

    func testEnrolledSpeakerKeepsPersonName() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let library = VoiceLibrary(store: store)
        let recording = try store.insert(Recording(sourcePath: "/tmp/a.wav", title: "A"))
        let recordingId = try XCTUnwrap(recording.id)
        var speaker = Speaker(recordingId: recordingId, engineLabel: "S1", displayName: "x")
        speaker.embeddingVector = [1, 0]
        try store.replaceTranscript(
            recordingId: recordingId, speakers: [speaker], segments: [], labelForSegment: [:])
        let speakerId = try XCTUnwrap(store.loadDocument(recordingId: recordingId)?.speakers.first?.id)

        _ = try library.enroll(speakerId: speakerId, personName: "Paul")
        let stored = try XCTUnwrap(store.loadDocument(recordingId: recordingId)?.speakers.first)
        XCTAssertTrue(stored.isNamed)
        XCTAssertEqual(stored.resolvedName, "Paul")

        try library.detach(speakerId: speakerId)
        let detached = try XCTUnwrap(store.loadDocument(recordingId: recordingId)?.speakers.first)
        XCTAssertFalse(detached.isNamed)
        XCTAssertEqual(detached.resolvedName, SpeakerNaming.defaultName(forColorIndex: 0))
    }
}

final class VectorTests: XCTestCase {

    func testEncodeDecodeRoundTrip() {
        let vector: [Float] = [0.1, -0.5, 3.25]
        let data = VectorCodec.encode(vector)
        XCTAssertEqual(VectorCodec.decode(data), vector)
    }

    func testCosineSimilarity() {
        XCTAssertEqual(VectorCodec.cosineSimilarity([1, 0], [1, 0]), 1, accuracy: 0.0001)
        XCTAssertEqual(VectorCodec.cosineSimilarity([1, 0], [0, 1]), 0, accuracy: 0.0001)
    }

    func testMeanOfVectors() {
        XCTAssertEqual(VectorCodec.mean([[0, 2], [2, 0]]), [1, 1])
    }
}

final class VoiceLibraryTests: XCTestCase {

    func testIdentifiesKnownSpeakerAcrossFiles() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let library = VoiceLibrary(store: store, similarityThreshold: 0.9)

        let person = try library.createPerson(name: "Marie")
        let personId = try XCTUnwrap(person.id)

        // Premier fichier : on enrôle la voix de Marie.
        let first = try store.insert(Recording(sourcePath: "/tmp/1.wav", title: "1"))
        let firstId = try XCTUnwrap(first.id)
        var speaker = Speaker(recordingId: firstId, engineLabel: "S1", displayName: "Locuteur 1")
        speaker.embeddingVector = [1, 0, 0]
        try store.replaceTranscript(
            recordingId: firstId, speakers: [speaker], segments: [], labelForSegment: [:])
        let enrolledId = try XCTUnwrap(
            store.loadDocument(recordingId: firstId)?.speakers.first?.id)
        try library.enroll(speakerId: enrolledId, personId: personId)

        // Second fichier : la même voix doit être reconnue automatiquement.
        let second = try store.insert(Recording(sourcePath: "/tmp/2.wav", title: "2"))
        let secondId = try XCTUnwrap(second.id)
        var again = Speaker(recordingId: secondId, engineLabel: "S1", displayName: "Locuteur 1")
        again.embeddingVector = [0.98, 0.02, 0]
        var other = Speaker(recordingId: secondId, engineLabel: "S2", displayName: "Locuteur 2")
        other.embeddingVector = [0, 1, 0]
        try store.replaceTranscript(
            recordingId: secondId, speakers: [again, other], segments: [], labelForSegment: [:])

        let matches = try library.identifySpeakers(recordingId: secondId)
        XCTAssertEqual(matches.count, 1)
        let document = try XCTUnwrap(store.loadDocument(recordingId: secondId))
        XCTAssertEqual(document.speakers.first(where: { $0.engineLabel == "S1" })?.displayName, "Marie")
        XCTAssertEqual(document.speakers.first(where: { $0.engineLabel == "S2" })?.displayName, "Locuteur 2")
    }

    func testPurgeRemovesEverything() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let library = VoiceLibrary(store: store)
        _ = try library.createPerson(name: "Marie")
        try library.purgeAll()
        XCTAssertTrue(try library.allPeople().isEmpty)
    }
}

final class MediaFormatTests: XCTestCase {

    func testRecognisesRequiredFormats() {
        XCTAssertEqual(MediaFormats.kind(for: URL(fileURLWithPath: "/a/b.mp3")), .audio)
        XCTAssertEqual(MediaFormats.kind(for: URL(fileURLWithPath: "/a/b.MKV")), .video)
        XCTAssertNil(MediaFormats.kind(for: URL(fileURLWithPath: "/a/b.txt")))
    }

    func testAllSpecifiedFormatsAreSupported() {
        let required = [
            "mp3", "wav", "m4a", "aac", "flac", "ogg", "opus", "aiff", "wma", "caf",
            "mp4", "mov", "m4v", "mkv", "avi", "webm", "wmv", "flv", "ts",
        ]
        for ext in required {
            XCTAssertTrue(
                MediaFormats.isSupported(URL(fileURLWithPath: "/a/b.\(ext)")), "format \(ext)")
        }
    }
}

final class PipelineProgressTests: XCTestCase {

    func testStepWeightsSumToOne() {
        let total = PipelineProgress.Step.allCases.reduce(0) { $0 + $1.weight }
        XCTAssertEqual(total, 1, accuracy: 0.0001)
    }

    func testOverallProgressIsMonotonic() {
        var previous = -1.0
        for step in PipelineProgress.Step.allCases {
            for fraction in stride(from: 0.0, through: 1.0, by: 0.25) {
                let value = PipelineProgress(step: step, stepFraction: fraction).overall
                XCTAssertGreaterThanOrEqual(value, previous)
                previous = value
            }
        }
        XCTAssertEqual(previous, 1, accuracy: 0.0001)
    }
}

final class SpeechTimelineTests: XCTestCase {

    /// Deux passages de parole séparés par un silence : après compactage, les horodatages
    /// doivent revenir sur la timeline d'origine.
    private let timeline = SpeechTimeline(
        spans: [
            .init(compactStart: 0, originalStart: 2, duration: 5),
            .init(compactStart: 5, originalStart: 17, duration: 4),
        ],
        keptRatio: 9 / 21)

    func testMapsCompactTimeToOriginal() {
        XCTAssertEqual(timeline.originalTime(for: 0), 2, accuracy: 0.001)
        XCTAssertEqual(timeline.originalTime(for: 2.5), 4.5, accuracy: 0.001)
        XCTAssertEqual(timeline.originalTime(for: 5), 17, accuracy: 0.001)
        XCTAssertEqual(timeline.originalTime(for: 8), 20, accuracy: 0.001)
    }

    func testRemapKeepsWordOrderAndDuration() {
        let words = [
            TranscribedWord(text: "un", start: 0, end: 1),
            TranscribedWord(text: "deux", start: 4.5, end: 5),
            TranscribedWord(text: "trois", start: 5.5, end: 6.5),
        ]
        let mapped = timeline.remap(words)
        XCTAssertEqual(mapped.map(\.text), ["un", "deux", "trois"])
        XCTAssertEqual(mapped[0].start, 2, accuracy: 0.001)
        XCTAssertEqual(mapped[2].start, 17.5, accuracy: 0.001)
        XCTAssertEqual(mapped[2].end, 18.5, accuracy: 0.001)
        for index in mapped.indices.dropLast() {
            XCTAssertLessThanOrEqual(mapped[index].start, mapped[index + 1].start)
        }
    }

    func testBeforeFirstSpanClampsToStart() {
        XCTAssertEqual(timeline.originalTime(for: -1), 2, accuracy: 0.001)
    }
}

final class SubtitleSplitTests: XCTestCase {

    private func words(_ texts: [String]) -> [Word] {
        texts.enumerated().map { index, text in
            Word(
                segmentId: 1, start: Double(index) * 0.5, end: Double(index) * 0.5 + 0.4,
                text: text, orderIndex: index)
        }
    }

    func testBalancedSplitAvoidsOrphanTail() {
        // Budget étroit : les parts doivent être de tailles comparables, et surtout la
        // dernière ne doit pas se réduire à un mot isolé.
        let list = words(["alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel"])
        let parts = TranscriptExporter.balancedSplit(list, budget: 20, maxDuration: 100)
        XCTAssertGreaterThan(parts.count, 1)
        let sizes = parts.map { $0.count }
        XCTAssertGreaterThanOrEqual(sizes.min() ?? 0, max(1, (sizes.max() ?? 0) - 1))
    }

    func testSplitRespectsMaximumDuration() {
        let list = words(["un", "deux", "trois", "quatre", "cinq", "six"])
        let parts = TranscriptExporter.balancedSplit(list, budget: 1000, maxDuration: 1.0)
        XCTAssertGreaterThanOrEqual(parts.count, 3)
    }

    func testSingleShortBlockStaysWhole() {
        let list = words(["oui"])
        XCTAssertEqual(TranscriptExporter.balancedSplit(list, budget: 40, maxDuration: 6).count, 1)
    }
}

final class RichExportTests: XCTestCase {

    private func makeDocument() -> TranscriptDocument {
        var recording = Recording(sourcePath: "/tmp/reunion.wav", title: "Réunion & bilan", duration: 10)
        recording.id = 1
        recording.language = "fr"
        var marie = Speaker(
            recordingId: 1, engineLabel: "S1", displayName: "Marie", isNamed: true, colorIndex: 0)
        marie.id = 10
        var segment = Segment(
            recordingId: 1, speakerId: 10, start: 0, end: 4, text: "Bonjour <tout le monde>")
        segment.id = 100
        var second = Segment(
            recordingId: 1, speakerId: 10, start: 4, end: 9, text: "Passons au budget")
        second.id = 101
        return TranscriptDocument(
            recording: recording, speakers: [marie], segments: [segment, second], words: [:])
    }

    func testDocxIsAValidZipContainingTheDocument() throws {
        let data = try TranscriptExporter.render(makeDocument(), format: .docx)
        XCTAssertEqual(Array(data.prefix(2)), Array("PK".utf8), "signature d'archive ZIP")

        // L'archive doit être lisible par un outil standard.
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-\(UUID().uuidString).docx")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-l", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = String(
            decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()

        XCTAssertEqual(process.terminationStatus, 0, "l'archive doit être valide")
        XCTAssertTrue(output.contains("word/document.xml"), output)
        XCTAssertTrue(output.contains("[Content_Types].xml"), output)
    }

    func testDocxEscapesMarkup() throws {
        let data = try TranscriptExporter.render(makeDocument(), format: .docx)
        let body = DocxExporter.body(makeDocument(), options: .default)
        XCTAssertTrue(body.contains("&lt;tout le monde&gt;"))
        XCTAssertTrue(body.contains("Réunion &amp; bilan"))
        XCTAssertFalse(data.isEmpty)
    }

    func testPdfHeaderAndPages() throws {
        let data = try TranscriptExporter.render(makeDocument(), format: .pdf)
        XCTAssertEqual(String(decoding: data.prefix(4), as: UTF8.self), "%PDF")
        XCTAssertGreaterThan(data.count, 1000)
    }

    func testFinalCutXMLContainsOneMarkerPerSegment() throws {
        let xml = String(
            decoding: try TranscriptExporter.render(makeDocument(), format: .fcpxml), as: UTF8.self)
        XCTAssertTrue(xml.hasPrefix("<?xml"))
        XCTAssertEqual(xml.components(separatedBy: "<marker ").count - 1, 2)
        XCTAssertTrue(
            xml.contains("\(speakerPrefix("Marie"))Bonjour &lt;tout le monde&gt;"), xml)
    }

    func testPremiereMarkersAreSequenceMarkersOfAFinalCut7XML() throws {
        let xml = try XMLDocument(
            data: try TranscriptExporter.render(makeDocument(), format: .premiereMarkers))
        XCTAssertEqual(try xml.nodes(forXPath: "/xmeml/sequence/marker").count, 2)
        XCTAssertEqual(
            try xml.nodes(forXPath: "/xmeml/sequence/marker/comment").first?.stringValue,
            "Bonjour <tout le monde>")
    }

    func testTemplateRendersLoopsAndGlobals() {
        let template = TemplateExporter.Template(
            name: "Test", fileExtension: "md",
            content: "# {{title}}\n{{#segments}}- {{speaker}} : {{text}}\n{{/segments}}")
        let output = TemplateExporter.render(template, document: makeDocument())
        XCTAssertTrue(output.hasPrefix("# Réunion & bilan"))
        XCTAssertTrue(output.contains("- Marie : Bonjour <tout le monde>"))
        XCTAssertTrue(output.contains("- Marie : Passons au budget"))
        XCTAssertFalse(output.contains("{{"))
    }

    func testBuiltinTemplatesAllRender() {
        for template in TemplateExporter.builtins {
            let output = TemplateExporter.render(template, document: makeDocument())
            XCTAssertFalse(output.contains("{{"), template.name)
            XCTAssertFalse(output.isEmpty, template.name)
        }
    }

    func testBatchExportAvoidsOverwritingSameTitles() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("batch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let documents = [makeDocument(), makeDocument()]
        let urls = try TranscriptExporter.exportBatch(documents, format: .txt, to: directory)
        XCTAssertEqual(urls.count, 2)
        XCTAssertNotEqual(urls[0].lastPathComponent, urls[1].lastPathComponent)
        XCTAssertTrue(FileManager.default.fileExists(atPath: urls[1].path))
    }
}

final class OverlapAndInaudibleTests: XCTestCase {

    func testDetectsOverlapBetweenDifferentSpeakers() {
        let turns = [
            DiarizedSegment(speakerLabel: "S1", start: 0, end: 5),
            DiarizedSegment(speakerLabel: "S2", start: 4, end: 8),
            DiarizedSegment(speakerLabel: "S1", start: 8, end: 9),
        ]
        let overlaps = TranscriptMerger.detectOverlaps(turns)
        XCTAssertEqual(overlaps.count, 1)
        XCTAssertEqual(overlaps[0].start, 4, accuracy: 0.001)
        XCTAssertEqual(overlaps[0].end, 5, accuracy: 0.001)
        XCTAssertEqual(overlaps[0].speakers, ["S1", "S2"])
    }

    func testIgnoresBriefTouching() {
        let turns = [
            DiarizedSegment(speakerLabel: "S1", start: 0, end: 5.05),
            DiarizedSegment(speakerLabel: "S2", start: 5, end: 8),
        ]
        XCTAssertTrue(TranscriptMerger.detectOverlaps(turns).isEmpty)
    }

    func testMarksSegmentsCoveringAnOverlap() {
        let words = [
            TranscribedWord(text: "un", start: 0, end: 1),
            TranscribedWord(text: "deux", start: 4.2, end: 4.8),
        ]
        let turns = [
            DiarizedSegment(speakerLabel: "S1", start: 0, end: 5),
            DiarizedSegment(speakerLabel: "S2", start: 4, end: 8),
        ]
        let merged = TranscriptMerger.merge(words: words, diarization: turns)
        XCTAssertTrue(merged.contains { $0.hasOverlap })
    }

    func testFlagsSpeechWithoutRecognisedWords() {
        // Un tour de parole entier sans aucun mot : il doit être signalé, pas escamoté.
        let words = [TranscribedWord(text: "bonjour", start: 0, end: 1)]
        let turns = [
            DiarizedSegment(speakerLabel: "S1", start: 0, end: 2),
            DiarizedSegment(speakerLabel: "S2", start: 10, end: 14),
        ]
        let merged = TranscriptMerger.merge(words: words, diarization: turns)
        let inaudible = merged.filter(\.isInaudible)
        XCTAssertEqual(inaudible.count, 1)
        XCTAssertEqual(inaudible.first?.speakerLabel, "S2")
        XCTAssertEqual(inaudible.first?.text, TranscriptMerger.inaudibleMarker)
        XCTAssertTrue(merged.map(\.start).sorted() == merged.map(\.start))
    }
}

final class AudioEnhancementTests: XCTestCase {

    private func tone(frequency: Float, amplitude: Float, count: Int) -> [Float] {
        (0..<count).map { index in
            amplitude * sin(2 * .pi * frequency * Float(index) / 16000)
        }
    }

    func testNormalizationRaisesQuietSignal() {
        let quiet = tone(frequency: 220, amplitude: 0.02, count: 16000)
        let before = AudioEnhancement.loudness(of: quiet)
        let after = AudioEnhancement.loudness(of: AudioEnhancement.normalize(quiet, targetDb: -16))
        XCTAssertLessThan(before, -25)
        XCTAssertEqual(after, -16, accuracy: 1.0)
    }

    func testNormalizationNeverClips() {
        let loud = tone(frequency: 220, amplitude: 0.95, count: 16000)
        let output = AudioEnhancement.normalize(loud, targetDb: 0)
        XCTAssertLessThanOrEqual(output.map(abs).max() ?? 0, 1.0)
    }

    func testDenoiseKeepsSignalAndShortensNoise() {
        // Un signal utile bruité : après traitement, le bruit doit reculer davantage que la voix.
        var noisy = tone(frequency: 440, amplitude: 0.3, count: 32000)
        var generator = SystemRandomNumberGenerator()
        for index in noisy.indices {
            noisy[index] += Float.random(in: -0.05...0.05, using: &generator)
        }
        let silenceStart = 32000
        noisy += (0..<16000).map { _ in Float.random(in: -0.05...0.05, using: &generator) }

        let cleaned = AudioEnhancement.spectralDenoise(noisy, strength: 1.6)
        XCTAssertEqual(cleaned.count, noisy.count)

        let noiseBefore = AudioEnhancement.loudness(of: Array(noisy[silenceStart...]))
        let noiseAfter = AudioEnhancement.loudness(of: Array(cleaned[silenceStart...]))
        XCTAssertLessThan(noiseAfter, noiseBefore, "le fond sonore doit baisser")

        let voiceBefore = AudioEnhancement.loudness(of: Array(noisy[0..<silenceStart]))
        let voiceAfter = AudioEnhancement.loudness(of: Array(cleaned[0..<silenceStart]))
        XCTAssertGreaterThan(voiceAfter, voiceBefore - 6, "la voix doit rester présente")
    }
}

final class DocumentSearchTests: XCTestCase {

    private func makeFixture() throws -> (LibraryStore, TranscriptDocument) {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recording = try store.insert(Recording(sourcePath: "/tmp/a.wav", title: "A"))
        let id = try XCTUnwrap(recording.id)
        let segments: [(segment: Segment, words: [Word])] = [
            (Segment(recordingId: id, start: 0, end: 2, text: "Le tramway arrive à huit heures"), []),
            (Segment(recordingId: id, start: 2, end: 4, text: "Le TRAMWAY repart ensuite"), []),
            (Segment(recordingId: id, start: 4, end: 6, text: "Rien à signaler"), []),
        ]
        try store.replaceTranscript(
            recordingId: id, speakers: [], segments: segments, labelForSegment: [:])
        return (store, try XCTUnwrap(store.loadDocument(recordingId: id)))
    }

    func testFindIsCaseInsensitiveByDefault() throws {
        let (store, document) = try makeFixture()
        let matches = try DocumentSearch(store: store).find("tramway", in: document)
        XCTAssertEqual(matches.count, 2)
    }

    func testFindCaseSensitive() throws {
        let (store, document) = try makeFixture()
        let matches = try DocumentSearch(store: store).find(
            "TRAMWAY", in: document, options: .init(caseSensitive: true))
        XCTAssertEqual(matches.count, 1)
    }

    func testRegexReplaceAndUndo() throws {
        let (store, document) = try makeFixture()
        let search = DocumentSearch(store: store)
        let result = try search.replaceAll(
            "huit heures", with: "8 h", in: document, options: .init(useRegularExpression: true))
        XCTAssertEqual(result.count, 1)

        var updated = try XCTUnwrap(store.loadDocument(recordingId: document.recording.id!))
        XCTAssertTrue(updated.segments[0].text.contains("8 h"))

        try search.undoReplacement(result.undo)
        updated = try XCTUnwrap(store.loadDocument(recordingId: document.recording.id!))
        XCTAssertTrue(updated.segments[0].text.contains("huit heures"))
    }

    func testInvalidRegexIsReported() throws {
        let (store, document) = try makeFixture()
        XCTAssertThrowsError(
            try DocumentSearch(store: store).find(
                "[", in: document, options: .init(useRegularExpression: true)))
    }

    func testReviewQueueRanksProblems() throws {
        var recording = Recording(sourcePath: "/tmp/a.wav", title: "A")
        recording.id = 1
        var clean = Segment(recordingId: 1, start: 0, end: 1, text: "ok")
        clean.id = 1
        var doubtful = Segment(
            recordingId: 1, start: 1, end: 2, text: "hum", averageConfidence: 0.3)
        doubtful.id = 2
        var overlapping = Segment(recordingId: 1, start: 2, end: 3, text: "deux voix")
        overlapping.id = 3
        overlapping.hasOverlap = true

        let queue = ReviewQueue(
            document: TranscriptDocument(
                recording: recording, speakers: [], segments: [clean, doubtful, overlapping],
                words: [:]))
        XCTAssertEqual(queue.items.map(\.reason), [.lowConfidence, .overlap])
    }
}

final class OrganisationTests: XCTestCase {

    func testFolderTreeAndCycleRefusal() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let parent = try store.createFolder(name: "Entretiens")
        let child = try store.createFolder(name: "2026", parentId: parent.id)

        let tree = try store.folderTree()
        XCTAssertEqual(tree.count, 1)
        XCTAssertEqual(tree[0].children.count, 1)
        XCTAssertEqual(tree[0].children[0].name, "2026")

        XCTAssertThrowsError(
            try store.moveFolder(id: parent.id!, under: child.id!),
            "un dossier ne peut pas devenir son propre descendant")
    }

    func testTagsAndFilteredSearch() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let folder = try store.createFolder(name: "Presse")
        var recording = Recording(sourcePath: "/tmp/a.wav", title: "Interview", language: "fr")
        recording.folderId = folder.id
        let inserted = try store.insert(recording)
        let id = try XCTUnwrap(inserted.id)
        try store.replaceTranscript(
            recordingId: id, speakers: [],
            segments: [(Segment(recordingId: id, start: 0, end: 2, text: "le tramway"), [])],
            labelForSegment: [:])

        let tag = try store.createTag(name: "urgent")
        try store.setTags([tag.id!], on: id)
        XCTAssertEqual(try store.tags(of: id).map(\.name), ["urgent"])

        var filters = SearchFilters()
        filters.query = "tramway"
        filters.folderId = folder.id
        filters.tagIds = [tag.id!]
        filters.language = "fr"
        XCTAssertEqual(try store.search(filters: filters).count, 1)

        filters.language = "en"
        XCTAssertTrue(try store.search(filters: filters).isEmpty)
    }

    func testChapterGeneration() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        var recording = Recording(sourcePath: "/tmp/a.wav", title: "Long", duration: 900)
        recording.status = .done
        let inserted = try store.insert(recording)
        let id = try XCTUnwrap(inserted.id)

        var segments: [(segment: Segment, words: [Word])] = []
        for index in 0..<30 {
            // Deux grands silences séparent trois blocs de contenu.
            let start = Double(index) * 30 + (index >= 10 ? 60 : 0) + (index >= 20 ? 60 : 0)
            segments.append(
                (Segment(recordingId: id, start: start, end: start + 25, text: "phrase \(index)"), []))
        }
        try store.replaceTranscript(
            recordingId: id, speakers: [], segments: segments, labelForSegment: [:])

        let chapters = try store.generateChapters(recordingId: id, targetDuration: 400)
        XCTAssertGreaterThanOrEqual(chapters.count, 2)
        XCTAssertEqual(chapters.first?.start, 0)
        XCTAssertEqual(try store.annotations(recordingId: id, kind: .chapter).count, chapters.count)
    }

    func testPersonalDataExport() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let library = VoiceLibrary(store: store)
        let person = try library.createPerson(name: "Marie")
        let recording = try store.insert(Recording(sourcePath: "/tmp/a.wav", title: "A"))
        let recordingId = try XCTUnwrap(recording.id)
        var speaker = Speaker(recordingId: recordingId, engineLabel: "S1", displayName: "x")
        speaker.embeddingVector = [1, 0]
        try store.replaceTranscript(
            recordingId: recordingId, speakers: [speaker],
            segments: [(Segment(recordingId: recordingId, start: 0, end: 1, text: "bonjour"), [])],
            labelForSegment: [:])
        let speakerId = try XCTUnwrap(store.loadDocument(recordingId: recordingId)?.speakers.first?.id)
        try library.enroll(speakerId: speakerId, personId: person.id!)

        let data = try store.exportPersonalData(personId: person.id!)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual((object["person"] as? [String: Any])?["name"] as? String, "Marie")
        XCTAssertEqual((object["appearances"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual((object["voiceEmbeddings"] as? [[String: Any]])?.count, 1)
    }
}

final class MCPServerTests: XCTestCase {

    private func makeServer() throws -> (MCPServer, Int64) {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recording = try store.insert(
            Recording(sourcePath: "/tmp/a.wav", title: "Réunion", duration: 12))
        let id = try XCTUnwrap(recording.id)
        try store.replaceTranscript(
            recordingId: id,
            speakers: [Speaker(recordingId: id, engineLabel: "S1", displayName: "Marie", isNamed: true)],
            segments: [(Segment(recordingId: id, start: 0, end: 2, text: "le budget"), [])],
            labelForSegment: [0: "S1"])
        return (MCPServer(store: store, workspace: .default()), id)
    }

    func testInitializeAdvertisesTools() throws {
        let (server, _) = try makeServer()
        let result = try XCTUnwrap(server.handle(method: "initialize", params: [:]) as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, MCPServer.protocolVersion)

        let tools = try XCTUnwrap(
            (server.handle(method: "tools/list", params: [:]) as? [String: Any])?["tools"]
                as? [[String: Any]])
        XCTAssertTrue(tools.contains { $0["name"] as? String == "rename_speaker" })
        for tool in tools {
            XCTAssertNotNil(tool["inputSchema"], tool["name"] as? String ?? "")
            XCTAssertNotNil(tool["description"])
        }
    }

    func testCallSearchAndRename() throws {
        let (server, recordingId) = try makeServer()
        let found = try server.call(tool: "search", arguments: ["query": "budget"])
        XCTAssertTrue(found.contains("Réunion"))

        let speakers = try server.call(
            tool: "list_speakers", arguments: ["recording_id": recordingId])
        XCTAssertTrue(speakers.contains("Marie"))

        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(speakers.utf8)) as? [[String: Any]])
        let speakerId = try XCTUnwrap(object.first?["id"] as? Int)
        let renamed = try server.call(
            tool: "rename_speaker", arguments: ["speaker_id": speakerId, "name": "Paul"])
        XCTAssertTrue(renamed.contains("Paul"))
    }

    func testUnknownToolIsReported() throws {
        let (server, _) = try makeServer()
        XCTAssertThrowsError(try server.call(tool: "delete_everything", arguments: [:]))
    }
}

final class ExternalIntelligenceTests: XCTestCase {

    func testLocalEndpointIsNotFlaggedAsLeaving() {
        let configuration = ExternalIntelligence.Configuration(
            isEnabled: true, provider: .ollama, endpoint: "http://127.0.0.1:11434/api/chat")
        XCTAssertFalse(configuration.sendsDataOutside)
        XCTAssertEqual(
            configuration.warning,
            NSLocalizedString(
                "intelligence.warning.staysOnMac", bundle: CoreResources.bundle,
                value: "The model runs on your Mac. No data is sent anywhere.", comment: ""))
    }

    func testRemoteEndpointIsFlagged() {
        let configuration = ExternalIntelligence.Configuration(
            isEnabled: true, provider: .anthropic)
        XCTAssertTrue(configuration.sendsDataOutside)
        XCTAssertEqual(
            configuration.warning,
            String(
                format: NSLocalizedString(
                    "intelligence.warning.dataLeavesMac", bundle: CoreResources.bundle,
                    value: "Transcript content will be sent to %@. This data leaves your Mac.",
                    comment: ""),
                URL(string: configuration.endpoint)?.host ?? configuration.endpoint))
    }

    func testDisabledByDefault() {
        XCTAssertFalse(ExternalIntelligence.Configuration().isEnabled)
    }

    func testResponseParsing() throws {
        let ollama = Data(#"{"message":{"content":"bonjour"}}"#.utf8)
        XCTAssertEqual(
            try ExternalIntelligence.extractText(from: ollama, provider: .ollama), "bonjour")
        let anthropic = Data(#"{"content":[{"type":"text","text":"salut"}]}"#.utf8)
        XCTAssertEqual(
            try ExternalIntelligence.extractText(from: anthropic, provider: .anthropic), "salut")
    }
}

final class DigestParsingTests: XCTestCase {

    func testParsesFourSections() {
        let answer = """
            RESUME
            - La réunion porte sur le budget.
            DECISIONS
            - Sanctuariser 10 % du budget
            ACTIONS
            - Marie rédige la note
            - Paul contacte la région
            QUESTIONS
            - Qui valide le calendrier ?
            """
        let digest = LocalIntelligence.parseDigest(answer)
        XCTAssertEqual(digest.summary, "La réunion porte sur le budget.")
        XCTAssertEqual(digest.decisions.count, 1)
        XCTAssertEqual(digest.actions.count, 2)
        XCTAssertEqual(digest.questions, ["Qui valide le calendrier ?"])
    }

    func testCondensesLongTranscripts() {
        var recording = Recording(sourcePath: "/tmp/a.wav", title: "Long")
        recording.id = 1
        var segments: [Segment] = []
        for index in 0..<4000 {
            var segment = Segment(
                recordingId: 1, start: Double(index), end: Double(index) + 1,
                text: "Une phrase assez longue numéro \(index) pour remplir la fenêtre")
            segment.id = Int64(index)
            segments.append(segment)
        }
        let document = TranscriptDocument(
            recording: recording, speakers: [], segments: segments, words: [:])
        let text = LocalIntelligence().transcriptText(document, limit: 12000)
        XCTAssertLessThan(text.count, 40000)
        XCTAssertTrue(text.contains("[…]"))
        XCTAssertTrue(text.contains("numéro 0"))
        XCTAssertTrue(text.contains("numéro 3999"))
    }
}

final class StereoWriterTests: XCTestCase {

    /// Micro et système n'arrivent jamais au même rythme : les deux voies doivent malgré
    /// tout rester alignées dans le temps, sans qu'un canal en avance décale l'autre.
    func testKeepsChannelsAlignedDespiteUnevenArrival() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("stereo-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }

        let writer = try StereoWriter(url: url, sampleRate: 16000, stereo: true)
        // Le canal gauche prend de l'avance, puis le droit rattrape.
        writer.appendLeft([Float](repeating: 0.5, count: 16000))
        writer.appendRight([Float](repeating: -0.5, count: 4000))
        writer.appendRight([Float](repeating: -0.5, count: 12000))
        let duration = try writer.finish()

        XCTAssertEqual(duration, 1.0, accuracy: 0.01)

        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.fileFormat.channelCount, 2)
        XCTAssertEqual(Double(file.length) / file.fileFormat.sampleRate, 1.0, accuracy: 0.01)
    }

    func testMonoWhenOnlyOneSource() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mono-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }

        let writer = try StereoWriter(url: url, sampleRate: 16000, stereo: false)
        writer.appendLeft([Float](repeating: 0.25, count: 8000))
        let duration = try writer.finish()

        XCTAssertEqual(duration, 0.5, accuracy: 0.01)
        XCTAssertEqual(try AVAudioFile(forReading: url).fileFormat.channelCount, 1)
    }
}

final class ChannelExtractionTests: XCTestCase {

    func testExtractsEachChannelSeparately() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("channels-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = directory.appendingPathComponent("stereo.wav")
        let writer = try StereoWriter(url: source, sampleRate: 16000, stereo: true)
        writer.appendLeft([Float](repeating: 0.8, count: 16000))
        writer.appendRight([Float](repeating: 0.1, count: 16000))
        _ = try writer.finish()

        XCTAssertEqual(AudioNormalizer.channelCount(of: source), 2)

        let left = try AudioNormalizer.extractChannel(
            0, from: source, to: directory.appendingPathComponent("g.wav"))
        let right = try AudioNormalizer.extractChannel(
            1, from: source, to: directory.appendingPathComponent("d.wav"))

        let leftLevel = AudioEnhancement.loudness(of: try AudioNormalizer.loadSamples(left))
        let rightLevel = AudioEnhancement.loudness(of: try AudioNormalizer.loadSamples(right))
        XCTAssertGreaterThan(leftLevel, rightLevel + 10, "les voies ne doivent pas être mélangées")

        XCTAssertThrowsError(
            try AudioNormalizer.extractChannel(
                5, from: source, to: directory.appendingPathComponent("x.wav")))
    }
}

final class ChannelNamingTests: XCTestCase {

    func testTwoChannelsAreNamedBySource() {
        XCTAssertNotEqual(
            ChannelNaming.label(forChannel: 0, of: 2), ChannelNaming.label(forChannel: 1, of: 2))
    }

    func testMoreChannelsFallBackToNumbers() {
        XCTAssertTrue(ChannelNaming.label(forChannel: 2, of: 4).contains("3"))
    }
}

/// Moteur factice : rend ce qu'on lui a dicté, pour éprouver la logique de réparation
/// sans dépendre d'un modèle.
actor StubTranscriptionEngine: TranscriptionEngine {
    nonisolated let identifier = "stub"
    nonisolated let displayName = "Moteur d'essai"

    private let excerptResponses: [String]
    private var callCount = 0
    private(set) var receivedLanguages: [String?] = []

    init(excerptResponses: [String]) {
        self.excerptResponses = excerptResponses
    }

    var calls: Int { callCount }

    func prepare() async throws {}
    func release() async {}

    func transcribe(
        audioURL: URL, language: String?, progress: @Sendable @escaping (Double) -> Void
    ) async throws -> TranscriptionOutput {
        TranscriptionOutput(text: "", words: [])
    }

    func transcribeExcerpt(samples: [Float], language: String?) async throws -> TranscriptionOutput {
        receivedLanguages.append(language)
        let text = callCount < excerptResponses.count ? excerptResponses[callCount] : ""
        callCount += 1
        // Des mots régulièrement répartis, pour vérifier le recalage des horodatages.
        let pieces = text.split(separator: " ").map(String.init)
        let step = pieces.isEmpty ? 0 : Double(samples.count) / 16000 / Double(pieces.count)
        let words = pieces.enumerated().map { index, word in
            TranscribedWord(
                text: word, start: Double(index) * step, end: Double(index + 1) * step,
                confidence: 0.9)
        }
        return TranscriptionOutput(text: text, words: words, language: language, confidence: 0.9)
    }
}

final class LanguageRepairTests: XCTestCase {

    private func segment(
        _ text: String, start: Double, end: Double, wordCount: Int? = nil, inaudible: Bool = false
    ) -> TranscriptMerger.MergedSegment {
        let pieces = text.split(separator: " ").map(String.init)
        let count = wordCount ?? pieces.count
        let words = (0..<count).map { index in
            TranscribedWord(
                text: index < pieces.count ? pieces[index] : "x",
                start: start + Double(index) * 0.2, end: start + Double(index) * 0.2 + 0.15)
        }
        return TranscriptMerger.MergedSegment(
            speakerLabel: "S1", start: start, end: end, text: text, words: words,
            averageConfidence: 0.8, speakerQuality: 0.9, hasOverlap: false, isInaudible: inaudible)
    }

    func testDominantLanguageWeightsByWordCount() {
        // Une phrase anglaise isolée ne doit pas faire basculer la langue du document.
        let segments = [
            segment("This is a short english sentence here now", start: 0, end: 4),
            segment(
                "Le rapport sur les transports urbains montre une progression notable de la fréquentation cette année",
                start: 5, end: 12),
            segment(
                "Nous avons également constaté que les budgets d'entretien des lignes n'ont pas suivi cette évolution",
                start: 13, end: 20),
        ]
        XCTAssertEqual(LanguageRepair.dominantLanguage(of: segments), "fr")
    }

    func testSuspectsIgnoreShortAndInaudibleSegments() {
        let options = LanguageRepair.Options()
        let segments = [
            segment("Bonjour à tous et bienvenue dans cette émission", start: 0, end: 4),
            segment("But I think we are not listening to you", start: 5, end: 9),
            segment("Yes indeed", start: 10, end: 11),  // trop court pour être classé
            segment(TranscriptMerger.inaudibleMarker, start: 12, end: 15, wordCount: 0, inaudible: true),
        ]
        let suspects = LanguageRepair.suspects(in: segments, dominant: "fr", options: options)
        XCTAssertEqual(suspects.map(\.index), [1])
    }

    func testSuspectsCatchMixedSegmentsThatStartInTheRightLanguage() {
        // Une dérive s'installe souvent en cours de tour de parole : la moitié française
        // ne doit pas masquer la moitié perdue.
        let mixed = segment(
            "Alors moi je voulais vous parler du rapport sur les transports urbains publié la semaine dernière "
                + "and then the whole thing became a completely different story that nobody expected at all",
            start: 0, end: 12)
        let suspects = LanguageRepair.suspects(
            in: [mixed], dominant: "fr", options: LanguageRepair.Options())
        XCTAssertEqual(suspects.map(\.index), [0], "un segment à moitié dérivé doit être repris")
        XCTAssertGreaterThan(suspects[0].share, 0.3)
    }

    func testLongSegmentIsSplitOnItsLongestInternalPauses() {
        // 30 secondes de parole avec deux longs silences : les coupures doivent tomber
        // dans les silences, pas au milieu des mots.
        var words: [TranscribedWord] = []
        var time = 0.0
        for index in 0..<60 {
            // Deux respirations franches, à peu près au tiers et aux deux tiers.
            if index == 20 || index == 40 { time += 1.4 }
            words.append(TranscribedWord(text: "mot\(index)", start: time, end: time + 0.35))
            time += 0.45
        }
        let long = TranscriptMerger.MergedSegment(
            speakerLabel: "S1", start: 0, end: time, text: words.map(\.text).joined(separator: " "),
            words: words, averageConfidence: 0.8, speakerQuality: 0.9)

        let fragments = LanguageRepair.repairFragments(of: long, maximumDuration: 13)
        XCTAssertGreaterThanOrEqual(fragments.count, 2)
        for fragment in fragments {
            XCTAssertLessThanOrEqual(fragment.end - fragment.start, 13.5, "fragment trop long")
        }
        // Couverture continue, sans trou ni recouvrement.
        XCTAssertEqual(fragments.first?.start ?? -1, long.start, accuracy: 0.001)
        XCTAssertEqual(fragments.last?.end ?? -1, long.end, accuracy: 0.001)
        for index in fragments.indices.dropLast() {
            XCTAssertEqual(fragments[index].end, fragments[index + 1].start, accuracy: 0.001)
        }
        // Chaque coupure tombe dans un silence, jamais pendant un mot.
        for index in fragments.indices.dropLast() {
            let cut = fragments[index].end
            let interrupted = words.contains { $0.start < cut && $0.end > cut }
            XCTAssertFalse(interrupted, "coupure au milieu d'un mot à \(cut)")
        }
    }

    func testShortSegmentIsNotFragmented() {
        let short = segment("Bonjour à tous et bienvenue", start: 5, end: 9)
        let fragments = LanguageRepair.repairFragments(of: short, maximumDuration: 13)
        XCTAssertEqual(fragments.count, 1)
        XCTAssertEqual(fragments[0].start, 5)
        XCTAssertEqual(fragments[0].end, 9)
    }

    func testRepairReplacesOnlyWhenLanguageComesBack() async throws {
        let segments = [
            segment("Bonjour à tous et bienvenue dans cette émission du jour", start: 0, end: 5),
            segment("The two blocks posed one on the other you see", start: 6, end: 10),
            segment("And then he part and says bon continuation so I detest", start: 11, end: 15),
        ]
        // Le premier extrait revient en français, le second reste en anglais.
        let engine = StubTranscriptionEngine(excerptResponses: [
            "C'est deux blocs posés l'un sur l'autre vous voyez très bien",
            "And then he part and says the same thing again in english",
        ])

        let audio = FileManager.default.temporaryDirectory
            .appendingPathComponent("repair-\(UUID().uuidString).wav")
        try Self.writeSilence(seconds: 20, to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }

        let result = try await LanguageRepair.repair(
            segments: segments, audioURL: audio, engine: engine, expectedLanguage: "fr")

        XCTAssertEqual(result.outcome.suspected, 2)
        XCTAssertEqual(result.outcome.repaired, 1)
        XCTAssertEqual(result.outcome.kept, 1)
        XCTAssertEqual(
            result.segments[1].text, "C'est deux blocs posés l'un sur l'autre vous voyez très bien")
        // Le passage non corrigé est conservé tel quel plutôt que remplacé par une
        // seconde dérive.
        XCTAssertEqual(result.segments[2].text, segments[2].text)
        // La langue voulue est bien transmise au moteur.
        let languages = await engine.receivedLanguages
        XCTAssertEqual(languages, ["fr", "fr"])
    }

    func testRepairKeepsTimestampsInsideOriginalSegment() async throws {
        let original = segment("The designer see what the mechanic is doing", start: 30, end: 34)
        let engine = StubTranscriptionEngine(excerptResponses: [
            "le designer c'est qui ce mec exactement voilà"
        ])
        let audio = FileManager.default.temporaryDirectory
            .appendingPathComponent("repair-\(UUID().uuidString).wav")
        try Self.writeSilence(seconds: 40, to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }

        let result = try await LanguageRepair.repair(
            segments: [original], audioURL: audio, engine: engine, expectedLanguage: "fr")

        XCTAssertEqual(result.outcome.repaired, 1)
        let words = result.segments[0].words
        XCTAssertFalse(words.isEmpty)
        for word in words {
            XCTAssertGreaterThanOrEqual(word.start, original.start)
            XCTAssertLessThanOrEqual(word.end, original.end)
            XCTAssertLessThanOrEqual(word.start, word.end)
        }
        for index in words.indices.dropLast() {
            XCTAssertLessThanOrEqual(words[index].start, words[index + 1].start)
        }
    }

    func testDisabledRepairLeavesEverythingUntouched() async throws {
        let segments = [segment("But I think we are not listening to you", start: 0, end: 4)]
        let engine = StubTranscriptionEngine(excerptResponses: ["jamais appelé"])
        let audio = FileManager.default.temporaryDirectory
            .appendingPathComponent("repair-\(UUID().uuidString).wav")
        try Self.writeSilence(seconds: 10, to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }

        let result = try await LanguageRepair.repair(
            segments: segments, audioURL: audio, engine: engine, expectedLanguage: "fr",
            options: LanguageRepair.Options(isEnabled: false))
        XCTAssertEqual(result.outcome.repaired, 0)
        let calls = await engine.calls
        XCTAssertEqual(calls, 0)
    }

    static func writeSilence(seconds: Double, to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        let file = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(seconds * 16000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        // Un peu de signal : un fichier strictement muet peut être rejeté en amont.
        for index in 0..<Int(frames) {
            buffer.floatChannelData![0][index] = 0.01 * sin(Float(index) / 50)
        }
        try file.write(from: buffer)
    }
}


final class LanguageRepairGuardTests: XCTestCase {

    private func segment(
        _ text: String, start: Double, end: Double, inaudible: Bool = false
    ) -> TranscriptMerger.MergedSegment {
        let pieces = text.split(separator: " ").map(String.init)
        let step = pieces.isEmpty ? 0 : (end - start) / Double(pieces.count)
        let words = pieces.enumerated().map { index, word in
            TranscribedWord(
                text: word, start: start + Double(index) * step,
                end: start + Double(index + 1) * step - 0.02)
        }
        return TranscriptMerger.MergedSegment(
            speakerLabel: "S1", start: start, end: end, text: text, words: words,
            averageConfidence: 0.8, speakerQuality: 0.9, hasOverlap: false, isInaudible: inaudible)
    }

    func testOptionsClampDegenerateValues() {
        // Une fenêtre nulle ferait tourner la détection sans fin.
        let options = LanguageRepair.Options(
            minimumWords: 0, confidenceThreshold: 5, contextPadding: -1,
            maximumSegmentDuration: 0, windowWords: 0, foreignShareThreshold: -3)
        XCTAssertGreaterThanOrEqual(options.windowWords, 1)
        XCTAssertGreaterThanOrEqual(options.minimumWords, 1)
        XCTAssertGreaterThanOrEqual(options.maximumSegmentDuration, 1)
        XCTAssertEqual(options.confidenceThreshold, 1)
        XCTAssertEqual(options.contextPadding, 0)
        XCTAssertEqual(options.foreignShareThreshold, 0)
    }

    func testEnglishDocumentIsLeftAlone() async throws {
        // La dérive documentée va vers l'anglais : sur un document anglais, tout
        // déclenchement serait un faux positif.
        let segments = [
            segment("This is a fairly long english sentence about urban transport policy", start: 0, end: 5),
            segment("And here is another english sentence that continues the same discussion", start: 6, end: 11),
        ]
        let engine = StubTranscriptionEngine(excerptResponses: ["jamais appelé"])
        let audio = FileManager.default.temporaryDirectory
            .appendingPathComponent("guard-\(UUID().uuidString).wav")
        try LanguageRepairTests.writeSilence(seconds: 15, to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }

        let result = try await LanguageRepair.repair(
            segments: segments, audioURL: audio, engine: engine, expectedLanguage: "en")
        XCTAssertEqual(result.outcome.repaired, 0)
        XCTAssertNotNil(result.outcome.abandonedReason)
        let calls = await engine.calls
        XCTAssertEqual(calls, 0)
    }

    func testAbandonsWhenTooMuchOfTheDocumentLooksForeign() async throws {
        // Si presque tout paraît étranger sur un document fourni, c'est l'hypothèse de
        // langue qui est fausse, pas le texte.
        let segments = (0..<30).map { index in
            segment(
                "This is an english sentence number \(index) that goes on for quite a while indeed",
                start: Double(index) * 5, end: Double(index) * 5 + 4)
        }
        let engine = StubTranscriptionEngine(excerptResponses: ["jamais appelé"])
        let audio = FileManager.default.temporaryDirectory
            .appendingPathComponent("guard-\(UUID().uuidString).wav")
        try LanguageRepairTests.writeSilence(seconds: 160, to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }

        let result = try await LanguageRepair.repair(
            segments: segments, audioURL: audio, engine: engine, expectedLanguage: "fr")
        XCTAssertEqual(result.outcome.repaired, 0)
        XCTAssertNotNil(result.outcome.abandonedReason)
        let calls = await engine.calls
        XCTAssertEqual(calls, 0, "aucune reprise ne doit être tentée")
    }

    func testRepairRefusesATruncatedResult() async throws {
        // Une reprise qui ne rend que deux mots ferait chuter la part étrangère sans
        // rien réparer : elle doit être refusée.
        let long = segment(
            "But then I think that we should really consider the whole situation again before deciding",
            start: 0, end: 6)
        let engine = StubTranscriptionEngine(excerptResponses: ["Oui voilà"])
        let audio = FileManager.default.temporaryDirectory
            .appendingPathComponent("guard-\(UUID().uuidString).wav")
        try LanguageRepairTests.writeSilence(seconds: 12, to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }

        let result = try await LanguageRepair.repair(
            segments: [long], audioURL: audio, engine: engine, expectedLanguage: "fr")
        XCTAssertEqual(result.outcome.repaired, 0)
        XCTAssertEqual(result.outcome.kept, 1)
        XCTAssertEqual(result.segments[0].text, long.text, "le texte d'origine est conservé")
    }

    func testFragmentsCoverTheSegmentWithoutHolesOrOverlap() {
        // Segment long avec des respirations franches : la couverture doit rester exacte.
        var words: [TranscribedWord] = []
        var time = 0.0
        for index in 0..<80 {
            if index % 15 == 0, index > 0 { time += 1.2 }
            words.append(TranscribedWord(text: "mot\(index)", start: time, end: time + 0.3))
            time += 0.4
        }
        let long = TranscriptMerger.MergedSegment(
            speakerLabel: "S1", start: 0, end: time, text: "x", words: words,
            averageConfidence: 0.8, speakerQuality: 0.9)

        let fragments = LanguageRepair.repairFragments(of: long, maximumDuration: 6)
        XCTAssertGreaterThan(fragments.count, 3)
        XCTAssertEqual(fragments.first!.start, long.start, accuracy: 0.001)
        XCTAssertEqual(fragments.last!.end, long.end, accuracy: 0.001)
        for index in fragments.indices.dropLast() {
            XCTAssertEqual(fragments[index].end, fragments[index + 1].start, accuracy: 0.001)
        }
        for fragment in fragments {
            XCTAssertGreaterThan(fragment.end - fragment.start, 0.4, "fragment résiduel non fusionné")
            XCTAssertLessThanOrEqual(fragment.end - fragment.start, 6.6)
        }
    }

    func testFragmentationFallsBackToTimeWhenNoPauseIsUsable() {
        // Débit continu sans aucun silence exploitable : on coupe quand même, sinon le
        // fragment resterait trop long et pourrait dériver à son tour.
        var words: [TranscribedWord] = []
        var time = 0.0
        for index in 0..<100 {
            words.append(TranscribedWord(text: "mot\(index)", start: time, end: time + 0.28))
            time += 0.3
        }
        let long = TranscriptMerger.MergedSegment(
            speakerLabel: "S1", start: 0, end: time, text: "x", words: words,
            averageConfidence: 0.8, speakerQuality: 0.9)
        let fragments = LanguageRepair.repairFragments(of: long, maximumDuration: 6)
        for fragment in fragments {
            XCTAssertLessThanOrEqual(fragment.end - fragment.start, 6.6)
        }
    }

    func testMultiFragmentRepairDoesNotDuplicateWordsAtSeams() async throws {
        // Un segment long est repris en plusieurs morceaux : la marge de contexte ne doit
        // pas faire apparaître deux fois les mots situés autour des coupures.
        var words: [TranscribedWord] = []
        var time = 0.0
        for index in 0..<40 {
            if index % 10 == 0, index > 0 { time += 1.0 }
            words.append(
                TranscribedWord(text: "english\(index)", start: time, end: time + 0.3))
            time += 0.4
        }
        let long = TranscriptMerger.MergedSegment(
            speakerLabel: "S1", start: 0, end: time,
            text: "But I think that we should really consider the whole thing again you know",
            words: words, averageConfidence: 0.8, speakerQuality: 0.9)

        // Chaque fragment rend une phrase française distincte et suffisamment longue.
        let engine = StubTranscriptionEngine(excerptResponses: (0..<8).map { index in
            "voici la phrase française numéro \(index) qui contient assez de mots pour être classée correctement et reconnue"
        })
        let audio = FileManager.default.temporaryDirectory
            .appendingPathComponent("seam-\(UUID().uuidString).wav")
        try LanguageRepairTests.writeSilence(seconds: time + 5, to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }

        let result = try await LanguageRepair.repair(
            segments: [long], audioURL: audio, engine: engine, expectedLanguage: "fr")

        guard result.outcome.repaired == 1 else {
            return XCTFail("la reprise aurait dû aboutir : \(result.outcome)")
        }
        let repairedWords = result.segments[0].words
        XCTAssertGreaterThan(repairedWords.count, 0)
        // Ordre strict et bornes respectées.
        for index in repairedWords.indices.dropLast() {
            XCTAssertLessThanOrEqual(repairedWords[index].start, repairedWords[index + 1].start)
        }
        for word in repairedWords {
            XCTAssertGreaterThanOrEqual(word.start, long.start - 0.001)
            XCTAssertLessThanOrEqual(word.end, long.end + 0.001)
        }
        // Aucun mot ne doit apparaître deux fois au même instant, ce qui signalerait une
        // double transcription de la zone de recouvrement.
        for index in repairedWords.indices.dropLast() {
            let current = repairedWords[index]
            let next = repairedWords[index + 1]
            let sameWordTwice = current.text == next.text && abs(current.start - next.start) < 0.2
            XCTAssertFalse(sameWordTwice, "mot dupliqué à la jointure : \(current.text)")
        }
    }

    func testDominantLanguageNeedsAClearMajority() {
        // Document franchement bilingue : aucune langue ne domine, on ne répare rien.
        let segments = [
            segment(
                "Le rapport sur les transports urbains montre une progression notable de la fréquentation",
                start: 0, end: 6),
            segment(
                "The report on urban transport shows a notable progression of the ridership this year",
                start: 7, end: 13),
        ]
        XCTAssertNil(LanguageRepair.dominantLanguage(of: segments))
    }
}
