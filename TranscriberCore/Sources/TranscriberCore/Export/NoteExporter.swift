import Foundation

/// Écrit une note dans un dossier choisi dès qu'un traitement se termine.
///
/// Sans cela, verser une transcription dans un coffre de notes demande d'ouvrir la feuille
/// d'export à chaque fichier, ou d'écrire soi-même un script de fin de traitement. La
/// fonction reste éteinte par défaut, et le dossier est désigné explicitement par
/// l'utilisateur : rien ne s'écrit ailleurs que sous cette racine.
public struct NoteExporter: Sendable {

    /// Configuration voyageant avec les options de traitement.
    ///
    /// Elle est une valeur, et non une lecture des réglages : le pipeline n'est pas isolé au
    /// fil principal, où vivent les réglages, et lire les seconds depuis le premier
    /// franchirait une frontière d'acteur.
    public struct Settings: Sendable, Hashable, Codable {
        public var isEnabled: Bool
        /// Dossier de destination, choisi par l'utilisateur.
        public var folderPath: String?
        public var format: ExportFormat
        /// Gabarit du nom de fichier, variables `{{date}}`, `{{title}}`, `{{id}}`.
        public var fileNameTemplate: String

        public static let `default` = Settings()

        public init(
            isEnabled: Bool = false, folderPath: String? = nil, format: ExportFormat = .markdown,
            fileNameTemplate: String = "{{date}} {{title}}"
        ) {
            self.isEnabled = isEnabled
            self.folderPath = folderPath
            self.format = format
            self.fileNameTemplate = fileNameTemplate
        }

        public var folderURL: URL? { folderPath.map { URL(fileURLWithPath: $0) } }
    }

    public init() {}

    /// Nom de fichier rendu depuis le gabarit, toujours contenu dans le dossier choisi.
    ///
    /// Un gabarit maladroit contenant « / » ou « .. » écrirait ailleurs : chaque valeur
    /// substituée est donc assainie, et le résultat entier une seconde fois.
    public static func fileName(
        for recording: Recording, template: String, format: ExportFormat
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let values: [String: String] = [
            "date": formatter.string(from: recording.effectiveDate),
            "title": recording.title,
            "id": recording.id.map(String.init) ?? "",
        ]
        var rendered = template
        for (key, value) in values {
            rendered = rendered.replacingOccurrences(
                of: "{{\(key)}}", with: TranscriptExporter.sanitize(value))
        }
        let cleaned = TranscriptExporter.sanitize(
            rendered.replacingOccurrences(of: "..", with: "."))
        return "\(cleaned).\(format.fileExtension)"
    }

    /// Écrit la note et rend le chemin du fichier produit.
    ///
    /// Un ré-export réécrit le fichier déjà connu plutôt que d'en semer un second : sans
    /// cela, renommer un enregistrement laisserait un orphelin dans le coffre.
    @discardableResult
    public func write(
        _ document: TranscriptDocument, settings: Settings, options: ExportOptions = .default,
        previousPath: String? = nil
    ) throws -> URL {
        guard settings.isEnabled, let folder = settings.folderURL else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "export.note.noFolder", bundle: .module,
                    value: "Choose a folder for automatic export.", comment: ""))
        }
        // Un dossier disparu se signale, il ne se recrée pas : un coffre de notes déplacé ou
        // un disque externe débranché produirait sinon un dossier vide où l'utilisateur ne
        // retrouverait jamais ses fichiers, sans qu'aucun message ne le prévienne.
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            throw TranscriberError.invalidOperation(
                String(
                    format: NSLocalizedString(
                        "export.note.folderMissing", bundle: .module,
                        value: "The export folder is missing: %@", comment: ""),
                    folder.path))
        }

        let name = Self.fileName(
            for: document.recording, template: settings.fileNameTemplate, format: settings.format)
        var destination = folder.appendingPathComponent(name)

        // Deux enregistrements du même jour au même titre rendent le même nom : sans ce
        // départage, le second écraserait la note du premier, et l'utilisateur perdrait une
        // transcription sans qu'aucun message ne le dise. L'identifiant tranche, sauf quand
        // le fichier existant est déjà celui de cet enregistrement.
        if FileManager.default.fileExists(atPath: destination.path),
            previousPath != destination.path, let id = document.recording.id
        {
            let base = destination.deletingPathExtension().lastPathComponent
            destination = folder
                .appendingPathComponent("\(base) (\(id))")
                .appendingPathExtension(settings.format.fileExtension)
        }

        let data = try TranscriptExporter.render(
            document, format: settings.format, options: options)
        try data.write(to: destination, options: .atomic)

        // Le fichier précédent n'est retiré qu'après une écriture réussie, et seulement s'il
        // vit dans le même dossier : un chemin hérité d'un autre coffre ne se supprime pas.
        if let previousPath, previousPath != destination.path {
            let previous = URL(fileURLWithPath: previousPath)
            if previous.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL {
                try? FileManager.default.removeItem(at: previous)
            }
        }
        return destination
    }
}
