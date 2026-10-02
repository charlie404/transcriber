import AppKit
import SwiftUI
import UserNotifications
import TranscriberCore

@main
struct TranscriberApp: App {

    @State private var model: AppModel
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    /// Sparkle planifie ses vérifications depuis ce contrôleur : il doit exister dès le
    /// lancement et vivre autant que l'application.
    private let updater = UpdaterController.shared

    init() {
        let model = AppModel()
        _model = State(initialValue: model)
        // Les actions Raccourcis, le service du Finder et « Ouvrir avec » passent par ce
        // relais. Il était posé à l'apparition de la fenêtre : une action lancée application
        // fermée, ou sans fenêtre, tombait sur « L'app n'est pas prête ».
        IntentBridge.shared.model = model
    }

    var body: some Scene {
        WindowGroup(id: MainWindow.id) {
            // L'accueil lit le modèle : il se pose sous l'environnement qui le fournit.
            MainWindowRoot()
                .welcomeAtFirstLaunch()
                .environment(model)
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
        // Taille d'ouverture où barre latérale, liste, texte et inspecteur tiennent sans rien
        // rogner (mesuré : rogné à 1 180, 1 280 et 1 360 points, entier à 1 440). Le plancher
        // ci-dessus ne bouge pas : le relever aggraverait le décalage de la barre latérale
        // dès que la fenêtre passe dessous.
        .defaultSize(width: 1440, height: 900)
        .commands {
            TranscriberCommands(model: model)
            SupportCommands(model: model)
        }

        // UI-08 · Une fenêtre dédiée par enregistrement, pour travailler sur deux
        // documents côte à côte.
        WindowGroup("Transcript", for: Int64.self) { $recordingId in
            RecordingWindow(recordingId: recordingId)
                .workspaceMoveVeil(model.isMovingWorkspace)
                .environment(model)
                .preferredColorScheme(model.settings.theme.colorScheme)
                .frame(minWidth: 760, minHeight: 520)
        }

        // REC-08 · Mode discret : piloter l'enregistrement sans fenêtre. L'icône se retire
        // depuis les réglages ; l'enregistrement des appels se règle aussi là, pour rester
        // accessible quand l'icône est masquée.
        //
        // Une capture de barre des menus garde l'icône tant qu'elle tourne : la masquer
        // retirait le seul bouton qui l'arrête, et l'enregistrement continuait sans trace
        // visible. Une capture lancée par un appel fait donc apparaître l'icône d'enregistrement
        // même quand elle est masquée.
        MenuBarExtra(
            "Transcriber",
            systemImage: model.isRecordingAnywhere ? "record.circle.fill" : "waveform",
            isInserted: Binding(
                get: { model.settings.showMenuBarExtra || model.isMenuBarCaptureActive },
                // SwiftUI rappelle ce setter au lancement, sans geste de l'utilisateur, avec la
                // valeur déjà en place : l'assigner écrivait le réglage dans les préférences à
                // chaque lancement. Seul un vrai changement (icône retirée à la souris) l'écrit.
                set: { inserted in
                    let shown = model.settings.showMenuBarExtra || model.isMenuBarCaptureActive
                    guard inserted != shown else { return }
                    model.settings.showMenuBarExtra = inserted
                })
        ) {
            MenuBarView()
                .environment(model)
                .preferredColorScheme(model.settings.theme.colorScheme)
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
        // Une scène `Window` s'inscrit d'office dans le menu Fenêtre, même fermée : l'aide,
        // l'accueil et les mentions y doublaient le menu Aide, qui les ouvre.
        .commandsRemoved()

        // Accueil du premier lancement et mentions de licences.
        SupportScenes(model: model)
    }
}

/// Identifiant de la fenêtre d'aide, partagé par la scène et par ce qui l'ouvre.
enum HelpWindow {
    static let id = "help"
}

/// Menus et raccourcis clavier (EDI-04).
///
/// Les commandes d'un document s'adressent au volet de la fenêtre au premier plan, qui publie
/// son contrôleur (`focusedSceneValue`) : elles lisaient la sélection de la bibliothèque, si
/// bien que ⌘R dans la fenêtre d'un enregistrement retraitait celui sélectionné ailleurs.
/// Sans volet de document à l'écran, elles sont grisées au lieu de rester sans effet.
struct TranscriberCommands: Commands {

    let model: AppModel

    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.detailController) private var detail: DetailController?

    var body: some Commands {
        // L'entrée « Aide Transcriber » que macOS place ici par défaut cherche un livret
        // Apple Help absent du bundle et n'ouvre donc rien : on la remplace.
        CommandGroup(replacing: .help) {
            Button("Transcriber Help") { openWindow(id: HelpWindow.id) }
                .keyboardShortcut("?", modifiers: .command)
        }

        // L'importateur unique vit dans la fenêtre principale : fenêtre fermée, la commande
        // posait la cible sans que rien ne s'ouvre, et le panneau surgissait à la réouverture.
        CommandGroup(replacing: .newItem) {
            Button("Import Files…") { importFromMenu(.files) }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(!model.isLibraryAvailable)
            Button("Import Folder…") { importFromMenu(.folders) }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(!model.isLibraryAvailable)
            // Rangé avec les deux autres imports, et non grisé quand le réglage est coupé :
            // la feuille qu'il ouvre dit quel réglage activer. Il ramène la fenêtre principale,
            // qui porte la feuille, même si elle n'a jamais été montrée.
            Button("Import from a URL…") {
                showLibraryWindow()
                model.presentStreamImport = true
            }
            .disabled(!model.isLibraryAvailable)
            Divider()
            Menu("Export Selection") {
                ForEach(ExportFormat.allCases.filter { !$0.isBinary }) { format in
                    Button(format.displayName) { model.exportVisibleRecordings(format: format) }
                }
                Divider()
                Section("Templates") {
                    ForEach(model.exportTemplatesForMenus) { template in
                        Button(template.name) { model.exportVisibleRecordings(template: template) }
                    }
                }
            }
        }

        // ⌘← et ⌘→ placent le curseur en début et en fin de ligne dans tout champ de texte,
        // et un menu reçoit les raccourcis avec ⌘ avant le champ : corriger un segment faisait
        // reculer la lecture au lieu de déplacer le curseur. ⌥⌘← et ⌥⌘→ ne servent à aucun
        // champ de texte (StandardKeyBinding.dict).
        CommandMenu("Playback") {
            Button("Play/Pause") { detail?.togglePlayback() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(detail?.hasTranscript != true)
            Button("Skip Back 3 Seconds") { detail?.skip(by: -3) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(detail?.hasTranscript != true)
            Button("Skip Forward 3 Seconds") { detail?.skip(by: 3) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(detail?.hasTranscript != true)
            Divider()
            Button("Speed Up") { detail?.changeRate(faster: true) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(detail?.hasTranscript != true)
            Button("Slow Down") { detail?.changeRate(faster: false) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(detail?.hasTranscript != true)
        }

        // Le voile du déplacement de l'espace de travail bloque la souris et le clavier dans
        // les fenêtres, pas la barre des menus : une commande qui écrit dans la bibliothèque
        // pendant la copie viserait l'ancienne base et serait perdue avec elle.
        CommandGroup(after: .textEditing) {
            Button("Find and Replace…") { detail?.showFindReplace = true }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(
                    detail?.hasTranscript != true || detail?.isProcessing == true
                        || model.isMovingWorkspace)
            Button("Add Bookmark") { detail?.addBookmark() }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(detail?.hasTranscript != true || model.isMovingWorkspace)
        }

        // Seule entrée qui rouvre la bibliothèque une fois sa fenêtre fermée : « Nouvelle
        // fenêtre » est remplacé par les imports, et le Dock ne suffit pas quand une fenêtre
        // de transcription reste ouverte.
        CommandGroup(before: .windowList) {
            Button("Library") { showLibraryWindow() }
                .keyboardShortcut("0", modifiers: .command)
            Divider()
        }

        // Clé distincte du filtre d'état « Processing » de la bibliothèque : ici le mot
        // nomme un menu d'actions, pas un état, et les deux ne se traduisent pas pareil.
        CommandMenu(
            Text(
                String(
                    localized: "menu.processing", defaultValue: "Processing",
                    comment: "Title of the menu bar menu holding the processing commands (Start Transcription, Reprocess, Cancel All). It names a menu of actions, not a state: it is a noun heading, never \"being processed\"."))
        ) {
            // Retraiter passe par la même confirmation que le bouton du volet quand le
            // document porte des corrections. Les menus ne lisent que des états qui changent
            // aux transitions (`isProcessing`), jamais l'avancement : ils seraient réévalués
            // à chaque battement d'un traitement.
            Button(detail?.replacesTranscript == true ? "Reprocess" : "Start Transcription") {
                detail?.requestTranscription()
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(detail == nil || detail?.isProcessing == true || model.isMovingWorkspace)

            Button("Re-run Diarization Only") { detail?.requestRediarization() }
                .disabled(
                    detail?.hasTranscript != true || detail?.isProcessing == true
                        || model.isMovingWorkspace)

            Button("Compare Two Models…") { detail?.showComparison = true }
                .disabled(detail == nil)
            Divider()
            // L'écran Enregistrer est dans la fenêtre principale : fermée, la commande changeait
            // l'écran d'une fenêtre absente.
            Button("Record from Microphone") {
                showLibraryWindow()
                model.sidebarSelection = .recorder
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            // L'import par adresse est dans le menu Fichier, avec les deux autres imports.
            Divider()
            // La file efface ses travaux annulés de la base.
            Button("Cancel All") { model.cancelAll() }
                .disabled(model.isMovingWorkspace)
        }
    }

    /// Ramène la fenêtre principale, ou la rouvre quand elle a été fermée.
    ///
    /// Une seule règle pour « la fenêtre est là », celle d'`IntentBridge.showMainWindow()`. Son
    /// relais de réouverture n'existe qu'une fois la fenêtre montrée : les commandes, qui ont
    /// toujours `openWindow`, le posent quand il manque, comme « Ouvrir Transcriber » dans le
    /// menu de l'icône de la barre des menus.
    @MainActor
    private func showLibraryWindow() {
        let bridge = IntentBridge.shared
        if bridge.openMainWindow == nil {
            let openWindow = openWindow
            bridge.openMainWindow = { openWindow(id: MainWindow.id) }
        }
        bridge.showMainWindow()
    }

    /// Ouvre la fenêtre principale avant de poser la cible de l'import, pour que son
    /// importateur, le seul de l'application, se présente.
    @MainActor
    private func importFromMenu(_ target: AppModel.ImportTarget) {
        showLibraryWindow()
        model.importTarget = target
    }
}


/// Services macOS (IMP-10, IMP-11), fichiers ouverts depuis le Finder, notifications et
/// fermeture.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {

    private let serviceProvider = TranscriberService()

    /// Au lancement, et non à l'apparition de la fenêtre : un service ou une action lancés
    /// application fermée doivent trouver le fournisseur en place.
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = serviceProvider
        NSUpdateDynamicServices()
        // Sans délégué, une notification cliquée ne fait rien, et aucune bannière ne
        // s'affiche tant que l'application est au premier plan : la fin d'un traitement
        // passait donc inaperçue au moment précis où l'utilisateur attend devant l'écran.
        UNUserNotificationCenter.current().delegate = self
        AppNotifications.registerCategories()
        IntentBridge.shared.model?.applyAppearance()
    }

    /// « Ouvrir avec » et le dépôt sur l'icône du Dock : les fichiers entrent en
    /// bibliothèque. Faute de ce gestionnaire, SwiftUI ouvrait une seconde fenêtre vide et
    /// rien n'était importé.
    func application(_ application: NSApplication, open urls: [URL]) {
        IntentBridge.shared.open(urls)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        let id = info["recordingId"] as? Int64 ?? (info["recordingId"] as? NSNumber)?.int64Value
        let action = response.actionIdentifier
        await MainActor.run { self.handleNotification(action: action, recordingId: id) }
    }

    private func handleNotification(action: String, recordingId: Int64?) {
        guard let model = IntentBridge.shared.model else { return }
        switch action {
        case AppNotifications.stopRecordingAction:
            Task { await model.stopMenuBarRecording() }
        case AppNotifications.stopWatchingAction:
            model.stopWatchingFolder()
        case AppNotifications.chooseFolderAction:
            NSApp.activate()
            Task { await model.chooseWatchedFolder() }
        default:
            guard let recordingId else { return }
            IntentBridge.shared.showMainWindow()
            model.revealRecording(id: recordingId)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Des traitements en cours font confirmer la fermeture ; une capture en cours est
    /// refermée avant de quitter, sans quoi l'enregistrement se perdrait : le fichier reste
    /// ouvert, sans ligne en base pour le signaler.
    ///
    /// `terminateLater` est la seule réponse possible pour la capture, son arrêt étant
    /// asynchrone (vidage de la file de blocs, fermeture du fichier).
    ///
    /// Une mise à jour arrive ici par la relance de Sparkle, que `UpdaterController` diffère
    /// tant qu'une capture tourne ou se referme (`isRecordingAnywhere`) : la relance ne tombe
    /// donc pas au milieu d'un enregistrement. Des traitements en cours font poser la même
    /// question qu'un ⌘Q.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = IntentBridge.shared.model else { return .terminateNow }
        if model.activeJobCount > 0, !model.confirmQuitDuringProcessing() {
            return .terminateCancel
        }
        guard model.isRecordingAnywhere else { return .terminateNow }
        Task {
            await model.finishRecordingBeforeQuitting()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
