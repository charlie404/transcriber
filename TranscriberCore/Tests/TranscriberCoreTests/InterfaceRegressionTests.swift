import AVFoundation
import Foundation
import XCTest

@testable import TranscriberCore

/// Non-régression des décisions que prend le volet de détail : place de l'inspecteur,
/// sélection des passages, reprise d'une question restée sans réponse, résumé des
/// corrections avant un retraitement, traduction et compte rendu gardés. Une vue SwiftUI ne
/// se teste pas ; ces règles, si.
final class InterfaceRegressionTests: XCTestCase {

    // MARK: - Place de l'inspecteur

    func testInspectorDocksBesideTheTextWhenBothFit() {
        let placement = InspectorLayout.placement(
            availableWidth: 900, request: .init(wantsInspector: true), preferredWidth: 300)
        XCTAssertEqual(placement, .docked(width: 300))
    }

    /// Le volet rogné à la taille d'ouverture venait de là : l'inspecteur gardait sa place et
    /// le contenu débordait des deux côtés au lieu de le replier.
    func testInspectorFoldsByItselfWhenTheTextWouldBeSqueezed() {
        let available = InspectorLayout.textMinimumWidth + InspectorLayout.minimumWidth - 1
        let placement = InspectorLayout.placement(
            availableWidth: available, request: .init(wantsInspector: true), preferredWidth: 300)
        XCTAssertEqual(placement, .hidden)
    }

    func testInspectorTakesOnlyTheRoomTheTextLeaves() {
        let available = InspectorLayout.textMinimumWidth + 260 + InspectorLayout.dividerWidth
        let placement = InspectorLayout.placement(
            availableWidth: available, request: .init(wantsInspector: true), preferredWidth: 380)
        XCTAssertEqual(placement, .docked(width: 260))
    }

    /// Cliquer le bouton de l'inspecteur dans une fenêtre étroite ne doit pas rester sans effet.
    func testShowingTheInspectorWithoutRoomFloatsItOverTheText() {
        let narrow = InspectorLayout.textMinimumWidth + 100
        let folded = InspectorLayout.Request(wantsInspector: true)
        XCTAssertEqual(
            InspectorLayout.placement(availableWidth: narrow, request: folded, preferredWidth: 300),
            .hidden)

        let shown = InspectorLayout.toggled(folded, availableWidth: narrow, preferredWidth: 300)
        guard
            case .floating(let width) = InspectorLayout.placement(
                availableWidth: narrow, request: shown, preferredWidth: 300)
        else { return XCTFail("l'inspecteur devait passer par-dessus le texte") }
        XCTAssertLessThanOrEqual(width, narrow)

        let hiddenAgain = InspectorLayout.toggled(shown, availableWidth: narrow, preferredWidth: 300)
        XCTAssertEqual(
            InspectorLayout.placement(availableWidth: narrow, request: hiddenAgain, preferredWidth: 300),
            .hidden)
    }

    func testHidingTheInspectorFromItsButtonKeepsItHiddenWhenTheWindowGrows() {
        let docked = InspectorLayout.Request(wantsInspector: true)
        let hidden = InspectorLayout.toggled(docked, availableWidth: 900, preferredWidth: 300)
        XCTAssertEqual(
            InspectorLayout.placement(availableWidth: 1600, request: hidden, preferredWidth: 300),
            .hidden)
        let back = InspectorLayout.toggled(hidden, availableWidth: 1600, preferredWidth: 300)
        XCTAssertEqual(
            InspectorLayout.placement(availableWidth: 1600, request: back, preferredWidth: 300),
            .docked(width: 300))
    }

    /// Une fenêtre élargie après un affichage flottant range l'inspecteur à côté du texte.
    func testAFloatingInspectorDocksOnceTheWindowIsWideEnough() {
        let narrow = InspectorLayout.textMinimumWidth + 100
        let floating = InspectorLayout.toggled(
            .init(wantsInspector: true), availableWidth: narrow, preferredWidth: 300)
        XCTAssertEqual(
            InspectorLayout.placement(availableWidth: 1200, request: floating, preferredWidth: 300),
            .docked(width: 300))
    }

    // MARK: - Sélection des passages

