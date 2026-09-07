import Foundation
import XCTest

@testable import TranscriberCore

/// Non-régressions de l'import depuis une adresse en ligne : qualification des échecs,
/// conservation de ce que dit le téléchargeur, fraîcheur du binaire et plomberie des tubes.
final class StreamImportRegressionTests: XCTestCase {

    // MARK: - Qualification de l'échec

    /// L'import passait par le chemin d'erreur du décodeur audio : un téléchargement refusé
    /// s'annonçait « lecture audio impossible », alors que rien n'avait été lu, et faisait
    /// chercher le défaut du côté du fichier plutôt que de la récupération.
    func testAFailedImportIsNotReportedAsAnAudioDecodingFailure() {
        let decoding = TranscriberError.audioDecodingFailed("HTTP Error 403: Forbidden")
        let importing = TranscriberError.streamImportFailed("HTTP Error 403: Forbidden")
        XCTAssertNotEqual(decoding.localizedDescription, importing.localizedDescription)
        XCTAssertTrue(importing.localizedDescription.contains("403"))
    }

    /// Le téléchargeur annonce sa propre péremption par un avertissement, jamais par une
    /// erreur. L'application le faisait taire, ne gardait que la ligne d'erreur, et
    /// n'affichait donc que le symptôme d'une cause que l'outil venait de nommer.
    func testKeepsTheWarningsThatNameTheCauseOfAFailure() {
        let output = """
            WARNING: Your yt-dlp version (2025.12.08) is older than 90 days!
            [youtube] Extracting URL: https://example.com/watch?v=x
            [download] Destination: video.webm
            ERROR: unable to download video data: HTTP Error 403: Forbidden
            """
        let kept = StreamImporter.significantLines(standardError: output, standardOutput: "")
        XCTAssertEqual(kept.count, 2)
        XCTAssertTrue(kept.contains { $0.contains("older than 90 days") })
        XCTAssertTrue(kept.contains { $0.contains("HTTP Error 403") })
        XCTAssertFalse(kept.contains { $0.contains("Extracting URL") })
    }

    func testDoesNotRepeatTheSameLineTwice() {
        let kept = StreamImporter.significantLines(
            standardError: "ERROR: nope\nERROR: nope", standardOutput: "ERROR: nope")
        XCTAssertEqual(kept, ["nope"])
    }

    /// L'extraction de la piste audio est confiée à FFmpeg, que le téléchargeur cherche dans
    /// le chemin d'exécution. Les processus sont lancés dans un environnement dépouillé : sans
    /// l'emplacement donné explicitement, le média était téléchargé en entier puis perdu.
    func testDownloadTellsTheDownloaderWhereFFmpegIs() {
        let arguments = StreamImporter.downloadArguments(
            address: "https://example.com/watch?v=x", template: "/tmp/out.%(ext)s",
            ffmpegDirectory: URL(fileURLWithPath: "/opt/homebrew/bin"))
        guard let index = arguments.firstIndex(of: "--ffmpeg-location") else {
            return XCTFail("l'emplacement de FFmpeg n'est pas transmis")
        }
        XCTAssertEqual(arguments[index + 1], "/opt/homebrew/bin")
    }

    func testDownloadNeverSilencesTheDownloader() {
        let arguments = StreamImporter.downloadArguments(
            address: "https://example.com/watch?v=x", template: "/tmp/out.%(ext)s",
            ffmpegDirectory: URL(fileURLWithPath: "/opt/homebrew/bin"))
        XCTAssertFalse(arguments.contains("--no-warnings"))
        XCTAssertFalse(arguments.contains("--quiet"))
    }

    // MARK: - Avancement

    func testReadsThePercentageOfTheDownloaderOutput() {
        let progress = StreamImporter.progress(
            fromLine: "[download]  61.0% of    3.28MiB at   24.69MiB/s ETA 00:00")
        XCTAssertEqual(progress?.stage, .downloading)
        XCTAssertEqual(progress?.fraction ?? 0, 0.61, accuracy: 0.001)
    }

    func testConversionIsAStageOfItsOwn() {
        let progress = StreamImporter.progress(fromLine: "[ExtractAudio] Destination: audio.m4a")
        XCTAssertEqual(progress?.stage, .converting)
        XCTAssertNil(progress?.fraction)
    }

    func testLinesThatCarryNoProgressAreIgnored() {
        XCTAssertNil(StreamImporter.progress(fromLine: "[youtube] Extracting URL: https://x"))
    }

    // MARK: - Fichier produit

    /// Le téléchargeur écrivait autrefois dans le dossier des enregistrements et retombait
    /// donc sur le fichier déjà là. Depuis qu'il travaille à l'écart, un même média redemandé
    /// laisserait un fichier de plus à chaque essai, pour un enregistrement que la
    /// bibliothèque écarterait ensuite comme doublon.
    func testASecondFetchOfTheSameMediaKeepsASingleFile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let staging = directory.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        let content = Data(repeating: 0xAB, count: 40_000)
        let first = staging.appendingPathComponent("Interview.m4a")
        try content.write(to: first)
        let placed = try StreamImporter.place(first, in: directory)

