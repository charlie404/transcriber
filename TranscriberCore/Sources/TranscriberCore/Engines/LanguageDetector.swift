import Foundation
import NaturalLanguage

/// Détection de langue à partir du texte transcrit (ASR-03), entièrement locale.
public enum LanguageDetector {

    public static func detect(in text: String) -> String? {
        let sample = String(text.prefix(2000)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard sample.count >= 12 else { return nil }
        return identify(sample)?.language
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

    /// Langues proposées que le reconnaisseur du système ne connaît pas : contraint sur l'une
    /// d'elles, il ne rend aucune hypothèse. Laissé libre, il les classait toujours ailleurs,
    /// 0 phrase juste sur 75 : l'estonien en finnois, le slovène en croate, le maltais en
    /// polonais, le letton et le lituanien en slovaque ou en croate.
    public static let systemUnrecognizedCodes: Set<String> = ["et", "lv", "lt", "mt", "sl"]

    /// Le reconnaisseur du système peut-il dire qu'un passage est dans cette langue ? La
    /// reprise des dérives de langue en dépend : sans lui, elle prendrait pour étrangère
    /// chaque phrase du document.
    public static func isVerifiable(_ code: String) -> Bool {
        !systemUnrecognizedCodes.contains(baseCode(code))
    }

    /// Langue retenue, avec sa certitude entre 0 et 1.
    struct Guess: Sendable, Hashable {
        let language: String
        let confidence: Double
    }

    /// Hypothèses possibles : les langues que les modèles de transcription savent produire.
    /// Sans cette contrainte, un texte russe pouvait sortir kazakh avec une certitude de 1,00,
    /// et un extrait hongrois roumain.
    static let candidateLanguages: [NLLanguage] =
        (supportedCodes.filter { isVerifiable($0) } + ["ja"]).map { NLLanguage($0) }

    static func identify(_ text: String) -> Guess? {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = candidateLanguages
        recognizer.processString(text)
        let system = recognizer.languageHypotheses(withMaximum: 3)
            .max(by: { $0.value < $1.value })
            .map { Guess(language: $0.key.rawValue, confidence: $0.value) }
        return LanguageCues.refine(text, system: system) ?? system
    }

    static func baseCode(_ code: String) -> String {
        code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.lowercased() }
            ?? code.lowercased()
    }
}


/// Indices propres aux cinq langues que le reconnaisseur du système ignore.
///
/// Ce ne sont pas des statistiques mais des faits d'orthographe et de grammaire. Le letton
/// est la seule des vingt-cinq langues à écrire ā, ē, ī, ķ, ļ, ņ et ģ ; le lituanien, la
/// seule à écrire ė, į et ų ; le maltais, la seule à écrire ħ, ġ et ċ. L'estonien écrit õ
/// et ü là où le finnois n'a que y, et ses mots finissent souvent sur une consonne
/// (« -st », « -ks », « -ga », « -sse ») là où le finnois finit sur une voyelle. Le slovène
/// n'a pas de lettre à lui, mais il s'écrit sans ć ni đ, que le croate emploie, et ses mots
/// outils diffèrent : « in » et non « i » pour « et », « v » et non « u » pour « dans »,
/// « ki », « tudi », « kot », « zelo », « bo ».
enum LanguageCues {

