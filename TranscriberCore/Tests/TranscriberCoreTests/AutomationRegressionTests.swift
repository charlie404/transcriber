import FluidAudio
import Foundation
import XCTest

@testable import TranscriberCore

/// Non-régressions du lot « automation » : verrou de téléchargement, script de fin de
/// traitement, frontière MCP, ligne de commande et français des ressources du cœur.
final class AutomationRegressionTests: XCTestCase {

    private var previousOfflineMode = false

    override func setUp() {
        super.setUp()
        previousOfflineMode = ModelHub.offlineMode
    }

    override func tearDown() {
        // Le verrou est un état global du processus : le laisser armé ferait échouer les
        // suites suivantes pour une raison sans rapport avec ce qu'elles testent.
        ModelHub.offlineMode = previousOfflineMode
        super.tearDown()
    }

    // MARK: - Verrou de téléchargement des modèles

    func testRefusingDownloadsArmsTheOfflineLockOfTheEngines() {
        ModelCatalog.setDownloadsAllowed(false)
        XCTAssertTrue(ModelHub.offlineMode)
        XCTAssertFalse(ModelCatalog.downloadsAllowed)

        ModelCatalog.setDownloadsAllowed(true)
        XCTAssertFalse(ModelHub.offlineMode)
        XCTAssertTrue(ModelCatalog.downloadsAllowed)
    }

    func testExplicitInstallLiftsTheOfflineLockThenRestoresIt() async throws {
        ModelCatalog.setDownloadsAllowed(false)
        var allowedDuringInstall = false
        let value = await ModelCatalog.withDownloadsTemporarilyAllowed { () -> Int in
            allowedDuringInstall = ModelCatalog.downloadsAllowed
            return 7
        }
        XCTAssertEqual(value, 7)
        XCTAssertTrue(allowedDuringInstall)
        XCTAssertFalse(ModelCatalog.downloadsAllowed)
    }

    func testFailedInstallLeavesTheOfflineLockAsItWas() async {
        ModelCatalog.setDownloadsAllowed(false)
        let unknown = ModelDescriptor(
            id: "modele-inconnu", name: "Modèle inconnu", role: .transcription, details: "",
            approximateSizeMB: 0, directory: URL(fileURLWithPath: "/dev/null"))
        do {
            try await ModelCatalog.install(unknown)
            XCTFail("l'installation d'un modèle inconnu doit échouer")
        } catch {
            XCTAssertFalse(ModelCatalog.downloadsAllowed)
        }
    }

    // MARK: - Script de fin de traitement

    func testStopsAScriptThatNeverReadsItsStandardInput() async throws {
        let directory = try makeTemporaryDirectory()
        let script = try makeScript(
            in: directory, body: "sleep 10\n", named: "sourd.sh")

        let started = Date()
        let outcomes = await ScriptRunner().run(
            [script], for: makeLargeDocument(), workspace: Workspace(root: directory), timeout: 1)
        let elapsed = Date().timeIntervalSince(started)

        let outcome = try XCTUnwrap(outcomes.first)
        XCTAssertFalse(outcome.succeeded)
        // Le JSON dépasse les 64 Kio d'un tube : avant correction, l'écriture bloquait et le
        // garde-temps n'était armé qu'à la sortie du script, dix secondes plus tard.
        XCTAssertLessThan(elapsed, 5)
    }

    func testKeepsTheOutputOfAScriptThatWritesMoreThanAPipeHolds() async throws {
        let directory = try makeTemporaryDirectory()
        let script = try makeScript(
            in: directory,
            body: """
                cat > /dev/null
                i=0
                while [ $i -lt 4000 ]; do
                  echo "0123456789012345678901234567890123456789012345678901234567890123"
                  i=$((i + 1))
                done
                """,
            named: "bavard.sh")

        let outcomes = await ScriptRunner().run(
            [script], for: makeLargeDocument(), workspace: Workspace(root: directory), timeout: 20)

        let outcome = try XCTUnwrap(outcomes.first)
        XCTAssertTrue(outcome.succeeded, outcome.errorOutput)
        XCTAssertGreaterThan(outcome.output.utf8.count, 64 * 1024)
    }

    func testSurvivesAScriptThatExitsWithoutReadingItsStandardInput() async throws {
        let directory = try makeTemporaryDirectory()
        let script = try makeScript(in: directory, body: "exit 0\n", named: "pressé.sh")

        let outcomes = await ScriptRunner().run(
            [script], for: makeLargeDocument(), workspace: Workspace(root: directory), timeout: 10)

        // Sans F_SETNOSIGPIPE, l'écriture sur un tube que le script vient de fermer tue le
        // processus hôte par SIGPIPE : ce test n'atteignait même pas son assertion.
        let outcome = try XCTUnwrap(outcomes.first)
        XCTAssertTrue(outcome.succeeded, outcome.errorOutput)
    }

