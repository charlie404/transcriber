import AppKit
import SwiftUI
import TranscriberCore

@main
struct TranscriberApp: App {

    @State private var model = AppModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .task {
                    // Les actions Raccourcis et le service du Finder passent par ce relais.
                    IntentBridge.shared.model = model
                    delegate.registerServices()
                }
                .preferredColorScheme(model.settings.theme.colorScheme)
                .frame(minWidth: 1000, minHeight: 640)
        }
        .commands { TranscriberCommands(model: model) }

        // UI-08 · Une fenêtre dédiée par enregistrement, pour travailler sur deux
        // documents côte à côte.
        WindowGroup("Transcript", for: Int64.self) { $recordingId in
            RecordingWindow(recordingId: recordingId)
                .environment(model)
                .preferredColorScheme(model.settings.theme.colorScheme)
                .frame(minWidth: 760, minHeight: 520)
        }

        // REC-08 · Mode discret : piloter l'enregistrement sans fenêtre.
        MenuBarExtra("Transcriber", systemImage: model.isMenuBarRecording ? "record.circle.fill" : "waveform") {
            MenuBarView().environment(model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
                .preferredColorScheme(model.settings.theme.colorScheme)
        }
    }
}

/// Menus et raccourcis clavier (EDI-04).
struct TranscriberCommands: Commands {

    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Import Files…") { model.presentImporter = true }
                .keyboardShortcut("o", modifiers: .command)
            Button("Import Folder…") { model.presentFolderImporter = true }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            Menu("Batch Export Selection") {
                ForEach(ExportFormat.allCases.filter { !$0.isBinary }) { format in
                    Button(format.displayName) { model.exportVisibleRecordings(format: format) }
                }
            }
        }

        CommandMenu("Playback") {
            Button("Play/Pause") { model.playbackCommand = .toggle }
                .keyboardShortcut(.space, modifiers: [])
            Button("Skip Back 3 Seconds") { model.playbackCommand = .skip(-3) }
                .keyboardShortcut(.leftArrow, modifiers: [.command])
            Button("Skip Forward 3 Seconds") { model.playbackCommand = .skip(3) }
                .keyboardShortcut(.rightArrow, modifiers: [.command])
            Divider()
            Button("Speed Up") { model.playbackCommand = .rate(true) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Slow Down") { model.playbackCommand = .rate(false) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
        }

        CommandGroup(after: .textEditing) {
            Button("Find and Replace…") { model.editorCommand = .findReplace }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(model.selection == nil)
            Button("Add Bookmark") { model.editorCommand = .addBookmark }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(model.selection == nil)
        }

        // Clé distincte du filtre d'état « Processing » de la bibliothèque : ici le mot
        // nomme un menu d'actions, pas un état, et les deux ne se traduisent pas pareil.
        CommandMenu(
            Text(
                String(
                    localized: "menu.processing", defaultValue: "Processing",
                    comment: "Title of the menu bar menu holding the processing commands (Start Transcription, Reprocess, Cancel All). It names a menu of actions, not a state: it is a noun heading, never \"being processed\"."))
        ) {
            Button("Start Transcription") {
                if let recording = model.recording(id: model.selection) { model.enqueue(recording) }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(model.selection == nil)

            Button("Re-run Diarization Only") {
                if let id = model.selection {
                    model.rediarize(recordingId: id, options: model.settings.processingOptions.diarization)
                }
            }
            .disabled(model.selection == nil)

            Button("Compare Two Models…") { model.editorCommand = .compareModels }
                .disabled(model.selection == nil)
            Divider()
            Button("Record from Microphone") { model.sidebarSelection = .recorder }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Import from a URL…") { model.presentStreamImport = true }
            Divider()
            Button("Cancel All") { model.cancelAll() }
        }
    }
}


/// Enregistre le fournisseur de services macOS au lancement (IMP-10, IMP-11).
final class AppDelegate: NSObject, NSApplicationDelegate {

    private let serviceProvider = TranscriberService()

    func registerServices() {
        NSApp.servicesProvider = serviceProvider
        NSUpdateDynamicServices()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
