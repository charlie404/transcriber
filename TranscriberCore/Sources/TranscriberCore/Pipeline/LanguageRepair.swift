import Foundation
import NaturalLanguage

/// Reprise des passages où le modèle a basculé dans une autre langue.
///
/// Les modèles multilingues à décodage autorégressif partent parfois dans la mauvaise langue
/// au milieu d'un enregistrement, et y restent : le texte qu'ils viennent de produire
/// entretient l'erreur. Le phénomène est connu de la bibliothèque de transcription
/// elle-même, qui le documente sous le nom de « dérive vers l'a priori anglais ».
///
/// Le remède appliqué ici ne corrige pas le texte, il le refait : un passage suspect est
/// re-transcrit seul, hors du contexte qui a produit l'erreur. Un extrait court tient dans
/// une seule fenêtre du modèle, sans jointure, donc sans la condition qui déclenche la
/// dérive. Le résultat n'est retenu que s'il est manifestement meilleur.
public enum LanguageRepair {

    /// Langue vers laquelle ces modèles dérivent : celle qui domine leur entraînement.
    public static let driftLanguage = "en"

    public struct Options: Sendable, Hashable, Codable {
        public var isEnabled: Bool
        /// En deçà de ce nombre de mots, la détection de langue n'est pas fiable.
        public var minimumWords: Int
        /// Probabilité minimale pour tenir un passage pour étranger.
        public var confidenceThreshold: Double
        /// Marge d'audio ajoutée de part et d'autre, pour ne pas couper un mot.
        public var contextPadding: Double
        /// Durée maximale d'un fragment re-transcrit d'un seul tenant. Au-delà, le segment
        /// est découpé sur ses silences internes, pour que chaque morceau tienne dans une
        /// fenêtre du modèle sans jointure.
        public var maximumSegmentDuration: Double
        /// Taille de la fenêtre glissante, en mots, pour repérer une dérive interne.
        public var windowWords: Int
        /// Part du segment devant paraître étrangère pour déclencher une reprise.
        public var foreignShareThreshold: Double
        /// Part maximale du document pouvant être reprise. Au-delà, c'est l'hypothèse de
        /// langue qui est fausse, pas les segments : on abandonne plutôt que de tout refaire.
        public var maximumRepairShare: Double
        /// Part du contenu qu'une reprise peut perdre avant d'être refusée.
        public var minimumContentRetention: Double
        /// Volume minimal, en mots, pour que la proportion de suspects veuille dire quelque
        /// chose. En deçà, la reprise s'applique sans ce garde-fou statistique.
        public var minimumWordsForShareGuard: Int

        public static let `default` = Options()

        public init(
            isEnabled: Bool = true,
            minimumWords: Int = 5,
            confidenceThreshold: Double = 0.90,
            contextPadding: Double = 0.3,
            // Calibré par mesure sur un enregistrement réel : à 13 s la dérive persiste
            // (6 % du texte), à 9 s elle tombe à 2,7 %, à 6 s à 2 %. Plus court n'apporte
            // rien et multiplie les appels au modèle.
            maximumSegmentDuration: Double = 6,
            windowWords: Int = 8,
            foreignShareThreshold: Double = 0.34,
            maximumRepairShare: Double = 0.4,
            minimumContentRetention: Double = 0.6,
            minimumWordsForShareGuard: Int = 300
        ) {
            self.isEnabled = isEnabled
            // Ces bornes ne sont pas cosmétiques : une fenêtre nulle ferait tourner la
            // détection sans fin, et une durée nulle produirait une infinité de fragments.
            self.minimumWords = max(1, minimumWords)
            self.confidenceThreshold = min(max(confidenceThreshold, 0), 1)
            self.contextPadding = max(0, contextPadding)
            self.maximumSegmentDuration = max(1, maximumSegmentDuration)
            self.windowWords = max(1, windowWords)
            self.foreignShareThreshold = min(max(foreignShareThreshold, 0), 1)
            self.maximumRepairShare = min(max(maximumRepairShare, 0), 1)
            self.minimumContentRetention = min(max(minimumContentRetention, 0), 1)
            self.minimumWordsForShareGuard = max(0, minimumWordsForShareGuard)
        }
    }

    public struct Outcome: Sendable, Hashable {
        public var dominantLanguage: String?
        public var examined: Int = 0
        public var suspected: Int = 0
        public var repaired: Int = 0
        /// Passages re-transcrits sans gain : gardés tels quels.
        public var kept: Int = 0
        /// Renseigné quand la passe a renoncé, avec la raison.
        public var abandonedReason: String?

