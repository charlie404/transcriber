import AVFoundation
import CoreAudio
import CoreMedia
import Foundation
import ScreenCaptureKit
import XCTest

@testable import TranscriberCore

/// Non-régressions du lot audio : alignement des deux voies d'un enregistrement, pannes de
/// capture signalées, lecture des fichiers multicanaux et coût de la réduction de bruit.
final class AudioRegressionTests: XCTestCase {

    // MARK: - Outils

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("audio-regression-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    /// Bruit reproductible : `SystemRandomNumberGenerator` interdirait de figer une référence
    /// de sortie, or c'est justement ce que vérifie le test d'identité du débruitage.
    private func noisyTone(count: Int, amplitude: Float = 0.3) -> [Float] {
        var state: UInt64 = 0x2545_F491_4F6C_DD1D
        var samples = [Float](repeating: 0, count: count)
        for index in 0..<count {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let noise = Float(Int32(truncatingIfNeeded: state >> 33)) / Float(Int32.max) * 0.05
            samples[index] = amplitude * sin(2 * .pi * 440 * Float(index) / 16000) + noise
        }
        return samples
    }

    private func channels(of url: URL) throws -> [[Float]] {
        try AudioNormalizer.loadChannels(url)
    }

    /// Première trame non silencieuse d'une voie.
    private func firstSignalFrame(_ samples: [Float], threshold: Float = 0.01) -> Int? {
        samples.firstIndex { abs($0) > threshold }
    }

    // MARK: - Alignement des deux voies (constat 28)

    /// La capture système démarre plusieurs centaines de millisecondes après le micro : sans
    /// base de temps commune, sa voix se retrouve avancée d'autant sur toute la durée.
    func testAlignsChannelsOnCaptureTimestampsRatherThanArrivalOrder() throws {
        let url = try temporaryDirectory().appendingPathComponent("aligned.wav")
        let writer = try StereoWriter(url: url, sampleRate: 16000, stereo: true)

        let start = 10_000.0  // instant arbitraire de l'horloge hôte
        writer.appendLeft([Float](repeating: 0.5, count: 16000), at: start)
        writer.appendRight([Float](repeating: -0.5, count: 16000), at: start + 0.8)
        let duration = try writer.finish()

        XCTAssertEqual(duration, 1.8, accuracy: 0.01, "le fichier couvre les deux voies")

        let voices = try channels(of: url)
        XCTAssertEqual(voices.count, 2)
        XCTAssertEqual(firstSignalFrame(voices[0]), 0, "le micro commence bien à zéro")
        let systemStart = try XCTUnwrap(firstSignalFrame(voices[1]))
        XCTAssertEqual(
            systemStart, 12800, accuracy: 32,
            "la voie système doit être précédée de 0,8 s de silence, pas collée au début")
    }

    /// Un flux ininterrompu ne se replace pas bloc par bloc sur son horodatage. Le
    /// rééchantillonnage de 48 vers 16 kHz ne rend jamais exactement les 1365,33 trames que
    /// l'horodatage désigne pour un bloc de 4096 : chaque bloc était comblé d'un zéro ou rogné
    /// d'un échantillon, soit une rupture toutes les 85 ms et un grésillement continu.
    func testKeepsResampledBlocksContiguousDespiteTimestampRounding() throws {
        let url = try temporaryDirectory().appendingPathComponent("continuous.wav")
        let writer = try StereoWriter(url: url, sampleRate: 16000, stereo: false)

        let start = 1_000.0
        let blockDuration = 4096.0 / 48000  // le tap d'entrée sert 4096 trames à 48 kHz
        var appended = 0
        for block in 0..<40 {
            // Le convertisseur rend tantôt 1365 trames, tantôt 1366 : c'est cet écart avec
            // l'horodatage qui était comblé ou rogné.
            let count = block % 3 == 0 ? 1366 : 1365
            writer.appendLeft(
                [Float](repeating: 0.5, count: count),
                at: start + Double(block) * blockDuration)
            appended += count
        }
        _ = try writer.finish()

        let microphone = try channels(of: url)[0]
        XCTAssertEqual(
            microphone.count, appended, "aucun échantillon n'est ni perdu ni comblé de silence")
        XCTAssertNil(
            microphone.firstIndex { $0 < 0.4 },
            "aucun zéro ne doit s'intercaler entre deux blocs consécutifs")
    }

    /// Une voie qui s'interrompt puis reprend doit retrouver sa place, et non repartir à la
    /// suite de ce qui a été écrit entre-temps.
    func testPutsResumedChannelBackAtItsAbsoluteFrame() throws {
        let url = try temporaryDirectory().appendingPathComponent("resumed.wav")
        let writer = try StereoWriter(url: url, sampleRate: 16000, stereo: true)

        let start = 500.0
        writer.appendRight([Float](repeating: -0.5, count: 32000), at: start)
        writer.appendLeft([Float](repeating: 0.5, count: 8000), at: start)
        // Coupure d'une seconde, puis reprise du micro.
        writer.appendLeft([Float](repeating: 0.5, count: 8000), at: start + 1.5)
        _ = try writer.finish()

        let microphone = try channels(of: url)[0]
        XCTAssertEqual(microphone.count, 32000)
        XCTAssertGreaterThan(abs(microphone[7999]), 0.4, "avant la coupure, le micro parle")
        XCTAssertLessThan(abs(microphone[12000]), 0.01, "la coupure est comblée par du silence")
        XCTAssertGreaterThan(
            abs(microphone[24500]), 0.4, "la reprise retombe à sa trame absolue, pas plus tôt")
    }

    // MARK: - Panne d'une source (constat 30)

    /// Quand le flux système meurt en cours de route, la voie micro ne doit plus être retenue :
    /// elle grossissait jusqu'à l'arrêt, à raison de 64 ko par seconde.
    func testWritesMicrophoneBacklogOnceSystemChannelIsClosed() throws {
        let url = try temporaryDirectory().appendingPathComponent("halfdead.wav")
        let writer = try StereoWriter(url: url, sampleRate: 16000, stereo: true)

        let start = 42.0
        writer.appendRight([Float](repeating: -0.4, count: 16000), at: start)
        writer.appendLeft([Float](repeating: 0.4, count: 48000), at: start)
        XCTAssertEqual(writer.bufferedFrames, 32000, "le micro attend la voie système")

        writer.closeRight()
        XCTAssertEqual(writer.bufferedFrames, 0, "la voie fermée ne retient plus rien")

        let duration = try writer.finish()
        XCTAssertEqual(duration, 3.0, accuracy: 0.01)
        let voices = try channels(of: url)
        XCTAssertGreaterThan(abs(voices[0][40000]), 0.3, "le micro est bien écrit")
        XCTAssertLessThan(abs(voices[1][40000]), 0.01, "la voie système est comblée de silence")
    }

    /// L'arriéré est vidé par tranches : une heure de micro allouée en un seul tampon
    /// demandait plusieurs centaines de mégaoctets au moment de l'arrêt.
    func testFlushesBacklogLargerThanOneChunk() throws {
        let url = try temporaryDirectory().appendingPathComponent("chunked.wav")
        let writer = try StereoWriter(url: url, sampleRate: 16000, stereo: false)

        let count = (1 << 18) + 12345
        writer.appendLeft([Float](repeating: 0.2, count: count))
        let duration = try writer.finish()

        XCTAssertEqual(duration, Double(count) / 16000, accuracy: 0.001)
        XCTAssertEqual(try AVAudioFile(forReading: url).length, Int64(count))
    }

    // MARK: - Échec d'écriture (constat 29)

    /// Une écriture qui échoue (disque plein, volume débranché) perdait ses échantillons tout
    /// en gonflant la durée annoncée, et `stop()` rendait un succès.
    func testReportsWriteFailureInsteadOfCountingLostFrames() throws {
        let url = try temporaryDirectory().appendingPathComponent("failing.wav")
        let counter = CallCounter()
        let writer = try StereoWriter(
            url: url, sampleRate: 16000, stereo: false,
            writeProbe: { _ in
                if counter.next() > 1 { throw TranscriberError.invalidOperation("disque plein") }
            })

        writer.appendLeft([Float](repeating: 0.3, count: (1 << 18) * 2))
        XCTAssertThrowsError(try writer.finish(), "l'échec doit remonter à l'appelant")

        let written = try AVAudioFile(forReading: url).length
        XCTAssertEqual(
            written, Int64(1 << 18), "seules les trames réellement écrites sont sur le disque")
    }

    // MARK: - Reprise après changement de périphérique (constat 2)

    func testFallsBackToDefaultInputWhenPinnedDeviceDisappears() {
        let chosen = RecordingSession.recoveryDeviceID(
            pinned: 77, available: [12, 34], fallback: 12)
        XCTAssertEqual(chosen, 12, "un périphérique débranché ne revient pas : il faut l'entrée par défaut")
    }

    func testKeepsPinnedInputWhileItRemainsAvailable() {
        let chosen = RecordingSession.recoveryDeviceID(
            pinned: 34, available: [12, 34], fallback: 12)
        XCTAssertEqual(chosen, 34)
    }

    /// Le moteur d'entrée publie un changement de configuration à son propre démarrage, avant
    /// que le tap n'ait livré son premier bloc. Le traiter comme une coupure le relançait, et
    /// ce redémarrage publiait à son tour un changement : sept relances par seconde, un tap
    /// démonté avant chaque premier bloc, un fichier qui restait vide et un chronomètre qui
    /// tournait quand même.
    func testIgnoresConfigurationChangeWhileMicrophoneKeepsDelivering() {
        let outcome = RecordingSession.configurationChangeOutcome(
            framesBefore: 0, framesAfter: 8192, isRecording: true, sameEngine: true)
        XCTAssertEqual(outcome, .ignore, "un moteur qui livre encore ne doit pas être relancé")
    }

    func testRecoversWhenMicrophoneStopsDeliveringAfterConfigurationChange() {
        let outcome = RecordingSession.configurationChangeOutcome(
            framesBefore: 48000, framesAfter: 48000, isRecording: true, sameEngine: true)
        XCTAssertEqual(outcome, .recover, "un tap qui s'est tu appelle une reprise")
    }

    /// Un changement peut arriver après qu'une reprise a déjà remplacé le moteur : le
    /// rattraper couperait un micro qui vient de repartir.
    func testIgnoresConfigurationChangeAimedAtAReplacedEngine() {
        let outcome = RecordingSession.configurationChangeOutcome(
            framesBefore: 48000, framesAfter: 48000, isRecording: true, sameEngine: false)
        XCTAssertEqual(outcome, .ignore)
    }

    // MARK: - Audio du système

    /// Le tampon rendu pointait sur la mémoire du `CMBlockBuffer`, libérée à la sortie de la
    /// fonction, et le format était lu à une adresse déjà rendue : `AVAudioPCMBuffer` levait
    /// une exception ObjC sur un format devenu non-PCM et l'application tombait dès le premier
    /// bloc d'audio système.
    func testKeepsSystemAudioSamplesAfterTheSourceBlockIsReleased() throws {
        let format = try XCTUnwrap(
            AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2,
                interleaved: false))
        var extracted: AVAudioPCMBuffer?
        do {
            let sample = try makeAudioSampleBuffer(frames: 512, format: format)
            extracted = SystemAudioCapture.audioBuffer(from: sample)
        }
        let buffer = try XCTUnwrap(extracted, "le bloc doit être exploitable")

        XCTAssertEqual(buffer.format.commonFormat, .pcmFormatFloat32)
        XCTAssertEqual(buffer.format.sampleRate, 48000)
        XCTAssertEqual(buffer.format.channelCount, 2)
        XCTAssertEqual(buffer.frameLength, 512)

        let left = try XCTUnwrap(buffer.floatChannelData?[0])
        let right = try XCTUnwrap(buffer.floatChannelData?[1])
        XCTAssertEqual(left[100], 100 / 512.0, accuracy: 0.0001)
        XCTAssertEqual(right[100], 200 / 512.0, accuracy: 0.0001)
    }