    /// Mots outils propres à chaque langue, en minuscules : un mot partagé avec une langue
    /// voisine ne départage rien et n'y figure pas.
    static let distinctiveWords: [String: Set<String>] = [
        "et": [
            "on", "ei", "et", "see", "ka", "oli", "mis", "kui", "aga", "või", "ning", "selle",
            "oma", "kes", "siis", "nii", "veel", "mida", "juba", "pole", "olid", "seda", "nad",
            "tema", "need", "mille", "kus", "üle", "kõik", "väga", "ainult", "pärast", "enne",
            "ilma", "koos", "vastu", "samuti", "kuid", "mitte", "oleks", "olnud", "seal", "siin",
            "tõttu", "sest", "ehk", "kas", "mõne", "neid", "sellest", "umbes", "ta", "nende",
            "kuni", "ehkki", "mitmeid", "ühe", "üks", "kaks", "teise", "seega",
        ],
        "fi": [
            "että", "se", "mutta", "kun", "tai", "myös", "joka", "ovat", "hän", "kuin", "sen",
            "mitä", "ole", "jo", "niin", "vain", "nyt", "sitä", "olla", "jotka", "tämä", "siitä",
            "kanssa", "hänen", "mukaan", "yli", "ennen", "jälkeen", "kaikki", "vielä", "voi",
            "eivät", "joten", "koska", "sekä", "noin", "ei", "on", "oli", "et",
        ],
        "lv": [
            "un", "ir", "ar", "par", "no", "uz", "ka", "bet", "arī", "kā", "tas", "viņš", "viņa",
            "šo", "šī", "kas", "lai", "vai", "jau", "tikai", "pēc", "vēl", "līdz", "tika", "bija",
            "būt", "var", "nav", "tā", "tie", "kad", "kur", "pie", "starp", "gadā", "kopš",
            "tomēr", "jo", "tad", "savu", "viņi", "ļoti",
        ],
        "lt": [
            "ir", "yra", "kad", "su", "bet", "į", "iš", "kaip", "tai", "jis", "ji", "buvo",
            "nuo", "dėl", "apie", "už", "per", "taip", "kuris", "kuri", "jo", "jų", "šis", "tik",
            "dar", "jau", "gali", "būti", "kai", "nėra", "arba", "jie", "kur", "tačiau", "labai",
            "metų", "kurie", "savo", "ar", "po", "prie",
        ],
        "mt": [
            "il", "u", "ta", "li", "fil", "għal", "minn", "huwa", "hija", "kien", "kienet",
            "dan", "din", "ma", "bħala", "wara", "iżda", "jew", "kif", "biex", "fejn", "meta",
            "anke", "aktar", "huma", "kienu", "dawn", "mal", "tal", "lil", "bil", "sa", "għandu",
            "tiegħu", "tagħha", "ukoll", "hemm", "kull", "se", "mhux", "xi", "tat", "tad", "fl",
            "fid", "fit", "ir", "id", "it", "is", "l",
        ],
        "sl": [
            "in", "v", "so", "ki", "kot", "tudi", "zelo", "lahko", "če", "saj", "bo", "bodo",
            "boste", "bodite", "bom", "morda", "kjer", "ker", "vendar", "čeprav", "nekaj",
            "skoraj", "večina", "ampak", "nato", "zato", "le", "še", "ter", "kar", "jih", "sta",
            "naj", "zdaj", "z", "vsak", "vsi", "vse", "njihov", "njihovi", "okoli", "več",
            "kakor", "sedaj", "tukaj", "bil", "zaradi", "leta", "brez", "danes", "včeraj",
            "kdo", "kaj", "kje", "kdaj", "zakaj", "nič", "ničesar", "jo", "njegova", "njena",
        ],
        "hr": [
            "i", "u", "su", "koji", "koja", "koje", "kojeg", "kojem", "kao", "također", "vrlo",
            "jako", "može", "mogu", "ako", "već", "će", "ćete", "ćemo", "ću", "jer", "dok",
            "gdje", "kada", "nakon", "prije", "zbog", "između", "sve", "svi", "svaki", "ovaj",
            "ova", "ovo", "taj", "nego", "treba", "bez", "još", "samo", "bio", "nije", "nisu",
            "ima", "imaju", "godine", "među", "tko", "što", "oko", "preko", "kojom", "kojima",
            "kojoj", "kod", "uz", "sa", "danas", "jučer", "vrijeme", "zašto", "gdje", "kad",
        ],
        "sk": [
            "a", "sa", "že", "sú", "pre", "aj", "alebo", "bol", "bola", "boli", "ktorý",
            "ktorá", "ktoré", "aby", "však", "tiež", "veľmi", "keď", "ako", "ale", "už", "nie",
            "medzi", "podľa", "ich", "jeho", "jej", "tento", "táto", "toto",
        ],
        "cs": [
            "a", "se", "že", "jsou", "pro", "nebo", "byl", "byla", "byli", "který", "která",
            "které", "aby", "však", "také", "velmi", "když", "jako", "ale", "už", "není",
            "mezi", "podle", "jejich", "jeho", "její", "tento", "tato", "toto",
        ],
        "pl": [
            "w", "się", "nie", "że", "jest", "jak", "przez", "który", "która", "które", "czy",
            "jego", "jej", "oraz", "był", "była", "są", "także", "bardzo", "gdy", "gdzie",
            "tylko", "już", "ten", "tym",
        ],
    ]

    /// Lettres qu'une seule des vingt-cinq langues proposées emploie.
    static let exclusiveLetters: [String: Set<Character>] = [
        "lv": ["ā", "ē", "ī", "ķ", "ļ", "ņ", "ģ"],
        "lt": ["ė", "į", "ų"],
        "mt": ["ħ", "ġ", "ċ"],
    ]

    /// Lettres du polonais que le lituanien n'emploie pas : sans elles, ą et ę désignent le
    /// lituanien.
    static let polishOnlyLetters: Set<Character> = ["ł", "ń", "ó", "ś", "ź", "ż", "ć"]

    /// Terminaisons de cas que le finnois écrit avec une voyelle finale, et que l'estonien
    /// écrit sans elle.
    static let finnishEndings = [
        "ssa", "ssä", "sta", "stä", "lla", "llä", "lta", "ltä", "ksi", "nsa", "nsä", "mme",
        "tte", "vat", "vät", "ään", "ttä", "tta", "sti", "isi",
    ]
    static let estonianEndings = ["st", "ks", "ga", "sse", "lt", "le", "de", "te", "id", "dele"]

    /// Langues avec lesquelles le reconnaisseur confond l'estonien et le slovène : la seule
    /// où il les range presque toujours. Contredire une autre hypothèse ferait plus de mal
    /// que de bien, les mots outils de ces deux langues se retrouvant ailleurs (« et » est
    /// aussi l'article danois, « v » la préposition tchèque).
    static let confusedWith: [String: Set<String>] = [
        "et": ["fi", "hu"],
        "sl": ["hr", "sk", "cs", "pl", "bs", "sr"],
    ]

