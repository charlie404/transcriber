import AppKit
import OSLog
import TranscriberCore
import UniformTypeIdentifiers

/// Journaux de l'application, sous le sous-système que relit le journal de diagnostic.
///
/// Avant eux, rien de l'application n'allait dans le journal du système : le traitement
/// écrivait sur la sortie d'erreur, perdue pour une application lancée depuis le Finder, et un
/// défaut signalé n'arrivait qu'avec la description qu'en faisait l'utilisateur. Aucun message
/// n'y porte de transcription ni de titre.
enum AppLog {
    static let subsystem = DiagnosticLog.applicationSubsystem
    static let setup = Logger(subsystem: subsystem, category: "setup")
    static let updates = Logger(subsystem: subsystem, category: "updates")
    static let commandLine = Logger(subsystem: subsystem, category: "command-line")
    static let support = Logger(subsystem: subsystem, category: "support")
}

/// Alerte rattachée à la fenêtre au premier plan.
///
/// Même raison que `FilePanel` : une alerte modale détachée rend la clé à la fenêtre
/// principale en se fermant, et la fenêtre des réglages, d'où partent plusieurs de ces
/// actions, repassait derrière celle de la bibliothèque.
@MainActor
enum SupportAlert {
    @discardableResult
    static func present(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        guard let window = NSApp.keyWindow else { return alert.runModal() }
        return await alert.beginSheetModal(for: window)
    }

    static func inform(_ title: String, _ message: String, style: NSAlert.Style = .informational)
        async
    {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        await present(alert)
    }
}

/// Aide ▸ Signaler un problème, et Aide ▸ Exporter un journal de diagnostic (D9-07).
///
/// Rien ne part de l'application : le formulaire s'ouvre dans le navigateur, l'utilisateur le
/// relit et l'envoie lui-même ; le journal s'écrit là où il le choisit, et il décide de le
/// joindre. Sans télémétrie, ce sont les deux seules voies par lesquelles l'auteur apprend
/// qu'un défaut existe.
@MainActor
enum ProblemReporter {

    /// Formulaire de signalement, sur le dépôt public des versions.
    static let issuesURL = URL(string: "https://github.com/charlie404/transcriber-releases/issues/new")!