    /// Construit un bloc d'échantillons comparable à ceux que sert ScreenCaptureKit :
    /// float32 non entrelacé, une rampe par canal.
    private func makeAudioSampleBuffer(frames: Int, format: AVAudioFormat) throws -> CMSampleBuffer {
        let source = try XCTUnwrap(
            AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        source.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<Int(format.channelCount) {
            let samples = try XCTUnwrap(source.floatChannelData?[channel])
            for index in 0..<frames {
                samples[index] = Float(channel + 1) * Float(index) / Float(frames)
            }
        }

        var asbd = format.streamDescription.pointee
        var description: CMAudioFormatDescription?
        XCTAssertEqual(
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                magicCookieSize: 0, magicCookie: nil, extensions: nil,
                formatDescriptionOut: &description), noErr)

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(format.sampleRate)),
            presentationTimeStamp: CMTime(value: 0, timescale: CMTimeScale(format.sampleRate)),
            decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        XCTAssertEqual(
            CMSampleBufferCreate(
                allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
                makeDataReadyCallback: nil, refcon: nil, formatDescription: description,
                sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample), noErr)
        let buffer = try XCTUnwrap(sample)
        XCTAssertEqual(
            CMSampleBufferSetDataBufferFromAudioBufferList(
                buffer, blockBufferAllocator: kCFAllocatorDefault,
                blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0,
                bufferList: source.audioBufferList), noErr)
        XCTAssertEqual(CMSampleBufferSetDataReady(buffer), noErr)
        return buffer
    }

    /// Une reprise impossible restait muette : chronomètre et vumètre continuaient comme si
    /// de rien n'était pendant que le fichier cessait de grossir.
    func testReportsMicrophoneLossAndDropsMeterWhenRecoveryFails() async throws {
        let url = try temporaryDirectory().appendingPathComponent("lost.wav")
        let session = RecordingSession(destination: url, sources: .microphoneOnly)
        var levels = await session.levelStream().makeAsyncIterator()

        await session.noteMicrophoneInterruption()
        let interrupted = await session.captureDiagnostics
        XCTAssertNotNil(interrupted.microphoneInterruptedAt)
        XCTAssertFalse(interrupted.microphoneRecoveryFailed)

        await session.noteMicrophoneRecoveryFailure()
        let report = await session.captureDiagnostics
        XCTAssertTrue(report.microphoneRecoveryFailed)

        let published = await levels.next()
        XCTAssertEqual(published?.microphone, 0, "le vumètre ne doit pas rester figé")
    }

    /// La panne du flux système était rangée dans une propriété que personne ne lisait.
    func testExposesSystemCaptureFailureInDiagnostics() async throws {
        let url = try temporaryDirectory().appendingPathComponent("system.wav")
        let session = RecordingSession(destination: url, sources: .systemOnly)

        await session.noteSystemFailure("Stream stopped")
        let report = await session.captureDiagnostics
        XCTAssertEqual(report.systemFailure, "Stream stopped")
    }

    // MARK: - Fichiers multicanaux (constats 31 et 32)

    private func writeStereoFixture(in directory: URL, seconds: Int = 1) throws -> URL {
        let url = directory.appendingPathComponent("stereo.wav")
        let writer = try StereoWriter(url: url, sampleRate: 16000, stereo: true)
        writer.appendLeft([Float](repeating: 0.8, count: 16000 * seconds))
        writer.appendRight([Float](repeating: 0.1, count: 16000 * seconds))
        _ = try writer.finish()
        return url
    }

    /// La lecture imposait un tampon mono et échouait en -50 sur tout enregistrement à deux
    /// voies : le prétraitement était alors sauté sans un mot.
    func testLoadsSamplesFromStereoFile() throws {
        let source = try writeStereoFixture(in: try temporaryDirectory())
        let mixed = try AudioNormalizer.loadSamples(source)
        XCTAssertEqual(mixed.count, 16000)
        XCTAssertEqual(mixed[8000], 0.45, accuracy: 0.01, "les deux voies sont mélangées")

        let voices = try AudioNormalizer.loadChannels(source)
        XCTAssertEqual(voices.count, 2)
        XCTAssertEqual(voices[0][8000], 0.8, accuracy: 0.01)
        XCTAssertEqual(voices[1][8000], 0.1, accuracy: 0.01)
    }

    /// Le traitement écrivait toujours un fichier mono : appliqué à un enregistrement à
    /// sources séparées, il aurait effacé la séparation dont dépend la diarisation par canal.
    func testEnhancementKeepsChannelsSeparated() throws {
        let directory = try temporaryDirectory()
        let source = try writeStereoFixture(in: directory)
        let destination = directory.appendingPathComponent("enhanced.wav")

        let produced = try XCTUnwrap(
            AudioEnhancement.process(
                audioURL: source, destination: destination,
                options: AudioEnhancement.Options(normalizeLoudness: true)))

        XCTAssertEqual(AudioNormalizer.channelCount(of: produced), 2)
        let voices = try AudioNormalizer.loadChannels(produced)
        XCTAssertGreaterThan(
            AudioEnhancement.loudness(of: voices[0]),
            AudioEnhancement.loudness(of: voices[1]) + 10,
            "l'écart de niveau entre micro et système doit survivre à la mise à niveau")
    }

    /// Sans forme d'onde, la timeline du document reste vide : le calcul des crêtes échouait
    /// sur tout fichier à deux voies.
    func testComputesWaveformForStereoFile() throws {
        let source = try writeStereoFixture(in: try temporaryDirectory())
        let peaks = try AudioNormalizer.computeWaveform(fileURL: source, buckets: 100)
        XCTAssertFalse(peaks.isEmpty)
        XCTAssertGreaterThan(peaks.max() ?? 0, 0.9)
    }

    func testNormalizationStoresWaveformForSeparatedSources() async throws {
        let directory = try temporaryDirectory()
        let source = try writeStereoFixture(in: directory)
        let info = try await MediaInspector.inspect(source)

        let normalized = try await AudioNormalizer.normalize(
            source: source, info: info,
            destination: directory.appendingPathComponent("audio-16k.wav"),
            preserveChannels: true)

        XCTAssertEqual(AudioNormalizer.channelCount(of: normalized.url), 2)
        let waveform = try XCTUnwrap(normalized.waveformURL, "le fichier .peaks doit être écrit")
        XCTAssertFalse(AudioNormalizer.loadWaveform(at: waveform).isEmpty)
    }

    // MARK: - Réduction de bruit (constat 34)

    /// Référence figée sur le code d'origine : la suppression du spectrogramme complet ne
    /// doit rien changer au son produit.
    func testDenoiseProducesTheSameAudioAsBeforeTheRewrite() {
        let cleaned = AudioEnhancement.spectralDenoise(noisyTone(count: 40000), strength: 1.6)
        XCTAssertEqual(cleaned.count, 40000)

        var sum: Double = 0
        for value in cleaned { sum += Double(abs(value)) }
        XCTAssertEqual(sum, 1246.0262856656286, accuracy: 0.001)

        let reference: [(index: Int, value: Float)] = [
            (1, 1.659672e-08), (511, 0.01959909), (512, 0.02350309), (1023, 0.03902452),
            (5000, 0.0043846276), (20000, 0.0057375804), (39999, -0.01317364),
        ]
        for point in reference {
            XCTAssertEqual(cleaned[point.index], point.value, accuracy: 1e-7)
        }
    }

    /// Le spectrogramme complet coûtait 1,5 Go par heure d'audio, sans nécessité : une
    /// réunion de trois heures faisait tuer l'application par le système.
    func testDenoiseKeepsMemoryBoundedOnLongInput() {
        let signal = noisyTone(count: 16000 * 120)
        let sampler = FootprintSampler()
        sampler.start()
        let cleaned = AudioEnhancement.spectralDenoise(signal, strength: 1.6)
        let growth = sampler.stop()

        XCTAssertEqual(cleaned.count, signal.count)
        XCTAssertLessThan(
            growth, 25 * 1024 * 1024,
            "deux minutes d'audio demandaient 45 Mo de tampons de trames")
    }

    // MARK: - Date de prise de son

    func testReadsAnIsoCreationDateFromContainerTags() {
        let date = FFmpegTool.parseMediaDate("2026-03-14T09:30:00.000000Z")
        XCTAssertNotNil(date)
        let components = Calendar(identifier: .gregorian).dateComponents(
            in: TimeZone(secondsFromGMT: 0)!, from: try! XCTUnwrap(date))
        XCTAssertEqual(components.year, 2026)
        XCTAssertEqual(components.month, 3)
        XCTAssertEqual(components.day, 14)
    }

    func testReadsASpaceSeparatedCreationDate() {
        XCTAssertNotNil(FFmpegTool.parseMediaDate("2025-11-02 18:45:00"))
        XCTAssertNotNil(FFmpegTool.parseMediaDate("2024"))
    }

    func testIgnoresTheQuickTimeEpochAndFutureDates() {
        XCTAssertNil(
            FFmpegTool.parseMediaDate("1904-01-01T00:00:00Z"),
            "un appareil mal réglé écrit l'époque QuickTime : l'afficher tromperait")
        XCTAssertNil(FFmpegTool.parseMediaDate("2099-01-01T00:00:00Z"))
        XCTAssertNil(FFmpegTool.parseMediaDate("pas une date"))
    }

    func testEffectiveDateFallsBackToTheImportDate() {
        let imported = Date(timeIntervalSince1970: 1_800_000_000)
        let recorded = Date(timeIntervalSince1970: 1_700_000_000)
        let withoutDate = Recording(sourcePath: "/tmp/a.wav", title: "A", importedAt: imported)
        let withDate = Recording(
            sourcePath: "/tmp/b.wav", title: "B", importedAt: imported, recordedAt: recorded)

        XCTAssertEqual(withoutDate.effectiveDate, imported)
        XCTAssertEqual(
            withDate.effectiveDate, recorded,
            "un entretien de mars classé en septembre reste un entretien de mars")
    }

    // MARK: - Nom des enregistrements et écrasement (D2-02)

    private func date(_ text: String) throws -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return try XCTUnwrap(formatter.date(from: text))
    }

    /// Le nom s'arrêtait à la minute : une capture de 10:05:10 et une autre de 10:05:55
    /// visaient le même fichier, et la seconde effaçait l'audio de la première.
    func testRecordingsStartedInTheSameMinuteGetDistinctNames() throws {
        let directory = try temporaryDirectory()
        let first = RecordingFileNaming.newRecordingURL(
            in: directory, at: try date("2026-10-01 10:05:10"))
        XCTAssertEqual(first.lastPathComponent, "Recording 2026-10-01 10.05.10.wav")
        try Data([1]).write(to: first)

        let second = RecordingFileNaming.newRecordingURL(
            in: directory, at: try date("2026-10-01 10:05:55"))
        XCTAssertEqual(second.lastPathComponent, "Recording 2026-10-01 10.05.55.wav")
    }

    func testSameSecondCollisionReceivesASuffixInsteadOfTheSameName() throws {
        let directory = try temporaryDirectory()
        let moment = try date("2026-10-01 10:05:10")
        let first = RecordingFileNaming.newRecordingURL(in: directory, at: moment)
        try Data([1]).write(to: first)
        let second = RecordingFileNaming.newRecordingURL(in: directory, at: moment)
        try Data([1]).write(to: second)
        let third = RecordingFileNaming.newRecordingURL(in: directory, at: moment)

        XCTAssertEqual(second.lastPathComponent, "Recording 2026-10-01 10.05.10 2.wav")
        XCTAssertEqual(third.lastPathComponent, "Recording 2026-10-01 10.05.10 3.wav")
    }

    /// Un enregistrement abandonné qui attend sa reprise garde son nom : réutiliser celui-ci
    /// ferait écraser son marqueur par celui de la nouvelle capture.
    func testNameOfARecordingAwaitingRecoveryIsNotReused() throws {
        let directory = try temporaryDirectory()
        let moment = try date("2026-10-01 10:05:10")
        let abandoned = RecordingFileNaming.newRecordingURL(in: directory, at: moment)
        try Data([1]).write(to: RecordingRecovery.markerURL(forAudio: abandoned))

        let next = RecordingFileNaming.newRecordingURL(in: directory, at: moment)
        XCTAssertNotEqual(next, abandoned)
    }

    /// Le libellé traduit devient un composant de chemin : une traduction portant « / » ou
    /// « : » ferait échouer la capture.
    func testTranslatedTitleIsMadeSafeForTheFileSystem() throws {
        let directory = try temporaryDirectory()
        let url = RecordingFileNaming.newRecordingURL(
            in: directory, at: try date("2026-10-01 10:05:10"),
            title: { "Enregistrement : \($0)/brouillon" })
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL, directory.standardizedFileURL)
        XCTAssertFalse(url.lastPathComponent.contains(":"))

        let fallback = RecordingFileNaming.newRecordingURL(
            in: directory, at: try date("2026-10-01 10:05:10"), title: { _ in "..." })
        XCTAssertEqual(fallback.lastPathComponent, "2026-10-01 10.05.10.wav")
    }

    /// L'écrivain supprimait tout fichier présent avant d'écrire : deux sessions visant le
    /// même chemin effaçaient la première sans un message.
    func testWriterRefusesToOverwriteAnExistingRecording() throws {
        let url = try temporaryDirectory().appendingPathComponent("Recording 2026-10-01 10.05.wav")
        let first = try StereoWriter(url: url, sampleRate: 16000, stereo: false)
        first.appendLeft([Float](repeating: 0.4, count: 16000))
        _ = try first.finish()
        let original = try Data(contentsOf: url)

        XCTAssertThrowsError(
            try StereoWriter(url: url, sampleRate: 16000, stereo: false),
            "un second écrivain sur le même chemin doit échouer")
        XCTAssertEqual(
            try Data(contentsOf: url), original, "le premier enregistrement doit rester intact")
    }

    func testSessionDoesNotStartOverAnExistingFile() async throws {
        let url = try temporaryDirectory().appendingPathComponent("existing.wav")
        let original = Data(repeating: 7, count: 100)
        try original.write(to: url)
        let before = ActivityGuard.activeCount

        let session = RecordingSession(
            destination: url, sources: .microphoneOnly, environment: captureEnvironment())
        await assertStartFails(session)

        XCTAssertEqual(try Data(contentsOf: url), original, "le fichier présent reste intact")
        XCTAssertEqual(ActivityGuard.activeCount, before, "le verrou de veille est rendu")
    }

    /// `start()` se suspend devant la demande d'autorisation : un second appel arrivé
    /// entre-temps ouvrait une seconde capture sur le même fichier et remplaçait le verrou de
    /// veille de la première, qui finissait relâché dès la fin du démarrage.
    func testSecondStartDuringThePermissionPromptDoesNothing() async throws {
        let url = try temporaryDirectory().appendingPathComponent("twice.wav")
        var environment = captureEnvironment()
        environment.requestMicrophone = {
            try? await Task.sleep(for: .milliseconds(100))
            return .granted
        }
        let before = ActivityGuard.activeCount
        let session = RecordingSession(destination: url, sources: .microphoneOnly, environment: environment)

        async let first: Void = session.start()
        async let second: Void = session.start()
        try await first
        try await second

        XCTAssertEqual(ActivityGuard.activeCount, before + 1, "une seule capture tient la veille")
        _ = try await session.stop()
        XCTAssertEqual(ActivityGuard.activeCount, before)
    }

    // MARK: - Disque plein (D2-10)

    /// 64 000 octets par seconde en deux voies : un volume qui ne tient pas une minute
    /// serait plein avant la fin de la première.
    func testRefusesToStartWhenTheDiskCannotHoldAMinute() async throws {
        let url = try temporaryDirectory().appendingPathComponent("full.wav")
        let before = ActivityGuard.activeCount
        let session = RecordingSession(
            destination: url, sources: .both,
            environment: captureEnvironment(availableBytes: 1_000_000))

        await assertStartFails(session)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: url.path), "aucun fichier vide ne doit rester")
        XCTAssertEqual(ActivityGuard.activeCount, before)
    }

    func testReportsRemainingRecordingTimeFromTheStart() async throws {
        let url = try temporaryDirectory().appendingPathComponent("space.wav")
        let session = RecordingSession(
            destination: url, sources: .both,
            environment: captureEnvironment(availableBytes: 64_000_000))
        try await session.start()

        let report = await session.captureDiagnostics
        XCTAssertEqual(report.remainingDiskSeconds ?? 0, 1000, accuracy: 0.5)
        _ = try await session.stop()
    }

    /// L'échec d'écriture ne remontait qu'à l'arrêt : chronomètre et vumètres tournaient
    /// pendant que plus rien n'arrivait sur le disque.
    func testWriteFailureIsReportedWhileStillRecording() async throws {
        let url = try temporaryDirectory().appendingPathComponent("failing.wav")
        let counter = CallCounter()
        let session = RecordingSession(
            destination: url, sources: .microphoneOnly,
            environment: captureEnvironment(writeProbe: { _ in
                if counter.next() > 1 { throw TranscriberError.invalidOperation("disque plein") }
            }))
        try await session.start()

        await session.handleMicrophone(samples: [Float](repeating: 0.3, count: 1600), at: 1)
        let healthy = await session.captureDiagnostics
        XCTAssertNil(healthy.writeFailure)

        await session.handleMicrophone(samples: [Float](repeating: 0.3, count: 1600), at: 1.1)
        let report = await session.captureDiagnostics
        XCTAssertNotNil(
            report.writeFailure, "l'échec doit se lire pendant la capture, pas seulement à l'arrêt")

        do {
            _ = try await session.stop()
            XCTFail("l'arrêt doit encore signaler l'échec")
        } catch {}
    }

    /// Le début d'une capture interrompue par un disque plein n'était proposé qu'au lancement
    /// suivant : le marqueur portait le PID du processus encore vivant. Le dossier passe en
    /// lecture seule après le démarrage, comme un volume plein qui ne laisse plus créer de
    /// fichier : rendre le marqueur en le réécrivant échouait justement là.
    func testFailedStopOffersTheWrittenBeginningWithoutRelaunch() async throws {
        let workspace = Workspace(root: try temporaryDirectory().appendingPathComponent("ws"))
        try workspace.prepare()
        let url = workspace.recordingsDirectory.appendingPathComponent("cut.wav")
        let counter = CallCounter()
        let session = RecordingSession(
            destination: url, sources: .microphoneOnly,
            environment: captureEnvironment(writeProbe: { _ in
                if counter.next() > 1 { throw TranscriberError.invalidOperation("disque plein") }
            }))
        try await session.start()
        let directory = workspace.recordingsDirectory.path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: directory)
        }
        await session.handleMicrophone(samples: [Float](repeating: 0.3, count: 16000), at: 1)
        await session.handleMicrophone(samples: [Float](repeating: 0.3, count: 16000), at: 2)
        _ = try? await session.stop()

        let pending = RecordingRecovery.pendingRecoveries(in: workspace)
        XCTAssertEqual(pending.map(\.audioURL.lastPathComponent), ["cut.wav"])
        XCTAssertEqual(pending.first?.duration ?? 0, 1, accuracy: 0.05)
    }

    /// Session dont l'écriture échoue au second bloc, comme sur un volume qui se remplit
    /// pendant la capture. `atFailure` règle la place que le volume annonce à cet instant.
    private func sessionOnAFillingDisk(
        _ url: URL, failure: NSError,
        atFailure: @escaping @Sendable (DiskGauge) -> Void = { $0.bytes = 1_150_000 }
    ) async throws -> RecordingSession {
        let disk = DiskGauge(bytes: 50_000_000_000)
        let counter = CallCounter()
        let session = RecordingSession(
            destination: url, sources: .microphoneOnly,
            environment: captureEnvironment(disk: disk, writeProbe: { _ in
                guard counter.next() > 1 else { return }
                atFailure(disk)
                throw failure
            }))
        try await session.start()
        await session.handleMicrophone(samples: [Float](repeating: 0.3, count: 1600), at: 1)
        await session.handleMicrophone(samples: [Float](repeating: 0.3, count: 1600), at: 1.1)
        return session
    }

    /// Ce que lève `AVAudioFile` sur un volume rempli : un code de position de fichier, et non
    /// ENOSPC (relevé sur une image APFS remplie à ras bord, qui annonçait encore 1,15 Mo
    /// libres).
    private let fullVolumeError = NSError(domain: "com.apple.coreaudio.avfaudio", code: -40)

    /// L'alerte reprenait ce message brut : l'utilisateur lisait « error -40 » sans apprendre
    /// que le disque était plein, cas le plus courant d'un échec d'écriture.
    func testWriteFailureOnAFullDiskIsReportedAsAFullDisk() async throws {
        let url = try temporaryDirectory().appendingPathComponent("full.wav")
        let session = try await sessionOnAFillingDisk(url, failure: fullVolumeError)

        let report = await session.captureDiagnostics
        XCTAssertNotNil(report.writeFailure)
        XCTAssertTrue(report.diskFull)
        var watch = CaptureWatch(sources: .microphoneOnly)
        let alerts = watch.review(report)
        XCTAssertEqual(alerts, [.diskFull])
        XCTAssertTrue(alerts.first?.requiresStopping ?? false, "l'arrêt doit être mis en avant")
        XCTAssertFalse(
            alerts.first?.message.contains("-40") ?? true,
            "l'alerte doit dire que le disque est plein : \(alerts.first?.message ?? "")")
        _ = try? await session.stop()
    }

    /// L'arrêt levait la même erreur brute, que la fenêtre et la barre des menus affichent
    /// telle quelle.
    func testStopAfterTheDiskFilledUpSaysSo() async throws {
        let url = try temporaryDirectory().appendingPathComponent("full-stop.wav")
        let session = try await sessionOnAFillingDisk(url, failure: fullVolumeError)
        do {
            _ = try await session.stop()
            XCTFail("l'arrêt doit signaler l'échec")
        } catch {
            XCTAssertNotEqual(
                (error as NSError).domain, "com.apple.coreaudio.avfaudio",
                "l'erreur d'arrêt doit dire que le disque est plein : \(error.localizedDescription)")
            XCTAssertEqual(
                error.localizedDescription,
                TranscriberError.invalidOperation(RecordingSession.diskFilledUpMessage())
                    .localizedDescription)
        }
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: url.path), "le message promet le début gardé")
    }

    /// Un volume éjecté ou des droits retirés ne sont pas un disque plein : le message du
    /// système reste le seul à dire ce qui s'est passé.
    func testWriteFailureWithSpaceLeftKeepsTheSystemMessage() async throws {
        let url = try temporaryDirectory().appendingPathComponent("ejected.wav")
        let ejected = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteVolumeReadOnlyError)
        let session = try await sessionOnAFillingDisk(
            url, failure: ejected, atFailure: { _ in })

        let report = await session.captureDiagnostics
        XCTAssertFalse(report.diskFull)
        var watch = CaptureWatch(sources: .microphoneOnly)
        let alerts = watch.review(report)
        XCTAssertEqual(alerts, [.writeFailed(ejected.localizedDescription)])
        XCTAssertTrue(alerts.first?.requiresStopping ?? false)
        do {
            _ = try await session.stop()
            XCTFail("l'arrêt doit signaler l'échec")
        } catch {
            XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
            XCTAssertEqual((error as NSError).code, NSFileWriteVolumeReadOnlyError)
        }
    }

    /// La place « pour un usage important » compte ce que macOS saurait purger : elle peut
    /// rester confortable à l'instant où l'écriture échoue faute de place réellement libre.
    /// Une erreur qui porte elle-même ENOSPC, à quelque niveau qu'elle l'enveloppe, suffit
    /// aussi à conclure.
    func testFullDiskIsRecognizedFromTheFreeSpaceOrFromTheErrorItself() async throws {
        let directory = try temporaryDirectory()
        let purgeable = try await sessionOnAFillingDisk(
            directory.appendingPathComponent("purgeable.wav"), failure: fullVolumeError,
            atFailure: { disk in
                disk.importantBytes = 20_000_000_000
                disk.freeBytes = 1_150_000
            })
        let first = await purgeable.captureDiagnostics
        XCTAssertTrue(first.diskFull, "place libre épuisée, place purgeable confortable")
        _ = try? await purgeable.stop()

        let wrapped = NSError(
            domain: "com.apple.coreaudio.avfaudio", code: -40,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        let explicit = try await sessionOnAFillingDisk(
            directory.appendingPathComponent("enospc.wav"), failure: wrapped, atFailure: { _ in })
        let second = await explicit.captureDiagnostics
        XCTAssertTrue(second.diskFull, "ENOSPC dit le manque de place, quelle que soit la place annoncée")
        _ = try? await explicit.stop()
    }

    // MARK: - Transcription en direct (D2-04)

    /// Micro et système enregistrés ensemble, la configuration des réunions : le direct ne
    /// recevait rien et restait sur « En attente de parole » de bout en bout.
    func testLiveTranscriptionReceivesSamplesForEverySourceCombination() async throws {
        let combinations: [(CaptureSources, Float)] = [
            (.microphoneOnly, 0.4), (.systemOnly, 0.2), (.both, 0.3),
        ]
        for (sources, expected) in combinations {
            let url = try temporaryDirectory().appendingPathComponent("live.wav")
            let session = RecordingSession(
                destination: url, sources: sources, environment: captureEnvironment())
            let collector = SampleCollector()
            await session.onLiveSamples { collector.append($0) }
            try await session.start()

            let start = 1_000.0
            if sources.microphone {
                await session.handleMicrophone(
                    samples: [Float](repeating: 0.4, count: 1600), at: start)
            }
            if sources.systemAudio {
                await session.handleSystem(
                    samples: [Float](repeating: 0.2, count: 1600), level: 0.5, at: start)
            }

            let received = collector.all
            XCTAssertEqual(received.count, 1600, "sources \(sources)")
            XCTAssertEqual(received.last ?? 0, expected, accuracy: 0.001, "sources \(sources)")
            _ = try await session.stop()
        }
    }

    // MARK: - Texte en direct (D2-19)

    private func chunk(seconds: Double, overlap: Double) -> LiveChunk {
        LiveChunk(
            samples: [Float](repeating: 0, count: Int(seconds * 16000)), leadingOverlap: overlap,
            sampleRate: 16000)
    }

    private func words(_ items: [(String, Double, Double)]) -> TranscriptionOutput {
        TranscriptionOutput(
            text: items.map(\.0).joined(separator: " "),
            words: items.map { TranscribedWord(text: $0.0, start: $0.1, end: $0.2) })
    }

    /// Chaque passe reprend 0,4 s de la précédente : le mot de la jointure s'affichait deux
    /// fois, une par passe.
    func testLiveTextDoesNotRepeatTheWordsOfTheSharedZone() {
        var transcript = LiveTranscript()
        transcript.append(
            words([("Bonjour", 0.1, 0.5), ("à", 0.6, 0.7), ("tous", 3.7, 3.95)]),
            for: chunk(seconds: 4, overlap: 0))
        XCTAssertEqual(transcript.text, "Bonjour à tous")

        transcript.append(
            words([("tous", 0.1, 0.35), ("comment", 0.5, 0.9), ("allez-vous", 1.0, 1.6)]),
            for: chunk(seconds: 4, overlap: 0.4))
        XCTAssertEqual(transcript.text, "Bonjour à tous comment allez-vous")
    }

    /// Un mot coupé en fin de passe est mal reconnu ; la passe suivante l'entend en entier et
    /// le remplace.
    func testLiveTextReplacesAWordCutAtTheEndOfAPass() {
        var transcript = LiveTranscript()
        transcript.append(
            words([("Nous", 0.2, 0.5), ("comm", 3.85, 3.98)]), for: chunk(seconds: 4, overlap: 0))
        transcript.append(
            words([("commençons", 0.15, 0.7), ("maintenant", 0.8, 1.3)]),
            for: chunk(seconds: 4, overlap: 0.4))
        XCTAssertEqual(transcript.text, "Nous commençons maintenant")
    }

    func testLiveTextWithoutWordTimingsDropsTheRepeatedJoin() {
        var transcript = LiveTranscript()
        transcript.append(
            TranscriptionOutput(text: "On commence par le budget", words: []),
            for: chunk(seconds: 4, overlap: 0))
        transcript.append(
            TranscriptionOutput(text: "le budget, puis les recrutements", words: []),
            for: chunk(seconds: 4, overlap: 0.4))
        XCTAssertEqual(transcript.text, "On commence par le budget, puis les recrutements")
    }

    func testLiveBufferHandsOutOverlappingChunks() async {
        let buffer = LiveAudioBuffer(sampleRate: 16000, overlap: 0.4)
        await buffer.append([Float](repeating: 0.1, count: 3 * 16000))
        let early = await buffer.takeChunk(minimumSeconds: 4)
        XCTAssertNil(early, "moins de quatre secondes : rien à transcrire")

        await buffer.append([Float](repeating: 0.1, count: 16000))
        let first = await buffer.takeChunk(minimumSeconds: 4)
        XCTAssertEqual(first?.samples.count, 4 * 16000)
        XCTAssertEqual(first?.leadingOverlap, 0)

        await buffer.append([Float](repeating: 0.1, count: 4 * 16000))
        let second = await buffer.takeChunk(minimumSeconds: 4)
        XCTAssertEqual(second?.samples.count, 4 * 16000 + 6400)
        XCTAssertEqual(second?.leadingOverlap ?? 0, 0.4, accuracy: 0.0001)
    }

    // MARK: - Silence du son du système (G1-03)

    /// ScreenCaptureKit livre des zéros exacts quand rien ne joue : compter les trames ne
    /// disait pas si le son des autres participants arrivait.
    func testMeasuresTheOngoingSilenceOfTheSystemChannel() async throws {
        let url = try temporaryDirectory().appendingPathComponent("silence.wav")
        let session = RecordingSession(
            destination: url, sources: .systemOnly, environment: captureEnvironment())
        try await session.start()

        await session.handleSystem(samples: [Float](repeating: 0, count: 16000), level: 0, at: 1)
        var report = await session.captureDiagnostics
        XCTAssertFalse(report.systemCarriesSignal)
        XCTAssertEqual(report.systemSilence, 1, accuracy: 0.001)

        let speech = [Float](repeating: 0.2, count: 400) + [Float](repeating: 0, count: 800)
        await session.handleSystem(samples: speech, level: 0.4, at: 2)
        report = await session.captureDiagnostics
        XCTAssertTrue(report.systemCarriesSignal)
        XCTAssertEqual(report.systemSilentFrames, 800, "le silence repart du dernier son reçu")

        await session.handleSystem(samples: [Float](repeating: 0, count: 1600), level: 0, at: 2.1)
        report = await session.captureDiagnostics
        XCTAssertEqual(report.systemSilentFrames, 2400)
        _ = try await session.stop()
    }

    // MARK: - Guet de la capture (G1-03, D2-10)

    private func healthyReport(seconds: Double) -> CaptureDiagnostics {
        var report = CaptureDiagnostics()
        report.microphoneFrames = Int(seconds * 16000)
        report.microphoneCarriesSignal = true
        report.systemFrames = Int(seconds * 16000)
        report.systemCarriesSignal = true
        report.remainingDiskSeconds = 36_000
        return report
    }

    func testHealthyCaptureRaisesNoAlert() {
        var watch = CaptureWatch(sources: .both)
        XCTAssertEqual(watch.review(healthyReport(seconds: 5)), [])
        XCTAssertEqual(watch.review(healthyReport(seconds: 10)), [])
    }

    /// Le guet ne lisait jamais le silence du son du système : une réunion entière pouvait
    /// s'enregistrer sans la voix des autres, sans une alerte, alors que le même cas côté
    /// micro était signalé.
    func testSignalsSystemSilenceOnlyAfterAMinuteWithoutASingleSound() {
        var watch = CaptureWatch(sources: .both)
        var report = healthyReport(seconds: 30)
        report.systemCarriesSignal = false
        report.systemSilentFrames = report.systemFrames
        XCTAssertEqual(watch.review(report), [], "une réunion où personne n'a encore parlé")

        report = healthyReport(seconds: 61)
        report.systemCarriesSignal = false
        report.systemSilentFrames = report.systemFrames
        let alerts = watch.review(report)
        XCTAssertEqual(alerts, [.systemSilentSinceStart])
        XCTAssertEqual(alerts.first?.relatedPermission, .screenRecording)
        XCTAssertFalse(alerts.first?.message.isEmpty ?? true)
    }

    /// Le guet de la barre des menus, celui de l'enregistrement automatique des appels, ne
    /// voyait pas un flux système qui cesse de livrer.
    func testSignalsASystemStreamThatStopsDelivering() {
        var watch = CaptureWatch(sources: .both)
        var report = healthyReport(seconds: 5)
        _ = watch.review(report)
        report.microphoneFrames += 80_000
        XCTAssertEqual(watch.review(report), [.systemStalled])
    }

    func testWriteFailureComesFirstAndReplacesTheLowSpaceWarning() {
        var watch = CaptureWatch(sources: .microphoneOnly)
        var report = healthyReport(seconds: 5)
        report.remainingDiskSeconds = 200
        XCTAssertEqual(watch.review(report), [.diskAlmostFull(remainingSeconds: 200)])

        report.microphoneFrames += 80_000
        report.writeFailure = "No space left on device"
        report.remainingDiskSeconds = 0
        XCTAssertEqual(watch.review(report), [.writeFailed("No space left on device")])
    }

    func testMicrophoneAlertsKeepTheirOrderAndPermission() {
        var watch = CaptureWatch(sources: .microphoneOnly)
        var report = CaptureDiagnostics()
        XCTAssertEqual(watch.review(report), [.microphoneNoSamples])

        report.microphoneFrames = 80_000
        XCTAssertEqual(watch.review(report), [.microphoneSilent])
        XCTAssertEqual(CaptureAlert.microphoneSilent.relatedPermission, .microphone)

        report.microphoneInterruptedAt = Date()
        XCTAssertEqual(watch.review(report), [.microphoneStalledAfterDeviceChange])

        report.microphoneRecoveryFailed = true
        XCTAssertEqual(watch.review(report), [.microphoneLost])
    }

    // MARK: - Relance du flux système (D2-13)

    private func streamError(_ code: SCStreamError.Code) -> NSError {
        NSError(domain: SCStreamErrorDomain, code: code.rawValue)
    }

    /// Un flux système interrompu n'était jamais relancé : la voix des participants distants
    /// manquait jusqu'à la fin de la réunion.
    func testRestartsTheSystemStreamAfterItStopsByItself() async throws {
        let url = try temporaryDirectory().appendingPathComponent("restart.wav")
        let streams = FakeSystemSources()
        let session = RecordingSession(
            destination: url, sources: .both, environment: captureEnvironment(systemSources: streams))
        try await session.start()
        XCTAssertEqual(streams.count, 1)

        streams.made[0].fail(streamError(.noDisplayList))
        let restarted = await eventually { streams.count == 2 }
        XCTAssertTrue(restarted, "un nouveau flux doit remplacer celui qui s'est arrêté")
        XCTAssertTrue(streams.made[0].isStopped, "l'ancien flux est refermé")

        let report = await session.captureDiagnostics
        XCTAssertNotNil(report.systemInterruptedAt)
        XCTAssertNil(report.systemFailure, "une relance réussie n'est pas une panne")

        // Une fin tardive de l'ancien flux ne doit pas déclencher une seconde relance.
        streams.made[0].fail(streamError(.noDisplayList))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(streams.count, 2)

        _ = try await session.stop()
        XCTAssertTrue(streams.made.allSatisfy(\.isStopped), "aucun flux ne survit à l'arrêt")
    }

    func testDoesNotRestartAStreamTheUserStopped() async throws {
        let url = try temporaryDirectory().appendingPathComponent("user.wav")
        let streams = FakeSystemSources()
        let session = RecordingSession(
            destination: url, sources: .systemOnly,
            environment: captureEnvironment(systemSources: streams))
        try await session.start()

        streams.made[0].fail(streamError(.userStopped))
        let failed = await eventually { await session.captureDiagnostics.systemFailure != nil }
        XCTAssertTrue(failed, "l'arrêt voulu par l'utilisateur reste un arrêt")
        XCTAssertEqual(streams.count, 1, "aucune relance ne contredit l'utilisateur")
        _ = try await session.stop()
    }

    func testReportsTheFailureOnceEveryRestartHasFailed() async throws {
        let url = try temporaryDirectory().appendingPathComponent("giveup.wav")
        let streams = FakeSystemSources(startOutcomes: [true, false, false, false])
        let session = RecordingSession(
            destination: url, sources: .systemOnly,
            environment: captureEnvironment(systemSources: streams))
        try await session.start()

        streams.made[0].fail(streamError(.noDisplayList))
        let failed = await eventually { await session.captureDiagnostics.systemFailure != nil }
        XCTAssertTrue(failed)
        XCTAssertEqual(streams.count, 4, "trois relances, puis la panne est déclarée")
        _ = try await session.stop()
    }

    /// Une relance en attente reprenait la main pendant l'arrêt et rouvrait un flux que plus
    /// personne n'aurait refermé.
    func testStopDuringARestartLeavesNoStreamRunning() async throws {
        let url = try temporaryDirectory().appendingPathComponent("stopping.wav")
        let streams = FakeSystemSources()
        var environment = captureEnvironment(systemSources: streams)
        environment.systemRecoveryDelay = .milliseconds(100)
        let session = RecordingSession(destination: url, sources: .systemOnly, environment: environment)
        try await session.start()

        streams.made[0].fail(streamError(.noDisplayList))
        let interrupted = await eventually {
            await session.captureDiagnostics.systemInterruptedAt != nil
        }
        XCTAssertTrue(interrupted)
        _ = try await session.stop()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(streams.made.allSatisfy(\.isStopped))
        XCTAssertEqual(streams.count, 1, "la relance voit l'arrêt et n'ouvre plus rien")
    }

    func testAttachesTheSystemStreamToTheMainDisplay() {
        XCTAssertEqual(SystemAudioCapture.preferredDisplayIndex(among: [4, 1, 9], main: 1), 1)
        XCTAssertEqual(SystemAudioCapture.preferredDisplayIndex(among: [4, 9], main: 1), 0)
        XCTAssertNil(SystemAudioCapture.preferredDisplayIndex(among: [], main: 1))
    }

    // MARK: - Démarrage automatique sur appel (D2-01, D2-06)

    private let ownProcess: pid_t = 500
    private let bundle = "/Applications/Transcriber.app"
    private let origin = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func detector() -> CallActivityDetector {
        CallActivityDetector(
            identity: .init(processIdentifier: ownProcess, bundlePath: bundle),
            startDelay: 3, stopDelay: 8)
    }

    private func process(_ pid: pid_t, _ bundleID: String? = nil, path: String? = nil)
        -> AudioInputProcess
    {
        AudioInputProcess(pid: pid, bundleID: bundleID, executablePath: path)
    }

    private func at(_ seconds: TimeInterval) -> Date { origin.addingTimeInterval(seconds) }

    func testCallStartsOnceAnotherAppHasHeldTheMicrophoneForTheStartDelay() {
        var detector = detector()
        let zoom = process(901, "us.zoom.xos")
        XCTAssertNil(detector.update([], at: at(0)))
        XCTAssertNil(detector.update([zoom], at: at(1)))
        XCTAssertEqual(detector.nextDeadline, at(4))
        XCTAssertNil(detector.update([zoom], at: at(3.5)))
        XCTAssertEqual(detector.update([zoom], at: at(4)), .callStarted)
        XCTAssertTrue(detector.isCallActive)
    }

    /// Le cas qui ne s'arrêtait jamais : à la fin de l'appel, c'est la capture de
    /// Transcriber qui fait encore tourner l'entrée.
    func testCallEndsWhileTranscriberStillHoldsTheMicrophone() {
        var detector = detector()
        let zoom = process(901, "us.zoom.xos")
        let own = process(ownProcess, "com.boldhouse.transcriber")
        _ = detector.update([], at: at(0))
        _ = detector.update([zoom], at: at(1))
        XCTAssertEqual(detector.update([zoom, own], at: at(4)), .callStarted)

        XCTAssertNil(detector.update([own], at: at(60)), "l'appel vient de finir")
        XCTAssertNil(detector.update([own], at: at(67)))
        XCTAssertEqual(
            detector.update([own], at: at(68)), .callEnded,
            "l'entrée tenue par Transcriber lui-même ne prolonge pas l'appel")
        XCTAssertFalse(detector.isCallActive)
    }

    /// L'enregistrement lancé à la main faisait tourner le micro, et le moniteur y voyait un
    /// appel : une seconde capture partait sur le même fichier.
    func testTranscribersOwnCaptureNeverStartsARecording() {
        var detector = detector()
        let own = process(ownProcess, "com.boldhouse.transcriber")
        let embeddedCommand = process(
            777, nil, path: bundle + "/Contents/MacOS/transcriber")
        _ = detector.update([], at: at(0))
        for second in stride(from: 1.0, through: 60, by: 1) {
            XCTAssertNil(detector.update([own, embeddedCommand], at: at(second)))
        }
        XCTAssertFalse(detector.isCallActive)
    }

    func testBriefMicrophoneUseDoesNotStartARecording() {
        var detector = detector()
        let browser = process(902, "com.google.Chrome.helper")
        _ = detector.update([], at: at(0))
        XCTAssertNil(detector.update([browser], at: at(1)))
        XCTAssertNil(detector.update([], at: at(2.5)), "un test du micro d'une seconde et demie")
        XCTAssertNil(detector.nextDeadline)
        XCTAssertNil(detector.update([], at: at(30)))
        XCTAssertFalse(detector.isCallActive)
    }

    func testShortReleaseDuringACallDoesNotSplitTheRecording() {
        var detector = detector()
        let teams = process(903, "com.microsoft.teams2")
        _ = detector.update([], at: at(0))
        _ = detector.update([teams], at: at(1))
        XCTAssertEqual(detector.update([teams], at: at(4)), .callStarted)
        XCTAssertNil(detector.update([], at: at(100)), "changement de périphérique")
        XCTAssertNil(detector.update([teams], at: at(103)))
        XCTAssertNil(detector.update([teams], at: at(200)))
        XCTAssertTrue(detector.isCallActive)
    }

    /// Un service qui tenait déjà l'entrée à l'activation ne passe pas pour un appel sans
    /// fin ; une fois l'entrée rendue, il compte de nouveau.
    func testProcessHoldingTheInputAtActivationIsIgnoredUntilItReleasesIt() {
        var detector = detector()
        let early = process(904, "com.example.listener")
        XCTAssertNil(detector.update([early], at: at(0)))
        XCTAssertNil(detector.update([early], at: at(30)))
        XCTAssertFalse(detector.isCallActive)

        XCTAssertNil(detector.update([], at: at(31)))
        XCTAssertNil(detector.update([early], at: at(40)))
        XCTAssertEqual(detector.update([early], at: at(43)), .callStarted)
    }

    func testAppleServicesThatAreNotCallsAreIgnored() {
        let identity = CallActivityDetector.Identity(processIdentifier: ownProcess, bundlePath: bundle)
        let ignored = [
            "com.apple.replayd", "com.apple.CoreSpeech", "com.apple.assistantd",
            "com.apple.accessibility.heard", "com.apple.VoiceMemos",
        ]
        for bundleID in ignored {
            XCTAssertFalse(
                CallActivityDetector.countsAsCall(process(42, bundleID), identity: identity),
                bundleID)
        }
        let calls = [
            "com.apple.FaceTime", "com.apple.avconferenced", "com.apple.TelephonyUtilities",
            "com.apple.WebKit.GPU", "com.apple.Safari", "us.zoom.xos", "net.whatsapp.WhatsApp",
        ]
        for bundleID in calls {
            XCTAssertTrue(
                CallActivityDetector.countsAsCall(process(42, bundleID), identity: identity),
                bundleID)
        }
        XCTAssertTrue(
            CallActivityDetector.countsAsCall(process(42, nil, path: "/usr/local/bin/sox"), identity: identity),
            "un outil sans paquet qui ouvre le micro compte")
    }

    func testMonitorReportsTheStartAndTheEndOfACall() throws {
        let source = FakeInputActivity()
        let events = EventRecorder()
        let monitor = MicrophoneActivityMonitor(
            source: source, identity: .init(processIdentifier: ownProcess, bundlePath: bundle),
            startDelay: 3, stopDelay: 8, now: { [origin] in origin },
            handler: { events.append($0) })
        monitor.start()
        defer { monitor.stop() }
        XCTAssertTrue(monitor.isWatching)

        source.activity = InputActivity(
            processes: [process(901, "us.zoom.xos")], anyInputDeviceRunning: true)
        monitor.refresh(at: at(1))
        monitor.refresh(at: at(4))
        XCTAssertEqual(events.values, [true])
        XCTAssertTrue(monitor.isInUse)

        source.activity = InputActivity(
            processes: [process(ownProcess, "com.boldhouse.transcriber")],
            anyInputDeviceRunning: true)
        monitor.refresh(at: at(60))
        monitor.refresh(at: at(68))
        XCTAssertEqual(events.values, [true, false])
        XCTAssertFalse(monitor.isInUse)
    }

    /// Une décision en attente se tranche à son échéance, même si plus rien ne change : sans
    /// le minuteur d'échéance, l'appel ne démarrerait qu'au signal suivant du service audio,
    /// qui peut ne jamais venir.
    func testCallStartsWhenTheStartDelayExpiresWithoutAnotherChange() {
        let source = FakeInputActivity()
        let events = EventRecorder()
        let monitor = MicrophoneActivityMonitor(
            source: source, identity: .init(processIdentifier: ownProcess, bundlePath: bundle),
            startDelay: 0.05, stopDelay: 8, handler: { events.append($0) })
        let started = expectation(description: "début d'appel détecté")
        events.onAppend = { if $0 { started.fulfill() } }
        monitor.start()
        defer { monitor.stop() }

        // Un seul signal annonce l'appel. Aucun autre relevé n'est demandé : l'échéance du
        // délai de démarrage doit suffire à trancher.
        source.activity = InputActivity(
            processes: [process(905, "com.tinyspeck.slackmacgap")], anyInputDeviceRunning: true)
        source.signalChange()

        wait(for: [started], timeout: 3)
        XCTAssertEqual(events.values, [true])
    }

    // MARK: Suivi des périphériques (D2-06)

    private let builtInMicrophone: AudioObjectID = 10
    private let headset: AudioObjectID = 20

    private func callWatch(on hardware: FakeAudioHardware, events: EventRecorder)
        -> MicrophoneActivityMonitor
    {
        MicrophoneActivityMonitor(
            source: CoreAudioInputActivity(hardware: hardware),
            identity: .init(processIdentifier: ownProcess, bundlePath: bundle),
            startDelay: 0.05, stopDelay: 8, handler: { events.append($0) })
    }

    /// Attend qu'une condition devienne vraie, sans boucle d'événements : les écouteurs du
    /// faux service audio passent par des files de répartition.
    private func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            usleep(5000)
        }
        return condition()
    }

    /// Le moniteur ne surveillait que l'entrée par défaut du moment de son activation : un
    /// casque branché ensuite, et l'appel passé avec lui, lui échappaient. Le faux service
    /// audio ne prévient que les écouteurs posés sur l'objet qui change : si aucun écouteur
    /// n'était posé sur le casque, rien ne relirait l'usage des entrées et l'appel passerait
    /// inaperçu.
    func testCallWatchFollowsAHeadsetPluggedInAfterActivation() {
        let hardware = FakeAudioHardware(inputs: [builtInMicrophone])
        let events = EventRecorder()
        let started = expectation(description: "appel passé avec le casque détecté")
        events.onAppend = { if $0 { started.fulfill() } }
        let monitor = callWatch(on: hardware, events: events)
        monitor.start()
        defer { monitor.stop() }
        XCTAssertEqual(hardware.listenedDevices, [builtInMicrophone])
        XCTAssertEqual(
            hardware.systemListenerSelectors, Set(CoreAudioInputActivity.systemSelectors),
            "liste des périphériques, entrée par défaut, processus, redémarrage du service")

        hardware.inputs = [builtInMicrophone, headset]
        hardware.fire(kAudioHardwarePropertyDevices, on: AudioObjectID(kAudioObjectSystemObject))
        XCTAssertTrue(
            waitUntil { hardware.listenedDevices == [builtInMicrophone, headset] },
            "le casque branché après l'activation doit être écouté")

        // L'application d'appel ouvre le micro du casque : seul son état change.
        hardware.setProcesses([.init(object: 300, pid: 901, bundleID: "us.zoom.xos")])
        hardware.running = [headset]
        hardware.fire(kAudioDevicePropertyDeviceIsRunningSomewhere, on: headset)
        wait(for: [started], timeout: 3)
        XCTAssertEqual(events.values, [true])

        // Débranché, il n'a plus d'écouteur à garder.
        hardware.inputs = [builtInMicrophone]
        hardware.fire(kAudioHardwarePropertyDevices, on: AudioObjectID(kAudioObjectSystemObject))
        XCTAssertTrue(waitUntil { hardware.listenedDevices == [builtInMicrophone] })
    }

    /// Un redémarrage du service audio emporte les écouteurs des périphériques : sans les
    /// reposer, la surveillance paraissait active et ne voyait plus aucun appel.
    func testCallWatchListensAgainAfterTheAudioServiceRestarts() {
        let hardware = FakeAudioHardware(inputs: [builtInMicrophone])
        let events = EventRecorder()
        let started = expectation(description: "appel détecté après le redémarrage")
        events.onAppend = { if $0 { started.fulfill() } }
        let monitor = callWatch(on: hardware, events: events)
        monitor.start()
        defer { monitor.stop() }
        let before = hardware.deviceListenerRegistrations

        hardware.restartService()
        XCTAssertTrue(
            waitUntil { hardware.deviceListenerRegistrations > before },
            "l'écouteur du micro doit être reposé")
        XCTAssertEqual(hardware.listenedDevices, [builtInMicrophone])
        XCTAssertEqual(
            hardware.systemListenerCount, CoreAudioInputActivity.systemSelectors.count,
            "les anciens écouteurs sont retirés avant d'être reposés")

        hardware.setProcesses([.init(object: 300, pid: 902, bundleID: "com.microsoft.teams2")])
        hardware.running = [builtInMicrophone]
        hardware.fire(kAudioDevicePropertyDeviceIsRunningSomewhere, on: builtInMicrophone)
        wait(for: [started], timeout: 3)
    }

    /// Tant qu'aucune entrée ne tourne, la liste des processus n'est pas lue : la relire coûte
    /// 14 ms par relevé, mesurées sur 45 processus.
    func testProcessListIsReadOnlyWhileAnInputDeviceRuns() throws {
        let hardware = FakeAudioHardware(inputs: [builtInMicrophone, headset])
        hardware.setProcesses([
            .init(object: 300, pid: 901, bundleID: "us.zoom.xos"),
            .init(object: 301, pid: 903, bundleID: "com.apple.Music", runsInput: false),
            .init(object: 302, pid: nil, bundleID: "com.example.gone"),
        ])
        let source = CoreAudioInputActivity(hardware: hardware)

        let idle = try XCTUnwrap(source.snapshot())
        XCTAssertFalse(idle.anyInputDeviceRunning)
        XCTAssertTrue(idle.processes.isEmpty)
        XCTAssertEqual(hardware.processListReads, 0)

        hardware.running = [headset]
        let busy = try XCTUnwrap(source.snapshot())
        XCTAssertTrue(busy.anyInputDeviceRunning)
        XCTAssertEqual(
            busy.processes,
            [AudioInputProcess(pid: 901, bundleID: "us.zoom.xos", executablePath: "/pid/901")],
            "seuls comptent les processus dont une entrée tourne et dont le PID se lit")
        XCTAssertEqual(hardware.processListReads, 1)
    }

    /// Lecture seule de l'état du service audio : aucune entrée n'est ouverte. Vérifie que la
    /// liste des processus se lit sur ce système et que le chemin d'un exécutable, qui écarte
    /// la commande embarquée, se résout.
    func testCoreAudioTellsWhichProcessesHoldAnInput() throws {
        try XCTSkipUnless(CoreAudioInputActivity.isSupported, "objets processus absents")
        let snapshot = try XCTUnwrap(CoreAudioInputActivity().snapshot())
        XCTAssertTrue(snapshot.processes.allSatisfy { $0.pid > 0 })
        XCTAssertFalse(
            snapshot.processes.contains { $0.pid == ProcessInfo.processInfo.processIdentifier },
            "les tests n'ouvrent aucune entrée")

        let path = try XCTUnwrap(
            SystemAudioHardware.executablePath(of: ProcessInfo.processInfo.processIdentifier))
        XCTAssertTrue(path.hasPrefix("/"))
    }

    /// Pose puis retire les écouteurs réels du service audio, sans ouvrir d'entrée : un
    /// retrait qui attendrait la file des écouteurs bloquerait ici.
    func testRealCallWatchStartsAndStopsCleanly() throws {
        try XCTSkipUnless(CoreAudioInputActivity.isSupported, "objets processus absents")
        let monitor = MicrophoneActivityMonitor(handler: { _ in })
        monitor.start()
        XCTAssertTrue(monitor.isWatching)
        monitor.stop()
        XCTAssertFalse(monitor.isWatching)
        monitor.start()
        XCTAssertTrue(monitor.isWatching, "la surveillance repart après un arrêt")
        monitor.stop()
    }

    func testMonitorStaysOffWhereTheSystemCannotTellWhichAppUsesTheInput() {
        let source = FakeInputActivity(isAvailable: false)
        let monitor = MicrophoneActivityMonitor(source: source, handler: { _ in })
        let before = ActivityGuard.keepAliveCount
        monitor.start()
        XCTAssertFalse(monitor.isWatching, "l'appelant doit pouvoir le dire à l'utilisateur")
        XCTAssertEqual(ActivityGuard.keepAliveCount, before)
        XCTAssertFalse(source.isObserved)
    }

    // MARK: - Doubles de capture

    private func captureEnvironment(
        systemSources: FakeSystemSources = FakeSystemSources(),
        availableBytes: Int64? = 50_000_000_000,
        disk: DiskGauge? = nil,
        writeProbe: (@Sendable (Int) throws -> Void)? = nil
    ) -> CaptureEnvironment {
        let disk = disk ?? DiskGauge(bytes: availableBytes)
        return CaptureEnvironment(
            requestMicrophone: { .granted },
            requestScreenRecording: { .granted },
            opensMicrophone: false,
            makeSystemSource: { systemSources.make() },
            availableCapacity: { _ in disk.importantBytes },
            freeCapacity: { _ in disk.freeBytes },
            writeProbe: writeProbe,
            systemRecoveryDelay: .milliseconds(1),
            diskCheckInterval: 0)
    }

    private func assertStartFails(
        _ session: RecordingSession, file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            try await session.start()
            XCTFail("le démarrage devait échouer", file: file, line: line)
        } catch {}
    }

    /// Attend qu'une condition devienne vraie : la relance du flux système part d'une tâche
    /// que le test ne peut pas attendre directement.
    private func eventually(
        timeout: TimeInterval = 3, _ condition: @escaping @Sendable () async -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }

}

