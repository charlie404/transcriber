import Foundation
import NaturalLanguage

/// Mots porteurs de sens d'un texte, et proximité entre deux mots selon le plongement de mots
/// du système.
///
/// C'est le socle de la recherche par le sens et de la sélection des passages qui répondent à
/// une question. Le plongement de phrase du système, employé jusqu'ici, classait mal : mesuré
/// sur le corpus de l'audit (deux entretiens français, seize passages, douze requêtes
/// reformulées sans reprendre les mots du texte), il mettait le passage attendu en tête trois
/// fois sur douze, et ses scores restaient groupés entre 0,73 et 0,89 quel que soit le passage,
/// si bien qu'aucun seuil ne séparait le pertinent du reste. Apparier chaque mot de la requête
/// au mot le plus proche du passage le met en tête huit fois sur douze ; sur un corpus anglais
/// du même type, dix fois sur dix au lieu de huit. Ce sont les mots qui portent le sens :
/// « écoliers » rejoint « enfants de l'école », « commune » rejoint « mairie », quand la phrase
/// entière se noie dans ce que tous les passages ont en commun.
enum SemanticTerms {

    /// Classes lexicales retenues. Articles, prépositions et pronoms ne disent rien du sujet
    /// d'un passage ; les écarter par leur classe plutôt que par une liste de mots vides vaut
    /// pour toutes les langues que l'étiqueteur connaît.
    static let keptClasses: Set<NLTag> = [.noun, .verb, .adjective, .adverb, .otherWord, .number]

    /// Similarité cosinus en dessous de laquelle deux mots sont tenus pour sans rapport.
    ///
    /// Mesuré sur le plongement français : des mots sans lien (« voiture », « jardin ») sont à
    /// 0,19 ou 0,21, des mots voisins (« commune », « mairie » ; « écoliers », « enfants ») à
    /// 0,41 ou 0,43. Sans ce plancher, un long passage accumule de petites similarités
    /// fortuites et passe devant un passage court qui contient le bon mot.
    static let similarityFloor: Double = 0.3

    /// Pénalité de longueur : un passage long a plus de chances de contenir, par hasard, un
    /// mot proche de chaque mot de la requête.
    static let lengthPenalty: Double = 0.1

    // MARK: - Langues

    /// Identifiant de langue pour lequel le système fournit à la fois le plongement de mots et
    /// l'étiqueteur de classes lexicales, ou nil quand l'un des deux manque.
    ///
    /// La forme réduite (« pt-BR » donne « pt ») ne débloque aucune langue de plus : elle sert
    /// de filet pour un identifiant que le moteur ne reconnaîtrait pas tel quel.
    static func resolvedIdentifier(for code: String?) -> String? {
        guard let code else { return nil }
        for candidate in SemanticIndex.embeddingCandidates(for: code) {
            let language = NLLanguage(rawValue: candidate)
            guard NLEmbedding.wordEmbedding(for: language) != nil else { continue }
            guard NLTagger.availableTagSchemes(for: .word, language: language).contains(.lexicalClass)
            else { continue }
            return candidate
        }
        return nil
    }

    static func isSupported(_ code: String?) -> Bool {
        resolvedIdentifier(for: code) != nil
    }

    static func embedding(for identifier: String) -> NLEmbedding? {
        NLEmbedding.wordEmbedding(for: NLLanguage(rawValue: identifier))
    }

    // MARK: - Termes