        public var didChangeAnything: Bool { repaired > 0 }
    }

    // MARK: - Détection

    struct Classification: Sendable, Hashable {
        let language: String
        let confidence: Double
    }

    /// Langue d'un texte, restreinte à quelques candidates.
    ///
    /// La contrainte est décisive : sans elle, une phrase française courte se voit parfois
    /// attribuer une langue romane voisine avec une confiance élevée. Mais elle a un revers,
    /// car les probabilités sont renormalisées sur l'ensemble fourni : un texte dans une
    /// troisième langue se voit forcément attribuer l'une des candidates. Les appelants qui
    /// jugent une dérive exigent donc que la langue trouvée soit exactement celle attendue.
    static func classify(_ text: String, constraints: [String]?) -> Classification? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 12 else { return nil }
        let recognizer = NLLanguageRecognizer()
        if let constraints, !constraints.isEmpty {
            recognizer.languageConstraints = constraints.map { NLLanguage($0) }
        }
        recognizer.processString(trimmed)
        guard
            let best = recognizer.languageHypotheses(withMaximum: 3)
                .max(by: { $0.value < $1.value })
        else { return nil }
        return Classification(language: best.key.rawValue, confidence: best.value)
    }

    /// Langue dominante du document, pondérée par le nombre de mots.
    ///
    /// On ne se fie ni au premier segment ni au plus long : un enregistrement peut commencer
    /// dans une autre langue sans que cela en fasse la sienne. La langue n'est retenue que si
    /// elle est nettement majoritaire, faute de quoi le document est probablement bilingue et
    /// il vaut mieux ne rien reprendre.
    ///
    /// Chaque segment est classé par `LanguageDetector`, restreint aux langues que les modèles
    /// produisent et qui reconnaît les cinq langues que le système ignore : laissé libre, le
    /// reconnaisseur classait un document lituanien en slovaque, et la reprise abîmait alors
    /// un texte juste.
    public static func dominantLanguage(
        of segments: [TranscriptMerger.MergedSegment], minimumShare: Double = 0.6
    ) -> String? {
        var weights: [String: Int] = [:]
        var total = 0
        for segment in segments {
            let words = segment.words.count
            guard words >= 8, !segment.isInaudible else { continue }
            let trimmed = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 12, let classification = LanguageDetector.identify(trimmed),
                classification.confidence >= 0.5
            else { continue }
            weights[LanguageDetector.baseCode(classification.language), default: 0] += words
            total += words
        }
        guard total > 0 else { return nil }
        // Le tri sur la clé départage les égalités de façon stable : sans cela, deux
        // exécutions sur le même document pourraient retenir des langues différentes.
        guard
            let best = weights.sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }).first,
            Double(best.value) / Double(total) >= minimumShare
        else { return nil }
        return best.key
    }

    /// Passages qui semblent avoir dérivé, avec la part de chacun jugée étrangère.
    ///
    /// La classification porte sur des fenêtres glissantes plutôt que sur le segment entier :
    /// une dérive s'installe souvent au milieu d'un tour de parole, et un segment à moitié
    /// français serait classé français alors que la moitié restante est perdue.
    public static func suspects(
        in segments: [TranscriptMerger.MergedSegment], dominant: String, options: Options
    ) -> [(index: Int, share: Double)] {
        var found: [(index: Int, share: Double)] = []
        for (index, segment) in segments.enumerated() {
            guard !segment.isInaudible, segment.words.count >= options.minimumWords else { continue }
            let share = foreignShare(of: segment, dominant: dominant, options: options)
            if share >= options.foreignShareThreshold { found.append((index, share)) }
        }
        return found
    }

    /// Part du segment qui semble rédigée dans la langue de dérive, entre 0 et 1.
    ///
    /// La mesure est toujours fenêtrée, y compris sur les textes courts : comparer un avant
    /// et un après calculés par des méthodes différentes produirait des verdicts arbitraires.
    static func foreignShare(
        of segment: TranscriptMerger.MergedSegment, dominant: String, options: Options
    ) -> Double {
        foreignShare(words: segment.words.map(\.text), dominant: dominant, options: options)
    }

    static func foreignShare(words: [String], dominant: String, options: Options) -> Double {
        guard !words.isEmpty, dominant != driftLanguage else { return 0 }
        let constraints = [dominant, driftLanguage]

        var foreignWords = 0
        var start = 0
        while start < words.count {
            let end = min(start + options.windowWords, words.count)
            let window = words[start..<end].joined(separator: " ")
            if let classification = classify(window, constraints: constraints),
                classification.language == driftLanguage,
                classification.confidence >= options.confidenceThreshold
            {
                foreignWords += end - start
            }
            start = end
        }
        return Double(foreignWords) / Double(words.count)
    }

    // MARK: - Découpage

    /// Découpe un segment trop long pour tenir dans une fenêtre du modèle, en coupant sur ses
    /// plus longues pauses internes : une coupure dans un silence ne perd aucun mot.
    ///
    /// Les fragments produits pavent exactement le segment, sans trou ni recouvrement.
    static func repairFragments(
        of segment: TranscriptMerger.MergedSegment, maximumDuration: Double,
        minimumDuration: Double = 0.5
    ) -> [(start: Double, end: Double)] {
        let duration = segment.end - segment.start
        guard duration > maximumDuration, segment.words.count > 1 else {
            return [(segment.start, segment.end)]
        }

        // Instant médian de chaque silence entre deux mots, et sa durée.
        var pauses: [(time: Double, gap: Double)] = []
        for index in 1..<segment.words.count {
            let previous = segment.words[index - 1]
            let current = segment.words[index]
            pauses.append(((previous.end + current.start) / 2, current.start - previous.end))
        }

        var cuts: [Double] = []
        var cursor = segment.start
        while cursor + maximumDuration < segment.end {
            let limit = cursor + maximumDuration
            // On écarte les pauses trop proches du curseur, qui produiraient un fragment
            // dérisoire, puis on retient la plus franche des restantes.
            let candidates = pauses.filter { $0.time > cursor + minimumDuration && $0.time < limit }
            if let best = candidates.max(by: { $0.gap < $1.gap }) {
                cuts.append(best.time)
                cursor = best.time
            } else {
                // Aucun silence exploitable : on coupe au temps, plutôt que de laisser un
                // fragment trop long, qui rouvrirait la porte à la dérive qu'on répare.
                cuts.append(limit)
                cursor = limit
            }
        }

        var fragments: [(start: Double, end: Double)] = []
        var previous = segment.start
        for cut in cuts {
            fragments.append((previous, cut))
            previous = cut
        }
        fragments.append((previous, segment.end))

        // Un reliquat minuscule est fondu dans son voisin plutôt que supprimé : jeter un
        // fragment laisserait un trou d'audio non transcrit dans le segment remplacé.
        var merged: [(start: Double, end: Double)] = []
        for fragment in fragments {
            if fragment.end - fragment.start < minimumDuration, var last = merged.popLast() {
                last.end = fragment.end
                merged.append(last)
            } else {
                merged.append(fragment)
            }
        }
        if merged.count > 1, let first = merged.first,
            first.end - first.start < minimumDuration
        {
            let second = merged.remove(at: 1)
            merged[0] = (first.start, second.end)
        }
        return merged
    }

    // MARK: - Reprise

    /// Re-transcrit les passages suspects et remplace ceux qui reviennent manifestement
    /// dans la bonne langue.
    public static func repair(
        segments: [TranscriptMerger.MergedSegment],
        audioURL: URL,
        engine: any TranscriptionEngine,
        expectedLanguage: String?,
        options: Options = .default,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> (segments: [TranscriptMerger.MergedSegment], outcome: Outcome) {
        var outcome = Outcome()
        guard options.isEnabled, !segments.isEmpty else { return (segments, outcome) }

        guard let dominant = expectedLanguage ?? dominantLanguage(of: segments) else {
            outcome.abandonedReason = "langue du document indéterminée"
            return (segments, outcome)
        }
        // La dérive documentée va vers l'anglais : sur un document anglais, il n'y a rien à
        // reprendre, et tout déclenchement serait un faux positif.
        guard dominant != driftLanguage else {
            outcome.dominantLanguage = dominant
            outcome.abandonedReason = "document déjà dans la langue de dérive"
            return (segments, outcome)
        }
        // Le jugement d'une dérive repose sur le reconnaisseur du système, contraint à la
        // langue du document et à l'anglais. Pour une langue qu'il ignore, il prendrait
        // chaque phrase pour de l'anglais : mesuré en lituanien, la reprise faisait passer un
        // énoncé de 2 à 7 mots erronés. Mieux vaut ne rien reprendre.
        guard LanguageDetector.isVerifiable(dominant) else {
            outcome.dominantLanguage = dominant
            outcome.abandonedReason = "langue que le détecteur du système ne reconnaît pas"
            return (segments, outcome)
        }
        outcome.dominantLanguage = dominant
        outcome.examined = segments.count

        let suspected = suspects(in: segments, dominant: dominant, options: options)
        outcome.suspected = suspected.count
        guard !suspected.isEmpty else { return (segments, outcome) }

        // Trop de suspects signifie que la langue supposée est fausse, pas que le document
        // entier a dérivé : refaire toute la transcription dans une langue erronée serait
        // bien pire que de ne rien faire.
        //
        // Le raisonnement ne vaut que sur un document assez fourni : sur trois phrases, un
        // seul passage dérivé représente déjà un tiers du texte sans rien dire de la langue.
        let suspectedWords = suspected.reduce(0) { $0 + segments[$1.index].words.count }
        let totalWords = segments.reduce(0) { $0 + $1.words.count }
        if totalWords >= options.minimumWordsForShareGuard,
            Double(suspectedWords) / Double(totalWords) > options.maximumRepairShare
        {
            outcome.abandonedReason =
                "trop de passages suspects (\(Int(Double(suspectedWords) / Double(totalWords) * 100)) % du texte) : hypothèse de langue douteuse"
            return (segments, outcome)
        }

        var repaired = segments
        for (rank, suspect) in suspected.enumerated() {
            try Task.checkCancellation()
            progress?(Double(rank) / Double(suspected.count))

            let segment = segments[suspect.index]
            let fragments = repairFragments(
                of: segment, maximumDuration: options.maximumSegmentDuration)

            var rebuilt: [TranscribedWord] = []
            var failed = false

            for (position, fragment) in fragments.enumerated() {
                try Task.checkCancellation()
                let start = max(0, fragment.start - options.contextPadding)
                let end = fragment.end + options.contextPadding
                // Aux extrémités du segment, la marge ne recouvre aucun autre fragment :
                // les mots qu'elle contient appartiennent bien à ce passage et doivent
                // être gardés. Le rejet ne concerne que les jointures internes.
                let lowerBound = position == 0 ? -Double.infinity : fragment.start
                let upperBound =
                    position == fragments.count - 1 ? Double.infinity : fragment.end
                guard
                    let samples = try? AudioNormalizer.loadSamples(audioURL, from: start, to: end),
                    samples.count > 1600,
                    let piece = try? await engine.transcribeExcerpt(
                        samples: samples, language: dominant)
                else {
                    failed = true
                    break
                }
                // La marge de contexte sert à ne pas couper un mot, pas à en produire : les
                // mots qu'elle fait apparaître hors du fragment sont écartés, sinon ils
                // seraient transcrits deux fois de part et d'autre de chaque coupure.
                rebuilt.append(
                    contentsOf: piece.words.compactMap { word -> TranscribedWord? in
                        let center = start + (word.start + word.end) / 2
                        guard center >= lowerBound, center < upperBound else { return nil }
                        var word = word
                        // Les horodatages restent bornés au segment d'origine, pour que la
                        // reprise n'empiète jamais sur ses voisins.
                        word.start = min(max(segment.start, start + word.start), segment.end)
                        word.end = min(max(word.start, start + word.end), segment.end)
                        return word
                    })
            }

            guard !failed, !rebuilt.isEmpty else {
                outcome.kept += 1
                continue
            }

            // Une reprise n'est retenue que si elle est franchement meilleure. Trois
            // conditions, chacune répondant à une manière distincte de se tromper.
            let candidateWords = rebuilt.map(\.text)
            let after = foreignShare(words: candidateWords, dominant: dominant, options: options)

            // 1. Elle doit réduire la part étrangère.
            guard after < suspect.share else {
                outcome.kept += 1
                continue
            }
            // 2. Elle doit être positivement dans la bonne langue : une part étrangère nulle
            //    signifie aussi bien « c'est du français » que « je n'ai pas su trancher ».
            let text = TranscriptMerger.joinWords(rebuilt)
            guard let verdict = classify(text, constraints: [dominant, driftLanguage]),
                verdict.language == dominant
            else {
                outcome.kept += 1
                continue
            }
            // 3. Elle ne doit pas perdre le contenu : un fragment mal décodé peut ne rendre
            //    que deux mots, ce qui ferait chuter la part étrangère sans rien réparer.
            guard
                Double(rebuilt.count)
                    >= Double(segment.words.count) * options.minimumContentRetention
            else {
                outcome.kept += 1
                continue
            }

            repaired[suspect.index].text = text
            repaired[suspect.index].words = rebuilt
            repaired[suspect.index].averageConfidence =
                rebuilt.reduce(0) { $0 + $1.confidence } / Double(rebuilt.count)
            outcome.repaired += 1
        }
        progress?(1)
        return (repaired, outcome)
    }
}
