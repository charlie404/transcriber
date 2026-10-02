import Foundation

/// Étape 6 du pipeline : croiser les mots horodatés de l'ASR avec les tours de parole
/// de la diarisation pour produire des segments attribués, lisibles et découpés proprement.
public enum TranscriptMerger {

    public struct Options: Sendable, Hashable, Codable {
        /// Pause au-delà de laquelle on ouvre un nouveau segment même sans changement de locuteur.
        public var maxPause: Double = 1.2
        /// Durée maximale d'un segment, pour éviter les pavés illisibles.
        public var maxSegmentDuration: Double = 30
        /// Longueur maximale d'un segment en caractères.
        public var maxSegmentCharacters: Int = 320
        /// Durée minimale d'un tour de parole muet pour être signalé comme inaudible.
        public var minInaudibleDuration: Double = 1.5

        public static let `default` = Options()

        public init(
            maxPause: Double = 1.2, maxSegmentDuration: Double = 30,
            maxSegmentCharacters: Int = 320, minInaudibleDuration: Double = 1.5
        ) {
            self.maxPause = maxPause
            self.maxSegmentDuration = maxSegmentDuration
            self.maxSegmentCharacters = maxSegmentCharacters
            self.minInaudibleDuration = minInaudibleDuration
        }
    }

    /// Règle de coupure des segments.
    public enum Segmentation: Sendable, Hashable {
        /// Coupure en fin de phrase : à une pause, seulement après une phrase finie ou au-delà
        /// de deux secondes ; à la longueur maximale, après la dernière phrase finie. C'est la
        /// forme qu'on lit. Mesuré sur trois réunions AMI, les segments coupés au milieu d'une
        /// phrase et suivis d'une minuscule passent de 18, 12 et 27 à 4, 1 et 3.
        case sentences
        /// Coupure à chaque pause de plus de `maxPause`, et au mot qui fait déborder. La
        /// reprise de langue juge une dérive segment par segment : une phrase anglaise noyée
        /// dans un long segment français ne franchirait plus son seuil.
        case pauses
    }

    /// Pause au-delà de laquelle un segment se coupe même au milieu d'une phrase. En deçà,
    /// une pause ne coupe qu'après une fin de phrase : coupée à chaque pause de plus de
    /// 1,2 s, une phrase hésitante se retrouvait sur deux paragraphes dans l'éditeur et dans
    /// les exports, le second commençant par une minuscule.
    static let sentenceBreakPause: Double = 2.0

    /// Segment fusionné, prêt à être persisté.
    public struct MergedSegment: Sendable, Hashable {
        public var speakerLabel: String?
        public var start: Double
        public var end: Double
        public var text: String
        public var words: [TranscribedWord]
        public var averageConfidence: Double
        public var speakerQuality: Double
        /// Un autre locuteur parle en même temps (DIA-12).
        public var hasOverlap: Bool = false
        /// De la parole a été détectée sans qu'aucun mot n'ait pu être reconnu (ASR-12).
        public var isInaudible: Bool = false
    }

    /// Passage où deux locuteurs se recouvrent. On le signale plutôt que de deviner :
    /// l'attribution y est intrinsèquement incertaine, l'humain doit pouvoir trancher.
    public struct Overlap: Sendable, Hashable {
        public let start: Double
        public let end: Double
        public let speakers: [String]
    }

    /// Repère les recouvrements entre tours de parole de locuteurs différents.
    public static func detectOverlaps(_ diarization: [DiarizedSegment], minimumDuration: Double = 0.25)
        -> [Overlap]
    {
        let turns = diarization.sorted { $0.start < $1.start }
        var overlaps: [Overlap] = []
        for index in turns.indices {
            var cursor = index + 1
            while cursor < turns.count, turns[cursor].start < turns[index].end {
                defer { cursor += 1 }
                guard turns[cursor].speakerLabel != turns[index].speakerLabel else { continue }
                let start = max(turns[index].start, turns[cursor].start)
                let end = min(turns[index].end, turns[cursor].end)
                guard end - start >= minimumDuration else { continue }
                overlaps.append(
                    Overlap(
                        start: start, end: end,
                        speakers: [turns[index].speakerLabel, turns[cursor].speakerLabel].sorted()))
            }
        }
        return overlaps.sorted { $0.start < $1.start }
    }

