import AppKit
import Foundation

/// Post-traitement du texte : lexique personnalisé (ASR-07), règles de remplacement (ASR-08)
/// et retrait des hésitations (ASR-11). Appliqué au niveau du mot pour préserver les
/// horodatages.
public enum TextPostProcessor {

    public struct Replacement: Sendable, Hashable, Codable {
        public var pattern: String
        public var replacement: String
        public var isRegex: Bool
        public var caseSensitive: Bool

        public init(
            pattern: String, replacement: String, isRegex: Bool = false,
            caseSensitive: Bool = false
        ) {
            self.pattern = pattern
            self.replacement = replacement
            self.isRegex = isRegex
            self.caseSensitive = caseSensitive
        }
    }

    public struct Options: Sendable, Hashable, Codable {
        /// Noms propres, jargon et acronymes à imposer en sortie.
        public var lexicon: [String]
        public var replacements: [Replacement]
        public var removeFillers: Bool
        /// Liste imposée par l'appelant. Laissée vide, la liste appliquée est choisie d'après
        /// la langue du transcript (voir `fillersByLanguage`).
        public var fillers: [String]

        /// « bref » en est absent : c'est aussi un adjectif (« un bref échange », « soyez
        /// bref »), que le retrait faisait disparaître. Une locution comme « voilà quoi » n'y
        /// figure pas non plus, le filtre comparant mot à mot.
        public static let frenchFillers = [
            "euh", "euhh", "heu", "hum", "bah", "ben", "hein",
        ]

        /// Hésitations propres à chaque langue, indexées par le code ISO 639-1 en minuscules.
        /// La variante régionale est ignorée : « pt-BR » retombe sur « pt » et « zh-Hans » sur
        /// « zh ». Ce sont des données linguistiques et non des textes d'interface : elles ne
        /// passent donc pas par NSLocalizedString.
        ///
        /// L'axe pertinent est celui des langues transcrites, pas celui des langues de
        /// l'interface : la table couvre donc l'intégralité de `LanguageDetector.supportedCodes`,
        /// plus le japonais et le chinois que d'autres modèles savent produire. Une langue
        /// absente laisserait le réglage « retirer les hésitations » sans effet et sans le
        /// moindre signe visible, ce qu'un test de couverture surveille.
        ///
        /// Le filtrage se fait mot à mot, seules les entrées d'un seul mot peuvent donc
        /// correspondre. Les listes restent volontairement prudentes : une hésitation qui est
        /// aussi un mot courant ou une particule porteuse de sens (allemand « also », espagnol
        /// « bueno », portugais « tipo », anglais « like », polonais et tchèque « no », russe
        /// « ну », hongrois « hát ») en est écartée, car supprimer un vrai mot est bien plus
        /// grave que d'en laisser une.
        ///
        /// La comparaison respecte les accents (voir `fillerKey`) : chaque entrée ne vaut que
        /// pour sa graphie exacte, casse et ponctuation mises à part. Y ajouter une graphie
        /// sans accent (« ahm » pour « ähm ») suppose de vérifier d'abord qu'elle n'est pas un
        /// mot de la langue visée : « ii » (roumain), « oo » (finnois, estonien, hongrois) et
        /// « oh » (finnois, suédois, danois) en sont de mauvais candidats.
        public static let fillersByLanguage: [String: [String]] = [
            "bg": ["ъъ", "ъъъ", "ъм", "хм", "ммм"],
            "cs": ["eh", "ehm", "eee", "hm", "hmm"],
            "da": ["øh", "øhh", "øhm", "æh", "hm", "hmm"],
            "de": ["äh", "ähh", "ähm", "ähhm", "hm", "hmm", "tja", "naja"],
            "el": ["εε", "εεε", "εμ", "χμ", "μμμ"],
            "en": ["uh", "uhh", "uhm", "um", "umm", "er", "erm", "hm", "hmm"],
            "es": ["eh", "ehh", "ehm", "mmm"],
            "et": ["ee", "eee", "õõ", "õõõ", "hm", "hmm"],
            "fi": ["öö", "ööh", "öh", "hm", "hmm"],
            "fr": Options.frenchFillers,
            "hr": ["ee", "eee", "eh", "ehm", "hm", "hmm"],
            "hu": ["öö", "ööö", "őő", "hm", "hmm"],
            "it": ["eh", "ehh", "ehm", "mmm", "beh"],
            "ja": [
                "えーと", "えっと", "ええと", "えー", "あー", "あのー", "そのー", "うーん", "まあ", "まぁ",
            ],
            "lt": ["ee", "eee", "hm", "hmm", "mmm"],
            "lv": ["ēē", "ēēē", "hm", "hmm", "mmm"],
            "mt": ["ee", "eee", "hm", "hmm", "mmm"],
            "nl": ["eh", "ehh", "ehm", "uh", "uhm", "hm", "hmm"],
            "pl": ["yy", "yyy", "eee", "hm", "hmm"],
            "pt": ["eh", "ehh", "ahn", "hum", "hmm", "né"],
            "ro": ["ăă", "ăăă", "îî", "hm", "hmm"],
            "ru": ["ээ", "эээ", "э-э", "эм", "хм", "ммм"],
            "sk": ["eh", "ehm", "eee", "hm", "hmm"],
            "sl": ["eh", "ehm", "ee", "eee", "hm", "hmm"],
            "sv": ["eh", "ehh", "öh", "öhm", "hm", "hmm"],
            "uk": ["ее", "еее", "е-е", "ем", "хм", "ммм"],
            "zh": ["呃", "嗯"],
        ]

