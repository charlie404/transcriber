import Foundation

/// Report des noms donnés aux locuteurs quand la diarisation est refaite.
///
/// Relancer la diarisation, ou retraiter le fichier, recréait des « Locuteur N » anonymes :
/// les noms saisis, les rattachements à une personne de la bibliothèque de voix, tout ce
/// que l'utilisateur avait corrigé disparaissait sans avertissement. Les nouveaux tours
/// décrivent pourtant le même audio que les anciens segments : un nouveau locuteur qui
/// parle presque toujours là où parlait un ancien locuteur nommé est le même.
public enum SpeakerCarryOver {

    /// Ce qui passe d'un ancien locuteur à un nouveau.
    public struct Identity: Sendable, Hashable {
        /// Nom choisi par l'utilisateur, nil quand l'ancien locuteur n'en avait pas : une
        /// étiquette par défaut figée ici ne suivrait plus la langue de l'interface.
        public let displayName: String?
        public let personId: Int64?

        public init(displayName: String?, personId: Int64?) {
            self.displayName = displayName
            self.personId = personId
        }
    }

    /// Identité à donner à chaque étiquette du moteur, pour les seules correspondances sûres.
    ///
    /// Une étiquette et un ancien locuteur se correspondent quand chacun est le meilleur
    /// choix de l'autre, et que l'ancien locuteur occupe au moins `minimumShare` du temps où
    /// la nouvelle étiquette recouvre les anciens segments. Les deux conditions écartent les
    /// cas où la nouvelle diarisation scinde ou fusionne des locuteurs : un nom ne se
    /// retrouve jamais sur deux personnes, et une fusion garde le nom du locuteur dominant.
    /// Seuls les locuteurs nommés, ou rattachés à une personne, ont quelque chose à
    /// transmettre ; les autres reçoivent leur étiquette par défaut, recalculée de toute façon.
    ///
    /// - Parameters:
    ///   - previousSpeakers: locuteurs de la transcription remplacée.
    ///   - previousSegments: ses segments, qui disent où parlait chaque locuteur.
    ///   - newTurns: tours de la nouvelle diarisation, ceux qui servent à l'attribution.
    public static func identities(
        previousSpeakers: [Speaker],
        previousSegments: [Segment],
        newTurns: [DiarizedSegment],
        minimumShare: Double = 0.5
    ) -> [String: Identity] {
        var transferable: [Int64: Identity] = [:]
        for speaker in previousSpeakers {
            guard let id = speaker.id, speaker.isNamed || speaker.personId != nil else { continue }
            transferable[id] = Identity(
                displayName: speaker.isNamed ? speaker.displayName : nil,
                personId: speaker.personId)
        }
        guard !transferable.isEmpty, !newTurns.isEmpty else { return [:] }

        // Recouvrement, en secondes, entre chaque étiquette et chaque ancien locuteur. Les
        // segments inaudibles ne disent rien de qui parle : ils sont écartés.
        let spoken = previousSegments
            .filter { $0.speakerId != nil && !$0.isInaudible && $0.end > $0.start }
            .sorted { $0.start < $1.start }
        let turns = newTurns.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        var overlap: [String: [Int64: Double]] = [:]
        var first = 0
        for turn in turns {
            while first < spoken.count, spoken[first].end <= turn.start { first += 1 }
            var index = first
            while index < spoken.count, spoken[index].start < turn.end {
                let segment = spoken[index]
                let shared = min(turn.end, segment.end) - max(turn.start, segment.start)
                if shared > 0, let speakerId = segment.speakerId {
                    overlap[turn.speakerLabel, default: [:]][speakerId, default: 0] += shared
                }
                index += 1
            }
        }

        // Meilleur ancien locuteur de chaque étiquette, et meilleure étiquette de chaque
        // ancien locuteur. Le tri des clés rend le départage stable d'une exécution à l'autre.
        var bestLabelForSpeaker: [Int64: (label: String, seconds: Double)] = [:]
        for label in overlap.keys.sorted() {
            for (speakerId, seconds) in overlap[label] ?? [:] {
                if seconds > (bestLabelForSpeaker[speakerId]?.seconds ?? 0) {
                    bestLabelForSpeaker[speakerId] = (label, seconds)
                }
            }
        }

        var result: [String: Identity] = [:]
        for (label, bySpeaker) in overlap {
            let total = bySpeaker.values.reduce(0, +)
            guard total > 0,
                let best = bySpeaker.sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }).first,
                best.value >= total * minimumShare,
                bestLabelForSpeaker[best.key]?.label == label,
                let identity = transferable[best.key]
            else { continue }
            result[label] = identity
        }
        return result
    }
}
