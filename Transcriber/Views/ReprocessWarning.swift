import Foundation
import SwiftUI
import TranscriberCore

/// Confirmation demandée avant de remplacer une transcription qui porte des corrections.
///
/// Elle dit ce qui sera remplacé, ce qui sera gardé, et où retrouver la version d'avant : le
/// cœur met la transcription corrigée de côté à chaque remplacement.
struct ReprocessWarning: Identifiable {

    enum Kind {
        /// Nouveau traitement complet : bouton « Retraiter », ⌘R.
        case reprocess
        /// Nouvelle diarisation sur le texte actuel, avec les réglages de la feuille ou sans.
        case rediarize(choice: DiarizationOptions?)
        /// Nouveau traitement sur une autre piste ou un autre mode de canaux.
        case applyTrack
    }

    let id = UUID()
    let kind: Kind
    /// Nil quand la base n'a pas pu dire quelles corrections porte la transcription.
    let edits: [(kind: ManualEdit.Kind, count: Int)]?

    var title: String {
        switch kind {
        case .reprocess, .applyTrack: return String(localized: "Transcribe this file again?")
        case .rediarize: return String(localized: "Re-run the diarization?")
        }
    }

    var confirmLabel: String {
        switch kind {
        case .reprocess, .applyTrack: return String(localized: "Transcribe Again")
        case .rediarize: return String(localized: "Re-run Diarization")
        }
    }

    var message: String {
        let consequence: String
        switch kind {
        case .reprocess:
            consequence = String(
                localized:
                    "The transcript is computed again: text corrections, merges, splits and reassignments are replaced, and names follow the speakers who speak at the same moments.")
        case .rediarize:
            consequence = String(
                localized:
                    "The speakers are computed again from the current text: names follow the speakers who speak at the same moments, but merges, splits, reassignments and passages marked as reviewed are replaced.")
        case .applyTrack:
            consequence = String(
                localized:
                    "The transcript is computed again from the chosen track and channels: all these corrections are replaced.")
        }
        let kept = String(
            localized:
                "The current version is kept: More ▸ Restore Previous Version brings it back.")
        let corrections =
            edits.map(Self.correctionsLine)
            ?? String(
                localized:
                    "Transcriber could not read which corrections this transcript carries, so it asks before replacing it.")
        return [corrections, consequence, kept].joined(separator: "\n\n")
    }

    /// « Corrections de cette transcription : 2 corrections de texte et 1 nom de locuteur. »
    static func correctionsLine(_ edits: [(kind: ManualEdit.Kind, count: Int)]) -> String {
        let parts = edits.map { phrase(for: $0.kind, count: $0.count) }
        let list = ListFormatter.localizedString(byJoining: parts)
        return String(localized: "Corrections in this transcript: \(list).")
    }

    /// Nom d'une sorte de correction, partagé avec les confirmations de la bibliothèque : une
    /// correction se nomme pareil dans les deux.
    static func phrase(for kind: ManualEdit.Kind, count: Int) -> String {
        switch kind {
        case .text: return String(localized: "\(count) text corrections")
        case .speakerName: return String(localized: "\(count) speaker names")
        case .personLink: return String(localized: "\(count) speakers linked to a person")
        case .speakerMerge: return String(localized: "\(count) speaker merges")
        case .speakerSplit: return String(localized: "\(count) speaker splits")
        case .reassignment: return String(localized: "\(count) reassigned segments")
        case .segmentSplit: return String(localized: "\(count) split segments")
        case .segmentMerge: return String(localized: "\(count) merged segments")
        case .review: return String(localized: "\(count) passages marked as reviewed")
        }
    }
}

extension View {

    /// Présente la confirmation de retraitement tant que `warning` n'est pas nil.
    func reprocessConfirmation(
        _ warning: Binding<ReprocessWarning?>, perform: @escaping (ReprocessWarning) -> Void
    ) -> some View {
        confirmationDialog(
            warning.wrappedValue?.title ?? "",
            isPresented: Binding(
                get: { warning.wrappedValue != nil },
                set: { if !$0 { warning.wrappedValue = nil } }),
            titleVisibility: .visible,
            presenting: warning.wrappedValue
        ) { item in
            Button(item.confirmLabel, role: .destructive) { perform(item) }
            Button("Cancel", role: .cancel) { warning.wrappedValue = nil }
        } message: { item in
            Text(item.message)
        }
    }
}
