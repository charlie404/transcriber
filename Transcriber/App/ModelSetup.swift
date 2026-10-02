import Foundation
import Observation
import TranscriberCore

/// État de l'accueil du premier lancement : modèles requis, téléchargement, reprise des copies
/// de l'ancien dossier de FluidAudio, préparation des moteurs (D3-02, G2-06).
///
/// Il vit hors de la fenêtre : fermer l'accueil pendant un téléchargement ne l'arrête pas, et
/// le rouvrir depuis le menu Aide montre où il en est.
@MainActor
@Observable
final class ModelSetup {

    static let shared = ModelSetup()

    /// Préférence qui dit que l'accueil a été mené à son terme ou écarté par un choix
    /// explicite. Un argument de lancement `-firstLaunchWelcomeCompleted NO` le fait revenir
    /// sans toucher aux préférences.
    static let completedKey = "firstLaunchWelcomeCompleted"

    enum Preparation: Equatable {
        case notStarted
        case running
        case ready
        case failed(String)
    }

    private(set) var plan: ModelSetupPlan?
    /// Avancement de l'opération en cours, téléchargement ou reprise des copies. Gardé
    /// jusqu'à la relecture du plan qui la suit : les rangées des modèles installés
    /// retombaient sinon sur « À télécharger » le temps de cette relecture.
    private(set) var progress: ModelSetupPlan.Progress?
    private(set) var isDownloading = false
    private(set) var isAdopting = false
    private(set) var problem: String?
    private(set) var preparation: Preparation = .notStarted

    @ObservationIgnored private var task: Task<Void, Never>?

    var isCompleted: Bool {
        UserDefaults.standard.bool(forKey: Self.completedKey)
    }

    func markCompleted() {
        UserDefaults.standard.set(true, forKey: Self.completedKey)
        AppLog.setup.notice("First-launch welcome completed")
    }

    var isBusy: Bool { isDownloading || isAdopting }

    /// Modèles qu'un traitement chargera : ceux que déclarent les moteurs construits, plus
    /// ceux du catalogue pour le modèle choisi dans les réglages, qui servira au prochain
    /// fichier, et le détecteur de parole quand les silences sont ignorés.
    func requiredModels(for model: AppModel) -> [ModelDescriptor] {
        var required: [ModelDescriptor] = []
        if let pipeline = model.pipeline {
            required += pipeline.transcriptionEngine.requiredModels
            required += pipeline.diarizationEngine.requiredModels
        }
        required += ModelCatalog.requiredModels(
            transcriptionModelId: model.settings.defaultASRModel,
            skipsSilences: model.settings.removeSilences)
        return required
    }

    /// Relevé du disque hors du fil principal : la taille de chaque modèle installé se
    /// mesure fichier par fichier.
    func refresh(model: AppModel) async {
        let required = requiredModels(for: model)
        plan = await Task.detached { ModelSetupPlan.current(required: required) }.value
    }

    /// Avancement d'ensemble, entre 0 et 1, sur tous les modèles de l'opération : il ne
    /// recule pas quand le modèle suivant démarre (`ModelSetupPlan.Progress`).
    var overallFraction: Double? {
        guard isBusy, let progress else { return nil }
        return progress.fraction
    }

    // MARK: - Téléchargement

    /// Télécharge ce qui manque, un modèle après l'autre. Le geste vaut accord : le réglage
    /// « Autoriser le téléchargement des modèles » ne régit que les téléchargements qu'un
    /// traitement lance de lui-même.
    func downloadMissing(model: AppModel) {
        guard !isBusy, let plan, !plan.missing.isEmpty else { return }
        let missing = plan.missing
        isDownloading = true
        problem = nil
        progress = plan.downloadProgress()
        AppLog.setup.notice("Downloading \(missing.count) model(s) from the welcome window")
        task = Task {
            for descriptor in missing {
                do {
                    let id = descriptor.id
                    try await ModelCatalog.install(descriptor) { value in
                        Task { @MainActor in self.record(value, for: id) }
                    }
                    self.progress?.markFinished(id)
                } catch is CancellationError {
                    AppLog.setup.notice("Model download cancelled")
                    break
                } catch {
                    if Task.isCancelled { break }
                    AppLog.setup.error(
                        "Model download failed: \(error.localizedDescription, privacy: .public)")
                    self.problem = error.localizedDescription
                    break
                }
            }
            self.isDownloading = false
            await self.refresh(model: model)
            self.progress = nil
        }
    }