/// Source du son du système pilotée par le test : ni ScreenCaptureKit, ni écran, ni
/// autorisation. Elle garde ses rappels après l'arrêt pour qu'un test puisse simuler la fin
/// tardive d'un flux déjà remplacé.
final class FakeSystemSource: SystemAudioSource, @unchecked Sendable {
    private let lock = NSLock()
    private let startsSuccessfully: Bool
    private var handler: (@Sendable ([Float], Float, Double?) -> Void)?
    private var onFailure: (@Sendable (any Error) -> Void)?
    private var stopped = false

    init(startsSuccessfully: Bool = true) {
        self.startsSuccessfully = startsSuccessfully
    }

    func start(
        handler: @escaping @Sendable ([Float], Float, Double?) -> Void,
        onFailure: @escaping @Sendable (any Error) -> Void
    ) async throws {
        guard startsSuccessfully else {
            lock.withLock { stopped = true }
            throw TranscriberError.invalidOperation("pas d'écran")
        }
        lock.withLock {
            self.handler = handler
            self.onFailure = onFailure
        }
    }

    func stop() async {
        lock.withLock { stopped = true }
    }

    var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    func deliver(_ samples: [Float], at time: Double?) {
        lock.lock()
        let handler = self.handler
        lock.unlock()
        handler?(samples, RecordingSession.level(of: samples), time)
    }

