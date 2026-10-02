import Foundation
import TranscriberCore

extension LibraryConfirmations {

    /// Message de « Supprimer l'audio, garder le texte », avec ce que perd la lecture d'un
    /// format que Transcriber ne lit que par sa copie de travail (`PlaybackSource`).
    ///
    /// Le volet de détail le disait seul : pour la même action sur le même MKV, la bibliothèque
    /// ne prévenait pas que la lecture et le clic sur les mots cesseraient, original en place.
    /// La phrase ne promet pas de retour de la lecture : avec « Supprimer aussi les fichiers
    /// enregistrés ou téléchargés », aucun traitement ne pourrait plus refaire la copie.
    ///
    /// - Parameter needingWorkingCopy: nombre de fichiers concernés, compté par
    ///   `PlaybackSource.needingWorkingCopy`.
    static func audioMessage(
        ownership: AudioOwnership, single: Bool, needingWorkingCopy count: Int
    ) -> String {
        let message = audioMessage(ownership: ownership, single: single)
        guard count > 0 else { return message }
        let playback =
            single
            ? String(
                localized:
                    "Transcriber plays this file's format only from its working copy: once the copy is deleted, playback and clicking on words stop working, even with the original kept."
            )
            : String(
                localized:
                    "\(count) files are in a format Transcriber plays only from their working copies: once the copies are deleted, playback and clicking on words stop working for them, even with the originals kept."
            )
        return message + " " + playback
    }
}
