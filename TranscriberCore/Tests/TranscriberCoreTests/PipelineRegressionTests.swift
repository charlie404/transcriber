import AVFoundation
import Accelerate
import FluidAudio
import Foundation
import XCTest

@testable import TranscriberCore

// MARK: - Moteurs d'essai

/// Diarisation scriptée, qui retient les options reçues et peut agir sur la base pendant
/// son exécution, afin de reproduire une modification faite par l'utilisateur en plein
/// traitement.
actor ScriptedDiarizationEngine: DiarizationEngine {
    nonisolated let identifier = "diarisation-essai"
    nonisolated let displayName = "Diarisation d'essai"

    private let segments: [DiarizedSegment]
    private let duringDiarization: (@Sendable () -> Void)?
    private(set) var receivedOptions: [DiarizationOptions] = []

    init(segments: [DiarizedSegment], duringDiarization: (@Sendable () -> Void)? = nil) {
        self.segments = segments
        self.duringDiarization = duringDiarization
    }

    var calls: Int { receivedOptions.count }

    func prepare() async throws {}
    func release() async {}

    func diarize(
        audioURL: URL, options: DiarizationOptions, progress: @Sendable @escaping (Double) -> Void
    ) async throws -> [DiarizedSegment] {
        receivedOptions.append(options)
        duringDiarization?()
        progress(1)
        return segments
    }
}

/// Transcription scriptée : une sortie fixe, et des réponses d'extrait pour la reprise de
/// langue. `failure` permet de couper le traitement après la diarisation, comme le ferait
/// une annulation, en laissant les points de reprise en place.
actor ScriptedTranscriptionEngine: TranscriptionEngine {
    nonisolated let identifier = "asr-essai"
    nonisolated let displayName = "ASR d'essai"

    private let output: TranscriptionOutput
    private let excerptResponses: [String]
    private let failure: (any Error)?
    private var excerptCalls = 0

    init(
        output: TranscriptionOutput = TranscriptionOutput(text: "", words: []),
        excerptResponses: [String] = [],
        failure: (any Error)? = nil
    ) {
        self.output = output
        self.excerptResponses = excerptResponses
        self.failure = failure
    }

    func prepare() async throws {}
    func release() async {}

    func transcribe(
        audioURL: URL, language: String?, progress: @Sendable @escaping (Double) -> Void
    ) async throws -> TranscriptionOutput {
        if let failure { throw failure }
        progress(1)
        return output
    }

    func transcribeExcerpt(samples: [Float], language: String?) async throws -> TranscriptionOutput {
        let text = excerptCalls < excerptResponses.count ? excerptResponses[excerptCalls] : ""
        excerptCalls += 1
        let pieces = text.split(separator: " ").map(String.init)
        let step = pieces.isEmpty ? 0 : Double(samples.count) / 16000 / Double(pieces.count)
        let words = pieces.enumerated().map { index, piece in
            TranscribedWord(
                text: piece, start: Double(index) * step, end: Double(index + 1) * step,
                confidence: 0.9)
        }
        return TranscriptionOutput(text: text, words: words, language: language, confidence: 0.9)
    }
}

/// Collecte thread-safe des fichiers signalés par la surveillance de dossier.
final class ReportedFiles: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URL] = []

    func append(_ urls: [URL]) {
        lock.lock()
        storage.append(contentsOf: urls)
        lock.unlock()
    }

    var all: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

final class PipelineRegressionTests: XCTestCase {

    // MARK: - Outillage

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("pipeline-regression-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func makeStore() throws -> LibraryStore {
        LibraryStore(database: try AppDatabase.inMemory())
    }

    private func makeWorkspace() throws -> Workspace {
        let workspace = Workspace(root: scratch.appendingPathComponent("workspace", isDirectory: true))
        try workspace.prepare()
        return workspace
    }

    /// Un fichier au contenu audible : un fichier strictement muet est parfois rejeté en amont.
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
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(seconds * 16000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for index in 0..<Int(frames) {
            buffer.floatChannelData![0][index] = 0.05 * sin(Float(index) / 40)
        }
        try file.write(from: buffer)
    }

    private func words(_ text: String, from start: Double) -> (words: [TranscribedWord], end: Double) {
        var time = start
        var result: [TranscribedWord] = []
        for piece in text.split(separator: " ").map(String.init) {
            result.append(
                TranscribedWord(text: piece, start: time, end: time + 0.35, confidence: 0.9))
            time += 0.4
        }
        return (result, time - 0.05)
    }

    // MARK: - Constat 23 · la copie de travail du pipeline n'écrase plus la ligne

    func testKeepsTitleAndFolderChangedDuringProcessing() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let audio = scratch.appendingPathComponent("audio-16k.wav")
        try writeTone(seconds: 6, to: audio)

        let inserted = try store.insert(
            Recording(
                sourcePath: audio.path, title: "reunion", duration: 6,
                normalizedAudioPath: audio.path))
        let id = try XCTUnwrap(inserted.id)
        let folder = try store.createFolder(name: "Presse")
        let folderId = try XCTUnwrap(folder.id)

