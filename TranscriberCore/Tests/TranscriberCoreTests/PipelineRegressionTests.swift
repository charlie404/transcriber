import AVFoundation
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

    func testDiscardAudioAlsoRemovesCapturedSource() throws {
        let store = try makeStore()
        let workspace = try makeWorkspace()
        let captured = workspace.recordingsDirectory.appendingPathComponent("capture.wav")
        try Data("capture".utf8).write(to: captured)

        let recording = try store.insert(Recording(sourcePath: captured.path, title: "Capture"))
        let id = try XCTUnwrap(recording.id)
        try store.discardAudio(recordingId: id, workspace: workspace)

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: captured.path),
            "l'audio capté est précisément celui que l'utilisateur demande d'effacer")
        XCTAssertNotNil(try store.recording(id: id), "la transcription et sa ligne doivent rester")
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
