import AppKit
import Foundation
import Observation
import TranscriberCore

/// Installe la commande `transcriber` dans `/usr/local/bin` (D7-01).
///
/// La commande voyage dans le bundle (`Contents/MacOS/transcriber-cli`) ; sans cette action,
/// la section Ligne de commande des réglages et de l'aide promettait un outil que
/// `command -v transcriber` ne trouvait pas. Ce qui est posé est un script qui passe la main
/// au binaire embarqué (voir `CommandLineTool`), écrit avec les droits d'administrateur
/// quand le dossier les exige : macOS les demande lui-même, Transcriber ne voit jamais le mot
/// de passe.
@MainActor
@Observable
final class CommandLineInstaller {

    static let shared = CommandLineInstaller()

    private(set) var state: CommandLineTool.State = .notInstalled

    let applicationURL = Bundle.main.bundleURL

    var embeddedExecutable: URL {
        CommandLineTool.embeddedExecutable(inApplication: applicationURL)
    }

    /// Faux pour une application compilée sans la commande, ce que `project.yml` ne fait
    /// pas : mieux vaut le dire que poser un script qui ne trouverait rien.
    var isEmbedded: Bool {
        FileManager.default.isExecutableFile(atPath: embeddedExecutable.path)
    }

    var refusal: CommandLineTool.Refusal? {
        CommandLineTool.installRefusal(forApplication: applicationURL)
    }

    /// Vrai quand `/usr/local/bin/transcriber` ouvre cette copie de l'application.
    var opensThisCopy: Bool { state == .installed || state == .outdated }

    /// Ce qu'un retrait enlèverait : seulement ce que Transcriber a posé.
    var canUninstall: Bool {
        switch state {
        case .installed, .outdated, .otherCopy: return true
        case .notInstalled, .foreign: return false
        }
    }

    func refresh() {
        state = CommandLineTool.state(expectedExecutable: embeddedExecutable)
    }

    /// Chemin à donner à un agent : la commande installée quand elle ouvre cette copie, sinon
    /// le binaire embarqué. Toujours un chemin complet : une application lancée par le
    /// Finder ne connaît pas `/usr/local/bin` dans son `PATH`.
    var executableForAgents: String {
        opensThisCopy ? CommandLineTool.installURL.path : embeddedExecutable.path
    }

    func mcpCommand(workspace: URL) -> String {
        CommandLineTool.mcpCommand(executable: executableForAgents, workspace: workspace)
    }

    func mcpConfiguration(workspace: URL) -> String {
        CommandLineTool.mcpConfiguration(executable: executableForAgents, workspace: workspace)
    }

    // MARK: - Installation et retrait

    enum Outcome {
        case done
        case cancelled
        case failed(String)
    }

    private func install() -> Outcome {
        let script = CommandLineTool.launcherScript(executable: embeddedExecutable)
        let destination = CommandLineTool.installURL
        let directory = destination.deletingLastPathComponent()
        let manager = FileManager.default

        // Un dossier ouvert en écriture (certains Mac où Homebrew l'a repris à son compte) se
        // passe de mot de passe.
        if manager.isWritableFile(atPath: directory.path) {
            do {
                if (try? manager.destinationOfSymbolicLink(atPath: destination.path)) != nil
                    || manager.fileExists(atPath: destination.path)
                {
                    try manager.removeItem(at: destination)
                }
                try script.write(to: destination, atomically: true, encoding: .utf8)
                try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
                return .done
            } catch {
                AppLog.commandLine.error(
                    "Direct installation failed: \(error.localizedDescription, privacy: .public)")
            }
        }

        // Le script part d'un fichier temporaire : le passer dans la commande du shell
        // demanderait une seconde couche de citation, pour rien.
        let staged = manager.temporaryDirectory
            .appendingPathComponent("transcriber-\(UUID().uuidString)")
        do {
            try script.write(to: staged, atomically: true, encoding: .utf8)
        } catch {
            return .failed(error.localizedDescription)
        }
        defer { try? manager.removeItem(at: staged) }
        return runPrivileged(
            CommandLineTool.privilegedInstallCommand(staged: staged, destination: destination),
            prompt: String(
                localized:
                    "Transcriber wants to install the transcriber command in /usr/local/bin."))
    }