    // MARK: - Frontière MCP

    func testReassignSegmentRejectsAnUnreadableSpeakerId() throws {
        let (server, recordingId) = try makeServer()
        let segmentId = try firstSegmentId(of: server, recordingId: recordingId)
        let before = try server.call(tool: "get_transcript", arguments: ["recording_id": recordingId])

        XCTAssertThrowsError(
            try server.call(
                tool: "reassign_segment",
                arguments: ["segment_id": segmentId, "speaker_id": "Marie"]))

        let after = try server.call(tool: "get_transcript", arguments: ["recording_id": recordingId])
        XCTAssertEqual(before, after)
    }

    func testReassignSegmentDetachesOnlyWhenTheSpeakerIsOmittedOrNull() throws {
        let (server, recordingId) = try makeServer()
        let segmentId = try firstSegmentId(of: server, recordingId: recordingId)

        let answer = try server.call(
            tool: "reassign_segment", arguments: ["segment_id": segmentId])
        XCTAssertTrue(answer.contains("detached"), answer)

        let explicitNull = try server.call(
            tool: "reassign_segment",
            arguments: ["segment_id": segmentId, "speaker_id": NSNull()])
        XCTAssertTrue(explicitNull.contains("detached"), explicitNull)
    }

    func testMergeSpeakersSaysWhenSpeakerIdsIsNotAList() throws {
        let (server, recordingId) = try makeServer()
        let ids = try speakerIds(of: server, recordingId: recordingId)

        var thrown: Error?
        XCTAssertThrowsError(
            try server.call(
                tool: "merge_speakers",
                arguments: ["speaker_ids": ids[0], "into_speaker_id": ids[1]])
        ) { thrown = $0 }

        // Avant correction, un `speaker_ids` qui n'est pas un tableau devenait une liste vide
        // et l'agent recevait « no speaker to merge », qui désigne le mauvais problème.
        let failure = try XCTUnwrap(thrown as? TranscriberError)
        XCTAssertTrue(server.protocolMessage(for: failure).contains("array"))
    }

    func testMergeSpeakersRejectsAnUnreadableIdentifierRatherThanMergingTheOthers() throws {
        let (server, recordingId) = try makeServer()
        let ids = try speakerIds(of: server, recordingId: recordingId)

        XCTAssertThrowsError(
            try server.call(
                tool: "merge_speakers",
                arguments: ["speaker_ids": [ids[0], "Paul"], "into_speaker_id": ids[1]]))

        // La fusion est irréversible : les identifiants lisibles ne doivent pas avoir été
        // absorbés au passage.
        XCTAssertEqual(try speakerIds(of: server, recordingId: recordingId).count, 2)
    }

    // MARK: - Ligne de commande

    func testHelpSucceedsWhateverItsSpelling() throws {
        let reference = try runCLI(["help"])
        XCTAssertEqual(reference.status, 0)
        XCTAssertFalse(reference.output.isEmpty)

        for spelling in [["--help"], ["-h"], []] {
            let run = try runCLI(spelling)
            XCTAssertEqual(run.status, 0, spelling.joined())
            XCTAssertEqual(run.output, reference.output, spelling.joined())
        }
    }

    func testUnknownFirstOptionFailsWithADiagnostic() throws {
        let run = try runCLI(["--option-inexistante"])
        XCTAssertEqual(run.status, 1)
        XCTAssertTrue(run.errorOutput.contains("unknown option"), run.errorOutput)
    }

    func testRejectsARecordingDurationThatIsNotAPositiveNumber() throws {
        let workspace = try makeTemporaryDirectory()
        for value in ["-1", "30s", "inf"] {
            let run = try runCLI(["list", "--workspace", workspace.path, "--seconds", value])
            XCTAssertEqual(run.status, 1, value)
            XCTAssertTrue(run.errorOutput.contains("--seconds"), run.errorOutput)
        }
        let control = try runCLI(["list", "--workspace", workspace.path, "--seconds", "30"])
        XCTAssertEqual(control.status, 0, control.errorOutput)
    }

    func testRejectsUnknownComputeUnits() throws {
        let workspace = try makeTemporaryDirectory()
        let run = try runCLI(["list", "--workspace", workspace.path, "--compute-units", "quantique"])
        XCTAssertEqual(run.status, 1)
        XCTAssertTrue(run.errorOutput.contains("compute units"), run.errorOutput)
    }