        // L'utilisateur renomme et déplace l'enregistrement pendant la diarisation.
        let diarization = ScriptedDiarizationEngine(
            segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)],
            duringDiarization: {
                guard var row = try? store.recording(id: id) else { return }
                row.title = "Réunion budget 2026"
                row.folderId = folderId
                try? store.update(row)
            })
        let transcription = ScriptedTranscriptionEngine(
            output: TranscriptionOutput(
                text: "bonjour", words: words("bonjour tout le monde", from: 0).words,
                language: "fr"))
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: transcription,
            diarizationEngine: diarization)

        var options = ProcessingOptions.default
        options.identifySpeakers = false
        options.languageRepair = LanguageRepair.Options(isEnabled: false)
        try await pipeline.process(recordingId: id, options: options) { _ in }

        let final = try XCTUnwrap(store.recording(id: id))
        XCTAssertEqual(final.title, "Réunion budget 2026")
        XCTAssertEqual(final.folderId, folderId)
        XCTAssertEqual(final.status, .done)
        XCTAssertEqual(final.stage, .completed)
    }

    func testDoesNotResurrectAudioDiscardedDuringProcessing() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let audio = workspace.directory(forRecording: 1).appendingPathComponent("audio-16k.wav")
        try FileManager.default.createDirectory(
            at: audio.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeTone(seconds: 6, to: audio)

        let inserted = try store.insert(
            Recording(
                sourcePath: scratch.appendingPathComponent("source.m4a").path, title: "Entretien",
                duration: 6, normalizedAudioPath: audio.path))
        let id = try XCTUnwrap(inserted.id)

        // « Supprimer l'audio, garder le texte » pendant le traitement.
        let diarization = ScriptedDiarizationEngine(
            segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)],
            duringDiarization: { try? store.discardAudio(recordingId: id, workspace: workspace) })
        let transcription = ScriptedTranscriptionEngine(
            output: TranscriptionOutput(
                text: "bonjour", words: words("bonjour tout le monde", from: 0).words,
                language: "fr"))
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: transcription,
            diarizationEngine: diarization)

        var options = ProcessingOptions.default
        options.identifySpeakers = false
        options.languageRepair = LanguageRepair.Options(isEnabled: false)
        try await pipeline.process(recordingId: id, options: options) { _ in }

        let final = try XCTUnwrap(store.recording(id: id))
        XCTAssertNil(
            final.normalizedAudioPath,
            "le chemin ressuscité pointerait sur un fichier que l'utilisateur a fait effacer")
    }

    // MARK: - Constat 24 · le post-traitement suit les passages repris

    func testRepairedSegmentsLoseFillersLikeTheRest() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let audio = scratch.appendingPathComponent("audio-16k.wav")
        try writeTone(seconds: 20, to: audio)

        let inserted = try store.insert(
            Recording(
                sourcePath: audio.path, title: "Émission", duration: 20,
                normalizedAudioPath: audio.path))
        let id = try XCTUnwrap(inserted.id)

        let first = words("Bonjour à tous et bienvenue euh dans cette émission du jour", from: 0)
        let drift = words("The two blocks posed one on the other you see", from: first.end + 2)
        let last = words(
            "Nous avons également constaté que les budgets d'entretien des lignes suivent",
            from: drift.end + 2)

        let diarization = ScriptedDiarizationEngine(
            segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 20)])
        let transcription = ScriptedTranscriptionEngine(
            output: TranscriptionOutput(
                text: "", words: first.words + drift.words + last.words, language: "fr"),
            excerptResponses: ["C'est deux blocs posés l'un sur l'autre euh vous voyez très bien"])
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: transcription,
            diarizationEngine: diarization)

        var options = ProcessingOptions.default
        options.identifySpeakers = false
        options.language = "fr"
        options.postProcessing = TextPostProcessor.Options(removeFillers: true)
        try await pipeline.process(recordingId: id, options: options) { _ in }

        let document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let repaired = try XCTUnwrap(
            document.segments.first { $0.text.contains("blocs") },
            "le passage anglais aurait dû être repris en français")
        XCTAssertFalse(
            repaired.text.contains("euh"), "un passage repris échappe au retrait des hésitations")
        let repairedWords = document.words[try XCTUnwrap(repaired.id)] ?? []
        XCTAssertFalse(repairedWords.contains { $0.text == "euh" })
        // La confiance moyenne suit les mots restants, comme pour tous les autres segments.
        let mean = repairedWords.reduce(0) { $0 + $1.confidence } / Double(repairedWords.count)
        XCTAssertEqual(repaired.averageConfidence, mean, accuracy: 0.0001)
        // Le reste du document, lui, était déjà nettoyé.
        XCTAssertFalse(document.segments.contains { $0.text.contains("euh") })
    }

    // MARK: - Constat 25 · la source captée suit l'enregistrement supprimé

    func testDeleteRemovesCapturedSourceButKeepsImportedFile() throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let captured = workspace.recordingsDirectory.appendingPathComponent("capture.wav")
        let imported = scratch.appendingPathComponent("a-moi.wav")
        try Data("capture".utf8).write(to: captured)
        try Data("import".utf8).write(to: imported)

        let a = try store.insert(Recording(sourcePath: captured.path, title: "Capture"))
        let b = try store.insert(Recording(sourcePath: imported.path, title: "Import"))
        try store.deleteRecording(id: try XCTUnwrap(a.id), workspace: workspace)
        try store.deleteRecording(id: try XCTUnwrap(b.id), workspace: workspace)

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: captured.path),
            "l'audio capté resterait hors d'atteinte, sans plus aucune référence")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: imported.path),
            "un fichier importé appartient à l'utilisateur")
    }

    func testDeleteKeepsSourceSharedByAnotherRecording() throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let captured = workspace.recordingsDirectory.appendingPathComponent("capture.wav")
        try Data("capture".utf8).write(to: captured)

        let a = try store.insert(Recording(sourcePath: captured.path, title: "Une"))
        _ = try store.insert(Recording(sourcePath: captured.path, title: "Deux"))
        try store.deleteRecording(id: try XCTUnwrap(a.id), workspace: workspace)

        XCTAssertTrue(FileManager.default.fileExists(atPath: captured.path))
    }

    func testDeleteIgnoresSiblingDirectoryWithSamePrefix() throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let neighbour = workspace.root.appendingPathComponent("Recordings-old", isDirectory: true)
        try FileManager.default.createDirectory(at: neighbour, withIntermediateDirectories: true)
        let outside = neighbour.appendingPathComponent("archive.wav")
        try Data("archive".utf8).write(to: outside)

        let recording = try store.insert(Recording(sourcePath: outside.path, title: "Archive"))
        try store.deleteRecording(id: try XCTUnwrap(recording.id), workspace: workspace)

        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }

    // MARK: - Constat 26 · le point de reprise porte ses paramètres

    /// Traitement interrompu après la diarisation : les points de reprise survivent.
    private func runInterruptedAfterDiarization(
        store: LibraryStore, workspace: Workspace, id: Int64,
        options: ProcessingOptions
    ) async throws -> ScriptedDiarizationEngine {
        let diarization = ScriptedDiarizationEngine(
            segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)])
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: ScriptedTranscriptionEngine(
                failure: TranscriberError.invalidOperation("panne d'essai")),
            diarizationEngine: diarization)
        do {
            try await pipeline.process(recordingId: id, options: options) { _ in }
            XCTFail("le traitement devait échouer à la transcription")
        } catch {}
        return diarization
    }

    func testRedoesDiarizationWhenClusteringThresholdChanged() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let audio = scratch.appendingPathComponent("audio-16k.wav")
        try writeTone(seconds: 6, to: audio)
        let inserted = try store.insert(
            Recording(
                sourcePath: audio.path, title: "Réunion", duration: 6,
                normalizedAudioPath: audio.path))
        let id = try XCTUnwrap(inserted.id)

        var options = ProcessingOptions.default
        options.identifySpeakers = false
        options.languageRepair = LanguageRepair.Options(isEnabled: false)
        _ = try await runInterruptedAfterDiarization(
            store: store, workspace: workspace, id: id, options: options)
        XCTAssertNotNil(try store.checkpoint(recordingId: id, stage: .diarized))

        // L'utilisateur descend le seuil de regroupement puis relance.
        options.diarization.clusteringThreshold = 0.45
        let second = ScriptedDiarizationEngine(
            segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)])
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: ScriptedTranscriptionEngine(
                output: TranscriptionOutput(
                    text: "bonjour", words: words("bonjour tout le monde", from: 0).words,
                    language: "fr")),
            diarizationEngine: second)
        try await pipeline.process(recordingId: id, options: options) { _ in }

        let received = await second.receivedOptions
        XCTAssertEqual(received.count, 1, "le nouveau seuil doit refaire la diarisation")
        XCTAssertEqual(received.first?.clusteringThreshold, 0.45)
    }

    func testKeepsDiarizationCheckpointWhenOptionsUnchanged() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let audio = scratch.appendingPathComponent("audio-16k.wav")
        try writeTone(seconds: 6, to: audio)
        let inserted = try store.insert(
            Recording(
                sourcePath: audio.path, title: "Réunion", duration: 6,
                normalizedAudioPath: audio.path))
        let id = try XCTUnwrap(inserted.id)

        var options = ProcessingOptions.default
        options.identifySpeakers = false
        options.languageRepair = LanguageRepair.Options(isEnabled: false)
        _ = try await runInterruptedAfterDiarization(
            store: store, workspace: workspace, id: id, options: options)

        let second = ScriptedDiarizationEngine(segments: [])
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: ScriptedTranscriptionEngine(
                output: TranscriptionOutput(
                    text: "bonjour", words: words("bonjour tout le monde", from: 0).words,
                    language: "fr")),
            diarizationEngine: second)
        try await pipeline.process(recordingId: id, options: options) { _ in }

        let calls = await second.calls
        XCTAssertEqual(calls, 0, "à paramètres inchangés, la reprise après coupure doit tenir")
    }

    // MARK: - Constat 33 · la forme d'onde suit l'audio traité

    func testEnhancedAudioGetsItsOwnWaveformSidecar() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let source = scratch.appendingPathComponent("source.wav")
        try writeTone(seconds: 4, to: source)

        let inserted = try store.insert(
            Recording(sourcePath: source.path, title: "Entretien", fileFormat: "wav"))
        let id = try XCTUnwrap(inserted.id)

        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: ScriptedTranscriptionEngine(
                output: TranscriptionOutput(
                    text: "bonjour", words: words("bonjour tout le monde", from: 0).words,
                    language: "fr")),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 4)]))

        var options = ProcessingOptions.default
        options.identifySpeakers = false
        options.languageRepair = LanguageRepair.Options(isEnabled: false)
        options.enhancement = AudioEnhancement.Options(normalizeLoudness: true)
        try await pipeline.process(recordingId: id, options: options) { _ in }

        let final = try XCTUnwrap(store.recording(id: id))
        let audioPath = try XCTUnwrap(final.normalizedAudioPath)
        XCTAssertTrue(audioPath.hasSuffix("audio-16k-traite.wav"))
        let peaks = AudioNormalizer.loadWaveform(
            at: URL(fileURLWithPath: audioPath).deletingPathExtension()
                .appendingPathExtension("peaks"))
        XCTAssertFalse(peaks.isEmpty, "sans crêtes, la timeline n'affiche plus de forme d'onde")
    }

    // MARK: - Constat 27 · le dossier surveillé attend la fin de l'écriture

    func testDoesNotReportFileWhileStillGrowing() throws {
        let folder = scratch.appendingPathComponent("dépôt", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let reported = ReportedFiles()
        let watcher = FolderWatcher(
            url: folder, pollInterval: 0.05, requiredStableChecks: 3, maximumWait: 60
        ) { reported.append($0) }
        try watcher.start()
        defer { watcher.stop() }

        let target = folder.appendingPathComponent("copie.wav")
        let chunk = Data(count: 64 * 1024)
        try chunk.write(to: target)
        let handle = try FileHandle(forWritingTo: target)
        // Une copie qui dure : plus longtemps que le délai fixe de deux secondes d'autrefois.
        for _ in 0..<60 {
            handle.seekToEndOfFile()
            handle.write(chunk)
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertTrue(
            reported.all.isEmpty, "un fichier encore en cours d'écriture a été signalé")
        try handle.close()

        let expected = expectation(description: "fichier signalé une fois l'écriture finie")
        let deadline = Date().addingTimeInterval(5)
        while reported.all.isEmpty, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if !reported.all.isEmpty { expected.fulfill() }
        wait(for: [expected], timeout: 1)

        XCTAssertEqual(reported.all.map(\.lastPathComponent), ["copie.wav"])
        let size = try FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int
        XCTAssertEqual(size, 61 * 64 * 1024, "le fichier doit être signalé complet")
    }

    func testReportsFileOnceWritingStops() throws {
        let folder = scratch.appendingPathComponent("dépôt", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let reported = ReportedFiles()
        let watcher = FolderWatcher(
            url: folder, pollInterval: 0.05, requiredStableChecks: 3, maximumWait: 60
        ) { reported.append($0) }
        try watcher.start()
        defer { watcher.stop() }

        try Data(count: 1024).write(to: folder.appendingPathComponent("prise.wav"))
        let deadline = Date().addingTimeInterval(5)
        while reported.all.isEmpty, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertEqual(reported.all.map(\.lastPathComponent), ["prise.wav"])
    }

    // MARK: - Constat 47 · une requête sans jeton indexable garde les filtres

    func testKeepsFiltersWhenQueryHasNoIndexableToken() throws {
        let store = try makeStore()
        let folder = try store.createFolder(name: "Presse")
        let folderId = try XCTUnwrap(folder.id)
        let inserted = try store.insert(
            Recording(sourcePath: "/tmp/presse.wav", title: "Conférence", folderId: folderId))
        let id = try XCTUnwrap(inserted.id)
        try store.replaceTranscript(
            recordingId: id, speakers: [],
            segments: [(Segment(recordingId: id, start: 0, end: 2, text: "Bonjour à tous"), [])],
            labelForSegment: [:])

        var filters = SearchFilters()
        filters.folderId = folderId
        filters.query = "??"
        let hits = try store.search(filters: filters)
        XCTAssertEqual(hits.count, 1, "les filtres doivent survivre à une requête sans jeton")
        XCTAssertEqual(hits.first?.snippet, "Bonjour à tous")
    }

    // MARK: - Constat 55 · aucun libellé d'interface figé en base

    func testChapterWithoutTranscriptTitleStaysEmptyInDatabase() throws {
        let store = try makeStore()
        let inserted = try store.insert(
            Recording(sourcePath: "/tmp/chapitres.wav", title: "Conférence", duration: 900))
        let id = try XCTUnwrap(inserted.id)
        var segments: [(segment: Segment, words: [Word])] = []
        for index in 0..<6 {
            let start = Double(index) * 150
            segments.append(
                (
                    Segment(
                        recordingId: id, start: start, end: start + 100,
                        text: index == 0 ? "" : "Section \(index)"), []
                ))
        }
        try store.replaceTranscript(
            recordingId: id, speakers: [], segments: segments, labelForSegment: [:])

        let chapters = try store.generateChapters(recordingId: id, targetDuration: 300)
        XCTAssertGreaterThan(chapters.count, 1)
        XCTAssertEqual(
            chapters.first?.text, "",
            "un libellé traduit figé en base ne suivrait plus la langue de l'interface")
        XCTAssertFalse(chapters.dropFirst().contains { $0.text.isEmpty })
    }

    // MARK: - Ce qui est annoncé quand la file change d'état

    private func job(_ id: Int64, _ title: String, _ state: JobState) -> JobItem {
        JobItem(
            recordingId: id, title: title, state: state, options: .default,
            enqueuedAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    func testAnnouncesAFinishedJobOnlyOnceEvenAsTheQueueRepublishesItsList() {
        var reducer = JobNoticeReducer()
        let items = [job(1, "Entretien", .done)]

        XCTAssertEqual(reducer.notices(for: items).count, 1)
        XCTAssertTrue(reducer.notices(for: items).isEmpty)
        XCTAssertTrue(
            reducer.notices(for: items).isEmpty,
            "la file republie sa liste à chaque battement : annoncer à chaque fois ferait une bannière par seconde")
    }

    func testAnnouncesTheReasonWhenAJobFails() {
        var reducer = JobNoticeReducer()
        let notices = reducer.notices(for: [job(1, "Cours", .failed("format illisible"))])

        XCTAssertEqual(notices.count, 1)
        guard case .failed(let reason) = notices.first?.kind else {
            return XCTFail("un échec doit être annoncé")
        }
        XCTAssertEqual(reason, "format illisible")
    }

    func testStaysSilentWhenTheUserCancelsAJob() {
        var reducer = JobNoticeReducer()
        XCTAssertTrue(
            reducer.notices(for: [job(1, "Podcast", .cancelled)]).isEmpty,
            "annoncer une annulation revient à répéter à l'utilisateur ce qu'il vient de faire")
    }

    /// La file traite un fichier à la fois : le regroupement doit tenir dans le temps, sur
    /// des publications successives, et non sur une seule liste. Compté par publication, il
    /// ne se déclencherait jamais.
    func testGroupsAWholeBatchIntoASingleAnnouncement() {
        var reducer = JobNoticeReducer()
        var items = (1...6).map { job(Int64($0), "Fichier \($0)", .waiting) }

        // Cinq fichiers finissent l'un après l'autre pendant que le lot avance.
        for index in 0..<5 {
            items[index].state = index == 2 ? .failed("format illisible") : .done
            XCTAssertTrue(
                reducer.notices(for: items).isEmpty,
                "annoncer chaque fichier d'un lot ferait une bannière par fichier")
        }

        items[5].state = .done
        let notices = reducer.notices(for: items)

        XCTAssertEqual(notices.count, 1)
        guard case .batchFinished(let succeeded, let failed) = notices.first?.kind else {
            return XCTFail("la fin du lot doit donner une annonce de lot")
        }
        XCTAssertEqual(succeeded, 5)
        XCTAssertEqual(failed, 1)
    }

    func testAnnouncesEachFileWhenTheBatchIsSmall() {
        var reducer = JobNoticeReducer()
        var items = (1...2).map { job(Int64($0), "Fichier \($0)", .waiting) }
        items[0].state = .done
        XCTAssertTrue(reducer.notices(for: items).isEmpty)

        items[1].state = .done
        let notices = reducer.notices(for: items)

        XCTAssertEqual(
            notices.count, 2,
            "deux fichiers ne font pas un lot : chacun mérite son annonce, avec son titre")
        XCTAssertEqual(notices.map(\.title), ["Fichier 1", "Fichier 2"])
    }

    func testAnnouncesAgainWhenTheSameRecordingIsProcessedASecondTime() {
        var reducer = JobNoticeReducer()
        _ = reducer.notices(for: [job(1, "Entretien", .done)])
        // Le fichier quitte la file, puis y revient : c'est un nouveau traitement.
        _ = reducer.notices(for: [])

        XCTAssertEqual(
            reducer.notices(for: [job(1, "Entretien", .done)]).count, 1,
            "un second traitement du même fichier doit s'annoncer comme le premier")
    }

    // MARK: - Le Mac reste éveillé le temps du traitement

    func testKeepsMacAwakeWhilePipelineRuns() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let audio = scratch.appendingPathComponent("audio-16k.wav")
        try writeTone(seconds: 6, to: audio)

        let inserted = try store.insert(
            Recording(
                sourcePath: audio.path, title: "cours", duration: 6,
                normalizedAudioPath: audio.path))
        let id = try XCTUnwrap(inserted.id)

        let before = ActivityGuard.activeCount
        let duringProcessing = Counted()
        let diarization = ScriptedDiarizationEngine(
            segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)],
            duringDiarization: { duringProcessing.record(ActivityGuard.activeCount) })
        let transcription = ScriptedTranscriptionEngine(
            output: TranscriptionOutput(
                text: "bonjour", words: words("bonjour tout le monde", from: 0).words,
                language: "fr"))
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: transcription,
            diarizationEngine: diarization)

        var options = ProcessingOptions.default
        options.identifySpeakers = false
        options.languageRepair = LanguageRepair.Options(isEnabled: false)
        try await pipeline.process(recordingId: id, options: options) { _ in }

        XCTAssertEqual(
            duringProcessing.value, before + 1,
            "une file lancée le soir s'interrompt à la veille système si rien ne la retient")
        XCTAssertEqual(
            ActivityGuard.activeCount, before,
            "le verrou survivrait au traitement et empêcherait le Mac de dormir")
    }

    func testReleasesWakeGuardWhenPipelineFails() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let audio = scratch.appendingPathComponent("audio-16k.wav")
        try writeTone(seconds: 6, to: audio)

        let inserted = try store.insert(
            Recording(
                sourcePath: audio.path, title: "cours", duration: 6,
                normalizedAudioPath: audio.path))
        let id = try XCTUnwrap(inserted.id)

        let before = ActivityGuard.activeCount
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: ScriptedTranscriptionEngine(
                failure: TranscriberError.invalidOperation("moteur indisponible")),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]))

        var options = ProcessingOptions.default
        options.identifySpeakers = false
        options.languageRepair = LanguageRepair.Options(isEnabled: false)
        do {
            try await pipeline.process(recordingId: id, options: options) { _ in }
            XCTFail("le moteur devait échouer")
        } catch {
            // attendu
        }

        XCTAssertEqual(
            ActivityGuard.activeCount, before,
            "un traitement échoué laisserait sinon la machine éveillée jusqu'à la fermeture")
    }
}