    private func uninstall() -> Outcome {
        let destination = CommandLineTool.installURL
        let manager = FileManager.default
        if manager.isWritableFile(atPath: destination.deletingLastPathComponent().path) {
            do {
                try manager.removeItem(at: destination)
                return .done
            } catch {
                AppLog.commandLine.error(
                    "Direct removal failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        return runPrivileged(
            CommandLineTool.privilegedRemoveCommand(destination: destination),
            prompt: String(
                localized:
                    "Transcriber wants to remove the transcriber command from /usr/local/bin."))
    }

    /// Commande du shell exécutée avec les droits d'administrateur, après la demande standard
    /// de macOS. Annuler cette demande n'est pas une erreur.
    ///
    /// L'appel bloque le fil principal tant que la demande de mot de passe est ouverte, et
    /// c'est voulu. `NSAppleScript` n'est utilisable que depuis le fil principal ; passer par
    /// `osascript` dans un sous-processus libérerait l'interface, mais la demande de macOS
    /// afficherait alors « osascript veut apporter des modifications » au lieu du nom de
    /// Transcriber, ce qui ressemble à une demande d'origine inconnue. La demande est modale
    /// de toute façon : l'utilisateur n'a rien d'autre à faire pendant ce temps.
    private func runPrivileged(_ command: String, prompt: String) -> Outcome {
        let source =
            "do shell script \(CommandLineTool.appleScriptLiteral(command)) "
            + "with prompt \(CommandLineTool.appleScriptLiteral(prompt)) "
            + "with administrator privileges"
        guard let script = NSAppleScript(source: source) else {
            return .failed(String(localized: "The installation could not be started."))
        }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        guard let error else { return .done }
        if (error[NSAppleScript.errorNumber] as? Int) == -128 { return .cancelled }
        let message =
            error[NSAppleScript.errorMessage] as? String
            ?? String(localized: "The installation could not be completed.")
        AppLog.commandLine.error("Privileged command failed: \(message, privacy: .public)")
        return .failed(message)
    }

    // MARK: - Gestes de l'utilisateur

    /// Transcriber ▸ Installer l'outil en ligne de commande…, et le bouton des réglages.
    func installWithConfirmation() async {
        refresh()
        if let refusal {
            await SupportAlert.inform(
                String(localized: "Move Transcriber to the Applications Folder First"),
                refusalMessage(refusal), style: .warning)
            return
        }
        guard isEmbedded else {
            await SupportAlert.inform(
                String(localized: "The Command Line Tool Is Missing"),
                String(
                    localized:
                        "This copy of Transcriber does not contain the command line tool. Download Transcriber again, then try again."
                ), style: .warning)
            return
        }

        switch state {
        case .installed:
            await SupportAlert.inform(
                String(localized: "The transcriber Command Is Already Installed"),
                String(
                    localized:
                        "/usr/local/bin/transcriber opens the tool inside this copy of Transcriber. Open Terminal and type “transcriber help” to see what it does."
                ))
            return
        case .foreign:
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Replace the Existing transcriber Command?")
            alert.informativeText = String(
                localized:
                    "A file named transcriber, which Transcriber did not install, is already in /usr/local/bin. It will be deleted and replaced by a command that opens the tool inside this copy of Transcriber. Your library and your settings are not affected."
            )
            // Le bouton supprime un fichier que Transcriber n'a pas posé : il s'affiche comme
            // une action destructive, comme « Remove Command ».
            alert.addButton(withTitle: String(localized: "Replace the Command"))
                .hasDestructiveAction = true
            alert.addButton(withTitle: String(localized: "Cancel"))
            guard await SupportAlert.present(alert) == .alertFirstButtonReturn else { return }
        case .notInstalled, .outdated, .otherCopy:
            break
        }

        let outcome = install()
        refresh()
        switch outcome {
        case .done where opensThisCopy:
            AppLog.commandLine.notice("Command line tool installed")
            await SupportAlert.inform(
                String(localized: "The transcriber Command Is Installed"),
                String(
                    localized:
                        "Open a new Terminal window and type “transcriber help” to see what it does. To connect an agent, Settings ▸ Automation gives the command and the configuration to copy."
                ))
        case .done:
            await SupportAlert.inform(
                String(localized: "The transcriber Command Could Not Be Installed"),
                String(localized: "The installation could not be completed."), style: .warning)
        case .cancelled:
            break
        case .failed(let message):
            await SupportAlert.inform(
                String(localized: "The transcriber Command Could Not Be Installed"), message,
                style: .warning)
        }
    }

    /// Retrait, après avoir dit ce qui cessera de marcher et ce qui reste.
    func uninstallWithConfirmation() async {
        refresh()
        guard canUninstall else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Remove the transcriber Command?")
        alert.informativeText = String(
            localized:
                "The transcriber command will no longer work in Terminal, and agents set up with /usr/local/bin/transcriber will no longer reach your library. Transcriber, your library and your settings are kept, and you can install the command again at any time."
        )
        alert.addButton(withTitle: String(localized: "Remove Command")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard await SupportAlert.present(alert) == .alertFirstButtonReturn else { return }

        let outcome = uninstall()
        refresh()
        switch outcome {
        case .done:
            AppLog.commandLine.notice("Command line tool removed")
        case .cancelled:
            break
        case .failed(let message):
            await SupportAlert.inform(
                String(localized: "The transcriber Command Could Not Be Removed"), message,
                style: .warning)
        }
    }

    func refusalMessage(_ refusal: CommandLineTool.Refusal) -> String {
        switch refusal {
        case .translocated:
            return String(
                localized:
                    "macOS is running Transcriber from a temporary copy because it has not been moved since it was downloaded. Move it to the Applications folder, open it again, then install the command."
            )
        case .readOnlyVolume:
            return String(
                localized:
                    "Transcriber is running from its disk image. Copy it to the Applications folder, open it from there, then install the command."
            )
        }
    }
}