    func fail(_ error: any Error) {
        lock.lock()
        let onFailure = self.onFailure
        lock.unlock()
        onFailure?(error)
    }
}

/// Fabrique des sources dans l'ordre des issues prévues ; au-delà, elles démarrent toutes.
final class FakeSystemSources: @unchecked Sendable {
    private let lock = NSLock()
    private var outcomes: [Bool]
    private var sources: [FakeSystemSource] = []

    init(startOutcomes: [Bool] = []) {
        self.outcomes = startOutcomes
    }

    func make() -> any SystemAudioSource {
        lock.lock()
        defer { lock.unlock() }
        let succeeds = outcomes.isEmpty ? true : outcomes.removeFirst()
        let source = FakeSystemSource(startsSuccessfully: succeeds)
        sources.append(source)
        return source
    }

    var made: [FakeSystemSource] {
        lock.lock()
        defer { lock.unlock() }
        return sources
    }

    var count: Int { made.count }
}

/// Usage des entrées imposé par le test : aucun micro n'est ouvert pour le simuler.
final class FakeInputActivity: InputActivitySource, @unchecked Sendable {
    private let lock = NSLock()
    private let available: Bool
    private var current = InputActivity(processes: [], anyInputDeviceRunning: false)
    private var change: (@Sendable () -> Void)?
    private var queue: DispatchQueue?

