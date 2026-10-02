import Foundation
import GRDB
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

/// Audio, dossiers, chapitres et intégrité : ce que la bibliothèque efface ou garde.
final class LibraryMaintenanceRegressionTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func makeWorkspace() throws -> Workspace {
        let workspace = Workspace(root: scratch.appendingPathComponent("workspace", isDirectory: true))
        try workspace.prepare()
        return workspace
    }

    /// Enregistrement pourvu d'une copie de travail dans `Media/<id>/`.
    private func insertWithWorkingCopy(
        _ store: LibraryStore, workspace: Workspace, source: URL, importedAt: Date = Date(),
        status: RecordingStatus = .done
    ) throws -> (id: Int64, workingCopy: URL) {
        var recording = try store.insert(
            Recording(sourcePath: source.path, title: "Prise", importedAt: importedAt, status: status))
        let id = try XCTUnwrap(recording.id)
        let directory = workspace.directory(forRecording: id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let workingCopy = directory.appendingPathComponent("audio-16k.wav")
        try Data(repeating: 1, count: 4096).write(to: workingCopy)
        try Data("crêtes".utf8).write(to: directory.appendingPathComponent("audio-16k.peaks"))
        recording.normalizedAudioPath = workingCopy.path
        try store.update(recording)
        return (id, workingCopy)
    }

    // MARK: - D4-13, D5-04 · Supprimer l'audio garde l'original d'une capture

    func testDiscardingAudioKeepsTheOriginalOfARecordingMadeInTheApp() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let workspace = try makeWorkspace()
        let capture = workspace.recordingsDirectory.appendingPathComponent("réunion.m4a")
        try Data("capture".utf8).write(to: capture)
        let (id, workingCopy) = try insertWithWorkingCopy(store, workspace: workspace, source: capture)

        try store.discardAudio(recordingId: id, workspace: workspace)

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: capture.path),
            "l'original d'une capture est la seule trace de la réunion : seules les copies de travail partent")
        XCTAssertFalse(FileManager.default.fileExists(atPath: workingCopy.path))
        XCTAssertNil(try store.recording(id: id)?.normalizedAudioPath)
    }

    /// Un chemin d'audio normalisé qui désignerait le fichier de l'utilisateur (ancienne
    /// version, base copiée) ne doit jamais conduire à l'effacer.
    func testDiscardingAudioNeverDeletesAFileOutsideTheMediaFolder() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let workspace = try makeWorkspace()
        let userFile = scratch.appendingPathComponent("entretien.wav")
        try Data("original".utf8).write(to: userFile)
        var recording = try store.insert(
            Recording(sourcePath: userFile.path, title: "Entretien", status: .done))
        recording.normalizedAudioPath = userFile.path
        try store.update(recording)

        try store.discardAudio(recordingId: try XCTUnwrap(recording.id), workspace: workspace)

        XCTAssertTrue(FileManager.default.fileExists(atPath: userFile.path))
    }

    // MARK: - D5-03, D8-03 · Rétention de l'audio

    func testRetentionLeavesARecordingBeingProcessedAlone() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let workspace = try makeWorkspace()
        let source = scratch.appendingPathComponent("ancien.wav")
        try Data("source".utf8).write(to: source)
        let old = Date().addingTimeInterval(-40 * 86_400)
        let (_, workingCopy) = try insertWithWorkingCopy(
            store, workspace: workspace, source: source, importedAt: old, status: .processing)

        try store.purgeAudio(olderThan: 30, workspace: workspace)

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: workingCopy.path),
            "le traitement en cours lit cet audio : le retirer le ferait échouer")
    }

    func testRetentionRemovesOldWorkingCopiesButKeepsCaptures() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let workspace = try makeWorkspace()
        let capture = workspace.recordingsDirectory.appendingPathComponent("appel.m4a")
        try Data("capture".utf8).write(to: capture)
        let old = Date().addingTimeInterval(-40 * 86_400)
        let (oldId, oldCopy) = try insertWithWorkingCopy(
            store, workspace: workspace, source: capture, importedAt: old)
        let recentSource = scratch.appendingPathComponent("récent.wav")
        try Data("source".utf8).write(to: recentSource)
        let (_, recentCopy) = try insertWithWorkingCopy(
            store, workspace: workspace, source: recentSource)

        let purged = try store.purgeAudio(olderThan: 30, workspace: workspace)

        XCTAssertEqual(purged, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldCopy.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: capture.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recentCopy.path))
        XCTAssertNil(try store.recording(id: oldId)?.normalizedAudioPath)
    }

    // MARK: - D5-07 · Supprimer un dossier

    func testDeletingAFolderKeepsItsSubfoldersAndMovesItsRecordingsUp() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let clients = try store.createFolder(name: "Clients")
        let parent = try store.createFolder(name: "2026", parentId: clients.id)
        let child = try store.createFolder(name: "Client A", parentId: parent.id)
        let direct = try store.insert(Recording(sourcePath: "/tmp/1.wav", title: "Direct"))
        let nested = try store.insert(Recording(sourcePath: "/tmp/2.wav", title: "Rangé"))
        try store.move(recordingIds: [direct.id!], toFolder: parent.id)
        try store.move(recordingIds: [nested.id!], toFolder: child.id)

        try store.deleteFolder(id: try XCTUnwrap(parent.id))

        let folders = try store.allFolders()
        let survivor = try XCTUnwrap(folders.first { $0.id == child.id }, "le sous-dossier doit survivre")
        XCTAssertEqual(survivor.parentId, clients.id, "il remonte d'un cran, à la place de son parent")
        XCTAssertEqual(try store.recording(id: nested.id!)?.folderId, child.id)
        XCTAssertEqual(
            try store.recording(id: direct.id!)?.folderId, clients.id,
            "un enregistrement du dossier supprimé rejoint le dossier parent, pas la racine")
    }

    // MARK: - D5-20 · Nettoyage des orphelins

    func testOrphanCleanupKeepsTheRecordingsOfAVanishedFolder() throws {
        let database = try AppDatabase.inMemory()
        let store = LibraryStore(database: database)
        let recording = try store.insert(Recording(sourcePath: "/tmp/o.wav", title: "Orphelin"))
        let id = try XCTUnwrap(recording.id)
        try store.replaceTranscript(
            recordingId: id,
            speakers: [Speaker(recordingId: id, engineLabel: "S1", displayName: "A")],
            segments: [(Segment(recordingId: id, start: 0, end: 1, text: "bonjour"), [])],
            labelForSegment: [0: "S1"])
        try database.writer.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA foreign_keys = OFF")
            try db.execute(sql: "INSERT INTO folder (id, name, parentId, createdAt) VALUES (50, 'Perdu', 40, '2026-01-01')")
            try db.execute(sql: "UPDATE recording SET folderId = 50 WHERE id = ?", arguments: [id])
            try db.execute(sql: "UPDATE segment SET speakerId = 777")
            try db.execute(sql: "PRAGMA foreign_keys = ON")
        }

        try database.writer.writeWithoutTransaction { db in _ = try AppDatabase.purgeOrphans(db) }

        let row = try XCTUnwrap(
            try store.recording(id: id), "un enregistrement ne disparaît pas parce que son dossier a disparu")
        XCTAssertNil(row.folderId)
        let segments = try XCTUnwrap(store.loadDocument(recordingId: id)?.segments)
        XCTAssertEqual(segments.map(\.text), ["bonjour"], "un segment garde son texte, seul le lien tombe")
        XCTAssertNil(segments.first?.speakerId)
    }

    // MARK: - D5-17 · Suppression définitive

    func testDeletedTranscriptLeavesNoReadableWordInTheDatabaseFiles() throws {
        let workspace = try makeWorkspace()
        let database = try AppDatabase.open(at: workspace.databaseURL)
        let store = LibraryStore(database: database)
        let secret = "qqxzjwvkpmtr"
        let recording = try store.insert(Recording(sourcePath: "/tmp/s.wav", title: "Secret"))
        let id = try XCTUnwrap(recording.id)
        try store.replaceTranscript(
            recordingId: id, speakers: [],
            segments: [
                (
                    Segment(recordingId: id, start: 0, end: 1, text: "le code est \(secret)"),
                    [Word(segmentId: 0, start: 0, end: 1, text: secret)]
                )
            ],
            labelForSegment: [:])
        try store.updateNotes(recordingId: id, notes: "rappeler \(secret)")

        try store.deleteRecording(id: id, workspace: workspace)

        XCTAssertTrue(try store.search(secret).isEmpty)
        let needle = Data(secret.suffix(8).utf8)
        for suffix in ["", "-wal"] {
            let url = URL(fileURLWithPath: workspace.databaseURL.path + suffix)
            guard let bytes = try? Data(contentsOf: url) else { continue }
            XCTAssertNil(
                bytes.range(of: needle),
                "un mot supprimé ne doit plus se lire dans \(url.lastPathComponent)")
        }
    }

    /// La réorganisation des index réécrit l'index entier : sur un disque presque plein, elle
    /// échoue. La suppression, elle, est faite, et ses fichiers doivent partir avec elle : sinon
    /// l'audio, les instantanés et l'original capté restaient sur le disque sans plus aucune
    /// ligne pour les désigner.
    func testDeletionRemovesTheFilesEvenWhenTheIndexCannotBeCompacted() throws {
        let workspace = try makeWorkspace()
        var configuration = Configuration()
        configuration.prepareDatabase { db in try AppDatabase.prepare(db) }
        let queue = try DatabaseQueue(path: workspace.databaseURL.path, configuration: configuration)
        let store = LibraryStore(
            database: try AppDatabase(writer: queue, fileURL: workspace.databaseURL))

        // Un index assez gros pour que sa réécriture demande bien plus de place que la marge
        // laissée plus bas. Il est compacté d'avance, pour que la suppression n'ait aucune
        // fusion à faire, puis la base est vidée de ses pages libres, que la réécriture
        // réutiliserait sinon au lieu de grandir.
        let archive = try store.insert(Recording(sourcePath: "/tmp/archive.wav", title: "Archive"))
        let archiveId = try XCTUnwrap(archive.id)
        try store.replaceTranscript(
            recordingId: archiveId, speakers: [],
            segments: (0..<4000).map { index in
                (
                    Segment(
                        recordingId: archiveId, start: Double(index), end: Double(index) + 1,
                        text: "passage\(index) terme\(index * 7) mot\(index * 13)"),
                    [Word]()
                )
            },
            labelForSegment: [:])
        let capture = workspace.recordingsDirectory.appendingPathComponent("prise.m4a")
        try Data("capture".utf8).write(to: capture)
        let (id, workingCopy) = try insertWithWorkingCopy(store, workspace: workspace, source: capture)
        try store.replaceTranscript(
            recordingId: id, speakers: [],
            segments: [(Segment(recordingId: id, start: 0, end: 1, text: "à effacer"), [Word]())],
            labelForSegment: [:])
        try queue.writeWithoutTransaction { db in
            try db.execute(sql: "INSERT INTO segment_ft(segment_ft) VALUES('optimize')")
            try db.execute(sql: "INSERT INTO recording_ft(recording_ft) VALUES('optimize')")
            try db.execute(sql: "VACUUM")
            // Disque presque plein : la base ne peut plus grandir que de quelques pages.
            let pages = try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0
            try db.execute(sql: "PRAGMA max_page_count = \(pages + 8)")
        }

        XCTAssertNoThrow(try store.deleteRecordings(ids: [id], workspace: workspace))

        XCTAssertNil(try store.recording(id: id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: workingCopy.path))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: workspace.directory(forRecording: id).path))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: capture.path),
            "l'original capté n'a plus aucune ligne qui le désigne")
        XCTAssertEqual(try store.search("passage3999").count, 1, "le reste de l'index répond toujours")
    }

    // MARK: - D4-26, D11-16 · Chapitres

    private func insertTimeline(
        _ store: LibraryStore, duration: Double, segments: [(start: Double, end: Double, text: String)]
    ) throws -> Int64 {
        let recording = try store.insert(
            Recording(sourcePath: "/tmp/chapitres.wav", title: "Chapitres", duration: duration))
        let id = try XCTUnwrap(recording.id)
        try store.replaceTranscript(
            recordingId: id, speakers: [],
            segments: segments.map {
                (Segment(recordingId: id, start: $0.start, end: $0.end, text: $0.text), [Word]())
            },
            labelForSegment: [:])
        return id
    }

    /// Sous 7 min 30, rien n'était créé et rien n'était dit : le menu paraissait en panne.
    func testAFiveMinuteMeetingGetsTwoChapters() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let id = try insertTimeline(
            store, duration: 300,
            segments: (0..<10).map { (Double($0) * 30, Double($0) * 30 + 27, "Point \($0)") })

        let chapters = try store.generateChapters(recordingId: id)

        XCTAssertEqual(chapters.count, 2)
        XCTAssertEqual(chapters.first?.start, 0)
    }

    func testAVeryShortRecordingIsRefusedWithAReason() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let id = try insertTimeline(
            store, duration: 60,
            segments: [(0, 25, "Bonjour"), (30, 58, "Au revoir")])

        XCTAssertThrowsError(try store.generateChapters(recordingId: id)) { error in
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }

    /// Des silences équivalents ne doivent pas placer la coupe sur le premier venu : elle
    /// doit tomber près du milieu, là où la durée cible la place.
    func testChapterCutsStayNearTheirTargetWhenSilencesAreEqual() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let id = try insertTimeline(
            store, duration: 480,
            segments: (0..<16).map { (Double($0) * 30, Double($0) * 30 + 25, "Passage \($0)") })

        let chapters = try store.generateChapters(recordingId: id)

        XCTAssertEqual(chapters.count, 2)
        let cut = try XCTUnwrap(chapters.last?.start)
        XCTAssertGreaterThanOrEqual(cut, 480 * 0.4)
        XCTAssertLessThanOrEqual(cut, 480 * 0.6)
    }

    // MARK: - D4-13 · L'original d'une capture ne part que sur demande explicite

    func testDiscardingAudioCanIncludeTheOriginalWhenAskedExplicitly() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let workspace = try makeWorkspace()
        let capture = workspace.recordingsDirectory.appendingPathComponent("micro.m4a")
        try Data("capture".utf8).write(to: capture)
        let (id, workingCopy) = try insertWithWorkingCopy(store, workspace: workspace, source: capture)
        XCTAssertTrue(workspace.ownsCapture(at: capture.path))
        XCTAssertFalse(workspace.ownsCapture(at: scratch.appendingPathComponent("x.wav").path))

        try store.discardAudio(recordingId: id, workspace: workspace, includingCapturedOriginal: true)

        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: workingCopy.path))
        XCTAssertNotNil(try store.recording(id: id), "la transcription reste")
    }

    func testRetentionReportsWhatItRemoved() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let workspace = try makeWorkspace()
        let source = scratch.appendingPathComponent("vieux.wav")
        try Data("source".utf8).write(to: source)
        let (id, _) = try insertWithWorkingCopy(
            store, workspace: workspace, source: source,
            importedAt: Date().addingTimeInterval(-10 * 86_400))

        XCTAssertTrue(try store.applyAudioRetention(days: 30, workspace: workspace).recordingIds.isEmpty)
        let report = try store.applyAudioRetention(days: 7, workspace: workspace)

        XCTAssertEqual(report.recordingIds, [id])
        XCTAssertGreaterThanOrEqual(report.freedBytes, 4096)
        XCTAssertTrue(
            try store.applyAudioRetention(days: 7, workspace: workspace).recordingIds.isEmpty,
            "un second passage ne trouve plus rien : la rétention peut tourner chaque jour")
    }

    /// Qui ne veut garder aucun entretien au-delà de la durée choisie peut y inclure, sur choix
    /// explicite, les enregistrements faits avec l'application. Une capture dont la copie de
    /// travail est déjà partie en fait partie : c'est son original qui reste sur le disque.
    func testRetentionCanIncludeCapturedOriginalsWhenAskedExplicitly() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let workspace = try makeWorkspace()
        let old = Date().addingTimeInterval(-40 * 86_400)
        let capture = workspace.recordingsDirectory.appendingPathComponent("entretien.m4a")
        try Data("capture".utf8).write(to: capture)
        let (captureId, workingCopy) = try insertWithWorkingCopy(
            store, workspace: workspace, source: capture, importedAt: old)
        let bare = workspace.recordingsDirectory.appendingPathComponent("sans-copie.m4a")
        try Data("capture".utf8).write(to: bare)
        let bareId = try XCTUnwrap(
            store.insert(
                Recording(sourcePath: bare.path, title: "Sans copie", importedAt: old, status: .done)
            ).id)
        let imported = scratch.appendingPathComponent("importé.wav")
        try Data("fichier de l'utilisateur".utf8).write(to: imported)
        let (importedId, _) = try insertWithWorkingCopy(
            store, workspace: workspace, source: imported, importedAt: old)

        let report = try store.applyAudioRetention(
            days: 30, workspace: workspace, includingCapturedOriginals: true)

        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: workingCopy.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bare.path))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: imported.path),
            "un fichier importé appartient à l'utilisateur, il n'est jamais touché")
        XCTAssertEqual(Set(report.recordingIds), [captureId, bareId, importedId])
        XCTAssertNotNil(try store.recording(id: bareId), "la transcription reste")
        XCTAssertTrue(
            try store.applyAudioRetention(
                days: 30, workspace: workspace, includingCapturedOriginals: true
            ).recordingIds.isEmpty)
    }

    // MARK: - D5-07 · Ce qu'une suppression de dossier touche, et son annulation

    func testFolderDeletionImpactCountsSubfoldersAndRecordings() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let parent = try store.createFolder(name: "Clients")
        let child = try store.createFolder(name: "A", parentId: parent.id)
        let grandChild = try store.createFolder(name: "2026", parentId: child.id)
        let direct = try store.insert(Recording(sourcePath: "/tmp/1.wav", title: "1"))
        let nested = try store.insert(Recording(sourcePath: "/tmp/2.wav", title: "2"))
        try store.move(recordingIds: [direct.id!], toFolder: parent.id)
        try store.move(recordingIds: [nested.id!], toFolder: grandChild.id)

        let impact = try store.folderDeletionImpact(id: try XCTUnwrap(parent.id))

        XCTAssertEqual(impact.subfolderCount, 2)
        XCTAssertEqual(impact.recordingCount, 1)
        XCTAssertEqual(impact.nestedRecordingCount, 1)
    }

    func testDeletingAFolderWithItsSubfoldersCanBeUndone() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let parent = try store.createFolder(name: "Clients")
        let child = try store.createFolder(name: "A", parentId: parent.id)
        let nested = try store.insert(Recording(sourcePath: "/tmp/2.wav", title: "2"))
        try store.move(recordingIds: [nested.id!], toFolder: child.id)

        let deletion = try store.deleteFolder(id: try XCTUnwrap(parent.id), mode: .deleteSubfolders)
        XCTAssertTrue(try store.allFolders().isEmpty)
        XCTAssertNil(try store.recording(id: nested.id!)?.folderId, "l'enregistrement rejoint la racine, parent du dossier")

        try store.restoreFolders(deletion)

        let folders = try store.allFolders()
        XCTAssertEqual(Set(folders.compactMap(\.id)), [parent.id!, child.id!])
        XCTAssertEqual(folders.first { $0.id == child.id }?.parentId, parent.id)
        XCTAssertEqual(try store.recording(id: nested.id!)?.folderId, child.id)
    }

    func testFlattenedFolderTreeListsSubfoldersWithTheirPath() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let parent = try store.createFolder(name: "Clients")
        _ = try store.createFolder(name: "Client A", parentId: parent.id)
        _ = try store.createFolder(name: "Archives")

        let entries = FolderNode.flattened(try store.folderTree())

        XCTAssertEqual(entries.map(\.path), [["Archives"], ["Clients"], ["Clients", "Client A"]])
        XCTAssertEqual(entries.map(\.depth), [0, 0, 1])
    }

    // MARK: - D5-06 · Retirer une étiquette d'un seul fichier

    func testRemovingATagFromOneRecordingLeavesTheOthersTagged() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let first = try XCTUnwrap(try store.insert(Recording(sourcePath: "/tmp/1.wav", title: "1")).id)
        let second = try XCTUnwrap(try store.insert(Recording(sourcePath: "/tmp/2.wav", title: "2")).id)
        let tag = try XCTUnwrap(try store.createTag(name: "Client").id)
        let other = try XCTUnwrap(try store.createTag(name: "Urgent").id)
        try store.addTag(tag, to: [first, second])
        try store.addTag(other, to: [first])
        XCTAssertEqual(try store.tagMembership(of: [first, second]), [tag: .on, other: .mixed])

        try store.removeTag(tag, from: [first])

        XCTAssertEqual(try store.tags(of: first).map(\.name), ["Urgent"])
        XCTAssertEqual(try store.tags(of: second).map(\.name), ["Client"])
        XCTAssertEqual(try store.tagMembership(of: [first]), [tag: .off, other: .on])
    }

    // MARK: - D5-01 · « Transcrire » sur un lot épargne les fichiers terminés

    func testATranscriptionBatchSetsAsideFinishedRecordings() {
        var done = Recording(sourcePath: "/tmp/1.wav", title: "fait", status: .done)
        done.id = 1
        var pending = Recording(sourcePath: "/tmp/2.wav", title: "nouveau")
        pending.id = 2
        var failed = Recording(sourcePath: "/tmp/3.wav", title: "échec", status: .failed)
        failed.id = 3
        var running = Recording(sourcePath: "/tmp/4.wav", title: "en cours", status: .processing)
        running.id = 4

        let batch = RecordingSelection.transcriptionBatch(
            for: [4, 1, 3, 2], in: [done, pending, failed, running])

        XCTAssertEqual(batch.toTranscribe, [3, 2])
        XCTAssertEqual(batch.alreadyTranscribed, [1])
        XCTAssertEqual(batch.inProgress, [4])
    }

    /// Un fichier traité sans parole trouvée compte comme terminé : un lot ne le refait pas.
    func testATranscriptionBatchSetsAsideRecordingsWithoutSpeech() {
        var silent = Recording(sourcePath: "/tmp/5.wav", title: "silence", status: .noSpeech)
        silent.id = 5
        let batch = RecordingSelection.transcriptionBatch(for: [5], in: [silent])
        XCTAssertEqual(batch.toTranscribe, [])
        XCTAssertEqual(batch.alreadyTranscribed, [5])
    }

    // MARK: - G2-05 · Observation du document

    /// La région observée est constante : un document ouvert avant la fin de son traitement
    /// doit voir arriver ses segments.
    func testAnObservedDocumentReceivesItsFirstTranscript() async throws {
        let workspace = try makeWorkspace()
        let store = LibraryStore(database: try AppDatabase.open(at: workspace.databaseURL))
        let recording = try store.insert(Recording(sourcePath: "/tmp/o.wav", title: "Observé"))
        let id = try XCTUnwrap(recording.id)

        var iterator = store.observeDocument(recordingId: id).makeAsyncIterator()
        let first = try await iterator.next()
        XCTAssertEqual(first??.segments.count, 0)

        try store.replaceTranscript(
            recordingId: id, speakers: [],
            segments: [
                (
                    Segment(recordingId: id, start: 0, end: 1, text: "arrivé"),
                    [Word(segmentId: 0, start: 0, end: 1, text: "arrivé")]
                )
            ],
            labelForSegment: [:])

        var delivered: TranscriptDocument?
        while let value = try await iterator.next() {
            if let value, !value.segments.isEmpty {
                delivered = value
                break
            }
        }
        XCTAssertEqual(delivered?.segments.map(\.text), ["arrivé"])
        XCTAssertEqual(delivered?.words.values.first?.map(\.text), ["arrivé"])
    }

    // MARK: - D5-15 · Une bibliothèque qui ne s'ouvre pas dit pourquoi

    func testALibraryOnAMissingDiskNamesTheDisk() {
        let volume = "TranscriberAbsent-\(UUID().uuidString.prefix(6))"
        let url = URL(fileURLWithPath: "/Volumes/\(volume)/Transcriber/library.sqlite")

        XCTAssertThrowsError(try AppDatabase.open(at: url)) { error in
            guard case DatabaseOpeningError.volumeUnavailable(let name, _) = error else {
                return XCTFail("erreur inattendue : \(error)")
            }
            XCTAssertEqual(name, volume)
            XCTAssertTrue(error.localizedDescription.contains(volume))
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: "/Volumes/\(volume)"),
            "rien ne doit être créé sous /Volumes à la place du disque absent")
    }

    /// L'application et la ligne de commande préparent l'espace de travail avant d'ouvrir la
    /// base : c'est là que le disque absent doit être reconnu. Sinon la création des dossiers
    /// échouait la première, sur un refus d'autorisation qui accusait les droits du dossier
    /// « Volumes ».
    func testPreparingAWorkspaceOnAMissingDiskNamesTheDisk() {
        let volume = "TranscriberAbsent-\(UUID().uuidString.prefix(6))"
        let workspace = Workspace(
            root: URL(fileURLWithPath: "/Volumes/\(volume)/Transcriber", isDirectory: true))

        XCTAssertThrowsError(try workspace.prepare()) { error in
            guard case DatabaseOpeningError.volumeUnavailable(let name, _) = error else {
                return XCTFail("erreur inattendue : \(error)")
            }
            XCTAssertEqual(name, volume)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: "/Volumes/\(volume)"))
    }

    func testADamagedLibraryIsReportedAsDamaged() throws {
        let workspace = try makeWorkspace()
        try Data(repeating: 0x42, count: 8192).write(to: workspace.databaseURL)

        XCTAssertThrowsError(try AppDatabase.open(at: workspace.databaseURL)) { error in
            guard case DatabaseOpeningError.corrupted = error else {
                return XCTFail("erreur inattendue : \(error)")
            }
            XCTAssertNotNil((error as? LocalizedError)?.recoverySuggestion)
        }
    }

    func testAFailedUpgradeIsReportedAsSuch() throws {
        let workspace = try makeWorkspace()
        // Une table qui porte déjà le nom que la mise à niveau veut créer la fait échouer.
        try DatabaseQueue(path: workspace.databaseURL.path).write { db in
            try db.execute(sql: "CREATE TABLE manualEdit (x TEXT)")
        }

        XCTAssertThrowsError(try AppDatabase.open(at: workspace.databaseURL)) { error in
            guard case DatabaseOpeningError.migrationFailed = error else {
                return XCTFail("erreur inattendue : \(error)")
            }
        }
    }

    func testALocationWithoutWriteAccessIsReportedAsSuch() throws {
        let locked = scratch.appendingPathComponent("verrouillé", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        }

        XCTAssertThrowsError(
            try AppDatabase.open(at: locked.appendingPathComponent("lib/library.sqlite"))
        ) { error in
            guard case DatabaseOpeningError.permissionDenied = error else {
                return XCTFail("erreur inattendue : \(error)")
            }
        }
    }

    func testAChapterTitleEndsOnAWholeWord() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let long =
            "Présentation détaillée des orientations budgétaires pluriannuelles concernant la rénovation"
        let id = try insertTimeline(
            store, duration: 600,
            segments: [(0, 200, long), (300, 500, "Questions diverses")])

        let chapters = try store.generateChapters(recordingId: id)

        let title = try XCTUnwrap(chapters.first?.text)
        XCTAssertLessThan(title.count, long.count)
        let body = title.hasSuffix("…") ? String(title.dropLast()) : title
        XCTAssertTrue(
            long.hasPrefix(body) && long.dropFirst(body.count).first == " ",
            "« \(title) » coupe un mot en deux")
    }
}