/// Relevé thread-safe d'une valeur observée depuis un moteur d'essai.
private final class Counted: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    func record(_ value: Int) {
        lock.lock()
        storage = value
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

// MARK: - Traitement, moteurs et qualité

/// Transcription d'essai qui retient la consigne de langue reçue à chaque passage, et rend
/// la langue comme le fait Parakeet : la consigne, sinon celle qu'elle a détectée.
actor LanguageRecordingEngine: TranscriptionEngine {
    nonisolated let identifier = "asr-langue"
    nonisolated let displayName = "ASR d'essai (langue)"

    private let output: TranscriptionOutput
    private let progressBurst: Int
    private(set) var receivedLanguages: [String?] = []

    init(output: TranscriptionOutput, progressBurst: Int = 0) {
        self.output = output
        self.progressBurst = progressBurst
    }

    func prepare() async throws {}
    func release() async {}

    func transcribe(
        audioURL: URL, language: String?, progress: @Sendable @escaping (Double) -> Void
    ) async throws -> TranscriptionOutput {
        receivedLanguages.append(language)
        for step in 0..<progressBurst { progress(Double(step) / Double(max(1, progressBurst))) }
        progress(1)
        var result = output
        result.language = language ?? output.language
        return result
    }

    func transcribeExcerpt(samples: [Float], language: String?) async throws -> TranscriptionOutput {
        TranscriptionOutput(text: "", words: [], language: language)
    }
}

/// Diarisation d'essai qui rend une réponse par appel, compte les appels et les voies des
/// fichiers reçus, et peut se dire non préparée.
actor SequenceDiarizationEngine: DiarizationEngine {
    nonisolated let identifier = "diarisation-sequence"
    nonisolated let displayName = "Diarisation d'essai (séquence)"

    private var responses: [[DiarizedSegment]]
    private let startsPrepared: Bool
    private(set) var calls = 0
    private(set) var prepareCalls = 0
    private(set) var receivedChannelCounts: [Int] = []
    private(set) var receivedOptions: [DiarizationOptions] = []

    init(responses: [[DiarizedSegment]], startsPrepared: Bool = true) {
        self.responses = responses
        self.startsPrepared = startsPrepared
    }

    var isPrepared: Bool { startsPrepared || prepareCalls > 0 }
    func prepare() async throws { prepareCalls += 1 }
    func release() async {}

    func diarize(
        audioURL: URL, options: DiarizationOptions, progress: @Sendable @escaping (Double) -> Void
    ) async throws -> [DiarizedSegment] {
        calls += 1
        receivedOptions.append(options)
        receivedChannelCounts.append(AudioNormalizer.channelCount(of: audioURL))
        progress(1)
        guard !responses.isEmpty else { return [] }
        return responses.count > 1 ? responses.removeFirst() : responses[0]
    }
}

/// Diarisation d'essai qui attend qu'on la laisse passer : de quoi tenir la file occupée.
actor GateDiarizationEngine: DiarizationEngine {
    nonisolated let identifier = "diarisation-barriere"
    nonisolated let displayName = "Diarisation d'essai (barrière)"

    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var open = false
    private(set) var started = 0

    func prepare() async throws {}
    func release() async {}

    func letThrough() {
        open = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }

    func diarize(
        audioURL: URL, options: DiarizationOptions, progress: @Sendable @escaping (Double) -> Void
    ) async throws -> [DiarizedSegment] {
        started += 1
        if !open { await withCheckedContinuation { waiters.append($0) } }
        try Task.checkCancellation()
        return [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]
    }
}

final class ProcessingRegressionTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("processing-regression-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    // MARK: Outillage

    private func makeStore() throws -> LibraryStore {
        LibraryStore(database: try AppDatabase.inMemory())
    }

    private func makeWorkspace() throws -> Workspace {
        let workspace = Workspace(root: scratch.appendingPathComponent("workspace", isDirectory: true))
        try workspace.prepare()
        return workspace
    }

    /// WAV 16 kHz, une ou deux voies, au contenu audible.
    private func writeWave(
        seconds: Double, channels: Int = 1, amplitude: Double = 0.05, to url: URL
    ) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16000,
            channels: AVAudioChannelCount(channels), interleaved: false)!
        let file = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(seconds * 16000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for channel in 0..<channels {
            for index in 0..<Int(frames) {
                buffer.floatChannelData![channel][index] =
                    Float(amplitude / Double(channel + 1)) * sin(Float(index) / Float(40 + 13 * channel))
            }
        }
        try file.write(from: buffer)
    }

    private func words(_ text: String, from start: Double, step: Double = 0.4) -> [TranscribedWord] {
        var time = start
        var result: [TranscribedWord] = []
        for piece in text.split(separator: " ").map(String.init) {
            result.append(TranscribedWord(text: piece, start: time, end: time + step - 0.05, confidence: 0.9))
            time += step
        }
        return result
    }

    private func quietOptions() -> ProcessingOptions {
        var options = ProcessingOptions.default
        options.identifySpeakers = false
        options.languageRepair = LanguageRepair.Options(isEnabled: false)
        return options
    }

    private func importSource(
        _ store: LibraryStore, seconds: Double = 6, channels: Int = 1, title: String = "Entretien"
    ) throws -> Int64 {
        let source = scratch.appendingPathComponent("\(UUID().uuidString).wav")
        try writeWave(seconds: seconds, channels: channels, to: source)
        let inserted = try store.insert(
            Recording(sourcePath: source.path, title: title, fileFormat: "wav"))
        return try XCTUnwrap(inserted.id)
    }

    private func bonjourEngine() -> ScriptedTranscriptionEngine {
        ScriptedTranscriptionEngine(
            output: TranscriptionOutput(
                text: "bonjour", words: words("bonjour tout le monde", from: 0.5), language: "fr"))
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

    // MARK: D1-06, D3-04 · un retraitement suit la piste, les canaux et le traitement du son

    func testReprocessExtractsAgainWhenChannelsChange() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store, channels: 2)
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]))

        try await pipeline.process(recordingId: id, options: quietOptions()) { _ in }
        let first = try XCTUnwrap(store.recording(id: id)?.normalizedAudioURL)
        XCTAssertEqual(AudioNormalizer.channelCount(of: first), 1)

        // « Piste et canaux » : l'utilisateur choisit une source par canal, puis relance.
        var row = try XCTUnwrap(store.recording(id: id))
        row.channelMode = .separatedSources
        try store.update(row)
        try await pipeline.process(recordingId: id, options: quietOptions()) { _ in }

        let second = try XCTUnwrap(store.recording(id: id)?.normalizedAudioURL)
        XCTAssertEqual(
            AudioNormalizer.channelCount(of: second), 2,
            "l'audio mono du premier passage resservait, et la diarisation par canal ne pouvait jamais s'appliquer")
    }

    func testReprocessExtractsTheNewlyChosenTrack() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store)
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]))
        try await pipeline.process(recordingId: id, options: quietOptions()) { _ in }

        // La source n'a qu'une piste : demander la seconde doit tenter l'extraction, donc
        // échouer, au lieu de reprendre en silence l'audio de la première.
        var row = try XCTUnwrap(store.recording(id: id))
        row.audioTrackIndex = 1
        try store.update(row)
        do {
            try await pipeline.process(recordingId: id, options: quietOptions()) { _ in }
            XCTFail("l'audio de l'ancienne piste a été repris")
        } catch {}
    }

    func testReprocessExtractsTheNewTrackForAudioProcessedBeforeTheFix() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store)
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]))
        try await pipeline.process(recordingId: id, options: quietOptions()) { _ in }
        // Un enregistrement traité par une version qui effaçait tous les points de reprise.
        try store.clearCheckpoints(recordingId: id)

        var row = try XCTUnwrap(store.recording(id: id))
        row.audioTrackIndex = 1
        try store.update(row)
        do {
            try await pipeline.process(recordingId: id, options: quietOptions()) { _ in }
            XCTFail("sans point de reprise, une piste choisie restait sans effet")
        } catch {}
    }

    func testReprocessAppliesAndRemovesAudioEnhancement() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store)
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]))

        try await pipeline.process(recordingId: id, options: quietOptions()) { _ in }
        XCTAssertTrue(try XCTUnwrap(store.recording(id: id)?.normalizedAudioPath).hasSuffix("audio-16k.wav"))

        var enhanced = quietOptions()
        enhanced.enhancement = AudioEnhancement.Options(normalizeLoudness: true)
        try await pipeline.process(recordingId: id, options: enhanced) { _ in }
        let treated = try XCTUnwrap(store.recording(id: id)?.normalizedAudioPath)
        XCTAssertTrue(
            treated.hasSuffix("audio-16k-traite.wav"),
            "activer la mise à niveau puis retraiter reprenait l'audio non traité")

        try await pipeline.process(recordingId: id, options: quietOptions()) { _ in }
        XCTAssertTrue(try XCTUnwrap(store.recording(id: id)?.normalizedAudioPath).hasSuffix("audio-16k.wav"))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: treated),
            "le dérivé traité qui ne sert plus pèserait autant que l'audio")
    }

    func testFailedEnhancementIsReportedAndRetried() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store)
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]))

        // Un dossier verrouillé à la place du fichier traité : l'écriture échoue.
        let directory = workspace.directory(forRecording: id)
        let blocker = directory.appendingPathComponent("audio-16k-traite.wav", isDirectory: true)
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: blocker.appendingPathComponent("verrou"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: blocker.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocker.path)
        }

        var options = quietOptions()
        options.enhancement = AudioEnhancement.Options(normalizeLoudness: true)
        let report = try await pipeline.process(recordingId: id, options: options) { _ in }
        XCTAssertEqual(
            report.warnings.map(\.kind), [.audioEnhancement],
            "un traitement du son en échec passait sans un mot, et l'option paraissait inefficace")
        XCTAssertEqual(try store.recording(id: id)?.status, .done)

        // Le verrou levé, la reprise suivante retente le traitement demandé.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocker.path)
        try FileManager.default.removeItem(at: blocker)
        let retry = try await pipeline.process(recordingId: id, options: options) { _ in }
        XCTAssertTrue(retry.warnings.isEmpty)
        XCTAssertTrue(try XCTUnwrap(store.recording(id: id)?.normalizedAudioPath).hasSuffix("audio-16k-traite.wav"))
    }

    func testLeftoverCompactedAudioIsDeleted() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store)
        let leftover = workspace.directory(forRecording: id).appendingPathComponent("audio-speech.wav")
        try FileManager.default.createDirectory(
            at: leftover.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("ancien".utf8).write(to: leftover)

        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]))
        try await pipeline.process(recordingId: id, options: quietOptions()) { _ in }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: leftover.path),
            "l'audio compacté restait jusqu'à la suppression de l'enregistrement, 90 Mo par heure")
    }
}

