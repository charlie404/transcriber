import AVFoundation
import Foundation
import XCTest

@testable import TranscriberCore

/// Reprise d'un enregistrement que l'application n'a pas refermé.
///
/// Les cas partent de l'état réel mesuré après un processus tué : l'audio est entièrement
/// sur le disque, mais `RIFF` annonce 4 088 octets et le chunk `data` une longueur nulle, si
/// bien que le fichier paraît vide. Fabriquer l'épave à partir d'un vrai fichier CoreAudio,
/// plutôt qu'imiter un en-tête à la main, est ce qui donne au test sa valeur : la position
/// du chunk `data` est 4 088 et non 44, à cause des chunks JUNK et FLLR d'alignement.
final class RecoveryRegressionTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("recovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    /// Écrit un vrai fichier de capture, puis le ramène à l'état où un plantage l'aurait
    /// laissé : tailles annoncées fausses, audio intact.
    @discardableResult
    private func writeUnclosedRecording(seconds: Double, to url: URL) throws -> Int {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        var file: AVAudioFile? = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
            interleaved: false)
        let frames = AVAudioFrameCount(seconds * 16000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for index in 0..<Int(frames) {
            buffer.floatChannelData![0][index] = 0.05 * sin(Float(index) / 40)
        }
        try file!.write(from: buffer)
        file = nil

        // Retour à l'état d'un fichier jamais refermé : c'est exactement ce que laisse un
        // processus tué, mesuré sur ce poste.
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: 4)
        try handle.write(contentsOf: Data([0xF8, 0x0F, 0x00, 0x00]))  // 4 088
        // La taille du chunk `data` vit à 4 092 : son en-tête commence à 4 088, les
        // échantillons à 4 096. Viser 44, ou le début du chunk, ne casse rien du tout.
        try handle.seek(toOffset: 4092)
        try handle.write(contentsOf: Data([0, 0, 0, 0]))
        try handle.synchronize()
        return Int(frames)
    }

    func testUnclosedRecordingLooksEmptyUntilItIsRepaired() throws {
        let audio = scratch.appendingPathComponent("Recording 2026-09-08 10.15.wav")
        let frames = try writeUnclosedRecording(seconds: 12, to: audio)

        let broken = try AVAudioFile(forReading: audio)
        XCTAssertEqual(
            broken.length, 0,
            "c'est le symptôme à reproduire : l'entretien est sur le disque mais paraît vide")

        let duration = try RecordingRecovery.repairWaveHeader(at: audio)
        XCTAssertEqual(duration, 12, accuracy: 0.05)

        let repaired = try AVAudioFile(forReading: audio)
        XCTAssertEqual(
            Int(repaired.length), frames,
            "la réparation doit rendre toutes les trames, pas seulement ouvrir le fichier")
    }

    func testRepairKeepsAValidRecordingByteForByte() throws {
        let audio = scratch.appendingPathComponent("intacte.wav")
        try writeUnclosedRecording(seconds: 3, to: audio)
        try RecordingRecovery.repairWaveHeader(at: audio)
        let afterFirst = try Data(contentsOf: audio)

        try RecordingRecovery.repairWaveHeader(at: audio)
        XCTAssertEqual(
            try Data(contentsOf: audio), afterFirst,
            "réparer un fichier déjà valide ne doit rien réécrire")
    }

    func testRecoveryOffersAnAbandonedRecordingAndForgetsTheEmptyOne() throws {
        let workspace = Workspace(root: scratch.appendingPathComponent("workspace"))
        try workspace.prepare()

        let salvageable = workspace.recordingsDirectory
            .appendingPathComponent("Recording 2026-09-08 09.00.wav")
        try writeUnclosedRecording(seconds: 8, to: salvageable)
        RecordingRecovery.beginSession(
            RecordingRecovery.Marker(
                audioPath: salvageable.path, startedAt: Date(timeIntervalSince1970: 1_800_000_000),
                processIdentifier: 999_998, isChannelSeparated: false, hasMicrophone: true,
                hasSystemAudio: false))

        // Un fichier réduit à son en-tête : rien à proposer, tout à nettoyer.
        let empty = workspace.recordingsDirectory
            .appendingPathComponent("Recording 2026-09-08 09.30.wav")
        try Data(count: 4096).write(to: empty)
        RecordingRecovery.beginSession(
            RecordingRecovery.Marker(
                audioPath: empty.path, startedAt: Date(timeIntervalSince1970: 1_800_000_100),
                processIdentifier: 999_997, isChannelSeparated: false, hasMicrophone: true,
                hasSystemAudio: false))

        let pending = RecordingRecovery.pendingRecoveries(in: workspace)
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.audioURL.lastPathComponent, salvageable.lastPathComponent)
        XCTAssertEqual(pending.first?.duration ?? 0, 8, accuracy: 0.05)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: empty.path),
            "un fichier sans audio n'a pas à rester dans l'espace de travail")
    }

    func testRecordingStillBeingWrittenElsewhereIsNotOffered() throws {
        let workspace = Workspace(root: scratch.appendingPathComponent("workspace"))
        try workspace.prepare()
        let audio = workspace.recordingsDirectory.appendingPathComponent("en-cours.wav")
        try writeUnclosedRecording(seconds: 5, to: audio)

        // Notre propre processus : la capture est en cours, pas abandonnée.
        RecordingRecovery.beginSession(
            RecordingRecovery.Marker(
                audioPath: audio.path, startedAt: Date(),
                processIdentifier: ProcessInfo.processInfo.processIdentifier,
                isChannelSeparated: true, hasMicrophone: true, hasSystemAudio: true))

        XCTAssertTrue(
            RecordingRecovery.pendingRecoveries(in: workspace).isEmpty,
            "réparer un fichier qu'un autre processus écrit encore le corromprait")
        XCTAssertTrue(FileManager.default.fileExists(atPath: audio.path))
    }

    func testStoppingNormallyLeavesNothingToRecover() throws {
        let workspace = Workspace(root: scratch.appendingPathComponent("workspace"))
        try workspace.prepare()
        let audio = workspace.recordingsDirectory.appendingPathComponent("terminee.wav")
        try writeUnclosedRecording(seconds: 4, to: audio)
        RecordingRecovery.beginSession(
            RecordingRecovery.Marker(
                audioPath: audio.path, startedAt: Date(), processIdentifier: 999_996,
                isChannelSeparated: false, hasMicrophone: true, hasSystemAudio: false))

        RecordingRecovery.endSession(audio: audio)

        XCTAssertTrue(RecordingRecovery.pendingRecoveries(in: workspace).isEmpty)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: audio.path),
            "l'enregistrement terminé appartient à la bibliothèque, il ne doit pas disparaître")
    }
}