    func testRefusesToRecordWithoutATerminalAndWithoutADuration() throws {
        let workspace = try makeTemporaryDirectory()
        let destination = workspace.appendingPathComponent("sortie.wav")
        let run = try runCLI(["record", destination.path, "--workspace", workspace.path])
        XCTAssertEqual(run.status, 1)
        XCTAssertTrue(run.errorOutput.contains("--seconds"), run.errorOutput)
        // La capture ne doit même pas avoir démarré : sinon un fichier tronqué entre en
        // bibliothèque et le script croit avoir enregistré.
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testReimportingTheSameFileYieldsTheExistingRecordingAsADuplicate() async throws {
        let directory = try makeTemporaryDirectory()
        let file = directory.appendingPathComponent("extrait.wav")
        try Data(repeating: 0x42, count: 8192).write(to: file)

        let store = LibraryStore(database: try AppDatabase.inMemory())
        let existing = try store.insert(
            Recording(
                sourcePath: file.path, checksum: try AudioNormalizer.quickChecksum(of: file),
                title: "extrait", duration: 3))

        let result = await MediaImporter(store: store, workspace: Workspace(root: directory))
            .import([file])

        // C'est le contrat sur lequel repose `transcriber download` : un second appel sur la
        // même adresse doit rendre l'identifiant déjà en base, pas une liste vide.
        XCTAssertTrue(result.imported.isEmpty)
        XCTAssertEqual(result.duplicates.first?.id, existing.id)
        XCTAssertEqual(result.duplicates.first?.sourcePath, file.path)
    }

    /// Un lot mêlant un fichier déjà connu et un fichier neuf doit rendre les deux, chacun
    /// dans sa catégorie : c'est ce qui permet à l'application de dire « déjà en
    /// bibliothèque » au lieu de laisser croire à un import raté.
    func testImportSeparatesTheKnownFileFromTheNewOneInTheSameBatch() async throws {
        let directory = try makeTemporaryDirectory()
        let known = directory.appendingPathComponent("connu.wav")
        let fresh = directory.appendingPathComponent("nouveau.wav")
        try Data(repeating: 0x42, count: 8192).write(to: known)
        try Data(repeating: 0x37, count: 8192).write(to: fresh)

        let store = LibraryStore(database: try AppDatabase.inMemory())
        let existing = try store.insert(
            Recording(
                sourcePath: known.path, checksum: try AudioNormalizer.quickChecksum(of: known),
                title: "connu", duration: 3))

        let result = await MediaImporter(store: store, workspace: Workspace(root: directory))
            .import([known, fresh])

        XCTAssertEqual(result.duplicates.map(\.id), [existing.id])
        XCTAssertEqual(
            result.imported.count + result.rejected.count, 1,
            "le fichier neuf doit être traité indépendamment du doublon qui l'accompagne")
    }

    /// L'inventaire des sorties réseau est la seule surface où l'utilisateur peut vérifier
    /// la promesse « rien ne sort de la machine ». Affiché en anglais, il serait illisible
    /// pour huit langues sur neuf, et les chemins de réglages cités ne correspondraient à
    /// rien de ce qu'il voit à l'écran.
    func testNetworkDisclosureReadsInTheInterfaceLanguage() throws {
        for surface in NetworkDisclosure.all {
            let trigger = try frenchString(triggerKey(for: surface.key))
            let setting = try frenchString(settingKey(for: surface.key))
            XCTAssertNotEqual(trigger, surface.trigger, surface.key)
            XCTAssertNotEqual(setting, surface.setting, surface.key)
            XCTAssertTrue(
                setting.contains("Réglages"),
                "le chemin cité doit porter les libellés que l'utilisateur voit : \(setting)")
        }
    }

    /// La sortie de la ligne de commande, elle, reste en anglais : c'est une surface pour
    /// programmes, elle ne doit pas changer avec la langue de l'utilisateur.
    func testNetworkCommandStaysInEnglish() throws {
        let run = try runCLI(["network"])
        XCTAssertEqual(run.status, 0, run.errorOutput)
        XCTAssertTrue(run.output.contains("huggingface.co"), run.output)
        XCTAssertTrue(run.output.contains("Settings ▸ Privacy"), run.output)
        XCTAssertFalse(run.output.contains("Réglages"), run.output)
    }

    private func triggerKey(for key: String) -> String {
        key == "analysis" ? "network.trigger.analysis" : "network.trigger.\(key)"
    }

    private func settingKey(for key: String) -> String {
        switch key {
        case "models": return "network.setting.models"
        case "downloader", "media": return "network.setting.download"
        default: return "network.setting.analysis"
        }
    }

    // MARK: - Français des ressources du cœur

    func testFrenchSpeakerPrefixKeepsTheColonAttachedToTheName() throws {
        let prefix = try frenchString("export.speakerPrefix")
        let colon = try XCTUnwrap(prefix.firstIndex(of: ":"))
        let before = prefix[prefix.index(before: colon)]
        // Sans espace insécable, le deux-points peut se retrouver seul en début de ligne dans
        // un sous-titre SRT ou un marqueur Final Cut.
        XCTAssertEqual(before, "\u{00A0}")
        XCTAssertTrue(prefix.hasSuffix(": "), "l'espace qui suit doit rester sécable")
    }

    func testFrenchChannelLabelUsesTheWordOfTheChannelSetting() throws {
        let setting = try frenchString("channelMode.separatedSources")
        let label = try frenchString("channel.generic")
        XCTAssertTrue(setting.lowercased().contains("canal"), setting)
        XCTAssertTrue(label.lowercased().contains("canal"), label)
        XCTAssertFalse(label.lowercased().contains("voie"), label)
    }

    // MARK: - Utilitaires

    private func makeTemporaryDirectory() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("automation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func makeScript(in directory: URL, body: String, named name: String) throws
        -> PostProcessingScript
    {
        let url = directory.appendingPathComponent(name)
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return PostProcessingScript(name: name, path: url.path)
    }

    /// Document dont le JSON dépasse largement les 64 Kio du tampon d'un tube Unix.
    private func makeLargeDocument() -> TranscriptDocument {
        let recording = Recording(id: 1, sourcePath: "/tmp/a.wav", title: "Réunion", duration: 3600)
        var segments: [Segment] = []
        var words: [Int64: [Word]] = [:]
        for index in 0..<400 {
            let id = Int64(index + 1)
            let start = Double(index)
            segments.append(
                Segment(
                    id: id, recordingId: 1, start: start, end: start + 1,
                    text: "un tour de parole assez long pour peser dans le document exporté",
                    orderIndex: index))
            words[id] = (0..<12).map {
                Word(
                    id: Int64(index * 12 + $0), segmentId: id, start: start,
                    end: start + 1, text: "mot\($0)", orderIndex: $0)
            }
        }
        return TranscriptDocument(recording: recording, segments: segments, words: words)
    }

    private func makeServer() throws -> (MCPServer, Int64) {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recording = try store.insert(
            Recording(sourcePath: "/tmp/a.wav", title: "Réunion", duration: 12))
        let id = try XCTUnwrap(recording.id)
        try store.replaceTranscript(
            recordingId: id,
            speakers: [
                Speaker(recordingId: id, engineLabel: "S1", displayName: "Marie", isNamed: true),
                Speaker(recordingId: id, engineLabel: "S2", displayName: "Paul", isNamed: true),
            ],
            segments: [
                (Segment(recordingId: id, start: 0, end: 2, text: "le budget"), []),
                (Segment(recordingId: id, start: 2, end: 4, text: "d'accord"), []),
            ],
            labelForSegment: [0: "S1", 1: "S2"])
        return (MCPServer(store: store, workspace: .default()), id)
    }

    private func speakerIds(of server: MCPServer, recordingId: Int64) throws -> [Int64] {
        let listed = try server.call(tool: "list_speakers", arguments: ["recording_id": recordingId])
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(listed.utf8)) as? [[String: Any]])
        return try object.map { Int64(try XCTUnwrap($0["id"] as? Int)) }
    }

