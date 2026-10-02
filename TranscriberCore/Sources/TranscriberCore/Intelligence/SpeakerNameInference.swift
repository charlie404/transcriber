import Foundation

/// Déduit le nom des locuteurs de ce qui se dit dans la transcription.
///
/// Dans un entretien, une réunion ou un podcast, les noms sont presque toujours prononcés
/// (« bonjour Marie », « je suis Paul Martin »). Les nommer à la main reste pourtant la
/// corvée qui suit chaque transcription : la bibliothèque de voix ne sait attribuer que des
/// personnes déjà enrôlées, et un premier fichier ne l'est jamais.
///
/// Deux précautions gouvernent tout ce fichier.
///
/// La première tient à la langue : l'invite désigne chaque locuteur par une étiquette
/// invariante `SPEAKER_01`, jamais par son nom affiché. `Speaker.resolvedName` est rendu dans
/// la langue de l'interface (« Locuteur 1 », « 話者 1 ») ; construire l'invite avec lui
/// casserait l'analyse de la réponse dans huit langues sur neuf.
///
/// La seconde tient au modèle : un petit modèle sur l'appareil invente volontiers un nom
/// plausible. Un nom n'est donc retenu que s'il est prononcé, comme un mot entier, dans ce que
/// disent les locuteurs ; une liste de participants fournie par l'utilisateur fixe en plus
/// l'orthographe et écarte tout autre nom. Les propositions restent des propositions : elles
/// sont présentées à cocher, jamais appliquées d'office.
public enum SpeakerNameInference {

    /// Un nom proposé pour un locuteur donné.
    public struct Proposal: Sendable, Hashable, Identifiable {
        public var id: Int64 { speakerId }
        public let speakerId: Int64
        /// Étiquette invariante utilisée dans l'invite, conservée pour le diagnostic.
        public let label: String
        public let name: String
        /// Nom affiché du locuteur au moment de la proposition (« Speaker 2 », « Locuteur 2 »,
        /// ou un nom déjà donné), à montrer à côté du nom proposé : l'étiquette invariante
        /// `SPEAKER_02` ne dit rien à l'utilisateur.
        public let currentName: String?

        public init(speakerId: Int64, label: String, name: String, currentName: String? = nil) {
            self.speakerId = speakerId
            self.label = label
            self.name = name
            self.currentName = currentName
        }
    }

    /// Réponses qui disent « je ne sais pas » plutôt que de nommer.
    private static let placeholders: Set<String> = [
        "unknown", "n/a", "na", "unclear", "unnamed", "none", "not stated", "not mentioned",
        "inconnu", "indéterminé",
    ]

    // MARK: - Étiquettes

    /// Étiquette invariante d'un locuteur, dans l'ordre d'apparition.
    public static func label(forIndex index: Int) -> String {
        String(format: "SPEAKER_%02d", index + 1)
    }

    /// Associe chaque locuteur du document à son étiquette, dans l'ordre où il prend la
    /// parole : c'est cet ordre que le modèle voit, et il aide à relier une présentation
    /// initiale au bon locuteur.
    public static func labels(for document: TranscriptDocument) -> [(speakerId: Int64, label: String)] {
        var seen: [Int64] = []
        for segment in document.segments {
            guard let id = segment.speakerId, !seen.contains(id) else { continue }
            seen.append(id)
        }
        // Un locuteur qui n'a aucun segment reste candidat : il peut avoir été créé par une
        // correction de diarisation.
        for speaker in document.speakers {
            guard let id = speaker.id, !seen.contains(id) else { continue }
            seen.append(id)
        }
        return seen.enumerated().map { ($0.element, label(forIndex: $0.offset)) }
    }

    /// Transcription mise en forme avec les étiquettes invariantes. Au-delà de `limit`, seuls
    /// le début et la fin sont gardés, sans échantillon du milieu : c'est là qu'on se présente
    /// et qu'on se salue, et la part lue est annoncée comme telle
    /// (`TranscriptCoverage.Method.beginningAndEnd`).
    public static func transcript(
        _ document: TranscriptDocument, labels: [(speakerId: Int64, label: String)],
        limit: Int = 12000
    ) -> String {
        let labelById = Dictionary(uniqueKeysWithValues: labels.map { ($0.speakerId, $0.label) })
        var lines: [String] = []
        for segment in document.segments {
            let label = segment.speakerId.flatMap { labelById[$0] } ?? "SPEAKER_00"
            lines.append("\(label): \(segment.text)")
        }
        let joined = lines.joined(separator: "\n")
        guard joined.count > limit else { return joined }

        let headBudget = limit / 2
        let tailBudget = limit - headBudget
        var head: [String] = []
        var headLength = 0
        for line in lines {
            if headLength + line.count > headBudget { break }
            head.append(line)
            headLength += line.count + 1
        }
        var tail: [String] = []
        var tailLength = 0
        for line in lines.reversed() {
            if tailLength + line.count > tailBudget { break }
            tail.insert(line, at: 0)
            tailLength += line.count + 1
        }
        // Le début porte les présentations, la fin les salutations : ce sont les deux
        // endroits où un nom se prononce.
        return (head + ["[…]"] + tail).joined(separator: "\n")
    }

