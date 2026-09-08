import Foundation

/// Ce qu'il y a à annoncer quand la file de traitement change d'état.
///
/// La décision vit dans le cœur plutôt que dans la vue pour deux raisons. Elle est
/// testable : annoncer deux fois le même fichier, ou rester muet sur un échec, sont des
/// défauts qu'aucune capture d'écran ne montre. Et elle est délicate : la file republie sa
/// liste entière à chaque battement, si bien qu'un fichier terminé réapparaît indéfiniment.
public struct JobNotice: Sendable, Hashable {

    public enum Kind: Sendable, Hashable {
        case succeeded
        /// Un échec s'annonce avec sa raison : « échec » seul oblige à rouvrir l'application
        /// pour savoir s'il faut réessayer ou convertir le fichier.
        case failed(reason: String)
        /// Un lot ne produit qu'une annonce, sinon vingt fichiers font vingt bannières.
        case batchFinished(succeeded: Int, failed: Int)
    }

    /// nil pour une fin de lot, qui ne désigne aucun enregistrement en particulier.
    public let recordingId: Int64?
    /// Titre de l'enregistrement, tel qu'il est en base : jamais un libellé traduit.
    public let title: String
    public let kind: Kind

    public init(recordingId: Int64?, title: String, kind: Kind) {
        self.recordingId = recordingId
        self.title = title
        self.kind = kind
    }
}

/// Transforme le flux d'états de la file en annonces, une fois et une seule.
public struct JobNoticeReducer: Sendable {

    /// Au-delà de ce nombre de fichiers dans un même lot, une seule annonce de fin de lot
    /// remplace les annonces individuelles.
    public static let batchThreshold = 3

    /// Enregistrements déjà annoncés, pour ne pas les reprendre à chaque republication.
    private var announced: Set<Int64> = []
    /// Fichiers terminés depuis que la file s'est mise à travailler, en attente de savoir
    /// si le lot continue.
    private var pending: [JobNotice] = []

    public init() {}

    /// Annonces à faire pour la liste qui vient d'être publiée.
    ///
    /// La file traite un fichier à la fois : compter les fichiers terminés d'une même
    /// publication ne dirait donc jamais qu'un lot est en cours. Ce sont les fichiers
    /// encore en attente qui le disent, et les annonces s'accumulent tant qu'il en reste.
    public mutating func notices(for items: [JobItem]) -> [JobNotice] {
        let fresh = items.filter { $0.state.isFinished && !announced.contains($0.recordingId) }
        // Un enregistrement retiré de la file peut y revenir : on ne garde en mémoire que ce
        // qui s'y trouve encore, sinon un second traitement du même fichier resterait muet.
        announced = announced.intersection(Set(items.map(\.recordingId)))

        for item in fresh {
            announced.insert(item.recordingId)
            switch item.state {
            case .done:
                pending.append(
                    JobNotice(recordingId: item.recordingId, title: item.title, kind: .succeeded))
            case .failed(let reason):
                pending.append(
                    JobNotice(
                        recordingId: item.recordingId, title: item.title,
                        kind: .failed(reason: reason)))
            // Une annulation vient de l'utilisateur : la lui annoncer serait lui répéter ce
            // qu'il vient de faire.
            case .cancelled, .waiting, .running:
                continue
            }
        }

        // Tant que le lot avance, rien ne part : annoncer chaque fichier d'un lot de vingt
        // ferait vingt bannières.
        let stillWorking = items.contains { !$0.state.isFinished }
        guard !stillWorking, !pending.isEmpty else { return [] }

        let ready = pending
        pending = []
        guard ready.count > Self.batchThreshold else { return ready }

        var succeeded = 0
        var failed = 0
        for notice in ready {
            if case .failed = notice.kind { failed += 1 } else { succeeded += 1 }
        }
        return [
            JobNotice(
                recordingId: nil, title: "",
                kind: .batchFinished(succeeded: succeeded, failed: failed))
        ]
    }
}
