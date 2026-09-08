import AVFoundation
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

    // MARK: - Bibliothèque de voix : deux voix proches ne se tranchent pas en silence

    /// Empreinte fabriquée : deux composantes suffisent à imposer une similarité cosinus
    /// choisie, ce qui rend le cas lisible et reproductible sans fichier audio.
    private func vector(_ angle: Float) -> [Float] {
        [cos(angle), sin(angle)]
    }

    private func makeLibraryFixture(margin: Float = 0.05, threshold: Float = 0.6) throws
        -> (LibraryStore, VoiceLibrary, Int64, Int64)
    {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let library = VoiceLibrary(
            store: store, similarityThreshold: threshold, ambiguityMargin: margin)
        let first = try library.createPerson(name: "Marie")
        let second = try library.createPerson(name: "Claire")
        return (
            store, library, try XCTUnwrap(first.id), try XCTUnwrap(second.id)
        )
    }

    private func enroll(_ store: LibraryStore, personId: Int64, vector: [Float]) throws {
        try store.database.write { db in
            var embedding = VoiceEmbedding(
                personId: personId, vector: VectorCodec.encode(vector), duration: 30)
            try embedding.insert(db)
        }
    }

    func testSkipsAutomaticNamingWhenTwoPeopleAreWithinTheAmbiguityMargin() throws {
        let (store, library, marie, claire) = try makeLibraryFixture()
        // Deux personnes presque à égalité : 0,80 et 0,78, écart de 0,02.
        try enroll(store, personId: marie, vector: vector(acos(0.80)))
        try enroll(store, personId: claire, vector: vector(acos(0.78)))

        let match = try library.bestMatch(for: vector(0))

        XCTAssertNil(
            match,
            "trancher en silence entre deux voix proches écrit une erreur qui se recopie dans les exports")
    }

    func testNamesSpeakerWhenBestPersonClearlyLeadsTheRunnerUp() throws {
        let (store, library, marie, claire) = try makeLibraryFixture()
        try enroll(store, personId: marie, vector: vector(acos(0.90)))
        try enroll(store, personId: claire, vector: vector(acos(0.62)))

        let match = try XCTUnwrap(try library.bestMatch(for: vector(0)))

        XCTAssertEqual(match.personName, "Marie")
        XCTAssertEqual(match.similarity, 0.90, accuracy: 0.01)
        XCTAssertEqual(match.runnerUpSimilarity ?? 0, 0.62, accuracy: 0.01)
    }

    func testCandidatesListEachPersonOnceIncludingBelowTheThreshold() throws {
        let (store, library, marie, claire) = try makeLibraryFixture()
        // Marie est enrôlée deux fois : c'est sa meilleure empreinte qui la représente.
        try enroll(store, personId: marie, vector: vector(acos(0.55)))
        try enroll(store, personId: marie, vector: vector(acos(0.71)))
        try enroll(store, personId: claire, vector: vector(acos(0.40)))

        let candidates = try library.candidates(for: vector(0))

        XCTAssertEqual(candidates.map(\.personName), ["Marie", "Claire"])
        XCTAssertEqual(candidates.first?.similarity ?? 0, 0.71, accuracy: 0.01)
        XCTAssertEqual(
            candidates.count, 2,
            "quelqu'un d'enrôlé dix fois ne doit pas occuper dix places de la liste")
    }

    func testConfiguredThresholdReachesTheAutomaticNaming() throws {
        let (store, library, marie, _) = try makeLibraryFixture(threshold: 0.85)
        try enroll(store, personId: marie, vector: vector(acos(0.70)))

        XCTAssertNil(
            try library.bestMatch(for: vector(0)),
            "un seuil relevé par l'utilisateur doit refuser un rapprochement à 0,70")

        let permissive = VoiceLibrary(store: store, similarityThreshold: 0.6)
        XCTAssertNotNil(try permissive.bestMatch(for: vector(0)))
    }

    func testProcessingOptionsCarryTheVoiceThresholdToThePipeline() {
        var options = ProcessingOptions.default
        XCTAssertEqual(options.voiceSimilarityThreshold, 0.6, accuracy: 0.001)
        options.voiceSimilarityThreshold = 0.82
        XCTAssertEqual(
            options.voiceSimilarityThreshold, 0.82, accuracy: 0.001,
            "le réglage s'arrêtait à l'application : le traitement reprenait la valeur par défaut")
    }

    /// Le cas qui compte : le seuil réglé par l'utilisateur doit changer ce que le
    /// traitement écrit, pas seulement ce que la bibliothèque de voix calcule quand on
    /// l'instancie soi-même. C'est exactement ce qui manquait, et personne ne s'en
    /// apercevait puisque l'aperçu des réglages, lui, honorait le curseur.
    func testPipelineHonoursTheConfiguredVoiceThreshold() async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-threshold-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let store = LibraryStore(database: try AppDatabase.inMemory())
        let workspace = Workspace(root: scratch.appendingPathComponent("workspace"))
        try workspace.prepare()

        let audio = scratch.appendingPathComponent("audio-16k.wav")
        try writeTone(seconds: 6, to: audio)
        let inserted = try store.insert(
            Recording(
                sourcePath: audio.path, title: "entretien", duration: 6,
                normalizedAudioPath: audio.path))
        let id = try XCTUnwrap(inserted.id)

        // Une personne enrôlée avec une empreinte ressemblant à 0,70 au locuteur du fichier.
        let library = VoiceLibrary(store: store)
        let person = try library.createPerson(name: "Marie")
        try enroll(store, personId: try XCTUnwrap(person.id), vector: vector(acos(0.70)))

        let diarization = ScriptedVoiceDiarizationEngine(embedding: [1, 0])
        let transcription = ScriptedVoiceTranscriptionEngine()
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: transcription,
            diarizationEngine: diarization)

        var strict = ProcessingOptions.default
        strict.languageRepair = LanguageRepair.Options(isEnabled: false)
        strict.voiceSimilarityThreshold = 0.85
        try await pipeline.process(recordingId: id, options: strict) { _ in }

        let afterStrict = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertTrue(
            afterStrict.speakers.allSatisfy { $0.personId == nil },
            "à 0,85, une ressemblance de 0,70 ne doit rattacher personne")

        var permissive = strict
        permissive.voiceSimilarityThreshold = 0.6
        try await pipeline.process(recordingId: id, options: permissive) { _ in }

        let afterPermissive = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertTrue(
            afterPermissive.speakers.contains { $0.personId != nil },
            "à 0,60, la même ressemblance doit rattacher la personne connue")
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

