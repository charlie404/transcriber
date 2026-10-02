import Foundation
import OSLog
import XCTest

@testable import TranscriberCore

/// Non-régressions de ce qui entoure l'application distribuée : commande `transcriber`
/// installée hors du bundle, commande du serveur MCP prête à coller, modèles proposés au
/// premier lancement, signalement d'un problème et journal de diagnostic.
///
/// Aucun de ces tests ne lance la vraie ligne de commande ni n'ouvre de bibliothèque : le
/// binaire visé par le script est un faux qui recopie ses arguments.
final class DistributionRegressionTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        // Une espace et une apostrophe dans le chemin : ce sont elles qui cassaient la
        // commande copiée, et elles se retrouvent dans des chemins réels.
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("distribution \(UUID().uuidString)/it's here", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch {
            try? FileManager.default.removeItem(at: scratch.deletingLastPathComponent())
        }
        try super.tearDownWithError()
    }

    /// Lance `/bin/sh` et rend sa sortie standard et son code de sortie.
    private func shell(_ executable: String, _ arguments: [String]) throws -> (
        output: String, error: String, status: Int32
    ) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        let error = Pipe()
        process.standardOutput = output
        process.standardError = error
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = error.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (
            String(decoding: data, as: UTF8.self), String(decoding: errorData, as: UTF8.self),
            process.terminationStatus
        )
    }

    /// Faux binaire de la ligne de commande : il écrit chaque argument sur une ligne.
    private func makeFakeCommand(inApplicationNamed name: String) throws -> URL {
        let application = scratch.appendingPathComponent(name, isDirectory: true)
        let executable = CommandLineTool.embeddedExecutable(inApplication: application)
        try FileManager.default.createDirectory(
            at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nfor argument in \"$@\"; do printf '%s\\n' \"$argument\"; done\n"
            .write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return executable
    }

    // MARK: - Commande du serveur MCP (D7-02)

    /// La commande copiée interpolait le chemin de l'espace de travail sans citation : collée
    /// dans un terminal, « Application Support » devenait deux arguments, et la commande
    /// ouvrait une bibliothèque vide créée dans `~/Library/Application`, sans un message.
    func testTheCopiedMCPCommandKeepsTheWorkspacePathAsOneArgument() throws {
        let workspace = scratch.appendingPathComponent(
            "Library/Application Support/com.boldhouse.transcriber", isDirectory: true)
        let command = CommandLineTool.mcpCommand(
            executable: "/usr/local/bin/transcriber", workspace: workspace)

        let parsed = try shell(
            "/bin/sh", ["-c", "set -- \(command); for a in \"$@\"; do printf '%s\\n' \"$a\"; done"])

        XCTAssertEqual(parsed.status, 0, parsed.error)
        let arguments = parsed.output.split(separator: "\n").map(String.init)
        XCTAssertEqual(arguments, ["/usr/local/bin/transcriber", "mcp", "--workspace", workspace.path])
    }

    /// Un client MCP lit des arguments en tableau : le chemin y reste entier, citation ou non.
    func testTheMCPConfigurationPassesTheWorkspaceAsASingleArgument() throws {
        let workspace = scratch.appendingPathComponent("Application Support/ws")
        let text = CommandLineTool.mcpConfiguration(
            executable: "/usr/local/bin/transcriber", workspace: workspace)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let servers = try XCTUnwrap(object["mcpServers"] as? [String: Any])
        let server = try XCTUnwrap(servers["transcriber"] as? [String: Any])
        XCTAssertEqual(server["command"] as? String, "/usr/local/bin/transcriber")
        XCTAssertEqual(server["args"] as? [String], ["mcp", "--workspace", workspace.path])
    }

    func testAPlainWordIsNotQuotedButAPathWithAnApostropheIs() {
        XCTAssertEqual(CommandLineTool.shellWord("mcp"), "mcp")
        XCTAssertEqual(CommandLineTool.shellWord("--workspace"), "--workspace")
        XCTAssertEqual(CommandLineTool.shellWord("/a b/it's"), "'/a b/it'\\''s'")
        XCTAssertEqual(CommandLineTool.shellWord(""), "''")
    }

    // MARK: - Commande installée (D7-01)

    /// Le script posé dans `/usr/local/bin` doit passer chaque argument intact au binaire
    /// embarqué, y compris un chemin à espaces, et ce même quand l'application vit dans un
    /// dossier dont le nom porte une apostrophe.
    func testTheInstalledCommandRunsTheEmbeddedToolWithItsArguments() throws {
        let executable = try makeFakeCommand(inApplicationNamed: "My Apps/Transcriber.app")
        let launcher = scratch.appendingPathComponent("bin/transcriber")
        try FileManager.default.createDirectory(
            at: launcher.deletingLastPathComponent(), withIntermediateDirectories: true)
        try CommandLineTool.launcherScript(executable: executable)
            .write(to: launcher, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: launcher.path)

        let run = try shell(launcher.path, ["mcp", "--workspace", "/a b/c'd"])

        XCTAssertEqual(run.status, 0, run.error)
        XCTAssertEqual(run.output, "mcp\n--workspace\n/a b/c'd\n")
    }

    /// Application déplacée ou supprimée : le script le dit et rend 127, comme un shell
    /// pour une commande introuvable, au lieu d'un « No such file » sans contexte.
    func testTheInstalledCommandNamesTheRemedyWhenTheApplicationIsGone() throws {
        let missing = scratch.appendingPathComponent(
            "Gone/Transcriber.app/Contents/MacOS/transcriber-cli")
        let launcher = scratch.appendingPathComponent("transcriber")
        try CommandLineTool.launcherScript(executable: missing)
            .write(to: launcher, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: launcher.path)

        let run = try shell(launcher.path, ["list"])

        XCTAssertEqual(run.status, 127)
        XCTAssertTrue(run.error.contains("Install Command Line Tool"), run.error)
        XCTAssertTrue(run.error.contains(missing.path), run.error)
    }

    func testTheLauncherTargetIsReadBackFromTheScript() {
        let executable = URL(fileURLWithPath: "/Volumes/Data/It's Mine/Transcriber.app/Contents/MacOS/transcriber-cli")
        let script = CommandLineTool.launcherScript(executable: executable)
        XCTAssertEqual(CommandLineTool.launcherTarget(inScript: script), executable.path)
        XCTAssertNil(CommandLineTool.launcherTarget(inScript: "#!/bin/sh\ntarget='/x'\n"))
    }

    /// L'état distingue la commande de cette copie, celle d'une autre copie de l'application
    /// et un fichier que Transcriber n'a pas posé, qui ne doit jamais être remplacé sans
    /// confirmation.
    func testTheInstallationStateTellsOursFromAnotherCopyAndFromAForeignFile() throws {
        let manager = FileManager.default
        let ours = try makeFakeCommand(inApplicationNamed: "Applications/Transcriber.app")
        let other = try makeFakeCommand(inApplicationNamed: "Downloads/Transcriber.app")
        let location = scratch.appendingPathComponent("usr-local-bin/transcriber")
        try manager.createDirectory(
            at: location.deletingLastPathComponent(), withIntermediateDirectories: true)

        func state() -> CommandLineTool.State {
            CommandLineTool.state(at: location, expectedExecutable: ours)
        }
        func place(_ text: String) throws {
            try? manager.removeItem(at: location)
            try text.write(to: location, atomically: true, encoding: .utf8)
        }

        XCTAssertEqual(state(), .notInstalled)

        try place(CommandLineTool.launcherScript(executable: ours))
        XCTAssertEqual(state(), .installed)

        try place(CommandLineTool.launcherScript(executable: other))
        XCTAssertEqual(state(), .otherCopy(path: other.path))

        try place(
            "#!/bin/sh\n\(CommandLineTool.signature)\ntarget=\(CommandLineTool.shellQuoted(ours.path))\nexec \"$target\" \"$@\"\n"
        )
        XCTAssertEqual(state(), .outdated)

        try place("#!/bin/sh\necho 'built by hand'\n")
        XCTAssertEqual(state(), .foreign)

        try manager.removeItem(at: location)
        try manager.createSymbolicLink(at: location, withDestinationURL: other)
        XCTAssertEqual(state(), .otherCopy(path: other.path))

        try manager.removeItem(at: location)
        try manager.createSymbolicLink(at: location, withDestinationURL: ours)
        XCTAssertEqual(state(), .installed)

        try manager.removeItem(at: location)
        try manager.createSymbolicLink(
            at: location, withDestinationURL: scratch.appendingPathComponent("elsewhere/tool"))
        XCTAssertEqual(state(), .foreign)
    }

    func testACopyOpenedFromItsDownloadFolderIsNotInstalledFrom() {
        let translocated = URL(
            fileURLWithPath:
                "/private/var/folders/xy/T/AppTranslocation/1234-5678/d/Transcriber.app")
        XCTAssertEqual(CommandLineTool.installRefusal(forApplication: translocated), .translocated)
        XCTAssertNil(CommandLineTool.installRefusal(forApplication: scratch))
    }

    func testThePrivilegedCommandsQuoteEveryPath() {
        let staged = scratch.appendingPathComponent("transcriber script")
        let destination = URL(fileURLWithPath: "/usr/local/bin/transcriber")
        let install = CommandLineTool.privilegedInstallCommand(
            staged: staged, destination: destination)
        XCTAssertTrue(install.contains(CommandLineTool.shellQuoted(staged.path)), install)
        XCTAssertTrue(install.hasPrefix("/bin/mkdir -p '/usr/local/bin' && "), install)
        XCTAssertEqual(
            CommandLineTool.appleScriptLiteral("echo \"a\\b\""), "\"echo \\\"a\\\\b\\\"\"")
    }

    // MARK: - Modèles du premier lancement (D3-02)

    /// L'accueil doit proposer de télécharger ce qui manque, avec sa taille, et de reprendre ce
    /// qui est déjà sur le disque dans l'ancien dossier de FluidAudio plutôt que de le
    /// télécharger une seconde fois.
    func testTheFirstLaunchPlanListsWhatIsMissingAndWhatCanBeTakenFromTheFormerFolder() throws {
        let catalog = ModelCatalog.descriptors
        let transcription = try XCTUnwrap(catalog.first { $0.role == .transcription })
        let diarization = try XCTUnwrap(catalog.first { $0.role == .diarization })
        let voiceActivity = try XCTUnwrap(catalog.first { $0.role == .voiceActivity })
        func state(_ descriptor: ModelDescriptor, _ location: ModelLocation?) -> ModelState {
            ModelState(
                descriptor: descriptor, isInstalled: location != nil,
                sizeOnDiskBytes: location == nil ? 0 : descriptor.downloadSizeBytes,
                location: location, hasInterruptedDownload: false)
        }
        func copy(_ descriptor: ModelDescriptor, complete: Bool) -> LegacyModelCopy {
            LegacyModelCopy(
                folderName: descriptor.id, url: scratch.appendingPathComponent(descriptor.id),
                sizeOnDiskBytes: descriptor.downloadSizeBytes, descriptor: descriptor,
                isComplete: complete)
        }

        let plan = ModelSetupPlan.make(
            required: [transcription, diarization, voiceActivity, transcription],
            states: [
                state(transcription, .workspace), state(diarization, .legacy),
                state(voiceActivity, nil),
            ],
            legacyCopies: [
                copy(transcription, complete: true), copy(diarization, complete: true),
                copy(voiceActivity, complete: false),
            ])

        XCTAssertEqual(plan.items.map(\.id), [transcription.id, diarization.id, voiceActivity.id])
        XCTAssertEqual(plan.missing.map(\.id), [voiceActivity.id])
        XCTAssertEqual(plan.downloadBytes, voiceActivity.downloadSizeBytes)
        // Le modèle déjà rangé dans l'espace de travail n'a rien à reprendre ; la copie
        // incomplète ne se reprend pas, elle se télécharge.
        XCTAssertEqual(plan.adoptable.map(\.folderName), [diarization.id])
        XCTAssertFalse(plan.isReady)
        XCTAssertEqual(
            plan.totalBytes,
            transcription.downloadSizeBytes + diarization.downloadSizeBytes
                + voiceActivity.downloadSizeBytes)
    }

    func testTheFirstLaunchPlanIsReadyWhenEveryModelIsInstalledSomewhere() throws {
        let catalog = ModelCatalog.descriptors
        let required = catalog.filter { $0.role != .voiceActivity }.prefix(2)
        let plan = ModelSetupPlan.make(
            required: Array(required),
            states: required.map {
                ModelState(
                    descriptor: $0, isInstalled: true, sizeOnDiskBytes: 1, location: .legacy,
                    hasInterruptedDownload: false)
            },
            legacyCopies: [])
        XCTAssertTrue(plan.isReady)
        XCTAssertEqual(plan.downloadBytes, 0)
        XCTAssertTrue(plan.adoptable.isEmpty)
    }

    /// La barre d'ensemble de l'accueil reculait quand le deuxième modèle démarrait : la
    /// fraction se calculait sur les seuls modèles commencés, et la taille du suivant
    /// s'ajoutait d'un coup au total. La rangée du premier restait sur « Finishing… » jusqu'à
    /// la fin du lot, faute d'être marquée installée à sa fin.
    func testTheWelcomeDownloadProgressNeverGoesBackWhenTheNextModelStarts() throws {
        let catalog = ModelCatalog.descriptors
        let first = try XCTUnwrap(catalog.first { $0.role == .transcription })
        let second = try XCTUnwrap(catalog.first { $0.role == .diarization })
        let plan = ModelSetupPlan.make(
            required: [first, second],
            states: [first, second].map {
                ModelState(
                    descriptor: $0, isInstalled: false, sizeOnDiskBytes: 0, location: nil,
                    hasInterruptedDownload: false)
            },
            legacyCopies: [])
        let a = first.downloadSizeBytes
        let b = second.downloadSizeBytes

        var progress = plan.downloadProgress()
        var fractions = [progress.fraction]
        func report(
            _ id: String, _ stage: ModelInstallProgress.Stage, _ done: Int64, of total: Int64
        ) {
            progress.record(
                ModelInstallProgress(stage: stage, completedBytes: done, totalBytes: total),
                for: id)
            fractions.append(progress.fraction)
        }

        report(first.id, .downloading, a / 2, of: a)
        // Le total d'ensemble est celui du plan dès le départ : à mi-chemin du premier
        // modèle, la barre n'en est qu'à sa part du lot.
        XCTAssertEqual(progress.fraction, Double(a / 2) / Double(a + b), accuracy: 0.001)
        report(first.id, .downloading, a, of: a)
        report(first.id, .finishing, a, of: a)
        progress.markFinished(first.id)
        fractions.append(progress.fraction)
        XCTAssertTrue(progress.isFinished(first.id))
        XCTAssertNil(progress.report(for: first.id), "la rangée doit passer à « Installed »")

        // Un rappel du premier modèle arrivé après sa fin ne rallume pas sa barre.
        report(first.id, .downloading, a / 2, of: a)
        XCTAssertNil(progress.report(for: first.id))

        report(second.id, .downloading, 0, of: b)
        report(second.id, .downloading, b / 2, of: b)
        // Rappel plus ancien arrivé en retard.
        report(second.id, .downloading, b / 4, of: b)
        XCTAssertEqual(progress.report(for: second.id)?.completedBytes, b / 2)
        report(second.id, .finishing, b, of: b)
        progress.markFinished(second.id)
        fractions.append(progress.fraction)

        for (before, after) in zip(fractions, fractions.dropFirst()) {
            XCTAssertLessThanOrEqual(before, after, "\(fractions)")
        }
        XCTAssertEqual(fractions.first, 0)
        XCTAssertEqual(progress.fraction, 1, accuracy: 0.0001)
    }

    /// La reprise des copies de l'ancien dossier ne compte que les modèles qu'elle reprend.
    func testTheAdoptionProgressCoversOnlyTheCopiesItTakes() throws {
        let catalog = ModelCatalog.descriptors
        let transcription = try XCTUnwrap(catalog.first { $0.role == .transcription })
        let diarization = try XCTUnwrap(catalog.first { $0.role == .diarization })
        let plan = ModelSetupPlan.make(
            required: [transcription, diarization],
            states: [
                ModelState(
                    descriptor: transcription, isInstalled: true,
                    sizeOnDiskBytes: transcription.downloadSizeBytes, location: .workspace,
                    hasInterruptedDownload: false),
                ModelState(
                    descriptor: diarization, isInstalled: true,
                    sizeOnDiskBytes: diarization.downloadSizeBytes, location: .legacy,
                    hasInterruptedDownload: false),
            ],
            legacyCopies: [
                LegacyModelCopy(
                    folderName: diarization.id, url: scratch.appendingPathComponent("d"),
                    sizeOnDiskBytes: diarization.downloadSizeBytes, descriptor: diarization,
                    isComplete: true)
            ])

        var progress = plan.adoptionProgress()
        // Un compte rendu d'un modèle étranger à l'opération ne bouge pas la barre.
        progress.record(
            ModelInstallProgress(
                stage: .verifying, completedBytes: transcription.downloadSizeBytes,
                totalBytes: transcription.downloadSizeBytes),
            for: transcription.id)
        XCTAssertEqual(progress.fraction, 0)
        progress.record(
            ModelInstallProgress(
                stage: .verifying, completedBytes: diarization.downloadSizeBytes / 2,
                totalBytes: diarization.downloadSizeBytes),
            for: diarization.id)
        XCTAssertEqual(progress.fraction, 0.5, accuracy: 0.01)
        progress.markFinished(diarization.id)
        XCTAssertEqual(progress.fraction, 1, accuracy: 0.0001)
    }

    /// Au lancement, un appel déjà en cours ne démarre sa capture qu'après quelques secondes
    /// de micro occupé, et un fichier du dossier surveillé n'entre en file qu'une fois sa
    /// taille stable : l'accueil décidé aussitôt s'ouvrait par-dessus.
    func testTheWelcomeWaitsAtLaunchForWhatStartsOnItsOwn() {
        XCTAssertEqual(
            WelcomeLaunchDelay.remaining(
                sinceLaunch: 0.2, watchingFolder: false, watchingCalls: false),
            0, "sans surveillance, rien ne démarre seul : l'accueil n'attend pas")
        XCTAssertGreaterThan(
            WelcomeLaunchDelay.remaining(
                sinceLaunch: 0.2, watchingFolder: false, watchingCalls: true),
            MicrophoneActivityMonitor.startDelay - 0.2)
        XCTAssertGreaterThan(
            WelcomeLaunchDelay.remaining(
                sinceLaunch: 0.2, watchingFolder: true, watchingCalls: false),
            0)
        // Une fenêtre rouverte plus tard n'a plus rien à attendre.
        XCTAssertEqual(
            WelcomeLaunchDelay.remaining(
                sinceLaunch: 120, watchingFolder: true, watchingCalls: true),
            0)
    }

    // MARK: - Signalement (D9-07)

    /// Le formulaire s'ouvre avec la version et la configuration ; « + », « & » et les sauts
    /// de ligne doivent arriver tels quels, sans quoi le titre et le corps se mélangent.
    func testTheProblemReportAddressCarriesTheTextIntact() throws {
        let summary = ProblemReport.SystemSummary(
            appVersion: "1.0", build: "7", operatingSystem: "Version 26.0 (Build 25A354)",
            chip: "Apple M1 Max", memory: "64 GB", interfaceLanguage: "fr",
            systemLanguages: ["fr-FR", "en-US"])
        let title = ProblemReport.issueTitle(summary: summary) + "C++ & co"
        let body = ProblemReport.issueBody(questions: ["Que s'est-il passé ?"], summary: summary)
        let base = try XCTUnwrap(URL(string: "https://example.invalid/issues/new"))

        let url = try XCTUnwrap(ProblemReport.issueURL(base: base, title: title, body: body))

        // Lecture comme un serveur lit un formulaire : « + » vaut une espace.
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .percentEncodedQuery)
        var fields: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            let value = parts[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding
            fields[parts[0]] = value
        }
        XCTAssertEqual(fields["title"], "Transcriber 1.0 (7): C++ & co")
        XCTAssertEqual(fields["body"], body)
        XCTAssertTrue(body.contains("- Chip: Apple M1 Max"), body)
        XCTAssertTrue(body.contains("### Que s'est-il passé ?"), body)
    }

    /// Le journal ne garde que l'application et ses moteurs, et le dossier personnel n'y
    /// apparaît que sous la forme « ~ », jamais avec le nom du compte.
    func testTheDiagnosticLogHidesTheHomeFolderAndKeepsTheAppSubsystems() {
        XCTAssertTrue(DiagnosticLog.isRelevant(subsystem: "com.boldhouse.transcriber"))
        XCTAssertTrue(DiagnosticLog.isRelevant(subsystem: "com.boldhouse.transcriber.updates"))
        XCTAssertTrue(DiagnosticLog.isRelevant(subsystem: "com.fluidaudio.diarization"))
        XCTAssertTrue(DiagnosticLog.isRelevant(subsystem: "FluidAudio"))
        XCTAssertFalse(DiagnosticLog.isRelevant(subsystem: "com.apple.coreml"))

        let summary = ProblemReport.SystemSummary(
            appVersion: "1.0", build: "1", operatingSystem: "26.0", chip: "M1", memory: "8 GB",
            interfaceLanguage: "en", systemLanguages: ["en"])
        let text = DiagnosticLog.render(
            summary: summary,
            sections: [DiagnosticLog.Section(title: "Models", lines: ["/Users/marie/Models"])],
            entries: [
                DiagnosticLog.Entry(
                    date: Date(timeIntervalSince1970: 0), subsystem: "FluidAudio",
                    category: "ASR", level: "error",
                    message: "missing /Users/marie/Library/x and /Users/marie2/y")
            ],
            crashReport: (name: "Transcriber-1.ips", text: "path: /Users/marie"),
            home: "/Users/marie")

        XCTAssertFalse(text.contains("/Users/marie/"), text)
        XCTAssertTrue(text.contains("~/Models"), text)
        XCTAssertTrue(text.contains("~/Library/x"), text)
        XCTAssertTrue(text.contains("/Users/marie2/y"), text)
        XCTAssertTrue(text.contains("path: ~\n"), text)
        XCTAssertTrue(text.contains("[error] FluidAudio/ASR"), text)
        XCTAssertTrue(text.contains("Transcriber 1.0 (1)"), text)
    }

    /// Le journal relit ce que le processus a écrit sous le sous-système de l'application, et
    /// ignore le reste : sans cette lecture, le fichier exporté ne contiendrait que la
    /// configuration.
    func testTheDiagnosticLogReadsBackTheEntriesOfThisProcess() throws {
        let marker = "diagnostic-\(UUID().uuidString)"
        let start = Date().addingTimeInterval(-1)
        Logger(subsystem: DiagnosticLog.applicationSubsystem, category: "test")
            .error("\(marker, privacy: .public) from the app")
        Logger(subsystem: "com.example.other", category: "test")
            .error("\(marker, privacy: .public) from elsewhere")

        let entries = try DiagnosticLog.readEntries(since: start)

        let ours = entries.filter { $0.message.contains(marker) }
        XCTAssertEqual(ours.map(\.message), ["\(marker) from the app"])
        XCTAssertEqual(ours.first?.level, "error")
        XCTAssertEqual(ours.first?.category, "test")
    }

    /// Les avertissements du traitement partaient sur la sortie d'erreur, perdue pour une
    /// application lancée par le Finder et absente du journal exporté. Ils entrent désormais
    /// dans le journal de l'application ; le détail, qui peut contenir un chemin ou un nom de
    /// fichier, y reste masqué.
    func testPipelineWarningsReachTheDiagnosticLogWithoutTheirDetail() throws {
        let marker = "pipeline-\(UUID().uuidString)"
        let detail = "/Users/marie/Entretien \(UUID().uuidString).wav"
        let start = Date().addingTimeInterval(-1)

        PipelineLogger().warning(marker, detail: detail)

        let ours = try DiagnosticLog.readEntries(since: start).filter {
            $0.message.contains(marker)
        }
        XCTAssertEqual(ours.count, 1, "\(ours)")
        XCTAssertEqual(ours.first?.category, "pipeline")
        XCTAssertEqual(ours.first?.level, "error")
        XCTAssertFalse(ours.first?.message.contains(detail) ?? true, "\(ours)")
    }

    /// La ligne de commande garde ses avertissements sur la sortie d'erreur, qui est sa
    /// sortie normale : là, le détail s'affiche en entier, à la personne qui l'a lancée.
    func testPipelineWarningsAreCopiedForTheCommandLineOnly() {
        let lines = LockedLines()
        PipelineLogger(mirror: { lines.append($0) }).warning(
            "Automatic note export failed", detail: "disk full")
        XCTAssertEqual(lines.all, ["Automatic note export failed: disk full"])
        // L'application ne copie rien : sa sortie d'erreur ne mène nulle part.
        XCTAssertNil(PipelineLogger().mirror)
    }

    /// La surveillance du dossier ne laissait aucune trace : ni démarrage, ni fichier confié
    /// à l'import, ni dossier disparu. Le journal exporté le dit maintenant.
    func testFolderWatchingLeavesATraceInTheDiagnosticLog() throws {
        let folder = scratch.appendingPathComponent("dépôt", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let start = Date().addingTimeInterval(-1)
        let reported = LockedLines()
        let watcher = FolderWatcher(
            url: folder, pollInterval: 0.05, requiredStableChecks: 2, maximumWait: 60
        ) { urls in urls.forEach { reported.append($0.lastPathComponent) } }
        try watcher.start()
        defer { watcher.stop() }

        try Data(count: 1024).write(to: folder.appendingPathComponent("prise.wav"))
        let deadline = Date().addingTimeInterval(5)
        while reported.all.isEmpty, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertEqual(reported.all, ["prise.wav"])

        let messages = try DiagnosticLog.readEntries(since: start)
            .filter { $0.category == "folder-watch" }.map(\.message)
        XCTAssertTrue(messages.contains { $0.hasPrefix("Folder watching started") }, "\(messages)")
        XCTAssertTrue(messages.contains("New files handed to the import: 1"), "\(messages)")
        // Le nom du dossier surveillé ne s'écrit pas en clair.
        XCTAssertFalse(messages.contains { $0.contains("dépôt") }, "\(messages)")
    }

    func testRecentCrashReportsAreThoseOfTranscriberOnly() throws {
        let manager = FileManager.default
        let now = Date()
        func report(_ name: String, age: TimeInterval) throws -> URL {
            let url = scratch.appendingPathComponent(name)
            try "{}".write(to: url, atomically: true, encoding: .utf8)
            try manager.setAttributes(
                [.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
            return url
        }
        let recent = try report("Transcriber-2026-10-01-120000.ips", age: 3600)
        let command = try report("transcriber-cli-2026-10-01-100000.ips", age: 7200)
        _ = try report("Transcriber-2026-08-01-120000.ips", age: 60 * 86_400)
        _ = try report("Safari-2026-10-01-120000.ips", age: 60)
        _ = try report("Transcriber-notes.txt", age: 60)

        let found = DiagnosticLog.recentCrashReports(
            in: scratch, since: now.addingTimeInterval(-30 * 86_400))

        XCTAssertEqual(
            found.map(\.lastPathComponent), [recent.lastPathComponent, command.lastPathComponent])
    }
}

/// Lignes reçues depuis plusieurs fils.
private final class LockedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }

    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}