    /// Termes d'un texte : le lemme de chaque mot porteur de sens quand le plongement le
    /// connaît, sinon le mot en minuscules. Chaque terme n'apparaît qu'une fois.
    ///
    /// Le lemme rapproche les formes d'un même mot (« tramways » et « tramway », « sèment » et
    /// « semer ») ; le mot tel quel garde les noms propres et les chiffres, que le plongement
    /// ne connaît pas mais qui valent une correspondance exacte.
    static func terms(
        in text: String, language: NLLanguage, embedding: NLEmbedding, tagger: NLTagger
    ) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        tagger.string = trimmed
        let range = trimmed.startIndex..<trimmed.endIndex
        tagger.setLanguage(language, range: range)
        var seen = Set<String>()
        var result: [String] = []
        tagger.enumerateTags(
            in: range, unit: .word, scheme: .lexicalClass,
            options: [.omitPunctuation, .omitWhitespace]
        ) { tag, tokenRange in
            guard let tag, keptClasses.contains(tag) else { return true }
            let word = String(trimmed[tokenRange]).lowercased()
            guard word.count > 1, word.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
            else { return true }
            var term = word
            if let lemma = tagger.tag(at: tokenRange.lowerBound, unit: .word, scheme: .lemma).0?
                .rawValue.lowercased(),
                !lemma.isEmpty, lemma.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                embedding.contains(lemma)
            {
                term = lemma
            }
            if seen.insert(term).inserted { result.append(term) }
            return true
        }
        return result
    }

    /// Termes stockés en base : séparés par une espace, aucun terme n'en contenant.
    static func joined(_ terms: [String]) -> String {
        terms.joined(separator: " ")
    }

    // MARK: - Proximité

    /// Proximité de deux termes ramenée entre 0 et 1, le plancher retranché.
    ///
    /// `NLEmbedding.distance(…, .cosine)` ne rend pas 1 − cos mais la distance euclidienne
    /// entre vecteurs normalisés, soit √(2 − 2 cos) : vérifié sur douze paires, « écoliers » et
    /// « écolier » donnent cos 0,760 et une distance de 0,692. Lire cette distance comme
    /// 1 − cos écrasait toutes les proximités sous zéro.
    static func similarity(_ left: String, _ right: String, embedding: NLEmbedding) -> Float {
        if left == right { return 1 }
        let distance = embedding.distance(between: left, and: right, distanceType: .cosine)
        guard distance.isFinite, distance >= 0, distance < 2 else { return 0 }
        let cosine = 1 - distance * distance / 2
        let value = (cosine - similarityFloor) / (1 - similarityFloor)
        return Float(max(0, min(1, value)))
    }
}

/// Score d'un ensemble de passages pour une requête, par appariement doux des termes.
///
/// Chaque terme de la requête prend la meilleure proximité qu'il trouve parmi les termes du
/// passage ; les termes rares dans le corpus pèsent plus que les termes partout présents
/// (pondération IDF), et le total est légèrement pénalisé par la longueur du passage. Les
/// proximités sont calculées une fois par terme du vocabulaire, pas une fois par passage :
/// c'est ce qui rend le parcours d'une bibliothèque de plusieurs dizaines de milliers de
/// passages compatible avec une recherche lancée à la frappe.
struct SoftTermScorer {

    /// Proximité de chaque terme de la requête à chaque terme du vocabulaire.
    private let table: [[Float]]
    private let weights: [Double]
    private let weightSum: Double

    let queryTermCount: Int

    /// - Parameters:
    ///   - queryTerms: termes de la requête, sans doublon.
    ///   - vocabulary: termes distincts des passages ; leurs indices servent d'identifiants.
    ///   - documentFrequency: nombre de passages qui contiennent chaque terme du vocabulaire.
    ///   - documentCount: nombre de passages du corpus.
    init(
        queryTerms: [String], vocabulary: [String], documentFrequency: [Int], documentCount: Int,
        embedding: NLEmbedding
    ) {
        let index = Dictionary(
            vocabulary.enumerated().map { ($0.element, $0.offset) },
            uniquingKeysWith: { first, _ in first })
        let count = Double(max(1, documentCount))
        var table: [[Float]] = []
        var weights: [Double] = []
        for term in queryTerms {
            let frequency = Double(index[term].map { documentFrequency[$0] } ?? 0)
            // IDF de BM25, toujours positive : un terme absent du corpus pèse le plus.
            weights.append(log(1 + (count - frequency + 0.5) / (frequency + 0.5)))
            // Un terme que le plongement ne connaît pas (nom propre, chiffre) ne vaut que par
            // une correspondance exacte : inutile d'interroger le modèle pour chaque mot.
            let known = embedding.contains(term)
            table.append(
                vocabulary.map { word in
                    if word == term { return 1 }
                    return known ? SemanticTerms.similarity(term, word, embedding: embedding) : 0
                })
        }
        self.table = table
        self.weights = weights
        self.weightSum = max(weights.reduce(0, +), .leastNonzeroMagnitude)
        self.queryTermCount = queryTerms.count
    }