        let again = staging.appendingPathComponent("Interview.m4a")
        try content.write(to: again)
        let placedAgain = try StreamImporter.place(again, in: directory)

        XCTAssertEqual(placed, placedAgain)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .filter { $0.hasSuffix(".m4a") }.count, 1)
    }

    /// Deux médias différents portant le même titre restent deux fichiers.
    func testTwoDifferentMediaSharingATitleBothSurvive() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let staging = directory.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        let first = staging.appendingPathComponent("Interview.m4a")
        try Data(repeating: 0xAB, count: 40_000).write(to: first)
        let placed = try StreamImporter.place(first, in: directory)

        let other = staging.appendingPathComponent("Interview.m4a")
        try Data(repeating: 0xCD, count: 40_000).write(to: other)
        let placedOther = try StreamImporter.place(other, in: directory)

        XCTAssertNotEqual(placed, placedOther)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .filter { $0.hasSuffix(".m4a") }.count, 2)
    }

    func testDoesNotOverwriteAFileAlreadyPresent() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let taken = directory.appendingPathComponent("Interview.m4a")
        try Data("x".utf8).write(to: taken)

        let free = StreamImporter.availableURL(for: taken)
        XCTAssertNotEqual(free, taken)
        XCTAssertEqual(free.pathExtension, "m4a")
        XCTAssertFalse(FileManager.default.fileExists(atPath: free.path))
    }

    // MARK: - Fraîcheur du téléchargeur

    func testReadsTheReleaseDateFromTheVersionNumber() {
        let date = try? XCTUnwrap(YtDlp.releaseDate(ofVersion: "2026.08.19"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try! XCTUnwrap(TimeZone(identifier: "UTC"))
        let components = calendar.dateComponents([.year, .month, .day], from: try! XCTUnwrap(date))
        XCTAssertEqual(components.year, 2026)
        XCTAssertEqual(components.month, 8)
        XCTAssertEqual(components.day, 19)
    }

    func testATooOldDownloaderIsFlaggedBeforeItFails() {
        let now = try! XCTUnwrap(YtDlp.releaseDate(ofVersion: "2026.09.07"))
        XCTAssertTrue(YtDlp.isStale(version: "2025.12.08", now: now))
        XCTAssertFalse(YtDlp.isStale(version: "2026.08.19", now: now))
    }

    /// Une version illisible ne prouve rien : la déclarer périmée pousserait à réinstaller un
    /// binaire qui fonctionne, sur la seule foi d'un numéro qu'on n'a pas su lire.
    func testAnUnreadableVersionIsNotJudged() {
        XCTAssertFalse(YtDlp.isStale(version: nil))
        XCTAssertFalse(YtDlp.isStale(version: "unknown"))
        XCTAssertNil(YtDlp.releaseDate(ofVersion: "2026.13.99"))
    }

    /// Le piège serait d'installer un binaire à jour et de continuer d'échouer parce qu'un
    /// exemplaire plus ancien reste choisi.
    func testKeepsTheMostRecentOfTheInstallationsFound() {
        let managed = YtDlp.Installation(
            url: URL(fileURLWithPath: "/ws/Tools/yt-dlp"), origin: .managed, version: "2025.01.01")
        let homebrew = YtDlp.Installation(
            url: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"), origin: .external,
            version: "2026.08.19")
        XCTAssertEqual(YtDlp.preferred(among: [managed, homebrew])?.origin, .external)
    }

    /// À versions égales, celui que l'application gère : c'est le seul qu'elle sait remplacer.
    func testOnATieTheManagedInstallationWins() {
        let managed = YtDlp.Installation(
            url: URL(fileURLWithPath: "/ws/Tools/yt-dlp"), origin: .managed, version: "2026.08.19")
        let homebrew = YtDlp.Installation(
            url: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"), origin: .external,
            version: "2026.08.19")
        XCTAssertEqual(YtDlp.preferred(among: [homebrew, managed])?.origin, .managed)
        XCTAssertEqual(YtDlp.preferred(among: [managed, homebrew])?.origin, .managed)
    }

    func testAnInstallationThatDoesNotAnswerLosesAgainstOneThatDoes() {
        let mute = YtDlp.Installation(
            url: URL(fileURLWithPath: "/ws/Tools/yt-dlp"), origin: .managed, version: nil)
        let answering = YtDlp.Installation(
            url: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"), origin: .external,
            version: "2020.01.01")
        XCTAssertEqual(YtDlp.preferred(among: [mute, answering])?.version, "2020.01.01")
    }

    func testAnExternalInstallationOffersTheCommandThatUpdatesIt() {
        let homebrew = YtDlp.Installation(
            url: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"), origin: .external,
            version: "2025.12.08")
        XCTAssertEqual(homebrew.manualUpdateCommand, "brew upgrade yt-dlp")

        let managed = YtDlp.Installation(
            url: URL(fileURLWithPath: "/ws/Tools/yt-dlp"), origin: .managed, version: "2026.08.19")
        XCTAssertNil(managed.manualUpdateCommand)
    }

    // MARK: - Installation

    func testReadsThePublishedChecksumOfTheMacBinary() {
        let manifest = """
            1fa6733c37ea6fb51c99ad8fe785e7b7e5f3246c9b980230329d4fb72ed8d4d6  yt-dlp
            0f192b7ec147ab6288885d6351d9ab67367640029b4377576ef46dd79cf7b202  yt-dlp_macos
            07e54b0865303c864006925913bce2604f8ee8cc6f18699bac9c309f9328a6d8  yt-dlp_macos.zip
            """
        XCTAssertEqual(
            YtDlp.checksum(forAsset: "yt-dlp_macos", in: manifest),
            "0f192b7ec147ab6288885d6351d9ab67367640029b4377576ef46dd79cf7b202")
        XCTAssertNil(YtDlp.checksum(forAsset: "yt-dlp_linux", in: manifest))
    }

    /// Le nom exact compte : `yt-dlp` est un préfixe de `yt-dlp_macos`, et confondre les deux
    /// ferait rejeter un téléchargement pourtant intact.
    func testDoesNotConfuseTwoAssetsSharingAPrefix() {
        let manifest = """
            aaaa  yt-dlp
            bbbb  yt-dlp_macos
            """
        XCTAssertEqual(YtDlp.checksum(forAsset: "yt-dlp", in: manifest), "aaaa")
    }

    func testComputesTheChecksumOfAFileOnDisk() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).bin")
        try Data("abc".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(
            try YtDlp.sha256(ofFileAt: file),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testTheManagedBinaryLivesInTheWorkspace() {
        let workspace = Workspace(root: URL(fileURLWithPath: "/tmp/ws"))
        let managed = YtDlp.managedExecutable(in: workspace.toolsDirectory)
        XCTAssertTrue(managed.path.hasPrefix(workspace.root.path))
        XCTAssertEqual(managed.lastPathComponent, "yt-dlp")
    }

    // MARK: - Exécution

    /// Un tube Unix retient 64 Kio : lire la sortie après la fin du processus fait attendre
    /// pour toujours un programme qui en écrit davantage. yt-dlp, en mode progression, dépasse
    /// largement cette taille.
    func testKeepsTheOutputOfAProgramThatWritesMoreThanAPipeHolds() async throws {
        let result = try await ProcessRunner.run(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "for i in $(seq 1 4000); do echo \"ligne $i de remplissage\"; done"])
        XCTAssertTrue(result.succeeded)
        XCTAssertTrue(result.standardOutput.contains("ligne 4000 de remplissage"))
    }

    func testReportsLinesWhileTheProgramIsStillRunning() async throws {
        let collected = LineCollector()
        let result = try await ProcessRunner.run(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "echo premiere; sleep 0.3; echo seconde"],
            onOutputLine: { line in collected.append(line) })
        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(collected.lines, ["premiere", "seconde"])
    }

    /// Les programmes qui affichent une progression réécrivent leur ligne avec un retour
    /// chariot seul : attendre un saut de ligne ne rendrait l'avancement qu'une fois fini.
    func testSplitsLinesOnACarriageReturnToo() async throws {
        let collected = LineCollector()
        _ = try await ProcessRunner.run(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf '10%%\\r50%%\\r100%%\\n'"],
            onOutputLine: { line in collected.append(line) })
        XCTAssertEqual(collected.lines, ["10%", "50%", "100%"])
    }

    /// Constater la fin d'un processus récolte son statut : une attente posée après coup
    /// guette une notification déjà consommée et ne rend jamais la main. Le défaut est
    /// intermittent, puisqu'il dépend de l'instant où la boucle voit la transition, d'où la
    /// répétition. Le garde-temps est là pour que la régression échoue au lieu de figer la
    /// suite entière, comme elle l'a fait.
    func testAlwaysReturnsForAProgramThatEndsRightAway() {
        let finished = expectation(description: "les exécutions successives rendent la main")
        Task {
            for _ in 1...15 {
                _ = try? await ProcessRunner.run(
                    URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "exit 0"])
            }
            finished.fulfill()
        }
        wait(for: [finished], timeout: 30)
    }

    func testKeepsWhatAFailingProgramWroteBeforeStopping() async throws {
        let result = try await ProcessRunner.run(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "echo 'ERROR: refuse' 1>&2; exit 3"])
        XCTAssertEqual(result.exitCode, 3)
        XCTAssertTrue(result.standardError.contains("ERROR: refuse"))
    }

    /// Rassemble les lignes rendues au fil de l'eau depuis un contexte concurrent.
    private final class LineCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String] = []

        func append(_ line: String) {
            lock.lock()
            storage.append(line)
            lock.unlock()
        }

        var lines: [String] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }
}
