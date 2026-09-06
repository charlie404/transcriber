import Foundation
import NaturalLanguage

/// Détection de langue à partir du texte transcrit (ASR-03), entièrement locale.
public enum LanguageDetector {

    public static func detect(in text: String) -> String? {
        let sample = String(text.prefix(2000)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard sample.count >= 12 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let language = recognizer.dominantLanguage else { return nil }
        return language.rawValue
    }

    /// Nom affichable d'un code langue, dans la langue de l'interface.
    public static func displayName(for code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code)?.capitalized ?? code.uppercased()
    }

    /// Langues proposées dans les réglages : celles couvertes par Parakeet v3.
    public static let supportedCodes: [String] = [
        "bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de", "el", "hu", "it", "lv", "lt",
        "mt", "pl", "pt", "ro", "sk", "sl", "es", "sv", "ru", "uk",
    ]
}