    /// Score d'un passage décrit par les identifiants de ses termes, entre 0 et 1.
    func score(_ termIds: [Int32]) -> Double {
        guard !termIds.isEmpty, !table.isEmpty else { return 0 }
        var total = 0.0
        for (position, row) in table.enumerated() {
            var best: Float = 0
            for id in termIds {
                let value = row[Int(id)]
                if value > best { best = value }
            }
            total += weights[position] * Double(best)
        }
        let average = total / weightSum
        return average / (1 + SemanticTerms.lengthPenalty * log(Double(termIds.count)))
    }
}

/// Vocabulaire d'un ensemble de passages, construit au fil de la lecture.
///
/// Les termes sont reconnus sur leurs octets UTF-8, hachés à la main, et non comme des
/// chaînes : le hachage d'une chaîne Swift normalise l'Unicode, et sur 62 779 passages à
/// 200 heures de bibliothèque, découper et hacher les termes comme des `Substring` coûtait
/// 310 ms, soit les trois quarts de la recherche.
struct TermVocabulary: Sendable {
    private(set) var terms: [String] = []
    private(set) var documentFrequency: [Int] = []
    private var buckets: [UInt64: [Int32]] = [:]
    private var termBytes: [[UInt8]] = []
    /// Dernier passage qui a compté chaque terme : un terme répété dans un passage n'y est
    /// compté qu'une fois, sans ensemble à allouer par passage.
    private var lastPassage: [Int32] = []
    private var passage: Int32 = 0

    /// Identifiants des termes d'un passage, chaque terme distinct compté une fois dans la
    /// fréquence documentaire.
    mutating func ids(for joined: String) -> [Int32] {
        var copy = joined
        return copy.withUTF8 { ids(utf8: UnsafeRawBufferPointer($0)) }
    }

    /// Même lecture, sur les octets tels que SQLite les rend, sans créer de chaîne.
    mutating func ids(utf8 data: Data) -> [Int32] {
        data.withUnsafeBytes { ids(utf8: $0) }
    }

    mutating func ids(utf8 buffer: UnsafeRawBufferPointer) -> [Int32] {
        passage += 1
        var result: [Int32] = []
        var start = 0
        let count = buffer.count
        while start < count {
            while start < count, buffer[start] == 0x20 { start += 1 }
            guard start < count else { break }
            var end = start
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            while end < count, buffer[end] != 0x20 {
                hash = (hash ^ UInt64(buffer[end])) &* 0x0000_0100_0000_01b3
                end += 1
            }
            let id = identifier(hash: hash, bytes: UnsafeRawBufferPointer(rebasing: buffer[start..<end]))
            if lastPassage[Int(id)] != passage {
                lastPassage[Int(id)] = passage
                documentFrequency[Int(id)] += 1
                result.append(id)
            }
            start = end
        }
        return result
    }

    private mutating func identifier(hash: UInt64, bytes token: UnsafeRawBufferPointer) -> Int32 {
        if let candidates = buckets[hash] {
            for candidate in candidates where termBytes[Int(candidate)].elementsEqual(token) {
                return candidate
            }
        }
        let id = Int32(terms.count)
        let copy = Array(token)
        termBytes.append(copy)
        terms.append(String(decoding: copy, as: UTF8.self))
        documentFrequency.append(0)
        lastPassage.append(0)
        buckets[hash, default: []].append(id)
        return id
    }
}
