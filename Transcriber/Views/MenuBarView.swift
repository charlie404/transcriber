import SwiftUI
import TranscriberCore

/// REC-08 · Mode discret : tout se pilote depuis la barre des menus, sans ouvrir de fenêtre.
struct MenuBarView: View {

    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            captureSection

            Divider()

            Toggle("Start When a Call Begins", isOn: automaticBinding)
                .disabled(MicrophoneActivityMonitor.availability != .available)
                .help(
                    "Recording starts when another app has been using the microphone for a few seconds, and stops when the call ends.")
            if model.settings.automaticCallRecording || MicrophoneActivityMonitor.availability != .available {
                if let limitation = model.callRecordingLimitation {
                    note(limitation, systemImage: "exclamationmark.triangle", color: .orange)
                }
            }
            if model.settings.automaticCallRecording {
                note(
                    String(localized: "Tell the other participants that the call is recorded."),
                    systemImage: "person.2", color: .secondary)
            }

            Divider()

            processingSection
            ForEach(model.recordings.prefix(5)) { recording in
                Button(recording.title) {
                    model.selection = recording.id
                    openWindow(value: recording.id ?? -1)
                }
            }

            Divider()
            Button("Open Transcriber") {
                if IntentBridge.shared.openMainWindow == nil {
                    let openWindow = openWindow
                    IntentBridge.shared.openMainWindow = { openWindow(id: MainWindow.id) }
                }
                IntentBridge.shared.showMainWindow()
            }
            Button("Quit") { NSApp.terminate(nil) }
        }
        .padding(10)
        .frame(width: 280)
    }

    @ViewBuilder
    private var captureSection: some View {
        if model.isMenuBarRecording {
            Label(
                "Recording · \(TranscriptExporter.timecode(model.menuBarElapsed, includeMilliseconds: false))",
                systemImage: "record.circle.fill"
            )
            .foregroundStyle(.red)
            if model.menuBarStartedByCall {
                Text("Started by a call. It stops when the call ends.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = model.menuBarFallbackNote {
                self.note(note, systemImage: "mic", color: .orange)
            }
            // Disque plein ou écriture impossible : plus rien n'arrive dans le fichier, l'arrêt
            // est la seule issue qui garde ce qui a été capté.
            if let warning = model.menuBarWarning {
                self.note(
                    warning, systemImage: "exclamationmark.triangle",
                    color: model.menuBarMustStop ? .red : .orange)
            }
            Button("Stop and Transcribe") {
                Task { await model.stopMenuBarRecording(transcribe: true) }
            }
            .keyboardShortcut(model.menuBarMustStop ? .defaultAction : nil)
        } else if model.isMenuBarStopping {
            Label("Finishing the recording…", systemImage: "hourglass")
                .foregroundStyle(.secondary)
        } else if model.recorder.isRecording {
            Text("A recording started from the window is running.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Button("Record Microphone") {
                Task { await model.startMenuBarRecording(sources: .microphoneOnly) }
            }
            .disabled(model.isRecordingAnywhere || model.isMovingWorkspace)
            Button("Record Microphone and System Audio") {
                Task { await model.startMenuBarRecording(sources: .both) }
            }
            .disabled(model.isRecordingAnywhere || model.isMovingWorkspace)
            if model.isMovingWorkspace {
                note(AppModel.workspaceMoveInProgressMessage, systemImage: "shippingbox", color: .secondary)
            }
        }
        // L'échec d'un démarrage s'affichait dans une alerte de la fenêtre principale, que
        // personne ne voit en mode discret : le menu restait inchangé, sans explication.
        if let error = model.menuBarError {
            note(error, systemImage: "xmark.octagon", color: .red)
        }
    }

    /// Même présentation que la file et la bibliothèque (`ProgressPresentation`) : le menu
    /// affichait « Préparation » sous une barre vide pendant un téléchargement de modèles que
    /// les autres surfaces nommaient, et ne donnait ni pourcentage ni temps restant.
    @ViewBuilder
    private var processingSection: some View {
        if let running = model.jobs.first(where: { if case .running = $0.state { true } else { false } }),
            case .running(let progress) = running.state
        {
            let shown = ProgressPresentation(progress)
            VStack(alignment: .leading, spacing: 3) {
                Text(running.title).lineLimit(1).truncationMode(.middle)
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
            }
        }
        if model.activeJobCount > 1 {
            Label("\(model.activeJobCount) processing", systemImage: "hourglass")
                .foregroundStyle(.secondary)
        }
    }

    private func note(_ text: String, systemImage: String, color: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var automaticBinding: Binding<Bool> {
        Binding(
            get: { model.settings.automaticCallRecording },
            set: { model.requestAutomaticCallRecording($0) })
    }
}
