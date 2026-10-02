import Foundation

/// Commande `transcriber` posée hors de l'application, et commande du serveur MCP prête à
/// coller.
///
/// La commande installée est un petit script qui passe la main au binaire embarqué, jamais un
/// lien symbolique ni une copie : une copie ne trouverait pas les ressources du cœur, rangées
/// dans `Contents/Resources` de l'application, et un lien posé dans `/usr/local/bin` survit
/// mal au déplacement de l'application, sans rien dire. Le script, lui, nomme le binaire qu'il
/// cherche et l'écrit quand il ne le trouve plus.
public enum CommandLineTool {

    /// Emplacement de la commande installée. `/usr/local/bin` est dans le `PATH` d'un terminal
    /// par défaut, pas dans celui d'une application lancée par le Finder : la configuration
    /// MCP donne donc toujours le chemin complet.
    public static let installURL = URL(fileURLWithPath: "/usr/local/bin/transcriber")

    /// Ligne qui signe un script posé par Transcriber. Seul un fichier qui la porte est
    /// remplacé ou retiré sans confirmation : un `transcriber` compilé à la main par
    /// l'utilisateur ne doit pas disparaître parce qu'il porte le même nom.
    public static let signature = "# transcriber: command installed by Transcriber"

    /// Ce que l'on trouve à l'emplacement de la commande.
    public enum State: Sendable, Equatable {
        case notInstalled
        /// Le script de cette version, qui ouvre la commande de cette application.
        case installed
        /// Un script de Transcriber qui ouvre bien cette application, mais d'une autre forme
        /// que celle d'aujourd'hui : le réinstaller ne change que le script.
        case outdated
        /// Un script ou un lien qui ouvre la commande d'une autre copie de Transcriber
        /// (application déplacée, copie de développement).
        case otherCopy(path: String)
        /// Un fichier que Transcriber n'a pas posé.
        case foreign
    }

    /// Raison de refuser l'installation depuis la copie en cours.
    public enum Refusal: Sendable, Equatable {
        /// macOS lance l'application depuis une copie temporaire (App Translocation) tant
        /// qu'elle n'a pas quitté le dossier où elle a été téléchargée : un script qui la
        /// viserait ne marcherait plus au prochain lancement.
        case translocated
        /// Application ouverte depuis l'image disque : le script ne marcherait plus une fois
        /// l'image éjectée.
        case readOnlyVolume
    }

    /// Binaire de la ligne de commande embarqué dans une application.
    public static func embeddedExecutable(inApplication application: URL) -> URL {
        application.appendingPathComponent("Contents/MacOS", isDirectory: true)
            .appendingPathComponent(CoreResources.commandLineExecutableName)
    }

    // MARK: - Citation pour le shell

    /// Mot cité pour un shell POSIX, toujours entre apostrophes.
    ///
    /// Le chemin par défaut de l'espace de travail contient « Application Support » : collé
    /// sans citation, il devenait deux arguments, et la commande ouvrait une bibliothèque vide
    /// créée dans `~/Library/Application`, sans aucun message.
    public static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Mot cité seulement quand il le faut, pour garder lisible une commande ordinaire.
    public static func shellWord(_ value: String) -> String {
        let safe = CharacterSet(
            charactersIn:
                "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_@%+=:,./-")
        let needsQuoting =
            value.isEmpty || value.unicodeScalars.contains { !safe.contains($0) }
        return needsQuoting ? shellQuoted(value) : value
    }

