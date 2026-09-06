import SwiftUI
import TranscriberCore

/// UI-08 · Fenêtre autonome pour un enregistrement, ouverte depuis la bibliothèque.
struct RecordingWindow: View {

    let recordingId: Int64?
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let recordingId, model.recording(id: recordingId) != nil {
                RecordingDetailView(recordingId: recordingId)
            } else {
                ContentUnavailableView(
                    "Recording Not Found", systemImage: "waveform.slash",
                    description: Text("It may have been deleted from the library."))
            }
        }
        .navigationTitle(model.recording(id: recordingId)?.title ?? String(localized: "Transcription"))
    }
}
