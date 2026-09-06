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

    /// Attribue chaque mot au locuteur qui recouvre le mieux sa durée, puis regroupe.
    public static func merge(
        words: [TranscribedWord],
        diarization: [DiarizedSegment],
        options: Options = .default
    ) -> [MergedSegment] {
        var segments = mergeCore(words: words, diarization: diarization, options: options)

        // DIA-12 · Marquage des passages où deux voix se superposent.
        let overlaps = detectOverlaps(diarization)
        if !overlaps.isEmpty {
            for index in segments.indices {
                segments[index].hasOverlap = overlaps.contains {
                    min(segments[index].end, $0.end) - max(segments[index].start, $0.start) > 0.05
                }
            }
        }

        // ASR-12 · Un tour de parole détecté sans aucun mot reconnu est signalé comme
        // inaudible plutôt que passé sous silence.
        if !words.isEmpty {
            for turn in diarization where turn.duration >= options.minInaudibleDuration {
                // Le critère est l'absence totale de mot reconnu sur le tour de parole :
                // un passage simplement clairsemé reste une transcription valide.
                let hasWords = words.contains { word in
                    let center = (word.start + word.end) / 2
                    return center >= turn.start && center <= turn.end
                }
                guard !hasWords else { continue }
                segments.append(
                    MergedSegment(
                        speakerLabel: turn.speakerLabel, start: turn.start, end: turn.end,
                        text: inaudibleMarker, words: [], averageConfidence: 0,
                        speakerQuality: turn.quality, hasOverlap: false, isInaudible: true))
            }
            segments.sort { $0.start < $1.start }
        }
        return segments
    }

    public static let inaudibleMarker = "[inaudible]"

    private static func mergeCore(
        words: [TranscribedWord],
        diarization: [DiarizedSegment],
        options: Options
    ) -> [MergedSegment] {
        guard !words.isEmpty else {
            // Pas de parole reconnue : on conserve tout de même les tours de parole détectés,
            // pour que l'utilisateur voie la structure et puisse relancer une transcription.
            return diarization.map {
                MergedSegment(
                    speakerLabel: $0.speakerLabel, start: $0.start, end: $0.end, text: "",
                    words: [], averageConfidence: 0, speakerQuality: $0.quality)
            }
        }

        let turns = diarization.sorted { $0.start < $1.start }
        var assignments: [(word: TranscribedWord, label: String?, quality: Double)] = []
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
                assignments.append((word, bestLabel, bestQuality))
            } else {
                // Mot hors de tout tour de parole : rattaché au plus proche, qualité dégradée.
                assignments.append((word, fallbackLabel, 0.3))
            }
        }

        // Lissage : un mot isolé attribué à un autre locuteur entre deux voisins identiques
        // est presque toujours une erreur de frontière.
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

        // Regroupement en segments.
        var segments: [MergedSegment] = []
        var currentWords: [TranscribedWord] = []
        var currentLabel: String??
        var currentQuality: [Double] = []

        func flush() {
            guard let first = currentWords.first, let last = currentWords.last else { return }
            let confidences = currentWords.map(\.confidence)
            let text = joinWords(currentWords)
            guard !text.isEmpty else {
                currentWords.removeAll()
                currentQuality.removeAll()
                return
            }
            segments.append(
                MergedSegment(
                    speakerLabel: currentLabel ?? nil,
                    start: first.start,
                    end: last.end,
                    text: text,
                    words: currentWords,
                    averageConfidence: confidences.isEmpty
                        ? 1 : confidences.reduce(0, +) / Double(confidences.count),
                    speakerQuality: currentQuality.isEmpty
                        ? 1 : currentQuality.reduce(0, +) / Double(currentQuality.count)))
            currentWords.removeAll()
            currentQuality.removeAll()
        }

        for assignment in assignments {
            let sameSpeaker = currentLabel == nil || currentLabel! == assignment.label
            let pause = currentWords.last.map { assignment.word.start - $0.end } ?? 0
            let duration = currentWords.first.map { assignment.word.end - $0.start } ?? 0
            let length = currentWords.reduce(0) { $0 + $1.text.count + 1 }

            let breaks =
                !sameSpeaker || pause > options.maxPause || duration > options.maxSegmentDuration
                || length > options.maxSegmentCharacters

            if breaks, !currentWords.isEmpty {
                flush()
            }
            if currentWords.isEmpty { currentLabel = .some(assignment.label) }
            currentWords.append(assignment.word)
            currentQuality.append(assignment.quality)
        }
        flush()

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
