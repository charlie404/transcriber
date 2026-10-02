import SwiftUI
import TranscriberCore

/// File d'attente visible, réordonnable et annulable (UI-03).
struct QueueView: View {

    @Environment(AppModel.self) private var model
    @State private var selection: Set<Int64> = []

    var body: some View {
        VStack(spacing: 0) {
            if model.jobs.isEmpty {
                ContentUnavailableView(
                    "Queue Is Empty", systemImage: "list.bullet",
                    description: Text("Files being processed appear here."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selection) {
                    ForEach(model.jobs) { job in
                        JobRow(job: job)
                            .tag(job.recordingId)
                            .contextMenu { contextMenu(for: job) }
                    }
                    .onMove { indices, destination in
                        guard let index = indices.first else { return }
                        model.moveJob(model.jobs[index].recordingId, to: destination)
                    }
                }
                // Rien n'est détruit ici : annuler retire de la file, le fichier et le travail
                // déjà fait restent en base. La confirmation de la bibliothèque serait de trop.
                .onDeleteCommand { model.cancel(recordingIds: orderedSelection()) }
                .onKeyPress(.deleteForward) {
                    guard !selection.isEmpty else { return .ignored }
                    model.cancel(recordingIds: orderedSelection())
                    return .handled
                }
                .onChange(of: model.jobs.map(\.recordingId)) { _, ids in
                    selection = RecordingSelection.pruned(selection, keeping: ids)
                }
            }
        }
        .navigationTitle("Queue")
        .toolbar {
            ToolbarItem {
                Button("Clear Finished") { model.clearFinishedJobs() }
                    .disabled(!model.jobs.contains { $0.state.isFinished })
            }
            ToolbarItem {
                Button("Cancel All") { model.cancelAll() }
                    .disabled(model.activeJobCount == 0)
            }
        }
    }

    @ViewBuilder
    private func contextMenu(for job: JobItem) -> some View {
        let targets = RecordingSelection.targets(
            clicked: job.recordingId, selection: selection,
            visibleOrder: model.jobs.map(\.recordingId))
        if targets.contains(where: { id in
            model.jobs.first { $0.recordingId == id }.map { !$0.state.isFinished } ?? false
        }) {
            Button("Cancel") { model.cancel(recordingIds: targets) }
        }
        // Une seule fenêtre de détail : ouvrir un lot n'aurait pas de destination.
        if targets.count == 1 {
            Button("Open") {
                model.selection = job.recordingId
                model.sidebarSelection = .library
            }
            // Le message de la rangée n'est pas sélectionnable (voir `FailureLine`).
            if case .failed(let message) = job.state {
                Button("Copy Error Message") { FailureLine.copy(message) }
            }
        }
    }

    private func orderedSelection() -> [Int64] {
        RecordingSelection.ordered(selection, following: model.jobs.map(\.recordingId))
    }
}

struct JobRow: View {

    let job: JobItem

    var body: some View {
        HStack(spacing: 12) {
            icon
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 4) {
                Text(job.title)
                switch job.state {
                case .running(let progress):
                    let shown = ProgressPresentation(progress)
                    PipelineProgressBar(presentation: shown)
                    HStack(spacing: 6) {
                        Text(ProgressText.caption(shown))
                        if let remaining = ProgressText.remaining(shown.remaining) {
                            Text(verbatim: "· \(remaining)")
                        }
                        Spacer()
                        if let percent = shown.percent {
                            Text("\(percent)%").monospacedDigit()
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                case .failed(let message):
                    FailureLine(message: message)
                case .waiting:
                    Text("Waiting").font(.caption).foregroundStyle(.secondary)
                case .done:
                    Text("Done").font(.caption).foregroundStyle(.secondary)
                case .cancelled:
                    Text("Canceled").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var icon: some View {
        switch job.state {
        case .waiting: Image(systemName: "clock")
        case .running: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .cancelled: Image(systemName: "slash.circle").foregroundStyle(.secondary)
        }
    }
}

/// Raison d'un échec, avec l'accès aux réglages quand c'est un modèle qui manque.
///
/// Sans accord de téléchargement, un modèle absent fait échouer le traitement avant toute
/// extraction : le message nomme le modèle, le bouton mène là où on le télécharge.
struct FailureLine: View {

    @Environment(\.openSettings) private var openSettings

    let message: String
    /// Texte sélectionnable, pour un volet de détail seulement. Dans une rangée de
    /// `List(selection:)`, un texte sélectionnable prend le clic pour y poser le curseur : le
    /// message, l'essentiel de la hauteur d'une rangée en échec, ne sélectionnait plus la
    /// rangée et ne laissait plus partir le glisser de la file. C'est le piège de `.onDrag`
    /// décrit dans CLAUDE.md : la zone morte épouse le texte. Les rangées proposent « Copier
    /// le message d'erreur » dans leur menu contextuel.
    var selectable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if selectable {
                text.textSelection(.enabled)
            } else {
                text
            }
            if ModelCatalog.isMissingModelFailure(message) {
                // `SettingsLink` rouvre le dernier onglet consulté : l'utilisateur devait
                // ensuite trouver seul celui où l'on télécharge le modèle.
                Button("Open Settings") {
                    SettingsPane.select(.models)
                    openSettings()
                }
                .controlSize(.small)
            }
        }
    }

    private var text: some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(.orange)
            // Trois lignes dans une rangée de liste ; le volet de détail, seul à rendre le
            // message sélectionnable, le montre entier (FFmpeg absent, modèle manquant…).
            .lineLimit(selectable ? nil : 3)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func copy(_ message: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message, forType: .string)
    }
}
