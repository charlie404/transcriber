import Foundation
import GRDB
import XCTest

@testable import TranscriberCore

/// Non-régression des opérations de correction manuelle et de leur annulation.
/// Chaque cas reproduit une incohérence que l'utilisateur voyait à l'écran sans
/// qu'aucune erreur ne soit signalée.
final class SpeakerRegressionTests: XCTestCase {

    // MARK: - Fixtures

    /// Trois segments de deux mots, deux locuteurs nommés, comme la fixture des
    /// tests d'opérations existants.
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

    /// Un seul segment, décrit par une liste de mots libre : sert aux cas où la
    /// répartition des mots est justement ce qui est mis à l'épreuve.
    private func makeSingleSegmentFixture(
        segment: Segment, words: [Word]
    ) throws -> (LibraryStore, SpeakerOperations, Int64) {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recording = try store.insert(Recording(sourcePath: "/tmp/b.wav", title: "B"))
        let id = try XCTUnwrap(recording.id)
        var seeded = segment
        seeded.recordingId = id
        try store.replaceTranscript(
            recordingId: id,
            speakers: [
                Speaker(
                    recordingId: id, engineLabel: "S1", displayName: "Locuteur 1", isNamed: true,
                    colorIndex: 0)
            ],
            segments: [(segment: seeded, words: words)],
            labelForSegment: [0: "S1"])
        return (store, SpeakerOperations(store: store), id)
    }

    // MARK: - Constat 11 · Annulation d'une édition de texte

    func testUndoingTextEditRestoresWords() throws {
        let (store, ops, id) = try makeFixture()
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let segmentId = try XCTUnwrap(document.segments.first?.id)

        let token = try ops.updateText(segmentId: segmentId, text: "salut")
        try ops.revert(token)

        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(document.segments.first?.text, "un deux")
        let words = try XCTUnwrap(document.words[segmentId])
        XCTAssertEqual(words.map(\.text), ["un", "deux"], "l'écran doit dire ce que l'export dit")
        XCTAssertEqual(words[0].start, 0, accuracy: 0.001)
        XCTAssertEqual(words[1].end, 2, accuracy: 0.001)
    }

    func testUndoingTextEditOnSegmentWithoutWordsLeavesNoOrphanWord() throws {
        let (store, ops, id) = try makeSingleSegmentFixture(
            segment: Segment(recordingId: 0, start: 0, end: 4, text: "sans horodatage"), words: [])
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let segmentId = try XCTUnwrap(document.segments.first?.id)

        let token = try ops.updateText(segmentId: segmentId, text: "réécrit")
        try ops.revert(token)

        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(document.segments.first?.text, "sans horodatage")
        XCTAssertNil(document.words[segmentId])
    }

    // MARK: - Constat 14 · Annulation d'une fusion de locuteurs

    func testUndoingSpeakerMergeRestoresVoicePrint() throws {
        let (store, ops, id) = try makeFixture()
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        var first = try XCTUnwrap(document.speakers.first)
        var second = try XCTUnwrap(document.speakers.last)
        first.embeddingVector = [1, 0, 0]
        second.embeddingVector = [0, 1, 0]
        let enrolled = [first, second]
        try store.database.write { db in
            for speaker in enrolled { try speaker.update(db) }
        }
        let survivorId = try XCTUnwrap(first.id)

        let token = try ops.merge(speakerIds: [try XCTUnwrap(second.id)], into: survivorId)
        try ops.revert(token)

        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let survivor = try XCTUnwrap(document.speakers.first { $0.id == survivorId })
        XCTAssertEqual(
            survivor.embeddingVector, [1, 0, 0],
            "une voix composite ne doit pas survivre à l'annulation")
    }

    func testUndoingNamedSpeakerMergeRestoresUnnamedState() throws {
        let (store, ops, id) = try makeFixture()
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        var first = try XCTUnwrap(document.speakers.first)
        first.isNamed = false
        let unnamed = first
        try store.database.write { db in try unnamed.update(db) }
        let survivorId = try XCTUnwrap(first.id)
        let absorbedId = try XCTUnwrap(document.speakers.last?.id)

        let token = try ops.merge(speakerIds: [absorbedId], into: survivorId, name: "Marie")
        try ops.revert(token)

        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let survivor = try XCTUnwrap(document.speakers.first { $0.id == survivorId })
        XCTAssertFalse(survivor.isNamed)
    }

