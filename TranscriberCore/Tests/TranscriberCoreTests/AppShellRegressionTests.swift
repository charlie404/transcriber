import AVFoundation
import XCTest

@testable import TranscriberCore

/// Non-régressions des règles que l'application tient hors de ses vues : enregistrement
/// automatique des appels, reprise des préférences, couleur des étiquettes.
final class AppShellRegressionTests: XCTestCase {

    // MARK: - Enregistrement automatique des appels

    func testEndOfCallLeavesAManualCaptureRunning() {
        XCTAssertEqual(
            CallRecordingPolicy.decision(
                callActive: false, isRecordingAnywhere: true, captureStartedByCall: false),
            .ignore)
    }

    func testEndOfCallStopsTheCaptureItStarted() {
        XCTAssertEqual(
            CallRecordingPolicy.decision(
                callActive: false, isRecordingAnywhere: true, captureStartedByCall: true),
            .stop)
    }

    func testCallDuringAPreparingCaptureDoesNotStartASecondOne() {
        // La fenêtre prépare sa capture (micro ouvert, son du système en attente) : le
        // moniteur voit le micro s'allumer, mais la capture en préparation enregistre déjà.
        XCTAssertEqual(
            CallRecordingPolicy.decision(
                callActive: true, isRecordingAnywhere: true, captureStartedByCall: false),
            .ignore)
    }

    func testCallStartsACaptureWhenNothingRecords() {
        XCTAssertEqual(
            CallRecordingPolicy.decision(
                callActive: true, isRecordingAnywhere: false, captureStartedByCall: false),
            .start)
        XCTAssertEqual(
            CallRecordingPolicy.decision(
                callActive: false, isRecordingAnywhere: false, captureStartedByCall: true),
            .ignore)
    }

    func testTurningTheOptionOffDuringACallCaptureStillStopsItWithTheCall() {
        // Décocher l'option pendant une capture lancée par un appel coupait le moniteur : plus
        // rien n'arrêtait la capture, et le menu annonçait toujours un arrêt en fin d'appel.
        XCTAssertTrue(CallRecordingPolicy.keepsMonitoring(isEnabled: false, captureStartedByCall: true))
        XCTAssertEqual(
            CallRecordingPolicy.decision(
                callActive: false, isRecordingAnywhere: true, captureStartedByCall: true,
                isEnabled: false),
            .stop)
    }

    func testNoCallCaptureStartsOnceTheOptionIsOff() {
        XCTAssertFalse(CallRecordingPolicy.keepsMonitoring(isEnabled: false, captureStartedByCall: false))
        XCTAssertEqual(
            CallRecordingPolicy.decision(
                callActive: true, isRecordingAnywhere: false, captureStartedByCall: false,
                isEnabled: false),
            .ignore)
        XCTAssertTrue(CallRecordingPolicy.keepsMonitoring(isEnabled: true, captureStartedByCall: false))
    }

    func testCallWithoutScreenRecordingPermissionFallsBackToTheMicrophone() {
        XCTAssertEqual(CallRecordingPolicy.sources(screenRecording: .denied), .microphoneOnly)
        XCTAssertEqual(CallRecordingPolicy.sources(screenRecording: .undetermined), .microphoneOnly)
        XCTAssertEqual(CallRecordingPolicy.sources(screenRecording: .granted), .both)
    }

    // MARK: - Notifications d'une capture de la barre des menus

