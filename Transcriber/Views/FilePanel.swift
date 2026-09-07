import AppKit

/// Présentation des panneaux de fichiers, en feuille plutôt qu'en modale détachée.
///
/// `runModal()` ouvre une fenêtre modale qui n'appartient à aucune autre : en se fermant,
/// AppKit rend la clé à la fenêtre principale de l'application. La fenêtre des réglages
/// n'étant jamais fenêtre principale, elle repassait derrière celle du document dès qu'on
/// annulait ou validait un panneau ouvert depuis elle, sans que rien ne le signale.
/// Rattachée en feuille à sa fenêtre d'origine, la sélection ne peut plus la déclasser.
@MainActor
enum FilePanel {

    /// Attache le panneau à la fenêtre au premier plan, celle d'où part le clic.
    /// Sans fenêtre clé (appel hors interface, script), on retombe sur la modale.
    static func choose(_ panel: NSSavePanel) async -> URL? {
        guard let window = NSApp.keyWindow else {
            return panel.runModal() == .OK ? panel.url : nil
        }
        let response = await panel.beginSheetModal(for: window)
        return response == .OK ? panel.url : nil
    }
}
