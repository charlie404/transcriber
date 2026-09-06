import AppKit
import Foundation

/// Les langues pour lesquelles l'application embarque une traduction. Alimente le
/// sélecteur de langue des réglages, qui prend le pas sur la langue du système en
/// écrivant la préférence standard `AppleLanguages` (lue par macOS au lancement suivant).
enum AppLanguage: String, CaseIterable, Identifiable {
    case en, fr, es, de, it
    case ptBR = "pt-BR"
    case nl, ja
    case zhHans = "zh-Hans"

    var id: String { rawValue }
    var code: String { rawValue }

    /// Endonyme : chaque langue est affichée dans sa propre écriture, la convention
    /// des sélecteurs de langue, pour qu'un utilisateur reconnaisse toujours la sienne.
    var nativeName: String {
        switch self {
        case .en: return "English"
        case .fr: return "Français"
        case .es: return "Español"
        case .de: return "Deutsch"
        case .it: return "Italiano"
        case .ptBR: return "Português (Brasil)"
        case .nl: return "Nederlands"
        case .ja: return "日本語"
        case .zhHans: return "简体中文"
        }
    }

    /// Notre choix mémorisé (chaîne vide : suivre la langue du système).
    static let overrideKey = "AppLanguageOverride"
    /// La clé que macOS lit au lancement pour choisir la localisation du bundle.
    private static let appleLanguagesKey = "AppleLanguages"

    /// Mémorise la langue choisie pour que le lancement suivant l'utilise. Vide : système.
    static func applyOverride(_ code: String) {
        let defaults = UserDefaults.standard
        if code.isEmpty {
            defaults.removeObject(forKey: appleLanguagesKey)
        } else {
            defaults.set([code], forKey: appleLanguagesKey)
        }
        // Écriture immédiate sur disque : un redémarrage peut suivre aussitôt, et la
        // nouvelle instance lit `AppleLanguages` au lancement, avant que nous ayons
        // autrement eu l'occasion de l'enregistrer.
        defaults.synchronize()
    }

    /// Relance l'application pour que la nouvelle langue s'applique partout : la
    /// localisation du bundle est choisie une seule fois, au lancement, d'après
    /// `AppleLanguages`.
    static func relaunch() {
        UserDefaults.standard.synchronize()
        let url = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in
            // On quitte cette instance une fois la nouvelle demandée. `exit()` plutôt
            // que `NSApp.terminate` pour que la sortie ne puisse pas être annulée.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { exit(0) }
        }
    }
}