    static func reportProblem(model: AppModel?) {
        Task {
            let alert = NSAlert()
            alert.messageText = String(localized: "Report a Problem")
            alert.informativeText = String(
                localized:
                    "Your browser opens a new report on GitHub, filled in with the versions of Transcriber and macOS. Nothing is sent until you submit it there, which requires a GitHub account. A diagnostic log helps understand the problem: export it first, then attach it to the report."
            )
            alert.addButton(withTitle: String(localized: "Open the Report Form"))
            alert.addButton(withTitle: String(localized: "Export Diagnostic Log…"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            switch await SupportAlert.present(alert) {
            case .alertFirstButtonReturn:
                openIssueForm()
            case .alertSecondButtonReturn:
                await exportDiagnosticLog(model: model, thenOpenForm: true)
            default:
                break
            }
        }
    }

    /// Ouvre le formulaire prérempli dans le navigateur.
    static func openIssueForm() {
        let summary = ProblemReport.SystemSummary.current()
        let body = ProblemReport.issueBody(
            questions: [
                String(localized: "What happened?"),
                String(localized: "What did you expect instead?"),
                String(localized: "Steps to reproduce"),
            ],
            summary: summary)
        guard
            let url = ProblemReport.issueURL(
                base: issuesURL, title: ProblemReport.issueTitle(summary: summary), body: body)
        else { return }
        AppLog.support.notice("Opening the problem report form")
        NSWorkspace.shared.open(url)
    }

    static func exportDiagnosticLog(model: AppModel?) {
        Task { await exportDiagnosticLog(model: model, thenOpenForm: false) }
    }

    /// Demande où enregistrer le journal, l'écrit, le montre dans le Finder.
    static func exportDiagnosticLog(model: AppModel?, thenOpenForm: Bool) async {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        let day = Date().formatted(.iso8601.year().month().day())
        panel.nameFieldStringValue = String(localized: "Transcriber Diagnostic \(day)") + ".txt"
        panel.message = String(
            localized:
                "The log contains the versions, the settings that help a diagnosis, the messages Transcriber recorded during this session and its latest crash report. It contains no transcript."
        )
        guard let destination = await FilePanel.choose(panel) else { return }

        let sections = model.map(diagnosticSections) ?? []
        let home = NSHomeDirectory()
        let outcome: Result<Void, Error> = await Task.detached {
            let now = Date()
            let entries =
                (try? DiagnosticLog.readEntries(since: now.addingTimeInterval(-24 * 3600))) ?? []
            let crash = DiagnosticLog.recentCrashReports(since: now.addingTimeInterval(-30 * 86_400))
                .first
                .flatMap { url in
                    (try? String(contentsOf: url, encoding: .utf8)).map {
                        (name: url.lastPathComponent, text: $0)
                    }
                }
            let text = DiagnosticLog.render(
                summary: .current(), sections: sections, entries: entries, crashReport: crash,
                home: home)
            return Result { try text.write(to: destination, atomically: true, encoding: .utf8) }
        }.value

        switch outcome {
        case .success:
            AppLog.support.notice("Diagnostic log exported")
            NSWorkspace.shared.activateFileViewerSelecting([destination])
            if thenOpenForm { openIssueForm() }
        case .failure(let error):
            await SupportAlert.inform(
                String(localized: "The Diagnostic Log Could Not Be Saved"),
                error.localizedDescription, style: .warning)
        }
    }

    /// Configuration utile au diagnostic, en anglais comme le reste du journal. Des comptes
    /// et des réglages, jamais un titre, un nom de locuteur ou un texte.
    private static func diagnosticSections(_ model: AppModel) -> [DiagnosticLog.Section] {
        let settings = model.settings
        func yesNo(_ value: Bool) -> String { value ? "yes" : "no" }
        // Mégaoctets entiers plutôt qu'un format localisé : le journal se lit en anglais.
        func megabytes(_ bytes: Int64) -> String { "\(bytes / 1_000_000) MB" }

        let defaultRoot = Workspace.default().root.standardizedFileURL
        let workspaceKind =
            model.workspace.root.standardizedFileURL == defaultRoot ? "default" : "custom"

        let models = ModelCatalog.states().map { state -> String in
            var line = "\(state.descriptor.id): "
            if state.isInstalled {
                line += "installed (\(state.location?.rawValue ?? "?"), "
                    + megabytes(state.sizeOnDiskBytes) + ")"
            } else {
                line += "not installed"
            }
            if state.hasInterruptedDownload { line += ", interrupted download" }
            if ModelCatalog.isInstalling(state.descriptor) { line += ", downloading" }
            return line
        }

        let ffmpeg = FFmpegTool.installation
        let command = CommandLineTool.state(
            expectedExecutable: CommandLineTool.embeddedExecutable(
                inApplication: Bundle.main.bundleURL))

        var statusCounts: [String: Int] = [:]
        for recording in model.recordings { statusCounts[recording.status.rawValue, default: 0] += 1 }
        var jobCounts: [String: Int] = [:]
        for job in model.jobs {
            let name: String
            switch job.state {
            case .running: name = "running"
            default: name = job.state.isFinished ? "finished" : "waiting"
            }
            jobCounts[name, default: 0] += 1
        }
        func counts(_ values: [String: Int]) -> [String] {
            values.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        }

        let updater = UpdaterController.shared
        return [
            DiagnosticLog.Section(
                title: "Settings",
                lines: [
                    "Transcription model: \(settings.defaultASRModel)",
                    "Default language: \(settings.defaultLanguage)",
                    "Compute units: \(settings.computeUnitsName)",
                    "Allow model downloads: \(yesNo(settings.allowModelDownloads))",
                    "Skip silences: \(yesNo(settings.removeSilences))",
                    "Identify speakers: \(yesNo(settings.identifySpeakers))",
                    "Workspace: \(workspaceKind), \(model.workspace.root.path)",
                    "Library opened: \(model.store != nil ? "yes" : "no")",
                ] + (model.startupProblem.map { ["Library problem: \($0.diagnostic)"] } ?? [])),
            DiagnosticLog.Section(title: "Models", lines: models),
            DiagnosticLog.Section(
                title: "Tools",
                lines: [
                    "ffmpeg: \(ffmpeg.ffmpeg?.path ?? "not found")"
                        + (ffmpeg.isBundled ? " (bundled)" : ""),
                    "ffprobe: \(ffmpeg.ffprobe?.path ?? "not found")",
                    "Command line tool: \(String(describing: command))",
                    "System language model: \(String(describing: LocalIntelligence.availability))",
                    "External analysis service: "
                        + (settings.externalIntelligence.isEnabled
                            ? settings.externalIntelligence.provider.rawValue : "off"),
                ]),
            DiagnosticLog.Section(
                title: "Updates",
                lines: [
                    "Updater started: \(yesNo(updater.isActive))",
                    "Automatic checks: \(yesNo(updater.automaticallyChecksForUpdates))",
                    "Automatic downloads: \(yesNo(updater.automaticallyDownloadsUpdates))",
                    "Last check: "
                        + (updater.lastUpdateCheckDate.map {
                            $0.formatted(.iso8601)
                        } ?? "never"),
                ]),
            DiagnosticLog.Section(title: "Library", lines: counts(statusCounts)),
            DiagnosticLog.Section(title: "Queue", lines: counts(jobCounts)),
        ]
    }
}
