import Foundation
import TranscriberCore

/// Actions de la bibliothèque, de la recherche et de l'écran Enregistrer qui demandent plus
/// qu'un appel direct : confirmation chiffrée, erreur à montrer, travail hors du fil principal.
///
/// Elles s'appuient sur l'état existant d'`AppModel` ; aucune ne tient d'état propre.
extension AppModel {

    // MARK: - Import vers le dossier affiché

    /// Importe en rangeant les fichiers là où l'utilisateur regarde.
    ///
    /// Déposés dans la vue d'un dossier, les fichiers partaient à la racine : ils
    /// n'apparaissaient pas dans la liste affichée, et le dépôt paraissait sans effet. Dans la
    /// vue d'une étiquette, ils la reçoivent pour la même raison. Un doublon reste où il est :
    /// le déplacer en douce déferait un classement que personne n'a demandé de changer.
    func importFiles(_ urls: [URL], into destination: SidebarItem?) {
        guard let store else { return }
        let importer = MediaImporter(store: store, workspace: workspace)
        var folderId: Int64?
        var tagId: Int64?
        switch destination {
        case .folder(let id): folderId = id
        case .tag(let id): tagId = id
        default: break
        }
        Task {
            let result = await importer.import(urls, folderId: folderId)
            if let tagId, !result.imported.isEmpty {
                do {
                    try store.addTag(tagId, to: result.imported.compactMap(\.id))
                } catch {
                    self.alert = AlertItem(
                        title: String(localized: "Tag"), message: error.localizedDescription)
                }
            }
            if !result.rejected.isEmpty {
                self.alert = AlertItem(
                    title: String(localized: "Files skipped: \(result.rejected.count)"),
                    message: Self.listing(
                        result.rejected.map { "\($0.url.lastPathComponent): \($0.reason)" }))
            } else if !result.duplicates.isEmpty {
                // Un fichier déjà en bibliothèque était écarté sans un mot : le dépôt semblait
                // avoir échoué. On le nomme, et on montre l'exemplaire qui existe déjà.
                self.alert = AlertItem(
                    title: String(localized: "Already in the library: \(result.duplicates.count)"),
                    message: Self.listing(result.duplicates.map(\.title)))
            }
            if settings.autoStartProcessing {
                for recording in result.imported { self.enqueue(recording) }
                // Un doublon resté en échec ou jamais traité mérite une nouvelle tentative :
                // c'est probablement pour cela que l'utilisateur le redépose.
                for recording in result.duplicates
                where recording.status == .failed || recording.status == .pending {
                    self.enqueue(recording)
                }
            }
            if self.selectedRecordingIds.isEmpty {
                self.selection = result.imported.first?.id ?? result.duplicates.first?.id
            }
            self.refreshOrganisation()
        }
    }

    /// Cinq lignes au plus : au-delà, l'alerte dépasserait l'écran. Le reste est compté, pour
    /// qu'un lot de quarante refus ne passe pas pour cinq.
    private static func listing(_ lines: [String]) -> String {
        let shown = lines.prefix(5).joined(separator: "\n")
        guard lines.count > 5 else { return shown }
        return shown + "\n" + String(localized: "And \(lines.count - 5) more.")
    }

    // MARK: - Transcription d'une sélection

    func transcriptionBatch(for ids: [Int64]) -> RecordingSelection.TranscriptionBatch {
        RecordingSelection.transcriptionBatch(for: ids, in: recordings)
    }

    /// Ne met en file que ce qui n'est pas encore transcrit.
    ///
    /// Sélectionner un dossier et choisir « Transcrire » pour traiter les fichiers nouveaux
    /// retranscrivait aussi ceux qui étaient terminés, et leurs corrections disparaissaient.
    func transcribeUnfinished(recordingIds: [Int64]) {
        for id in transcriptionBatch(for: recordingIds).toTranscribe {
            if let recording = recording(id: id) { enqueue(recording) }
        }
    }

    /// Retranscrit des fichiers terminés : action distincte, confirmée par l'appelant quand
    /// les transcriptions portent des corrections.
    func retranscribeFinished(recordingIds: [Int64]) {
        for id in transcriptionBatch(for: recordingIds).alreadyTranscribed {
            if let recording = recording(id: id) { enqueue(recording) }
        }
    }

    /// Corrections qu'une retranscription remplacerait ; nil si la base ne répond pas, ce
    /// que l'appelant traite comme « des corrections possibles » plutôt que comme aucune.
    func retranscriptionImpact(of ids: [Int64]) -> RetranscriptionImpact? {
        try? store?.retranscriptionImpact(of: ids)
    }

    // MARK: - Supprimer l'audio, garder le texte

    func audioOwnership(of ids: [Int64]) -> AudioOwnership {
        AudioOwnership.classify(ids.compactMap { recording(id: $0) }, in: workspace)
    }

    /// Retire les copies de travail de l'audio ; l'original d'une capture seulement sur
    /// demande explicite.
    ///
    /// L'ancienne entrée taisait les erreurs : un échec laissait croire la place libérée.
    func deleteAudioKeepingText(recordingIds: [Int64], includingCapturedOriginals: Bool) {
        guard let store else { return }
        var failures: [String] = []
        for id in recordingIds {
            do {
                try store.discardAudio(
                    recordingId: id, workspace: workspace,
                    includingCapturedOriginal: includingCapturedOriginals)
            } catch {
                let title = recording(id: id)?.title ?? ""
                failures.append("\(title): \(error.localizedDescription)")
            }
        }
        guard !failures.isEmpty else { return }
        alert = AlertItem(
            title: String(localized: "Audio not deleted"), message: Self.listing(failures))
    }