    func testShiftClickSelectsEveryPassageBetweenTheAnchorAndTheClick() {
        let selection = SegmentSelection.extended(
            [7], anchor: 2, through: 5, order: [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(selection, [7, 2, 3, 4, 5])
    }

    func testShiftClickWorksUpwardAsWellAsDownward() {
        let selection = SegmentSelection.extended([], anchor: 5, through: 2, order: [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(selection, [2, 3, 4, 5])
    }

    func testShiftClickWithoutAnchorSelectsOnlyTheClickedPassage() {
        XCTAssertEqual(
            SegmentSelection.extended([], anchor: nil, through: 3, order: [1, 2, 3]), [3])
        XCTAssertEqual(
            SegmentSelection.extended([], anchor: 99, through: 3, order: [1, 2, 3]), [3],
            "un repère disparu, après une fusion de segments, ne vaut plus")
    }

    func testCommandClickTogglesOnePassage() {
        XCTAssertEqual(SegmentSelection.toggled([1, 2], 2), [1])
        XCTAssertEqual(SegmentSelection.toggled([1], 2), [1, 2])
    }

    // MARK: - Question restée sans réponse

    func testAQuestionWithoutAnswerIsOfferedAgain() {
        let messages = [
            ChatMessage(id: 1, conversationId: 1, role: .user, text: "Qui parle ?"),
            ChatMessage(id: 2, conversationId: 1, role: .assistant, text: "Marie."),
            ChatMessage(id: 3, conversationId: 1, role: .user, text: "Et ensuite ?"),
        ]
        XCTAssertEqual(ConversationRules.unansweredQuestion(in: messages)?.id, 3)
        XCTAssertEqual(
            ConversationRules.history(before: messages[2], in: messages).map(\.id), [1, 2],
            "la question reposée ne doit pas figurer deux fois dans l'historique rappelé")
    }

    func testAnAnsweredThreadHasNothingToRetry() {
        let messages = [
            ChatMessage(id: 1, conversationId: 1, role: .user, text: "Qui parle ?"),
            ChatMessage(id: 2, conversationId: 1, role: .assistant, text: "Marie."),
        ]
        XCTAssertNil(ConversationRules.unansweredQuestion(in: messages))
        XCTAssertNil(ConversationRules.unansweredQuestion(in: []))
    }

    // MARK: - Corrections avant un retraitement

    func testCorrectionSummaryListsOnlyWhatWasDoneInAFixedOrder() {
        let summary = ManualEdit.summary(of: [.review: 4, .text: 2, .speakerMerge: 0, .speakerName: 1])
        XCTAssertEqual(summary.map(\.kind), [.text, .speakerName, .review])
        XCTAssertEqual(summary.map(\.count), [2, 1, 4])
    }

    /// Le chemin réaliste : un retraitement qui échoue (téléchargement de modèle raté, par
    /// exemple) laisse la transcription corrigée en place avec le statut « échec ». Le nouvel
    /// essai doit encore demander confirmation et s'appeler « Retraiter » : la confirmation
    /// dépendait du statut, et le clic suivant remplaçait les corrections sans prévenir.
    func testAFailedReprocessStillAsksBeforeReplacingTheCorrections() async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("failed-reprocess-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let workspace = Workspace(root: scratch.appendingPathComponent("workspace"))
        try workspace.prepare()
        let store = LibraryStore(database: try AppDatabase.open(at: workspace.databaseURL))
        let audio = scratch.appendingPathComponent("audio-16k.wav")
        try writeTone(seconds: 6, to: audio)
        let inserted = try store.insert(
            Recording(
                sourcePath: audio.path, title: "entretien", duration: 6,
                normalizedAudioPath: audio.path))
        let id = try XCTUnwrap(inserted.id)
        var options = ProcessingOptions.default
        options.languageRepair = LanguageRepair.Options(isEnabled: false)
        try await TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: ScriptedVoiceTranscriptionEngine(),
            diarizationEngine: ScriptedVoiceDiarizationEngine(embedding: [1, 0])
        ).process(recordingId: id, options: options) { _ in }

        let document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let ops = SpeakerOperations(store: store)
        try ops.rename(speakerId: try XCTUnwrap(document.speakers.first?.id), to: "Inès")
        try ops.updateText(segmentId: try XCTUnwrap(document.segments.first?.id), text: "Bonjour Inès")

        let failing = TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: ScriptedTranscriptionEngine(failure: URLError(.notConnectedToInternet)),
            diarizationEngine: ScriptedVoiceDiarizationEngine(embedding: [1, 0]))
        do {
            try await failing.process(recordingId: id, options: options) { _ in }
            XCTFail("le second traitement devait échouer")
        } catch {}

        let after = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(after.recording.status, .failed)
        XCTAssertEqual(after.segments.first?.text, "Bonjour Inès", "l'échec ne remplace rien")
        XCTAssertTrue(
            ReprocessRules.replacesTranscript(
                status: after.recording.status, hasSegments: !after.segments.isEmpty))
        XCTAssertEqual(
            try ReprocessRules.editsToConfirm(recordingId: id, in: store).map(\.kind),
            [.text, .speakerName])
    }

    /// Annulé, en échec, remis en attente par la reprise après coupure ou terminé : seul le
    /// registre des corrections décide de la confirmation.
    func testCorrectionsAskForConfirmationWhateverTheStatus() throws {
        let (workspace, id) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let store = LibraryStore(database: try AppDatabase.open(at: workspace.databaseURL))
        try store.replaceTranscript(
            recordingId: id,
            speakers: [
                Speaker(
                    recordingId: id, engineLabel: "S1", displayName: "Locuteur 1", isNamed: true,
                    colorIndex: 0)
            ],
            segments: [(Segment(recordingId: id, start: 0, end: 2, text: "un deux"), [])],
            labelForSegment: [0: "S1"])
        let speakerId = try XCTUnwrap(store.loadDocument(recordingId: id)?.speakers.first?.id)
        try SpeakerOperations(store: store).rename(speakerId: speakerId, to: "Marie")

        for status in [RecordingStatus.failed, .cancelled, .pending, .done] {
            try store.updateProcessingState(recordingId: id, status: status)
            XCTAssertEqual(
                try ReprocessRules.editsToConfirm(recordingId: id, in: store).map(\.kind),
                [.speakerName], "statut \(status)")
            XCTAssertTrue(
                ReprocessRules.replacesTranscript(status: status, hasSegments: true),
                "statut \(status) : le bouton doit dire « Retraiter »")
        }
    }

    func testAFileWithoutTranscriptIsTranscribedRatherThanReprocessed() {
        XCTAssertFalse(ReprocessRules.replacesTranscript(status: .pending, hasSegments: false))
        XCTAssertFalse(ReprocessRules.replacesTranscript(status: .failed, hasSegments: false))
        XCTAssertFalse(ReprocessRules.replacesTranscript(status: nil, hasSegments: false))
        // Terminé sans parole : le geste refait un traitement mené à son terme.
        XCTAssertTrue(ReprocessRules.replacesTranscript(status: .noSpeech, hasSegments: false))
        XCTAssertTrue(ReprocessRules.replacesTranscript(status: .done, hasSegments: false))
    }

    // MARK: - Traduction

    func testATranslationReplacesTheTextOfTheSegmentsItCovers() {
        let recording = Recording(id: 1, sourcePath: "/tmp/a.wav", title: "Réunion", duration: 10)
        let first = Segment(id: 10, recordingId: 1, start: 0, end: 4, text: "Bonjour à tous")
        let second = Segment(id: 11, recordingId: 1, start: 4, end: 8, text: "On commence")
        let document = TranscriptDocument(
            recording: recording, segments: [first, second],
            words: [10: [Word(segmentId: 10, start: 0, end: 1, text: "Bonjour", confidence: 1, orderIndex: 0)]])
        let translation = TranscriptTranslation(
            languageCode: "en", segments: [10: "Hello everyone"], missingSegmentIds: [11])

        let translated = translation.applied(to: document)

        XCTAssertEqual(translated.segments.map(\.text), ["Hello everyone", "On commence"])
        XCTAssertEqual(translated.recording.language, "en")
        XCTAssertTrue(translated.words.isEmpty, "les mots d'origine ne correspondent plus au texte traduit")
        XCTAssertEqual(translated.segments.map(\.start), [0, 4])
    }

    // MARK: - Langue cible d'une traduction

    /// Traduire vers le polonais avec le modèle de macOS ne disait rien, alors que ce modèle
    /// ne revendique pas cette langue : l'avertissement ne portait que sur la langue du fichier.
    func testTranslationTargetsTheMacOSModelDoesNotClaimCarryAWarning() throws {
        let targets = TranscriptTranslation.targets(
            sourceLanguage: "fr", engine: .systemModel, supports: { $0 != "pl" })

        XCTAssertFalse(targets.contains { $0.code == "fr" }, "la langue du fichier n'est pas une cible")
        let polish = try XCTUnwrap(targets.first { $0.code == "pl" })
        XCTAssertFalse(polish.isReliable)
        XCTAssertTrue(
            polish.notice?.contains(LanguageDetector.displayName(for: "pl")) ?? false,
            "l'avertissement nomme la langue cible")
        XCTAssertTrue(try XCTUnwrap(targets.first { $0.code == "en" }).isReliable)
        XCTAssertEqual(Set(targets.map(\.code)).count, targets.count, "aucune langue en double")
    }

    func testAnExternalServiceLeavesEveryTranslationTargetUnflagged() {
        let targets = TranscriptTranslation.targets(
            sourceLanguage: "pt-BR", engine: .externalService, supports: { _ in false })
        XCTAssertTrue(targets.allSatisfy(\.isReliable))
        XCTAssertFalse(targets.contains { $0.code == "pt" }, "pt-BR et pt sont la même langue")
    }

    // MARK: - Compte rendu gardé

    func testMeetingNotesSurviveAReloadOfTheLibrary() throws {
        let (workspace, id) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let digest = LocalIntelligence.MeetingDigest(
            summary: "Synthèse", decisions: ["Lancer le pilote"], actions: [], questions: ["Budget ?"])

        let first = LibraryStore(database: try AppDatabase.open(at: workspace.databaseURL))
        try first.saveMeetingNotes(digest, recordingId: id)

        let reopened = LibraryStore(database: try AppDatabase.open(at: workspace.databaseURL))
        XCTAssertEqual(reopened.meetingNotes(recordingId: id), digest)
    }

    func testMeetingNotesLeaveWithTheirRecording() throws {
        let (workspace, id) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let store = LibraryStore(database: try AppDatabase.open(at: workspace.databaseURL))
        try store.saveMeetingNotes(
            LocalIntelligence.MeetingDigest(summary: "S", decisions: [], actions: [], questions: []),
            recordingId: id)

        try store.deleteRecording(id: id, workspace: workspace)

        XCTAssertNil(store.meetingNotes(recordingId: id))
    }

    func testMeetingNotesSurviveDeletingTheAudio() throws {
        let (workspace, id) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let store = LibraryStore(database: try AppDatabase.open(at: workspace.databaseURL))
        let digest = LocalIntelligence.MeetingDigest(
            summary: "S", decisions: ["D"], actions: [], questions: [])
        try store.saveMeetingNotes(digest, recordingId: id)

        try store.discardAudio(recordingId: id, workspace: workspace)

        XCTAssertEqual(store.meetingNotes(recordingId: id), digest)
    }

    /// Un fichier audible : un fichier strictement muet est parfois rejeté en amont.
    private func writeTone(seconds: Double, to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        let file = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
            interleaved: false)
        let frames = AVAudioFrameCount(seconds * 16000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for index in 0..<Int(frames) {
            buffer.floatChannelData![0][index] = 0.05 * sin(Float(index) / 40)
        }
        try file.write(from: buffer)
    }

    private func makeLibrary() throws -> (Workspace, Int64) {
        let workspace = Workspace(
            root: FileManager.default.temporaryDirectory
                .appendingPathComponent("interface-\(UUID().uuidString)", isDirectory: true))
        try workspace.prepare()
        let store = LibraryStore(database: try AppDatabase.open(at: workspace.databaseURL))
        let recording = try store.insert(
            Recording(sourcePath: "/tmp/reunion.wav", title: "Réunion", duration: 42))
        return (workspace, try XCTUnwrap(recording.id))
    }
}