extension ProcessingRegressionTests {

    // MARK: D3-12, D4-18, D4-03 · relance de la diarisation seule

    private func processedWithTwoSpeakers(
        _ store: LibraryStore, _ workspace: Workspace, channels: Int = 1
    ) async throws -> Int64 {
        let id = try importSource(store, seconds: 8, channels: channels)
        let transcription = ScriptedTranscriptionEngine(
            output: TranscriptionOutput(
                text: "",
                words: words("Bonjour Claire.", from: 0.2) + words("Bonjour Paul.", from: 4.2),
                language: "fr"))
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: transcription,
            diarizationEngine: ScriptedDiarizationEngine(segments: [
                DiarizedSegment(speakerLabel: "S1", start: 0, end: 3.9),
                DiarizedSegment(speakerLabel: "S2", start: 4.0, end: 8),
            ]))
        try await pipeline.process(recordingId: id, options: quietOptions()) { _ in }
        return id
    }

    func testRediarizationKeepsTheNamesOfMatchingSpeakers() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try await processedWithTwoSpeakers(store, workspace)
        let document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let paul = try XCTUnwrap(document.speakers.first { $0.engineLabel == "S2" }?.id)
        try SpeakerOperations(store: store).rename(speakerId: paul, to: "Paul")

        // La nouvelle diarisation étiquette autrement, et inverse l'ordre des étiquettes.
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: ScriptedTranscriptionEngine(failure: TranscriberError.invalidOperation("pas d'ASR")),
            diarizationEngine: ScriptedDiarizationEngine(segments: [
                DiarizedSegment(speakerLabel: "S9", start: 0, end: 3.9),
                DiarizedSegment(speakerLabel: "S3", start: 4.0, end: 8),
            ]))
        try await pipeline.rediarize(recordingId: id, options: quietOptions()) { _ in }

        let after = try XCTUnwrap(store.loadDocument(recordingId: id))
        let named = after.speakers.filter(\.isNamed)
        XCTAssertEqual(named.map(\.displayName), ["Paul"], "le nom choisi disparaissait à chaque relance")
        XCTAssertEqual(named.first?.engineLabel, "S3")
        let paulSegment = try XCTUnwrap(after.segments.first { $0.text.contains("Paul") })
        XCTAssertEqual(after.speaker(id: paulSegment.speakerId)?.displayName, "Paul")
        XCTAssertEqual(after.recording.status, .done)
    }

    func testRediarizationStoresTheChosenThresholdAndSpeakerCount() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try await processedWithTwoSpeakers(store, workspace)
        // Un nombre de locuteurs imposé un jour ne doit pas l'emporter sur « automatique ».
        var row = try XCTUnwrap(store.recording(id: id))
        row.forcedSpeakerCount = 3
        try store.update(row)

        let diarization = SequenceDiarizationEngine(responses: [[
            DiarizedSegment(speakerLabel: "S1", start: 0, end: 8)
        ]])
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: diarization)
        var choice = quietOptions().diarization
        choice.clusteringThreshold = 0.42
        choice.numberOfSpeakers = nil
        try await pipeline.rediarize(recordingId: id, options: quietOptions(), choice: choice) { _ in }

        let received = await diarization.receivedOptions
        XCTAssertEqual(received.first?.numberOfSpeakers, nil)
        XCTAssertEqual(received.first?.clusteringThreshold, 0.42)
        let stored = try XCTUnwrap(store.recording(id: id))
        XCTAssertEqual(stored.clusteringThreshold, 0.42, "la feuille se rouvrait sur le réglage général")
        XCTAssertNil(stored.forcedSpeakerCount)
    }

    func testRediarizationDiarizesEachChannelOfSeparatedSources() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store, seconds: 8, channels: 2)
        var row = try XCTUnwrap(store.recording(id: id))
        row.channelMode = .separatedSources
        try store.update(row)
        let first = TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: ScriptedTranscriptionEngine(
                output: TranscriptionOutput(text: "", words: words("Bonjour à tous", from: 0.5), language: "fr")),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 4)]))
        try await first.process(recordingId: id, options: quietOptions()) { _ in }

        let diarization = SequenceDiarizationEngine(responses: [[
            DiarizedSegment(speakerLabel: "S1", start: 0, end: 4)
        ]])
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: diarization)
        try await pipeline.rediarize(recordingId: id, options: quietOptions()) { _ in }

        let channels = await diarization.receivedChannelCounts
        XCTAssertEqual(channels, [1, 1], "la relance mélangeait les voies au lieu de les diariser une à une")
        let labels = try XCTUnwrap(store.loadDocument(recordingId: id)).speakers.map(\.engineLabel)
        XCTAssertTrue(labels.allSatisfy { $0.contains(" · ") }, "les étiquettes de source disparaissaient")
    }

    func testRediarizationRunsThroughTheQueueWithProgress() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try await processedWithTwoSpeakers(store, workspace)
        let gate = GateDiarizationEngine()
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: gate)
        let queue = JobQueue(pipeline: pipeline, store: store)

        let accepted = await queue.enqueueRediarization(
            recordingId: id, title: "Entretien", options: quietOptions())
        XCTAssertTrue(accepted)
        try await waitUntil { await gate.started == 1 }
        let running = await queue.snapshot.first
        XCTAssertEqual(running?.kind, .rediarization)
        guard case .running = running?.state else { return XCTFail("la relance doit apparaître dans la file") }
        let concurrent = await queue.enqueue(recordingId: id, title: "Entretien", options: quietOptions())
        XCTAssertFalse(concurrent, "un retraitement simultané du même fichier doit être refusé")
        // La transcription en place reste « terminée » pendant la relance.
        XCTAssertEqual(try store.recording(id: id)?.status, .done)

        await gate.letThrough()
        try await waitUntil { await queue.snapshot.first?.state == .done }
    }

    // MARK: G3-01, D3-18 · aucune parole, un seul locuteur

    func testMemoWithoutDiarizedSpeechGetsASingleSpeaker() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store, seconds: 3)
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: ScriptedTranscriptionEngine(
                output: TranscriptionOutput(
                    text: "Sundarban on julistettu.", words: words("Sundarban on julistettu.", from: 0.3),
                    language: "fi")),
            diarizationEngine: ScriptedDiarizationEngine(segments: []))
        try await pipeline.process(recordingId: id, options: quietOptions()) { _ in }

        let document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(document.recording.status, .done, "un mémo de trois secondes finissait en échec")
        XCTAssertEqual(document.speakers.count, 1)
        XCTAssertEqual(document.segments.map(\.text), ["Sundarban on julistettu."])
        XCTAssertNotNil(document.segments.first?.speakerId)
    }

    func testSilentFileEndsWithoutSpeechRatherThanFailedOrPending() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store, seconds: 3)
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: ScriptedTranscriptionEngine(output: TranscriptionOutput(text: "", words: [])),
            diarizationEngine: ScriptedDiarizationEngine(segments: []))
        let report = try await pipeline.process(recordingId: id, options: quietOptions()) { _ in }

        XCTAssertTrue(report.foundNoSpeech)
        let recording = try XCTUnwrap(store.recording(id: id))
        XCTAssertEqual(recording.status, .noSpeech)
        XCTAssertNil(recording.errorMessage)
        XCTAssertTrue(try XCTUnwrap(store.loadDocument(recordingId: id)).segments.isEmpty)
    }

    func testDiarizerNoSpeechErrorIsNotAFailure() {
        XCTAssertTrue(FluidDiarizationEngine.meansNoSpeech(OfflineDiarizationError.noSpeechDetected))
        XCTAssertFalse(FluidDiarizationEngine.meansNoSpeech(OfflineDiarizationError.processingFailed("x")))
        XCTAssertFalse(FluidDiarizationEngine.meansNoSpeech(TranscriberError.cancelled))
    }

    // MARK: D3-08, D4-19, D4-05 · réglages du diariseur

    func testMinimumTurnLengthReachesTheFloorTheDiarizerApplies() {
        let config = FluidDiarizationEngine.makeConfig(from: DiarizationOptions(minDurationOn: 0.3))
        XCTAssertEqual(config.segmentation.minDurationOn, 0.3)
        XCTAssertEqual(
            config.embedding.minSegmentDurationSeconds, 0.3,
            "le diariseur prend le plus grand des deux planchers : celui d'une seconde rendait le curseur inerte")
        XCTAssertEqual(DiarizationOptions().minDurationOn, 0.5)
    }

    func testDiarizerKeepsOverlapsForTheOverlapMarks() {
        let config = FluidDiarizationEngine.makeConfig(from: .default)
        XCTAssertFalse(
            config.postProcessing.exclusiveSegments,
            "aplatis dans le diariseur, les tours ne laissaient jamais rien à marquer « voix superposées »")
    }

    func testOverlappingTurnsAreFlattenedForWordsButMarkedAsOverlap() {
        let raw = [
            DiarizedSegment(speakerLabel: "S1", start: 0, end: 6),
            DiarizedSegment(speakerLabel: "S2", start: 5, end: 9),
            DiarizedSegment(speakerLabel: "S1", start: 6.2, end: 6.6),
        ]
        let exclusive = TranscriptMerger.exclusiveTurns(raw, minimumDuration: 0.5)
        XCTAssertEqual(exclusive.map(\.speakerLabel), ["S1", "S2"])
        XCTAssertEqual(exclusive[1].start, 6, accuracy: 0.0001)

        let words = words("un deux trois quatre cinq six", from: 3.6, step: 0.5)
        let merged = TranscriptMerger.merge(words: words, diarization: exclusive, overlapTurns: raw)
        XCTAssertTrue(merged.contains { $0.hasOverlap }, "le passage où deux voix parlent doit être signalé")
    }

    // MARK: D11-02, G3-07, G3-08 · fusion des mots

    func testQuestionMarkStaysWithTheQuestion() {
        let words = [
            TranscribedWord(text: "jardinage", start: 47.92, end: 48.88),
            TranscribedWord(text: "?", start: 48.88, end: 49.36),
            TranscribedWord(text: "Une", start: 49.36, end: 49.68),
            TranscribedWord(text: "quarantaine.", start: 49.7, end: 50.3),
        ]
        let turns = [
            DiarizedSegment(speakerLabel: "A", start: 47.5, end: 48.9),
            DiarizedSegment(speakerLabel: "B", start: 48.9, end: 50.5),
        ]
        let merged = TranscriptMerger.merge(words: words, diarization: turns)
        XCTAssertEqual(merged.map(\.speakerLabel), ["A", "B"])
        XCTAssertEqual(merged.first?.text, "jardinage\u{202F}?")
        XCTAssertEqual(merged.last?.text, "Une quarantaine.", "la réponse s'ouvrait par le « ? » de la question")
    }

    func testOpeningGuillemetGoesWithTheFollowingWord() {
        let words = [
            TranscribedWord(text: "fini.", start: 0, end: 0.5),
            TranscribedWord(text: "«", start: 0.55, end: 0.6),
            TranscribedWord(text: "Bonjour", start: 0.6, end: 1.0),
        ]
        let turns = [
            DiarizedSegment(speakerLabel: "A", start: 0, end: 0.58),
            DiarizedSegment(speakerLabel: "B", start: 0.58, end: 2),
        ]
        let merged = TranscriptMerger.merge(words: words, diarization: turns)
        XCTAssertEqual(merged.last?.text, "«Bonjour")
        XCTAssertEqual(merged.last?.speakerLabel, "B")
    }

    func testShortPauseInsideASentenceDoesNotSplitTheSegment() {
        let first = words("Nous avons", from: 0)
        let second = words("décidé de partir.", from: first.last!.end + 1.5)
        let third = words("Ensuite tout va bien.", from: second.last!.end + 1.5)
        let turns = [DiarizedSegment(speakerLabel: "S1", start: 0, end: third.last!.end)]
        let merged = TranscriptMerger.merge(words: first + second + third, diarization: turns)
        XCTAssertEqual(
            merged.map(\.text), ["Nous avons décidé de partir.", "Ensuite tout va bien."],
            "une pause hésitante coupait la phrase en deux paragraphes")
    }

    func testLongSegmentIsCutAfterTheLastFullSentence() {
        var text: [String] = []
        for index in 0..<12 { text.append("Phrase numéro \(index) bien finie.") }
        text.append("Et voici une phrase qui ne finit pas encore et qui continue longtemps sans s'arrêter jamais")
        let all = words(text.joined(separator: " "), from: 0, step: 0.25)
        let turns = [DiarizedSegment(speakerLabel: "S1", start: 0, end: all.last!.end)]
        let merged = TranscriptMerger.merge(words: all, diarization: turns)
        XCTAssertFalse(merged.contains(where: \.isInaudible))
        XCTAssertGreaterThan(merged.count, 1)
        XCTAssertTrue(
            merged.dropLast().allSatisfy { TranscriptMerger.endsSentence($0.text) },
            "la limite de longueur coupait au mot qui débordait, au milieu d'une phrase")
    }

    func testSpeechLostAtTheEndOfATurnIsMarkedInaudible() {
        let words = words("Quelques mots seulement.", from: 0.2)
        let turns = [DiarizedSegment(speakerLabel: "S1", start: 0, end: 8)]
        let merged = TranscriptMerger.merge(words: words, diarization: turns)
        let marks = merged.filter(\.isInaudible)
        XCTAssertEqual(marks.count, 1, "six secondes de parole sans mot disparaissaient sans trace")
        XCTAssertEqual(marks.first?.end ?? 0, 8, accuracy: 0.0001)
        XCTAssertEqual(merged.first?.text, "Quelques mots seulement.")
    }

    // MARK: D3-07, D3-16, D3-17, D5-14 · file de traitement

    func testQueueSurvivesARestartAndOffersEveryUnfinishedFile() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let ids = try (0..<3).map { try importSource(store, title: "Fichier \($0)") }
        let gate = GateDiarizationEngine()
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: gate)
        let queue = JobQueue(pipeline: pipeline, store: store)
        for (index, id) in ids.enumerated() {
            await queue.enqueue(recordingId: id, title: "Fichier \(index)", options: quietOptions())
        }
        try await waitUntil { await gate.started == 1 }

        // L'application est quittée : une file neuve, et ce que la base en a gardé.
        let interrupted = try JobQueue.interruptedJobs(in: store)
        XCTAssertEqual(interrupted.map(\.recordingId), ids, "seul le fichier en cours était proposé")
        XCTAssertEqual(interrupted.map(\.wasRunning), [true, false, false])
        XCTAssertNotNil(interrupted.last?.options)

        try JobQueue.dismissInterruptedJobs(ids, in: store)
        XCTAssertTrue(try JobQueue.interruptedJobs(in: store).isEmpty)
        XCTAssertEqual(try store.recording(id: ids[0])?.status, .pending)
        await queue.cancelAll()
        await gate.letThrough()
    }

    func testMovingAFileDownKeepsWhereItWasDropped() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let ids = try (0..<4).map { try importSource(store, title: "F\($0)") }
        let gate = GateDiarizationEngine()
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: gate)
        let queue = JobQueue(pipeline: pipeline, store: store)
        for id in ids { await queue.enqueue(recordingId: id, title: "F", options: quietOptions()) }
        try await waitUntil { await gate.started == 1 }

        // File A (en cours), B, C, D : B déposé entre C et D, destination 3 avant retrait.
        await queue.move(recordingId: ids[1], to: 3)
        let order = await queue.snapshot.map(\.recordingId)
        XCTAssertEqual(order, [ids[0], ids[2], ids[1], ids[3]], "le fichier descendu tombait un rang trop bas")
        await queue.cancelAll()
        await gate.letThrough()
    }

    func testDeletedRecordingsLeaveTheQueueWithoutAnnouncingAFailure() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let running = try importSource(store, title: "En cours")
        let waiting = try importSource(store, title: "En attente")
        let gate = GateDiarizationEngine()
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: gate)
        let queue = JobQueue(pipeline: pipeline, store: store)
        // Toutes les publications, celles que l'application lit pour notifier : la liste
        // finale, vide, ne dit rien de ce qui a été annoncé en chemin.
        let stream = await queue.events()
        let collector = Task { () -> [[JobItem]] in
            var publications: [[JobItem]] = []
            for await items in stream {
                publications.append(items)
                if items.isEmpty, publications.contains(where: { !$0.isEmpty }) { break }
            }
            return publications
        }
        await queue.enqueue(recordingId: running, title: "En cours", options: quietOptions())
        await queue.enqueue(recordingId: waiting, title: "En attente", options: quietOptions())
        try await waitUntil { await gate.started == 1 }

        // Suppression des deux sans prévenir la file, comme le faisait l'application.
        try store.deleteRecording(id: waiting, workspace: workspace)
        try store.deleteRecording(id: running, workspace: workspace)
        await gate.letThrough()
        try await waitUntil { await queue.snapshot.isEmpty }
        collector.cancel()
        let publications = await collector.value

        var reducer = JobNoticeReducer()
        let notices = publications.flatMap { reducer.notices(for: $0) }
        XCTAssertTrue(notices.isEmpty, "un fichier supprimé ne doit pas finir en « échec de la transcription »")
        let failed = publications.joined().filter { item in
            if case .failed = item.state { return true }
            return false
        }
        XCTAssertTrue(failed.isEmpty, "la file a publié un échec pour \(failed.map(\.title))")
    }

    func testRemovingARecordingCancelsItsRunningJob() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store)
        let gate = GateDiarizationEngine()
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: gate)
        let queue = JobQueue(pipeline: pipeline, store: store)
        await queue.enqueue(recordingId: id, title: "Entretien", options: quietOptions())
        try await waitUntil { await gate.started == 1 }

        await queue.remove(recordingIds: [id])
        await gate.letThrough()
        try await waitUntil { await queue.snapshot.isEmpty }
        XCTAssertTrue(try JobQueue.interruptedJobs(in: store).isEmpty)
    }

    // MARK: D7-04, D7-06 · export automatique de la note

    func testExportWarningArrivesWithTheFinishedJob() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store)
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]))
        let queue = JobQueue(pipeline: pipeline, store: store)
        var options = quietOptions()
        options.noteExport = NoteExporter.Settings(
            isEnabled: true, folderPath: scratch.appendingPathComponent("coffre-déplacé").path)
        await queue.enqueue(recordingId: id, title: "Entretien", options: options)
        try await waitUntil { await queue.snapshot.first?.state.isFinished == true }

        let first = await queue.snapshot.first
        let item = try XCTUnwrap(first)
        XCTAssertEqual(item.state, .done)
        XCTAssertEqual(
            item.warnings.map(\.kind), [.noteExport],
            "l'alerte d'export passait par une progression que la fin du travail pouvait devancer")
    }

    func testRenamingRewritesTheExportedNote() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store, title: "Capture 2026-10-02 10.12.03")
        let folder = scratch.appendingPathComponent("Notes", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let settings = NoteExporter.Settings(isEnabled: true, folderPath: folder.path)
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]))
        var options = quietOptions()
        options.noteExport = settings
        try await pipeline.process(recordingId: id, options: options) { _ in }
        let first = try XCTUnwrap(store.recording(id: id)?.exportedNotePath)

        var row = try XCTUnwrap(store.recording(id: id))
        row.title = "Réunion budget"
        try store.update(row)
        let written = try XCTUnwrap(try pipeline.reexportNote(recordingId: id, settings: settings))

        XCTAssertTrue(written.lastPathComponent.contains("Réunion budget"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: first), "renommer laissait la note sous l'ancien nom")
        XCTAssertEqual(try store.recording(id: id)?.exportedNotePath, written.path)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
    }

    // MARK: G2-06, G2-07 · préparation des modèles et avancement

    func testModelPreparationIsAnnouncedInsteadOfAFrozenBar() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store)
        let diarization = SequenceDiarizationEngine(
            responses: [[DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]], startsPrepared: false)
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: diarization)
        let seen = PipelineActivityLog()
        try await pipeline.process(recordingId: id, options: quietOptions()) { seen.record($0.activity) }

        XCTAssertTrue(seen.contains(.preparingModels))
        let prepared = await diarization.prepareCalls
        XCTAssertEqual(prepared, 1)
    }

    func testProgressBurstsAreThrottledBeforeReachingObservers() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store)
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: LanguageRecordingEngine(
                output: TranscriptionOutput(text: "bonjour", words: words("bonjour", from: 0.5), language: "fr"),
                progressBurst: 20_000),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]))
        let queue = JobQueue(pipeline: pipeline, store: store)
        let stream = await queue.events()
        let collector = Task { () -> Int in
            var publications = 0
            for await items in stream {
                publications += 1
                if items.first?.state.isFinished == true { break }
            }
            return publications
        }
        await queue.enqueue(recordingId: id, title: "Entretien", options: quietOptions())
        let publications = await collector.value
        XCTAssertLessThan(
            publications, 200,
            "chaque avancement republiait toute la file vers le fil principal : vingt mille en deux secondes")
        let final = await queue.snapshot.first?.state
        XCTAssertEqual(final, .done)
    }
}

