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

    /// Un fichier impossible à rouvrir en écriture (disque plein, volume en lecture seule,
    /// droits) était effacé avec son marqueur : la réparation ratée passait pour un fichier
    /// vide, et la reprise détruisait l'enregistrement qu'elle existe pour sauver.
    func testRecordingThatCannotBeRepairedYetIsKeptForALaterScan() throws {
        let workspace = Workspace(root: scratch.appendingPathComponent("workspace"))
        try workspace.prepare()
        let audio = workspace.recordingsDirectory.appendingPathComponent("verrouillee.wav")
        try writeUnclosedRecording(seconds: 6, to: audio)
        RecordingRecovery.beginSession(
            RecordingRecovery.Marker(
                audioPath: audio.path, startedAt: Date(), processIdentifier: 999_995,
                isChannelSeparated: false, hasMicrophone: true, hasSystemAudio: false))
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: audio.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o644], ofItemAtPath: audio.path)
        }

        XCTAssertTrue(RecordingRecovery.pendingRecoveries(in: workspace).isEmpty)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: audio.path),
            "un échec de réparation ne prouve pas que l'audio manque")
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: RecordingRecovery.markerURL(forAudio: audio).path),
            "le marqueur reste pour un balayage ultérieur")

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: audio.path)
        let pending = RecordingRecovery.pendingRecoveries(in: workspace)
        XCTAssertEqual(pending.first?.duration ?? 0, 6, accuracy: 0.05)
    }

    /// Une capture que ce processus n'a pas pu refermer n'était proposée qu'au lancement
    /// suivant : son marqueur portait le PID d'un processus encore vivant.
    func testReleasedSessionIsOfferedWithoutWaitingForARelaunch() throws {
        let workspace = Workspace(root: scratch.appendingPathComponent("workspace"))
        try workspace.prepare()
        let audio = workspace.recordingsDirectory.appendingPathComponent("coupee.wav")
        try writeUnclosedRecording(seconds: 3, to: audio)
        RecordingRecovery.beginSession(
            RecordingRecovery.Marker(
                audioPath: audio.path, startedAt: Date(),
                processIdentifier: ProcessInfo.processInfo.processIdentifier,
                isChannelSeparated: false, hasMicrophone: true, hasSystemAudio: false))
        XCTAssertTrue(RecordingRecovery.pendingRecoveries(in: workspace).isEmpty)

        RecordingRecovery.releaseSession(audio: audio)

        let pending = RecordingRecovery.pendingRecoveries(in: workspace)
        XCTAssertEqual(pending.map(\.audioURL.lastPathComponent), ["coupee.wav"])
        XCTAssertEqual(pending.first?.marker.hasMicrophone, true, "le marqueur garde ses sources")
    }

    /// La reprise immédiate vise d'abord le disque plein. L'écriture atomique du marqueur
    /// (fichier temporaire puis renommage) y échoue faute de place, et le marqueur gardait le
    /// PID du processus vivant : la capture n'était proposée qu'au lancement suivant. Un
    /// dossier en lecture seule reproduit ce refus de créer un fichier, tout en laissant
    /// réécrire les fichiers existants, comme le fait un volume plein.
    func testReleasedSessionIsOfferedEvenWhenNoFileCanBeCreated() throws {
        let workspace = Workspace(root: scratch.appendingPathComponent("workspace"))
        try workspace.prepare()
        let audio = workspace.recordingsDirectory.appendingPathComponent("pleine.wav")
        try writeUnclosedRecording(seconds: 3, to: audio)
        RecordingRecovery.beginSession(
            RecordingRecovery.Marker(
                audioPath: audio.path, startedAt: Date(),
                processIdentifier: ProcessInfo.processInfo.processIdentifier,
                isChannelSeparated: false, hasMicrophone: true, hasSystemAudio: false))
        let directory = workspace.recordingsDirectory.path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: directory)
        }

        RecordingRecovery.releaseSession(audio: audio)

        let pending = RecordingRecovery.pendingRecoveries(in: workspace)
        XCTAssertEqual(pending.map(\.audioURL.lastPathComponent), ["pleine.wav"])
        XCTAssertEqual(pending.first?.duration ?? 0, 3, accuracy: 0.05)
    }

    /// Un PID se recycle. Le marqueur laissé par une instance précédente qui portait le même
    /// PID que l'instance courante passait pour une capture en cours, et ne revenait jamais.
    func testMarkerLeftByAnEarlierProcessWithTheSamePIDIsOffered() throws {
        let workspace = Workspace(root: scratch.appendingPathComponent("workspace"))
        try workspace.prepare()
        let audio = workspace.recordingsDirectory.appendingPathComponent("homonyme.wav")
        try writeUnclosedRecording(seconds: 4, to: audio)
        // Écrit sans `beginSession` : aucune capture de ce processus ne vise ce fichier.
        let marker = RecordingRecovery.Marker(
            audioPath: audio.path, startedAt: Date(timeIntervalSinceNow: -3600),
            processIdentifier: ProcessInfo.processInfo.processIdentifier,
            isChannelSeparated: false, hasMicrophone: true, hasSystemAudio: false)
        try JSONEncoder().encode(marker).write(to: RecordingRecovery.markerURL(forAudio: audio))

        let pending = RecordingRecovery.pendingRecoveries(in: workspace)
        XCTAssertEqual(pending.map(\.audioURL.lastPathComponent), ["homonyme.wav"])
    }

    /// Après une coupure de courant ou un plantage du système, le PID d'une capture coupée
    /// revient souvent à un service lancé au démarrage, qui vit toute la session : la capture
    /// n'était pas proposée tant qu'il tournait. Un processus né après le début de la capture
    /// ne peut pas être celui qui l'écrit.
    func testMarkerWhosePIDNowBelongsToAYoungerProcessIsOffered() throws {
        let workspace = Workspace(root: scratch.appendingPathComponent("workspace"))
        try workspace.prepare()
        // Le processus parent des tests vit pendant tout le test, et il est né bien après
        // 2001 comme bien avant maintenant.
        let parent = getppid()
        let reused = workspace.recordingsDirectory.appendingPathComponent("recycle.wav")
        try writeUnclosedRecording(seconds: 3, to: reused)
        RecordingRecovery.beginSession(
            RecordingRecovery.Marker(
                audioPath: reused.path, startedAt: Date(timeIntervalSince1970: 1_000_000_000),
                processIdentifier: parent, isChannelSeparated: false, hasMicrophone: true,
                hasSystemAudio: false))
        let running = workspace.recordingsDirectory.appendingPathComponent("en-cours.wav")
        try writeUnclosedRecording(seconds: 3, to: running)
        RecordingRecovery.beginSession(
            RecordingRecovery.Marker(
                audioPath: running.path, startedAt: Date(), processIdentifier: parent,
                isChannelSeparated: false, hasMicrophone: true, hasSystemAudio: false))

        let pending = RecordingRecovery.pendingRecoveries(in: workspace)
        XCTAssertEqual(
            pending.map(\.audioURL.lastPathComponent), ["recycle.wav"],
            "un processus plus ancien que la capture peut encore l'écrire : il est laissé")
    }

    /// Chaque règle du PID recyclé, isolée : le test précédent passe par les deux à la fois.
    func testRecycledPIDRulesKeepADoubtfulCaptureInPlace() {
        let boot = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func recycled(capture: Double, process: Double?, booted: Date? = boot) -> Bool {
            RecordingRecovery.isRecycled(
                captureStartedAt: boot.addingTimeInterval(capture),
                processStartedAt: process.map { boot.addingTimeInterval($0) }, bootedAt: booted)
        }
        XCTAssertTrue(
            recycled(capture: -30, process: 5),
            "capture de trente secondes coupée par un redémarrage, PID repris aussitôt")
        XCTAssertTrue(recycled(capture: 3600, process: 7200), "PID repris sans redémarrage")
        XCTAssertFalse(recycled(capture: 3600, process: 3000), "le processus précède la capture")
        XCTAssertFalse(
            recycled(capture: 3600, process: 3630),
            "trente secondes d'écart peuvent venir d'un réglage de l'horloge")
        XCTAssertFalse(recycled(capture: -5, process: nil), "marge autour du démarrage")
        XCTAssertFalse(
            recycled(capture: 3600, process: nil, booted: nil),
            "sans rien pour trancher, la capture est laissée")
    }
}
