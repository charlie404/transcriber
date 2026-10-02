import SwiftUI

/// Commandes de la coquille de l'application, à côté de celles de l'éditeur
/// (`TranscriberCommands`).
struct ShellCommands: Commands {

    let model: AppModel

    var body: some Commands {
        // L'import par adresse était rangé dans le menu Traitement et grisé tant que le
        // réglage était coupé, sans rien pour le dire : on le cherchait dans Fichier, à côté
        // des deux autres imports. Il reste actif, la feuille qu'il ouvre explique quel
        // réglage activer.
        CommandGroup(after: .newItem) {
            Button("Import from a URL…") {
                IntentBridge.shared.showMainWindow()
                model.presentStreamImport = true
            }
            .disabled(!model.isLibraryAvailable)
        }
    }
}
