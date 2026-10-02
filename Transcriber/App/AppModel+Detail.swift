import AppKit
import Foundation
import Observation
import os
import TranscriberCore

/// Ce que le volet de détail, l'inspecteur et leurs feuilles demandent au modèle
/// d'application, au-dessus de l'état qu'il tient déjà.
extension AppModel {

    // MARK: - Analyse

    /// Exécuteur des analyses pour le moteur effectif : budget de lecture, tranches, garde
    /// contre la recopie et annulation y sont communs à toutes les fonctions.
    ///
    /// Il part de `analysisRoute`, comme la ligne « Répond : » et la feuille des noms : la
    /// phrase affichée et l'appel ne peuvent pas désigner deux moteurs différents.
    var analysisRunner: AnalysisRunner {
        AnalysisRunner(route: analysisRoute)
    }

    // MARK: - Retraitement et versions

    /// Corrections que porte la transcription, dans l'ordre où la confirmation les cite. Le
    /// statut du fichier n'y entre pas (`ReprocessRules`).
    ///
    /// Nil quand la base ne répond pas : l'appelant demande alors confirmation, comme la
    /// bibliothèque. Une liste vide, rendue pour une erreur, faisait retraiter sans question
    /// un fichier dont on ne savait rien.
    func manualEditSummary(of recordingId: Int64) -> [(kind: ManualEdit.Kind, count: Int)]? {
        guard let store else { return nil }
        return try? ReprocessRules.editsToConfirm(recordingId: recordingId, in: store)
    }

    func previousTranscripts(of recordingId: Int64) -> [TranscriptSnapshot] {
        store?.transcriptSnapshots(recordingId: recordingId) ?? []
    }

    func hasPreviousTranscript(_ recordingId: Int64) -> Bool {
        store?.hasSnapshot(recordingId: recordingId) ?? false
    }

    /// Met en file une nouvelle diarisation seule. Rend faux quand un travail vise déjà ce
    /// fichier.
    ///
    /// Elle tournait hors de la file : ni progression, ni annulation, rien n'empêchait un
    /// second lancement, et la diarisation par voie des sources séparées était ignorée.
    /// Refusée pendant un déplacement de l'espace de travail, comme les autres mises en file :
    /// son résultat irait dans l'ancienne base.
    @discardableResult
    func queueRediarization(of recordingId: Int64, choice: DiarizationOptions?) async -> Bool {
        guard let jobQueue, !isMovingWorkspace, let recording = recording(id: recordingId)
        else { return false }
        return await jobQueue.enqueueRediarization(
            recordingId: recordingId, title: recording.title,
            options: settings.processingOptions, choice: choice)
    }

    // MARK: - Fin de l'application

    /// Écrit un titre sans réécrire la note de l'export automatique, que l'appelant réécrit
    /// lui-même ensuite. Rend vrai si le titre a changé.
    ///
    /// Mêmes règles que `rename`, qui part, lui, réécrire la note hors du fil principal : à la
    /// fin de l'application, cette tâche croiserait la réécriture synchrone de
    /// `refreshExportedNoteBeforeExit`, et deux réécritures concurrentes sous un nouveau titre
    /// laissent deux notes, la seconde départagée par l'identifiant de l'enregistrement.
    func writeTitle(_ title: String, of recordingId: Int64) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let store, var recording = try? store.recording(id: recordingId),
            recording.title != trimmed
        else { return false }
        recording.title = trimmed
        do {
            try store.update(recording)
            return true
        } catch {
            Self.exitLog.error(
                "Title not saved on quit: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Réécrit la note de l'export automatique sur le fil appelant, pour la fin de
    /// l'application.
    ///
    /// `refreshExportedNote` la réécrit dans une tâche détachée, et le processus se termine
    /// sans l'attendre : une correction faite moins de deux secondes avant ⌘Q n'arrivait
    /// jamais dans le coffre de notes. Un échec va au journal, joint aux signalements : il n'y
    /// a plus de fenêtre pour une alerte.
    func refreshExportedNoteBeforeExit(recordingId: Int64) {
        let settings = self.settings.noteExport
        guard settings.isEnabled, let pipeline,
            (try? store?.recording(id: recordingId))?.exportedNotePath != nil
        else { return }
        do {
            _ = try pipeline.reexportNote(recordingId: recordingId, settings: settings)
        } catch {
            Self.exitLog.error(
                "Exported note not rewritten on quit: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private static let exitLog = Logger(subsystem: AppLog.subsystem, category: "export")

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
