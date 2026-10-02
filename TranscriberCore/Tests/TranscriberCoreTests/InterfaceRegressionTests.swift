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

    // MARK: - Modèles proposés par la comparaison

    /// La comparaison proposait d'office la v3 contre le 110M, qui ne transcrit que l'anglais :
    /// sur un fichier français, le second rendait des mots anglais et l'accord ne voulait rien
    /// dire.
    func testComparisonNeverOffersAModelThatCannotTranscribeTheFileLanguage() throws {
        let pair = ComparisonDefaults.pair(language: "fr", current: "parakeet-tdt-0.6b-v3")

        XCTAssertEqual(pair.first, "parakeet-tdt-0.6b-v3")
        XCTAssertNil(pair.second, "aucun autre modèle ne transcrit le français")
        for id in [pair.first] + [pair.second].compactMap({ $0 }) {
            let coverage = try XCTUnwrap(ModelCatalog.descriptor(id: id)?.languages)
            XCTAssertTrue(coverage.supports("fr"), "\(id) ne transcrit pas le français")
        }
    }

    func testComparisonOfAnEnglishFileOffersTwoModelsThatTranscribeEnglish() throws {
        let pair = ComparisonDefaults.pair(language: "en", current: "parakeet-tdt-0.6b-v3")

        XCTAssertEqual(pair.first, "parakeet-tdt-0.6b-v3")
        let second = try XCTUnwrap(pair.second)
        XCTAssertNotEqual(second, pair.first)
        XCTAssertTrue(try XCTUnwrap(ModelCatalog.descriptor(id: second)?.languages).supports("en"))
    }

    /// Le modèle qui a produit la transcription sert de point de départ : c'est lui qu'on
    /// veut mettre en regard d'un autre.
    func testComparisonStartsFromTheModelThatMadeTheTranscript() {
        let pair = ComparisonDefaults.pair(language: "en", current: "parakeet-tdt-0.6b-v2")

        XCTAssertEqual(pair.first, "parakeet-tdt-0.6b-v2")
        XCTAssertNotNil(pair.second)
        XCTAssertNotEqual(pair.second, pair.first)
    }

    /// Un modèle qui ne couvre pas la langue du fichier n'est pas un point de départ, même s'il
    /// a produit la transcription : on part d'un modèle qui la couvre.
    func testComparisonDoesNotStartFromAModelThatMisreadTheLanguage() {
        let pair = ComparisonDefaults.pair(language: "de", current: "parakeet-tdt-ctc-110m")

        XCTAssertEqual(pair.first, "parakeet-tdt-0.6b-v3")
        XCTAssertNil(pair.second)
    }

    func testComparisonMatchesARegionalLanguageCodeOnItsLanguage() {
        let pair = ComparisonDefaults.pair(language: "en-US", current: nil)

        XCTAssertEqual(pair.first, "parakeet-tdt-0.6b-v3")
        XCTAssertNotNil(pair.second)
    }

    /// Langue inconnue : rien ne garantit l'anglais, un modèle anglais seul n'est donc pas
    /// proposé d'office.
    func testComparisonOfAFileInAnUnknownLanguageLeavesOutSingleLanguageModels() {
        for language in [nil, "", "auto"] as [String?] {
            let pair = ComparisonDefaults.pair(language: language, current: nil)
            XCTAssertEqual(pair.first, "parakeet-tdt-0.6b-v3", "langue \(language ?? "nil")")
            XCTAssertNil(pair.second, "langue \(language ?? "nil")")
        }
    }

    // MARK: - Avertissements de la comparaison

    private let v3 = "parakeet-tdt-0.6b-v3"
    private let v2 = "parakeet-tdt-0.6b-v2"
    private let ctc110m = "parakeet-tdt-ctc-110m"

    /// Le français n'a qu'un modèle : le second reste à choisir, et la feuille dit pourquoi.
    func testComparisonSaysNoOtherModelWhenOnlyTheFirstCoversTheLanguage() {
        XCTAssertEqual(
            ComparisonDefaults.warnings(language: "fr", left: v3, right: nil), [.noOtherModel])
    }

    func testComparisonNamesTheChosenModelThatCannotTranscribeTheLanguage() {
        XCTAssertEqual(
            ComparisonDefaults.warnings(language: "fr", left: v3, right: ctc110m),
            [.noOtherModel, .notCovered(ctc110m)])
    }

    /// « Aucun autre » sous-entend que le modèle A couvre la langue : la feuille le disait
    /// aussi quand A était le modèle anglais seul et que la v3, elle, couvrait le français.
    func testComparisonDoesNotSayNoOtherModelWhenTheFirstOneCannotTranscribeTheLanguage() {
        XCTAssertEqual(
            ComparisonDefaults.warnings(language: "fr", left: ctc110m, right: v3),
            [.notCovered(ctc110m)])
    }

    /// Une langue qu'aucun modèle ne couvre : la feuille disait « aucun autre modèle », puis
    /// que le modèle A ne la transcrivait pas, deux phrases qui se contredisaient.
    func testComparisonOfALanguageNoModelCoversSaysSoOnce() {
        XCTAssertEqual(
            ComparisonDefaults.warnings(language: "ja", left: v3, right: nil), [.noModel])
        XCTAssertEqual(
            ComparisonDefaults.warnings(language: "ja", left: v3, right: ctc110m), [.noModel])
    }

    func testComparisonOfTwoModelsThatTranscribeTheLanguageWarnsOfNothing() {
        XCTAssertEqual(ComparisonDefaults.warnings(language: "en", left: v3, right: v2), [])
        XCTAssertEqual(ComparisonDefaults.warnings(language: "en-US", left: v2, right: ctc110m), [])
    }

    /// Langue inconnue : le second modèle reste à choisir, Comparer est grisé, et rien ne
    /// disait pourquoi.
    func testComparisonOfAFileInAnUnknownLanguageSaysTheLanguageIsUnknown() {
        for language in [nil, "", "auto"] as [String?] {
            XCTAssertEqual(
                ComparisonDefaults.warnings(language: language, left: v3, right: nil),
                [.unknownLanguage], "langue \(language ?? "nil")")
            XCTAssertEqual(
                ComparisonDefaults.warnings(language: language, left: v3, right: ctc110m),
                [.unknownLanguage], "langue \(language ?? "nil")")
        }
    }

    /// Les avertissements suivent la règle qui choisit les modèles proposés : pour chaque
    /// langue, la paire proposée d'office ne déclenche jamais « ne transcrit pas ».
    func testTheProposedPairNeverTriggersANotCoveredWarning() {
        for language in ["fr", "en", "de", "en-US", "ja", "auto"] {
            let pair = ComparisonDefaults.pair(language: language, current: nil)
            let warnings = ComparisonDefaults.warnings(
                language: language, left: pair.first, right: pair.second)
            XCTAssertFalse(
                warnings.contains { if case .notCovered = $0 { true } else { false } },
                "langue \(language) : \(warnings)")
        }
    }

    // MARK: - Lecture sans copie de travail

    /// Le lecteur ne confie pas à AVPlayer un format que seul FFmpeg décode : sans copie de
    /// travail, un MKV importé ne se lit plus, original en place. La confirmation de
    /// suppression de l'audio doit le dire dans le volet comme dans la bibliothèque.
    func testAFormatOnlyFFmpegDecodesPlaysOnlyFromItsWorkingCopy() {
        let recordings = [
            Recording(id: 1, sourcePath: "/tmp/a.mkv", title: "A", duration: 10),
            Recording(id: 2, sourcePath: "/tmp/b.m4a", title: "B", duration: 10),
            Recording(id: 3, sourcePath: "/tmp/c.WEBM", title: "C", duration: 10),
            Recording(id: 4, sourcePath: "/tmp/d.wav", title: "D", duration: 10),
            Recording(id: 5, sourcePath: "/tmp/e.ogg", title: "E", duration: 10),
        ]

        XCTAssertEqual(PlaybackSource.needingWorkingCopy(recordings), [1, 3, 5])
        XCTAssertTrue(PlaybackSource.readsOriginal(recordings[1]))
        XCTAssertFalse(PlaybackSource.readsOriginal(recordings[2]), "l'extension se compare sans la casse")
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