    init(isAvailable: Bool = true) {
        self.available = isAvailable
    }

    var isAvailable: Bool { available }

    var activity: InputActivity {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    var isObserved: Bool { lock.withLock { change != nil } }

    func snapshot() -> InputActivity? { activity }

    func startObserving(on queue: DispatchQueue, onChange: @escaping @Sendable () -> Void) {
        lock.withLock {
            self.queue = queue
            self.change = onChange
        }
    }

    func stopObserving() {
        lock.withLock {
            change = nil
            queue = nil
        }
    }

    /// Ce que fait un écouteur CoreAudio : prévenir le moniteur sur sa file.
    func signalChange() {
        let (queue, change) = lock.withLock { (self.queue, self.change) }
        guard let queue, let change else { return }
        queue.async { change() }
    }
}

/// Service audio imité : périphériques, processus et écouteurs pilotés par le test, sans
/// rien ouvrir ni lire du vrai service. Comme le HAL, il ne prévient que les écouteurs posés
/// sur l'objet et la propriété qui changent, sur la file donnée à la pose.
final class FakeAudioHardware: AudioHardwareAccess, @unchecked Sendable {

    struct Process: Sendable {
        var object: AudioObjectID
        var pid: pid_t?
        var bundleID: String?
        var runsInput = true
    }

