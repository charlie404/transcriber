import SwiftUI
import TranscriberCore

/// REC-08 · Mode discret : tout se pilote depuis la barre des menus, sans ouvrir de fenêtre.
struct MenuBarView: View {

    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.isMenuBarRecording {
                Label(
                    "Recording · \(TranscriptExporter.timecode(model.menuBarElapsed, includeMilliseconds: false))",
                    systemImage: "record.circle.fill")
                    .foregroundStyle(.red)
                if let warning = model.menuBarWarning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Stop and Transcribe") {
                    Task { await model.stopMenuBarRecording() }
                }
            } else {
                Button("Record Microphone") {
                    Task { await model.startMenuBarRecording(sources: .microphoneOnly) }
                }
                .disabled(model.recorder.isRecording)
                Button("Record Microphone and System Audio") {
                    Task { await model.startMenuBarRecording(sources: .both) }
                }
                .disabled(model.recorder.isRecording)
            }

            Divider()

            Toggle("Start When a Call Begins", isOn: automaticBinding)
                .help(
                    "Transcriber watches for microphone use by another app and starts recording.")

            Divider()

            if model.activeJobCount > 0 {
                Label("\(model.activeJobCount) processing", systemImage: "hourglass")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.recordings.prefix(5)) { recording in
                Button(recording.title) {
                    model.selection = recording.id
                    openWindow(value: recording.id ?? -1)
                }
            }

            Divider()
            Button("Open Transcriber") {
                NSApp.activate(ignoringOtherApps: true)
                for window in NSApp.windows where window.canBecomeMain {
                    window.makeKeyAndOrderFront(nil)
                    break
                }
            }
            Button("Quit") { NSApp.terminate(nil) }
        }
        .padding(10)
        .frame(width: 260)
    }

    private var automaticBinding: Binding<Bool> {
        Binding(
            get: { model.settings.automaticCallRecording },
            set: { model.setAutomaticCallRecording($0) })
    }
}
