import Foundation
import XCTest

@testable import TranscriberCore

/// Non-régression de la sélection multiple de la bibliothèque : ces règles décident ce qu'une
/// action détruit, et une liste SwiftUI ne se teste pas.
final class LibraryRegressionTests: XCTestCase {

    // MARK: - Cibles d'une action

    func testActsOnWholeSelectionWhenClickingInsideIt() {
        let targets = RecordingSelection.targets(
            clicked: 2, selection: [1, 2, 3], visibleOrder: [1, 2, 3, 4])
        XCTAssertEqual(targets, [1, 2, 3])
    }

    /// Le geste hors sélection ne doit pas se transformer en action de masse : un menu
    /// contextuel ouvert par mégarde sur une ligne voisine supprimerait tout le reste.
    func testActsOnClickedRowOnlyWhenClickingOutsideSelection() {
        let targets = RecordingSelection.targets(
            clicked: 4, selection: [1, 2, 3], visibleOrder: [1, 2, 3, 4])
        XCTAssertEqual(targets, [4])
    }

    func testActsOnClickedRowWhenSelectionHoldsItAlone() {
        let targets = RecordingSelection.targets(
            clicked: 2, selection: [2], visibleOrder: [1, 2, 3])
        XCTAssertEqual(targets, [2])
    }

    /// Un lot doit partir du haut de la liste, et non de l'ordre arbitraire d'un ensemble.
    func testOrdersTargetsLikeTheVisibleList() {
        let targets = RecordingSelection.targets(
            clicked: 30, selection: [30, 10, 20], visibleOrder: [20, 30, 10])
        XCTAssertEqual(targets, [20, 30, 10])
    }

    /// Une ligne filtrée entre le clic et l'action reste une cible : la perdre en route ferait
    /// échouer l'action en silence sur une partie du lot.
    func testKeepsTargetsMissingFromTheVisibleOrder() {
        let targets = RecordingSelection.targets(
            clicked: 1, selection: [1, 2, 9], visibleOrder: [1, 2])
        XCTAssertEqual(targets, [1, 2, 9])
    }

    // MARK: - Chargement du document

    /// L'éditeur lit le document une première fois de façon synchrone, puis ignore la valeur
    /// que l'observation lui livre juste après si elle est identique : sans quoi il se
    /// reconstruit entièrement pour rien à chaque changement de sélection. Cette égalité est
    /// donc une condition de correction, pas une commodité. Si les deux requêtes divergent
    /// (un tri qui change d'un côté, une colonne ajoutée à l'autre), l'éditeur ignorerait une
    /// vraie mise à jour et resterait figé sur des données périmées, sans rien signaler.
    func testLoadsTheSameDocumentAsTheObservationDelivers() async throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let inserted = try store.insert(
            Recording(sourcePath: "/tmp/reunion.wav", title: "Réunion", duration: 42))
        let id = try XCTUnwrap(inserted.id)

        let speakers = [
            Speaker(recordingId: id, engineLabel: "S2", displayName: "Bruno", isNamed: true, colorIndex: 1),
            Speaker(recordingId: id, engineLabel: "S1", displayName: "Alice", isNamed: true, colorIndex: 0),
        ]
        var segments: [(segment: Segment, words: [Word])] = []
        for index in 0..<3 {
            let start = Double(index) * 5
            let segment = Segment(
                recordingId: id, start: start, end: start + 4,
                text: "Phrase \(index)", orderIndex: index)
            var words: [Word] = []
            for position in 0..<2 {
                let wordStart = start + Double(position)
                words.append(
                    Word(
                        segmentId: 0, start: wordStart, end: wordStart + 0.5,
                        text: "mot\(position)", confidence: 0.9, orderIndex: position))
            }
            segments.append((segment: segment, words: words))
        }
        try store.replaceTranscript(
            recordingId: id, speakers: speakers, segments: segments,
            labelForSegment: Dictionary(
                uniqueKeysWithValues: segments.indices.map { ($0, Optional("S1")) }))

        let loaded = try XCTUnwrap(store.loadDocument(recordingId: id))
        var delivered: TranscriptDocument?
        for try await value in store.observeDocument(recordingId: id) {
            delivered = value
            break
        }
        let observed = try XCTUnwrap(delivered)

        XCTAssertEqual(loaded, observed)
    }

    // MARK: - Sélection et visibilité

    func testDropsSelectedItemsThatLeftTheVisibleList() {
        let pruned = RecordingSelection.pruned([1, 2, 3], keeping: [2, 3, 4])
        XCTAssertEqual(pruned, [2, 3])
    }

    func testKeepsSelectionWhenEverythingStaysVisible() {
        let pruned = RecordingSelection.pruned([2, 3], keeping: [1, 2, 3])
        XCTAssertEqual(pruned, [2, 3])
    }

    // MARK: - Ligne suivante après suppression

    func testSelectsTheFollowingRowAfterDeletion() {
        let next = RecordingSelection.successor(after: [2, 3], in: [1, 2, 3, 4])
        XCTAssertEqual(next, 4)
    }

    /// Supprimer la fin de la liste doit remonter, sinon le volet de détail reste vide.
    func testFallsBackToThePreviousRowWhenDeletingTheLastOnes() {
        let next = RecordingSelection.successor(after: [3, 4], in: [1, 2, 3, 4])
        XCTAssertEqual(next, 2)
    }

    func testSelectsNothingWhenEverythingIsDeleted() {
        XCTAssertNil(RecordingSelection.successor(after: [1, 2], in: [1, 2]))
    }

    func testSelectsNothingWhenTheDeletionTouchesNoVisibleRow() {
        XCTAssertNil(RecordingSelection.successor(after: [9], in: [1, 2]))
    }
}