    private struct Listener {
        let selector: AudioObjectPropertySelector
        let object: AudioObjectID
        let queue: DispatchQueue
        let block: AudioObjectPropertyListenerBlock

        func matches(_ selector: AudioObjectPropertySelector, _ object: AudioObjectID) -> Bool {
            self.selector == selector && self.object == object
        }
    }

    /// Les blocs d'écoute ne sont pas déclarés `Sendable` : le HAL les appelle pourtant depuis
    /// sa propre file, ce que le double reproduit.
    private struct Delivery: @unchecked Sendable {
        let block: AudioObjectPropertyListenerBlock
        let selector: AudioObjectPropertySelector
        func run() {
            var address = AudioObjectPropertyAddress(
                mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            block(1, &address)
        }
    }

    private let lock = NSLock()
    private var listeners: [Listener] = []
    private var currentInputs: [AudioObjectID]
    private var runningDevices: Set<AudioObjectID> = []
    private var processTable: [Process] = []
    private var reads = 0
    private var deviceRegistrations = 0

    init(inputs: [AudioObjectID]) {
        self.currentInputs = inputs
    }

    var inputs: [AudioObjectID] {
        get { lock.withLock { currentInputs } }
        set { lock.withLock { currentInputs = newValue } }
    }

    var running: Set<AudioObjectID> {
        get { lock.withLock { runningDevices } }
        set { lock.withLock { runningDevices = newValue } }
    }

