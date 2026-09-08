import AppKit
import SwiftUI
import UserNotifications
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
                // `alignment: .leading` porte la correction, et rien d'autre. Un cadre
                // souple CENTRE son enfant dès que celui-ci dépasse la place offerte : une
                // fenêtre plus étroite que ce cadre décale donc tout le contenu de la moitié
                // du dépassement, et ce décalage mange le retrait de tête de la barre
                // latérale, dont la pilule de sélection et le bandeau du bas viennent coller
                // au bord. Rien n'est comprimé ni tronqué, tout est translaté : la colonne
                // garde ses 280 points dans les cas fautifs comme dans les autres, ce qui
                // explique qu'aucun réglage de largeur de colonne n'y change quoi que ce soit.
                // Avec `.leading`, le débordement part du côté du volet de détail, qui sait se
                // replier.
                //
                // Le piège est que le défaut est graduel, jamais binaire : la marge vaut la
                // moitié du dépassement en moins. Mesures à `ideal: 280`, marge pleine à
                // 18 points : fenêtre 1120 et 1140 donnent 0, 1150 donne 5, 1160 donne 10.
                // Une demi-marge ressemble à s'y méprendre à une marge correcte sur une
                // capture d'écran, et relever le plancher DÉPLACE le seuil sans le supprimer.
                // Avec l'alignement en place, la marge reste pleine à toutes les largeurs.
                .frame(minWidth: 1180, minHeight: 620, alignment: .leading)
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

        // AID-01 · Fenêtre unique : ouvrir l'aide deux fois ramènerait la même au premier plan
        // plutôt que d'empiler des copies du même sommaire.
        Window("Transcriber Help", id: HelpWindow.id) {
            HelpView()
                .preferredColorScheme(model.settings.theme.colorScheme)
        }
        .defaultSize(width: 900, height: 640)
    }
}

/// Identifiant de la fenêtre d'aide, partagé par la scène et par ce qui l'ouvre.
enum HelpWindow {
    static let id = "help"
}

/// Menus et raccourcis clavier (EDI-04).
struct TranscriberCommands: Commands {

    let model: AppModel

    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // L'entrée « Aide Transcriber » que macOS place ici par défaut cherche un livret
        // Apple Help absent du bundle et n'ouvre donc rien : on la remplace.
        CommandGroup(replacing: .help) {
            Button("Transcriber Help") { openWindow(id: HelpWindow.id) }
                .keyboardShortcut("?", modifiers: .command)
        }

        CommandGroup(replacing: .newItem) {
            Button("Import Files…") { model.importTarget = .files }
                .keyboardShortcut("o", modifiers: .command)
            Button("Import Folder…") { model.importTarget = .folders }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            Menu("Export Selection") {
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
                .disabled(!model.settings.allowStreamImport)
            Divider()
            Button("Cancel All") { model.cancelAll() }
        }
    }
}


/// Enregistre le fournisseur de services macOS au lancement (IMP-10, IMP-11).
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {

    private let serviceProvider = TranscriberService()

    func registerServices() {
        NSApp.servicesProvider = serviceProvider
        NSUpdateDynamicServices()
        // Sans délégué, une notification cliquée ne fait rien, et aucune bannière ne
        // s'affiche tant que l'application est au premier plan : la fin d'un traitement
        // passait donc inaperçue au moment précis où l'utilisateur attend devant l'écran.
        UNUserNotificationCenter.current().delegate = self
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        guard let id = info["recordingId"] as? Int64 ?? (info["recordingId"] as? NSNumber)?.int64Value
        else { return }
        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
            IntentBridge.shared.model?.revealRecording(id: id)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Une capture en cours est refermée avant de quitter, sans quoi l'enregistrement se
    /// perdrait : le fichier reste ouvert, sans ligne en base pour le signaler.
    ///
    /// `terminateLater` est la seule réponse possible, l'arrêt de la capture étant
    /// asynchrone (vidage de la file de blocs, fermeture du fichier).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = IntentBridge.shared.model, model.isRecordingAnywhere else {
            return .terminateNow
        }
        Task { @MainActor in
            await model.finishRecordingBeforeQuitting()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
