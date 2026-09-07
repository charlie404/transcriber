import SwiftUI
import TranscriberCore

/// État du téléchargeur yt-dlp et actions qui s'y rapportent (IMP-09).
///
/// Partagée par les réglages et la feuille d'import : l'utilisateur qui bute sur un import
/// doit pouvoir régler le problème là où il le rencontre, sans avoir à trouver le réglage.
struct DownloaderStatusView: View {

    @Environment(AppModel.self) private var model

    /// Vraie dans la feuille d'import, où l'invite d'installation est déjà donnée autour.
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let install = model.downloaderInstall {
                installationProgress(install)
            } else if let tool = model.downloader {
                installed(tool)
            } else if model.isCheckingDownloader {
                ProgressView().controlSize(.small)
            } else {
                missing
            }

            if let error = model.downloaderError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { model.refreshDownloader() }
    }

    // MARK: - Cas

    private var missing: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !compact {
                Text(StreamImporter.installationHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Install yt-dlp") { model.installDownloader() }
                Text("About 40 MB, downloaded from the yt-dlp project.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func installed(_ tool: YtDlp.Installation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(description(of: tool))
            } icon: {
                Image(systemName: tool.isStale() ? "exclamationmark.triangle" : "checkmark.circle")
                    .foregroundStyle(tool.isStale() ? .orange : .green)
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)

            if tool.isStale() {
                // Dit avant l'échec ce que l'utilisateur découvrait autrement par un refus du
                // site, dont rien n'indiquait qu'il venait de l'âge du téléchargeur.
                Text(
                    "Sites regularly stop working with copies older than \(YtDlp.staleAfterDays) days."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            switch tool.origin {
            case .managed:
                HStack {
                    Button(tool.isStale() ? "Update yt-dlp" : "Check for Updates") {
                        model.installDownloader()
                    }
                    Button("Remove") { model.removeManagedDownloader() }
                }
            case .external:
                // L'application n'écrit rien hors de son espace de travail : un exemplaire
                // posé par un gestionnaire de paquets se met à jour par ce gestionnaire, pas
                // en écrasant ses fichiers dans notre dos.
                if let command = tool.manualUpdateCommand {
                    HStack {
                        Text("This copy is yours to update: \(command)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(command, forType: .string)
                        }
                        .controlSize(.small)
                    }
                }
                Button("Install a Copy Transcriber Keeps Updated") { model.installDownloader() }
                    .controlSize(.small)
            }
        }
    }

    private func installationProgress(_ install: AppModel.DownloaderInstallState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let fraction = install.fraction {
                ProgressView(value: fraction) { Text(install.label) }
            } else {
                ProgressView { Text(install.label) }
                    .progressViewStyle(.linear)
            }
        }
        .font(.caption)
    }

    private func description(of tool: YtDlp.Installation) -> String {
        let version = tool.version ?? String(localized: "unknown version")
        switch tool.origin {
        case .managed:
            return String(localized: "yt-dlp \(version), installed by Transcriber")
        case .external:
            return String(localized: "yt-dlp \(version), installed by you at \(tool.url.path)")
        }
    }
}
