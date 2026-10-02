import AVFoundation
import CryptoKit
import FluidAudio
import Foundation
import XCTest

@testable import TranscriberCore

/// Non-régressions des modèles, de l'espace de travail, de l'import et du réseau : lecture des
/// fichiers importés, dossier surveillé, catalogue et installation des modèles, déplacement de
/// l'espace de travail, ressources du cœur.
final class ModelsWorkspaceRegressionTests: XCTestCase {

    // MARK: - Outillage

    private var scratch: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("models-workspace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
        try super.tearDownWithError()
    }

    private func makeStore() throws -> LibraryStore {
        LibraryStore(database: try AppDatabase.inMemory())
    }

    /// Écrit un WAV de parole factice (une sinusoïde), lisible par AVFoundation.
    @discardableResult
    private func makeWave(at url: URL, seconds: Double = 1) throws -> URL {
        let format = try XCTUnwrap(
            AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(16_000 * seconds)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for index in 0..<Int(frames) {
            samples[index] = 0.3 * sinf(Float(index) * 2 * .pi * 220 / 16_000)
        }
        try file.write(from: buffer)
        return url
    }

    // MARK: - Fichier absent ou abîmé

    /// Un fichier déplacé passait par AVFoundation puis par ffprobe : l'échec accusait FFmpeg
    /// ou se résumait à « code 1 », et faisait chercher la panne du côté du décodeur.
    func testAMissingFileIsReportedAsMissing() async {
        let url = scratch.appendingPathComponent("déplacé.mp4")
        do {
            _ = try await MediaInspector.inspect(url)
            XCTFail("un fichier absent ne doit pas s'inspecter")
        } catch {
            guard case TranscriberError.fileMissing(let missing) = error else {
                return XCTFail("raison inattendue : \(error.localizedDescription)")
            }
            XCTAssertEqual(missing.lastPathComponent, "déplacé.mp4")
            XCTAssertFalse(error.localizedDescription.contains("FFmpeg"))
        }
    }

    /// Un WAV abîmé donnait « Lecture audio impossible : code 1 » avec FFmpeg, et réclamait
    /// FFmpeg sans lui. C'est le fichier qui est en cause, et le message doit le dire.
    func testADamagedWaveFileIsCalledUnreadable() async throws {
        let url = scratch.appendingPathComponent("corrompu.wav")
        try Data((0..<20_000).map { UInt8(truncatingIfNeeded: $0 &* 7919) }).write(to: url)
        do {
            _ = try await MediaInspector.inspect(url)
            XCTFail("un fichier abîmé ne doit pas s'inspecter")
        } catch {
            guard case TranscriberError.unreadableMedia(let failed, _) = error else {
                return XCTFail("raison inattendue : \(error.localizedDescription)")
            }
            XCTAssertEqual(failed.lastPathComponent, "corrompu.wav")
            XCTAssertFalse(error.localizedDescription.contains("code 1"))
            XCTAssertFalse(error.localizedDescription.contains("FFmpeg"))
        }
    }

    /// OGG et Opus se décodent par AVFoundation sur un système récent, et étaient pourtant
    /// envoyés d'office à FFmpeg, donc refusés sur un Mac qui ne l'a pas.
    func testAnOpusVoiceNoteIsReadWithoutFFmpeg() async throws {
        let opus = scratch.appendingPathComponent("note vocale.opus")
        let data = try XCTUnwrap(
            Data(base64Encoded: opusVoiceNoteFixture, options: .ignoreUnknownCharacters))
        try data.write(to: opus)
        let info = try await MediaInspector.inspect(opus)
        XCTAssertFalse(info.needsFFmpeg)
        XCTAssertEqual(info.duration, 2, accuracy: 0.2)
    }

    // MARK: - Ce que l'import écarte

    /// Un chemin absent, un format non pris en charge ou un dossier sans média disparaissaient
    /// sans un mot : déposer un .mxf ne produisait aucune réaction.
    func testEveryDiscardedItemComesBackWithItsReason() async throws {
        let store = try makeStore()
        let importer = MediaImporter(store: store, workspace: Workspace(root: scratch))
        let missing = scratch.appendingPathComponent("absent.wav")
        let unsupported = scratch.appendingPathComponent("rushes.mxf")
        try Data("x".utf8).write(to: unsupported)
        let emptyFolder = scratch.appendingPathComponent("Notes", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyFolder, withIntermediateDirectories: true)
        try Data("compte rendu".utf8).write(to: emptyFolder.appendingPathComponent("cr.txt"))
        let good = try makeWave(at: scratch.appendingPathComponent("entretien.wav"))

        let result = await importer.import([missing, unsupported, emptyFolder, good])

        XCTAssertEqual(result.imported.map(\.title), ["entretien"])
        let reasons = Dictionary(
            uniqueKeysWithValues: result.rejected.map { ($0.url.lastPathComponent, $0.reason) })
        XCTAssertEqual(Set(reasons.keys), ["absent.wav", "rushes.mxf", "Notes"])
        XCTAssertEqual(
            reasons["rushes.mxf"],
            CoreResources.bundle.localizedString(forKey: "import.unsupported", value: nil, table: nil))
        XCTAssertEqual(Set(reasons.values).count, 3, "chaque cas a sa propre raison")
        // Les raisons ne répètent pas le nom, que l'application affiche déjà devant.
        for (name, reason) in reasons {
            XCTAssertFalse(reason.isEmpty, name)
            XCTAssertFalse(reason.contains(name), "\(name) : \(reason)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    /// Dans un dossier qui contient des médias, les autres fichiers ne sont pas des refus :
    /// demander l'import d'un dossier, c'est demander ses médias.
    func testOtherFilesInAFolderOfMediaAreNotReportedAsRejections() throws {
        let folder = scratch.appendingPathComponent("Séance", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try makeWave(at: folder.appendingPathComponent("prise.wav"))
        try Data("photo".utf8).write(to: folder.appendingPathComponent("affiche.jpg"))

        let expansion = MediaImporter.expandReportingRejections([folder])
        XCTAssertEqual(expansion.files.map(\.lastPathComponent), ["prise.wav"])
        XCTAssertTrue(expansion.rejected.isEmpty)
    }

    /// Importer un dossier qui contient l'espace de travail (Documents, quand l'espace y a été
    /// déplacé) ramassait les WAV intermédiaires des traitements et les captures déjà dans la
    /// bibliothèque. Choisir l'espace lui-même, ou l'un de ses dossiers, est refusé avec la
    /// raison.
    func testImportingAFolderLeavesTranscribersOwnWorkspaceAlone() throws {
        let documents = scratch.appendingPathComponent("Documents", isDirectory: true)
        let workspace = Workspace(root: documents.appendingPathComponent("Transcriber", isDirectory: true))
        try workspace.prepare()
        try Data(count: 1024).write(to: workspace.databaseURL)
        let media = workspace.directory(forRecording: 1)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data(count: 4096).write(to: media.appendingPathComponent("audio-16k.wav"))
        try Data(count: 4096).write(to: workspace.recordingsDirectory.appendingPathComponent("capture.wav"))
        try Data(count: 4096).write(to: documents.appendingPathComponent("entretien.m4a"))

        let expansion = MediaImporter.expandReportingRejections([documents])
        XCTAssertEqual(expansion.files.map(\.lastPathComponent), ["entretien.m4a"])
        XCTAssertTrue(expansion.rejected.isEmpty, "\(expansion.rejected)")

        for folder in [workspace.root, workspace.recordingsDirectory] {
            let direct = MediaImporter.expandReportingRejections([folder])
            XCTAssertTrue(direct.files.isEmpty, folder.lastPathComponent)
            XCTAssertEqual(direct.rejected.count, 1, folder.lastPathComponent)
        }
    }

    /// Le panneau d'ouverture laissait choisir tout fichier audio ou vidéo, y compris ceux
    /// que l'import écartait ensuite en silence.
    func testTheOpenPanelOnlyOffersSupportedFormats() {
        let identifiers = Set(MediaFormats.contentTypes.map(\.identifier))
        XCTAssertFalse(identifiers.contains("public.audio"))
        XCTAssertFalse(identifiers.contains("public.movie"))
        for type in MediaFormats.contentTypes {
            let extensions = type.tags[.filenameExtension] ?? []
            XCTAssertTrue(
                extensions.contains { MediaFormats.allExtensions.contains($0.lowercased()) },
                "\(type.identifier) ne correspond à aucune extension prise en charge")
        }
    }

    // MARK: - Original déplacé

    /// Le signet enregistré à l'import n'était jamais relu : un original renommé dans le Finder
    /// devenait introuvable alors que le signet savait où il était.
    func testARenamedOriginalIsFoundAgainThroughItsBookmark() async throws {
        let store = try makeStore()
        let importer = MediaImporter(store: store, workspace: Workspace(root: scratch))
        let original = try makeWave(at: scratch.appendingPathComponent("avant.wav"))
        let result = await importer.import([original])
        let recording = try XCTUnwrap(result.imported.first)
        XCTAssertNotNil(recording.sourceBookmark)

        let renamed = scratch.appendingPathComponent("après.wav")
        try FileManager.default.moveItem(at: original, to: renamed)

        let relocated = try XCTUnwrap(importer.relocateSource(of: try XCTUnwrap(recording.id)))
        XCTAssertEqual(
            URL(fileURLWithPath: relocated.sourcePath).resolvingSymlinksInPath().path,
            renamed.resolvingSymlinksInPath().path)
        let stored = try XCTUnwrap(store.recording(id: try XCTUnwrap(recording.id)))
        XCTAssertEqual(stored.sourcePath, relocated.sourcePath)
    }

    // MARK: - Dossier surveillé

    /// Fichiers signalés par la surveillance, lus depuis le fil du test.
    private final class Signals: @unchecked Sendable {
        private let lock = NSLock()
        private var files: [URL] = []
        private var failures: [FolderWatcher.Failure] = []

        func report(_ urls: [URL]) {
            lock.lock()
            files.append(contentsOf: urls)
            lock.unlock()
        }

        func fail(_ failure: FolderWatcher.Failure) {
            lock.lock()
            failures.append(failure)
            lock.unlock()
        }

        var names: [String] {
            lock.lock()
            defer { lock.unlock() }
            return files.map(\.lastPathComponent)
        }

        var failed: [FolderWatcher.Failure] {
            lock.lock()
            defer { lock.unlock() }
            return failures
        }

        func wait(until condition: () -> Bool, timeout: TimeInterval = 5) {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition(), Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        }
    }

    private func makeWatcher(
        _ folder: URL, signals: Signals, state: URL? = nil, maximumWait: Double = 60
    ) -> FolderWatcher {
        FolderWatcher(
            url: folder, pollInterval: 0.05, requiredStableChecks: 3, maximumWait: maximumWait,
            stateURL: state, latency: 0.05, onFailure: { signals.fail($0) },
            onNewFiles: { signals.report($0) })
    }

    /// Ce qui arrivait pendant que l'application était fermée était compté comme déjà vu au
    /// lancement suivant, et jamais importé.
    func testAFileDroppedWhileTheAppWasClosedIsReportedAtTheNextLaunch() throws {
        let folder = scratch.appendingPathComponent("Dictaphone", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(count: 2048).write(to: folder.appendingPathComponent("ancien.m4a"))
        let state = scratch.appendingPathComponent("watched-folder.json")

        let first = Signals()
        let session = makeWatcher(folder, signals: first, state: state)
        try session.start()
        Thread.sleep(forTimeInterval: 0.3)
        session.stop()
        XCTAssertTrue(first.names.isEmpty, "un fichier déjà là au premier lancement n'est pas neuf")

        // Application fermée : le dictaphone se synchronise.
        try Data(count: 4096).write(to: folder.appendingPathComponent("nouveau.m4a"))

        let second = Signals()
        let relaunched = makeWatcher(folder, signals: second, state: state)
        try relaunched.start()
        defer { relaunched.stop() }
        second.wait(until: { !second.names.isEmpty })
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(second.names, ["nouveau.m4a"])
    }

    func testAFileAlreadyReportedIsNotReportedAgainAtTheNextLaunch() throws {
        let folder = scratch.appendingPathComponent("Dépôt", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let state = scratch.appendingPathComponent("watched-folder.json")

        let first = Signals()
        let session = makeWatcher(folder, signals: first, state: state)
        try session.start()
        try Data(count: 2048).write(to: folder.appendingPathComponent("prise.wav"))
        first.wait(until: { !first.names.isEmpty })
        session.stop()
        XCTAssertEqual(first.names, ["prise.wav"])

        let second = Signals()
        let relaunched = makeWatcher(folder, signals: second, state: state)
        try relaunched.start()
        defer { relaunched.stop() }
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(second.names.isEmpty, "\(second.names)")
    }

    /// Un fichier écrit en direct plus longtemps que l'attente maximale était abandonné, et
    /// jamais repris une fois terminé.
    func testAFileWrittenLongerThanTheMaximumWaitIsStillReported() throws {
        let folder = scratch.appendingPathComponent("Enregistreur", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let signals = Signals()
        let watcher = makeWatcher(folder, signals: signals, maximumWait: 0.3)
        try watcher.start()
        defer { watcher.stop() }

        let target = folder.appendingPathComponent("direct.wav")
        let chunk = Data(count: 16 * 1024)
        try chunk.write(to: target)
        let handle = try FileHandle(forWritingTo: target)
        for _ in 0..<25 {
            handle.seekToEndOfFile()
            handle.write(chunk)
            Thread.sleep(forTimeInterval: 0.04)
        }
        try handle.close()
        XCTAssertTrue(signals.names.isEmpty, "un fichier en cours d'écriture a été signalé")

        signals.wait(until: { !signals.names.isEmpty }, timeout: 8)
        XCTAssertEqual(signals.names, ["direct.wav"])
    }

    /// Les logiciels qui rangent chaque séance dans un sous-dossier n'étaient pas vus.
    func testAFileInASubfolderIsReported() throws {
        let folder = scratch.appendingPathComponent("Zoom", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let signals = Signals()
        let watcher = makeWatcher(folder, signals: signals)
        try watcher.start()
        defer { watcher.stop() }

        let meeting = folder.appendingPathComponent("2026-10-02 Réunion", isDirectory: true)
        try FileManager.default.createDirectory(at: meeting, withIntermediateDirectories: true)
        try Data(count: 4096).write(to: meeting.appendingPathComponent("audio.m4a"))

        signals.wait(until: { !signals.names.isEmpty })
        XCTAssertEqual(signals.names, ["audio.m4a"])
    }

    /// Espace de travail d'essai logé dans `parent`, avec ce qu'un traitement et une capture
    /// y écrivent.
    @discardableResult
    private func makeWorkspace(in parent: URL) throws -> Workspace {
        let workspace = Workspace(root: parent.appendingPathComponent("Transcriber", isDirectory: true))
        try workspace.prepare()
        try Data(count: 1024).write(to: workspace.databaseURL)
        return workspace
    }

    private func writeWhatAProcessingWrites(in workspace: Workspace) throws {
        let media = workspace.directory(forRecording: 1)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        for name in ["audio-16k.wav", "audio-speech.wav", "channel-1.wav"] {
            try Data(count: 4096).write(to: media.appendingPathComponent(name))
        }
        try Data(count: 4096).write(to: workspace.recordingsDirectory.appendingPathComponent("capture.wav"))
    }

    /// La surveillance couvre désormais les sous-dossiers. Logé dans le dossier surveillé
    /// (espace déplacé dans Documents, dossier parent choisi), l'espace de travail voyait
    /// chaque traitement y écrire des WAV que la surveillance importait, puis traitait, et qui
    /// en produisaient d'autres : une boucle sans fin qui remplissait bibliothèque et disque.
    func testWhatTranscriberWritesInItsWorkspaceIsNeverReported() throws {
        let documents = scratch.appendingPathComponent("Documents", isDirectory: true)
        let workspace = try makeWorkspace(in: documents)
        let signals = Signals()
        let watcher = FolderWatcher(
            url: documents, pollInterval: 0.05, requiredStableChecks: 3, maximumWait: 60,
            excluding: [workspace.root], latency: 0.05, onFailure: { signals.fail($0) },
            onNewFiles: { signals.report($0) })
        try watcher.start()
        defer { watcher.stop() }
        Thread.sleep(forTimeInterval: 0.3)

        try writeWhatAProcessingWrites(in: workspace)
        try Data(count: 4096).write(to: documents.appendingPathComponent("entretien.m4a"))

        signals.wait(until: { !signals.names.isEmpty })
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(signals.names, ["entretien.m4a"])
    }

    /// Même protection quand l'application n'a pas dit où est son espace : il se reconnaît à
    /// sa base et à son dossier `Media/`.
    func testAWorkspaceIsRecognisedWithoutBeingNamed() throws {
        let documents = scratch.appendingPathComponent("Documents", isDirectory: true)
        let workspace = try makeWorkspace(in: documents)
        let signals = Signals()
        let watcher = makeWatcher(documents, signals: signals)
        try watcher.start()
        defer { watcher.stop() }
        Thread.sleep(forTimeInterval: 0.3)

        try writeWhatAProcessingWrites(in: workspace)
        try Data(count: 4096).write(to: documents.appendingPathComponent("entretien.m4a"))

        signals.wait(until: { !signals.names.isEmpty })
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(signals.names, ["entretien.m4a"])
    }

    /// Un dossier surveillé pris dans l'espace de travail ne peut rien signaler sans
    /// réimporter ce que Transcriber écrit : la surveillance le refuse, avec la raison.
    func testWatchingAFolderInsideTheWorkspaceIsRefused() throws {
        let workspace = try makeWorkspace(in: scratch)
        for excluded in [[workspace.root], []] {
            let watcher = FolderWatcher(
                url: workspace.exportsDirectory, excluding: excluded, onNewFiles: { _ in })
            XCTAssertThrowsError(try watcher.start()) { error in
                XCTAssertEqual(
                    error as? FolderWatcher.Failure,
                    .insideWorkspace(workspace.exportsDirectory.standardizedFileURL.path))
            }
        }
    }

    /// Chaque événement relisait toute l'arborescence, même la simple écriture dans un
    /// fichier déjà connu : un enregistrement écrit en direct dans un gros dossier provoquait
    /// un parcours complet toutes les demi-secondes, pendant des heures.
    func testWritingIntoAKnownFileDoesNotRescanTheWholeFolder() throws {
        let folder = scratch.appendingPathComponent("Dropbox", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("direct.wav")
        try Data(count: 4096).write(to: target)
        let signals = Signals()
        let watcher = makeWatcher(folder, signals: signals)
        try watcher.start()
        defer { watcher.stop() }
        signals.wait(until: { watcher.fullScanCount == 1 })

        let handle = try FileHandle(forWritingTo: target)
        for _ in 0..<20 {
            handle.seekToEndOfFile()
            handle.write(Data(count: 4096))
            Thread.sleep(forTimeInterval: 0.05)
        }
        try handle.close()
        Thread.sleep(forTimeInterval: 0.5)

        XCTAssertEqual(watcher.fullScanCount, 1, "seul le premier parcours lit tout le dossier")
        XCTAssertTrue(signals.names.isEmpty, "un fichier déjà connu n'est pas nouveau")
    }

    /// Un dossier glissé d'un coup dans le dossier surveillé (une séance copiée depuis un
    /// enregistreur) est parcouru à son arrivée.
    func testAFolderMovedInWithItsFilesIsReported() throws {
        let folder = scratch.appendingPathComponent("Dépôt", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let session = scratch.appendingPathComponent("Séance du mardi", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        try Data(count: 4096).write(to: session.appendingPathComponent("piste-1.wav"))
        try Data(count: 4096).write(to: session.appendingPathComponent("piste-2.wav"))
        let signals = Signals()
        let watcher = makeWatcher(folder, signals: signals)
        try watcher.start()
        defer { watcher.stop() }
        Thread.sleep(forTimeInterval: 0.3)

        try FileManager.default.moveItem(
            at: session, to: folder.appendingPathComponent("Séance du mardi", isDirectory: true))

        signals.wait(until: { signals.names.count >= 2 })
        XCTAssertEqual(signals.names.sorted(), ["piste-1.wav", "piste-2.wav"])
    }

    /// Un fichier supprimé puis déposé de nouveau sous le même nom est un fichier nouveau.
    func testAFileRemovedThenDroppedAgainIsReportedAgain() throws {
        let folder = scratch.appendingPathComponent("Boîte", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let signals = Signals()
        let watcher = makeWatcher(folder, signals: signals)
        try watcher.start()
        defer { watcher.stop() }
        Thread.sleep(forTimeInterval: 0.3)

        let file = folder.appendingPathComponent("note.m4a")
        try Data(count: 4096).write(to: file)
        signals.wait(until: { signals.names.count == 1 })
        try FileManager.default.removeItem(at: file)
        Thread.sleep(forTimeInterval: 0.4)
        try Data(count: 8192).write(to: file)

        signals.wait(until: { signals.names.count == 2 })
        XCTAssertEqual(signals.names, ["note.m4a", "note.m4a"])
    }

    /// « Dossier illisible » couvrait un dossier supprimé comme un accès refusé.
    func testAMissingFolderIsReportedAsMissing() {
        let gone = scratch.appendingPathComponent("supprimé", isDirectory: true)
        let watcher = makeWatcher(gone, signals: Signals())
        XCTAssertThrowsError(try watcher.start()) { error in
            XCTAssertEqual(error as? FolderWatcher.Failure, .folderMissing(gone.standardizedFileURL.path))
        }
    }

    /// Supprimer ou renommer le dossier pendant la session arrêtait la surveillance sans
    /// prévenir : plus rien n'était importé, et rien ne le disait.
    func testRemovingTheWatchedFolderStopsTheWatchAndSaysSo() throws {
        let folder = scratch.appendingPathComponent("Éphémère", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let signals = Signals()
        let watcher = makeWatcher(folder, signals: signals)
        try watcher.start()
        defer { watcher.stop() }

        try FileManager.default.moveItem(
            at: folder, to: scratch.appendingPathComponent("Renommé", isDirectory: true))

        signals.wait(until: { !signals.failed.isEmpty })
        XCTAssertEqual(signals.failed, [.folderMissing(folder.standardizedFileURL.path)])
    }

    // MARK: - Catalogue des modèles

    /// Pose la racine des modèles et l'ancien emplacement dans le dossier d'essai, et les
    /// rétablit à la fin : ces réglages sont partagés par tout le processus.
    private func isolateModelLocations() -> (models: URL, legacy: URL) {
        let models = scratch.appendingPathComponent("Workspace/Models", isDirectory: true)
        let legacy = scratch.appendingPathComponent("FluidAudio/Models", isDirectory: true)
        let previousRoot = ModelCatalog.settings.configuredRoot
        let previousLegacy = ModelCatalog.settings.legacyOverride
        let previousConsent = ModelCatalog.downloadsAllowed
        ModelCatalog.useModelsDirectory(models)
        ModelCatalog.settings.legacyOverride = legacy
        addTeardownBlock {
            ModelCatalog.settings.configuredRoot = previousRoot
            ModelCatalog.settings.legacyOverride = previousLegacy
            ModelCatalog.setDownloadsAllowed(previousConsent)
        }
        return (models, legacy)
    }

    /// Remplit un dossier de modèle avec des fichiers à la bonne taille, sans leur contenu.
    private func fillModel(_ manifest: ModelManifest, in root: URL, skipping skipped: Int = 0)
        throws
    {
        for file in manifest.files.dropLast(skipped) {
            let url = root.appendingPathComponent(manifest.folder).appendingPathComponent(file.path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(file.size))
            try handle.close()
        }
    }

    /// Les modèles venaient de la branche principale de dépôts tiers, sans empreinte : un
    /// changement en amont cassait le premier lancement, et rien ne garantissait le fichier.
    func testEveryModelIsPinnedToARevisionWithAChecksumPerFile() throws {
        let hex = CharacterSet(charactersIn: "0123456789abcdef")
        for descriptor in ModelCatalog.descriptors {
            let manifest = try XCTUnwrap(descriptor.manifest, descriptor.id)
            XCTAssertEqual(manifest.revision.count, 40, descriptor.id)
            XCTAssertTrue(manifest.revision.unicodeScalars.allSatisfy(hex.contains), descriptor.id)
            XCTAssertFalse(manifest.files.isEmpty, descriptor.id)
            for file in manifest.files {
                XCTAssertEqual(file.sha256.count, 64, file.path)
                XCTAssertGreaterThan(file.size, 0, file.path)
                let url = try XCTUnwrap(manifest.url(for: file)).absoluteString
                XCTAssertTrue(url.contains("/resolve/\(manifest.revision)/"), url)
                XCTAssertFalse(url.contains("/resolve/main/"), url)
            }
        }
    }

    /// Les tailles annoncées valaient 2,5 fois le téléchargement réel (1 200 Mo pour la v3).
    func testAnnouncedSizesAreTheRealDownloadSizes() throws {
        let sizes = Dictionary(
            uniqueKeysWithValues: ModelCatalog.descriptors.map { ($0.id, $0.approximateSizeMB) })
        XCTAssertEqual(sizes["parakeet-tdt-0.6b-v3"], 483)
        XCTAssertEqual(sizes["parakeet-tdt-0.6b-v2"], 464)
        XCTAssertEqual(sizes["parakeet-tdt-ctc-110m"], 227)
        XCTAssertEqual(sizes["pyannote-community-1"], 22)
        XCTAssertEqual(sizes["silero-vad"], 1)
        let v3 = try XCTUnwrap(ModelCatalog.descriptor(id: "parakeet-tdt-0.6b-v3"))
        XCTAssertEqual(v3.downloadSizeBytes, 483_257_242)
    }

    /// FluidAudio écrit ses fichiers partiels dans le dossier du modèle : « le dossier pèse
    /// plus de zéro octet » déclarait installé un téléchargement coupé.
    func testAnInterruptedDownloadIsNotReportedAsInstalled() throws {
        let (models, _) = isolateModelLocations()
        let manifest = ModelManifest.parakeetV3
        try fillModel(manifest, in: models, skipping: 1)
        try Data(count: 1024).write(
            to: models.appendingPathComponent(manifest.folder)
                .appendingPathComponent("Encoder.mlmodelc/weights/weight.bin.partial"))

        let state = ModelCatalog.state(of: try XCTUnwrap(ModelCatalog.descriptor(id: "parakeet-tdt-0.6b-v3")))
        XCTAssertFalse(state.isInstalled)
        XCTAssertNil(state.location)
    }

    func testAModelWithEveryFileIsInstalledInTheWorkspace() throws {
        let (models, _) = isolateModelLocations()
        try fillModel(ModelManifest.diarizer, in: models)
        let state = ModelCatalog.state(of: try XCTUnwrap(ModelCatalog.descriptor(id: "pyannote-community-1")))
        XCTAssertTrue(state.isInstalled)
        XCTAssertEqual(state.location, .workspace)
    }

    /// Les modèles s'écrivaient dans le dossier commun de FluidAudio, hors de l'espace de
    /// travail : déplacer l'archive ne les emportait pas, désinstaller les laissait.
    func testModelsGoInTheWorkspace() throws {
        let (models, _) = isolateModelLocations()
        for descriptor in ModelCatalog.descriptors {
            XCTAssertEqual(
                descriptor.directory.deletingLastPathComponent().standardizedFileURL.path,
                models.standardizedFileURL.path, descriptor.id)
        }
        // Le moteur de transcription attend le dossier du modèle, le diariseur la racine.
        XCTAssertEqual(
            ModelCatalog.engineDirectory(forTranscriptionModel: "parakeet-tdt-0.6b-v3").path,
            models.appendingPathComponent("parakeet-tdt-0.6b-v3").path)
        XCTAssertEqual(
            ModelCatalog.diarizationModelsDirectory.standardizedFileURL.path,
            models.standardizedFileURL.path)
        // Même hors catalogue, jamais le dossier commun de FluidAudio.
        XCTAssertEqual(
            ModelCatalog.engineDirectory(forTranscriptionModel: "nimportequoi")
                .deletingLastPathComponent().standardizedFileURL.path,
            models.standardizedFileURL.path)
    }

    /// Un utilisateur qui a déjà téléchargé ses modèles avant la 1.0 les garde : ils restent
    /// utilisés là où ils sont, rien n'est déplacé de soi-même.
    func testAModelLeftInTheFormerFluidAudioFolderIsStillUsed() throws {
        let (_, legacy) = isolateModelLocations()
        try fillModel(ModelManifest.parakeetV3, in: legacy)

        let state = ModelCatalog.state(of: try XCTUnwrap(ModelCatalog.descriptor(id: "parakeet-tdt-0.6b-v3")))
        XCTAssertTrue(state.isInstalled)
        XCTAssertEqual(state.location, .legacy)
        XCTAssertEqual(
            ModelCatalog.engineDirectory(forTranscriptionModel: "parakeet-tdt-0.6b-v3").path,
            legacy.appendingPathComponent("parakeet-tdt-0.6b-v3").path)
        let copies = ModelCatalog.legacyModelCopies()
        XCTAssertEqual(copies.map(\.folderName), ["parakeet-tdt-0.6b-v3"])
        XCTAssertEqual(copies.first?.isComplete, true)
    }

    /// Retirer un modèle supprimait un dossier entier du répertoire commun de FluidAudio,
    /// au risque de casser une autre application qui s'en sert.
    func testRemovingAModelOnlyTouchesTheWorkspaceCopy() throws {
        let (models, legacy) = isolateModelLocations()
        try fillModel(ModelManifest.voiceActivity, in: models)
        try fillModel(ModelManifest.voiceActivity, in: legacy)
        let descriptor = try XCTUnwrap(ModelCatalog.descriptor(id: "silero-vad"))

        try ModelCatalog.remove(descriptor)

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: models.appendingPathComponent("silero-vad").path))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: legacy.appendingPathComponent("silero-vad").path))
    }

    /// Le verrou hors ligne des moteurs suivait l'accord de l'utilisateur : accord donné,
    /// FluidAudio téléchargeait lui-même, depuis la branche principale et sans empreinte.
    func testTheEnginesNeverDownloadThemselves() {
        _ = isolateModelLocations()
        ModelCatalog.setDownloadsAllowed(true)
        XCTAssertTrue(ModelHub.offlineMode)
        XCTAssertTrue(ModelCatalog.downloadsAllowed)
    }

    /// La ligne de commande téléchargeait un modèle manquant sans qu'on le demande. Sans
    /// accord, le manque se dit, nommé, avec son remède.
    func testAMissingModelIsNotDownloadedWithoutConsent() async throws {
        _ = isolateModelLocations()
        ModelCatalog.setDownloadsAllowed(false)
        let v3 = try XCTUnwrap(ModelCatalog.descriptor(id: "parakeet-tdt-0.6b-v3"))
        do {
            try await ModelCatalog.ensureInstalled([v3])
            XCTFail("un modèle a été téléchargé sans accord")
        } catch {
            guard case TranscriberError.modelNotInstalled(_, let id) = error else {
                return XCTFail("raison inattendue : \(error)")
            }
            XCTAssertEqual(id, "parakeet-tdt-0.6b-v3")
        }
    }

    // MARK: - Moteurs sans leur modèle

    /// Le verrou hors ligne de FluidAudio étant permanent, un modèle absent faisait échouer le
    /// moteur sur « Model unavailable: … FluidAudio offline mode: required models missing … »,
    /// en anglais et sans remède. Sans accord, l'échec nomme le modèle et dit où l'obtenir.
    func testATranscriptionEngineWithoutItsModelNamesItAndTheRemedy() async throws {
        let (models, _) = isolateModelLocations()
        ModelCatalog.setDownloadsAllowed(false)
        // Garde-fou : sans le verrou, FluidAudio irait chercher le modèle sur le réseau.
        guard ModelHub.offlineMode else { return XCTFail("verrou hors ligne levé") }

        let engine = ParakeetEngine(modelId: "parakeet-tdt-0.6b-v3")
        do {
            try await engine.prepare()
            XCTFail("un moteur sans modèle s'est préparé")
        } catch {
            guard case TranscriberError.modelNotInstalled(let name, let id) = error else {
                return XCTFail("raison inattendue : \(error)")
            }
            XCTAssertEqual(id, "parakeet-tdt-0.6b-v3")
            XCTAssertEqual(name, "Parakeet TDT 0.6B v3")
            XCTAssertFalse(error.localizedDescription.contains("FluidAudio"), error.localizedDescription)
        }
        // La ligne de commande laissait un dossier de modèle vide après un téléchargement
        // échoué : un échec sans accord n'écrit rien.
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: models.path),
            "\((try? FileManager.default.contentsOfDirectory(atPath: models.path)) ?? [])")
    }

    func testTheDiarizerWithoutItsModelNamesItAndTheRemedy() async throws {
        _ = isolateModelLocations()
        ModelCatalog.setDownloadsAllowed(false)
        guard ModelHub.offlineMode else { return XCTFail("verrou hors ligne levé") }

        do {
            try await FluidDiarizationEngine().prepare()
            XCTFail("un diariseur sans modèle s'est préparé")
        } catch {
            guard case TranscriberError.modelNotInstalled(_, let id) = error else {
                return XCTFail("raison inattendue : \(error)")
            }
            XCTAssertEqual(id, "pyannote-community-1")
        }
    }

    /// Un moteur pointé sur un dossier imposé (essais, outils) n'installe rien, mais le refus
    /// de FluidAudio y est traduit de la même façon.
    func testAnEngineGivenAnEmptyFolderSaysTheModelIsNotInstalled() async throws {
        _ = isolateModelLocations()
        guard ModelHub.offlineMode else { return XCTFail("verrou hors ligne levé") }
        let empty = scratch.appendingPathComponent("Vide/parakeet-tdt-0.6b-v3", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)

        do {
            try await ParakeetEngine(modelId: "parakeet-tdt-0.6b-v3", modelsDirectory: empty).prepare()
            XCTFail("un moteur sans modèle s'est préparé")
        } catch {
            guard case TranscriberError.modelNotInstalled(_, let id) = error else {
                return XCTFail("raison inattendue : \(error)")
            }
            XCTAssertEqual(id, "parakeet-tdt-0.6b-v3")
        }
    }

    /// Le gestionnaire de FluidAudio efface le dossier du diariseur quand son chargement
    /// échoue, pour le retélécharger. Le verrou hors ligne interdisant ce téléchargement, il ne
    /// restait que la perte du modèle, jusque dans l'ancien dossier commun de FluidAudio que
    /// d'autres applications utilisent.
    func testAFailedDiarizerLoadNeverDeletesTheModelFolder() async throws {
        _ = isolateModelLocations()
        guard ModelHub.offlineMode else { return XCTFail("verrou hors ligne levé") }
        let shared = scratch.appendingPathComponent("FluidAudio-partagé", isDirectory: true)
        // Fichiers à la bonne taille mais vides : CoreML refuse de les charger.
        try fillModel(ModelManifest.diarizer, in: shared)

        do {
            try await FluidDiarizationEngine(modelsDirectory: shared).prepare()
            XCTFail("un modèle illisible s'est chargé")
        } catch {}

        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: shared.appendingPathComponent("speaker-diarization").path),
            "le dossier du modèle a été effacé")
    }

    /// Le silence de « Ignorer les silences » : sans le détecteur installé, l'option ne
    /// faisait plus rien. Sans accord, le manque se dit ; avec, le détecteur s'installe comme
    /// les autres modèles (révision figée, vérifiée).
    func testTheSpeechDetectorWithoutItsModelNamesIt() async throws {
        _ = isolateModelLocations()
        ModelCatalog.setDownloadsAllowed(false)
        do {
            _ = try await ModelCatalog.makeVoiceActivityManager()
            XCTFail("un détecteur sans modèle s'est construit")
        } catch {
            guard case TranscriberError.modelNotInstalled(_, let id) = error else {
                return XCTFail("raison inattendue : \(error)")
            }
            XCTAssertEqual(id, "silero-vad")
        }
    }

    /// Une comparaison avec un identifiant inconnu retombait en silence sur la v3, et un
    /// modèle manquant n'échouait qu'après la transcription complète par le premier.
    func testAComparisonChecksBothModelsBeforeAnyWork() async throws {
        _ = isolateModelLocations()
        ModelCatalog.setDownloadsAllowed(false)
        let store = try makeStore()
        let audio = try makeWave(at: scratch.appendingPathComponent("audio-16k.wav"))
        let recording = try store.insert(
            Recording(
                sourcePath: audio.path, title: "Essai", status: .done, stage: .completed,
                normalizedAudioPath: audio.path))

        do {
            _ = try await ModelComparison(store: store).compare(
                recordingId: try XCTUnwrap(recording.id),
                modelIds: ("parakeet-tdt-0.6b-v3", "nimportequoi"))
            XCTFail("une comparaison avec un modèle inconnu a eu lieu")
        } catch {
            guard case TranscriberError.unknownModel(let id) = error else {
                return XCTFail("raison inattendue : \(error)")
            }
            XCTAssertEqual(id, "nimportequoi")
        }
    }

    /// Sans hôte qui le donne, l'accord pour les téléchargements automatiques est refusé :
    /// l'application le pose depuis son réglage au lancement, la ligne de commande seulement
    /// sur demande. Un hôte qui oublierait de le poser ne télécharge rien.
    func testAutomaticDownloadsAreRefusedUntilAHostAllowsThem() {
        XCTAssertFalse(ModelCatalog.Settings().downloadsAllowed)
    }

    // MARK: - Langues annoncées

    /// Le modèle léger ne transcrit que l'anglais, et rien ne le disait : un francophone
    /// obtenait un texte anglais sans rapport avec l'audio.
    func testTheLightweightModelSaysItIsEnglishOnly() throws {
        let light = try XCTUnwrap(ModelCatalog.descriptor(id: "parakeet-tdt-ctc-110m"))
        XCTAssertEqual(light.languages?.supportedCodes, ["en"])
        XCTAssertTrue(light.languages?.isSingleLanguage ?? false)
        XCTAssertNotEqual(light.name, "Parakeet TDT-CTC 110M", "le nom affiché doit le dire")
        XCTAssertEqual(ModelCatalog.advice(forModel: "parakeet-tdt-ctc-110m", language: "fr"), .unsupported)
        XCTAssertEqual(
            ModelCatalog.advice(forModel: "parakeet-tdt-ctc-110m", language: "en"), .supported(.good))
        XCTAssertEqual(ModelCatalog.advice(forModel: "parakeet-tdt-0.6b-v2", language: "de"), .unsupported)
        XCTAssertEqual(ModelCatalog.advice(forModel: "parakeet-tdt-0.6b-v3", language: nil), .automatic)
    }

    /// « 25 langues européennes » sans réserve, alors que le grec perd tous ses sigmas
    /// finaux et que huit langues dépassent 19 % de mots erronés.
    func testTheMultilingualModelStatesItsQualityPerLanguage() throws {
        let coverage = try XCTUnwrap(ModelCatalog.descriptor(id: "parakeet-tdt-0.6b-v3")?.languages)
        XCTAssertEqual(coverage.supportedCodes.count, 25)
        XCTAssertEqual(Set(coverage.supportedCodes), Set(LanguageDetector.supportedCodes))
        XCTAssertEqual(coverage.quality(for: "fr"), .good)
        XCTAssertEqual(coverage.quality(for: "ro"), .fair)
        for code in ["hu", "da", "sv", "lt", "sl", "mt", "lv", "el"] {
            XCTAssertEqual(coverage.quality(for: code), .limited, code)
        }
        XCTAssertNotNil(coverage.caveat(for: "el"))
        XCTAssertNil(coverage.caveat(for: "fr"))
        XCTAssertFalse(coverage.summary.isEmpty)
    }

    /// Une faute de frappe dans `--model` retombait en silence sur la v3 et enregistrait un
    /// modèle inexistant.
    func testAnUnknownModelIdentifierIsRefused() {
        XCTAssertThrowsError(try ModelCatalog.transcriptionDescriptor(id: "nimportequoi")) { error in
            guard case TranscriberError.unknownModel(let id) = error else {
                return XCTFail("raison inattendue : \(error)")
            }
            XCTAssertEqual(id, "nimportequoi")
            XCTAssertTrue(error.localizedDescription.contains("parakeet-tdt-0.6b-v3"))
        }
        XCTAssertThrowsError(try ModelCatalog.transcriptionDescriptor(id: "silero-vad"))
        XCTAssertNoThrow(try ModelCatalog.transcriptionDescriptor(id: "parakeet-tdt-ctc-110m"))
    }

    /// Le premier fichier déclenchait en silence un demi-gigaoctet de téléchargement : la
    /// liste des modèles requis permet de les proposer d'abord, avec leur taille.
    func testListsTheModelsAFirstTranscriptionNeeds() {
        XCTAssertEqual(
            ModelCatalog.requiredModels(transcriptionModelId: "parakeet-tdt-0.6b-v3").map(\.id),
            ["parakeet-tdt-0.6b-v3", "pyannote-community-1"])
        XCTAssertEqual(
            ModelCatalog.requiredModels(transcriptionModelId: "parakeet-tdt-ctc-110m", skipsSilences: true)
                .map(\.id),
            ["parakeet-tdt-ctc-110m", "pyannote-community-1", "silero-vad"])
        XCTAssertEqual(
            ModelCatalog.requiredModels(transcriptionModelId: "réglage-périmé").first?.id,
            ModelCatalog.defaultTranscriptionModelId)
    }

    // MARK: - Installation des modèles

    /// Manifeste d'essai : deux petits fichiers dont on connaît le contenu.
    private func makeFakeModel() -> (ModelManifest, [String: Data]) {
        let contents: [String: Data] = [
            "Model.mlmodelc/coremldata.bin": Data((0..<4096).map { UInt8($0 % 251) }),
            "vocab.json": Data("{\"0\": \"▁bonjour\"}".utf8),
        ]
        let files = contents.keys.sorted().map { path in
            ModelManifest.File(
                path: path, size: Int64(contents[path]!.count),
                sha256: SHA256.hash(data: contents[path]!).map { String(format: "%02x", $0) }
                    .joined())
        }
        return (
            ModelManifest(
                repository: "Essai/modele-coreml",
                revision: "0123456789abcdef0123456789abcdef01234567", folder: "modele-essai",
                files: files),
            contents
        )
    }

    /// Transport d'essai qui sert le contenu attendu, ou un contenu altéré.
    private final class FakeModelServer: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [(url: URL, offset: Int64)] = []
        let contents: [String: Data]
        var corrupt: Bool = false
        /// Coupe la connexion après ce nombre d'octets, une fois.
        var cutAfter: Int?
        /// Attente avant de servir chaque fichier, pour que deux installations se chevauchent.
        var delay: TimeInterval = 0

        init(contents: [String: Data]) {
            self.contents = contents
        }

        /// Nombre de fois où un fichier a été demandé.
        func requestCount(endingWith path: String) -> Int {
            requests.filter { $0.url.absoluteString.hasSuffix(path) }.count
        }

        var requests: [(url: URL, offset: Int64)] {
            lock.lock()
            defer { lock.unlock() }
            return log
        }

        /// Note la requête et rend la coupure à simuler, une seule fois.
        private func record(_ url: URL, offset: Int64) -> Int? {
            lock.lock()
            defer { lock.unlock() }
            log.append((url, offset))
            let cut = cutAfter
            cutAfter = nil
            return cut
        }

        var transport: ModelInstaller.Transport {
            ModelInstaller.Transport { url, destination, offset, onBytes in
                let cut = self.record(url, offset: offset)
                if self.delay > 0 {
                    try await Task.sleep(nanoseconds: UInt64(self.delay * 1_000_000_000))
                }
                let key = self.contents.keys.first { url.absoluteString.hasSuffix($0) } ?? ""
                var data = self.contents[key] ?? Data()
                if self.corrupt { data = Data(data.reversed()) }
                let remainder = data.dropFirst(Int(offset))
                if !FileManager.default.fileExists(atPath: destination.path) {
                    FileManager.default.createFile(atPath: destination.path, contents: nil)
                }
                let handle = try FileHandle(forWritingTo: destination)
                defer { try? handle.close() }
                try handle.seekToEnd()
                if let cut, cut < remainder.count {
                    try handle.write(contentsOf: remainder.prefix(cut))
                    onBytes(offset + Int64(cut))
                    throw URLError(.networkConnectionLost)
                }
                try handle.write(contentsOf: remainder)
                onBytes(offset + Int64(remainder.count))
            }
        }
    }

    func testEachFileComesFromThePinnedRevisionAndIsVerified() async throws {
        let (manifest, contents) = makeFakeModel()
        let server = FakeModelServer(contents: contents)
        let root = scratch.appendingPathComponent("Models", isDirectory: true)
        let progress = ProgressLog()

        try await ModelInstaller(transport: server.transport)
            .install(manifest, into: root, progress: { progress.append($0) })

        for (path, data) in contents {
            XCTAssertEqual(
                try Data(contentsOf: root.appendingPathComponent("modele-essai/\(path)")), data)
        }
        XCTAssertTrue(server.requests.allSatisfy {
            $0.url.absoluteString.contains("/Essai/modele-coreml/resolve/\(manifest.revision)/")
        })
        XCTAssertTrue(ModelCatalog.isComplete(root.appendingPathComponent("modele-essai"), manifest: manifest))
        XCTAssertEqual(progress.last?.completedBytes, manifest.totalBytes)
        XCTAssertEqual(progress.last?.fraction, 1)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: root.appendingPathComponent(".downloads").path),
            "le dossier d'attente disparaît une fois le modèle posé")
    }

    func testAFileThatDoesNotMatchItsChecksumInstallsNothing() async throws {
        let (manifest, contents) = makeFakeModel()
        let server = FakeModelServer(contents: contents)
        server.corrupt = true
        let root = scratch.appendingPathComponent("Models", isDirectory: true)

        do {
            try await ModelInstaller(transport: server.transport).install(manifest, into: root, progress: nil)
            XCTFail("un fichier altéré a été accepté")
        } catch {
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: root.appendingPathComponent("modele-essai").path))
        }
    }

    /// Une coupure reprend où elle s'était arrêtée, au lieu de repartir de zéro.
    func testAnInterruptedDownloadResumesWhereItStopped() async throws {
        let (manifest, contents) = makeFakeModel()
        let server = FakeModelServer(contents: contents)
        server.cutAfter = 1000
        let root = scratch.appendingPathComponent("Models", isDirectory: true)
        var installer = ModelInstaller(transport: server.transport)
        installer.attempts = 1

        do {
            try await installer.install(manifest, into: root, progress: nil)
            XCTFail("la coupure aurait dû interrompre l'installation")
        } catch {}
        XCTAssertFalse(ModelCatalog.isComplete(root.appendingPathComponent("modele-essai"), manifest: manifest))

        try await installer.install(manifest, into: root, progress: nil)
        let resumed = server.requests.last { $0.url.absoluteString.hasSuffix("coremldata.bin") }
        XCTAssertEqual(resumed?.offset, 1000, "la reprise doit partir des octets déjà reçus")
        XCTAssertTrue(ModelCatalog.isComplete(root.appendingPathComponent("modele-essai"), manifest: manifest))
    }

    /// Descripteur du modèle d'essai, rangé sous `root`.
    private func fakeDescriptor(_ manifest: ModelManifest, in root: URL) -> ModelDescriptor {
        ModelDescriptor(
            id: "modele-essai", name: "Modèle d'essai", role: .transcription, details: "",
            directory: root.appendingPathComponent(manifest.folder, isDirectory: true),
            downloadSizeBytes: manifest.totalBytes, languages: nil, manifest: manifest)
    }

    /// Le bouton Télécharger n'a jamais dépendu de l'accord donné aux téléchargements
    /// automatiques : le geste est l'accord. L'ancien essai éprouvait une fonction que plus
    /// rien n'appelait ; celui-ci installe vraiment, accord refusé.
    func testAnExplicitInstallDoesNotDependOnTheConsentForAutomaticDownloads() async throws {
        _ = isolateModelLocations()
        ModelCatalog.setDownloadsAllowed(false)
        let (manifest, contents) = makeFakeModel()
        let server = FakeModelServer(contents: contents)
        let root = scratch.appendingPathComponent("Models", isDirectory: true)

        try await ModelCatalog.install(
            fakeDescriptor(manifest, in: root), into: root,
            installer: ModelInstaller(transport: server.transport), progress: nil)

        XCTAssertTrue(ModelCatalog.isComplete(root.appendingPathComponent("modele-essai"), manifest: manifest))
        XCTAssertFalse(ModelCatalog.downloadsAllowed, "l'accord reste tel que l'utilisateur l'a laissé")
    }

    /// Deux installations du même modèle (bouton Télécharger et traitement, par exemple)
    /// écrivaient le même fichier partiel : l'une effaçait le travail de l'autre. La seconde se
    /// joint désormais à la première, et chaque fichier n'est demandé qu'une fois.
    func testTwoInstallsOfTheSameModelShareOneDownload() async throws {
        let (manifest, contents) = makeFakeModel()
        let server = FakeModelServer(contents: contents)
        server.delay = 0.2
        let root = scratch.appendingPathComponent("Models", isDirectory: true)
        let descriptor = fakeDescriptor(manifest, in: root)
        let installer = ModelInstaller(transport: server.transport)
        let firstProgress = ProgressLog()
        let secondProgress = ProgressLog()

        async let first: Void = ModelCatalog.install(
            descriptor, into: root, installer: installer, progress: { firstProgress.append($0) })
        async let second: Void = ModelCatalog.install(
            descriptor, into: root, installer: installer, progress: { secondProgress.append($0) })
        _ = try await (first, second)

        XCTAssertTrue(ModelCatalog.isComplete(root.appendingPathComponent("modele-essai"), manifest: manifest))
        for path in contents.keys {
            XCTAssertEqual(server.requestCount(endingWith: path), 1, path)
        }
        // Celle qui attend reçoit l'avancement de celle qui télécharge.
        XCTAssertEqual(firstProgress.last?.completedBytes, manifest.totalBytes)
        XCTAssertEqual(secondProgress.last?.completedBytes, manifest.totalBytes)
    }

    /// Renoncer à attendre n'arrête pas l'installation pour qui l'attend encore : le
    /// traitement en attente aurait sinon échoué sur une annulation qu'il n'avait pas demandée.
    func testGivingUpOnAnInstallDoesNotStopItForTheOthers() async throws {
        let (manifest, contents) = makeFakeModel()
        let server = FakeModelServer(contents: contents)
        server.delay = 0.3
        let root = scratch.appendingPathComponent("Models", isDirectory: true)
        let descriptor = fakeDescriptor(manifest, in: root)
        let installer = ModelInstaller(transport: server.transport)

        let first = Task {
            try await ModelCatalog.install(descriptor, into: root, installer: installer, progress: nil)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        let second = Task {
            try await ModelCatalog.install(descriptor, into: root, installer: installer, progress: nil)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        first.cancel()

        do {
            try await first.value
            XCTFail("celui qui renonce doit cesser d'attendre")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        try await second.value
        XCTAssertTrue(ModelCatalog.isComplete(root.appendingPathComponent("modele-essai"), manifest: manifest))
        for path in contents.keys {
            XCTAssertEqual(server.requestCount(endingWith: path), 1, path)
        }
    }

    /// Un traitement qui trouve son modèle en cours de téléchargement (bouton Télécharger)
    /// l'attend, même sans accord pour les téléchargements automatiques : le téléchargement a
    /// déjà le sien. Il échouait sur « modèle non installé », ou en lançait un second.
    func testAProcessingWaitsForADownloadAlreadyUnderWay() async throws {
        let (models, _) = isolateModelLocations()
        ModelCatalog.setDownloadsAllowed(false)
        let (manifest, contents) = makeFakeModel()
        let server = FakeModelServer(contents: contents)
        server.delay = 0.3
        let descriptor = fakeDescriptor(manifest, in: models)
        let installer = ModelInstaller(transport: server.transport)

        let explicit = Task {
            try await ModelCatalog.install(descriptor, into: models, installer: installer, progress: nil)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(ModelCatalog.isInstalling(descriptor))

        try await ModelCatalog.ensureInstalled([descriptor])

        XCTAssertTrue(ModelCatalog.state(of: descriptor).isInstalled)
        try await explicit.value
        XCTAssertFalse(ModelCatalog.isInstalling(descriptor))
        for path in contents.keys {
            XCTAssertEqual(server.requestCount(endingWith: path), 1, path)
        }
    }

    /// Un traitement sans accord qui attend un téléchargement ne doit pas le prolonger : quand
    /// l'utilisateur l'annule dans les réglages, le transfert s'arrête, au lieu de continuer
    /// en arrière-plan pour le compte d'un traitement qui n'avait pas le droit de le lancer.
    /// Le traitement échoue alors sur « modèle non installé », avec le remède.
    func testCancellingADownloadStopsItEvenWhileAProcessingWaitsForIt() async throws {
        let (models, _) = isolateModelLocations()
        ModelCatalog.setDownloadsAllowed(false)
        let (manifest, contents) = makeFakeModel()
        let server = FakeModelServer(contents: contents)
        server.delay = 0.3
        let descriptor = fakeDescriptor(manifest, in: models)
        let installer = ModelInstaller(transport: server.transport)

        let explicit = Task {
            try await ModelCatalog.install(descriptor, into: models, installer: installer, progress: nil)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        let waiting = Task { try await ModelCatalog.ensureInstalled([descriptor]) }
        try await Task.sleep(nanoseconds: 100_000_000)
        explicit.cancel()

        do {
            try await explicit.value
            XCTFail("le téléchargement annulé a continué")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        do {
            try await waiting.value
            XCTFail("le traitement a obtenu un modèle dont le téléchargement était annulé")
        } catch {
            guard case TranscriberError.modelNotInstalled(_, let id) = error else {
                return XCTFail("raison inattendue : \(error)")
            }
            XCTAssertEqual(id, descriptor.id)
        }
        XCTAssertFalse(ModelCatalog.isInstalling(descriptor))
        XCTAssertFalse(ModelCatalog.isComplete(models.appendingPathComponent(manifest.folder), manifest: manifest))
        // Le transfert s'est arrêté au premier fichier : aucun autre n'a été demandé.
        XCTAssertEqual(server.requests.count, 1, "\(server.requests.map(\.url.lastPathComponent))")
    }

    private final class ProgressLog: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [ModelInstallProgress] = []

        func append(_ entry: ModelInstallProgress) {
            lock.lock()
            entries.append(entry)
            lock.unlock()
        }

        var last: ModelInstallProgress? {
            lock.lock()
            defer { lock.unlock() }
            return entries.last
        }
    }

    /// Reprendre une copie de l'ancien dossier vérifie chaque fichier contre la révision
    /// figée avant de la poser dans l'espace de travail.
    func testAdoptingAFormerCopyVerifiesItBeforeTakingIt() async throws {
        let (manifest, contents) = makeFakeModel()
        let legacy = scratch.appendingPathComponent("FluidAudio/Models/modele-essai", isDirectory: true)
        for (path, data) in contents {
            let url = legacy.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let descriptor = ModelDescriptor(
            id: "modele-essai", name: "Modèle d'essai", role: .transcription, details: "",
            directory: scratch.appendingPathComponent("Models/modele-essai"),
            downloadSizeBytes: manifest.totalBytes, languages: nil, manifest: manifest)
        let copy = LegacyModelCopy(
            folderName: "modele-essai", url: legacy, sizeOnDiskBytes: 0, descriptor: descriptor,
            isComplete: true)
        let root = scratch.appendingPathComponent("Models", isDirectory: true)

        try await ModelCatalog.adopt(copy, into: root, removingOriginal: true, progress: nil)

        XCTAssertTrue(ModelCatalog.isComplete(root.appendingPathComponent("modele-essai"), manifest: manifest))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
    }

    func testAFormerCopyOfAnotherRevisionIsRefused() async throws {
        let (manifest, contents) = makeFakeModel()
        let legacy = scratch.appendingPathComponent("FluidAudio/Models/modele-essai", isDirectory: true)
        for (path, data) in contents {
            let url = legacy.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(data.reversed()).write(to: url)
        }
        let descriptor = ModelDescriptor(
            id: "modele-essai", name: "Modèle d'essai", role: .transcription, details: "",
            directory: scratch.appendingPathComponent("Models/modele-essai"),
            downloadSizeBytes: manifest.totalBytes, languages: nil, manifest: manifest)
        let copy = LegacyModelCopy(
            folderName: "modele-essai", url: legacy, sizeOnDiskBytes: 0, descriptor: descriptor,
            isComplete: true)
        let root = scratch.appendingPathComponent("Models", isDirectory: true)

        do {
            try await ModelCatalog.adopt(copy, into: root, removingOriginal: true, progress: nil)
            XCTFail("une copie différente a été adoptée")
        } catch {
            XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.path), "l'original reste")
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: root.appendingPathComponent("modele-essai").path))
        }
    }

    // MARK: - Déplacement de l'espace de travail

    /// Espace de travail d'essai avec une base, une capture et son audio normalisé.
    private func makeWorkspaceWithCapture() throws -> (Workspace, Int64) {
        let workspace = Workspace(root: scratch.appendingPathComponent("Ancien", isDirectory: true))
        try workspace.prepare()
        let store = LibraryStore(database: try AppDatabase.open(at: workspace.databaseURL))
        let capture = try makeWave(at: workspace.recordingsDirectory.appendingPathComponent("capture.wav"))
        let media = workspace.directory(forRecording: 1)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        let normalized = try makeWave(at: media.appendingPathComponent("audio-16k.wav"))
        let inserted = try store.insert(
            Recording(
                sourcePath: capture.path, title: "Capture", status: .done, stage: .completed,
                normalizedAudioPath: normalized.path))
        return (workspace, try XCTUnwrap(inserted.id))
    }

    /// Après un déplacement, une capture pointait vers l'ancien `Recordings/` : sa source
    /// devenait introuvable, et la supprimer laissait son audio sur le disque.
    func testMovingTheWorkspaceRepointsCapturedRecordings() throws {
        let (workspace, id) = try makeWorkspaceWithCapture()
        let target = scratch.appendingPathComponent("Nouveau", isDirectory: true)

        let moved = try workspace.move(to: target, trashingPrevious: false)

        let store = LibraryStore(database: try AppDatabase.open(at: moved.databaseURL))
        let recording = try XCTUnwrap(store.recording(id: id))
        XCTAssertEqual(
            recording.sourcePath,
            moved.recordingsDirectory.appendingPathComponent("capture.wav").path)
        XCTAssertTrue(recording.normalizedAudioPath?.hasPrefix(moved.root.path) ?? false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: recording.sourcePath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.root.path))

        // Ce que l'aide promet : supprimer l'enregistrement efface son audio.
        try store.deleteRecording(id: id, workspace: moved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recording.sourcePath))
    }

    /// Pendant une capture, le fichier ouvert était copié incomplet puis l'original effacé :
    /// l'entretien s'écrivait dans un fichier délié.
    func testMovingIsRefusedDuringARecording() throws {
        let (workspace, _) = try makeWorkspaceWithCapture()
        RecordingRecovery.beginSession(
            RecordingRecovery.Marker(
                audioPath: workspace.recordingsDirectory.appendingPathComponent("en-cours.wav").path,
                startedAt: Date(), processIdentifier: getpid(), isChannelSeparated: false,
                hasMicrophone: true, hasSystemAudio: false))
        let target = scratch.appendingPathComponent("Nouveau", isDirectory: true)

        XCTAssertThrowsError(try workspace.move(to: target, trashingPrevious: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspace.databaseURL.path))
    }

    /// Pendant un traitement, le résultat partait dans l'ancienne base, effacée ensuite.
    func testMovingIsRefusedDuringProcessing() throws {
        let (workspace, id) = try makeWorkspaceWithCapture()
        let store = LibraryStore(database: try AppDatabase.open(at: workspace.databaseURL))
        try store.updateProcessingState(recordingId: id, status: .processing)
        let target = scratch.appendingPathComponent("Nouveau", isDirectory: true)

        XCTAssertThrowsError(try workspace.move(to: target, trashingPrevious: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    /// Choisir un dossier situé dans l'espace actuel produisait une copie imbriquée sans fin,
    /// puis un échec qui laissait la bibliothèque encombrée.
    func testMovingIntoTheWorkspaceItselfIsRefused() throws {
        let (workspace, _) = try makeWorkspaceWithCapture()
        let inside = workspace.exportsDirectory.appendingPathComponent("Ici", isDirectory: true)

        XCTAssertThrowsError(try workspace.move(to: inside, trashingPrevious: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: inside.path))
    }

    /// Un échec à mi-copie laissait `library.sqlite` à destination, et le nouvel essai était
    /// refusé : « une bibliothèque existe déjà à cet emplacement ».
    func testAFailedMoveLeavesNothingBehindAndCanBeRetried() throws {
        let (workspace, _) = try makeWorkspaceWithCapture()
        let locked = workspace.exportsDirectory.appendingPathComponent("verrouillé", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: locked.appendingPathComponent("note.txt"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: locked.path)
        }
        let target = scratch.appendingPathComponent("Nouveau", isDirectory: true)

        XCTAssertThrowsError(try workspace.move(to: target, trashingPrevious: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspace.databaseURL.path))

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        XCTAssertNoThrow(try workspace.move(to: target, trashingPrevious: false))
    }

    /// Le marqueur d'une capture abandonnée désignait l'ancien chemin : la reprise ne trouvait
    /// plus l'audio et effaçait le marqueur.
    func testAnAbandonedCaptureCanStillBeRecoveredAfterAMove() throws {
        let (workspace, _) = try makeWorkspaceWithCapture()
        let audio = try makeWave(
            at: workspace.recordingsDirectory.appendingPathComponent("abandonnée.wav"), seconds: 2)
        RecordingRecovery.beginSession(
            RecordingRecovery.Marker(
                audioPath: audio.path, startedAt: Date(), processIdentifier: 999_999,
                isChannelSeparated: false, hasMicrophone: true, hasSystemAudio: false))
        let target = scratch.appendingPathComponent("Nouveau", isDirectory: true)

        let moved = try workspace.move(to: target, trashingPrevious: false)

        let pending = RecordingRecovery.pendingRecoveries(in: moved)
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(
            pending.first?.audioURL.path,
            moved.recordingsDirectory.appendingPathComponent("abandonnée.wav").path)
    }

    /// La jauge ne comptait ni le journal de la base, ni les modèles, ni les exports, ni les
    /// outils.
    func testUsageCountsEverythingTheWorkspaceHolds() throws {
        let workspace = Workspace(root: scratch.appendingPathComponent("Jauge", isDirectory: true))
        try workspace.prepare()
        try Data(count: 1000).write(to: workspace.databaseURL)
        try Data(count: 300).write(to: URL(fileURLWithPath: workspace.databaseURL.path + "-wal"))
        try Data(count: 5000).write(to: workspace.modelsDirectory.appendingPathComponent("poids.bin"))
        try Data(count: 200).write(to: workspace.exportsDirectory.appendingPathComponent("a.txt"))
        try Data(count: 400).write(to: workspace.toolsDirectory.appendingPathComponent("yt-dlp"))

        let usage = workspace.usage()
        XCTAssertEqual(usage.databaseBytes, 1300)
        XCTAssertEqual(usage.modelsBytes, 5000)
        XCTAssertEqual(usage.otherBytes, 600)
        XCTAssertEqual(usage.totalBytes, 6900)
    }

    // MARK: - Ressources du cœur hors du dossier de compilation

    /// Fausse application qui embarque la commande, son bundle de ressources et FFmpeg.
    private func makeFakeApplication() throws -> URL {
        let application = scratch.appendingPathComponent("Transcriber.app", isDirectory: true)
        let macOS = application.appendingPathComponent("Contents/MacOS", isDirectory: true)
        let resources = application.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(
            at: resources.appendingPathComponent(CoreResources.resourceBundleName),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: resources.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        // L'exécutable de l'interface et la commande embarquée cohabitent, comme dans le vrai
        // bundle : sur un volume insensible à la casse, « transcriber » y désignerait le premier.
        for executable in [
            macOS.appendingPathComponent("Transcriber"),
            macOS.appendingPathComponent(CoreResources.commandLineExecutableName),
            resources.appendingPathComponent("bin/ffmpeg"),
        ] {
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: executable.path)
        }
        return application
    }

    /// La commande plantait dès qu'elle quittait son dossier de compilation : « unable to find
    /// bundle named TranscriberCore_TranscriberCore ».
    func testTheCommandFindsItsResourcesInsideTheApplication() throws {
        let application = try makeFakeApplication()
        let embedded = application.appendingPathComponent(
            "Contents/MacOS/\(CoreResources.commandLineExecutableName)")
        XCTAssertEqual(
            CoreResources.resourceBundleURL(forExecutable: embedded)?.standardizedFileURL.path,
            application.appendingPathComponent(
                "Contents/Resources/\(CoreResources.resourceBundleName)"
            ).standardizedFileURL.path)

        // La commande installée par un lien symbolique vers le binaire embarqué.
        let bin = scratch.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let link = bin.appendingPathComponent("transcriber")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: embedded)
        XCTAssertNotNil(CoreResources.resourceBundleURL(forExecutable: link.resolvingSymlinksInPath()))
    }

    /// Dans une application, l'accesseur de SwiftPM ne regarde jamais à côté de l'exécutable :
    /// un bundle posé dans `Contents/MacOS` ne sauve pas la commande, et le compter comme
    /// trouvé ferait passer la main à un binaire qui planterait à son tour.
    func testABundleBesideAnEmbeddedCommandIsNotWhereTheAccessorLooks() throws {
        let application = scratch.appendingPathComponent("Incomplet.app", isDirectory: true)
        let macOS = application.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(
            at: macOS.appendingPathComponent(CoreResources.resourceBundleName),
            withIntermediateDirectories: true)
        let embedded = macOS.appendingPathComponent("transcriber")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: embedded)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: embedded.path)

        XCTAssertNil(CoreResources.resourceBundleURL(forExecutable: embedded))
        let lone = scratch.appendingPathComponent("ailleurs/transcriber")
        XCTAssertNil(
            CoreResources.relaunchTarget(forExecutable: lone, installedApplication: { application }),
            "passer la main à ce binaire ne ferait que déplacer le plantage")
    }

    /// Une copie posée seule, loin de l'application, emprunte les ressources et le binaire de
    /// l'application installée au lieu de planter.
    func testALoneCopyOfTheCommandHandsOverToTheInstalledApplication() throws {
        let application = try makeFakeApplication()
        let lone = scratch.appendingPathComponent("ailleurs/transcriber")
        try FileManager.default.createDirectory(
            at: lone.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: lone)

        XCTAssertNil(CoreResources.resourceBundleURL(forExecutable: lone))
        XCTAssertEqual(
            CoreResources.relaunchTarget(forExecutable: lone, installedApplication: { application })?
                .standardizedFileURL.path,
            application.appendingPathComponent("Contents/MacOS/transcriber-cli").standardizedFileURL.path,
            "une copie nommée transcriber ne doit jamais relancer l'exécutable de l'interface")
        // Le binaire embarqué ne se relance pas lui-même.
        XCTAssertNil(
            CoreResources.relaunchTarget(
                forExecutable: application.appendingPathComponent("Contents/MacOS/transcriber-cli"),
                installedApplication: { application }))
        XCTAssertNil(CoreResources.relaunchTarget(forExecutable: lone, installedApplication: { nil }))
    }

    /// FFmpeg embarqué dans l'application sert aussi à la commande, même copiée ailleurs.
    func testTheCommandUsesTheFFmpegOfTheApplication() throws {
        let application = try makeFakeApplication()
        let lone = scratch.appendingPathComponent("ailleurs/transcriber")
        let candidates = CoreResources.candidateApplications(
            executable: { lone }, installedApplication: { application })
        XCTAssertEqual(
            FFmpegTool.locate("ffmpeg", applications: candidates, systemDirectories: [])?
                .standardizedFileURL.path,
            application.appendingPathComponent("Contents/Resources/bin/ffmpeg").standardizedFileURL.path)
    }

    func testTheResourcesOfThisProcessAreReachable() {
        XCTAssertTrue(CoreResources.moduleResourcesReachable)
        XCTAssertNil(CoreResources.commandLineRelaunchTarget())
    }

    func testAnOriginalThatIsReallyGoneStaysReportedMissing() async throws {
        let store = try makeStore()
        let importer = MediaImporter(store: store, workspace: Workspace(root: scratch))
        let original = try makeWave(at: scratch.appendingPathComponent("éphémère.wav"))
        let result = await importer.import([original])
        let recording = try XCTUnwrap(result.imported.first)
        try FileManager.default.removeItem(at: original)

        XCTAssertNil(try importer.relocateSource(of: try XCTUnwrap(recording.id)))
        XCTAssertNil(MediaImporter.currentSourceURL(of: recording))
    }

    // MARK: - Modèles installés par le traitement

    /// Transcription d'essai qui dépend d'un modèle du catalogue, et note s'il était en place
    /// au moment de sa préparation.
    private actor CatalogBackedTranscriptionEngine: TranscriptionEngine {
        nonisolated let identifier = "asr-catalogue"
        nonisolated let displayName = "ASR d'essai (catalogue)"
        nonisolated let requiredModels: [ModelDescriptor]
        private(set) var modelInstalledAtPreparation: [Bool] = []
        private var prepared = false

        init(requiredModels: [ModelDescriptor]) {
            self.requiredModels = requiredModels
        }

        var isPrepared: Bool { prepared }

        func prepare() async throws {
            modelInstalledAtPreparation.append(
                requiredModels.allSatisfy { ModelCatalog.state(of: $0).isInstalled })
            prepared = true
        }

        func release() async { prepared = false }

        func transcribe(
            audioURL: URL, language: String?, progress: @Sendable @escaping (Double) -> Void
        ) async throws -> TranscriptionOutput {
            progress(1)
            return TranscriptionOutput(
                text: "Bonjour.", words: [TranscribedWord(text: "Bonjour.", start: 0.2, end: 0.8)],
                language: "fr")
        }

        func transcribeExcerpt(samples: [Float], language: String?) async throws
            -> TranscriptionOutput
        {
            TranscriptionOutput(text: "", words: [], language: language)
        }
    }

    /// Traitement d'un fichier d'une seconde par un moteur qui demande `requiredModels`, servis
    /// par `server`.
    private func catalogBackedProcessing(
        requiredModels: [ModelDescriptor], server: FakeModelServer,
        audioTools: TranscriptionPipeline.AudioTools = .system
    ) throws -> (TranscriptionPipeline, CatalogBackedTranscriptionEngine, LibraryStore, Int64) {
        let store = try makeStore()
        let workspace = Workspace(root: scratch.appendingPathComponent("Workspace", isDirectory: true))
        try workspace.prepare()
        let source = try makeWave(at: scratch.appendingPathComponent("entretien.wav"))
        let inserted = try store.insert(
            Recording(sourcePath: source.path, title: "Entretien", fileFormat: "wav"))
        let engine = CatalogBackedTranscriptionEngine(requiredModels: requiredModels)
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: engine,
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 1)]),
            audioTools: audioTools, modelInstaller: ModelInstaller(transport: server.transport))
        return (pipeline, engine, store, try XCTUnwrap(inserted.id))
    }

    private func quietOptions() -> ProcessingOptions {
        var options = ProcessingOptions.default
        options.identifySpeakers = false
        options.languageRepair = LanguageRepair.Options(isEnabled: false)
        return options
    }

    /// Un modèle manquant se téléchargeait pendant « Préparation des modèles », libellé qui
    /// annonce une trentaine de secondes de compilation : 483 Mo sans un chiffre pour dire où
    /// en était le transfert. Il se télécharge maintenant avant toute préparation, sous une
    /// activité à lui, avec son pourcentage.
    func testProcessingDownloadsAMissingModelUnderItsOwnActivityBeforePreparingTheEngines()
        async throws
    {
        let (models, _) = isolateModelLocations()
        ModelCatalog.setDownloadsAllowed(true)
        let (manifest, contents) = makeFakeModel()
        let server = FakeModelServer(contents: contents)
        let descriptor = fakeDescriptor(manifest, in: models)
        let (pipeline, engine, store, id) = try catalogBackedProcessing(
            requiredModels: [descriptor], server: server)
        let log = PipelineProgressLog()

        try await pipeline.process(recordingId: id, options: quietOptions()) { log.record($0) }

        let downloads = log.all.filter { $0.activity == .downloadingModels }
        XCTAssertFalse(downloads.isEmpty, "le téléchargement passait sous « Préparation des modèles »")
        let fractions = downloads.compactMap(\.activityFraction)
        XCTAssertEqual(fractions.count, downloads.count, "chaque annonce porte son avancement")
        XCTAssertEqual(fractions, fractions.sorted(), "le pourcentage ne recule jamais")
        XCTAssertEqual(fractions.last, 1)
        let label = try XCTUnwrap(downloads.last?.activityLabel)
        XCTAssertTrue(label.contains("100"), label)
        XCTAssertTrue(label.contains(PipelineProgress.Activity.downloadingModels.label), label)

        let all = log.all
        let firstDownload = try XCTUnwrap(all.firstIndex { $0.activity == .downloadingModels })
        let firstPreparation = try XCTUnwrap(all.firstIndex { $0.activity == .preparingModels })
        XCTAssertLessThan(firstDownload, firstPreparation)
        let installedAtPreparation = await engine.modelInstalledAtPreparation
        XCTAssertEqual(installedAtPreparation, [true])
        XCTAssertTrue(ModelCatalog.state(of: descriptor).isInstalled)
        XCTAssertEqual(try store.recording(id: id)?.status, .done)
    }

    /// Sans accord, le traitement s'arrête avant d'extraire l'audio, sur une erreur qui nomme le
    /// modèle manquant, et n'annonce pas un téléchargement qui n'aura pas lieu.
    func testProcessingWithoutConsentStopsOnTheMissingModelBeforeAnyWork() async throws {
        let (models, _) = isolateModelLocations()
        ModelCatalog.setDownloadsAllowed(false)
        let (manifest, contents) = makeFakeModel()
        let server = FakeModelServer(contents: contents)
        let descriptor = fakeDescriptor(manifest, in: models)
        let (pipeline, engine, store, id) = try catalogBackedProcessing(
            requiredModels: [descriptor], server: server)
        let log = PipelineProgressLog()

        do {
            try await pipeline.process(recordingId: id, options: quietOptions()) { log.record($0) }
            XCTFail("le traitement a continué sans son modèle")
        } catch {
            guard case TranscriberError.modelNotInstalled(let name, let modelId) = error else {
                return XCTFail("raison inattendue : \(error)")
            }
            XCTAssertEqual(modelId, "modele-essai")
            XCTAssertEqual(name, "Modèle d'essai")
        }

        XCTAssertTrue(server.requests.isEmpty)
        let preparations = await engine.modelInstalledAtPreparation
        XCTAssertEqual(preparations, [], "le moteur s'est préparé sans son modèle")
        XCTAssertFalse(log.all.contains { $0.activity == .downloadingModels })
        XCTAssertFalse(log.all.contains { $0.step == .extracting }, "l'audio était extrait pour rien")
        let row = try XCTUnwrap(store.recording(id: id))
        XCTAssertEqual(row.status, .failed)
        XCTAssertTrue(row.errorMessage?.contains("Modèle d'essai") == true, row.errorMessage ?? "")
    }

    /// « Ignorer les silences » sait se passer du détecteur de parole : sans lui, le fichier est
    /// transcrit en entier et l'avertissement dit pourquoi. Sans accord pour les téléchargements,
    /// l'installation préalable des modèles levait pourtant `modelNotInstalled` pour Silero VAD
    /// et faisait échouer tout le traitement, alors que rien d'indispensable ne manquait.
    func testWithoutConsentAMissingSpeechDetectorOnlySkipsTheSilenceRemoval() async throws {
        _ = isolateModelLocations()
        ModelCatalog.setDownloadsAllowed(false)
        let (_, contents) = makeFakeModel()
        let server = FakeModelServer(contents: contents)
        let (pipeline, _, store, id) = try catalogBackedProcessing(
            requiredModels: [], server: server)
        var options = quietOptions()
        options.removeSilences = true
        let log = PipelineProgressLog()

        let report = try await pipeline.process(recordingId: id, options: options) {
            log.record($0)
        }

        XCTAssertEqual(try store.recording(id: id)?.status, .done)
        let skipped = report.warnings.filter { $0.kind == .silenceSkipping }
        XCTAssertEqual(skipped.count, 1, "le repli ne disait pas pourquoi l'option était sans effet")
        XCTAssertTrue(skipped.first?.message.contains("Silero VAD") == true, skipped.first?.message ?? "")
        XCTAssertTrue(server.requests.isEmpty)
        XCTAssertFalse(log.all.contains { $0.activity == .downloadingModels })
    }

    /// Même repli quand le téléchargement du détecteur, permis, échoue (réseau coupé, empreinte
    /// fausse) : l'option est sans effet et le dit, le fichier est transcrit en entier.
    func testAFailedDownloadOfTheSpeechDetectorOnlySkipsTheSilenceRemoval() async throws {
        let (models, _) = isolateModelLocations()
        ModelCatalog.setDownloadsAllowed(true)
        let (manifest, contents) = makeFakeModel()
        let server = FakeModelServer(contents: contents)
        server.corrupt = true
        let detector = fakeDescriptor(manifest, in: models)
        // Comme `SpeechCompactor`, l'outil d'essai refuse de travailler sans son modèle.
        let tools = TranscriptionPipeline.AudioTools(
            enhance: { _, _, _ in nil },
            compactSpeech: { _, _, _ in
                throw TranscriberError.modelNotInstalled(name: detector.name, id: detector.id)
            },
            speechModels: { [detector] })
        let (pipeline, _, store, id) = try catalogBackedProcessing(
            requiredModels: [], server: server, audioTools: tools)
        var options = quietOptions()
        options.removeSilences = true

        let report = try await pipeline.process(recordingId: id, options: options) { _ in }

        XCTAssertFalse(server.requests.isEmpty, "le téléchargement permis n'a pas été tenté")
        XCTAssertFalse(ModelCatalog.state(of: detector).isInstalled)
        XCTAssertEqual(try store.recording(id: id)?.status, .done)
        XCTAssertEqual(report.warnings.filter { $0.kind == .silenceSkipping }.count, 1)
    }

    /// Les moteurs réels déclarent ce qu'ils chargeront du catalogue : le traitement installe
    /// donc les mêmes modèles que ceux proposés au premier lancement. Un dossier imposé ne
    /// demande rien au catalogue, et une relance de la diarisation qui garde les mots ne
    /// demande pas le modèle de transcription.
    func testTheProcessingRequiresWhatTheRealEnginesLoadFromTheCatalog() async throws {
        _ = isolateModelLocations()
        let store = try makeStore()
        let workspace = Workspace(root: scratch.appendingPathComponent("Workspace", isDirectory: true))
        var options = ProcessingOptions.default
        options.removeSilences = true

        let catalog = TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: ParakeetEngine(modelId: "parakeet-tdt-0.6b-v3"),
            diarizationEngine: FluidDiarizationEngine())
        let full = await catalog.requiredModels(options: options, reusesWords: false)
        XCTAssertEqual(
            full.map(\.id),
            ModelCatalog.requiredModels(transcriptionModelId: "parakeet-tdt-0.6b-v3", skipsSilences: true)
                .map(\.id))
        let rediarization = await catalog.requiredModels(options: options, reusesWords: true)
        XCTAssertEqual(rediarization.map(\.id), ["pyannote-community-1"])

        let explicit = TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: ParakeetEngine(
                modelId: "parakeet-tdt-0.6b-v3", modelsDirectory: scratch),
            diarizationEngine: FluidDiarizationEngine(modelsDirectory: scratch),
            audioTools: TranscriptionPipeline.AudioTools(
                enhance: { _, _, _ in nil }, compactSpeech: { _, _, _ in nil }),
            modelInstaller: ModelInstaller())
        let none = await explicit.requiredModels(options: options, reusesWords: false)
        XCTAssertEqual(none.map(\.id), [])
    }
}

/// Deux secondes de sinusoïde en Ogg Opus (12 kbit/s), produites par FFmpeg : macOS lit ce
/// format mais ne sait pas l'écrire, d'où l'échantillon embarqué plutôt que fabriqué.
let opusVoiceNoteFixture = """
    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
    """