    /// Lit un mot écrit pour le shell : apostrophes, guillemets et barres obliques inverses.
    /// S'arrête au premier blanc hors citation.
    static func shellUnquoted(_ text: Substring) -> String {
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            switch character {
            case "'":
                index = text.index(after: index)
                while index < text.endIndex, text[index] != "'" {
                    result.append(text[index])
                    index = text.index(after: index)
                }
            case "\"":
                index = text.index(after: index)
                while index < text.endIndex, text[index] != "\"" {
                    if text[index] == "\\", text.index(after: index) < text.endIndex {
                        index = text.index(after: index)
                    }
                    result.append(text[index])
                    index = text.index(after: index)
                }
            case "\\":
                index = text.index(after: index)
                if index < text.endIndex { result.append(text[index]) } else { return result }
            case " ", "\t", "\n", ";":
                return result
            default:
                result.append(character)
            }
            if index < text.endIndex { index = text.index(after: index) }
        }
        return result
    }

    // MARK: - Script

    /// Script posé dans `/usr/local/bin`. Il est en anglais, comme toute la ligne de commande.
    public static func launcherScript(executable: URL) -> String {
        """
        #!/bin/sh
        \(signature) (Transcriber ▸ Install Command Line Tool).
        # It runs the tool embedded in the application, next to the resources it needs.
        target=\(shellQuoted(executable.path))
        if [ ! -x "$target" ]; then
          echo "transcriber: $target was not found. Open Transcriber, then choose Transcriber ▸ Install Command Line Tool." >&2
          exit 127
        fi
        exec "$target" "$@"

        """
    }

    /// Binaire que vise un script de Transcriber, nul pour un autre fichier.
    public static func launcherTarget(inScript text: String) -> String? {
        guard text.contains(signature) else { return nil }
        for line in text.split(separator: "\n") {
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            guard trimmed.hasPrefix("target=") else { continue }
            let value = shellUnquoted(trimmed.dropFirst("target=".count))
            return value.isEmpty ? nil : value
        }
        return nil
    }

    // MARK: - État

    /// État de la commande installée, comparé au binaire de l'application en cours.
    public static func state(at url: URL = installURL, expectedExecutable: URL) -> State {
        let manager = FileManager.default
        let expected = canonicalPath(expectedExecutable.path)

        if let destination = try? manager.destinationOfSymbolicLink(atPath: url.path) {
            let target = URL(
                fileURLWithPath: destination, relativeTo: url.deletingLastPathComponent()
            ).path
            if canonicalPath(target) == expected { return .installed }
            let isCommand =
                URL(fileURLWithPath: target).lastPathComponent
                == CoreResources.commandLineExecutableName
            return isCommand ? .otherCopy(path: target) : .foreign
        }

        guard manager.fileExists(atPath: url.path) else { return .notInstalled }
        // Un script de Transcriber fait quelques centaines d'octets : inutile de charger un
        // binaire de plusieurs mégaoctets pour savoir qu'il n'en est pas un.
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .foreign }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 64 * 1024),
            let text = String(data: data, encoding: .utf8),
            let target = launcherTarget(inScript: text)
        else { return .foreign }

        guard canonicalPath(target) == expected else { return .otherCopy(path: target) }
        return text == launcherScript(executable: expectedExecutable) ? .installed : .outdated
    }

    /// Chemin comparable : liens résolus, composants normalisés.
    static func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Raison de ne pas installer depuis cette copie de l'application, nulle si rien ne s'y
    /// oppose.
    public static func installRefusal(forApplication application: URL) -> Refusal? {
        if application.path.contains("/AppTranslocation/") { return .translocated }
        if let values = try? application.resourceValues(forKeys: [.volumeIsReadOnlyKey]),
            values.volumeIsReadOnly == true
        {
            return .readOnlyVolume
        }
        return nil
    }

    // MARK: - Commandes à faire exécuter avec les droits d'administrateur

    /// Pose le script préparé à son emplacement. `install` remplace aussi un lien : écrire à
    /// travers lui modifierait le fichier qu'il désigne.
    public static func privilegedInstallCommand(staged: URL, destination: URL = installURL)
        -> String
    {
        let directory = destination.deletingLastPathComponent().path
        return [
            "/bin/mkdir -p \(shellQuoted(directory))",
            "/bin/rm -f \(shellQuoted(destination.path))",
            "/usr/bin/install -m 0755 \(shellQuoted(staged.path)) \(shellQuoted(destination.path))",
        ].joined(separator: " && ")
    }

    public static func privilegedRemoveCommand(destination: URL = installURL) -> String {
        "/bin/rm -f \(shellQuoted(destination.path))"
    }

    /// Chaîne AppleScript entre guillemets, pour `do shell script`.
    public static func appleScriptLiteral(_ value: String) -> String {
        "\""
            + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // MARK: - Serveur MCP

    /// Ligne de commande qui lance le serveur MCP sur un espace de travail, prête à coller
    /// dans un terminal ou dans l'outil d'un agent.
    public static func mcpCommand(executable: String, workspace: URL) -> String {
        [executable, "mcp", "--workspace", workspace.path].map(shellWord)
            .joined(separator: " ")
    }

    /// Fragment de configuration d'un client MCP. Les arguments y sont un tableau : aucune
    /// citation à réussir, le chemin de l'espace de travail reste un seul argument.
    public static func mcpConfiguration(
        executable: String, workspace: URL, serverName: String = "transcriber"
    ) -> String {
        let object: [String: Any] = [
            "mcpServers": [
                serverName: [
                    "command": executable,
                    "args": ["mcp", "--workspace", workspace.path],
                ]
            ]
        ]
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}
