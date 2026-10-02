import Foundation

/// Issue d'une transcription qu'un appelant attend jusqu'au bout, comme l'action Raccourcis
/// « Transcrire un fichier », qui rend le texte.
public enum QueuedTranscriptionOutcome: Sendable, Equatable {
    case inProgress
    case done
    case noSpeech
    /// Échec, avec le message du traitement quand il est connu.
    case failed(String?)
    case cancelled
    /// L'enregistrement a été supprimé pendant l'attente.
    case removed
}

/// Suit une transcription mise en file jusqu'à son issue.
///
/// L'action Raccourcis suivait le statut de l'enregistrement en base. Or ce statut reste
/// celui de la tentative précédente tant que la suivante n'a pas démarré, et un travail
/// annulé avant son tour n'y écrit rien : un doublon en échec rendait son ancienne erreur
/// sans avoir été relancé, et un travail annulé dans la file faisait attendre l'action sans
/// fin. La file fait donc foi tant qu'elle porte le travail.
public enum QueuedTranscription {

    /// - Parameters:
    ///   - recording: l'enregistrement relu en base, nil s'il a été supprimé.
    ///   - job: son travail dans la file, nil s'il n'y figure plus.
    ///   - requestedAt: instant de la demande, pris avant la mise en file. Un travail fini
    ///     mis en file avant cet instant appartient à une tentative précédente.
    public static func outcome(
        recording: Recording?, job: JobItem?, requestedAt: Date
    ) -> QueuedTranscriptionOutcome {
        guard let recording else { return .removed }
        if let job, !job.state.isFinished || job.enqueuedAt >= requestedAt {
            switch job.state {
            case .waiting, .running: return .inProgress
            case .done: return recording.status == .noSpeech ? .noSpeech : .done
            case .failed(let message): return .failed(message)
            case .cancelled: return .cancelled
            }
        }
        // Le travail a quitté la file (liste des travaux finis vidée, file arrêtée) : la base,
        // écrite par la tentative qui s'achève, tranche. Un fichier resté en attente ou en
        // traitement sans travail ne sera plus traité par cette demande.
        switch recording.status {
        case .done: return .done
        case .noSpeech: return .noSpeech
        case .failed: return .failed(recording.errorMessage)
        case .cancelled, .pending, .processing: return .cancelled
        }
    }

    /// Attend l'issue du travail d'un enregistrement que l'appelant vient de mettre en file.
    ///
    /// - Parameter queue: la file qui a reçu le travail. Tenue par l'appelant, elle garde ses
    ///   travaux finis même si l'application en met une autre en service.
    public static func wait(
        for recordingId: Int64, requestedAt: Date, in queue: JobQueue, store: LibraryStore,
        pollInterval: Duration = .seconds(1)
    ) async throws -> QueuedTranscriptionOutcome {
        while true {
            try Task.checkCancellation()
            let job = await queue.snapshot.first { $0.recordingId == recordingId }
            let result = outcome(
                recording: try store.recording(id: recordingId), job: job,
                requestedAt: requestedAt)
            if result != .inProgress { return result }
            try await Task.sleep(for: pollInterval)
        }
    }
}
