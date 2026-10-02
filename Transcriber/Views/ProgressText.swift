import SwiftUI
import TranscriberCore

/// Textes d'une ligne de progression, tirés de `ProgressPresentation`.
///
/// Le choix de ce qui s'affiche vit dans le cœur ; ici, seulement les mots. La file, la
/// bibliothèque, le volet de détail et la barre des menus partagent ces fonctions, faute de
/// quoi une surface continuerait d'afficher « Préparation 0 % » pendant un téléchargement de
/// modèles que les autres nomment.
enum ProgressText {

    static func caption(_ presentation: ProgressPresentation) -> String {
        switch presentation.caption {
        case .activity(let label): return label
        case .step(let step): return stepName(step)
        }
    }

    static func stepName(_ step: PipelineProgress.Step) -> String {
        switch step {
        case .preparing: return String(localized: "Preparing")
        case .extracting: return String(localized: "Extracting Audio")
        case .diarizing: return String(localized: "Diarizing")
        case .transcribing: return String(localized: "Transcribing")
        case .merging: return String(localized: "Merging")
        case .finishing: return String(localized: "Finishing")
        }
    }

    /// Mêmes chaînes que le volet de détail : le temps restant se lit pareil partout.
    static func remaining(_ remaining: ProgressPresentation.Remaining?) -> String? {
        switch remaining {
        case .minutes(let minutes): return String(localized: "≈ \(minutes) min remaining")
        case .seconds(let seconds): return String(localized: "≈ \(seconds) s remaining")
        case nil: return nil
        }
    }
}

/// Barre de progression qui tourne quand l'avancement ne se mesure pas.
struct PipelineProgressBar: View {

    let presentation: ProgressPresentation

    var body: some View {
        if let fraction = presentation.fraction {
            ProgressView(value: fraction).progressViewStyle(.linear)
        } else {
            ProgressView().progressViewStyle(.linear)
        }
    }
}