        /// Liste applicable à une langue, donnée par un code ISO ou un identifiant complet.
        ///
        /// Langue inconnue ou sans liste : rien n'est retiré. Appliquer le français par défaut
        /// abîmerait les transcriptions de toutes les autres langues.
        public static func fillers(for language: String?) -> [String] {
            guard let language,
                let base = language.split(whereSeparator: { $0 == "-" || $0 == "_" }).first
            else { return [] }
            return fillersByLanguage[base.lowercased()] ?? []
        }

        public static let `default` = Options()

        public init(
            lexicon: [String] = [],
            replacements: [Replacement] = [],
            removeFillers: Bool = false,
            fillers: [String] = []
        ) {
            self.lexicon = lexicon
            self.replacements = replacements
            self.removeFillers = removeFillers
            self.fillers = fillers
        }

        public var isIdentity: Bool {
            lexicon.isEmpty && replacements.isEmpty && !removeFillers
        }
    }

    /// Post-traitement complet, celui du traitement : le lexique y est arbitré par le
    /// correcteur orthographique du système, dans la langue du transcript.
    ///
    /// Le correcteur est un objet d'AppKit dont aucune documentation ne garantit l'emploi hors
    /// du fil principal, où l'éditeur de l'application s'en sert aussi : il n'est consulté que
    /// là, et seulement pour les mots qu'une entrée du lexique pourrait réécrire.
    ///
    /// - Parameter language: langue du transcript, qui décide de la liste d'hésitations et du
    ///   dictionnaire. Absente ou inconnue, aucune hésitation n'est retirée et tout mot passe
    ///   pour connu : l'API publique ne privilégie aucune langue, pas même celle de
    ///   l'interface, qui n'a rien à voir avec celle du fichier.
    public static func apply(
        _ options: Options, to words: [TranscribedWord], language: String? = nil
    ) async -> [TranscribedWord] {
        guard !options.lexicon.isEmpty else {
            return apply(options, to: words, language: language, isKnownWord: { _ in true })
        }
        let queries = dictionaryQueries(options, in: words)
        let known = await LanguageDictionary.knownWords(among: queries, language: language)
        return apply(options, to: words, language: language, isKnownWord: { known.contains($0) })
    }

    /// Version synchrone, sans correcteur : tout mot y passe pour connu, si bien que le
    /// lexique n'y rétablit que la casse et les accents d'un nom écrit avec sa majuscule.
    /// Le traitement emploie la version asynchrone.
    public static func apply(
        _ options: Options, to words: [TranscribedWord], language: String? = nil
    ) -> [TranscribedWord] {
        apply(options, to: words, language: language, isKnownWord: { _ in true })
    }