    func cancel() {
        task?.cancel()
    }

    // MARK: - Ancien dossier de FluidAudio

    /// Reprend dans l'espace de travail les copies de l'ancien dossier, après vérification
    /// de chaque fichier. L'original reste en place : une autre application bâtie sur
    /// FluidAudio peut s'en servir, et Réglages ▸ Modèles permet de le supprimer.
    func adoptLegacyCopies(model: AppModel) {
        guard !isBusy, let plan, !plan.adoptable.isEmpty else { return }
        let copies = plan.adoptable
        isAdopting = true
        problem = nil
        progress = plan.adoptionProgress()
        task = Task {
            for copy in copies {
                guard let id = copy.descriptor?.id else { continue }
                do {
                    try await ModelCatalog.adopt(copy, removingOriginal: false) { value in
                        Task { @MainActor in self.record(value, for: id) }
                    }
                    self.progress?.markFinished(id)
                    AppLog.setup.notice("Model copy adopted from the former FluidAudio folder")
                } catch is CancellationError {
                    break
                } catch {
                    AppLog.setup.error(
                        "Model copy refused: \(error.localizedDescription, privacy: .public)")
                    self.problem = error.localizedDescription
                }
            }
            self.isAdopting = false
            await self.refresh(model: model)
            self.progress = nil
        }
    }

    /// Les rappels d'avancement passent chacun par une tâche : ils peuvent arriver dans le
    /// désordre ou après la fin du modèle. `ModelSetupPlan.Progress` écarte ceux qui feraient
    /// reculer la barre ou rallumeraient celle d'un modèle installé.
    private func record(_ value: ModelInstallProgress, for id: String) {
        guard isBusy else { return }
        progress?.record(value, for: id)
    }

    // MARK: - Préparation des moteurs

    /// Charge les deux moteurs, ce qui fait compiler les modèles par macOS au premier usage.
    ///
    /// Mesuré : une trentaine de secondes après une installation ou une mise à jour, une
    /// seconde et demie ensuite. Payée ici, l'attente ne tombe plus sur le premier fichier,
    /// figé sur « Diarisation 45 % » sans explication. Seulement quand les modèles sont là :
    /// sinon la préparation les téléchargerait, ce que l'utilisateur n'a pas demandé.
    ///
    /// Le chargement est partagé avec le préchauffage du lancement (`AppModel.prepareEngines`) :
    /// les deux visent le même pipeline, dont chaque moteur tient sa tâche de chargement en
    /// cours et la rend à qui la demande, si bien que les modèles ne se chargent qu'une fois.
    func prepareEngines(model: AppModel) {
        guard preparation != .running, plan?.isReady == true else { return }
        guard let pipeline = model.pipeline else {
            preparation = .failed(
                model.startupProblem?.message
                    ?? String(localized: "The library could not be opened."))
            return
        }
        preparation = .running
        Task {
            let clock = ContinuousClock()
            let start = clock.now
            do {
                try await pipeline.prepareEngines()
                let elapsed = clock.now - start
                AppLog.setup.notice(
                    "Engines prepared in \(elapsed.components.seconds, privacy: .public) s")
                // Comme après le préchauffage du lancement : des modèles chargés pour rien
                // sont libérés si aucun fichier ne vient.
                model.scheduleIdleRelease()
                self.preparation = .ready
            } catch {
                AppLog.setup.error(
                    "Engine preparation failed: \(error.localizedDescription, privacy: .public)")
                self.preparation = .failed(error.localizedDescription)
            }
        }
    }
}
