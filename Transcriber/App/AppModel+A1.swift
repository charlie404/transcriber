import AppKit
import Foundation
import Observation
import TranscriberCore

/// Ce que le volet de détail, l'inspecteur et leurs feuilles demandent au modèle
/// d'application, au-dessus de l'état qu'il tient déjà.
extension AppModel {

    // MARK: - Analyse

    /// Moteur qui répondra aux analyses et ce que devient le contenu, tirés du même choix que
    /// le routage.
    ///
    /// La feuille « Nommer par le contexte » recopiait une condition à part (« modèle du
    /// système absent et service activé ») : quand le service activé l'a emporté sur le modèle
    /// du système, elle a continué d'écrire « Rien n'est envoyé nulle part » pendant que la
    /// transcription partait chez Anthropic ou OpenAI.
    var detailAnalysisRoute: AnalysisEngine.Route {
        AnalysisEngine.resolve(
            configuration: settings.externalIntelligence,
            systemAvailability: LocalIntelligence.availability)
    }

    /// Exécuteur des analyses pour le moteur effectif : budget de lecture, tranches, garde
    /// contre la recopie et annulation y sont communs à toutes les fonctions.
    var detailAnalysisRunner: AnalysisRunner {
        AnalysisRunner(route: detailAnalysisRoute)
    }

    // MARK: - Retraitement et versions

    /// Corrections que porte la transcription, dans l'ordre où la confirmation les cite. Le
    /// statut du fichier n'y entre pas (`ReprocessRules`).
    func manualEditSummary(of recordingId: Int64) -> [(kind: ManualEdit.Kind, count: Int)] {
        guard let store,
            let edits = try? ReprocessRules.editsToConfirm(recordingId: recordingId, in: store)
        else { return [] }
        return edits
    }

    func previousTranscripts(of recordingId: Int64) -> [TranscriptSnapshot] {
        store?.transcriptSnapshots(recordingId: recordingId) ?? []
    }

    func hasPreviousTranscript(_ recordingId: Int64) -> Bool {
        store?.hasSnapshot(recordingId: recordingId) ?? false
    }

    /// Remet une version précédente de la transcription, puis réindexe l'enregistrement pour la
    /// recherche par le sens : ses empreintes sémantiques ne font pas partie de l'instantané.
    func restorePreviousTranscript(of recordingId: Int64, snapshotId: String?) throws {
        guard let store else { return }
        try store.restoreSnapshot(recordingId: recordingId, snapshotId: snapshotId)
        // Le calcul des vecteurs est long : il part hors du fil principal, et un échec (langue
        // que l'index ne couvre pas) n'a rien à empêcher.
        Task.detached(priority: .utility) {
            _ = try? SemanticIndex(store: store).index(recordingId: recordingId)
        }
    }

    /// Met en file une nouvelle diarisation seule. Rend faux quand un travail vise déjà ce
    /// fichier.
    ///
    /// Elle tournait hors de la file : ni progression, ni annulation, rien n'empêchait un
    /// second lancement, et la diarisation par voie des sources séparées était ignorée.
    @discardableResult
    func queueRediarization(of recordingId: Int64, choice: DiarizationOptions?) async -> Bool {
        guard let jobQueue, let recording = recording(id: recordingId) else { return false }
        return await jobQueue.enqueueRediarization(
            recordingId: recordingId, title: recording.title,
            options: settings.processingOptions, choice: choice)
    }

    // MARK: - Audio

    /// Vrai pour un enregistrement fait avec l'application : son original n'existe nulle part
    /// ailleurs.
    func isCapturedHere(_ recording: Recording) -> Bool {
        workspace.ownsCapture(at: recording.sourcePath)
    }

    /// Supprime les copies de travail de l'audio, et l'original d'une capture faite ici sur
    /// demande explicite. L'erreur remonte : un `try?` faisait passer un échec pour une
    /// suppression réussie.
    func discardWorkingAudio(of recordingId: Int64, includingOriginal: Bool) throws {
        guard let store else { return }
        try store.discardAudio(
            recordingId: recordingId, workspace: workspace,
            includingCapturedOriginal: includingOriginal)
    }

    // MARK: - Gabarits d'export

    /// Gabarits intégrés, puis ceux déposés dans le dossier `Templates` de l'espace de travail.
    func exportTemplates() -> [TemplateExporter.Template] {
        TemplateExporter.availableTemplates(in: workspace)
    }

    /// Gabarits proposés par Fichier ▸ Exporter la sélection, lus une fois puis à chaque
    /// retour dans l'application.
    var exportTemplatesForMenus: [TemplateExporter.Template] {
        ExportTemplateShelf.shelf(for: workspace).templates
    }

    /// Dossier des gabarits, créé au besoin pour que le Finder puisse l'ouvrir.
    func exportTemplatesFolder() throws -> URL {
        try TemplateExporter.prepareTemplatesDirectory(in: workspace)
    }

    /// Exporte la sélection avec un gabarit, un fichier par transcription.
    ///
    /// Même choix des fichiers qu'`exportVisibleRecordings(format:)` : la sélection, à défaut
    /// ce qui est listé, transcriptions terminées seulement. L'export par lot ne proposait
    /// aucun gabarit, alors que le moteur d'export savait les appliquer.
    func exportVisibleRecordings(template: TemplateExporter.Template) {
        let selected = selectedRecordingIds.isEmpty
            ? (selection.map { [$0] } ?? [])
            : Array(selectedRecordingIds)
        let candidates = selected.isEmpty
            ? visibleRecordings
            : visibleRecordings.filter { $0.id.map(selected.contains) ?? false }
        let ids = candidates.filter { $0.status == .done }.compactMap(\.id)
        guard !ids.isEmpty else {
            alert = AlertItem(
                title: String(localized: "Batch Export"),
                message: String(localized: "No finished transcript is selected."))
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = String(localized: "Export Here")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let message = exportBatch(recordingIds: ids, format: .txt, template: template, to: url)
        alert = AlertItem(title: String(localized: "Batch Export"), message: message)
    }
}

/// Gabarits d'export tenus pour la barre des menus.
///
/// Le corps des menus les relisait sur le disque à chaque réévaluation, c'est-à-dire à chaque
/// changement d'un état qu'il observe : dossier listé et fichiers lus sur le fil principal.
/// Ils sont lus une fois, puis au retour dans l'application, moment où un gabarit déposé
/// depuis le Finder devient visible, comme dans la feuille d'export.
@MainActor
@Observable
final class ExportTemplateShelf {

    private(set) var templates: [TemplateExporter.Template]
    @ObservationIgnored private let workspace: Workspace
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    /// Une étagère par espace de travail : l'espace peut changer en cours de session.
    private static var shelves: [URL: ExportTemplateShelf] = [:]

    static func shelf(for workspace: Workspace) -> ExportTemplateShelf {
        if let existing = shelves[workspace.root] { return existing }
        let created = ExportTemplateShelf(workspace: workspace)
        shelves[workspace.root] = created
        return created
    }

    private init(workspace: Workspace) {
        self.workspace = workspace
        templates = TemplateExporter.availableTemplates(in: workspace)
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    /// Relit le dossier, sans écriture quand rien n'a changé : `@Observable` notifie à chaque
    /// affectation, et les menus seraient réévalués pour rien.
    func reload() {
        let fresh = TemplateExporter.availableTemplates(in: workspace)
        if fresh != templates { templates = fresh }
    }
}