    /// - Parameter isKnownWord: le mot appartient-il à la langue du texte ? Voir
    ///   `closestLexiconEntry`.
    static func apply(
        _ options: Options, to words: [TranscribedWord], language: String?,
        isKnownWord: (String) -> Bool
    ) -> [TranscribedWord] {
        guard !options.isIdentity else { return words }
        var result = words

        if options.removeFillers {
            // Une liste explicite dans les options prime, sinon on la choisit selon la langue.
            let list = options.fillers.isEmpty ? Options.fillers(for: language) : options.fillers
            if !list.isEmpty {
                let fillers = Set(list.map(fillerKey))
                result = result.filter { !fillers.contains(fillerKey($0.text)) }
            }
        }

        if !options.lexicon.isEmpty {
            let entries = options.lexicon.filter { !$0.isEmpty }
            result = result.map { word in
                var word = word
                if let corrected = closestLexiconEntry(
                    for: word.text, in: entries, isKnownWord: isKnownWord)
                {
                    word.text = preservingTrailingPunctuation(of: word.text, replacedBy: corrected)
                }
                return word
            }
        }

        for rule in options.replacements {
            result = applyReplacement(rule, to: result)
        }

        return result
    }

    /// Applique une règle sur le texte complet du mot, avec ou sans expression régulière.
    static func applyReplacement(_ rule: Replacement, to words: [TranscribedWord])
        -> [TranscribedWord]
    {
        guard !rule.pattern.isEmpty else { return words }
        if rule.isRegex {
            let options: NSRegularExpression.Options = rule.caseSensitive ? [] : [.caseInsensitive]
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: options) else {
                return words
            }
            return words.compactMap { word in
                var word = word
                let range = NSRange(word.text.startIndex..., in: word.text)
                word.text = regex.stringByReplacingMatches(
                    in: word.text, options: [], range: range, withTemplate: rule.replacement)
                return word.text.isEmpty ? nil : word
            }
        }
        let compareOptions: String.CompareOptions = rule.caseSensitive ? [] : [.caseInsensitive]
        return words.compactMap { word in
            var word = word
            word.text = word.text.replacingOccurrences(
                of: rule.pattern, with: rule.replacement, options: compareOptions)
            return word.text.isEmpty ? nil : word
        }
    }

    // MARK: - Lexique

    /// Longueur minimale d'une entrée pour qu'un mot mal transcrit puisse y être ramené. En
    /// deçà, une lettre de différence suffit à tomber sur un vrai mot : avec « Léa » ou
    /// « Luc » au lexique, chaque « les » et chaque « lui » étaient réécrits.
    static let minimumFuzzyEntryLength = 6

    /// Corrige un mot vers une entrée du lexique si la ressemblance est forte et sans ambiguïté.
    ///
    /// Le lexique sert à imposer des noms propres et du jargon, l'usage que l'aide recommande :
    /// y mettre les prénoms des participants réécrivait les mots courants qui leur
    /// ressemblent, « cette année » en « cette Anne », « ce matin » en « ce Martin ». Deux
    /// règles l'empêchent. Un mot que la langue connaît n'est jamais ramené vers une entrée
    /// voisine, seul un mot inconnu (« Kubernetis ») peut l'être. Et un mot connu écrit en
    /// minuscules garde sa forme même s'il égale une entrée à la casse près : « pierre » reste
    /// une pierre avec « Pierre » au lexique.
    ///
    /// - Parameter isKnownWord: le mot appartient-il à la langue du texte ? Sans
    ///   dictionnaire pour cette langue, la réponse doit être oui : mieux vaut laisser un nom
    ///   mal écrit que remplacer un vrai mot.
    static func closestLexiconEntry(
        for word: String, in lexicon: [String], isKnownWord: (String) -> Bool
    ) -> String? {
        let stripped = word.trimmingCharacters(in: CharacterSet.punctuationCharacters)
        let candidate = normalize(stripped)
        guard candidate.count >= 3 else { return nil }
        let capitalized = stripped.first?.isUppercase == true
        for entry in lexicon where normalize(entry) == candidate {
            if entry == stripped { return nil }
            if !capitalized, isKnownWord(stripped) { return nil }
            return entry
        }
        var best: (entry: String, distance: Int)?
        for entry in lexicon {
            let target = normalize(entry)
            guard target.count >= minimumFuzzyEntryLength,
                abs(target.count - candidate.count) <= 2,
                target.first == candidate.first
            else { continue }
            let distance = levenshtein(candidate, target)
            // Deux lettres d'écart dès sept lettres : « Sarkosi » pour « Sarkozy ». Le risque
            // de cette tolérance, ramener un vrai mot vers un nom, est écarté par le
            // dictionnaire, qui seul autorise la correction.
            let tolerance = target.count >= 7 ? 2 : 1
            guard distance <= tolerance else { continue }
            if distance < (best?.distance ?? Int.max) { best = (entry, distance) }
        }
        // Le dictionnaire n'est consulté qu'en présence d'une entrée voisine : l'interroger pour
        // chaque mot d'un document de trois heures coûterait des dizaines de milliers d'appels.
        guard let best, !isKnownWord(stripped) else { return nil }
        return best.entry
    }

    /// Mots sur lesquels `closestLexiconEntry` interrogera le dictionnaire, à lui soumettre
    /// d'un bloc avant de corriger.
    static func dictionaryQueries(_ options: Options, in words: [TranscribedWord]) -> Set<String> {
        let entries = options.lexicon.filter { !$0.isEmpty }
        guard !entries.isEmpty else { return [] }
        var asked: Set<String> = []
        for word in words {
            // Répondre « inconnu » mène chaque mot aussi loin qu'il peut aller : toute question
            // que la correction pourrait poser est ainsi posée ici.
            _ = closestLexiconEntry(
                for: word.text, in: entries,
                isKnownWord: { asked.insert($0); return false })
        }
        return asked
    }

    static func preservingTrailingPunctuation(of original: String, replacedBy replacement: String)
        -> String
    {
        let trailing = original.reversed().prefix { $0.isPunctuation }
        return replacement + String(trailing.reversed())
    }

    /// Clé de comparaison du lexique : casse, accents et ponctuation ignorés. Le repli des
    /// accents y est voulu, le lexique servant justement à rétablir un nom propre mal accentué.
    static func normalize(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr"))
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
    }

    /// Clé de comparaison des hésitations : casse et ponctuation ignorées, accents conservés.
    ///
    /// Contrairement à `normalize`, les diacritiques ne sont pas repliés. Dans presque toutes
    /// les langues couvertes l'accent porte le sens, et une hésitation de deux ou trois lettres
    /// privée du sien tombe sur un vrai mot : « îî » devenait « ii » et emportait le clitique
    /// roumain « îi » (« îi spun »), « öö » devenait « oo », forme parlée de l'impératif
    /// finnois « ole » (« oo hiljaa »), « öh » (finnois, suédois) devenait l'interjection
    /// « oh » et « äh » l'allemand « ah ». Rattraper une transcription qui perd ses accents
    /// ne vaut pas la suppression d'un vrai mot : sans repli, le filtre ne peut que retirer
    /// moins de mots, jamais plus.
    static func fillerKey(_ text: String) -> String {
        text.folding(options: [.caseInsensitive], locale: Locale(identifier: "fr"))
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
    }

    static func levenshtein(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs), b = Array(rhs)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}