/// Relevé thread-safe des activités annoncées par la progression.
final class PipelineActivityLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [PipelineProgress.Activity] = []

    func record(_ activity: PipelineProgress.Activity?) {
        guard let activity else { return }
        lock.lock()
        storage.append(activity)
        lock.unlock()
    }

    func contains(_ activity: PipelineProgress.Activity) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return storage.contains(activity)
    }
}

extension ProcessingRegressionTests {

    // MARK: D4-03 · report des noms, fonction pure

    private func speaker(_ id: Int64, _ label: String, named name: String? = nil, person: Int64? = nil)
        -> TranscriberCore.Speaker
    {
        TranscriberCore.Speaker(
            id: id, recordingId: 1, engineLabel: label, displayName: name ?? "Speaker \(id)",
            isNamed: name != nil, personId: person, colorIndex: Int(id))
    }

    private func segment(_ speakerId: Int64?, _ start: Double, _ end: Double) -> Segment {
        Segment(recordingId: 1, speakerId: speakerId, start: start, end: end, text: "texte")
    }

    func testCarryOverGivesANameToOneSpeakerOnlyWhenTheNewDiarizationSplitsIt() {
        let previous = [speaker(1, "S1", named: "Alice"), speaker(2, "S2")]
        let segments = [segment(1, 0, 10), segment(2, 10, 20)]
        let turns = [
            DiarizedSegment(speakerLabel: "X", start: 0, end: 6),
            DiarizedSegment(speakerLabel: "Y", start: 6, end: 10),
            DiarizedSegment(speakerLabel: "Z", start: 10, end: 20),
        ]
        let carried = SpeakerCarryOver.identities(
            previousSpeakers: previous, previousSegments: segments, newTurns: turns)
        XCTAssertEqual(carried.keys.sorted(), ["X"], "un nom ne doit jamais se retrouver sur deux personnes")
        XCTAssertEqual(carried["X"]?.displayName, "Alice")
    }

