import Foundation

/// Ce qu'il faut faire pour qu'un traitement trouve ses modèles : ce qui est là, ce qui manque,
/// ce qui peut être repris de l'ancien dossier de FluidAudio, et ce que pèse le téléchargement.
///
/// Sert à l'accueil du premier lancement, où l'accord de télécharger se demande avec la taille
/// réelle sous les yeux, plutôt que de laisser le premier fichier déclencher en silence un
/// téléchargement d'un demi-gigaoctet.
public struct ModelSetupPlan: Sendable, Hashable {

    public struct Item: Sendable, Hashable, Identifiable {
        public var id: String { descriptor.id }
        public let descriptor: ModelDescriptor
        public let isInstalled: Bool
        /// Emplacement de l'exemplaire utilisable, nul quand le modèle manque.
        public let location: ModelLocation?
        /// Un téléchargement coupé attend : il reprendra où il s'était arrêté.
        public let hasInterruptedDownload: Bool
        /// Copie complète laissée dans l'ancien dossier de FluidAudio, à reprendre dans
        /// l'espace de travail plutôt qu'à télécharger de nouveau.
        public let legacyCopy: LegacyModelCopy?
    }

    public let items: [Item]

    /// Modèles absents de partout : ceux qu'il faut télécharger.
    public var missing: [ModelDescriptor] {
        items.filter { !$0.isInstalled }.map(\.descriptor)
    }

    /// Copies de l'ancien dossier à reprendre : celles d'un modèle qui n'a pas encore
    /// d'exemplaire dans l'espace de travail.
    public var adoptable: [LegacyModelCopy] {
        items.compactMap { $0.location == .workspace ? nil : $0.legacyCopy }
    }

    /// Octets à télécharger pour ce qui manque.
    public var downloadBytes: Int64 {
        missing.reduce(0) { $0 + $1.downloadSizeBytes }
    }

    /// Octets de l'ensemble des modèles requis, installés ou non.
    public var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.descriptor.downloadSizeBytes }
    }

    /// Vrai quand un traitement trouvera tous ses modèles sans rien télécharger.
    public var isReady: Bool { missing.isEmpty }

    /// Plan établi à partir d'états déjà relevés.
    public static func make(
        required: [ModelDescriptor], states: [ModelState], legacyCopies: [LegacyModelCopy]
    ) -> ModelSetupPlan {
        var seen = Set<String>()
        let items = required.compactMap { descriptor -> Item? in
            guard seen.insert(descriptor.id).inserted else { return nil }
            let state = states.first { $0.descriptor.id == descriptor.id }
            let copy = legacyCopies.first {
                $0.descriptor?.id == descriptor.id && $0.isComplete
            }
            return Item(
                descriptor: state?.descriptor ?? descriptor,
                isInstalled: state?.isInstalled ?? false,
                location: state?.location,
                hasInterruptedDownload: state?.hasInterruptedDownload ?? false,
                legacyCopy: copy)
        }
        return ModelSetupPlan(items: items)
    }

    /// Plan établi d'après le disque, pour les modèles donnés.
    public static func current(required: [ModelDescriptor]) -> ModelSetupPlan {
        make(
            required: required, states: required.map(ModelCatalog.state(of:)),
            legacyCopies: ModelCatalog.legacyModelCopies())
    }
}