/// Fils de discussion tenus sur un enregistrement : ce qui doit survivre à la fermeture.
///
/// Une question posée dans l'ancien panneau vivait dans l'état d'une vue, et disparaissait au
/// premier changement de sélection. Ces cas portent sur ce que la base garde, et sur l'ordre
/// dans lequel elle le rend.
final class ConversationRegressionTests: XCTestCase {

    private func makeRecording(_ store: LibraryStore) throws -> Int64 {
        let inserted = try store.insert(
            Recording(sourcePath: "/tmp/reunion.wav", title: "Réunion", duration: 42))
        return try XCTUnwrap(inserted.id)
    }

    func testAConversationKeepsItsTurnsInOrder() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recordingId = try makeRecording(store)
        let conversation = try store.createConversation(recordingId: recordingId)
        let id = try XCTUnwrap(conversation.id)

        try store.appendMessage(conversationId: id, role: .user, text: "De quoi parlent-ils ?")
        try store.appendMessage(conversationId: id, role: .assistant, text: "Du budget.")
        try store.appendMessage(conversationId: id, role: .user, text: "Et lui ?")

        let messages = try store.messages(conversationId: id)
        XCTAssertEqual(messages.map(\.role), [.user, .assistant, .user])
        XCTAssertEqual(messages.last?.text, "Et lui ?")
    }

    /// Le fil qu'on vient d'utiliser doit remonter en tête, sinon la liste fige l'ordre de
    /// création et le fil courant passe sous ceux qu'on a délaissés.
    func testTheMostRecentlyUsedConversationComesFirst() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recordingId = try makeRecording(store)
        let first = try XCTUnwrap(try store.createConversation(recordingId: recordingId).id)
        let second = try XCTUnwrap(try store.createConversation(recordingId: recordingId).id)

        try store.appendMessage(conversationId: first, role: .user, text: "Une question tardive")

        XCTAssertEqual(try store.conversations(recordingId: recordingId).map(\.id), [first, second])
    }

    /// Le fil se nomme tout seul, à sa première question : demander un titre avant l'échange
    /// serait demander de nommer une conversation qui n'a pas eu lieu.
    func testAConversationTakesItsNameFromTheFirstQuestion() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recordingId = try makeRecording(store)
        let id = try XCTUnwrap(try store.createConversation(recordingId: recordingId).id)

        try store.appendMessage(
            conversationId: id, role: .user, text: "Que disent-ils du budget de la seconde année ?")
        try store.appendMessage(conversationId: id, role: .user, text: "Et de la troisième ?")

        let title = try XCTUnwrap(try store.conversation(id: id)?.title)
        XCTAssertTrue(title.hasPrefix("Que disent-ils du budget"))
        XCTAssertFalse(
            title.contains("troisième"), "le titre est celui de la première question, pas la dernière")
    }

    func testATitleIsCutOnAWordAndNeverInsideOne() {
        let title = Conversation.title(
            from: "Que disent-ils du budget de la seconde année et des recrutements prévus ?")
        XCTAssertTrue(title.hasSuffix("…"))
        XCTAssertLessThanOrEqual(title.count, 49)
        XCTAssertFalse(
            title.replacingOccurrences(of: "…", with: "").hasSuffix(" "),
            "une coupure propre ne laisse pas d'espace avant les points de suspension")
        XCTAssertEqual(Conversation.title(from: "Courte question ?"), "Courte question ?")
    }

    /// Supprimer un enregistrement emporte ses fils : une bibliothèque nettoyée ne garde pas
    /// des conversations rattachées à un fichier disparu.
    func testDeletingARecordingTakesItsConversationsAway() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recordingId = try makeRecording(store)
        let id = try XCTUnwrap(try store.createConversation(recordingId: recordingId).id)
        try store.appendMessage(conversationId: id, role: .user, text: "Une question")

        let workspace = Workspace(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("transcriber-tests-\(UUID().uuidString)", isDirectory: true))
        try store.deleteRecording(id: recordingId, workspace: workspace)

        XCTAssertTrue(try store.conversations(recordingId: recordingId).isEmpty)
        XCTAssertTrue(try store.messages(conversationId: id).isEmpty)
    }

    func testDeletingAConversationTakesItsMessagesAway() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recordingId = try makeRecording(store)
        let id = try XCTUnwrap(try store.createConversation(recordingId: recordingId).id)
        try store.appendMessage(conversationId: id, role: .user, text: "Une question")

        try store.deleteConversation(id: id)

        XCTAssertTrue(try store.messages(conversationId: id).isEmpty)
        XCTAssertNil(try store.conversation(id: id))
    }
}

