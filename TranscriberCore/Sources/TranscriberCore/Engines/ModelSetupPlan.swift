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

    // MARK: - Avancement

    /// Avancement du téléchargement de ce qui manque.
    public func downloadProgress() -> Progress {
        Progress(models: missing)
    }

    /// Avancement de la reprise des copies de l'ancien dossier.
    public func adoptionProgress() -> Progress {
        Progress(models: adoptable.compactMap(\.descriptor))
    }

    /// Avancement d'une opération qui traite plusieurs modèles l'un après l'autre.
    ///
    /// La barre d'ensemble se calculait sur les modèles déjà commencés : quand le deuxième
    /// démarrait, sa taille s'ajoutait d'un coup au total et la barre reculait. Le total est
    /// donc fixé au départ, d'après le plan, et chaque modèle pèse sa taille. Un modèle fini
    /// le dit tout de suite, sans attendre la fin du lot : sa rangée restait sinon sur
    /// « Finishing… » pendant tout le téléchargement du suivant.
    public struct Progress: Sendable, Hashable {

        /// Taille de chaque modèle de l'opération, d'après le plan.
        public let plannedBytes: [String: Int64]
        private var reports: [String: ModelInstallProgress] = [:]
        private var finished: Set<String> = []

        init(models: [ModelDescriptor]) {
            var sizes: [String: Int64] = [:]
            for descriptor in models {
                sizes[descriptor.id] = max(0, descriptor.downloadSizeBytes)
            }
            plannedBytes = sizes
        }

        /// Retient un compte rendu. Il est écarté quand il vient d'un modèle étranger à
        /// l'opération ou déjà fini, ou quand il est plus ancien que le dernier reçu : les
        /// rappels passent chacun par une tâche et peuvent arriver dans le désordre.
        public mutating func record(_ value: ModelInstallProgress, for id: String) {
            guard plannedBytes[id] != nil, !finished.contains(id) else { return }
            if let current = reports[id], current.fraction > value.fraction { return }
            reports[id] = value
        }

        /// Le modèle est en place : il compte entier, et sa rangée peut le dire.
        public mutating func markFinished(_ id: String) {
            guard plannedBytes[id] != nil else { return }
            finished.insert(id)
            reports[id] = nil
        }

        public func isFinished(_ id: String) -> Bool {
            finished.contains(id)
        }

        /// Dernier compte rendu d'un modèle en cours, nil s'il n'a pas commencé ou s'il est
        /// fini.
        public func report(for id: String) -> ModelInstallProgress? {
            reports[id]
        }

        /// Avancement d'ensemble, entre 0 et 1, qui ne recule jamais.
        public var fraction: Double {
            let total = plannedBytes.values.reduce(Int64(0), +)
            // Des tailles inconnues : chaque modèle compte pour une part égale.
            let weights =
                total > 0
                ? plannedBytes.mapValues(Double.init) : plannedBytes.mapValues { _ in 1.0 }
            let sum = weights.values.reduce(0, +)
            guard sum > 0 else { return 0 }
            let done = weights.reduce(0.0) { partial, entry in
                let share =
                    finished.contains(entry.key) ? 1 : (reports[entry.key]?.fraction ?? 0)
                return partial + entry.value * share
            }
            return min(1, max(0, done / sum))
        }
    }
}