    /// Alphabets de l'estonien et du slovène, lettres d'emprunt comprises. Un texte qui
    /// porte d'autres lettres (le ě tchèque, le ł polonais, le ć croate, le å danois) n'est
    /// écrit dans aucune des deux.
    static let estonianAlphabet = Set("abcdefghijklmnopqrstuvwxyzšžõäöü")
    static let sloveneAlphabet = Set("abcčdefghijklmnopqrsštuvwxyzž")

    /// Part des lettres du texte étrangères à un alphabet.
    static func foreignShare(_ letters: [Character], alphabet: Set<Character>) -> Double {
        Double(letters.filter { !alphabet.contains($0) }.count) / Double(letters.count)
    }

    /// Corrige l'hypothèse du système quand le texte porte les indices de l'une des cinq
    /// langues qu'il ignore. Rend nil quand rien ne justifie de la contredire.
    static func refine(_ text: String, system: LanguageDetector.Guess?) -> LanguageDetector.Guess? {
        let lowered = text.lowercased()
        let letters = Array(lowered.filter(\.isLetter))
        guard !letters.isEmpty else { return nil }
        let words = lowered
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return nil }
        let letterSet = Set(letters)

        func share(_ language: String) -> Double {
            guard let list = distinctiveWords[language] else { return 0 }
            return Double(words.filter { list.contains($0) }.count) / Double(words.count)
        }
        func count(_ set: Set<Character>) -> Int { letters.filter { set.contains($0) }.count }
        let systemLanguage = system.map { LanguageDetector.baseCode($0.language) }
        let systemConfidence = system?.confidence ?? 0
        // Un nom propre isolé ne fait pas une langue : un texte que le système tient
        // fermement pour une langue sans rapport garde son hypothèse.
        func plausible(_ language: String) -> Bool {
            guard let systemLanguage else { return true }
            return confusedWith[language]?.contains(systemLanguage) == true || systemConfidence < 0.6
        }
        func guess(_ language: String, _ strength: Double) -> LanguageDetector.Guess {
            LanguageDetector.Guess(language: language, confidence: min(1, 0.6 + max(0, strength)))
        }

        // Lettres exclusives : une densité d'au moins une lettre sur cent, sur deux
        // occurrences au moins, ne laisse pas de doute ; une seule occurrence doit être
        // appuyée par les mots outils de la langue, un nom propre pouvant la porter.
        var evidence: [String: Int] = [:]
        for (language, set) in exclusiveLetters { evidence[language] = count(set) }
        // ū est commun au letton et au lituanien, ą et ę au lituanien et au polonais.
        let sharedU = letters.filter { $0 == "ū" }.count
        if evidence["lv", default: 0] == 0 { evidence["lt", default: 0] += sharedU }
        if evidence["lt", default: 0] == 0 { evidence["lv", default: 0] += sharedU }
        if letterSet.isDisjoint(with: polishOnlyLetters), evidence["lt", default: 0] > 0 {
            evidence["lt", default: 0] += letters.filter { $0 == "ą" || $0 == "ę" }.count
        }
        let ranked = evidence.filter { $0.value > 0 }
            .sorted { ($0.value, $1.key) > ($1.value, $0.key) }
        if let (language, occurrences) = ranked.first {
            let density = Double(occurrences) / Double(letters.count)
            if occurrences >= 2, density >= 0.01 {
                return guess(language, density * 20)
            }
            if share(language) >= 0.15, systemConfidence < 0.9 || systemLanguage == nil {
                return guess(language, share(language))
            }
        }

        // L'estonien face au finnois et au hongrois.
        if plausible("et"), foreignShare(letters, alphabet: estonianAlphabet) < 0.01 {
            let markers = letters.filter { $0 == "õ" || $0 == "ü" }.count
            let estonian =
                Double(words.filter { w in estonianEndings.contains { w.count > 3 && w.hasSuffix($0) } }.count)
                + Double(words.filter { distinctiveWords["et"]!.contains($0) }.count)
                + 2 * Double(markers)
            let finnish =
                Double(words.filter { w in finnishEndings.contains { w.count > 3 && w.hasSuffix($0) } }.count)
                + Double(words.filter { distinctiveWords["fi"]!.contains($0) }.count)
                + 2 * Double(letters.filter { $0 == "y" }.count)
            if estonian >= 2, estonian > finnish * 1.5 {
                return guess("et", (estonian - finnish) / Double(words.count))
            }
        }

        // Le slovène face au croate et aux langues tchèque, slovaque et polonaise.
        if plausible("sl"), foreignShare(letters, alphabet: sloveneAlphabet) < 0.01 {
            let slovene = share("sl")
            let rivals = ["hr", "sk", "cs", "pl"].map(share).max() ?? 0
            if slovene >= 0.06, slovene > rivals * 1.5 + 0.02 {
                return guess("sl", slovene - rivals)
            }
        }
        return nil
    }
}
