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
        // Une fusion ne recolle que des segments d'un même locuteur.
        try ops.reassign(segmentIds: [ids[1]], to: document.segments[0].speakerId)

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

        // L'annulation dit pourquoi elle ne peut plus rien faire, au lieu d'échouer en
        // silence ou de recréer un segment disparu.
        XCTAssertThrowsError(try ops.revert(token)) { error in
            guard case TranscriberError.invalidOperation = error else {
                return XCTFail("erreur inattendue : \(error)")
            }
        }
        XCTAssertTrue(try XCTUnwrap(store.loadDocument(recordingId: id)).segments.allSatisfy {
            $0.id != segmentId
        })
    }

    // MARK: - D4-02 · L'ordre saisi fait foi

    private func timedWords(_ items: [(String, Double, Double)]) -> [Word] {
        items.enumerated().map { index, item in
            Word(
                segmentId: 0, start: item.1, end: item.2, text: item.0, confidence: 0.9,
                orderIndex: index)
        }
    }

    private func storedWords(_ store: LibraryStore, recordingId: Int64) throws -> [Word] {
        let document = try XCTUnwrap(store.loadDocument(recordingId: recordingId))
        let segmentId = try XCTUnwrap(document.segments.first?.id)
        return document.words[segmentId] ?? []
    }

    /// Le mot ajouté en tête prenait le début du segment, que le premier mot ne pouvait plus
    /// reprendre : « donc le chat a vu le chien » s'affichait « donc chat le a vu chien le ».
    func testAddingAWordInFrontOfARepeatedWordKeepsTheTypedOrder() throws {
        let original = timedWords([
            ("le", 0.0, 0.3), ("chat", 0.3, 0.7), ("a", 0.7, 0.9), ("vu", 0.9, 1.2),
            ("le", 1.2, 1.4), ("chien", 1.4, 2.0),
        ])
        let (store, ops, id) = try makeSingleSegmentFixture(
            segment: Segment(recordingId: 0, start: 0, end: 2, text: "le chat a vu le chien"),
            words: original)
        let segmentId = try XCTUnwrap(store.loadDocument(recordingId: id)?.segments.first?.id)

        try ops.updateText(segmentId: segmentId, text: "donc le chat a vu le chien")

        let stored = try storedWords(store, recordingId: id)
        XCTAssertEqual(stored.map(\.text), ["donc", "le", "chat", "a", "vu", "le", "chien"])
        XCTAssertEqual(
            stored.map(\.start), stored.map(\.start).sorted(),
            "l'éditeur et les sous-titres lisent les mots dans cet ordre : il doit suivre le temps")
        XCTAssertEqual(stored.dropFirst().map(\.start), original.map(\.start))
        XCTAssertEqual(stored.dropFirst().map(\.end), original.map(\.end))
    }

    /// Retirer une hésitation ne doit rien déplacer : le second « le » gardait l'instant
    /// interpolé sur tout le segment au lieu du sien.
    func testRemovingAHesitationKeepsTheTimingsOfTheOtherWords() throws {
        let original = timedWords([
            ("euh", 0.0, 0.4), ("le", 0.5, 0.6), ("chat", 0.6, 1.0), ("et", 1.0, 1.1),
            ("le", 1.1, 1.2), ("chien", 1.2, 1.8),
        ])
        let (store, ops, id) = try makeSingleSegmentFixture(
            segment: Segment(recordingId: 0, start: 0, end: 1.8, text: "euh le chat et le chien"),
            words: original)
        let segmentId = try XCTUnwrap(store.loadDocument(recordingId: id)?.segments.first?.id)

        try ops.updateText(segmentId: segmentId, text: "le chat et le chien")

        let stored = try storedWords(store, recordingId: id)
        XCTAssertEqual(stored.map(\.text), ["le", "chat", "et", "le", "chien"])
        XCTAssertEqual(stored.map(\.start), [0.5, 0.6, 1.0, 1.1, 1.2])
        XCTAssertEqual(stored.map(\.end), [0.6, 1.0, 1.1, 1.2, 1.8])
    }

    /// Dans un segment au débit inégal, le mot corrigé prend la place de celui qu'il
    /// remplace, entre ses voisins, et non une position proportionnelle à son rang.
    func testCorrectingAWordAfterAPausePutsItInItsOwnSlot() throws {
        let original = timedWords([
            ("nous", 0.0, 0.3), ("avons", 0.3, 0.6), ("signé", 0.6, 1.0), ("le", 4.0, 4.1),
            ("contrat", 4.1, 4.6), ("hier", 4.6, 5.0),
        ])
        let (store, ops, id) = try makeSingleSegmentFixture(
            segment: Segment(
                recordingId: 0, start: 0, end: 5, text: "nous avons signé le contrat hier"),
            words: original)
        let segmentId = try XCTUnwrap(store.loadDocument(recordingId: id)?.segments.first?.id)

        try ops.updateText(segmentId: segmentId, text: "nous avons signé le protocole hier")

        let stored = try storedWords(store, recordingId: id)
        XCTAssertEqual(stored.map(\.text), ["nous", "avons", "signé", "le", "protocole", "hier"])
        let corrected = stored[4]
        XCTAssertGreaterThanOrEqual(corrected.start, 4.1 - 0.0001)
        XCTAssertLessThanOrEqual(corrected.end, 4.6 + 0.0001)
        XCTAssertEqual(stored.map(\.start), stored.map(\.start).sorted())
    }

    /// La casse et la ponctuation ne font pas un mot nouveau : le mot garde son instant et
    /// prend la graphie saisie.
    func testChangingCaseAndPunctuationKeepsTheTimings() throws {
        let original = timedWords([("bonjour", 0.0, 0.5), ("marie", 0.6, 1.0)])
        let (store, ops, id) = try makeSingleSegmentFixture(
            segment: Segment(recordingId: 0, start: 0, end: 1, text: "bonjour marie"),
            words: original)
        let segmentId = try XCTUnwrap(store.loadDocument(recordingId: id)?.segments.first?.id)

        try ops.updateText(segmentId: segmentId, text: "Bonjour, Marie !")

        let stored = try storedWords(store, recordingId: id)
        XCTAssertEqual(stored.map(\.text), ["Bonjour,", "Marie", "!"])
        XCTAssertEqual(stored[0].start, 0.0)
        XCTAssertEqual(stored[1].start, 0.6)
        XCTAssertEqual(stored.map(\.start), stored.map(\.start).sorted())
    }

    // MARK: - D4-11 · Un passage corrigé quitte la relecture

    func testCorrectedSegmentLeavesTheReviewQueue() throws {
        let (store, ops, id) = try makeSingleSegmentFixture(
            segment: Segment(
                recordingId: 0, start: 0, end: 2, text: "un mot douteux", averageConfidence: 0.3),
            words: timedWords([("un", 0, 0.5), ("mot", 0.5, 1), ("douteux", 1, 2)]))
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(ReviewQueue(document: document).items.count, 1)
        let segmentId = try XCTUnwrap(document.segments.first?.id)

        try ops.updateText(segmentId: segmentId, text: "un mot corrigé")

        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertTrue(
            ReviewQueue(document: document).items.isEmpty,
            "un passage relu et corrigé ne doit plus figurer parmi ceux qui restent à relire")
    }

    func testReassignedSegmentIsNoLongerAnUncertainAttribution() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recording = try store.insert(Recording(sourcePath: "/tmp/c.wav", title: "C"))
        let id = try XCTUnwrap(recording.id)
        try store.replaceTranscript(
            recordingId: id,
            speakers: [
                Speaker(recordingId: id, engineLabel: "S1", displayName: "A", isNamed: true),
                Speaker(
                    recordingId: id, engineLabel: "S2", displayName: "B", isNamed: true,
                    colorIndex: 1),
            ],
            segments: [
                (Segment(recordingId: id, start: 0, end: 2, text: "qui parle", speakerQuality: 0.2), [])
            ],
            labelForSegment: [0: "S1"])
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(ReviewQueue(document: document).items.first?.reason, .uncertainSpeaker)
        let segmentId = try XCTUnwrap(document.segments.first?.id)
        let other = try XCTUnwrap(document.speakers.first { $0.engineLabel == "S2" }?.id)

        try SpeakerOperations(store: store).reassign(segmentIds: [segmentId], to: other)

        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertFalse(
            ReviewQueue(document: document).items.contains { $0.reason == .uncertainSpeaker },
            "l'attribution est désormais celle que l'utilisateur a choisie")
    }

    // MARK: - D4-25 · Fusion de segments

    func testMergingSegmentsRefusesANonContiguousSelection() throws {
        let (store, ops, id) = try makeFixture()
        let ids = try XCTUnwrap(store.loadDocument(recordingId: id)).segments.compactMap(\.id)

        XCTAssertThrowsError(try ops.mergeSegments(segmentIds: [ids[0], ids[2]]))

        XCTAssertEqual(try store.loadDocument(recordingId: id)?.segments.count, 3)
    }

    func testMergingSegmentsRefusesTwoSpeakers() throws {
        let (store, ops, id) = try makeFixture()
        let ids = try XCTUnwrap(store.loadDocument(recordingId: id)).segments.compactMap(\.id)

        XCTAssertThrowsError(
            try ops.mergeSegments(segmentIds: [ids[0], ids[1]]),
            "le texte du second locuteur passerait sous le nom du premier")

        XCTAssertEqual(try store.loadDocument(recordingId: id)?.segments.count, 3)
    }

    func testMergingSegmentsKeepsTheTextOfASegmentWithoutWords() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recording = try store.insert(Recording(sourcePath: "/tmp/d.wav", title: "D"))
        let id = try XCTUnwrap(recording.id)
        try store.replaceTranscript(
            recordingId: id,
            speakers: [Speaker(recordingId: id, engineLabel: "S1", displayName: "A", isNamed: true)],
            segments: [
                (
                    Segment(recordingId: id, start: 0, end: 1, text: "bonjour"),
                    [Word(segmentId: 0, start: 0, end: 1, text: "bonjour")]
                ),
                (
                    Segment(
                        recordingId: id, start: 1, end: 3, text: TranscriptMerger.inaudibleMarker,
                        isInaudible: true), []
                ),
            ],
            labelForSegment: [0: "S1", 1: "S1"])
        let ids = try XCTUnwrap(store.loadDocument(recordingId: id)).segments.compactMap(\.id)

        try SpeakerOperations(store: store).mergeSegments(segmentIds: ids)

        let merged = try XCTUnwrap(store.loadDocument(recordingId: id)?.segments)
        XCTAssertEqual(merged.count, 1)
        XCTAssertTrue(merged[0].text.contains("bonjour"))
        XCTAssertTrue(
            merged[0].text.contains(TranscriptMerger.inaudibleMarker),
            "le texte d'un segment sans mot horodaté ne doit pas disparaître")
    }

    // MARK: - D7-03 · Gardes des opérations

    /// Deux enregistrements : A porte deux locuteurs et trois segments, B un locuteur.
    private func makeTwoRecordings() throws
        -> (store: LibraryStore, ops: SpeakerOperations, first: TranscriptDocument, second: TranscriptDocument)
    {
        let (store, ops, firstId) = try makeFixture()
        let recording = try store.insert(Recording(sourcePath: "/tmp/e.wav", title: "E"))
        let secondId = try XCTUnwrap(recording.id)
        try store.replaceTranscript(
            recordingId: secondId,
            speakers: [
                Speaker(recordingId: secondId, engineLabel: "S1", displayName: "Paul", isNamed: true)
            ],
            segments: [(Segment(recordingId: secondId, start: 0, end: 5, text: "ailleurs"), [])],
            labelForSegment: [0: "S1"])
        return (
            store, ops, try XCTUnwrap(store.loadDocument(recordingId: firstId)),
            try XCTUnwrap(store.loadDocument(recordingId: secondId))
        )
    }

    func testMergeRefusesASpeakerFromAnotherRecording() throws {
        let fixture = try makeTwoRecordings()
        let absorbed = try XCTUnwrap(fixture.first.speakers.last?.id)
        let target = try XCTUnwrap(fixture.second.speakers.first?.id)

        XCTAssertThrowsError(try fixture.ops.merge(speakerIds: [absorbed], into: target))

        let first = try XCTUnwrap(fixture.store.loadDocument(recordingId: fixture.first.recording.id!))
        XCTAssertEqual(first.speakers.count, 2, "aucun locuteur ne doit avoir quitté son fichier")
        XCTAssertTrue(first.segments.allSatisfy { segment in
            first.speakers.contains { $0.id == segment.speakerId }
        })
    }

    func testMergeRefusesAnUnknownSpeaker() throws {
        let fixture = try makeTwoRecordings()
        let target = try XCTUnwrap(fixture.first.speakers.first?.id)

        XCTAssertThrowsError(try fixture.ops.merge(speakerIds: [999_999], into: target)) { error in
            guard case TranscriberError.notFound = error else {
                return XCTFail("erreur inattendue : \(error)")
            }
        }
    }

    func testReassignRefusesAnUnknownSegment() throws {
        let fixture = try makeTwoRecordings()
        let speaker = try XCTUnwrap(fixture.first.speakers.first?.id)

        XCTAssertThrowsError(try fixture.ops.reassign(segmentIds: [999_999], to: speaker)) { error in
            guard case TranscriberError.notFound = error else {
                return XCTFail("erreur inattendue : \(error)")
            }
        }
    }

    func testReassignRefusesASpeakerFromAnotherRecording() throws {
        let fixture = try makeTwoRecordings()
        let segment = try XCTUnwrap(fixture.first.segments.first?.id)
        let foreign = try XCTUnwrap(fixture.second.speakers.first?.id)

        XCTAssertThrowsError(try fixture.ops.reassign(segmentIds: [segment], to: foreign))

        let first = try XCTUnwrap(fixture.store.loadDocument(recordingId: fixture.first.recording.id!))
        XCTAssertEqual(first.segments.first?.speakerId, fixture.first.segments.first?.speakerId)
    }

    func testRenameRefusesABlankName() throws {
        let (store, ops, id) = try makeFixture()
        let speaker = try XCTUnwrap(store.loadDocument(recordingId: id)?.speakers.first)

        XCTAssertThrowsError(try ops.rename(speakerId: speaker.id!, to: "   "))

        XCTAssertEqual(
            try store.loadDocument(recordingId: id)?.speakers.first?.displayName, speaker.displayName)
    }

    // MARK: - D4-23 · La fusion garde l'identité connue

    func testMergingAnUnnamedSpeakerIntoANamedOneKeepsTheNameAndProfile() throws {
        let (store, ops, id) = try makeFixture()
        let library = VoiceLibrary(store: store)
        let marie = try library.createPerson(name: "Marie")
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        var survivor = try XCTUnwrap(document.speakers.first)
        survivor.isNamed = false
        var absorbed = try XCTUnwrap(document.speakers.last)
        absorbed.displayName = "Marie"
        absorbed.personId = marie.id
        let edited = [survivor, absorbed]
        try store.database.write { db in for speaker in edited { try speaker.update(db) } }

        try ops.merge(speakerIds: [absorbed.id!], into: survivor.id!)

        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let merged = try XCTUnwrap(document.speakers.first)
        XCTAssertEqual(document.speakers.count, 1)
        XCTAssertEqual(merged.resolvedName, "Marie", "le nom choisi ne doit pas céder à « Locuteur 1 »")
        XCTAssertEqual(merged.personId, marie.id, "le lien vers la fiche doit survivre à la fusion")
    }

    // MARK: - D4-24 · Enrôlement et empreinte vocale

    /// Un locuteur sans empreinte se rattache à sa fiche comme un autre : sans le lien, il
    /// manquait aux apparitions de la personne, au filtre de recherche par personne et à son
    /// export. Seule la voix n'est pas mémorisée, puisqu'il n'y en a aucune à mémoriser.
    func testLinkingASpeakerWithoutVoicePrintKeepsTheLinkButStoresNoVoice() throws {
        let (store, _, id) = try makeFixture()
        let library = VoiceLibrary(store: store)
        let speaker = try XCTUnwrap(store.loadDocument(recordingId: id)?.speakers.first)
        XCTAssertFalse(speaker.hasVoicePrint)

        let person = try library.enroll(speakerId: try XCTUnwrap(speaker.id), personName: "Marie")

        let linked = try XCTUnwrap(
            store.loadDocument(recordingId: id)?.speakers.first { $0.id == speaker.id })
        XCTAssertEqual(linked.personId, person.id)
        XCTAssertEqual(linked.resolvedName, "Marie")
        XCTAssertEqual(
            try library.appearances(personId: try XCTUnwrap(person.id)).count, 2,
            "les deux passages du locuteur comptent parmi les apparitions de Marie")
        try store.database.read { db in XCTAssertEqual(try VoiceEmbedding.fetchCount(db), 0) }
        XCTAssertEqual(try store.manualEditCounts(recordingId: id)[.personLink], 1)
    }

    func testUndoingALinkWithoutVoicePrintRemovesTheProfileItCreated() throws {
        let (store, ops, id) = try makeFixture()
        let speakerId = try XCTUnwrap(store.loadDocument(recordingId: id)?.speakers.first?.id)

        let (_, undo) = try ops.linkToPerson(speakerId: speakerId, personName: "Marie")
        try ops.revert(undo)

        XCTAssertTrue(try VoiceLibrary(store: store).allPeople().isEmpty)
        XCTAssertNil(try store.loadDocument(recordingId: id)?.speakers.first?.personId)
        XCTAssertFalse(try store.hasManualEdits(recordingId: id))
    }

    /// Séparer deux personnes confondues efface l'empreinte mêlée : chaque moitié doit
    /// pourtant pouvoir être rattachée à sa fiche, sans qu'aucune voix soit déposée.
    func testBothHalvesOfASplitSpeakerCanBeLinkedToTheirProfiles() throws {
        let (store, ops, id) = try makeFixture()
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        var source = try XCTUnwrap(document.speakers.first)
        source.embeddingVector = [1, 0, 0]
        let withVoice = source
        try store.database.write { db in try withVoice.update(db) }
        let turns = document.segments.filter { $0.speakerId == source.id }.compactMap(\.id)
        try ops.split(speakerId: try XCTUnwrap(source.id), movingSegments: [turns[1]])
        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let isolated = try XCTUnwrap(
            document.speakers.first { $0.id != source.id && $0.engineLabel != "S2" })

        let marie = try ops.linkToPerson(speakerId: try XCTUnwrap(source.id), personName: "Marie")
            .person
        let claire = try ops.linkToPerson(speakerId: try XCTUnwrap(isolated.id), personName: "Claire")
            .person

        let library = VoiceLibrary(store: store)
        XCTAssertEqual(
            try library.appearances(personId: try XCTUnwrap(marie.id)).map(\.segmentId), [turns[0]])
        XCTAssertEqual(
            try library.appearances(personId: try XCTUnwrap(claire.id)).map(\.segmentId), [turns[1]])
        try store.database.read { db in
            XCTAssertEqual(try VoiceEmbedding.fetchCount(db), 0, "aucune voix mêlée ni absente déposée")
        }
    }

    /// Un locuteur déjà enrôlé, puis scindé : la voix qu'il avait déposée dans la fiche mêlait
    /// deux personnes, comme celle qu'il portait. Elle quitte la fiche avec lui, sans quoi la
    /// bibliothèque continuerait de reconnaître l'autre personne sous ce nom.
    func testSplittingAwayMostOfAnEnrolledSpeakerTakesItsMixedVoiceOutOfTheProfile() throws {
        let (store, ops, id) = try makeFixture()
        let document = try XCTUnwrap(store.loadDocument(recordingId: id))
        var source = try XCTUnwrap(document.speakers.first)
        source.embeddingVector = [1, 0, 0]
        let withVoice = source
        try store.database.write { db in try withVoice.update(db) }
        let marie = try ops.linkToPerson(speakerId: try XCTUnwrap(source.id), personName: "Marie")
            .person
        let library = VoiceLibrary(store: store)
        XCTAssertEqual(try library.allPeople().first?.embeddingCount, 1)
        let turns = document.segments.filter { $0.speakerId == source.id }.compactMap(\.id)

        let undo = try ops.split(speakerId: try XCTUnwrap(source.id), movingSegments: [turns[1]])

        XCTAssertEqual(
            try library.allPeople().first { $0.person.id == marie.id }?.embeddingCount, 0)
        try ops.revert(undo)
        XCTAssertEqual(
            try library.allPeople().first { $0.person.id == marie.id }?.embeddingCount, 1,
            "annuler la scission rend sa voix à la fiche")
        XCTAssertNotNil(
            try store.loadDocument(recordingId: id)?.speakers.first { $0.id == source.id }?.embedding)
    }

    func testDetachingASpeakerRemovesTheVoicePrintItGaveTheProfile() throws {
        let (store, _, id) = try makeFixture()
        let library = VoiceLibrary(store: store)
        var speaker = try XCTUnwrap(store.loadDocument(recordingId: id)?.speakers.first)
        speaker.embeddingVector = [1, 0, 0]
        let withVoice = speaker
        try store.database.write { db in try withVoice.update(db) }

        let person = try library.enroll(speakerId: speaker.id!, personName: "Marie")
        XCTAssertEqual(try library.allPeople().first?.embeddingCount, 1)

        try library.detach(speakerId: speaker.id!)

        XCTAssertEqual(
            try library.allPeople().first { $0.person.id == person.id }?.embeddingCount, 0,
            "une voix détachée ne doit plus servir à reconnaître cette personne")
    }

    func testSplittingAwayMostOfASpeakerDropsItsMixedVoicePrint() throws {
        let (store, ops, id) = try makeFixture()
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        var source = try XCTUnwrap(document.speakers.first)
        source.embeddingVector = [1, 0, 0]
        let withVoice = source
        try store.database.write { db in try withVoice.update(db) }
        let moved = document.segments.filter { $0.speakerId == source.id }.compactMap(\.id)
        XCTAssertEqual(moved.count, 2)

        // La moitié de son temps de parole part vers un nouveau locuteur : l'empreinte
        // moyenne mêlait deux voix et ne représente plus personne.
        try ops.split(speakerId: source.id!, movingSegments: [moved[1]])

        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertNil(document.speakers.first { $0.id == source.id }?.embedding)
    }

    // MARK: - D4-03 · Une annulation périmée ne touche à rien

    /// Après un retraitement, les identifiants visés par la pile d'annulation n'existent
    /// plus : annuler une fusion réinsérait des locuteurs sans aucun segment.
    func testUndoingAMergeAfterTheTranscriptWasReplacedResurrectsNothing() throws {
        let (store, ops, id) = try makeFixture()
        let document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let token = try ops.merge(
            speakerIds: [try XCTUnwrap(document.speakers.last?.id)],
            into: try XCTUnwrap(document.speakers.first?.id))

        try store.replaceTranscript(
            recordingId: id,
            speakers: [Speaker(recordingId: id, engineLabel: "S9", displayName: "Nouveau")],
            segments: [(Segment(recordingId: id, start: 0, end: 6, text: "tout neuf"), [])],
            labelForSegment: [0: "S9"])

        XCTAssertThrowsError(try ops.revert(token))
        let after = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(after.speakers.map(\.engineLabel), ["S9"])
        XCTAssertEqual(after.segments.map(\.text), ["tout neuf"])
    }

    func testUndoingASegmentSplitAfterTheTranscriptWasReplacedResurrectsNothing() throws {
        let (store, ops, id) = try makeFixture()
        let segmentId = try XCTUnwrap(store.loadDocument(recordingId: id)?.segments.first?.id)
        // Sans locuteur, aucune clé étrangère ne vient bloquer par hasard la réinsertion.
        try ops.reassign(segmentIds: [segmentId], to: nil)
        let token = try ops.splitSegment(segmentId: segmentId, at: 1)

        try store.replaceTranscript(
            recordingId: id, speakers: [],
            segments: [(Segment(recordingId: id, start: 0, end: 6, text: "tout neuf"), [])],
            labelForSegment: [:])

        XCTAssertThrowsError(try ops.revert(token))
        XCTAssertEqual(try store.loadDocument(recordingId: id)?.segments.map(\.text), ["tout neuf"])
    }

    // MARK: - D3-01 · Un retraitement garde une copie restaurable des corrections

    /// Le chemin réel : deux traitements par le pipeline, des corrections entre les deux. Le
    /// second remplace la transcription, mais la version corrigée reste restaurable, avec ses
    /// noms et son texte.
    func testReprocessingKeepsARestorableCopyOfTheCorrections() async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("reprocess-\(UUID().uuidString)", isDirectory: true)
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
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: ScriptedVoiceTranscriptionEngine(),
            diarizationEngine: ScriptedVoiceDiarizationEngine(embedding: [1, 0]))
        var options = ProcessingOptions.default
        options.languageRepair = LanguageRepair.Options(isEnabled: false)

        try await pipeline.process(recordingId: id, options: options) { _ in }
        XCTAssertFalse(try store.hasManualEdits(recordingId: id))
        XCTAssertFalse(store.hasSnapshot(recordingId: id), "un premier traitement ne remplace rien")

        let document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let ops = SpeakerOperations(store: store)
        try ops.rename(speakerId: try XCTUnwrap(document.speakers.first?.id), to: "Inès")
        try ops.updateText(segmentId: try XCTUnwrap(document.segments.first?.id), text: "Bonjour Inès")
        XCTAssertTrue(try store.hasManualEdits(recordingId: id))
        XCTAssertEqual(try store.manualEditCounts(recordingId: id), [.speakerName: 1, .text: 1])

        try await pipeline.process(recordingId: id, options: options) { _ in }

        let replaced = try XCTUnwrap(store.loadDocument(recordingId: id))
        // Le nom suit le locuteur d'une version à l'autre (report par recouvrement temporel),
        // mais la correction de texte, elle, est remplacée par la nouvelle transcription :
        // seul l'instantané la rend.
        XCTAssertEqual(replaced.speakers.first?.resolvedName, "Inès")
        XCTAssertNotEqual(replaced.segments.first?.text, "Bonjour Inès")
        XCTAssertFalse(try store.hasManualEdits(recordingId: id), "la nouvelle version ne porte aucune correction")
        let snapshots = store.transcriptSnapshots(recordingId: id)
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots.first?.manualEditCount, 2)

        try store.restoreSnapshot(recordingId: id)

        let restored = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(restored.speakers.first?.resolvedName, "Inès")
        XCTAssertEqual(restored.segments.first?.text, "Bonjour Inès")
        XCTAssertEqual(
            restored.words[try XCTUnwrap(restored.segments.first?.id)]?.map(\.text),
            ["Bonjour", "Inès"])
        XCTAssertEqual(restored.segments.first?.speakerId, restored.speakers.first?.id)
        XCTAssertTrue(try store.hasManualEdits(recordingId: id))
        XCTAssertTrue(
            store.hasSnapshot(recordingId: id),
            "la version remplacée par la restauration reste restaurable à son tour")
    }

    /// Une correction défaite ne compte plus : le registre suit l'historique d'annulation.
    func testManualEditsFollowUndoAndRedo() throws {
        let (store, ops, id) = try makeFixture()
        let segmentId = try XCTUnwrap(store.loadDocument(recordingId: id)?.segments.first?.id)
        XCTAssertFalse(try store.hasManualEdits(recordingId: id))

        let edit = try ops.updateText(segmentId: segmentId, text: "un trois")
        XCTAssertTrue(try store.hasManualEdits(recordingId: id))

        let redo = try ops.revert(edit)
        XCTAssertFalse(try store.hasManualEdits(recordingId: id))

        try ops.revert(redo)
        XCTAssertTrue(try store.hasManualEdits(recordingId: id))
        XCTAssertEqual(try store.loadDocument(recordingId: id)?.segments.first?.text, "un trois")
    }

    /// Deux retraitements d'affilée, le temps d'essayer deux réglages, ne doivent pas
    /// emporter la version corrigée : elle reste parmi les instantanés.
    func testSnapshotsKeepTheLastCorrectedVersionAcrossSeveralReprocesses() throws {
        let (store, ops, id, workspace) = try makeFixtureWithWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let segmentId = try XCTUnwrap(store.loadDocument(recordingId: id)?.segments.first?.id)
        try ops.updateText(segmentId: segmentId, text: "un corrigé")

        for round in 0..<5 {
            try store.replaceTranscript(
                recordingId: id, speakers: [],
                segments: [(Segment(recordingId: id, start: 0, end: 6, text: "essai \(round)"), [])],
                labelForSegment: [:])
        }

        let snapshots = store.transcriptSnapshots(recordingId: id)
        XCTAssertLessThanOrEqual(snapshots.count, LibraryStore.snapshotLimit + 1)
        let corrected = try XCTUnwrap(snapshots.first { $0.hasManualEdits })
        try store.restoreSnapshot(recordingId: id, snapshotId: corrected.id)
        XCTAssertEqual(try store.loadDocument(recordingId: id)?.segments.first?.text, "un corrigé")
    }

    /// Les identifiants d'origine reviennent avec la restauration : l'historique d'annulation
    /// pris avant le retraitement redevient applicable.
    func testRestoringTheSnapshotRevivesTheUndoHistory() throws {
        let (store, ops, id, workspace) = try makeFixtureWithWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let segmentId = try XCTUnwrap(store.loadDocument(recordingId: id)?.segments.first?.id)
        let edit = try ops.updateText(segmentId: segmentId, text: "un corrigé")

        try store.replaceTranscript(
            recordingId: id, speakers: [],
            segments: [(Segment(recordingId: id, start: 0, end: 6, text: "autre"), [])],
            labelForSegment: [:])
        XCTAssertThrowsError(try ops.revert(edit), "l'état que connaît le jeton a disparu")

        try store.restoreSnapshot(recordingId: id)
        try ops.revert(edit)

        XCTAssertEqual(try store.loadDocument(recordingId: id)?.segments.first?.text, "un deux")
    }

    func testAStoreFindsTheWorkspaceOfItsDatabase() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("deduced-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = Workspace(root: root)
        try workspace.prepare()

        let store = LibraryStore(database: try AppDatabase.open(at: workspace.databaseURL))

        XCTAssertEqual(store.workspace?.root.standardizedFileURL, root.standardizedFileURL)
        XCTAssertNil(LibraryStore(database: try AppDatabase.inMemory()).workspace)
    }

    /// Fixture d'opérations dont la base connaît un espace de travail, pour les instantanés.
    private func makeFixtureWithWorkspace() throws
        -> (LibraryStore, SpeakerOperations, Int64, Workspace)
    {
        let workspace = Workspace(
            root: FileManager.default.temporaryDirectory
                .appendingPathComponent("snapshots-\(UUID().uuidString)", isDirectory: true))
        try workspace.prepare()
        let store = LibraryStore(database: try AppDatabase.inMemory(), workspace: workspace)
        let recording = try store.insert(Recording(sourcePath: "/tmp/a.wav", title: "A"))
        let id = try XCTUnwrap(recording.id)
        try store.replaceTranscript(
            recordingId: id,
            speakers: [
                Speaker(recordingId: id, engineLabel: "S1", displayName: "Locuteur 1", isNamed: true)
            ],
            segments: [
                (
                    Segment(recordingId: id, start: 0, end: 2, text: "un deux"),
                    [
                        Word(segmentId: 0, start: 0, end: 1, text: "un"),
                        Word(segmentId: 0, start: 1, end: 2, text: "deux"),
                    ]
                )
            ],
            labelForSegment: [0: "S1"])
        return (store, SpeakerOperations(store: store), id, workspace)
    }

    // MARK: - D4-22 · Rétablir ce qu'on vient d'annuler

    func testUndoingThenRedoingAMergeLeavesTheMergedState() throws {
        let (store, ops, id) = try makeFixture()
        let document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let survivor = try XCTUnwrap(document.speakers.first?.id)
        let absorbed = try XCTUnwrap(document.speakers.last?.id)

        let undo = try ops.merge(speakerIds: [absorbed], into: survivor, name: "Marie")
        let redo = try ops.revert(undo)
        XCTAssertEqual(try store.loadDocument(recordingId: id)?.speakers.count, 2)

        let undoAgain = try ops.revert(redo)

        var merged = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(merged.speakers.map(\.resolvedName), ["Marie"])
        XCTAssertTrue(merged.segments.allSatisfy { $0.speakerId == survivor })
        try ops.revert(undoAgain)
        merged = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(merged.speakers.count, 2, "le cycle annuler-rétablir se répète sans s'user")
    }

    func testRedoingASpeakerSplitGivesBackTheSameSpeaker() throws {
        let (store, ops, id) = try makeFixture()
        let document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let source = try XCTUnwrap(document.speakers.first?.id)
        let moved = try XCTUnwrap(document.segments.last?.id)

        let undo = try ops.split(speakerId: source, movingSegments: [moved], newName: "Paul")
        let created = try XCTUnwrap(
            store.loadDocument(recordingId: id)?.speakers.first { $0.displayName == "Paul" }?.id)
        let redo = try ops.revert(undo)
        try ops.revert(redo)

        let after = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(after.segments.last?.speakerId, created, "le locuteur recréé garde son identifiant")
        XCTAssertEqual(after.speakers.count, 3)
    }

    func testRedoingATextEditRestoresTheExactWords() throws {
        let original = timedWords([("nous", 0, 0.4), ("partons", 0.5, 1.0), ("demain", 1.1, 1.6)])
        let (store, ops, id) = try makeSingleSegmentFixture(
            segment: Segment(recordingId: 0, start: 0, end: 1.6, text: "nous partons demain"),
            words: original)
        let segmentId = try XCTUnwrap(store.loadDocument(recordingId: id)?.segments.first?.id)

        let undo = try ops.updateText(segmentId: segmentId, text: "nous partons lundi")
        let edited = try storedWords(store, recordingId: id)
        let redo = try ops.revert(undo)
        XCTAssertEqual(try storedWords(store, recordingId: id).map(\.start), original.map(\.start))

        try ops.revert(redo)

        let redone = try storedWords(store, recordingId: id)
        XCTAssertEqual(redone.map(\.text), edited.map(\.text))
        XCTAssertEqual(redone.map(\.start), edited.map(\.start))
        XCTAssertEqual(redone.map(\.end), edited.map(\.end))
    }

    func testAnnotationsAreUndoableAndRedoable() throws {
        let (store, ops, id) = try makeFixture()

        let (bookmark, undoAdd) = try ops.addAnnotation(
            Annotation(recordingId: id, kind: .bookmark, start: 1, text: "à revoir"))
        var renamed = bookmark
        renamed.text = "vu"
        let undoUpdate = try ops.updateAnnotation(renamed)
        XCTAssertEqual(try store.annotations(recordingId: id).first?.text, "vu")

        try ops.revert(undoUpdate)
        XCTAssertEqual(try store.annotations(recordingId: id).first?.text, "à revoir")
        let redoAdd = try ops.revert(undoAdd)
        XCTAssertTrue(try store.annotations(recordingId: id).isEmpty)
        try ops.revert(redoAdd)
        XCTAssertEqual(try store.annotations(recordingId: id).map(\.id), [bookmark.id])

        let undoDelete = try ops.deleteAnnotation(id: try XCTUnwrap(bookmark.id))
        XCTAssertTrue(try store.annotations(recordingId: id).isEmpty)
        try ops.revert(undoDelete)
        XCTAssertEqual(try store.annotations(recordingId: id).first?.text, "à revoir")
    }

    /// Régénérer les chapitres écrasait des titres retouchés ; « Effacer les chapitres » ne
    /// se défaisait pas.
    func testRegeneratingOrClearingChaptersCanBeUndone() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recording = try store.insert(
            Recording(sourcePath: "/tmp/long.wav", title: "Long", duration: 900))
        let id = try XCTUnwrap(recording.id)
        try store.replaceTranscript(
            recordingId: id, speakers: [],
            segments: (0..<30).map {
                (Segment(recordingId: id, start: Double($0) * 30, end: Double($0) * 30 + 25, text: "Point \($0)"), [Word]())
            },
            labelForSegment: [:])
        let ops = SpeakerOperations(store: store)
        var (chapters, _) = try ops.generateChapters(recordingId: id)
        chapters[0].text = "Ouverture de séance"
        try ops.updateAnnotation(chapters[0])

        let undoRegenerate = try ops.generateChapters(recordingId: id).undo
        XCTAssertFalse(try store.annotations(recordingId: id, kind: .chapter).contains { $0.text == "Ouverture de séance" })
        try ops.revert(undoRegenerate)
        XCTAssertEqual(try store.annotations(recordingId: id, kind: .chapter).first?.text, "Ouverture de séance")

        let undoClear = try ops.clearChapters(recordingId: id)
        XCTAssertEqual(try store.chapterCount(recordingId: id), 0)
        try ops.revert(undoClear)
        XCTAssertEqual(try store.chapterCount(recordingId: id), chapters.count)
    }

    // MARK: - D4-16 · « Tout remplacer » s'annule d'un seul coup

    func testReplaceAllIsUndoneInOneStepWithTheOriginalTimings() throws {
        let (store, _, id) = try makeFixture()
        let before = try XCTUnwrap(store.loadDocument(recordingId: id))
        let search = DocumentSearch(store: store)

        // « deux » et « quatre » : deux segments touchés, une seule annulation.
        let replacement = try search.replaceAll("e", with: "É", in: before)
        XCTAssertEqual(replacement.count, 2)
        XCTAssertFalse(replacement.token.isEmpty)

        try search.undoReplacement(replacement)

        let after = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(after.segments.map(\.text), before.segments.map(\.text))
        XCTAssertEqual(after.words.mapValues { $0.map(\.start) }, before.words.mapValues { $0.map(\.start) })
        XCTAssertEqual(after.words.mapValues { $0.map(\.text) }, before.words.mapValues { $0.map(\.text) })
    }

    // MARK: - D4-12, D4-24 · Fiches et empreintes

    func testRenamingAProfileRenamesTheSpeakersThatCarryItsName() throws {
        let (store, ops, id) = try makeFixture()
        var document = try XCTUnwrap(store.loadDocument(recordingId: id))
        var first = try XCTUnwrap(document.speakers.first)
        var second = try XCTUnwrap(document.speakers.last)
        first.embeddingVector = [1, 0]
        second.embeddingVector = [0, 1]
        let voiced = [first, second]
        try store.database.write { db in for speaker in voiced { try speaker.update(db) } }
        let person = try ops.linkToPerson(speakerId: first.id!, personName: "Mari").person
        try ops.linkToPerson(speakerId: second.id!, personId: person.id!)
        try ops.rename(speakerId: second.id!, to: "Marie en visio")

        let undo = try ops.renamePerson(personId: person.id!, to: "Marie")

        document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(document.speakers.first { $0.id == first.id }?.displayName, "Marie")
        XCTAssertEqual(
            document.speakers.first { $0.id == second.id }?.displayName, "Marie en visio",
            "un nom choisi à part n'est pas écrasé")
        XCTAssertEqual(try VoiceLibrary(store: store).allPeople().first?.person.name, "Marie")
        try ops.revert(undo)
        XCTAssertEqual(try VoiceLibrary(store: store).allPeople().first?.person.name, "Mari")
    }

    func testUndoingAnEnrollmentRemovesTheProfileItCreatedAndTheVoicePrint() throws {
        let (store, ops, id) = try makeFixture()
        var speaker = try XCTUnwrap(store.loadDocument(recordingId: id)?.speakers.first)
        speaker.embeddingVector = [1, 0, 0]
        let voiced = speaker
        try store.database.write { db in try voiced.update(db) }
        XCTAssertTrue(voiced.hasVoicePrint)

        let (_, undo) = try ops.linkToPerson(speakerId: speaker.id!, personName: "Marie")
        XCTAssertEqual(try VoiceLibrary(store: store).allPeople().first?.embeddingCount, 1)

        try ops.revert(undo)

        XCTAssertTrue(
            try VoiceLibrary(store: store).allPeople().isEmpty,
            "la fiche créée par l'enrôlement part avec lui")
        let restored = try XCTUnwrap(store.loadDocument(recordingId: id)?.speakers.first)
        XCTAssertNil(restored.personId)
        XCTAssertEqual(restored.displayName, speaker.displayName)
        try store.database.read { db in XCTAssertEqual(try VoiceEmbedding.fetchCount(db), 0) }
    }

    func testEnrollingTwiceDoesNotDuplicateTheVoicePrintAndDetachingIsUndoable() throws {
        let (store, ops, id) = try makeFixture()
        var speaker = try XCTUnwrap(store.loadDocument(recordingId: id)?.speakers.first)
        speaker.embeddingVector = [1, 0, 0]
        let voiced = speaker
        try store.database.write { db in try voiced.update(db) }

        try ops.linkToPerson(speakerId: speaker.id!, personName: "Marie")
        try ops.linkToPerson(speakerId: speaker.id!, personName: "Marie")
        XCTAssertEqual(
            try VoiceLibrary(store: store).allPeople().first?.embeddingCount, 1,
            "réenrôler le même locuteur ne dépose pas une seconde fois sa voix")

        let undoDetach = try ops.detachFromPerson(speakerId: speaker.id!)
        XCTAssertEqual(try VoiceLibrary(store: store).allPeople().first?.embeddingCount, 0)
        try ops.revert(undoDetach)
        XCTAssertEqual(try VoiceLibrary(store: store).allPeople().first?.embeddingCount, 1)
        XCTAssertEqual(
            try store.loadDocument(recordingId: id)?.speakers.first?.resolvedName, "Marie")
    }

    func testMovingASpeakerToAnotherProfileTakesItsVoiceAlong() throws {
        let (store, ops, id) = try makeFixture()
        var speaker = try XCTUnwrap(store.loadDocument(recordingId: id)?.speakers.first)
        speaker.embeddingVector = [1, 0, 0]
        let voiced = speaker
        try store.database.write { db in try voiced.update(db) }

        try ops.linkToPerson(speakerId: speaker.id!, personName: "Claire")
        try ops.linkToPerson(speakerId: speaker.id!, personName: "Marie")

        let people = try VoiceLibrary(store: store).allPeople()
        XCTAssertEqual(people.first { $0.person.name == "Claire" }?.embeddingCount, 0)
        XCTAssertEqual(people.first { $0.person.name == "Marie" }?.embeddingCount, 1)
    }

    func testPreferredSurvivorIsTheIdentifiedSpeakerOrNoneWhenTwoIdentitiesClash() {
        let anonymous = Speaker(id: 1, recordingId: 1, engineLabel: "S1", displayName: "x", speakingTime: 90)
        let marie = Speaker(
            id: 2, recordingId: 1, engineLabel: "S2", displayName: "Marie", isNamed: true,
            speakingTime: 10)
        let paul = Speaker(
            id: 3, recordingId: 1, engineLabel: "S3", displayName: "Paul", isNamed: true,
            speakingTime: 10)

        XCTAssertEqual(SpeakerOperations.preferredSurvivor(among: [anonymous, marie]), 2)
        XCTAssertNil(SpeakerOperations.preferredSurvivor(among: [anonymous, marie, paul]))
        XCTAssertEqual(SpeakerOperations.preferredSurvivor(among: [anonymous]), 1)

        // La même personne, rattachée à sa fiche d'un côté et seulement nommée de l'autre.
        let linkedMarie = Speaker(
            id: 4, recordingId: 1, engineLabel: "S4", displayName: "Marie", isNamed: true,
            personId: 9, speakingTime: 5)
        XCTAssertEqual(
            SpeakerOperations.preferredSurvivor(among: [anonymous, marie, linkedMarie]), 4,
            "celui qui porte la fiche l'emporte, sans conflit d'identité")
    }

    func testMergingTwoSpeakersNamedAlikeKeepsTheProfile() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recording = try store.insert(Recording(sourcePath: "/tmp/f.wav", title: "F"))
        let id = try XCTUnwrap(recording.id)
        let marie = try VoiceLibrary(store: store).createPerson(name: "Marie")
        try store.replaceTranscript(
            recordingId: id,
            speakers: [
                Speaker(recordingId: id, engineLabel: "S1", displayName: "x", colorIndex: 0),
                Speaker(
                    recordingId: id, engineLabel: "S2", displayName: "Marie", isNamed: true,
                    personId: marie.id, colorIndex: 1),
                Speaker(
                    recordingId: id, engineLabel: "S3", displayName: "Marie", isNamed: true,
                    colorIndex: 2),
            ],
            segments: [
                (Segment(recordingId: id, start: 0, end: 1, text: "a"), []),
                (Segment(recordingId: id, start: 1, end: 2, text: "b"), []),
                (Segment(recordingId: id, start: 2, end: 3, text: "c"), []),
            ],
            labelForSegment: [0: "S1", 1: "S2", 2: "S3"])
        let speakers = try XCTUnwrap(store.loadDocument(recordingId: id)).speakers

        try SpeakerOperations(store: store).merge(
            speakerIds: speakers.compactMap(\.id), into: try XCTUnwrap(speakers.first?.id))

        let merged = try XCTUnwrap(store.loadDocument(recordingId: id)?.speakers)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.resolvedName, "Marie")
        XCTAssertEqual(merged.first?.personId, marie.id)
    }

    // MARK: - D4-11 · Marquer un passage comme relu

    func testMarkingAPassageAsReviewedTakesItOutOfTheQueueAndUndoPutsItBack() throws {
        let (store, ops, id) = try makeSingleSegmentFixture(
            segment: Segment(
                recordingId: 0, start: 0, end: 2, text: "deux voix", averageConfidence: 0.4,
                hasOverlap: true),
            words: [])
        let segmentId = try XCTUnwrap(store.loadDocument(recordingId: id)?.segments.first?.id)
        var uncertain = SearchFilters()
        uncertain.onlyLowConfidence = true
        XCTAssertEqual(try store.search(filters: uncertain).count, 1)

        let undo = try ops.markReviewed(segmentIds: [segmentId])
        var queue = ReviewQueue(document: try XCTUnwrap(store.loadDocument(recordingId: id)))
        XCTAssertTrue(queue.items.isEmpty)
        XCTAssertEqual(queue.reviewedCount, 1)

        XCTAssertTrue(
            try store.search(filters: uncertain).isEmpty,
            "« passages incertains » ne montre plus ce qui a été relu")

        try ops.revert(undo)
        queue = ReviewQueue(document: try XCTUnwrap(store.loadDocument(recordingId: id)))
        XCTAssertEqual(queue.items.map(\.reason), [.overlap])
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
