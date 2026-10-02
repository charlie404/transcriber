import Foundation

/// Reprises ponctuelles des préférences enregistrées par une version précédente.
public enum PreferenceMigration {

    /// Retire, une seule fois, une préférence restée à l'ancienne valeur par défaut.
    ///
    /// Certaines versions écrivaient la valeur par défaut d'un réglage dès l'ouverture d'un
    /// écran, sans geste de l'utilisateur. Quand ce défaut change, la valeur enregistrée
    /// masque le nouveau pour toujours. On ne peut pas distinguer cette écriture d'un choix,
    /// mais une valeur égale à l'ancien défaut a toutes les chances d'en venir : elle est
    /// retirée, et toute autre valeur est gardée. Le drapeau empêche de retirer plus tard la
    /// même valeur choisie délibérément.
    ///
    /// - Returns: vrai quand la préférence a été retirée.
    @discardableResult
    public static func retireStaleDefault(
        _ key: String, staleValue: Double, flag: String, in defaults: UserDefaults
    ) -> Bool {
        guard !defaults.bool(forKey: flag) else { return false }
        defaults.set(true, forKey: flag)
        guard let stored = defaults.object(forKey: key) as? Double,
            abs(stored - staleValue) < 0.000_001
        else { return false }
        defaults.removeObject(forKey: key)
        return true
    }
}

extension Tag {

    /// Couleur d'une étiquette nouvelle : la première de la palette qu'aucune étiquette
    /// n'emploie, puis la moins employée quand toutes le sont.
    ///
    /// Les étiquettes créées depuis l'interface recevaient toutes la couleur 0 : dans la
    /// barre latérale, rien ne les distinguait.
    public static func nextColorIndex(existing: [Int], paletteSize: Int) -> Int {
        guard paletteSize > 0 else { return 0 }
        var uses = [Int](repeating: 0, count: paletteSize)
        for index in existing {
            uses[((index % paletteSize) + paletteSize) % paletteSize] += 1
        }
        let fewest = uses.min() ?? 0
        return uses.firstIndex(of: fewest) ?? 0
    }
}
