import Foundation

/// Compte rendu (décisions, actions, questions) gardé à côté de l'enregistrement.
///
/// Il ne vivait que dans l'état d'un panneau : changer d'onglet effaçait un compte rendu qui
/// avait demandé vingt à quarante secondes de calcul, et rien n'en restait au lancement
/// suivant. Il est écrit dans le dossier de l'enregistrement, qui part avec lui à la
/// suppression et que « Supprimer l'audio » ne touche pas, sans changer le schéma de la base.
extension LibraryStore {

    private static let meetingNotesFileName = "meeting-notes.json"

    private func meetingNotesURL(recordingId: Int64) -> URL? {
        workspace?.directory(forRecording: recordingId)
            .appendingPathComponent(Self.meetingNotesFileName)
    }

    /// Enregistre le compte rendu, à la place du précédent.
    public func saveMeetingNotes(_ digest: LocalIntelligence.MeetingDigest, recordingId: Int64)
        throws
    {
        guard let url = meetingNotesURL(recordingId: recordingId) else { return }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(digest).write(to: url, options: .atomic)
    }

    /// Compte rendu enregistré, nil s'il n'y en a pas ou s'il est illisible.
    public func meetingNotes(recordingId: Int64) -> LocalIntelligence.MeetingDigest? {
        guard let url = meetingNotesURL(recordingId: recordingId),
            let data = try? Data(contentsOf: url)
        else { return nil }
        return try? JSONDecoder().decode(LocalIntelligence.MeetingDigest.self, from: data)
    }
}