    func testADiskAlmostFullIsAnnouncedOnceWhateverTheTimeLeft() {
        // Le temps restant change à chaque relevé : la même alerte revenait toutes les cinq
        // secondes tant qu'on la distinguait par sa valeur.
        XCTAssertEqual(
            CaptureAlert.diskAlmostFull(remainingSeconds: 540).noticeKind,
            CaptureAlert.diskAlmostFull(remainingSeconds: 300).noticeKind)
        XCTAssertNotEqual(CaptureAlert.diskFull.noticeKind, CaptureAlert.writeFailed("I/O").noticeKind)
        XCTAssertNotEqual(
            CaptureAlert.diskFull.noticeKind,
            CaptureAlert.diskAlmostFull(remainingSeconds: 60).noticeKind)

        var notices = CaptureNotices()
        XCTAssertEqual(
            notices.newNotices(in: [.diskAlmostFull(remainingSeconds: 540)], startedByCall: true),
            [.diskAlmostFull(remainingSeconds: 540)])
        XCTAssertEqual(
            notices.newNotices(in: [.diskAlmostFull(remainingSeconds: 535)], startedByCall: true),
            [])
        // Le disque plein qui suit est une autre anomalie : il s'annonce, une fois.
        XCTAssertEqual(notices.newNotices(in: [.diskFull], startedByCall: true), [.diskFull])
        XCTAssertEqual(notices.newNotices(in: [.diskFull], startedByCall: true), [])
    }

    func testAManualCaptureAnnouncesOnlyWhatRequiresStopping() {
        // Une capture lancée à la main a quelqu'un devant le menu : seul ce qui impose
        // l'arrêt mérite une notification.
        var notices = CaptureNotices()
        XCTAssertEqual(
            notices.newNotices(
                in: [.diskAlmostFull(remainingSeconds: 300), .microphoneSilent],
                startedByCall: false),
            [])
        XCTAssertEqual(
            notices.newNotices(
                in: [.writeFailed("Volume ejected"), .microphoneSilent], startedByCall: false),
            [.writeFailed("Volume ejected")])
        XCTAssertEqual(
            notices.newNotices(
                in: [.writeFailed("Volume ejected"), .microphoneSilent], startedByCall: false),
            [])
    }

    // MARK: - Préférences

    private func makeDefaults() throws -> UserDefaults {
        let name = "AppShellRegressionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return defaults
    }

    func testStaleMinimumTurnDefaultIsRetiredOnce() throws {
        let defaults = try makeDefaults()
        defaults.set(0.2, forKey: "minDurationOn")
        XCTAssertTrue(
            PreferenceMigration.retireStaleDefault(
                "minDurationOn", staleValue: 0.2, flag: "migrated", in: defaults))
        XCTAssertNil(defaults.object(forKey: "minDurationOn"))

        // Une fois la reprise faite, la même valeur choisie ensuite est gardée.
        defaults.set(0.2, forKey: "minDurationOn")
        XCTAssertFalse(
            PreferenceMigration.retireStaleDefault(
                "minDurationOn", staleValue: 0.2, flag: "migrated", in: defaults))
        XCTAssertEqual(defaults.double(forKey: "minDurationOn"), 0.2)
    }

    func testChosenMinimumTurnLengthSurvivesTheMigration() throws {
        let defaults = try makeDefaults()
        defaults.set(0.35, forKey: "minDurationOn")
        XCTAssertFalse(
            PreferenceMigration.retireStaleDefault(
                "minDurationOn", staleValue: 0.2, flag: "migrated", in: defaults))
        XCTAssertEqual(defaults.double(forKey: "minDurationOn"), 0.35)
        XCTAssertTrue(defaults.bool(forKey: "migrated"))
    }

    func testMinimumTurnDefaultComesFromTheDiarizationOptions() {
        // L'application lit ce défaut au lieu de sa propre constante, 0,2 s, qui contredisait
        // celui du moteur.
        XCTAssertEqual(DiarizationOptions.default.minDurationOn, 0.5, accuracy: 0.000_001)
    }

    // MARK: - Transcription attendue par une action Raccourcis

    func testAFailedDuplicateIsNotAnsweredWithItsPreviousFailure() async throws {
        let store = try makeStore()
        let id = try importSource(store)
        try store.updateProcessingState(
            recordingId: id, status: .failed, errorMessage: .some("ancienne erreur"))
        let gate = GateDiarizationEngine()
        let queue = JobQueue(pipeline: try makePipeline(store, diarization: gate), store: store)

        let requestedAt = Date()
        await queue.enqueue(recordingId: id, title: "Entretien", options: quietOptions())
        // La base garde le statut de la tentative précédente tant que la suivante n'a pas
        // démarré : la suivre rendait l'ancienne erreur sans rien avoir relancé.
        let job = await queue.snapshot.first { $0.recordingId == id }
        XCTAssertEqual(
            QueuedTranscription.outcome(
                recording: try store.recording(id: id), job: job, requestedAt: requestedAt),
            .inProgress)

        await gate.letThrough()
        let outcome = try await QueuedTranscription.wait(
            for: id, requestedAt: requestedAt, in: queue, store: store,
            pollInterval: .milliseconds(10))
        XCTAssertEqual(outcome, .done)
    }

