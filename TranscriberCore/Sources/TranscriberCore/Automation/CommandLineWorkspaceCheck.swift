import Foundation

/// Refus d'ouvrir un espace de travail désigné dont le dossier n'existe pas.
///
/// Ouvrir l'espace le prépare : une faute de frappe dans `--workspace`, dans
/// `TRANSCRIBER_WORKSPACE` ou dans le fichier de configuration créait une bibliothèque vide à
/// l'endroit mal tapé. `list` répondait alors par une liste vide, et un agent branché par
/// `mcp` lisait une bibliothèque vide, sans qu'aucune erreur ne dise pourquoi. Seules les
/// commandes qui font entrer des enregistrements, et l'outil qu'elles demandent, peuvent
/// encore créer l'espace : pour elles, le dossier neuf est le but. L'espace par défaut, que
/// personne n'a pu mal taper, se crée toujours.
public enum CommandLineWorkspaceCheck {

    /// Commandes qui peuvent créer l'espace désigné. `models install` n'ouvre pas de
    /// bibliothèque et n'est pas concerné.
    public static func mayCreateWorkspace(command: String, arguments: [String]) -> Bool {
        switch command {
        case "transcribe", "record", "download": return true
        case "downloader": return arguments.first == "install"
        default: return false
        }
    }

    /// Message d'erreur, en anglais comme le reste de la ligne de commande, ou nil quand la
    /// commande peut continuer.
    ///
    /// - Parameter workspacePath: chemin désigné par l'option, la variable d'environnement
    ///   ou le fichier de configuration ; nil pour l'espace par défaut.
    public static func refusal(
        command: String, arguments: [String], workspacePath: String?,
        fileManager: FileManager = .default
    ) -> String? {
        guard let workspacePath, !mayCreateWorkspace(command: command, arguments: arguments)
        else { return nil }
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: workspacePath, isDirectory: &isDirectory),
            isDirectory.boolValue
        {
            return nil
        }
        return "the workspace \(workspacePath) does not exist. Check --workspace, "
            + "TRANSCRIBER_WORKSPACE or the configuration file; transcribe, record and "
            + "download create a new library there."
    }
}
