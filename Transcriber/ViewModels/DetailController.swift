import AppKit
import Observation
import SwiftUI
import TranscriberCore

/// Ce que les menus et le volet de détail d'une fenêtre partagent : lecteur, document, feuilles
/// ouvertes et demandes de retraitement.
///
/// Les menus lisaient la sélection de la bibliothèque et posaient une commande dans un état
/// global que chaque volet ouvert observait. Depuis la fenêtre d'un enregistrement B, ⌘R
/// retraitait donc l'enregistrement A sélectionné dans la bibliothèque ; une commande émise
/// sans volet à l'écran restait posée et rendait muette la suivante, identique. Chaque volet
/// publie désormais ce contrôleur pour sa fenêtre (`focusedSceneValue`), et les menus
/// s'adressent à celui de la fenêtre au premier plan, ou se grisent quand il n'y en a pas.
@MainActor
@Observable
final class DetailController {

    /// Enregistrement affiché. Le volet de la bibliothèque garde la même vue d'une sélection à
    /// l'autre : le contrôleur et son lecteur la suivent, comme le faisait l'état de la vue.
    private(set) var recordingId: Int64
    let playback = PlaybackController()
    @ObservationIgnored private let model: AppModel
    /// Gestionnaire d'annulation de la fenêtre, pour les commandes de menu qui modifient le
    /// document : un `Commands` n'a pas accès à l'environnement d'une fenêtre.
    @ObservationIgnored weak var undoManager: UndoManager?

    private(set) var document: DocumentModel?

    // Feuilles du volet, ouvertes par ses boutons comme par les menus.
    var showExport = false
    var showDiarizationSettings = false
    var showFindReplace = false
    var showComparison = false
    var showTrackSelection = false
    var showVersions = false

    /// Retraitement en attente de confirmation : le document porte des corrections.
    var pendingReprocess: ReprocessWarning?

    init(recordingId: Int64, model: AppModel) {
        self.recordingId = recordingId
        self.model = model
    }

    func attach(_ document: DocumentModel, recordingId: Int64) {
        self.recordingId = recordingId
        self.document = document
        pendingReprocess = nil
    }

    // MARK: - État lu par les menus

    var recording: Recording? { model.recording(id: recordingId) }

    var hasTranscript: Bool { !(document?.segments.isEmpty ?? true) }

    /// Un travail de la file (transcription ou relance de la diarisation) vise ce fichier.
    ///
    /// Tenu à jour par le volet aux seules transitions (`syncProcessingState`) et non calculé
    /// sur la file : la barre des menus lit cet état, et lire la file l'abonnait à chaque
    /// avancement publié, soit une réévaluation de tous les menus deux fois par seconde
    /// pendant un traitement.
    private(set) var isProcessing = false

    /// État de la file et du fichier, lu à la source. Le volet le lit déjà pour afficher
    /// l'avancement ; les menus passent par `isProcessing`.
    var processingNow: Bool {
        if let job = model.job(for: recordingId), !job.state.isFinished { return true }
        return recording?.status == .processing
    }

    /// Recopie l'état de la file dans `isProcessing`, sans écriture quand rien ne change :
    /// `@Observable` notifie à chaque affectation, même d'une valeur identique.
    @discardableResult
    func syncProcessingState() -> Bool {
        let busy = processingNow
        if busy != isProcessing { isProcessing = busy }
        return busy
    }

    /// Traiter le fichier remplacera une transcription : le geste s'appelle « Retraiter ».
    ///
    /// Le statut seul ne suffit pas : un retraitement en échec ou annulé laisse la
    /// transcription en place avec le statut « échec » ou « annulé » (`ReprocessRules`).
    var replacesTranscript: Bool {
        ReprocessRules.replacesTranscript(status: recording?.status, hasSegments: hasTranscript)
    }

    // MARK: - Lecture

    func togglePlayback() { playback.togglePlayPause() }
    func skip(by delta: Double) { playback.skip(by: delta) }
    func changeRate(faster: Bool) { playback.cycleRate(forward: faster) }

    /// Les repères restent permis pendant un traitement : le retraitement ne les remplace pas.
    func addBookmark() {
        guard hasTranscript, let document else { return }
        document.addAnnotation(
            kind: .bookmark, at: playback.currentTime, undoManager: undoManager)
    }

    // MARK: - Retraitement

    /// Transcrit, ou retraite après confirmation si le document porte des corrections.
    ///
    /// Retraiter effaçait sans prévenir le texte corrigé, les noms, les fusions et les
    /// scissions. Le cœur garde désormais une copie restaurable ; la confirmation dit ce qui
    /// sera remplacé et où retrouver la version d'avant.
    ///
    /// Le registre des corrections décide seul, quel que soit le statut : un retraitement raté
    /// laisse le fichier « en échec » avec ses corrections intactes, et le nouvel essai les
    /// remplaçait sans confirmation.
    func requestTranscription() {
        guard !processingNow, let recording else { return }
        document?.commitPendingEdit(undoManager: undoManager)
        let edits = model.manualEditSummary(of: recordingId)
        if edits.isEmpty {
            model.enqueue(recording)
        } else {
            pendingReprocess = ReprocessWarning(kind: .reprocess, edits: edits)
        }
    }

    /// Relance la diarisation seule, après confirmation si le document porte des corrections.
    /// La commande de menu ne transmet aucun choix : le cœur suit alors les réglages propres
    /// au fichier s'il en a, sinon les réglages généraux.
    func requestRediarization() {
        guard !processingNow, hasTranscript else { return }
        document?.commitPendingEdit(undoManager: undoManager)
        let edits = model.manualEditSummary(of: recordingId)
        if edits.isEmpty {
            startRediarization(choice: nil)
        } else {
            pendingReprocess = ReprocessWarning(kind: .rediarize(choice: nil), edits: edits)
        }
    }

    /// Exécute ce que la confirmation a accepté.
    func confirm(_ warning: ReprocessWarning) {
        pendingReprocess = nil
        switch warning.kind {
        case .reprocess:
            if let recording { model.enqueue(recording) }
        case .rediarize(let choice):
            startRediarization(choice: choice)
        case .applyTrack:
            if let recording { model.enqueue(recording) }
        }
    }

    func startRediarization(choice: DiarizationOptions?) {
        Task { await model.queueRediarization(of: recordingId, choice: choice) }
    }
}

/// Clé du contrôleur publié par le volet de détail de la fenêtre au premier plan.
struct DetailControllerKey: FocusedValueKey {
    typealias Value = DetailController
}

extension FocusedValues {
    var detailController: DetailController? {
        get { self[DetailControllerKey.self] }
        set { self[DetailControllerKey.self] = newValue }
    }
}

/// Volet de détail qui reçoit les commandes de la pédale de transcription.
///
/// La pédale n'appartient à aucune fenêtre, et sert le plus souvent pendant que l'on tape dans
/// une autre application : la dernière fenêtre de document active la reçoit. Sans ce tri, deux
/// fenêtres ouvertes lançaient deux lectures à la fois.
@MainActor
final class PedalTarget {

    static let shared = PedalTarget()

    /// Volets montés, le plus récemment activé en tête.
    private var order: [ObjectIdentifier] = []

    func activate(_ controller: DetailController) {
        let id = ObjectIdentifier(controller)
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
    }

    func remove(_ controller: DetailController) {
        order.removeAll { $0 == ObjectIdentifier(controller) }
    }

    func isCurrent(_ controller: DetailController) -> Bool {
        order.first == ObjectIdentifier(controller)
    }
}
