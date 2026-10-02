import AppKit
import SwiftUI
import TranscriberCore

/// Réglages ▸ Général ▸ Mises à jour (D8-09). L'inventaire des connexions renvoie à cette
/// section sous ce nom (`NetworkDisclosure`, sortie « updates »).
struct UpdatesSettingsSection: View {

    private var updater: UpdaterController { .shared }

    var body: some View {
        Section("Updates") {
            // Sans Sparkle démarré (compilation Debug), rien ne doit pouvoir écrire ces
            // réglages : ils sont partagés avec la copie installée.
            Toggle(
                "Check for Updates Automatically",
                isOn: Binding(
                    get: { updater.automaticallyChecksForUpdates },
                    set: { updater.setAutomaticallyChecksForUpdates($0) }))
            .disabled(!updater.isActive)
            Toggle(
                "Download and Install Updates Automatically",
                isOn: Binding(
                    get: { updater.automaticallyDownloadsUpdates },
                    set: { updater.setAutomaticallyDownloadsUpdates($0) })
            )
            .disabled(!updater.isActive || !updater.allowsAutomaticUpdates)

            HStack {
                Group {
                    if let date = updater.lastUpdateCheckDate {
                        Text("Last checked \(date, format: .relative(presentation: .named))")
                    } else {
                        Text("Never checked")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
                Button("Check Now") { updater.checkForUpdates() }
                    .disabled(!updater.isActive || !updater.canCheckForUpdates)
            }

            Text(
                "The check reads the list of versions on charlie404.github.io and sends no identifier. A new version is installed only after you accept it, unless you allow it above."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            if updater.relaunchWaitsForRecording {
                Label(
                    "An update is ready. Transcriber restarts to install it when the recording ends.",
                    systemImage: "arrow.down.circle"
                )
                .font(.caption)
            }

            #if DEBUG
            Text(verbatim: "Development build: Sparkle is not started, nothing is checked.")
                .font(.caption)
                .foregroundStyle(.orange)
            #endif
        }
    }
}

/// Réglages ▸ Automatisation : commande `transcriber` et serveur MCP (D7-01, D7-02).
///
/// Remplace l'ancienne section « Serveur MCP », dont le bouton copiait une commande que rien
/// n'installait, avec un chemin d'espace de travail non cité.
struct CommandLineSettingsSections: View {

    @Environment(AppModel.self) private var model
    @State private var copied: Copied?

    private var installer: CommandLineInstaller { .shared }

    private enum Copied {
        case command
        case configuration
    }

    var body: some View {
        Section("Command Line Tool") {
            statusRow

            Text(
                "The transcriber command runs the tool embedded in Transcriber, for batch work and for agents. It is installed in /usr/local/bin, for which macOS asks for an administrator password."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            if let refusal = installer.refusal {
                Text(installer.refusalMessage(refusal))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                switch installer.state {
                case .installed:
                    EmptyView()
                case .outdated, .otherCopy:
                    Button("Update…") { Task { await installer.installWithConfirmation() } }
                        .disabled(installer.refusal != nil)
                case .notInstalled, .foreign:
                    Button("Install…") { Task { await installer.installWithConfirmation() } }
                        .disabled(installer.refusal != nil)
                }
                if installer.canUninstall {
                    Button("Uninstall…") {
                        Task { await installer.uninstallWithConfirmation() }
                    }
                }
                Spacer()
            }
        }

        Section("MCP Server") {
            Text(
                "The “transcriber mcp” command exposes the library to a local agent, over JSON-RPC on standard input and output. No network socket is opened."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Text(verbatim: installer.mcpCommand(workspace: model.workspace.root))
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Copy the Command") {
                    copy(installer.mcpCommand(workspace: model.workspace.root), as: .command)
                }
                Button("Copy the JSON Configuration") {
                    copy(installer.mcpConfiguration(workspace: model.workspace.root), as: .configuration)
                }
                if copied != nil {
                    Label("Copied", systemImage: "checkmark")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Group {
                if installer.opensThisCopy {
                    Text(
                        "Both point to /usr/local/bin/transcriber and to the current workspace. The configuration suits agents that read a JSON file listing their servers."
                    )
                } else {
                    Text(
                        "Without the installed command, both point to the tool inside this copy of Transcriber: install the command, or copy them again if you move the application."
                    )
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .task { installer.refresh() }
    }

    @ViewBuilder
    private var statusRow: some View {
        switch installer.state {
        case .installed:
            Label(
                "Installed: /usr/local/bin/transcriber opens this copy of Transcriber.",
                systemImage: "checkmark.circle.fill"
            )
            .foregroundStyle(.green)
        case .outdated:
            Label(
                "Installed, from an earlier version of Transcriber. Update it to get the current command.",
                systemImage: "arrow.triangle.2.circlepath"
            )
            .foregroundStyle(.orange)
        case .otherCopy(let path):
            Label(
                "/usr/local/bin/transcriber opens another copy of Transcriber (\(path)). Update it to use this one.",
                systemImage: "arrow.triangle.branch"
            )
            .foregroundStyle(.orange)
        case .foreign:
            Label(
                "A file named transcriber, which Transcriber did not install, is in /usr/local/bin.",
                systemImage: "exclamationmark.triangle"
            )
            .foregroundStyle(.orange)
        case .notInstalled:
            Label("Not installed.", systemImage: "terminal")
                .foregroundStyle(.secondary)
        }
    }

    private func copy(_ text: String, as kind: Copied) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = kind
        Task {
            try? await Task.sleep(for: .seconds(2))
            if copied == kind { copied = nil }
        }
    }
}