    func testCancellingAWaitingJobEndsTheWait() async throws {
        let store = try makeStore()
        let running = try importSource(store, title: "En cours")
        let waiting = try importSource(store, title: "En attente")
        let gate = GateDiarizationEngine()
        let queue = JobQueue(pipeline: try makePipeline(store, diarization: gate), store: store)
        await queue.enqueue(recordingId: running, title: "En cours", options: quietOptions())
        try await waitUntil { await gate.started == 1 }

        let requestedAt = Date()
        await queue.enqueue(recordingId: waiting, title: "En attente", options: quietOptions())
        let waiter = Task {
            try await QueuedTranscription.wait(
                for: waiting, requestedAt: requestedAt, in: queue, store: store,
                pollInterval: .milliseconds(10))
        }
        await queue.cancel(recordingId: waiting)

        // Un travail annulé avant son tour n'écrit rien en base : l'action attendait sans fin
        // un statut qui restait « en attente ».
        let outcome = try await waiter.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(try store.recording(id: waiting)?.status, .pending)
        await queue.cancelAll()
        await gate.letThrough()
    }

    func testAFinishedJobFromAnEarlierRequestDoesNotAnswer() throws {
        let requestedAt = Date()
        var recording = Recording(sourcePath: "/tmp/a.wav", title: "A", fileFormat: "wav")
        recording.id = 1
        recording.status = .done
        let earlier = JobItem(
            recordingId: 1, title: "A", state: .failed("vieille erreur"), options: .default,
            enqueuedAt: requestedAt.addingTimeInterval(-60))
        XCTAssertEqual(
            QueuedTranscription.outcome(recording: recording, job: earlier, requestedAt: requestedAt),
            .done)
        // Plus aucun travail et un fichier jamais traité : la demande a été abandonnée.
        recording.status = .pending
        XCTAssertEqual(
            QueuedTranscription.outcome(recording: recording, job: nil, requestedAt: requestedAt),
            .cancelled)
        XCTAssertEqual(
            QueuedTranscription.outcome(recording: nil, job: nil, requestedAt: requestedAt),
            .removed)
    }

    // MARK: - Changement de modèle entre deux fichiers

