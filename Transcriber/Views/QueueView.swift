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
                    ProgressView(value: progress.overall)
                    HStack(spacing: 6) {
                        Text(stepLabel(progress.step))
                        if let remaining = progress.estimatedRemaining, remaining > 1 {
                            Text("· about \(Int(remaining / 60)) min left")
                        }
                        Spacer()
                        Text("\(Int(progress.overall * 100))%").monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                case .failed(let message):
                    Text(message).font(.caption).foregroundStyle(.orange).lineLimit(2)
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

    private func stepLabel(_ step: PipelineProgress.Step) -> String {
        switch step {
        case .preparing: return String(localized: "Preparing")
        case .extracting: return String(localized: "Extracting Audio")
        case .diarizing: return String(localized: "Diarizing")
        case .transcribing: return String(localized: "Transcribing")
        case .merging: return String(localized: "Merging")
        case .finishing: return String(localized: "Finishing")
        }
    }
}
