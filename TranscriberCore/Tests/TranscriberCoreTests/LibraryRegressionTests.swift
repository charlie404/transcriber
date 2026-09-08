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

    // MARK: - Résumé persisté et notes libres

    private func makeStoreWithRecording() throws -> (LibraryStore, Int64) {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recording = try store.insert(
            Recording(sourcePath: "/tmp/entretien.wav", title: "Entretien", duration: 60))
        return (store, try XCTUnwrap(recording.id))
    }

    func testSummarySurvivesSelectionChangeBecauseItLivesInTheDatabase() throws {
        let (store, id) = try makeStoreWithRecording()
        try store.saveSummary(recordingId: id, text: "Les parties ont convenu d'un délai.")

        let reloaded = try store.summary(recordingId: id)
        XCTAssertEqual(reloaded?.text, "Les parties ont convenu d'un délai.")
        XCTAssertEqual(reloaded?.isEdited, false)
    }

    func testEditedSummaryIsMarkedSoRegeneratingCanWarn() throws {
        let (store, id) = try makeStoreWithRecording()
        try store.saveSummary(recordingId: id, text: "Texte du modèle")
        try store.saveSummary(recordingId: id, text: "Texte retravaillé", isEdited: true)

        let reloaded = try store.summary(recordingId: id)
        XCTAssertEqual(reloaded?.text, "Texte retravaillé")
        XCTAssertEqual(reloaded?.isEdited, true)
    }

    func testDeletingARecordingTakesItsSummaryAlong() throws {
        let (store, id) = try makeStoreWithRecording()
        try store.saveSummary(recordingId: id, text: "À jeter avec le reste")

        let workspace = Workspace(
            root: FileManager.default.temporaryDirectory
                .appendingPathComponent("summary-\(UUID().uuidString)", isDirectory: true))
        try workspace.prepare()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        try store.deleteRecording(id: id, workspace: workspace)

        XCTAssertNil(try store.summary(recordingId: id))
    }

    func testWritingNotesLeavesTheProcessingStateAlone() throws {
        let (store, id) = try makeStoreWithRecording()
        try store.updateProcessingState(recordingId: id, status: .processing, stage: .diarized)
        try store.updateNotes(recordingId: id, notes: "Rappeler le témoin")

        let row = try XCTUnwrap(store.recording(id: id))
        XCTAssertEqual(row.notes, "Rappeler le témoin")
        XCTAssertEqual(
            row.status, .processing,
            "les notes se saisissent pendant le traitement : les écrire ne doit rien remettre en cause")
        XCTAssertEqual(row.stage, .diarized)
    }

    func testSearchFindsARecordingByItsNotes() throws {
        let (store, id) = try makeStoreWithRecording()
        try store.updateNotes(recordingId: id, notes: "Vérifier le chiffre du chalutier")

        let hits = try store.searchNotes("chalutier")
        XCTAssertEqual(hits.map(\.recordingId), [id])
        XCTAssertTrue(hits.first?.snippet.contains("⟦") ?? false)
    }

    func testSearchIgnoresRecordingsWhoseOnlyMatchIsTheirTitle() throws {
        let (store, _) = try makeStoreWithRecording()

        XCTAssertTrue(
            try store.searchNotes("Entretien").isEmpty,
            "un titre est déjà visible dans la bibliothèque, il n'a pas à ressortir en note")
    }

    /// Le filtre doit vivre dans la requête, pas après elle : appliqué en Swift, la limite
    /// était consommée par des enregistrements trouvés sur leur seul titre, et une note qui
    /// contenait vraiment le mot cherché n'arrivait jamais jusqu'à l'utilisateur.
    func testFindsANoteEvenWhenManyTitlesMatchTheSameWord() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        for index in 0..<20 {
            _ = try store.insert(
                Recording(sourcePath: "/tmp/\(index).wav", title: "Comité du \(index) mars"))
        }
        let target = try store.insert(
            Recording(sourcePath: "/tmp/cible.wav", title: "Entretien"))
        try store.updateNotes(
            recordingId: try XCTUnwrap(target.id), notes: "comité de suivi à relancer")

        let hits = try store.searchNotes("comité", limit: 5)

        XCTAssertEqual(
            hits.map(\.recordingId), [target.id],
            "vingt titres ne doivent pas consommer la limite au détriment de la seule note")
    }

    func testClearingNotesRemovesThemFromSearch() throws {
        let (store, id) = try makeStoreWithRecording()
        try store.updateNotes(recordingId: id, notes: "Contacter la préfecture")
        XCTAssertFalse(try store.searchNotes("préfecture").isEmpty)

        try store.updateNotes(recordingId: id, notes: nil)
        XCTAssertTrue(try store.searchNotes("préfecture").isEmpty)
    }
}