    /// Ramène des tours superposés à des tours exclusifs : un seul locuteur à la fois.
    ///
    /// Reprise exacte de ce que faisait le diariseur avant de rendre les superpositions :
    /// chaque tour commence au plus tôt à la fin du précédent, et ce qu'il en reste sous la
    /// durée minimale disparaît. L'attribution des mots est ainsi inchangée ; seule la
    /// détection des voix superposées gagne les tours d'origine. Les calculs se font en
    /// simple précision, comme dans le diariseur, pour que les tours limites tombent du même
    /// côté du plancher.
    public static func exclusiveTurns(_ turns: [DiarizedSegment], minimumDuration: Double)
        -> [DiarizedSegment]
    {
        let ordered = turns.sorted { $0.start < $1.start }
        var result: [DiarizedSegment] = []
        let floor = Float(minimumDuration)
        for turn in ordered {
            var start = Float(turn.start)
            let end = Float(turn.end)
            if let previous = result.last, start < Float(previous.end) {
                start = Float(previous.end)
            }
            guard start < end else { continue }
            let duration = end - start
            guard duration >= floor else { continue }
            let original = end - Float(turn.start)
            let scale = original > 0 ? duration / original : 1
            result.append(
                DiarizedSegment(
                    speakerLabel: turn.speakerLabel, start: Double(start), end: Double(end),
                    quality: Double(max(0, min(1, Float(turn.quality) * scale))),
                    embedding: turn.embedding))
        }
        return result
    }

    /// Attribue chaque mot au locuteur qui recouvre le mieux sa durée, puis regroupe.
    ///
    /// - Parameters:
    ///   - diarization: tours exclusifs, un seul locuteur à la fois, qui décident de
    ///     l'attribution.
    ///   - overlapTurns: tours d'origine, éventuellement superposés, qui disent où deux voix
    ///     parlent ensemble. Absents, les tours d'attribution en tiennent lieu.
    public static func merge(
        words: [TranscribedWord],
        diarization: [DiarizedSegment],
        overlapTurns: [DiarizedSegment]? = nil,
        options: Options = .default,
        segmentation: Segmentation = .sentences
    ) -> [MergedSegment] {
        var segments = mergeCore(
            words: words, diarization: diarization, options: options, segmentation: segmentation)

        // DIA-12 · Marquage des passages où deux voix se superposent.
        let overlaps = detectOverlaps(overlapTurns ?? diarization)
        if !overlaps.isEmpty {
            for index in segments.indices {
                segments[index].hasOverlap = overlaps.contains {
                    min(segments[index].end, $0.end) - max(segments[index].start, $0.start) > 0.05
                }
            }
        }

        // ASR-12 · De la parole détectée sans aucun mot reconnu est signalée comme
        // inaudible plutôt que passée sous silence.
        segments.append(
            contentsOf: inaudibleStretches(
                words: words, diarization: diarization, minimumDuration: options.minInaudibleDuration))
        segments.sort { $0.start < $1.start }
        return segments
    }

    public static let inaudibleMarker = "[inaudible]"

