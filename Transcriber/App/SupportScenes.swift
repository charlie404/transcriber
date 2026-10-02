import SwiftUI

/// Fenêtres de l'accueil et des mentions, regroupées pour que l'application ne les déclare
/// qu'en une ligne.
struct SupportScenes: Scene {
    let model: AppModel

    var body: some Scene {
        // Fenêtre unique : rouvrir l'accueil depuis le menu Aide ramène la même, avec le
        // téléchargement en cours s'il y en a un.
        Window("Welcome to Transcriber", id: WelcomeWindow.id) {
            WelcomeView()
                .environment(model)
                .preferredColorScheme(model.settings.theme.colorScheme)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .commandsRemoved()

        Window("Notices and Licenses", id: LicensesWindow.id) {
            LicensesView()
                .preferredColorScheme(model.settings.theme.colorScheme)
        }
        .defaultSize(width: 860, height: 600)
        .commandsRemoved()
    }
}

/// Entrées de menu de la distribution : « À propos », mises à jour, commande
/// `transcriber`, accueil, signalement, journal de diagnostic et mentions.
struct SupportCommands: Commands {
    let model: AppModel

    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Transcriber") { AboutPanel.show() }
            CheckForUpdatesMenuItem()
        }

        CommandGroup(after: .appSettings) {
            Button("Install Command Line Tool…") {
                Task { await CommandLineInstaller.shared.installWithConfirmation() }
            }
        }

        CommandGroup(after: .help) {
            Divider()
            Button("Welcome to Transcriber") { openWindow(id: WelcomeWindow.id) }
            Divider()
            Button("Report a Problem…") { ProblemReporter.reportProblem(model: model) }
            Button("Export Diagnostic Log…") { ProblemReporter.exportDiagnosticLog(model: model) }
            Divider()
            Button("Notices and Licenses") { openWindow(id: LicensesWindow.id) }
        }
    }
}
