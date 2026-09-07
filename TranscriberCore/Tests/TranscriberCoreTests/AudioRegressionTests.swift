import AVFoundation
import CoreAudio
import Foundation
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
