import AppKit
import SwiftUI

/// Identifiant de la scène principale, partagé par la scène et par ce qui la rouvre.
enum MainWindow {
    static let id = "main"
}

/// Racine de la fenêtre principale : la bibliothèque, plus ce qui concerne la fenêtre
/// elle-même plutôt que son contenu.
struct MainWindowRoot: View {

    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        RootView()
            // Un fichier ouvert depuis le Finder (« Ouvrir avec », dépôt sur l'icône du Dock)
            // est confié à la fenêtre déjà ouverte : sans cette préférence, SwiftUI en
            // ouvrait une seconde, vide, et le fichier n'entrait pas en bibliothèque.
            .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
            .background(WindowReader { IntentBridge.shared.mainWindow = $0 })
            .workspaceMoveVeil(model.isMovingWorkspace)
            // Le voile se superpose à la bibliothèque montée, sans la remplacer : il ne
            // disparaît qu'une fois la bibliothèque rouverte.
            .overlay {
                if let problem = model.startupProblem {
                    StartupProblemView(problem: problem)
                }
            }
            .onAppear {
                let openWindow = openWindow
                IntentBridge.shared.openMainWindow = { openWindow(id: MainWindow.id) }
            }
    }
}

/// Voile posé sur une fenêtre de documents pendant le déplacement de l'espace de travail.
///
/// La copie passe hors du fil principal, et la fenêtre restait vivante : une correction, un
/// renommage ou une étiquette posés pendant la copie visaient l'ancienne base, sauvegardée au
/// début, et disparaissaient avec l'ancien dossier, sans message. Le voile se superpose au
/// contenu monté, qui est aussi désactivé et perd le clavier.
struct WorkspaceMoveVeil: View {

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Moving the workspace…")
                .font(.headline)
            Text(
                "Transcriber is copying your library to its new location. You can use it again once the copy is finished."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 380)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        // Un éditeur qui gardait le clavier recevrait encore la frappe sous le voile.
        .onAppear {
            for window in NSApp.windows { window.makeFirstResponder(nil) }
        }
    }
}

extension View {
    /// Désactive le contenu et le couvre du voile tant que l'espace de travail se déplace.
    func workspaceMoveVeil(_ isMoving: Bool) -> some View {
        disabled(isMoving)
            .overlay {
                if isMoving { WorkspaceMoveVeil() }
            }
    }
}

/// Relève la fenêtre AppKit qui porte une vue.
private struct WindowReader: NSViewRepresentable {

    let onWindow: @MainActor (NSWindow?) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: ReaderView, context: Context) {}

    final class ReaderView: NSView {
        var onWindow: (@MainActor (NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }
}