    private func firstSegmentId(of server: MCPServer, recordingId: Int64) throws -> Int64 {
        let transcript = try server.call(
            tool: "get_transcript", arguments: ["recording_id": recordingId])
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(transcript.utf8)) as? [String: Any])
        let segments = try XCTUnwrap(object["segments"] as? [[String: Any]])
        return Int64(try XCTUnwrap(segments.first?["id"] as? Int))
    }

    private func frenchString(_ key: String) throws -> String {
        let url = try XCTUnwrap(CoreResources.bundle.url(forResource: "fr", withExtension: "lproj"))
        let bundle = try XCTUnwrap(Bundle(url: url))
        return bundle.localizedString(forKey: key, value: "", table: nil)
    }

    /// Lance le binaire `transcriber` construit à côté du paquet de tests. L'entrée standard
    /// est branchée sur /dev/null : c'est la situation d'un script ou d'une tâche planifiée.
    private func runCLI(_ arguments: [String]) throws -> (
        status: Int32, output: String, errorOutput: String
    ) {
        let binary = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("transcriber")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else {
            throw XCTSkip("binaire transcriber absent : lancer d'abord swift build")
        }

        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        // Espace de travail temporaire par défaut : une commande lancée sans `--workspace`
        // ouvrait la bibliothèque réelle de qui exécute les tests et y appliquait les
        // migrations de la branche en cours. L'option `--workspace` reste prioritaire.
        var environment = ProcessInfo.processInfo.environment
        environment["TRANSCRIBER_WORKSPACE"] = try makeTemporaryDirectory().path
        process.environment = environment
        let output = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = output
        process.standardError = errorPipe
        process.standardInput = try XCTUnwrap(FileHandle(forReadingAtPath: "/dev/null"))
        try process.run()
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (
            process.terminationStatus,
            String(decoding: outputData, as: UTF8.self),
            String(decoding: errorData, as: UTF8.self)
        )
    }
}