    // MARK: - Constat 42 · Scission d'un segment sans mots horodatés

    func testSplitKeepsInaudibleTextOnBothHalves() throws {
        let (store, ops, id) = try makeSingleSegmentFixture(
            segment: Segment(
                recordingId: 0, start: 0, end: 4, text: TranscriptMerger.inaudibleMarker,
                isInaudible: true),
            words: [])
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let segmentId = try XCTUnwrap(document.segments.first?.id)

        _ = try ops.splitSegment(segmentId: segmentId, at: 2)

        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(document.segments.count, 2)
        XCTAssertEqual(
            document.segments.map(\.text),
            [TranscriptMerger.inaudibleMarker, TranscriptMerger.inaudibleMarker],
            "la scission ne doit pas effacer le texte du tour inaudible")
        XCTAssertTrue(document.segments.allSatisfy(\.isInaudible))
    }

    func testRefusesSplitThatWouldEmptyAHalf() throws {
        let (store, ops, id) = try makeSingleSegmentFixture(
            segment: Segment(recordingId: 0, start: 0, end: 5, text: "un deux"),
            words: [
                Word(segmentId: 0, start: 0, end: 1, text: "un"),
                Word(segmentId: 0, start: 4, end: 5, text: "deux"),
            ])
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let segmentId = try XCTUnwrap(document.segments.first?.id)

        XCTAssertThrowsError(try ops.splitSegment(segmentId: segmentId, at: 0.3)) { error in
            guard case TranscriberError.invalidOperation = error else {
                return XCTFail("erreur inattendue : \(error)")
            }
        }

        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(document.segments.count, 1)
        XCTAssertEqual(document.segments.first?.id, segmentId)
        XCTAssertEqual(document.segments.first?.text, "un deux")
    }

    // MARK: - Constat 45 · Identifiants conservés par l'annulation

    func testUndoingSplitKeepsSegmentIdSoEarlierUndoStillApplies() throws {
        let (store, ops, id) = try makeFixture()
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let segmentId = try XCTUnwrap(document.segments.first?.id)
        let originalText = try XCTUnwrap(document.segments.first?.text)

        let edit = try ops.updateText(segmentId: segmentId, text: "corrigé bis")
        let split = try ops.splitSegment(segmentId: segmentId, at: 1)

        try ops.revert(split)
        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(
            document.segments.first?.id, segmentId,
            "un identifiant neuf rendrait muettes les annulations empilées plus tôt")

        try ops.revert(edit)
        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(document.segments.first?.text, originalText)
        XCTAssertEqual(document.words[segmentId]?.map(\.text), ["un", "deux"])
    }

    func testUndoingSegmentMergeKeepsSegmentIds() throws {
        let (store, ops, id) = try makeFixture()
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let ids = document.segments.compactMap(\.id)
        XCTAssertEqual(ids.count, 3)

        let token = try ops.mergeSegments(segmentIds: [ids[0], ids[1]])
        try ops.revert(token)

        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(document.segments.compactMap(\.id), ids)
        XCTAssertEqual(document.words[ids[0]]?.map(\.text), ["un", "deux"])
        XCTAssertEqual(document.words[ids[1]]?.map(\.text), ["trois", "quatre"])
    }

    func testRevertingTextEditReportsMissingSegment() throws {
        let (store, ops, id) = try makeFixture()
        let document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let segmentId = try XCTUnwrap(document.segments.first?.id)

        let token = try ops.updateText(segmentId: segmentId, text: "corrigé")
        try store.database.write { db in _ = try Segment.deleteOne(db, key: segmentId) }

        XCTAssertThrowsError(try ops.revert(token)) { error in
            guard case TranscriberError.notFound = error else {
                return XCTFail("erreur inattendue : \(error)")
            }
        }
    }
}