    // MARK: - Étiquettes

    func tagMembership(of ids: [Int64]) -> [Int64: TagMembership] {
        (try? store?.tagMembership(of: ids)) ?? [:]
    }

    /// Pose ou retire une étiquette sur une sélection, sans toucher aux autres étiquettes.
    func setTag(_ tagId: Int64, on ids: [Int64], applied: Bool) {
        guard let store, !ids.isEmpty else { return }
        do {
            if applied {
                try store.addTag(tagId, to: ids)
            } else {
                try store.removeTag(tagId, from: ids)
            }
        } catch {
            alert = AlertItem(title: String(localized: "Tag"), message: error.localizedDescription)
        }
        refreshOrganisation()
    }

    /// Supprime une étiquette et rend de quoi défaire la suppression.
    @discardableResult
    func deleteTagKeepingUndo(_ id: Int64) -> TagDeletion? {
        guard let store else { return nil }
        do {
            let deletion = try store.deleteTagKeepingUndo(id: id)
            refreshOrganisation()
            return deletion
        } catch {
            alert = AlertItem(title: String(localized: "Tag"), message: error.localizedDescription)
            return nil
        }
    }

    func restoreTag(_ deletion: TagDeletion) {
        guard let store else { return }
        do {
            try store.restoreTag(deletion)
        } catch {
            alert = AlertItem(title: String(localized: "Tag"), message: error.localizedDescription)
        }
        refreshOrganisation()
    }

    // MARK: - Dossiers

    func folderDeletionImpact(_ id: Int64) -> FolderDeletionImpact? {
        try? store?.folderDeletionImpact(id: id)
    }

    /// Supprime un dossier et rend de quoi défaire la suppression.
    @discardableResult
    func deleteFolder(_ id: Int64, mode: FolderDeletionMode) -> FolderDeletion? {
        guard let store else { return nil }
        do {
            let deletion = try store.deleteFolder(id: id, mode: mode)
            refreshOrganisation()
            return deletion
        } catch {
            alert = AlertItem(
                title: String(localized: "Folder not deleted"), message: error.localizedDescription)
            return nil
        }
    }

    func restoreFolders(_ deletion: FolderDeletion) {
        guard let store else { return }
        do {
            try store.restoreFolders(deletion)
        } catch {
            alert = AlertItem(
                title: String(localized: "Folder not restored"), message: error.localizedDescription)
        }
        refreshOrganisation()
    }

    /// Range un dossier dans un autre, ou à la racine ; le cœur refuse les boucles.
    func moveFolder(_ id: Int64, under parentId: Int64?) {
        guard let store, id != parentId else { return }
        do {
            try store.moveFolder(id: id, under: parentId)
        } catch {
            alert = AlertItem(
                title: String(localized: "Folder not moved"), message: error.localizedDescription)
        }
        refreshOrganisation()
    }

    // MARK: - Reprise après un arrêt manqué

    /// Propose aussitôt ce qui a été écrit d'une capture dont l'arrêt a échoué.
    ///
    /// Le cœur rend la capture à la reprise sans rien écrire, si bien que ce balayage la
    /// trouve même sur un disque plein. Sans lui, le début de la réunion n'apparaissait
    /// qu'au lancement suivant, et l'utilisateur le croyait perdu.
    func offerRecoveryAfterFailedStop() {
        pendingRecoveries = RecordingRecovery.pendingRecoveries(in: workspace)
        guard !pendingRecoveries.isEmpty else { return }
        recorder.recoveryFollowsFailedStop = true
        presentRecordingRecovery = true
    }

    // MARK: - Recherche par le sens

    /// Recherche par le sens hors du fil principal.
    ///
    /// L'appel synchrone relisait tout l'index pendant que la fenêtre attendait : un dixième
    /// de seconde à 51 heures de bibliothèque, près d'une demi-seconde à 200.
    func semanticSearchOutcome(_ filters: SearchFilters) async throws -> SemanticIndex.Outcome {
        guard let store else { return SemanticIndex.Outcome() }
        return try await Self.searchByMeaning(store: store, filters: filters)
    }

    private nonisolated static func searchByMeaning(store: LibraryStore, filters: SearchFilters)
        async throws -> SemanticIndex.Outcome
    {
        try await SemanticIndex(store: store)
            .searchOutcome(filters.query, filters: filters, language: filters.language)
    }

    /// État de l'index par rapport à la bibliothèque, lu hors du fil principal.
    func loadSemanticIndexStatus() async -> SemanticIndex.Status? {
        guard let store else { return nil }
        return await Self.readIndexStatus(store: store)
    }

    private nonisolated static func readIndexStatus(store: LibraryStore) async
        -> SemanticIndex.Status?
    {
        try? SemanticIndex(store: store).status()
    }

    /// Indexe ce qui ne l'est pas encore, sans recalculer ce qui est à jour.
    func refreshSemanticIndex(progress: @escaping @Sendable (Double) -> Void) async throws
        -> SemanticIndex.RefreshReport
    {
        guard let store else { return SemanticIndex.RefreshReport() }
        return try await Self.refreshIndex(store: store, progress: progress)
    }

    private nonisolated static func refreshIndex(
        store: LibraryStore, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> SemanticIndex.RefreshReport {
        try SemanticIndex(store: store).refresh(progress: progress)
    }

    /// Recherche dans les titres, avec les filtres de l'écran.
    func searchTitles(filters: SearchFilters) -> [NoteHit] {
        (try? store?.searchTitles(filters: filters)) ?? []
    }
}