    func testFilesAfterAModelChangeUseTheNewModel() async throws {
        let store = try makeStore()
        let first = try importSource(store, title: "Premier")
        let second = try importSource(store, title: "Second")
        let gate = GateDiarizationEngine()
        let modelA = NamedTranscriptionEngine(identifier: "modele-a")
        let queue = JobQueue(
            pipeline: try makePipeline(store, transcription: modelA, diarization: gate),
            store: store)
        await queue.enqueue(recordingId: first, title: "Premier", options: quietOptions())
        await queue.enqueue(recordingId: second, title: "Second", options: quietOptions())
        try await waitUntil { await gate.started == 1 }

        // Le modèle change pendant le premier fichier : les moteurs n'étaient reconstruits
        // qu'une fois la file vide, et le second partait avec l'ancien.
        let modelB = NamedTranscriptionEngine(identifier: "modele-b")
        await queue.replacePipeline(
            with: try makePipeline(
                store, transcription: modelB,
                diarization: ScriptedDiarizationEngine(
                    segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)])))
        // Libérer l'ancien moteur maintenant démonterait le modèle du fichier en cours.
        try await Task.sleep(nanoseconds: 50_000_000)
        let releasedEarly = await modelA.releaseCount
        XCTAssertEqual(releasedEarly, 0)
        await gate.letThrough()
        try await waitUntil { await queue.snapshot.allSatisfy(\.state.isFinished) }

        XCTAssertEqual(try store.recording(id: first)?.asrModel, "modele-a", "le fichier en cours garde son modèle")
        XCTAssertEqual(try store.recording(id: second)?.asrModel, "modele-b")
        // L'ancien moteur est libéré une fois son dernier fichier fini, pas avant.
        try await waitUntil { await modelA.releaseCount == 1 }
        let releasedB = await modelB.releaseCount
        XCTAssertEqual(releasedB, 0)
    }

    // MARK: - Outillage de la file

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("app-shell-regression-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func makeStore() throws -> LibraryStore {
        LibraryStore(database: try AppDatabase.inMemory())
    }

    private func makePipeline(
        _ store: LibraryStore,
        transcription: any TranscriptionEngine = NamedTranscriptionEngine(identifier: "asr-essai"),
        diarization: any DiarizationEngine
    ) throws -> TranscriptionPipeline {
        let workspace = Workspace(root: scratch.appendingPathComponent("workspace", isDirectory: true))
        try workspace.prepare()
        return TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: transcription,
            diarizationEngine: diarization)
    }

    private func quietOptions() -> ProcessingOptions {
        var options = ProcessingOptions.default
        options.identifySpeakers = false
        options.languageRepair = LanguageRepair.Options(isEnabled: false)
        return options
    }

    /// WAV 16 kHz mono de six secondes, au contenu audible.
    private func importSource(_ store: LibraryStore, title: String = "Entretien") throws -> Int64 {
        let url = scratch.appendingPathComponent("\(UUID().uuidString).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ]
        let format = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false))
        let file = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(6 * 16000)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for index in 0..<Int(frames) {
            buffer.floatChannelData![0][index] = 0.05 * sin(Float(index) / 40)
        }
        try file.write(from: buffer)
        let inserted = try store.insert(Recording(sourcePath: url.path, title: title, fileFormat: "wav"))
        return try XCTUnwrap(inserted.id)
    }

    private func waitUntil(
        timeout: TimeInterval = 10, _ condition: @Sendable () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("condition jamais remplie")
    }

    // MARK: - Étiquettes

    func testNewTagsReceiveDistinctColors() {
        XCTAssertEqual(Tag.nextColorIndex(existing: [], paletteSize: 10), 0)
        XCTAssertEqual(Tag.nextColorIndex(existing: [0], paletteSize: 10), 1)
        XCTAssertEqual(Tag.nextColorIndex(existing: [0, 1, 3], paletteSize: 10), 2)
        // Toute la palette employée : la couleur la moins répandue revient.
        XCTAssertEqual(Tag.nextColorIndex(existing: [0, 1, 2, 0, 1], paletteSize: 3), 2)
        XCTAssertEqual(Tag.nextColorIndex(existing: [12, -1], paletteSize: 10), 0)
    }
}

/// Transcription d'essai au nom choisi, qui compte ses libérations : de quoi voir quel modèle
/// a servi à quel fichier, et quand l'ancien est rendu.
actor NamedTranscriptionEngine: TranscriptionEngine {
    nonisolated let identifier: String
    nonisolated var displayName: String { identifier }
    private(set) var releaseCount = 0

    init(identifier: String) {
        self.identifier = identifier
    }

    func prepare() async throws {}
    func release() async { releaseCount += 1 }

    func transcribe(
        audioURL: URL, language: String?, progress: @Sendable @escaping (Double) -> Void
    ) async throws -> TranscriptionOutput {
        progress(1)
        let words = ["bonjour", "tout", "le", "monde"].enumerated().map { index, text in
            TranscribedWord(
                text: text, start: 0.5 + Double(index) * 0.4, end: 0.85 + Double(index) * 0.4,
                confidence: 0.9)
        }
        return TranscriptionOutput(text: "bonjour tout le monde", words: words, language: "fr")
    }

    func transcribeExcerpt(samples: [Float], language: String?) async throws -> TranscriptionOutput {
        TranscriptionOutput(text: "", words: [], language: language)
    }
}