/// Mots que la langue du texte connaît, d'après le correcteur orthographique du système.
///
/// Le correcteur sert d'arbitre au lexique : il sait que « année », « matin » ou « pierre »
/// sont des mots, et que « Kubernetis » n'en est pas un. Pour une langue sans dictionnaire
/// installé (estonien, letton, maltais), ou un texte dont la langue n'a pas été établie, il
/// ne sait rien dire : tout mot passe alors pour connu, ce qui ne laisse au lexique que les
/// corrections de casse et d'accents des noms.
///
/// Sur l'acteur principal : `NSSpellChecker` est un objet d'AppKit partagé avec les vues de
/// texte de l'application, et aucune documentation ne garantit son emploi hors du fil
/// principal.
@MainActor
enum LanguageDictionary {

    /// Les mots de `words` que le dictionnaire de `language` connaît.
    static func knownWords(among words: Set<String>, language: String?) -> Set<String> {
        guard !words.isEmpty, let language, let code = spellCheckerLanguage(for: language) else {
            return words
        }
        let checker = NSSpellChecker.shared
        return words.filter { word in
            checker.checkSpelling(
                of: word, startingAt: 0, language: code, wrap: false,
                inSpellDocumentWithTag: 0, wordCount: nil
            ).location == NSNotFound
        }
    }

    /// Code de dictionnaire du correcteur pour une langue, nil quand aucun ne convient.
    static func spellCheckerLanguage(for code: String) -> String? {
        let base = code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)
            ?? code
        let available = NSSpellChecker.shared.availableLanguages
        if available.contains(code) { return code }
        if available.contains(base) { return base }
        return available.sorted().first { $0.hasPrefix(base + "_") }
    }
}