// MARK: - Ordre des noms dans la bibliothèque

extension LibraryRegressionTests {

    /// Noms rangés comme le Finder les range.
    private var finderOrder: [String] {
        ["atelier", "Dossier 9", "Dossier 10", "Équipe produit", "Rue commune"]
    }

    /// Les noms étaient triés par octets : « Équipe produit » passait après « Rue commune »,
    /// « atelier » après tous les noms à majuscule, et « Dossier 10 » avant « Dossier 9 ».
    func testFoldersAreSortedLikeTheFinder() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let parent = try store.createFolder(name: "Archives")
        for name in finderOrder.reversed() {
            _ = try store.createFolder(name: name)
            _ = try store.createFolder(name: name, parentId: parent.id)
        }

        XCTAssertEqual(
            try store.allFolders().filter { $0.parentId == nil }.map(\.name),
            ["Archives"] + finderOrder)
        let tree = try store.folderTree()
        XCTAssertEqual(tree.map(\.folder.name), ["Archives"] + finderOrder)
        XCTAssertEqual(tree.first?.children.map(\.folder.name), finderOrder)
    }

    func testTagsAreSortedLikeTheFinder() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recording = try store.insert(Recording(sourcePath: "/tmp/ordre.wav", title: "Ordre"))
        let recordingId = try XCTUnwrap(recording.id)
        for name in finderOrder.reversed() {
            let tag = try store.createTag(name: name)
            try store.addTag(try XCTUnwrap(tag.id), to: [recordingId])
        }

        XCTAssertEqual(try store.allTags().map(\.name), finderOrder)
        XCTAssertEqual(try store.tagUsage().map(\.tag.name), finderOrder)
        XCTAssertEqual(try store.tags(of: recordingId).map(\.name), finderOrder)
    }

    func testPeopleAreSortedLikeTheFinder() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let library = VoiceLibrary(store: store)
        for name in finderOrder.reversed() { _ = try library.createPerson(name: name) }

        XCTAssertEqual(try library.allPeople().map(\.person.name), finderOrder)
    }
}