    func testCarryOverTransfersTheLinkToAPersonWithoutFreezingADefaultName() {
        let previous = [speaker(1, "S1", person: 7), speaker(2, "S2")]
        let segments = [segment(1, 0, 10), segment(2, 10, 20)]
        let turns = [
            DiarizedSegment(speakerLabel: "A", start: 0, end: 10),
            DiarizedSegment(speakerLabel: "B", start: 10, end: 20),
        ]
        let carried = SpeakerCarryOver.identities(
            previousSpeakers: previous, previousSegments: segments, newTurns: turns)
        XCTAssertEqual(carried["A"]?.personId, 7)
        XCTAssertNil(carried["A"]?.displayName, "une étiquette par défaut figée ne suivrait plus la langue")
        XCTAssertNil(carried["B"], "un locuteur anonyme n'a rien à transmettre")
    }

    // MARK: D11-14, G3-09 · locuteurs brefs proposés à la fusion

    func testBriefSpeakerIsSuggestedForMergingIntoTheClosestVoice() {
        var ghost = speaker(3, "S3")
        ghost.embeddingVector = [1, 0.4, 0]
        var host = speaker(2, "S2")
        host.embeddingVector = [1, 0.5, 0]
        var guest = speaker(1, "S1")
        guest.embeddingVector = [0, 0, 1]
        let document = TranscriptDocument(
            recording: Recording(id: 1, sourcePath: "/tmp/noms.wav", title: "Noms", duration: 40),
            speakers: [guest, host, ghost],
            segments: [segment(1, 0, 18), segment(2, 18, 37.5), segment(3, 37.8, 40)])
        let suggestions = SpeakerConsolidation.suggestions(in: document)
        XCTAssertEqual(suggestions.map(\.speakerId), [3], "le court tour final devenait un troisième locuteur")
        XCTAssertEqual(suggestions.first?.targetId, 2)
    }

    func testShortFileWithTwoSpeakersSuggestsKeepingOneVoice() {
        let document = TranscriptDocument(
            recording: Recording(id: 1, sourcePath: "/tmp/memo.wav", title: "Mémo", duration: 7.3),
            speakers: [speaker(1, "S1"), speaker(2, "S2")],
            segments: [segment(1, 0, 4.0), segment(2, 4.1, 7.3)])
        XCTAssertEqual(SpeakerConsolidation.suggestions(in: document).map(\.speakerId), [2])
    }

    func testNamedOrSubstantialSpeakersAreNeverSuggested() {
        let document = TranscriptDocument(
            recording: Recording(id: 1, sourcePath: "/tmp/reunion.wav", title: "Réunion", duration: 600),
            speakers: [speaker(1, "S1"), speaker(2, "S2"), speaker(3, "S3", named: "Claire")],
            segments: [segment(1, 0, 300), segment(2, 300, 590), segment(3, 590, 592)])
        XCTAssertTrue(SpeakerConsolidation.suggestions(in: document).isEmpty)
    }
}

// MARK: - G2-01, G2-02 · traitement en flux

/// Débruitage tel qu'il était avant d'être écrit en flux, gardé comme référence : le
/// traitement par blocs doit rendre le même signal.
enum ReferenceAudio {
    static func denoise(_ samples: [Float], strength: Float = 1.4, frameSize: Int = 1024) -> [Float] {
        let hop = frameSize / 2
        guard samples.count > frameSize * 4 else { return samples }
        let log2n = vDSP_Length(log2(Float(frameSize)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return samples }
        defer { vDSP_destroy_fftsetup(setup) }

        let halfSize = frameSize / 2
        var window = [Float](repeating: 0, count: frameSize)
        vDSP_hann_window(&window, vDSP_Length(frameSize), Int32(vDSP_HANN_DENORM))
        let frameCount = (samples.count - frameSize) / hop + 1
        var windowed = [Float](repeating: 0, count: frameSize)
        var real = [Float](repeating: 0, count: halfSize)
        var imaginary = [Float](repeating: 0, count: halfSize)
        var amplitudes = [Float](repeating: 0, count: halfSize)

        func analyse(_ frame: Int) {
            let offset = frame * hop
            samples.withUnsafeBufferPointer { input in
                vDSP_vmul(input.baseAddress! + offset, 1, window, 1, &windowed, 1, vDSP_Length(frameSize))
            }
            real.withUnsafeMutableBufferPointer { realPointer in
                imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                    var split = DSPSplitComplex(
                        realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                    windowed.withUnsafeBufferPointer { input in
                        input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfSize) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(halfSize))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &amplitudes, 1, vDSP_Length(halfSize))
                }
            }
        }

        var frameEnergy = [Float](repeating: 0, count: frameCount)
        for frame in 0..<frameCount {
            analyse(frame)
            frameEnergy[frame] = amplitudes.reduce(0, +)
        }
        let quietCount = max(1, frameCount / 10)
        let quietFrames = frameEnergy.enumerated().sorted { $0.element < $1.element }
            .prefix(quietCount).map(\.offset)
        var noiseProfile = [Float](repeating: 0, count: halfSize)
        for frame in quietFrames {
            analyse(frame)
            for bin in 0..<halfSize { noiseProfile[bin] += amplitudes[bin] }
        }
        let inverse = 1 / Float(quietFrames.count)
        for bin in 0..<halfSize { noiseProfile[bin] *= inverse }

        var output = [Float](repeating: 0, count: samples.count)
        var reconstructed = [Float](repeating: 0, count: frameSize)
        for frame in 0..<frameCount {
            analyse(frame)
            for bin in 0..<halfSize {
                let original = amplitudes[bin]
                let cleaned = original - strength * noiseProfile[bin]
                let kept = max(cleaned, 0.08 * original)
                let ratio = original > 0 ? kept / original : 0
                real[bin] *= ratio
                imaginary[bin] *= ratio
            }
            real.withUnsafeMutableBufferPointer { realPointer in
                imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                    var split = DSPSplitComplex(
                        realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
                    reconstructed.withUnsafeMutableBufferPointer { out in
                        out.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfSize) {
                            vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(halfSize))
                        }
                    }
                }
            }
            var scale = 1 / Float(frameSize)
            vDSP_vsmul(reconstructed, 1, &scale, &reconstructed, 1, vDSP_Length(frameSize))
            vDSP_vmul(reconstructed, 1, window, 1, &reconstructed, 1, vDSP_Length(frameSize))
            let offset = frame * hop
            for index in 0..<frameSize where offset + index < output.count {
                output[offset + index] += reconstructed[index]
            }
        }
        var overlapSquares = [Float](repeating: 0, count: hop)
        for index in 0..<hop {
            overlapSquares[index] = window[index + hop] * window[index + hop] + window[index] * window[index]
        }
        let lastOffset = (frameCount - 1) * hop
        let covered = min(lastOffset + frameSize, output.count)
        for index in 0..<covered {
            let normalisation: Float
            if index < hop {
                normalisation = window[index] * window[index]
            } else if index < lastOffset + hop {
                normalisation = overlapSquares[index % hop]
            } else {
                let position = index - lastOffset
                normalisation = window[position] * window[position]
            }
            if normalisation > 0.0001 { output[index] /= normalisation }
        }
        if covered < samples.count {
            output.replaceSubrange(covered..<samples.count, with: samples[covered..<samples.count])
        }
        return output
    }
}

extension ProcessingRegressionTests {

    /// Signal reproductible : bouffées de voix synthétique sur un bruit de fond.
    private func noisySignal(count: Int, seed: UInt64) -> [Float] {
        var state = seed
        return (0..<count).map { index in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let noise = Float(Int64(bitPattern: state >> 11) % 2001 - 1000) / 1000 * 0.01
            let burst = (index / 8000) % 3 == 0 ? Float(0.2 * sin(Double(index) / 9)) : 0
            return noise + burst
        }
    }

    private func writeChannels(_ channels: [[Float]], to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: channels.count, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16000,
            channels: AVAudioChannelCount(channels.count), interleaved: false)!
        let file = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(channels[0].count)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for (index, samples) in channels.enumerated() {
            for frame in 0..<Int(frames) { buffer.floatChannelData![index][frame] = samples[frame] }
        }
        try file.write(from: buffer)
    }

    func testStreamedDenoiseMatchesTheFormerInMemoryAlgorithm() {
        let signal = noisySignal(count: 16000 * 20, seed: 7)
        let reference = ReferenceAudio.denoise(signal)
        let streamed = AudioEnhancement.spectralDenoise(signal)
        XCTAssertEqual(streamed.count, reference.count)
        let gap = zip(streamed, reference).map { abs($0 - $1) }.max() ?? 1
        XCTAssertLessThan(gap, 1e-5, "le traitement par blocs doit rendre le signal d'autrefois")
    }

    func testFileEnhancementIsStreamedWithTheSameResult() throws {
        let left = noisySignal(count: 16000 * 30, seed: 3)
        let right = noisySignal(count: 16000 * 30, seed: 11).map { $0 * 0.4 }
        let source = scratch.appendingPathComponent("deux-voies.wav")
        try writeChannels([left, right], to: source)
        // La référence part des échantillons tels que le fichier 16 bits les a gardés.
        let stored = try AudioNormalizer.loadChannels(source)
        let reference = AudioEnhancement.normalize(
            channels: stored.map { ReferenceAudio.denoise($0) }, targetDb: -16)

        let destination = scratch.appendingPathComponent("traite.wav")
        let produced = try XCTUnwrap(
            AudioEnhancement.process(
                audioURL: source, destination: destination,
                options: AudioEnhancement.Options(normalizeLoudness: true, reduceNoise: true)))
        let result = try AudioNormalizer.loadChannels(produced)

        XCTAssertEqual(result.count, 2, "les deux voies doivent rester séparées")
        for channel in 0..<2 {
            XCTAssertEqual(result[channel].count, reference[channel].count)
            let gap = zip(result[channel], reference[channel]).map { abs($0 - $1) }.max() ?? 1
            XCTAssertLessThan(gap, 2.0 / 32768, "écart supérieur à la quantification 16 bits")
        }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: scratch.path)
            .filter { $0.hasPrefix(".debruitage") }
        XCTAssertTrue(leftovers.isEmpty, "le fichier intermédiaire doit disparaître")
    }

    func testStreamedSpeechIsTheSameAudioAsInMemorySlices() throws {
        let left = noisySignal(count: 16000 * 12, seed: 5)
        let right = noisySignal(count: 16000 * 12, seed: 9)
        let source = scratch.appendingPathComponent("capture.wav")
        try writeChannels([left, right], to: source)
        let mixed = try AudioNormalizer.loadSamples(source)

        let reader = try MonoBlockReader(url: source)
        var streamed: [Float] = []
        var position = 0
        while position < reader.length {
            let block = try reader.read(from: position, count: 5000)
            streamed.append(contentsOf: block)
            position += block.count
        }
        XCTAssertEqual(streamed, mixed, "les voies doivent être mélangées comme au chargement complet")

        let ranges = [(start: 16000, end: 40000), (start: 100_000, end: 160_000)]
        let destination = scratch.appendingPathComponent("parole.wav")
        let spans = try SpeechCompactor.writeSpeech(ranges, from: reader, to: destination)
        XCTAssertEqual(spans.map(\.originalStart), [1, 6.25])
        XCTAssertEqual(spans.map(\.compactStart), [0, 1.5])
        let written = try AudioNormalizer.loadSamples(destination)
        let expected = Array(mixed[16000..<40000]) + Array(mixed[100_000..<160_000])
        XCTAssertEqual(written.count, expected.count)
        let gap = zip(written, expected).map { abs($0 - $1) }.max() ?? 1
        XCTAssertLessThan(gap, 1.0 / 32768)
    }
}

extension ProcessingRegressionTests {

    // MARK: D3-09 · l'annulation atteint le diariseur

