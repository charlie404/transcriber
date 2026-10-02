import Foundation

/// Nom de fichier d'un nouvel enregistrement, le même pour la fenêtre, la barre des menus et
/// la ligne de commande.
///
/// Deux captures lancées dans la même minute recevaient le même nom, et la seconde effaçait
/// l'audio de la première sans un mot : la ligne de bibliothèque de la première jouait alors
/// le second enregistrement, et le transcrivait s'il n'était pas encore traité. L'horodatage
/// porte donc les secondes, et un suffixe départage deux captures de la même seconde.
public enum RecordingFileNaming {

    /// Horodatage volontairement figé, indépendant de la langue de l'interface.
    ///
    /// La date garde la forme ISO et l'heure utilise des points : les noms se classent ainsi
    /// chronologiquement par simple tri de texte, sans caractère interdit dans un nom de
    /// fichier (un style horaire localisé produirait des « : » ou des « / »). La locale POSIX
    /// et le calendrier grégorien empêchent toute réinterprétation par les réglages de
    /// l'utilisateur, y compris un calendrier non grégorien.
    public static func timestamp(at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter.string(from: date)
    }

    /// Emplacement libre pour un enregistrement démarré à `date`.
    ///
    /// `title` reçoit l'horodatage et rend le libellé, traduit par l'appelant : l'application
    /// le prend dans son catalogue, la ligne de commande garde l'anglais. Le libellé devient
    /// tel quel un composant de chemin, il est donc assaini, et l'on retombe sur le seul
    /// horodatage si la traduction ne laisse rien d'exploitable.
    public static func newRecordingURL(
        in directory: URL, at date: Date = Date(),
        title: (String) -> String = { "Recording \($0)" },
        pathExtension: String = "wav"
    ) -> URL {
        let stamp = timestamp(at: date)
        let cleaned = fileNameSafe(title(stamp))
        return availableURL(
            in: directory, baseName: cleaned.isEmpty ? stamp : cleaned,
            pathExtension: pathExtension)
    }

    /// Premier nom libre : `nom.wav`, puis `nom 2.wav`, `nom 3.wav`…
    ///
    /// Le marqueur de reprise compte comme un fichier : un enregistrement abandonné qui attend
    /// sa reprise garde son nom, et le marqueur d'une nouvelle capture ne doit pas écraser le
    /// sien.
    public static func availableURL(
        in directory: URL, baseName: String, pathExtension: String = "wav"
    ) -> URL {
        func candidate(_ index: Int) -> URL {
            let name = index == 1 ? baseName : "\(baseName) \(index)"
            return directory.appendingPathComponent(name).appendingPathExtension(pathExtension)
        }
        for index in 1...999 {
            let url = candidate(index)
            if !isTaken(url) { return url }
        }
        // Mille homonymes ne se produisent qu'avec un dossier anormal : un identifiant
        // unique tranche plutôt que de boucler sans fin.
        return directory.appendingPathComponent("\(baseName) \(UUID().uuidString)")
            .appendingPathExtension(pathExtension)
    }

    static func isTaken(_ url: URL) -> Bool {
        let manager = FileManager.default
        return manager.fileExists(atPath: url.path)
            || manager.fileExists(atPath: RecordingRecovery.markerURL(forAudio: url).path)
    }

    /// Remplace les caractères qui n'ont pas leur place dans un nom de fichier.
    public static func fileNameSafe(_ name: String) -> String {
        var forbidden = CharacterSet(charactersIn: "/:\\")
        forbidden.formUnion(.controlCharacters)
        forbidden.formUnion(.illegalCharacters)
        let replaced = String(
            name.unicodeScalars.map { forbidden.contains($0) ? "-" : Character($0) })
        // Un nom qui commence par un point produirait un fichier caché.
        return replaced
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .drop(while: { $0 == "." })
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
