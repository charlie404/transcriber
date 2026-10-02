import Foundation

extension TranscriptTranslation {

    /// Copie du document dont les segments portent le texte traduit, pour la copier ou
    /// l'exporter avec ses horodatages et ses locuteurs.
    ///
    /// Un segment que le moteur n'a pas rendu garde son texte d'origine plutôt que de
    /// disparaître : un trou dans la copie ferait croire que personne n'a parlé. Les mots
    /// d'origine sont retirés, leur texte ne correspondant plus à celui des segments.
    public func applied(to document: TranscriptDocument) -> TranscriptDocument {
        var copy = document
        copy.segments = document.segments.map { segment in
            var translated = segment
            if let id = segment.id, let text = segments[id] { translated.text = text }
            return translated
        }
        copy.words = [:]
        copy.recording.language = languageCode
        return copy
    }
}

// MARK: - Langues cibles

extension TranscriptTranslation {

    /// Langue vers laquelle traduire, avec ce qu'en dit le moteur qui fera la traduction.
    public struct Target: Sendable, Equatable {
        public let code: String
        /// Avertissement à montrer avant de lancer et sous le résultat, nil si le moteur prend
        /// la langue en charge.
        public let notice: String?

        public var isReliable: Bool { notice == nil }
    }

    /// Langues de l'interface, proposées en plus des langues de transcription.
    static let interfaceLanguageCodes = ["en", "fr", "es", "de", "it", "pt", "nl", "ja", "zh-Hans"]

    /// Langues proposées à la traduction : celles de la transcription et de l'interface, sauf
    /// celle du fichier.
    ///
    /// Le modèle de macOS ne revendique pas seize des langues de transcription. L'avertissement
    /// ne portait que sur la langue du fichier : traduire vers le polonais ne disait rien, alors
    /// que la qualité n'y est pas garantie. Chaque cible porte donc le sien.
    public static func targets(
        sourceLanguage: String?, engine: AnalysisEngine, supports: (String) -> Bool?
    ) -> [Target] {
        let source = SemanticIndex.baseLanguageCode(for: sourceLanguage)
        var seen = Set<String>()
        return (LanguageDetector.supportedCodes + interfaceLanguageCodes).compactMap { code in
            let base = SemanticIndex.baseLanguageCode(for: code) ?? code
            guard base != source, seen.insert(base).inserted else { return nil }
            return Target(
                code: code,
                notice: AnalysisRunner.languageNotice(code: code, engine: engine, supports: supports))
        }
    }
}

extension AnalysisRunner {

    /// Langues proposées à la traduction pour le moteur de cet exécuteur.
    public func translationTargets(sourceLanguage: String?) -> [TranscriptTranslation.Target] {
        TranscriptTranslation.targets(
            sourceLanguage: sourceLanguage, engine: route.engine,
            supports: LocalIntelligence.supportsLanguage)
    }

    /// Avertissement à montrer sous une traduction vers une langue que le moteur ne
    /// revendique pas ; celui du résultat ne porte que sur la langue du fichier.
    public func translationTargetNotice(for languageCode: String) -> String? {
        Self.languageNotice(
            code: languageCode, engine: route.engine, supports: LocalIntelligence.supportsLanguage)
    }
}