    /// Plages de parole diarisée où aucun mot n'a été reconnu.
    ///
    /// Le critère portait sur le tour entier : un tour qui contenait un seul mot passait pour
    /// transcrit, et le modèle qui s'arrête avant la fin d'une phrase laissait cinq secondes
    /// de parole disparaître sans trace. On marque donc aussi le début et la fin d'un tour
    /// restés sans mot, et un fichier sans aucun mot voit ses tours marqués plutôt que rendus
    /// en segments vides. Les trous entre deux mots d'un même tour ne le sont pas : le
    /// diariseur y recolle des silences jusqu'à deux secondes selon le réglage « Silence
    /// minimal », et un silence n'est pas une parole perdue. Un passage simplement clairsemé
    /// reste une transcription valide : seul un trou d'au moins `minimumDuration` compte.
    static func inaudibleStretches(
        words: [TranscribedWord], diarization: [DiarizedSegment], minimumDuration: Double
    ) -> [MergedSegment] {
        let ordered = words.sorted { $0.start < $1.start }
        var found: [MergedSegment] = []
        var cursor = 0
        for turn in diarization.sorted(by: { $0.start < $1.start })
        where turn.duration >= minimumDuration {
            // Mots dont le centre tombe dans le tour, les tours étant triés comme les mots.
            while cursor < ordered.count, center(of: ordered[cursor]) < turn.start {
                cursor += 1
            }
            var inside: [TranscribedWord] = []
            var index = cursor
            while index < ordered.count, center(of: ordered[index]) <= turn.end {
                inside.append(ordered[index])
                index += 1
            }
            guard let firstStart = inside.map(\.start).min(), let lastEnd = inside.map(\.end).max()
            else {
                found.append(marker(turn: turn, start: turn.start, end: turn.end))
                continue
            }
            if firstStart - turn.start >= minimumDuration {
                found.append(marker(turn: turn, start: turn.start, end: firstStart))
            }
            if turn.end - lastEnd >= minimumDuration {
                found.append(marker(turn: turn, start: lastEnd, end: turn.end))
            }
        }
        return found
    }

    private static func center(of word: TranscribedWord) -> Double {
        (word.start + word.end) / 2
    }

    private static func marker(turn: DiarizedSegment, start: Double, end: Double) -> MergedSegment {
        MergedSegment(
            speakerLabel: turn.speakerLabel, start: start, end: end,
            text: inaudibleMarker, words: [], averageConfidence: 0,
            speakerQuality: turn.quality, hasOverlap: false, isInaudible: true)
    }

    /// Ponctuation qui ouvre ce qui suit plutôt qu'elle ne ferme ce qui précède.
    static let openingPunctuation: Set<Character> = [
        "«", "(", "[", "{", "¿", "¡", "“", "‘", "„", "‚", "–", "\u{2014}", "-",
    ]