    func testStoppedSourceRefusesTheNextWindow() throws {
        let url = scratch.appendingPathComponent("tonalite.wav")
        try writeWave(seconds: 2, to: url)
        let (source, _) = try AudioSourceFactory().makeDiskBackedSource(
            from: url, targetSampleRate: 16000)
        defer { source.cleanup() }
        let stop = StopSignal()
        let guarded = StoppableSampleSource(base: source, stop: stop)
        var window = [Float](repeating: 0, count: 1600)

        try window.withUnsafeMutableBufferPointer {
            try guarded.copySamples(into: $0.baseAddress!, offset: 0, count: 1600)
        }
        XCTAssertTrue(window.contains { $0 != 0 })

        // FluidAudio lit une fenêtre après l'autre dans ses propres tâches : refuser la
        // suivante est le seul moyen de l'interrompre avant la fin de la diarisation.
        stop.raise()
        XCTAssertThrowsError(
            try window.withUnsafeMutableBufferPointer {
                try guarded.copySamples(into: $0.baseAddress!, offset: 1600, count: 1600)
            }
        ) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }
}

// MARK: - Reprises, relances et cycle de vie des moteurs

/// Transcription d'essai qui compte préparations et libérations, et peut retenir une
/// libération pour qu'un travail arrive pendant qu'elle dure.
actor LifecycleTranscriptionEngine: TranscriptionEngine {
    nonisolated let identifier = "asr-cycle"
    nonisolated let displayName = "ASR d'essai (cycle de vie)"

    private let holdsRelease: Bool
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseOpen = false
    private var releasing = false
    private(set) var prepareCalls = 0
    private(set) var releaseCalls = 0
    private(set) var releaseStarted = false
    private(set) var transcribedDuringRelease = false

    init(holdsRelease: Bool = false) {
        self.holdsRelease = holdsRelease
    }

    func prepare() async throws { prepareCalls += 1 }

    func release() async {
        releaseCalls += 1
        releaseStarted = true
        releasing = true
        if holdsRelease, !releaseOpen { await withCheckedContinuation { releaseWaiters.append($0) } }
        releasing = false
    }

    func finishRelease() {
        releaseOpen = true
        for waiter in releaseWaiters { waiter.resume() }
        releaseWaiters.removeAll()
    }

    func transcribe(
        audioURL: URL, language: String?, progress: @Sendable @escaping (Double) -> Void
    ) async throws -> TranscriptionOutput {
        if releasing { transcribedDuringRelease = true }
        progress(1)
        return TranscriptionOutput(
            text: "Bonjour.", words: [TranscribedWord(text: "Bonjour.", start: 0.5, end: 1)],
            language: "fr")
    }

    func transcribeExcerpt(samples: [Float], language: String?) async throws -> TranscriptionOutput {
        TranscriptionOutput(text: "", words: [], language: language)
    }
}

/// Relevé thread-safe de toutes les progressions publiées par un traitement.
final class PipelineProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [PipelineProgress] = []

    func record(_ progress: PipelineProgress) {
        lock.lock()
        storage.append(progress)
        lock.unlock()
    }

    var all: [PipelineProgress] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

extension ProcessingRegressionTests {

    /// Source à deux pistes audio de niveaux distincts : le niveau de l'audio extrait dit
    /// laquelle a servi.
    private func importTwoTrackSource(_ store: LibraryStore, audioTrackIndex: Int) async throws -> Int64 {
        let quiet = scratch.appendingPathComponent("piste-0-\(UUID().uuidString).wav")
        let loud = scratch.appendingPathComponent("piste-1-\(UUID().uuidString).wav")
        try writeWave(seconds: 8, amplitude: 0.05, to: quiet)
        try writeWave(seconds: 8, amplitude: 0.4, to: loud)
        let composition = AVMutableComposition()
        for url in [quiet, loud] {
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            let track = try XCTUnwrap(tracks.first)
            let range = try await track.load(.timeRange)
            let target = try XCTUnwrap(
                composition.addMutableTrack(
                    withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
            try target.insertTimeRange(range, of: track, at: .zero)
        }
        let output = scratch.appendingPathComponent("\(UUID().uuidString).mov")
        let session = try XCTUnwrap(
            AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        session.outputURL = output
        session.outputFileType = .mov
        await session.export()
        XCTAssertEqual(session.status, .completed, "\(String(describing: session.error))")
        var recording = Recording(sourcePath: output.path, title: "Deux pistes", fileFormat: "mov")
        recording.audioTrackIndex = audioTrackIndex
        let inserted = try store.insert(recording)
        let tracks = try await MediaInspector.inspect(output).audioTracks.count
        XCTAssertEqual(tracks, 2)
        return try XCTUnwrap(inserted.id)
    }

    private func rootMeanSquare(of url: URL) throws -> Double {
        let samples = try AudioNormalizer.loadSamples(url)
        guard !samples.isEmpty else { return 0 }
        return (samples.reduce(0) { $0 + Double($1) * Double($1) } / Double(samples.count)).squareRoot()
    }

    private func twoSpeakerPipeline(
        _ store: LibraryStore, _ workspace: Workspace,
        transcription: (any TranscriptionEngine)? = nil, labels: (String, String) = ("S1", "S2")
    ) -> TranscriptionPipeline {
        TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: transcription
                ?? ScriptedTranscriptionEngine(
                    output: TranscriptionOutput(
                        text: "",
                        words: words("Bonjour Claire.", from: 0.2) + words("Bonjour Paul.", from: 4.2),
                        language: "fr")),
            diarizationEngine: ScriptedDiarizationEngine(segments: [
                DiarizedSegment(speakerLabel: labels.0, start: 0, end: 3.9),
                DiarizedSegment(speakerLabel: labels.1, start: 4.0, end: 8),
            ]))
    }

    private func namePaul(_ store: LibraryStore, _ id: Int64) throws {
        let document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let paul = try XCTUnwrap(
            document.speakers.first { speaker in
                document.segments.contains { $0.speakerId == speaker.id && $0.text.contains("Paul") }
            }?.id)
        _ = try SpeakerOperations(store: store).rename(speakerId: paul, to: "Paul")
    }

    private func namedSpeakers(_ store: LibraryStore, _ id: Int64) throws -> [String] {
        try XCTUnwrap(store.loadDocument(recordingId: id)).speakers.filter(\.isNamed).map(\.displayName)
    }

    // MARK: D1-06, D4-03 · audio d'une version antérieure, source à plusieurs pistes

    func testRediarizingLegacyMultiTrackAudioKeepsTheTextAndTheNames() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try await importTwoTrackSource(store, audioTrackIndex: 1)
        try await twoSpeakerPipeline(store, workspace).process(recordingId: id, options: quietOptions()) { _ in }
        try namePaul(store, id)
        // Traité par une version qui effaçait tous les points de reprise.
        try store.clearCheckpoints(recordingId: id)

        let pipeline = twoSpeakerPipeline(
            store, workspace,
            transcription: ScriptedTranscriptionEngine(failure: TranscriberError.invalidOperation("pas d'ASR")),
            labels: ("S7", "S8"))
        try await pipeline.rediarize(recordingId: id, options: quietOptions()) { _ in }

        XCTAssertEqual(
            try namedSpeakers(store, id), ["Paul"],
            "sans point de reprise, la seconde piste faisait refaire le texte et perdre les noms")
    }

    func testReprocessingLegacyAudioExtractsTheFirstTrackAgainWhenChosen() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try await importTwoTrackSource(store, audioTrackIndex: 1)
        try await twoSpeakerPipeline(store, workspace).process(recordingId: id, options: quietOptions()) { _ in }
        let loud = try rootMeanSquare(of: XCTUnwrap(store.recording(id: id)?.normalizedAudioURL))
        XCTAssertGreaterThan(loud, 0.2)
        try store.clearCheckpoints(recordingId: id)

        var row = try XCTUnwrap(store.recording(id: id))
        row.audioTrackIndex = 0
        try store.update(row)
        try await twoSpeakerPipeline(store, workspace).process(recordingId: id, options: quietOptions()) { _ in }

        let level = try rootMeanSquare(of: XCTUnwrap(store.recording(id: id)?.normalizedAudioURL))
        XCTAssertLessThan(level, 0.1, "revenir à la première piste reprenait l'audio de la seconde")
    }

    func testReprocessingLegacyAudioOfTheSameTrackKeepsTheNames() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try await importTwoTrackSource(store, audioTrackIndex: 1)
        try await twoSpeakerPipeline(store, workspace).process(recordingId: id, options: quietOptions()) { _ in }
        try namePaul(store, id)
        try store.clearCheckpoints(recordingId: id)

        try await twoSpeakerPipeline(store, workspace, labels: ("S7", "S8"))
            .process(recordingId: id, options: quietOptions()) { _ in }