    func setProcesses(_ processes: [Process]) {
        lock.withLock { processTable = processes }
    }

    var processListReads: Int { lock.withLock { reads } }

    var listenedDevices: Set<AudioObjectID> {
        lock.withLock {
            Set(
                listeners.filter { $0.selector == kAudioDevicePropertyDeviceIsRunningSomewhere }
                    .map(\.object))
        }
    }

    var systemListenerSelectors: Set<AudioObjectPropertySelector> {
        lock.withLock {
            Set(
                listeners.filter { $0.object == AudioObjectID(kAudioObjectSystemObject) }
                    .map(\.selector))
        }
    }

    var systemListenerCount: Int {
        lock.withLock {
            listeners.filter { $0.object == AudioObjectID(kAudioObjectSystemObject) }.count
        }
    }

    /// Nombre d'écouteurs de périphérique posés depuis le début, retirés compris.
    var deviceListenerRegistrations: Int { lock.withLock { deviceRegistrations } }

    /// Prévient les écouteurs posés sur `object` pour `selector`, comme le HAL.
    func fire(_ selector: AudioObjectPropertySelector, on object: AudioObjectID) {
        let targets = lock.withLock { listeners.filter { $0.matches(selector, object) } }
        for listener in targets {
            let delivery = Delivery(block: listener.block, selector: selector)
            listener.queue.async { delivery.run() }
        }
    }