    /// Jeton fait uniquement de ponctuation, comme le « ? » détaché par la typographie
    /// française.
    static func isPunctuationOnly(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isPunctuation || $0.isSymbol }
    }

    /// Le texte se termine-t-il sur une fin de phrase ? Un guillemet ou une parenthèse
    /// fermante peuvent suivre le point, séparés par une espace en typographie française.
    static func endsSentence(_ text: String) -> Bool {
        let trimmed = text.reversed().drop { "»”’\")]}".contains($0) || $0.isWhitespace }
        guard let last = trimmed.first else { return false }
        return ".?!…。？！".contains(last)
    }

    /// Le texte se termine-t-il au moins sur une fin de proposition ?
    static func endsClause(_ text: String) -> Bool {
        let trimmed = text.reversed().drop { "»”’\")]}".contains($0) || $0.isWhitespace }
        guard let last = trimmed.first else { return false }
        return ".?!…。？！,;:،、，".contains(last)
    }

    /// Jeton qui se rattache au mot précédent : ponctuation seule, sauf celle qui ouvre.
    static func attachesToPrevious(_ text: String) -> Bool {
        isPunctuationOnly(text) && !(text.first.map { openingPunctuation.contains($0) } ?? false)
    }

    /// Couper après `index` laisse-t-il une phrase entière ? Le jeton suivant ne doit pas être
    /// une ponctuation qui appartient au mot coupé, et la fin s'apprécie sur les derniers mots
    /// joints, pour voir le point qui précède un guillemet fermant détaché.
    static func closes(
        _ words: [TranscribedWord], at index: Int, test: (String) -> Bool
    ) -> Bool {
        guard words.indices.contains(index) else { return false }
        if index + 1 < words.count, attachesToPrevious(words[index + 1].text) { return false }
        return test(joinWords(Array(words[max(0, index - 2)...index])))
    }

    private struct Assignment {
        var word: TranscribedWord
        var label: String?
        var quality: Double
    }

    private static func mergeCore(
        words: [TranscribedWord],
        diarization: [DiarizedSegment],
        options: Options,
        segmentation: Segmentation
    ) -> [MergedSegment] {
        // Sans mot reconnu, il n'y a rien à regrouper : les tours de parole détectés sont
        // marqués comme inaudibles par l'appelant, au lieu de segments au texte vide qui
        // passaient pour une transcription.
        guard !words.isEmpty else { return [] }

        let turns = diarization.sorted { $0.start < $1.start }
        var assignments: [Assignment] = []
        assignments.reserveCapacity(words.count)

        var searchIndex = 0
        for word in words {
            // Les tours étant triés, on avance une fenêtre au lieu de tout reparcourir.
            while searchIndex < turns.count, turns[searchIndex].end < word.start - 5 {
                searchIndex += 1
            }
            var bestLabel: String?
            var bestOverlap: Double = 0
            var bestQuality: Double = 0
            var fallbackLabel: String?
            var fallbackDistance = Double.greatestFiniteMagnitude

            var index = searchIndex
            while index < turns.count, turns[index].start <= word.end + 5 {
                let turn = turns[index]
                let overlap = min(word.end, turn.end) - max(word.start, turn.start)
                if overlap > bestOverlap {
                    bestOverlap = overlap
                    bestLabel = turn.speakerLabel
                    bestQuality = turn.quality
                }
                let center = (word.start + word.end) / 2
                let distance =
                    center < turn.start ? turn.start - center
                    : (center > turn.end ? center - turn.end : 0)
                if distance < fallbackDistance {
                    fallbackDistance = distance
                    fallbackLabel = turn.speakerLabel
                }
                index += 1
            }

            if bestOverlap > 0 {
                assignments.append(Assignment(word: word, label: bestLabel, quality: bestQuality))
            } else {
                // Mot hors de tout tour de parole : rattaché au plus proche, qualité dégradée.
                assignments.append(Assignment(word: word, label: fallbackLabel, quality: 0.3))
            }
        }

        // Lissage : un mot isolé attribué à un autre locuteur entre deux voisins identiques
        // est presque toujours une erreur de frontière. Mesuré sur trois réunions AMI, ne
        // lisser que les mots que le tour retenu couvre à moins de moitié ne gagnait aucun mot
        // bien attribué : la règle reste entière.
        if assignments.count >= 3 {
            for i in 1..<(assignments.count - 1) {
                let previous = assignments[i - 1].label
                let next = assignments[i + 1].label
                if previous == next, assignments[i].label != previous {
                    let gapBefore = assignments[i].word.start - assignments[i - 1].word.end
                    let gapAfter = assignments[i + 1].word.start - assignments[i].word.end
                    if gapBefore < 0.4, gapAfter < 0.4 {
                        assignments[i].label = previous
                    }
                }
            }
        }

        // Un jeton de ponctuation seule appartient au mot qu'il ponctue. Horodaté à cheval sur
        // la frontière de deux tours, le « ? » d'une question passait au locuteur suivant, qui
        // ouvrait sa réponse par un point d'interrogation pendant que la question perdait le
        // sien, et les sous-titres affichaient « Speaker 2 : ? » seul à l'écran.
        for i in assignments.indices where isPunctuationOnly(assignments[i].word.text) {
            let opening = assignments[i].word.text.first.map { openingPunctuation.contains($0) } ?? false
            let source = opening ? i + 1 : i - 1
            guard assignments.indices.contains(source) else { continue }
            assignments[i].label = assignments[source].label
            assignments[i].quality = assignments[source].quality
        }

        // Regroupement en segments.
        var segments: [MergedSegment] = []
        var currentWords: [TranscribedWord] = []
        var currentQuality: [Double] = []
        var currentLabel: String??

        func emit(_ words: ArraySlice<TranscribedWord>, _ qualities: ArraySlice<Double>, label: String?) {
            guard let first = words.first, let last = words.last else { return }
            let list = Array(words)
            let text = joinWords(list)
            guard !text.isEmpty else { return }
            let confidences = list.map(\.confidence)
            segments.append(
                MergedSegment(
                    speakerLabel: label,
                    start: first.start,
                    end: last.end,
                    text: text,
                    words: list,
                    averageConfidence: confidences.isEmpty
                        ? 1 : confidences.reduce(0, +) / Double(confidences.count),
                    speakerQuality: qualities.isEmpty
                        ? 1 : qualities.reduce(0, +) / Double(qualities.count)))
        }

        func flushAll() {
            emit(currentWords[...], currentQuality[...], label: currentLabel ?? nil)
            currentWords.removeAll()
            currentQuality.removeAll()
        }

        /// Coupe le segment trop long après sa dernière fin de phrase, à défaut après sa
        /// dernière fin de proposition, et garde la suite pour le segment suivant. Couper au
        /// mot qui fait déborder laissait une phrase sur deux paragraphes. La coupure reste
        /// dans les deux derniers tiers : couper après trois mots laisserait un reste presque
        /// aussi long, qui déborderait à son tour au milieu d'une phrase.
        func flushAtBestBoundary() {
            let candidates = (currentWords.count / 3)..<(currentWords.count - 1)
            let cut =
                candidates.last(where: { closes(currentWords, at: $0, test: endsSentence) })
                ?? candidates.last(where: { closes(currentWords, at: $0, test: endsClause) })
            guard let cut else {
                flushAll()
                return
            }
            emit(currentWords[...cut], currentQuality[...cut], label: currentLabel ?? nil)
            currentWords.removeSubrange(...cut)
            currentQuality.removeSubrange(...cut)
        }

        let hardPause = max(sentenceBreakPause, options.maxPause)
        for assignment in assignments {
            let word = assignment.word
            // Une ponctuation seule ne commence jamais un segment : elle reste avec le mot
            // qu'elle termine, quelle que soit la règle qui couperait ici.
            if !currentWords.isEmpty, !attachesToPrevious(word.text) {
                let sameSpeaker = currentLabel! == assignment.label
                let pause = word.start - currentWords[currentWords.count - 1].end
                let breaksAtPause: Bool
                switch segmentation {
                case .pauses:
                    breaksAtPause = pause > options.maxPause
                case .sentences:
                    breaksAtPause =
                        pause > hardPause
                        || (pause > options.maxPause
                            && closes(currentWords, at: currentWords.count - 1, test: endsSentence))
                }
                if !sameSpeaker || breaksAtPause {
                    flushAll()
                } else {
                    let duration = word.end - currentWords[0].start
                    let length = currentWords.reduce(0) { $0 + $1.text.count + 1 }
                    if duration > options.maxSegmentDuration || length > options.maxSegmentCharacters {
                        if segmentation == .sentences { flushAtBestBoundary() } else { flushAll() }
                    }
                }
            }
            if currentWords.isEmpty { currentLabel = .some(assignment.label) }
            currentWords.append(word)
            currentQuality.append(assignment.quality)
        }
        flushAll()

        return segments
    }

    /// Assemble les mots en respectant la ponctuation française (espace avant ; : ? !).
    public static func joinWords(_ words: [TranscribedWord]) -> String {
        var result = ""
        for word in words {
            let token = word.text
            guard !token.isEmpty else { continue }
            if result.isEmpty {
                result = token
                continue
            }
            if let first = token.first, ",.…)]}%".contains(first) {
                result += token
            } else if let last = result.last, "([{«".contains(last) {
                result += token
            } else if let first = token.first, ";:?!»".contains(first) {
                result += "\u{202F}" + token  // espace fine insécable
            } else if token == "'" || result.hasSuffix("'") || result.hasSuffix("’") {
                result += token
            } else {
                result += " " + token
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