        XCTAssertEqual(
            try namedSpeakers(store, id), ["Paul"],
            "la piste, inchangée, passait pour changée faute de point de reprise")
    }

    // MARK: D4-18 · seuls les choix propres au fichier lui sont inscrits

    func testRediarizationFromTheMenuFollowsTheRecordingAndWritesNothing() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try await processedWithTwoSpeakers(store, workspace)
        var row = try XCTUnwrap(store.recording(id: id))
        row.clusteringThreshold = 0.42
        row.forcedSpeakerCount = 3
        try store.update(row)

        let diarization = SequenceDiarizationEngine(responses: [[
            DiarizedSegment(speakerLabel: "S1", start: 0, end: 8)
        ]])
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: diarization)
        try await pipeline.rediarize(recordingId: id, options: quietOptions()) { _ in }

        let received = await diarization.receivedOptions
        XCTAssertEqual(received.first?.clusteringThreshold, 0.42)
        XCTAssertEqual(received.first?.numberOfSpeakers, 3)
        let stored = try XCTUnwrap(store.recording(id: id))
        XCTAssertEqual(stored.clusteringThreshold, 0.42, "la relance du menu figeait le réglage général")
        XCTAssertEqual(stored.forcedSpeakerCount, 3)
    }

    func testChoosingTheGeneralValueAgainLetsTheRecordingFollowTheSettings() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try await processedWithTwoSpeakers(store, workspace)
        var row = try XCTUnwrap(store.recording(id: id))
        row.clusteringThreshold = 0.42
        try store.update(row)

        let diarization = SequenceDiarizationEngine(responses: [[
            DiarizedSegment(speakerLabel: "S1", start: 0, end: 8)
        ]])
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: diarization)
        var general = quietOptions()
        // Le curseur de la feuille ramené sur la valeur générale.
        try await pipeline.rediarize(recordingId: id, options: general, choice: general.diarization) { _ in }
        XCTAssertNil(try store.recording(id: id)?.clusteringThreshold)

        // Le réglage général bouge ensuite : le fichier le suit.
        general.diarization.clusteringThreshold = 0.71
        try await pipeline.process(recordingId: id, options: general) { _ in }
        let received = await diarization.receivedOptions
        XCTAssertEqual(
            received.last?.clusteringThreshold, 0.71,
            "un seuil inscrit à chaque relance l'emportait sur tout réglage général ultérieur")
    }

    func testAutomaticSpeakerCountChosenAgainstAGeneralCountIsKept() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try await processedWithTwoSpeakers(store, workspace)
        let diarization = SequenceDiarizationEngine(responses: [[
            DiarizedSegment(speakerLabel: "S1", start: 0, end: 8)
        ]])
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: diarization)
        var general = quietOptions()
        general.diarization.numberOfSpeakers = 3
        var choice = general.diarization
        choice.numberOfSpeakers = nil
        try await pipeline.rediarize(recordingId: id, options: general, choice: choice) { _ in }
        try await pipeline.rediarize(recordingId: id, options: general) { _ in }

        let received = await diarization.receivedOptions
        XCTAssertEqual(received.map(\.numberOfSpeakers), [nil, nil])
    }

    // MARK: D3-14 · un traitement du son interrompu ne laisse pas de fichier partiel

    func testInterruptedEnhancementLeavesNoPartialFile() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store)
        let tools = TranscriptionPipeline.AudioTools(
            enhance: { _, destination, _ in
                // Une écriture commencée puis interrompue.
                try Data(repeating: 1, count: 64 * 1024).write(to: destination)
                throw TranscriberError.audioDecodingFailed("coupure")
            },
            compactSpeech: TranscriptionPipeline.AudioTools.system.compactSpeech)
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]),
            audioTools: tools)
        var options = quietOptions()
        options.enhancement = AudioEnhancement.Options(normalizeLoudness: true)
        let report = try await pipeline.process(recordingId: id, options: options) { _ in }

        XCTAssertEqual(report.warnings.map(\.kind), [.audioEnhancement])
        let partial = workspace.directory(forRecording: id).appendingPathComponent("audio-16k-traite.wav")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: partial.path),
            "le fichier à moitié écrit restait jusqu'au passage suivant")
        XCTAssertTrue(try XCTUnwrap(store.recording(id: id)?.normalizedAudioPath).hasSuffix("audio-16k.wav"))
    }

    // MARK: G2-07, G2-01 · la détection de parole fait avancer la barre

    func testSpeechDetectionMovesTheBarBeforeTranscriptionStarts() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store)
        let tools = TranscriptionPipeline.AudioTools(
            enhance: TranscriptionPipeline.AudioTools.system.enhance,
            compactSpeech: { _, _, progress in
                progress(0.5)
                progress(1)
                return nil
            })
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]),
            audioTools: tools)
        var options = quietOptions()
        options.removeSilences = true
        let log = PipelineProgressLog()
        try await pipeline.process(recordingId: id, options: options) { log.record($0) }

        let detection = log.all.filter { $0.activity == .detectingSpeech }
        XCTAssertEqual(detection.count, 2)
        XCTAssertTrue(
            detection.contains { $0.stepFraction > 0 },
            "l'avancement de la détection était jeté : barre figée pendant toute la détection")
        let transcribing = log.all.filter { $0.step == .transcribing }.map(\.overall)
        XCTAssertEqual(transcribing, transcribing.sorted(), "la barre reculait au début de la transcription")
    }

    // MARK: G2-06, G2-08, D3-07 · préparation, libération et reprise de la file

    func testPreparingTheEnginesLoadsBothModels() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let transcription = LifecycleTranscriptionEngine()
        let diarization = SequenceDiarizationEngine(responses: [], startsPrepared: false)
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: transcription,
            diarizationEngine: diarization)
        try await pipeline.prepareEngines()
        let prepared = (await transcription.prepareCalls, await diarization.prepareCalls)
        XCTAssertEqual(prepared.0, 1)
        XCTAssertEqual(prepared.1, 1)
        let ready = await diarization.isPrepared
        XCTAssertTrue(ready)
    }

    func testEnginesAreReleasedOnlyWhenNothingRunsOrWaits() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let ids = try (0..<2).map { try importSource(store, title: "F\($0)") }
        let transcription = LifecycleTranscriptionEngine()
        let gate = GateDiarizationEngine()
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: transcription,
            diarizationEngine: gate)
        let queue = JobQueue(pipeline: pipeline, store: store)

        let idle = await queue.releaseEnginesIfIdle()
        XCTAssertTrue(idle)
        for id in ids { await queue.enqueue(recordingId: id, title: "F", options: quietOptions()) }
        try await waitUntil { await gate.started == 1 }
        let busy = await queue.releaseEnginesIfIdle()
        XCTAssertFalse(busy, "les modèles se libéraient en plein traitement")
        let releasedWhileBusy = await transcription.releaseCalls
        XCTAssertEqual(releasedWhileBusy, 1)

        await gate.letThrough()
        try await waitUntil { await queue.snapshot.allSatisfy { $0.state == .done } }
        let afterwards = await queue.releaseEnginesIfIdle()
        XCTAssertTrue(afterwards)
        let released = await transcription.releaseCalls
        XCTAssertEqual(released, 2)
    }

    func testJobQueuedDuringAReleaseWaitsForItToFinish() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store)
        let transcription = LifecycleTranscriptionEngine(holdsRelease: true)
        let diarization = SequenceDiarizationEngine(responses: [[
            DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)
        ]])
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: transcription,
            diarizationEngine: diarization)
        let queue = JobQueue(pipeline: pipeline, store: store)

        let release = Task { await queue.releaseEnginesIfIdle() }
        try await waitUntil { await transcription.releaseStarted }
        let accepted = await queue.enqueue(recordingId: id, title: "Entretien", options: quietOptions())
        XCTAssertTrue(accepted)
        // Une seconde pour démarrer : bien plus qu'il n'en faut à ce travail pour atteindre
        // la diarisation quand rien ne le retient.
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline, await diarization.calls == 0 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let startedDuringRelease = await diarization.calls
        XCTAssertEqual(startedDuringRelease, 0, "un travail démarrait sur des modèles en cours de démontage")

        await transcription.finishRelease()
        let released = await release.value
        XCTAssertTrue(released)
        try await waitUntil { await queue.snapshot.first?.state == .done }
        let overlapped = await transcription.transcribedDuringRelease
        XCTAssertFalse(overlapped)
    }

    func testRestoredJobsResumeInOrderWithTheirKindAndChoice() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let ids = try (0..<3).map { try importSource(store, title: "F\($0)") }
        let gate = GateDiarizationEngine()
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: gate)
        let queue = JobQueue(pipeline: pipeline, store: store)

        var fallback = quietOptions()
        fallback.resume = false
        fallback.asrModelId = "repli"
        var saved = quietOptions()
        saved.resume = false
        var choice = DiarizationOptions.default
        choice.clusteringThreshold = 0.42
        let jobs = [
            InterruptedJob(
                recordingId: ids[0], title: "F0", kind: .transcription, options: nil, wasRunning: true),
            InterruptedJob(
                recordingId: ids[1], title: "F1", kind: .rediarization, options: saved,
                diarizationChoice: choice, wasRunning: false),
            InterruptedJob(
                recordingId: ids[2], title: "F2", kind: .transcription, options: saved, wasRunning: false),
        ]
        await queue.restore(jobs, fallbackOptions: fallback)
        try await waitUntil { await gate.started == 1 }

        let restored = await queue.snapshot
        XCTAssertEqual(restored.map(\.recordingId), ids)
        XCTAssertEqual(restored.map(\.kind), [.transcription, .rediarization, .transcription])
        XCTAssertTrue(restored.allSatisfy { $0.options.resume }, "une reprise doit repartir des points de reprise")
        XCTAssertEqual(restored.first?.options.asrModelId, "repli")
        XCTAssertEqual(restored[1].diarizationChoice?.clusteringThreshold, 0.42)
        // Le choix survit aussi à une seconde fermeture.
        let again = try JobQueue.interruptedJobs(in: store)
        XCTAssertEqual(again.first { $0.recordingId == ids[1] }?.diarizationChoice?.clusteringThreshold, 0.42)

        await queue.cancelAll()
        await gate.letThrough()
    }
}

// MARK: - Raccords du traitement : original déplacé, index par le sens, scripts

extension ProcessingRegressionTests {

    /// Pose sur l'enregistrement le signet de son original, comme le fait l'import.
    private func bookmarkSource(_ store: LibraryStore, _ id: Int64) throws -> URL {
        var row = try XCTUnwrap(store.recording(id: id))
        row.sourceBookmark = MediaImporter.bookmark(for: row.sourceURL)
        XCTAssertNotNil(row.sourceBookmark)
        try store.update(row)
        return row.sourceURL
    }

    /// Un original rangé ou renommé dans le Finder faisait échouer son traitement sur un
    /// fichier introuvable : le signet savait où il était, mais le traitement ne le lisait pas.
    func testProcessingFollowsAnOriginalMovedSinceItsImport() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store)
        let original = try bookmarkSource(store, id)
        let moved = scratch.appendingPathComponent("Rangé", isDirectory: true)
            .appendingPathComponent("entretien.wav")
        try FileManager.default.createDirectory(
            at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: original, to: moved)

        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]))
        try await pipeline.process(recordingId: id, options: quietOptions()) { _ in }

        let row = try XCTUnwrap(store.recording(id: id))
        XCTAssertEqual(row.status, .done)
        XCTAssertEqual(
            URL(fileURLWithPath: row.sourcePath).resolvingSymlinksInPath().path,
            moved.resolvingSymlinksInPath().path)
    }

    /// L'audio d'une version antérieure, sans point de reprise, est confronté à la source pour
    /// savoir quelle piste l'a produit. Une source déplacée passait pour illisible, donc pour
    /// une piste unique : la relance de la diarisation réextrayait alors une source introuvable
    /// et échouait.
    func testRediarizingLegacyAudioFollowsAnOriginalMovedSinceItsImport() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try await importTwoTrackSource(store, audioTrackIndex: 1)
        try await twoSpeakerPipeline(store, workspace).process(recordingId: id, options: quietOptions()) { _ in }
        try namePaul(store, id)
        try store.clearCheckpoints(recordingId: id)
        let original = try bookmarkSource(store, id)
        let moved = scratch.appendingPathComponent("deux-pistes-renommé.mov")
        try FileManager.default.moveItem(at: original, to: moved)

        let pipeline = twoSpeakerPipeline(
            store, workspace,
            transcription: ScriptedTranscriptionEngine(failure: TranscriberError.invalidOperation("pas d'ASR")),
            labels: ("S7", "S8"))
        try await pipeline.rediarize(recordingId: id, options: quietOptions()) { _ in }

        XCTAssertEqual(try namedSpeakers(store, id), ["Paul"])
        XCTAssertEqual(
            try XCTUnwrap(store.recording(id: id)).sourceURL.resolvingSymlinksInPath().path,
            moved.resolvingSymlinksInPath().path)
    }

    /// Un fichier qui venait d'être transcrit n'entrait dans la recherche par le sens qu'à la
    /// prochaine reconstruction de l'index : la ligne de commande ne la déclenchait jamais, et
    /// l'application seulement depuis l'écran de recherche.
    func testAFinishedProcessingEntersTheSemanticIndex() async throws {
        try XCTSkipUnless(
            SemanticIndex.isAvailable(for: "fr"), "Le plongement de mots français est indisponible ici.")
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store, seconds: 8)
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: ScriptedTranscriptionEngine(
                output: TranscriptionOutput(
                    text: "",
                    words: words(
                        "Le conseil municipal a voté le budget des transports publics pour la rentrée.",
                        from: 0.2),
                    language: "fr")),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 8)]))

        try await pipeline.process(recordingId: id, options: quietOptions()) { _ in }

        let index = SemanticIndex(store: store)
        XCTAssertTrue(try index.isIndexed(recordingId: id), "le fichier attendait la prochaine reconstruction")
        XCTAssertTrue(try index.status().isUpToDate)
    }

    /// Une langue que la recherche par le sens ne couvre pas ne doit pas faire passer pour un
    /// échec un traitement qui a abouti.
    func testAnIndexingFailureDoesNotFailTheProcessing() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store)
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: ScriptedTranscriptionEngine(
                output: TranscriptionOutput(
                    text: "", words: words("こんにちは 皆さん", from: 0.5), language: "ja")),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]))
        var options = quietOptions()
        options.language = "ja"

        let report = try await pipeline.process(recordingId: id, options: options) { _ in }

        XCTAssertEqual(try store.recording(id: id)?.status, .done)
        XCTAssertTrue(report.warnings.isEmpty, "\(report.warnings)")
    }

    /// L'échec d'un script de fin de traitement n'allait qu'au journal : l'utilisateur croyait
    /// sa publication faite. Il arrive maintenant comme avertissement, par la progression et
    /// avec le travail terminé, sans faire passer la transcription pour un échec.
    func testAFailingScriptIsReportedAsAWarningOfTheFinishedProcessing() async throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let id = try importSource(store)
        let script = scratch.appendingPathComponent("publier.sh")
        try "#!/bin/sh\necho 'serveur injoignable' >&2\nexit 3\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        var options = quietOptions()
        options.postProcessingScripts = [PostProcessingScript(name: "publier.sh", path: script.path)]
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: bonjourEngine(),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]))
        let log = PipelineProgressLog()

        let report = try await pipeline.process(recordingId: id, options: options) { log.record($0) }

        let warnings = log.all.compactMap(\.warning)
        XCTAssertEqual(warnings.count, 1, "\(warnings)")
        let warning = try XCTUnwrap(warnings.first)
        XCTAssertTrue(warning.contains("publier.sh"), warning)
        XCTAssertTrue(warning.contains("serveur injoignable"), warning)
        XCTAssertEqual(report.warnings.map(\.kind), [.postProcessingScript])
        XCTAssertEqual(report.warnings.first?.message, warning)
        XCTAssertEqual(try store.recording(id: id)?.status, .done)
    }
}
