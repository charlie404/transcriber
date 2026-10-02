import Foundation

/// Règles de la sélection multiple de la bibliothèque (ORG-01).
///
/// Ces règles vivent dans le cœur plutôt que dans la vue parce qu'elles décident ce qu'une
/// action détruit : se tromper de cible supprime le mauvais fichier, et une liste SwiftUI ne
/// se teste pas. Les trois surfaces à sélection multiple (bibliothèque, file d'attente,
/// personnes) les partagent.
public enum RecordingSelection {

    /// Éléments visés par une action déclenchée depuis une ligne.
    ///
    /// Convention macOS, reprise du Finder et de Mail : cliquer une ligne qui appartient à la
    /// sélection agit sur toute la sélection ; cliquer ailleurs agit sur cette seule ligne,
    /// sans que la sélection en cours transforme le geste en action de masse. Sans cette
    /// distinction, un menu contextuel ouvert par mégarde sur une ligne hors sélection
    /// supprimerait tout le reste.
    ///
    /// Le résultat suit `visibleOrder` afin qu'un traitement en lot parte du haut de la liste,
    /// et non de l'ordre arbitraire d'un ensemble.
    public static func targets(
        clicked: Int64, selection: Set<Int64>, visibleOrder: [Int64] = []
    ) -> [Int64] {
        guard selection.contains(clicked), selection.count > 1 else { return [clicked] }
        return ordered(selection, following: visibleOrder)
    }

    /// Sélection débarrassée de ce qui n'est plus affiché.
    ///
    /// Un changement de dossier ou de filtre d'état laisse sinon des identifiants invisibles
    /// dans la sélection : le compteur annonce plus d'éléments que la liste n'en montre, et
    /// une suppression emporte des fichiers que l'utilisateur ne voit pas.
    public static func pruned(_ selection: Set<Int64>, keeping visible: [Int64]) -> Set<Int64> {
        selection.intersection(visible)
    }

    /// Ligne à sélectionner après le retrait de `removed`.
    ///
    /// La suivante, sinon la précédente, sinon rien : une suppression au clavier laisserait
    /// autrement le volet de détail vide, et il faudrait recliquer avant de pouvoir supprimer
    /// la ligne d'après.
    public static func successor(after removed: Set<Int64>, in visibleOrder: [Int64]) -> Int64? {
        guard let firstRemoved = visibleOrder.firstIndex(where: { removed.contains($0) })
        else { return nil }
        if let next = visibleOrder[firstRemoved...].first(where: { !removed.contains($0) }) {
            return next
        }
        return visibleOrder[..<firstRemoved].last { !removed.contains($0) }
    }

    /// Répartition d'une demande de transcription portant sur plusieurs enregistrements.
    public struct TranscriptionBatch: Sendable, Hashable {
        /// Jamais transcrits, en échec ou annulés : la demande les concerne.
        public let toTranscribe: [Int64]
        /// Déjà transcrits. Les retraiter remplace leur transcription, corrections
        /// comprises : c'est une autre action, qui se confirme.
        public let alreadyTranscribed: [Int64]
        /// En cours de traitement : rien à relancer.
        public let inProgress: [Int64]
    }

    /// Sépare, dans une demande de transcription, ce qui reste à transcrire de ce qui l'est
    /// déjà.
    ///
    /// Sélectionner un dossier et choisir « Transcrire » pour traiter les fichiers nouveaux
    /// retranscrivait aussi ceux qui étaient terminés, et leurs corrections disparaissaient.
    /// L'ordre de la demande est conservé ; un identifiant inconnu reste à transcrire, la
    /// file d'attente sachant l'écarter s'il n'existe plus.
    public static func transcriptionBatch(for ids: [Int64], in recordings: [Recording])
        -> TranscriptionBatch
    {
        var status: [Int64: RecordingStatus] = [:]
        for recording in recordings {
            if let id = recording.id { status[id] = recording.status }
        }
        var toTranscribe: [Int64] = []
        var done: [Int64] = []
        var running: [Int64] = []
        for id in ids {
            switch status[id] {
            // Un fichier traité sans parole trouvée l'a été jusqu'au bout : le refaire, à
            // réglages égaux, rendrait le même vide.
            case .done, .noSpeech: done.append(id)
            case .processing: running.append(id)
            case .pending, .failed, .cancelled, nil: toTranscribe.append(id)
            }
        }
        return TranscriptionBatch(
            toTranscribe: toTranscribe, alreadyTranscribed: done, inProgress: running)
    }

    /// Trie un ensemble selon l'ordre d'affichage, en conservant à la fin ce qui n'y figure pas.
    ///
    /// Un identifiant absent de `visibleOrder` reste une cible légitime (la liste peut avoir
    /// été filtrée entre le clic et l'action) : le perdre en route ferait échouer l'action en
    /// silence sur une partie du lot.
    public static func ordered(_ selection: Set<Int64>, following visibleOrder: [Int64]) -> [Int64]
    {
        var remaining = selection
        var result: [Int64] = []
        for id in visibleOrder where remaining.remove(id) != nil { result.append(id) }
        return result + remaining.sorted()
    }
}