    /// Redémarrage du service audio : les écouteurs des périphériques sont perdus, ceux de
    /// l'objet système reçoivent l'annonce du redémarrage.
    func restartService() {
        lock.withLock {
            listeners.removeAll { $0.object != AudioObjectID(kAudioObjectSystemObject) }
        }
        fire(kAudioHardwarePropertyServiceRestarted, on: AudioObjectID(kAudioObjectSystemObject))
    }

    // MARK: AudioHardwareAccess

    var supportsProcessObjects: Bool { true }

    func inputDevices() -> [AudioObjectID] { inputs }

    func isRunningSomewhere(_ device: AudioObjectID) -> Bool { running.contains(device) }

    func processObjects() -> [AudioObjectID]? {
        lock.withLock {
            reads += 1
            return processTable.map(\.object)
        }
    }

    private func process(_ object: AudioObjectID) -> Process? {
        lock.withLock { processTable.first { $0.object == object } }
    }

    func isRunningInput(_ process: AudioObjectID) -> Bool {
        self.process(process)?.runsInput ?? false
    }

    func pid(of process: AudioObjectID) -> pid_t? { self.process(process)?.pid }

    func bundleID(of process: AudioObjectID) -> String? { self.process(process)?.bundleID }

    func executablePath(of pid: pid_t) -> String? { "/pid/\(pid)" }

    func addListener(
        _ selector: AudioObjectPropertySelector, on object: AudioObjectID,
        queue: DispatchQueue, block: @escaping AudioObjectPropertyListenerBlock
    ) -> Bool {
        lock.withLock {
            // Un périphérique absent de la liste a été débranché : le HAL refuse l'écouteur.
            guard object == AudioObjectID(kAudioObjectSystemObject)
                || currentInputs.contains(object)
            else { return false }
            listeners.append(
                Listener(selector: selector, object: object, queue: queue, block: block))
            if object != AudioObjectID(kAudioObjectSystemObject) { deviceRegistrations += 1 }
            return true
        }
    }

    func removeListener(
        _ selector: AudioObjectPropertySelector, on object: AudioObjectID,
        queue: DispatchQueue, block: @escaping AudioObjectPropertyListenerBlock
    ) {
        let identity = ObjectIdentifier(block as AnyObject)
        lock.withLock {
            listeners.removeAll {
                $0.matches(selector, object) && ObjectIdentifier($0.block as AnyObject) == identity
            }
        }
    }
}

/// Recueille les appels du gestionnaire du moniteur, depuis sa file.
final class EventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Bool] = []
    private var callback: (@Sendable (Bool) -> Void)?

    var onAppend: (@Sendable (Bool) -> Void)? {
        get { lock.withLock { callback } }
        set { lock.withLock { callback = newValue } }
    }

    func append(_ value: Bool) {
        let callback = lock.withLock {
            recorded.append(value)
            return self.callback
        }
        callback?(value)
    }

    var values: [Bool] { lock.withLock { recorded } }
}

/// Recueille ce que reçoit le rappel de la transcription en direct.
private final class SampleCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []

    func append(_ values: [Float]) {
        lock.lock()
        samples.append(contentsOf: values)
        lock.unlock()
    }

    var all: [Float] {
        lock.lock()
        defer { lock.unlock() }
        return samples
    }
}

/// Place libre que voit la session, réglable par le test pendant la capture : un disque
/// se remplit après le démarrage, pas avant.
final class DiskGauge: @unchecked Sendable {
    private let lock = NSLock()
    private var important: Int64?
    private var free: Int64?

    /// `bytes` vaut pour les deux mesures du volume.
    init(bytes: Int64?) {
        self.important = bytes
        self.free = bytes
    }

    /// Place « pour un usage important », purgeable comprise, et place réellement libre.
    var bytes: Int64? {
        get { lock.withLock { important } }
        set {
            lock.withLock {
                important = newValue
                free = newValue
            }
        }
    }

    var importantBytes: Int64? {
        get { lock.withLock { important } }
        set { lock.withLock { important = newValue } }
    }

    var freeBytes: Int64? {
        get { lock.withLock { free } }
        set { lock.withLock { free = newValue } }
    }
}

/// Compte les appels, pour déclencher un échec d'écriture à la tranche voulue.
private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}

/// Relève le pic d'empreinte mémoire pendant un traitement : mesurer après coup ne dirait
/// rien, l'allocateur ayant déjà rendu les tampons.
private final class FootprintSampler: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: UInt64 = 0
    private var base: UInt64 = 0
    private var running = false

    func start() {
        base = Self.footprint()
        peak = base
        running = true
        Thread.detachNewThread { [self] in
            while true {
                lock.lock()
                let alive = running
                if alive { peak = max(peak, Self.footprint()) }
                lock.unlock()
                guard alive else { return }
                usleep(2000)
            }
        }
    }

    /// Croissance de l'empreinte, en octets.
    func stop() -> Double {
        lock.lock()
        defer { lock.unlock() }
        running = false
        return Double(peak) - Double(base)
    }

    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? UInt64(info.phys_footprint) : 0
    }
}
