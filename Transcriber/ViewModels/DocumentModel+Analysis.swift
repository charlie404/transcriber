import Foundation
import TranscriberCore

/// Analyse en cours dans l'onglet Analyse.
struct AnalysisActivity: Equatable {

    enum Kind: Equatable {
        case summary
        case meetingNotes
        case title
        case translation(String)
    }

    let kind: Kind
    /// Avancement d'une analyse en plusieurs appels, nil tant qu'il n'est pas connu.
    var progress: AnalysisProgress?
}

/// Titre et mots clés proposés, avec ce que dit l'analyse de la part lue.
struct TitleSuggestionResult: Equatable {
    let suggestion: LocalIntelligence.TitleSuggestion
    let notices: [String]
}

/// Traduction de la transcription, prête à copier ou à enregistrer.
struct TranslationResult: Identifiable {
    let id = UUID()
    let translation: TranscriptTranslation
    let document: TranscriptDocument
    let notices: [String]

    /// Copie du document au texte traduit, horodatages et locuteurs compris.
    var translatedDocument: TranscriptDocument { translation.applied(to: document) }
}

/// Analyses lancées depuis l'inspecteur : une à la fois, arrêtables, et rattachées au document
/// qui les a lancées.
extension DocumentModel {

    /// Ce qu'une analyse dit d'elle-même : part de la transcription lue, réponse coupée,
    /// langue que le modèle de macOS ne revendique pas. Sans ces phrases, un résumé fondé sur
    /// un dixième d'une réunion se présentait comme le résumé de la réunion.
    nonisolated static func notices<Value>(of result: AnalysisResult<Value>) -> [String] {
        [result.coverage.notice, result.truncationNotice, result.languageNotice].compactMap { $0 }
    }

    var isAnalyzing: Bool { analysisActivity != nil }

    func summarize(with runner: AnalysisRunner) {
        guard let value = document else { return }
        runAnalysis(.summary) { [weak self] progress in
            let result = try await runner.summarize(value, progress: progress)
            try Task.checkCancellation()
            self?.storeSummary(result.value)
            self?.summaryNotices = Self.notices(of: result)
        }
    }

    func makeMeetingNotes(with runner: AnalysisRunner) {
        guard let value = document else { return }
        runAnalysis(.meetingNotes) { [weak self] progress in
            let result = try await runner.digest(value, progress: progress)
            try Task.checkCancellation()
            guard let self else { return }
            self.meetingNotes = result.value
            self.meetingNotesNotices = Self.notices(of: result)
            do {
                try self.store.saveMeetingNotes(result.value, recordingId: self.recordingId)
            } catch {
                self.lastError = error.localizedDescription
            }
        }
    }

    func suggestTitleAndKeywords(with runner: AnalysisRunner) {
        guard let value = document else { return }
        runAnalysis(.title) { [weak self] _ in
            let result = try await runner.titleAndKeywords(value)
            try Task.checkCancellation()
            self?.titleSuggestion = TitleSuggestionResult(
                suggestion: result.value, notices: Self.notices(of: result))
        }
    }

    func translate(to languageCode: String, with runner: AnalysisRunner) {
        guard let value = document else { return }
        runAnalysis(.translation(languageCode)) { [weak self] progress in
            let result = try await runner.translate(value, to: languageCode, progress: progress)
            try Task.checkCancellation()
            let target = runner.translationTargetNotice(for: languageCode)
            self?.translation = TranslationResult(
                translation: result.value, document: value,
                notices: Self.notices(of: result) + [target].compactMap { $0 })
        }
    }

    /// Arrête l'analyse en cours. Un résultat qui arriverait encore est ignoré.
    ///
    /// Une analyse partait dans une tâche que personne ne gardait : un clic de trop sur
    /// « Compte rendu » grisait le panneau jusqu'à cinq minutes avec un outil en ligne de
    /// commande, et fermer la feuille ne retirait pas la requête déjà partie.
    func stopAnalysis() {
        analysisTask?.cancel()
        analysisTask = nil
        analysisToken = nil
        analysisActivity = nil
    }

    private func runAnalysis(
        _ kind: AnalysisActivity.Kind,
        _ work: @escaping @MainActor (@escaping AnalysisRunner.ProgressHandler) async throws -> Void
    ) {
        guard analysisTask == nil else { return }
        analysisFailure = nil
        analysisActivity = AnalysisActivity(kind: kind)
        let token = UUID()
        analysisToken = token
        let progress: AnalysisRunner.ProgressHandler = { [weak self] value in
            Task { @MainActor in
                guard let self, self.analysisToken == token else { return }
                self.analysisActivity?.progress = value
            }
        }
        analysisTask = Task { [weak self] in
            do {
                try await work(progress)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled, let self, self.analysisToken == token {
                    self.analysisFailure = error.localizedDescription
                }
            }
            guard let self, self.analysisToken == token else { return }
            self.analysisTask = nil
            self.analysisToken = nil
            self.analysisActivity = nil
        }
    }
}
