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

    /// Langue d'une question posée à l'application, à distinguer de celle d'un texte transcrit.
    ///
    /// Le seuil de `detect(in:)` est calibré sur une transcription ; une question tient souvent
    /// en trois mots et tomberait dessous. Mesuré ici : « qui parle ? », onze caractères, est
    /// reconnu français avec une certitude de 1,00, « résume », six caractères, de 0,91, et
    /// « quanto costa? » italien de 0,62. Le plancher de certitude écarte la question réduite à
    /// un nom propre, où la langue ne veut rien dire et où un mauvais pari ferait répondre le
    /// modèle dans une langue que l'utilisateur n'a pas employée.
    public static func detectQuestion(_ text: String) -> String? {
        let sample = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard sample.count >= 4 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(sample.prefix(500)))
        guard let language = recognizer.dominantLanguage else { return nil }
        guard (recognizer.languageHypotheses(withMaximum: 1)[language] ?? 0) >= 0.5 else {
            return nil
        }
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