/// Diarisation d'essai qui rend une empreinte choisie, pour éprouver l'appariement vocal.
actor ScriptedVoiceDiarizationEngine: DiarizationEngine {
    nonisolated let identifier = "diarisation-voix"
    nonisolated let displayName = "Diarisation d'essai (voix)"

    private let embedding: [Float]

    init(embedding: [Float]) { self.embedding = embedding }

    func prepare() async throws {}
    func release() async {}

    func diarize(
        audioURL: URL, options: DiarizationOptions, progress: @Sendable @escaping (Double) -> Void
    ) async throws -> [DiarizedSegment] {
        progress(1)
        return [
            DiarizedSegment(speakerLabel: "S1", start: 0, end: 6, embedding: embedding)
        ]
    }
}

actor ScriptedVoiceTranscriptionEngine: TranscriptionEngine {
    nonisolated let identifier = "asr-voix"
    nonisolated let displayName = "ASR d'essai (voix)"

    func prepare() async throws {}
    func release() async {}

    func transcribe(
        audioURL: URL, language: String?, progress: @Sendable @escaping (Double) -> Void
    ) async throws -> TranscriptionOutput {
        progress(1)
        return TranscriptionOutput(
            text: "bonjour",
            words: [TranscribedWord(text: "bonjour", start: 0, end: 1, confidence: 0.9)],
            language: "fr", confidence: 0.9)
    }

    func transcribeExcerpt(samples: [Float], language: String?) async throws -> TranscriptionOutput {
        TranscriptionOutput(text: "", words: [])
    }
}
