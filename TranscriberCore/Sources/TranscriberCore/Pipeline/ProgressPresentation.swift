import Foundation

/// Ce qu'une ligne de progression montre d'un travail en cours : libellé, barre, pourcentage
/// et temps restant.
///
/// La file, la rangée de la bibliothèque, le volet de détail et la barre des menus montraient
/// chacun le nom de l'étape et `overall`. Pendant le téléchargement des modèles, `overall`
/// reste à zéro et l'étape à « Préparation » : quatre surfaces affichaient une barre vide
/// pendant de longues minutes de téléchargement réel. Le choix vit donc ici, une fois.
public struct ProgressPresentation: Sendable, Equatable {

    public enum Caption: Sendable, Equatable {
        /// Libellé d'activité déjà traduit, pourcentage compris quand il se mesure.
        case activity(String)
        /// Étape du traitement, que l'interface nomme dans sa langue.
        case step(PipelineProgress.Step)
    }

    /// Temps restant arrondi pour l'affichage.
    public enum Remaining: Sendable, Equatable {
        case minutes(Int)
        case seconds(Int)
    }

    public let caption: Caption
    /// Avancement de la barre, entre 0 et 1, ou nil pour une barre indéterminée.
    public let fraction: Double?
    /// Pourcentage à afficher à côté du libellé : nil quand le libellé le porte déjà ou que
    /// l'avancement ne se mesure pas.
    public let percent: Int?
    public let remaining: Remaining?

    public init(_ progress: PipelineProgress) {
        if let activityFraction = progress.activityFraction,
            let label = progress.activityLabel
        {
            // Le téléchargement des modèles précède le traitement : l'estimation du temps
            // restant, calculée sur le traitement, ne dit rien de lui.
            caption = .activity(label)
            fraction = activityFraction
            percent = nil
            remaining = nil
            return
        }
        if let label = progress.activityLabel {
            caption = .activity(label)
        } else {
            caption = .step(progress.step)
        }
        // Une barre immobile fait croire à un blocage : sans mesure, elle tourne.
        fraction = progress.isIndeterminate ? nil : progress.overall
        percent = progress.isIndeterminate ? nil : Int((progress.overall * 100).rounded(.down))
        remaining = progress.estimatedRemaining.flatMap(Self.remaining(_:))
    }

    /// Le temps restant ne descend jamais à « 0 min » : sous la minute, il se compte en
    /// secondes ; à moins d'une seconde, il ne s'affiche plus.
    public static func remaining(_ seconds: Double) -> Remaining? {
        guard seconds.isFinite, seconds >= 1 else { return nil }
        if seconds < 60 { return .seconds(Int(seconds.rounded(.down))) }
        return .minutes(max(1, Int((seconds / 60).rounded())))
    }
}