    // MARK: - Analyse de la réponse

    /// Lit les lignes « SPEAKER_01: Marie Dupont » rendues par le modèle.
    ///
    /// Tolère ce qu'un modèle ajoute spontanément : habillage Markdown, puces, deux-points
    /// pleine chasse des claviers idéographiques, et carte inversée (« Marie: SPEAKER_01 »),
    /// qu'il rend une fois sur dix malgré la consigne.
    public static func parse(_ answer: String, labels: Set<String>) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in answer.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            // Puces et habillage Markdown.
            while let first = line.first, "-*•#>".contains(first) {
                line.removeFirst()
                line = line.trimmingCharacters(in: .whitespaces)
            }
            line = line.replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespaces)

            let separators: [Character] = [":", "：", "="]
            guard let index = line.firstIndex(where: { separators.contains($0) }) else { continue }
            let left = String(line[line.startIndex..<index]).trimmingCharacters(in: .whitespaces)
            let right = String(line[line.index(after: index)...])
                .trimmingCharacters(in: .whitespaces)
            guard !left.isEmpty, !right.isEmpty else { continue }

            if labels.contains(left.uppercased()) {
                result[left.uppercased()] = right
            } else if labels.contains(right.uppercased()) {
                // Carte inversée : le modèle a mis le nom d'abord.
                result[right.uppercased()] = left
            }
        }
        return result
    }

    // MARK: - Assainissement

    /// Nettoie un nom proposé et rend nil quand il ne vaut rien.
    ///
    /// Retire les parenthèses (« Marie Dupont (interviewer) »), le rôle après une virgule
    /// (« Paul, journaliste »), les guillemets, et rejette les formules d'ignorance.
    public static func clean(_ raw: String) -> String? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let open = name.firstIndex(of: "(") { name = String(name[name.startIndex..<open]) }
        if let comma = name.firstIndex(of: ",") { name = String(name[name.startIndex..<comma]) }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”«».·-\u{2013}\u{2014}"))
        guard !name.isEmpty, name.count <= 60 else { return nil }
        guard !placeholders.contains(name.lowercased()) else { return nil }
        // « SPEAKER_02 » comme nom : le modèle a recopié l'étiquette au lieu de nommer.
        guard !name.uppercased().hasPrefix("SPEAKER_") else { return nil }
        // Un nom doit porter au moins une lettre.
        guard name.rangeOfCharacter(from: .letters) != nil else { return nil }
        return name
    }

    /// Retient les propositions défendables.
    ///
    /// Quatre barrières, chacune née d'une invention mesurée.
    ///
    /// 1. Le nom doit être prononcé comme un mot entier, casse et accents ignorés, dans ce que
    ///    disent les locuteurs. Une recherche de sous-chaîne laissait passer « Ana » dans
    ///    « analyse », « Paul » dans « Pauline », et « Speaker » dans les étiquettes que
    ///    l'invite ajoute elle-même.
    /// 2. Une liste de participants fixe l'orthographe et écarte tout autre nom, mais un
    ///    participant n'est proposé que si l'un de ses mots est prononcé : la liste dit qui
    ///    était là, pas qui parle.
    /// 3. Un nom qu'un autre locuteur s'est donné en se présentant (« je m'appelle Claire
    ///    Martin ») n'est pas le sien, même si la proposition correcte manque.
    /// 4. Un nom n'est donné qu'à un locuteur : deux propositions dont l'une a tous ses mots
    ///    dans l'autre désignent la même personne. Sur noms.wav, l'invité qui dit « Merci
    ///    beaucoup Claire » recevait « Claire » quand l'animatrice recevait « Claire Martin ».
    ///    L'ordre de parole ne départage qu'en dernier recours : seul, il donnait le prénom à
    ///    l'invité dès que celui-ci parlait le premier. Perd d'abord celui qui prononce
    ///    lui-même le nom hors d'une formule de présentation, puisqu'on ne dit guère son propre
    ///    nom qu'en se présentant ; à défaut, le nom le plus complet l'emporte, celui sous
    ///    lequel on se présente ou l'on est présenté, le prénom seul étant celui qu'on adresse
    ///    à l'autre.
    public static func proposals(
        from parsed: [String: String], labels: [(speakerId: Int64, label: String)],
        transcript: String, candidates: [String] = []
    ) -> [Proposal] {
        let turns = spokenTurns(in: transcript)
        let spoken = spokenForm(turns.map(\.text).joined(separator: "\n"))
        let candidateByKey = Dictionary(
            candidates.compactMap { candidate -> (String, String)? in
                guard let cleaned = clean(candidate) else { return nil }
                return (fold(cleaned), cleaned)
            }, uniquingKeysWith: { first, _ in first })

        struct Defensible {
            let order: Int
            let proposal: Proposal
            let words: Set<String>
            let saysItThemselves: Bool
        }
        var defensible: [Defensible] = []
        for (order, entry) in labels.enumerated() {
            guard let raw = parsed[entry.label], let cleaned = clean(raw) else { continue }
            let key = fold(cleaned)

            let name: String
            if !candidateByKey.isEmpty {
                guard let match = candidateByKey[key] else { continue }
                // Le prénom seul suffit à prouver la présence : on s'adresse rarement à
                // quelqu'un par son nom complet.
                guard words(of: key).contains(where: { mentions($0, in: spoken) }) else {
                    continue
                }
                name = match
            } else {
                guard mentions(key, in: spoken) else { continue }
                name = cleaned
            }

            let nameWords = words(of: fold(name))
            guard !nameWords.isEmpty else { continue }
            guard !introducedBySomeoneElse(nameWords, label: entry.label, turns: turns) else {
                continue
            }
            defensible.append(
                Defensible(
                    order: order,
                    proposal: Proposal(speakerId: entry.speakerId, label: entry.label, name: name),
                    words: nameWords,
                    saysItThemselves: saysTheName(nameWords, label: entry.label, turns: turns)))
        }

        // Les plus défendables d'abord ; une proposition n'est écartée que si elle dispute son
        // nom à une proposition déjà retenue.
        let ranked = defensible.sorted { left, right in
            if left.saysItThemselves != right.saysItThemselves { return !left.saysItThemselves }
            if left.words.count != right.words.count { return left.words.count > right.words.count }
            return left.order < right.order
        }
        var retained: [Defensible] = []
        for candidate in ranked {
            let clashes = retained.contains { other in
                candidate.words.isSubset(of: other.words) || other.words.isSubset(of: candidate.words)
            }
            if !clashes { retained.append(candidate) }
        }
        return retained.sorted { $0.order < $1.order }.map(\.proposal)
    }

    // MARK: - Ce qui est prononcé

    /// Répliques de la transcription envoyée au modèle, étiquette séparée du texte. Les
    /// marques d'ellipse et les lignes sans étiquette sont gardées comme texte sans locuteur.
    static func spokenTurns(in transcript: String) -> [(label: String?, text: String)] {
        transcript.components(separatedBy: .newlines).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed != "[…]" else { return nil }
            if trimmed.hasPrefix("SPEAKER_"), let colon = trimmed.firstIndex(of: ":") {
                let label = String(trimmed[trimmed.startIndex..<colon])
                let text = String(trimmed[trimmed.index(after: colon)...])
                    .trimmingCharacters(in: .whitespaces)
                return (label, text)
            }
            return (nil, trimmed)
        }
    }

    /// Forme comparable : minuscules, sans accents, apostrophes typographiques ramenées sur
    /// l'apostrophe droite, espaces normalisées.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{02BC}", with: "'")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Forme dans laquelle on cherche un nom prononcé : repliée, apostrophes changées en
    /// espaces.
    ///
    /// Pour les frontières de mot d'Unicode, une apostrophe entre deux lettres ne sépare rien :
    /// « qu'Anne », « d'Alice » ou « Paul's » forment un seul mot, et un nom dit seulement
    /// ainsi passait pour jamais prononcé. L'élision est pourtant la règle en français et en
    /// italien devant un prénom qui commence par une voyelle.
    static func spokenForm(_ text: String) -> String {
        fold(text).replacingOccurrences(of: "'", with: " ")
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
    }

    /// Mots d'un nom replié, au moins deux lettres chacun.
    static func words(of folded: String) -> Set<String> {
        Set(
            folded.components(separatedBy: CharacterSet.letters.inverted)
                .filter { $0.count >= 2 })
    }

    /// Vrai quand `name`, déjà replié, est prononcé comme une suite de mots entiers dans
    /// `spoken`, déjà mis sous forme prononcée (`spokenForm`).
    static func mentions(_ name: String, in spoken: String) -> Bool {
        !wholeWordRanges(of: spokenForm(name), in: spoken).isEmpty
    }

    /// Positions où `word` figure comme une suite de mots entiers.
    ///
    /// Les frontières de mot sont celles d'Unicode (ICU) : elles découpent aussi le japonais
    /// et le chinois, qui n'ont pas d'espaces, au lieu de tenir un nom pour introuvable.
    static func wholeWordRanges(of word: String, in text: String) -> [Range<String.Index>] {
        guard !word.isEmpty else { return [] }
        let pattern = "\\b" + NSRegularExpression.escapedPattern(for: word) + "\\b"
        guard
            let expression = try? NSRegularExpression(
                pattern: pattern, options: [.useUnicodeWordBoundaries])
        else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return expression.matches(in: text, range: range).compactMap { Range($0.range, in: text) }
    }

    /// Formules par lesquelles on se présente, sous forme prononcée. Une formule n'est lue que
    /// suivie immédiatement du nom : « je suis ravi » ne présente personne.
    ///
    /// « this is » et l'italien « sono » n'y figurent pas : ils présentent un tiers aussi bien
    /// que soi-même (« This is Paul Dubois, our guest », « Questi sono Paolo e Marco »), et
    /// l'animateur qui annonçait son invité faisait refuser à celui-ci son propre nom.
    static let selfIntroductions = [
        "je m'appelle", "je suis", "moi c'est", "mon nom est", "my name is", "i'm", "i am",
        "me llamo", "mi nombre es", "soy", "ich heisse", "ich bin", "mein name ist",
        "mi chiamo", "il mio nome e", "me chamo", "meu nome e", "chamo-me", "sou", "sou o",
        "sou a", "ik heet", "ik ben", "mijn naam is", "我叫", "我是",
    ].map { spokenForm($0) }

    /// Vrai quand un autre locuteur que `label` s'est présenté sous l'un des mots du nom.
    static func introducedBySomeoneElse(
        _ nameWords: Set<String>, label: String, turns: [(label: String?, text: String)]
    ) -> Bool {
        turns.contains { turn in
            guard let speaker = turn.label, speaker != label else { return false }
            return occurrences(of: nameWords, in: turn.text).contains { $0.introduced }
        }
    }

    /// Vrai quand `label` prononce lui-même l'un des mots du nom hors d'une formule de
    /// présentation : il s'adresse alors à quelqu'un, ou parle d'un tiers.
    static func saysTheName(
        _ nameWords: Set<String>, label: String, turns: [(label: String?, text: String)]
    ) -> Bool {
        turns.contains { turn in
            turn.label == label
                && occurrences(of: nameWords, in: turn.text).contains { !$0.introduced }
        }
    }

    /// Chaque mot du nom prononcé dans la réplique, et s'il suit une formule de présentation.
    static func occurrences(of nameWords: Set<String>, in text: String)
        -> [(word: String, introduced: Bool)]
    {
        let spoken = spokenForm(text)
        var result: [(word: String, introduced: Bool)] = []
        for word in nameWords {
            for range in wholeWordRanges(of: word, in: spoken) {
                result.append(
                    (word, followsASelfIntroduction(range.lowerBound, in: spoken, nameWords: nameWords)))
            }
        }
        return result
    }

    /// Vrai quand ce qui précède `position` se termine par une formule de présentation, une
    /// fois retirés les autres mots du même nom et les séparateurs (« je m'appelle Claire
    /// Martin », « je suis Jean-Pierre »).
    static func followsASelfIntroduction(
        _ position: String.Index, in text: String, nameWords: Set<String>
    ) -> Bool {
        var end = position
        while true {
            while end > text.startIndex, " ,-".contains(text[text.index(before: end)]) {
                end = text.index(before: end)
            }
            var start = end
            while start > text.startIndex, text[text.index(before: start)].isLetter {
                start = text.index(before: start)
            }
            guard start < end, nameWords.contains(String(text[start..<end])) else { break }
            end = start
        }
        let head = text[text.startIndex..<end]
        return selfIntroductions.contains { formula in
            guard head.hasSuffix(formula) else { return false }
            let formulaStart = head.index(head.endIndex, offsetBy: -formula.count)
            // La formule doit commencer un mot : « sou » ne se lit pas dans « bisou ». Le
            // chinois n'a pas d'espaces, la formule y suit directement la lettre précédente.
            if formulaStart == head.startIndex { return true }
            if formula.unicodeScalars.first?.properties.isIdeographic == true { return true }
            return !head[head.index(before: formulaStart)].isLetter
        }
    }
}
