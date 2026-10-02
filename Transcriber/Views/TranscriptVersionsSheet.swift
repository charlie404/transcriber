import SwiftUI
import TranscriberCore

/// Versions précédentes de la transcription, mises de côté à chaque retraitement, relance de
/// la diarisation ou restauration.
///
/// Retraiter effaçait sans retour le texte corrigé, les noms, les fusions et les scissions.
/// Restaurer est sans risque : la version en place est mise de côté à son tour, et se
/// restaure de la même façon.
struct TranscriptVersionsSheet: View {

    let recordingId: Int64
    /// Appelé après une restauration réussie, pour vider l'historique d'annulation.
    let onRestored: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var versions: [TranscriptSnapshot] = []
    @State private var chosen: String?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Restore a Previous Version").font(.title3.bold())
            Text(
                "Transcriber keeps the transcript it replaces each time you reprocess, re-run the diarization or restore. The version in place now is set aside in the same way, so restoring can be undone by restoring again."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            if versions.isEmpty {
                Text("No previous version is kept for this recording.")
                    .foregroundStyle(.secondary)
            } else {
                List(versions, selection: $chosen) { version in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(version.createdAt, format: .dateTime.day().month().year().hour().minute())
                            .fontWeight(.medium)
                        HStack(spacing: 6) {
                            Text("Passages: \(version.segmentCount)")
                            Text(verbatim: "·")
                            Text("Speakers: \(version.speakerCount)")
                            if version.hasManualEdits {
                                Text(verbatim: "·")
                                Text("Corrections: \(version.manualEditCount)")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .tag(version.id)
                }
                .frame(minHeight: 140, maxHeight: 240)
            }

            if let failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Restore") { restore() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen == nil)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            versions = model.previousTranscripts(of: recordingId)
            chosen = versions.first?.id
        }
    }

    private func restore() {
        guard let chosen else { return }
        do {
            // Le chemin du modèle d'application, pas une restauration propre au volet : il
            // réindexe aussi la recherche par le sens et réécrit la note de l'export
            // automatique, qui ne font pas partie de l'instantané.
            try model.restoreTranscriptSnapshot(recordingId: recordingId, snapshotId: chosen)
            onRestored()
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}
