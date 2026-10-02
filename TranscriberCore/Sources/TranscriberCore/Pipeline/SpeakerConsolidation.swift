import Foundation

/// Locuteurs qui ont l'air d'un doublon : à proposer à la fusion, jamais à fusionner d'office.
///
/// La diarisation scinde parfois une même voix : un court tour final devient un troisième
/// locuteur, une phrase lue par une seule personne se retrouve partagée entre deux. Les
/// empreintes ne permettent pas de trancher seules : mesurée sur les empreintes brutes, la
/// ressemblance entre les deux moitiés d'une même voix (0,13 à 0,45) recouvre celle de
/// personnes réellement distinctes dans une réunion (0,01 à 0,45). Fusionner d'office
/// confondrait donc de vrais interlocuteurs ; proposer la fusion laisse l'utilisateur juger
/// en un clic, là où il devait chercher lui-même le locuteur fantôme.
public enum SpeakerConsolidation {

    public struct Suggestion: Sendable, Hashable {
        /// Locuteur qui ressemble à un doublon.
        public let speakerId: Int64
        /// Locuteur dans lequel le fondre, le plus ressemblant des autres.
        public let targetId: Int64
        /// Temps de parole du premier, en secondes.
        public let speakingTime: Double
    }

    /// Fusions à proposer pour un document.
    ///
    /// Un locuteur est suspect quand il parle moins de `briefSpeakingTime` secondes, ou,
    /// dans un enregistrement de moins de `shortRecording` secondes, quand il n'est pas celui
    /// qui parle le plus. Un locuteur nommé ou rattaché à une personne n'est jamais proposé :
    /// l'utilisateur l'a déjà reconnu.
    public static func suggestions(
        in document: TranscriptDocument, briefSpeakingTime: Double = 3,
        shortRecording: Double = 15
    ) -> [Suggestion] {
        var spoken: [Int64: Double] = [:]
        for segment in document.segments where !segment.isInaudible {
            guard let speakerId = segment.speakerId else { continue }
            spoken[speakerId, default: 0] += segment.duration
        }
        let present = document.speakers.filter { $0.id.map { spoken[$0] != nil } ?? false }
        guard present.count >= 2 else { return [] }
        let leader = present.max { (spoken[$0.id!] ?? 0) < (spoken[$1.id!] ?? 0) }?.id

        var result: [Suggestion] = []
        for speaker in present {
            guard let id = speaker.id, !speaker.isNamed, speaker.personId == nil else { continue }
            let time = spoken[id] ?? 0
            let brief = time < briefSpeakingTime
            let minorInShortFile = document.duration < shortRecording && id != leader
            guard brief || minorInShortFile else { continue }
            let others = present.filter { $0.id != id }
            let target = others.max { lhs, rhs in
                similarity(speaker, lhs, spoken) < similarity(speaker, rhs, spoken)
            }
            guard let targetId = target?.id else { continue }
            result.append(Suggestion(speakerId: id, targetId: targetId, speakingTime: time))
        }
        return result.sorted { $0.speakingTime < $1.speakingTime }
    }

    /// Ordre de préférence des cibles : la ressemblance des empreintes quand les deux en ont,
    /// sinon le temps de parole.
    private static func similarity(_ speaker: Speaker, _ other: Speaker, _ spoken: [Int64: Double])
        -> Double
    {
        if let a = speaker.embeddingVector, let b = other.embeddingVector, a.count == b.count {
            return 1_000_000 + Double(VectorCodec.cosineSimilarity(a, b))
        }
        return other.id.flatMap { spoken[$0] } ?? 0
    }
}
