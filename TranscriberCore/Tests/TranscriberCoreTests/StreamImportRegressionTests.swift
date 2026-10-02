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

    /// Sans FFmpeg, l'import par adresse échouait avant même de commencer, après avoir fait
    /// installer yt-dlp. Il demande désormais un flux qu'AVFoundation lit tel quel, sans la
    /// conversion qu'il est impossible de faire.
    func testWithoutFFmpegTheDownloadAsksForAStreamThatNeedsNoConversion() {
        let arguments = StreamImporter.downloadArguments(
            address: "https://example.com/watch?v=x", template: "/tmp/out.%(ext)s",
            ffmpegDirectory: nil)
        XCTAssertFalse(arguments.contains("-x"), "l'extraction exige FFmpeg")
        XCTAssertFalse(arguments.contains("--ffmpeg-location"))
        guard let index = arguments.firstIndex(of: "-f") else {
            return XCTFail("aucun format demandé")
        }
        XCTAssertTrue(arguments[index + 1].hasPrefix("bestaudio[ext=m4a]"))
        XCTAssertEqual(arguments.last, "https://example.com/watch?v=x")
    }

    /// Le dernier repli, « best », acceptait n'importe quel conteneur : sans FFmpeg, un WebM
    /// était téléchargé en entier, puis refusé à l'import faute de FFmpeg. Chaque format
    /// demandé doit être un AAC ou un MP4, qu'AVFoundation lit tel quel.
    func testWithoutFFmpegNoFormatFallsBackToAnyContainer() {
        let arguments = StreamImporter.downloadArguments(
            address: "https://example.com/watch?v=x", template: "/tmp/out.%(ext)s",
            ffmpegDirectory: nil)
        guard let index = arguments.firstIndex(of: "-f") else {
            return XCTFail("aucun format demandé")
        }
        for alternative in arguments[index + 1].split(separator: "/") {
            XCTAssertTrue(
                alternative.contains("ext=m4a") || alternative.contains("acodec^=mp4a")
                    || alternative.contains("ext=mp4"),
                "« \(alternative) » accepte un conteneur qu'AVFoundation ne lit pas")
        }
    }

    /// Quand aucun format lisible n'existe, le téléchargeur répond « Requested format is not
    /// available » : sans explication, l'utilisateur ne pouvait pas deviner que FFmpeg
    /// manquait.
    func testAFormatRefusedForLackOfFFmpegNamesFFmpeg() throws {
        let lines = [
            "[youtube] abc: Requested format is not available. Use --list-formats for a list of available formats"
        ]
        let explanation = try XCTUnwrap(
            StreamImporter.missingFFmpegExplanation(for: lines, ffmpegAvailable: false))
        XCTAssertTrue(explanation.contains("FFmpeg"), explanation)
        XCTAssertNil(StreamImporter.missingFFmpegExplanation(for: lines, ffmpegAvailable: true))
        XCTAssertNil(
            StreamImporter.missingFFmpegExplanation(
                for: ["HTTP Error 403: Forbidden"], ffmpegAvailable: false))
    }

    // MARK: - FFmpeg

    /// Pose une fausse application qui embarque les outils demandés.
    private func makeFakeApplication(with tools: [String], in subdirectory: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let application = root.appendingPathComponent("Fake.app", isDirectory: true)
        let folder = application.appendingPathComponent(subdirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for tool in tools {
            let file = folder.appendingPathComponent(tool)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: file)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return application
    }

    /// `ffprobe` n'était pas cherché dans `Resources/bin`, là où la distribution le dépose :
    /// un FFmpeg livré avec l'application aurait laissé les MKV à une durée nulle.
    func testFindsBothToolsInTheResourcesBinFolderOfTheApplication() throws {
        let application = try makeFakeApplication(
            with: ["ffmpeg", "ffprobe"], in: "Contents/Resources/bin")
        for tool in ["ffmpeg", "ffprobe"] {
            let found = FFmpegTool.locate(
                tool, applications: [{ application }], systemDirectories: [])
            XCTAssertEqual(
                found?.standardizedFileURL.path,
                application.appendingPathComponent("Contents/Resources/bin/\(tool)")
                    .standardizedFileURL.path, tool)
        }
    }

    func testTheBundledCopyComesBeforeTheOneOfThePackageManager() throws {
        let application = try makeFakeApplication(with: ["ffmpeg"], in: "Contents/Resources/bin")
        let system = try makeFakeApplication(with: ["ffmpeg"], in: "bin")
            .appendingPathComponent("bin")
        let found = FFmpegTool.locate(
            "ffmpeg", applications: [{ application }], systemDirectories: [system.path])
        XCTAssertTrue(found?.path.contains("Fake.app/Contents/Resources/bin") ?? false)
    }

    /// MacPorts installe dans `/opt/local/bin`, qui n'était pas cherché.
    func testLooksInHomebrewThenMacPorts() {
        XCTAssertEqual(
            FFmpegTool.systemDirectories, ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"])
    }

    func testTheMissingFFmpegMessageNamesTheFileAndTheFoldersSearched() {
        let message = TranscriberError.ffmpegMissing(URL(fileURLWithPath: "/tmp/réunion.mkv"))
            .localizedDescription
        XCTAssertTrue(message.contains("réunion.mkv"))
        XCTAssertTrue(message.contains("/opt/local/bin"))
    }

    /// `-v quiet` ne laissait d'un fichier abîmé que « code 1 ».
    func testFFprobeReportsItsErrors() {
        let arguments = FFmpegTool.probeArguments(for: URL(fileURLWithPath: "/tmp/a.mkv"))
        XCTAssertEqual(arguments.prefix(2), ["-v", "error"])
        XCTAssertFalse(arguments.contains("quiet"))
    }

    func testKeepsTheMessageOfFFprobeWithoutTheFileName() {
        XCTAssertEqual(
            FFmpegTool.firstMeaningfulLine(
                of: "/Users/x/tronque.mp4: Invalid data found when processing input\n"),
            "Invalid data found when processing input")
    }

    /// FFmpeg écrit son journal d'erreur sur stderr ; il n'était lu qu'à la fin du processus.
    /// Au-delà des 64 Kio d'un tube, l'outil se bloquait et la file de traitement avec lui.
    /// Le garde-temps fait échouer le test au lieu de figer la suite.
    func testDecodingReturnsWhenTheToolWritesMoreThanAPipeHolds() {
        let finished = expectation(description: "l'outil rend la main")
        let outcome = Outcome()
        Task {
            do {
                _ = try await FFmpegTool.run(
                    URL(fileURLWithPath: "/bin/sh"),
                    arguments: [
                        "-c",
                        "for i in $(seq 1 3000); do echo \"[mp3] erreur de trame numéro $i\" 1>&2; done; exit 69",
                    ])
                outcome.set("réussite inattendue")
            } catch {
                outcome.set(error.localizedDescription)
            }
            finished.fulfill()
        }
        wait(for: [finished], timeout: 20)
        let message = outcome.value ?? ""
        // Seules les dernières lignes expliquent l'arrêt ; le journal entier remontait.
        XCTAssertTrue(message.contains("numéro 3000"), message)
        XCTAssertFalse(message.contains("numéro 1\n"), message)
        XCTAssertLessThan(message.count, 1_000)
    }

    /// Annuler un traitement n'atteignait ni la continuation ni le processus : un décodage
    /// bloqué restait « en cours » jusqu'à la fermeture de l'application.
    func testCancellingStopsTheDecoder() async throws {
        let started = Date()
        let task = Task {
            try await FFmpegTool.run(URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"])
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("un processus annulé ne doit pas aboutir")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    /// Résultat posé depuis une tâche concurrente.
    private final class Outcome: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: String?

        func set(_ value: String) {
            lock.lock()
            stored = value
            lock.unlock()
        }

        var value: String? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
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

    // MARK: - Signature de la publication

    private var publishedChecksums: Data { Data(ytDlpChecksumsFixture.utf8) }

    private func signature(_ base64: String) throws -> Data {
        try XCTUnwrap(Data(base64Encoded: base64, options: .ignoreUnknownCharacters))
    }

    func testTheEmbeddedKeyIsTheOneYtDlpPublishes() throws {
        let key = try YtDlpSignature.publicKey()
        XCTAssertEqual(YtDlpSignature.hex(key.fingerprint), YtDlpSignature.expectedFingerprint)
        XCTAssertEqual(key.modulus.count, 512, "clé RSA de 4 096 bits")
    }

    func testVerifiesTheSignatureThatYtDlpPutsOnItsChecksums() throws {
        XCTAssertEqual(publishedChecksums.count, 1595, "l'échantillon doit être octet pour octet")
        XCTAssertNoThrow(
            try YtDlpSignature.verify(
                document: publishedChecksums,
                signature: try signature(ytDlpChecksumsSignatureFixture)))
    }

    /// L'empreinte publiée écartait un fichier tronqué, pas une publication remplacée : qui
    /// remplace le binaire remplace aussi la liste. La signature, elle, ne se refait pas.
    func testRejectsAChecksumListAlteredAfterSigning() throws {
        var altered = ytDlpChecksumsFixture
        altered = altered.replacingOccurrences(
            of: "0f192b7ec147ab6288885d6351d9ab67367640029b4377576ef46dd79cf7b202",
            with: "1f192b7ec147ab6288885d6351d9ab67367640029b4377576ef46dd79cf7b202")
        XCTAssertThrowsError(
            try YtDlpSignature.verify(
                document: Data(altered.utf8),
                signature: try signature(ytDlpChecksumsSignatureFixture)))
    }

    func testRejectsAListSignedByAnotherKey() throws {
        XCTAssertThrowsError(
            try YtDlpSignature.verify(
                document: publishedChecksums,
                signature: try signature(foreignChecksumsSignatureFixture))
        ) { error in
            XCTAssertEqual(error as? YtDlpSignature.Failure, .signedByAnotherKey)
        }
    }

    func testRejectsSomethingThatIsNotASignature() {
        XCTAssertThrowsError(
            try YtDlpSignature.verify(
                document: publishedChecksums, signature: Data("<html>404</html>".utf8)))
    }

    /// Les refus précédents tombent tous avant le calcul RSA (émetteur, deux octets de tête,
    /// analyse des paquets) : une vérification RSA qui accepterait tout passait la suite. Ici,
    /// émetteur et condensé sont intacts, seul l'entier de la signature change.
    func testRejectsASignatureWhoseRSAValueWasAltered() throws {
        var altered = try signature(ytDlpChecksumsSignatureFixture)
        // L'entier RSA (512 octets pour une clé de 4 096 bits) clôt le paquet : un octet pris
        // vers la fin lui appartient forcément.
        let index = altered.count - 100
        altered[index] ^= 0x01
        XCTAssertThrowsError(
            try YtDlpSignature.verify(document: publishedChecksums, signature: altered)
        ) { error in
            XCTAssertEqual(error as? YtDlpSignature.Failure, .invalidSignature)
        }
    }

    // MARK: - Installation et mise à jour

    /// Transport d'essai : chaque accès réseau est compté, et un accès inattendu échoue.
    private final class FakeRelease: @unchecked Sendable {
        private let lock = NSLock()
        private var requested: [String] = []
        let version: String
        let binary: URL?
        let checksums: Data
        let acceptsSignature: Bool

        init(version: String, binary: URL?, checksums: Data, acceptsSignature: Bool) {
            self.version = version
            self.binary = binary
            self.checksums = checksums
            self.acceptsSignature = acceptsSignature
        }

        var requests: [String] {
            lock.lock()
            defer { lock.unlock() }
            return requested
        }

        private func record(_ url: URL) {
            lock.lock()
            requested.append(url.lastPathComponent)
            lock.unlock()
        }

        var transport: YtDlp.Transport {
            YtDlp.Transport(
                latestVersion: { self.version },
                data: { url in
                    self.record(url)
                    return url.lastPathComponent == "SHA2-256SUMS" ? self.checksums : Data("sig".utf8)
                },
                download: { url, progress in
                    self.record(url)
                    guard let binary = self.binary else { throw URLError(.badServerResponse) }
                    let copy = FileManager.default.temporaryDirectory
                        .appendingPathComponent(UUID().uuidString)
                    try FileManager.default.copyItem(at: binary, to: copy)
                    progress(1)
                    return copy
                },
                verifySignature: { _, _ in
                    if !self.acceptsSignature { throw YtDlpSignature.Failure.invalidSignature }
                })
        }
    }

    private func makeTools() throws -> URL {
        let tools = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("Tools", isDirectory: true)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: tools.deletingLastPathComponent()) }
        return tools
    }

    /// Un faux yt-dlp : un script qui répond à `--version`.
    private func makeFakeBinary(version: String, at url: URL) throws {
        try Data("#!/bin/sh\necho \(version)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    /// « Rechercher une mise à jour » retéléchargeait les 37 Mo du binaire à chaque clic.
    func testDoesNotDownloadAgainWhenTheManagedCopyIsUpToDate() async throws {
        let tools = try makeTools()
        try makeFakeBinary(version: "2026.08.19", at: YtDlp.managedExecutable(in: tools))
        let release = FakeRelease(
            version: "2026.08.19", binary: nil, checksums: Data(), acceptsSignature: true)

        let outcome = try await YtDlp.update(into: tools, onStage: nil, transport: release.transport)

        guard case .alreadyUpToDate(let installation) = outcome else {
            return XCTFail("un exemplaire à jour a été retéléchargé")
        }
        XCTAssertEqual(installation.version, "2026.08.19")
        XCTAssertTrue(release.requests.isEmpty, "requêtes inattendues : \(release.requests)")
    }

    func testANewerReleaseIsDownloadedAndVerified() async throws {
        let tools = try makeTools()
        try makeFakeBinary(version: "2026.08.19", at: YtDlp.managedExecutable(in: tools))
        let newer = tools.deletingLastPathComponent().appendingPathComponent("nouveau")
        try makeFakeBinary(version: "2026.09.30", at: newer)
        let checksums = Data("\(try YtDlp.sha256(ofFileAt: newer))  yt-dlp_macos\n".utf8)
        let release = FakeRelease(
            version: "2026.09.30", binary: newer, checksums: checksums, acceptsSignature: true)

        let outcome = try await YtDlp.update(into: tools, onStage: nil, transport: release.transport)

        guard case .installed(let installation) = outcome else {
            return XCTFail("la nouvelle version n'a pas été installée")
        }
        XCTAssertEqual(installation.version, "2026.09.30")
        XCTAssertEqual(release.requests, ["SHA2-256SUMS", "SHA2-256SUMS.sig", "yt-dlp_macos"])
    }

    /// Une liste d'empreintes que la clé du projet n'a pas signée arrête tout, avant même le
    /// téléchargement du binaire.
    func testAnUnsignedReleaseInstallsNothing() async throws {
        let tools = try makeTools()
        let binary = tools.deletingLastPathComponent().appendingPathComponent("piégé")
        try makeFakeBinary(version: "2026.09.30", at: binary)
        let checksums = Data("\(try YtDlp.sha256(ofFileAt: binary))  yt-dlp_macos\n".utf8)
        let release = FakeRelease(
            version: "2026.09.30", binary: binary, checksums: checksums, acceptsSignature: false)

        do {
            _ = try await YtDlp.update(into: tools, onStage: nil, transport: release.transport)
            XCTFail("une publication non signée a été installée")
        } catch {
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: YtDlp.managedExecutable(in: tools).path))
            XCTAssertFalse(release.requests.contains("yt-dlp_macos"))
        }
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

// MARK: - Échantillons de la publication 2026.08.19 de yt-dlp

/// Liste d'empreintes publiée avec yt-dlp 2026.08.19, telle quelle.
let ytDlpChecksumsFixture = """
    1fa6733c37ea6fb51c99ad8fe785e7b7e5f3246c9b980230329d4fb72ed8d4d6  yt-dlp
    66674953fe251b89f4d08c5f0e35e0728679bd67ab3d7d05c0562af101dd3e7a  yt-dlp.exe
    072aad4f2a7604e92155f61a275a4752dc64046c8f6d90df3710525d94cd37c1  yt-dlp.tar.gz
    05b438997bafc3affdfda9d041353c9d73e04dc842207254b655b0887c4445b0  yt-dlp_arm64.exe
    58162f9bfdc27458ea47bfcb311cf47028f17d8154a8bf7d689861d46399230a  yt-dlp_linux
    32e72032766bef9199d99d15beb69fd52e46df8f8b06f0d8745db59e04d339e9  yt-dlp_linux.zip
    b16e4dab368a816cd05d477d698a605a6ae87ccee1c8ffd38fa21d7254141fcc  yt-dlp_linux_aarch64
    4e27ad43f3a34bacffd078694eb3edbb4e3b378e7da44edab2be02e98555516e  yt-dlp_linux_aarch64.zip
    bd51eb5fed7788008f4f30d281a182376a1297910b6c78e747403e757a546508  yt-dlp_linux_armv7l.zip
    0f192b7ec147ab6288885d6351d9ab67367640029b4377576ef46dd79cf7b202  yt-dlp_macos
    07e54b0865303c864006925913bce2604f8ee8cc6f18699bac9c309f9328a6d8  yt-dlp_macos.zip
    f3dec9cfeaf304cec98290fe41c6ad465d4b747d302473559643e7af24929722  yt-dlp_musllinux
    a8a9761628be455368db73ab54a2858da22342084f300f7e0d50bdcbef2acf82  yt-dlp_musllinux.zip
    17b164c4d258be92bb1ad146cb7c336b783aedb380814aabbcb7d52937f77e57  yt-dlp_musllinux_aarch64
    46087f4965f48612d056c6e4b00a0898e8230ba90d709a0a751c7cc5735a1da3  yt-dlp_musllinux_aarch64.zip
    30b4c14aafab6082becff7881e41b76df46dc43ea7633479410a91e29da492bf  yt-dlp_win.zip
    2ad49db7429a6204721f711a44199a8c9fa8d5df2183dd7fedc4ef6c9e2e50d3  yt-dlp_win_arm64.zip
    dc7c11f014af67f23d9fd989868048abedbce01709ff642a29eb3f7578b802f7  yt-dlp_win_x86.zip
    a8f91bd41452506bc81ebd2f369b186fea0ee7075413ba00cef9fd346a0a5d0c  yt-dlp_x86.exe

    """

/// Signature de cette liste par la clé du projet (fichier SHA2-256SUMS.sig), en base64.
let ytDlpChecksumsSignatureFixture = """
    iQIzBAABCgAdFiEErAy75oSNaoc0ZK9OV89lkztadYEFAmqGQLkACgkQV89lkztadYEDvBAA50RZc18DPwjW48fR5rDKN3cd
    fn7NTMvkeNsTAQ9SmmCY7sP71BEYrYu04r80cCDVvMlOC0OvDTlQUkHMf4yKjLGWgr4zaQgHZWv+k+Y348t2rSoNoPl6rh2Z
    +NLGcRzTNzK8CVeZkWroCEVe6DlC+2L1dy2esxlqxc27JxpJKFSxap7tPn0duFjLe019Dgi0Oulb86+AeI3smXTVThVoA5Rl
    jogbFptYd5G1aLxa6H2GLQh7k97N/6UdiNNZuZ/KZ3BpVqI0kAM63ipL0sJUcqHe80SX0WySYhH7S6RoScsLeHBZwuM+Ma92
    sdAs6cA0pxzcLaaZ4bBH4RDsfDncZHhknZblcXvsAUhiZsVBZHDYaM6ugvpoWuP6Z9/sBHbiCLAX/rIkx4jUsl605efiQfsZ
    ttAM8kxyz7LUAy/gA3CmYKt25swiaKC2xJAbFIUZfy948zKLk7VwFfjdErFXDlt5SyibRVIflutaZEBlYzz9EDdnJVfi/JyE
    K2rZQAntZAaq9xJWY5NjpufkV9VB3WskRyV4V+ZDCjhbayaaJz6SUdgSaxUyguzicE3/Jmtizva32Cq/PsIsopxoBbtLsohK
    JEYoojdQLRssDicZ8u7swut29bLeKlx0VAyABpaZgzK8m0AJwL0Qd/R3YmJhL+oClM49pquA22zV43jEkTg=
    """

/// La même liste signée par une autre clé RSA, créée pour l'essai.
let foreignChecksumsSignatureFixture = """
    iQFJBAABCgAzFiEEXcv6dENgdPOzLXzwxj13tICI7KQFAmq/WukVHGZhdXhAZXhhbXBsZS5pbnZhbGlkAAoJEMY9d7SAiOyk
    B9IH/3YgbzvZOi/AfcIK4pcummi1wp4cZpUkkmiFeLLUjgU/zAlI6MBuLCGistU74xhrYvRIXjUU1m/teRhrGchg8I9+Tm7p
    MAdqTb0x64yI+IwmBYmCRPQiyUJ3aoE8YyXmv0nb0HDv2zjE87Ok6owSCpSCywyZYztlf36VZF4xUs504KObisEUTv0P0Skq
    NoYyyPlckPI9iR3VwcwWXimlRNUZ8cmIB8aH2Gt4jIbW8Gsybe9ketXR3xFHdvb2ofVzmvrBUp/yOruteF63MrO2UlYIdbPM
    QMOaLc1JCCI0JiLtWdPyM5URVygYrkZxQIJa/T46Cs2O+U3KJx0D8hHWi7s=
    """
