import Foundation
import Observation
import SwiftUI
import TranscriberCore

/// État de l'éditeur pour un enregistrement : document observé, sélection, corrections.
@MainActor
@Observable
final class DocumentModel {

    let recordingId: Int64
    let store: LibraryStore
    private let operations: SpeakerOperations
    private let library: VoiceLibrary
    /// Rechercher-remplacer sur le document courant (EDI-07).
    let search: DocumentSearch

    private(set) var document: TranscriptDocument?
    private(set) var statistics: [SpeakerStatistics] = []
    private(set) var waveform: [Float] = []
    private(set) var annotations: [Annotation] = []
    var selectedSegmentIds: Set<Int64> = []
    /// Échec d'une correction, d'un export ou d'une écriture, à montrer puis remettre à nil.
    ///
    /// Il était écrit à douze endroits et lu nulle part : « Scinder à la position de lecture »
    /// ne faisait rien, sans un mot, et un export raté ressemblait à un export réussi.
    var lastError: String?

    /// Vrai pendant qu'un traitement du même fichier tourne : sa fin remplacera la
    /// transcription, et une correction faite entre-temps ne survivrait que dans la copie mise
    /// de côté. L'éditeur et le panneau des locuteurs se mettent alors en lecture seule.
    var isLocked = false {
        didSet { if isLocked { commitPendingEdit(undoManager: nil) } }
    }

    /// Vrai pendant un déplacement de l'espace de travail. Posé par le volet, qui connaît le
    /// modèle d'application.
    ///
    /// Le voile du déplacement fait de la fenêtre le premier répondeur, et Édition ▸ Annuler
    /// reste actif dans la barre des menus : ⌘Z ou ⇧⌘Z pendant la copie défaisait une
    /// correction dans l'ancienne base, perdue avec elle, alors que l'historique la croyait
    /// défaite.
    @ObservationIgnored var isWorkspaceMoving: @MainActor () -> Bool = { false }

    /// Segment en cours d'édition et texte saisi.
    ///
    /// Tenus ici et non dans l'éditeur : la saisie vivait dans l'état de la vue et n'était
    /// écrite que par « Enregistrer ». Un double-clic sur le segment suivant, un changement
    /// d'enregistrement ou la fermeture de la fenêtre l'abandonnaient sans rien dire. Elle est
    /// désormais validée dès que l'édition quitte le segment, comme un renommage dans le
    /// Finder ; seul Échap l'abandonne.
    private(set) var editingSegmentId: Int64?
    var editingText: String = ""

    /// Résumé persisté, rechargé avec le fichier. Il vivait auparavant dans l'état d'une vue
    /// et disparaissait au premier changement de sélection.
    private(set) var summary: RecordingSummary?
    /// Notes libres en cours de saisie. Le brouillon est tenu ici et non dans la vue, pour
    /// survivre au repliement de l'inspecteur.
    var notesDraft: String = ""
    /// Notes telles qu'elles sont en base. Sans ce témoin, quitter un enregistrement dont
    /// l'onglet Notes n'a jamais été ouvert réécrirait le brouillon vide par-dessus ce
    /// qu'une autre surface (ligne de commande, serveur MCP) vient d'écrire.
    private var storedNotes: String = ""

    /// Fils de discussion de cet enregistrement, et messages du fil ouvert.
    ///
    /// L'état vit ici, pas dans la vue : l'inspecteur se replie, change d'onglet et se
    /// reconstruit, et une conversation qui disparaîtrait à chaque fois ne serait pas une
    /// conversation. La base en garde la trace, cet état n'en est que la copie affichée.
    private(set) var conversations: [Conversation] = []
    private(set) var chatMessages: [ChatMessage] = []
    private(set) var openConversationId: Int64?

    // MARK: Analyses en cours
    //
    // Tenues par le document et non par les panneaux : un compte rendu lancé sur A s'affichait
    // sous B, et changer d'onglet effaçait un résultat qui avait demandé quarante secondes.
    // Écrites seulement par `DocumentModel+Analysis.swift`.

    /// Analyse de l'onglet Analyse en cours, avec son avancement.
    var analysisActivity: AnalysisActivity?
    var analysisFailure: String?
    /// Ce que dit le dernier résumé produit sur la part lue, une réponse coupée ou la langue.
    var summaryNotices: [String] = []
    /// Compte rendu de l'enregistrement, gardé dans son dossier.
    var meetingNotes: LocalIntelligence.MeetingDigest?
    var meetingNotesNotices: [String] = []
    var titleSuggestion: TitleSuggestionResult?
    var translation: TranslationResult?
    @ObservationIgnored var analysisTask: Task<Void, Never>?
    @ObservationIgnored var analysisToken: UUID?

    /// Fil dont la réponse est attendue : la réponse s'y range, même si l'utilisateur a ouvert
    /// un autre fil entre-temps.
    private(set) var pendingAnswerConversationId: Int64?
    private(set) var chatFailure: ChatFailure?
    /// Ce que dit chaque réponse produite pendant cette session sur la part lue.
    private(set) var answerNotices: [Int64: [String]] = [:]
    @ObservationIgnored private var chatTask: Task<Void, Never>?
    @ObservationIgnored private var chatToken: UUID?

    private var observationTask: Task<Void, Never>?
    private var notesFlushTask: Task<Void, Never>?

    /// Appelé quand ce que contient un export a changé (texte, locuteurs, notes, résumé), pour
    /// que l'export automatique réécrive la note. Posé par le volet, qui connaît le modèle
    /// d'application.
    ///
    /// La note n'était écrite qu'en fin de traitement : nommer les locuteurs ou corriger le
    /// texte ne changeait pas le fichier déjà versé dans le coffre de notes. L'appel suit une
    /// modification validée, jamais une frappe, et se regroupe : dix corrections d'affilée
    /// réécrivent la note une fois.
    @ObservationIgnored var onExportedContentChange: (@MainActor (Int64) -> Void)?
    @ObservationIgnored private var exportRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var exportRefreshPending = false

    init(recordingId: Int64, store: LibraryStore, similarityThreshold: Float) {
        self.recordingId = recordingId
        self.store = store
        self.operations = SpeakerOperations(store: store)
        self.library = VoiceLibrary(store: store, similarityThreshold: similarityThreshold)
        self.search = DocumentSearch(store: store)
        // Premier instantane lu tout de suite. L'observation ne livre qu'apres le premier
        // rendu : sans cette lecture, l'editeur passe par son etat « pas de transcription »
        // a chaque changement de selection, ce qui demonte puis remonte tout son sous-arbre
        // de vues AppKit. C'est l'operation la plus couteuse d'un changement de selection,
        // pour une lecture qui coute une vingtaine de millisecondes.
        self.document = try? store.loadDocument(recordingId: recordingId)
        self.statistics = (try? store.statistics(recordingId: recordingId)) ?? []
        self.annotations = (try? store.annotations(recordingId: recordingId)) ?? []
        self.summary = try? store.summary(recordingId: recordingId)
        self.meetingNotes = store.meetingNotes(recordingId: recordingId)
        self.notesDraft = (try? store.recording(id: recordingId))??.notes ?? ""
        self.storedNotes = self.notesDraft
        self.conversations = (try? store.conversations(recordingId: recordingId)) ?? []
        // Le fil le plus récent s'ouvre de lui-même : reprendre là où l'on s'était arrêté est
        // ce qu'on attend d'un échange, et créer un fil vide à chaque ouverture en sèmerait
        // autant que de clics sur l'onglet.
        if let latest = self.conversations.first?.id {
            self.openConversationId = latest
            self.chatMessages = (try? store.messages(conversationId: latest)) ?? []
        }
        loadWaveformIfNeeded()
        observe()
    }

    /// Arrete l'observation de la base quand le document quitte l'ecran : un deinit ne peut
    /// pas toucher un etat isole au fil principal, l'arret doit donc etre demande.
    func stopObserving() {
        // La correction en cours est écrite, sans entrée d'annulation : la pile appartient à
        // la fenêtre, qui la vide au changement de document.
        commitPendingEdit(undoManager: nil)
        // Le brouillon en attente part maintenant : la vue disparaît, et l'anti-rebond
        // n'aurait plus personne pour le déclencher.
        flushNotes()
        flushExportRefresh()
        // Une analyse lancée sur ce fichier n'a plus personne pour la lire, et un service
        // externe continuerait de recevoir la transcription.
        stopAnalysis()
        stopAnswer()
        observationTask?.cancel()
        observationTask = nil
    }

    private func observe() {
        observationTask?.cancel()
        observationTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await value in store.observeDocument(recordingId: recordingId) {
                    // L'observation livre d'abord une valeur identique a celle que l'init
                    // vient de lire. La reaffecter reconstruirait tout l'editeur pour rien :
                    // `@Observable` notifie a chaque ecriture, sans comparer.
                    guard value != self.document else { continue }
                    self.document = value
                    // Une note écrite ailleurs (ligne de commande, serveur MCP) est reprise,
                    // sauf si l'utilisateur est en train d'en saisir une : sa frappe gagne.
                    let external = value?.recording.notes ?? ""
                    if external != self.storedNotes, self.notesDraft == self.storedNotes {
                        self.storedNotes = external
                        self.notesDraft = external
                    }
                    self.statistics = (try? self.store.statistics(recordingId: self.recordingId)) ?? []
                    self.annotations =
                        (try? self.store.annotations(recordingId: self.recordingId)) ?? []
                    self.loadWaveformIfNeeded()
                }
            } catch {
                self.lastError = error.localizedDescription
            }
        }
    }

    private func loadWaveformIfNeeded() {
        guard waveform.isEmpty,
            let path = document?.recording.normalizedAudioPath
        else { return }
        let peaksURL = URL(fileURLWithPath: path).deletingPathExtension()
            .appendingPathExtension("peaks")
        let values = AudioNormalizer.loadWaveform(at: peaksURL)
        if !values.isEmpty { waveform = values }
    }

    // MARK: - Accès

    var segments: [Segment] { document?.segments ?? [] }
    var speakers: [Speaker] { document?.speakers ?? [] }

    func words(of segment: Segment) -> [Word] {
        guard let id = segment.id else { return [] }
        return document?.words[id] ?? []
    }

    func speaker(id: Int64?) -> Speaker? { document?.speaker(id: id) }

    /// Segment lu à un instant donné, pour le défilement automatique.
    func segment(at time: Double) -> Segment? {
        segments.last { $0.start <= time } ?? segments.first
    }

    /// Mot lu à un instant donné (EDI-02).
    func word(at time: Double, in segment: Segment) -> Word? {
        words(of: segment).last { $0.start <= time }
    }

    var chapters: [Annotation] { annotations.filter { $0.kind == .chapter } }
    var marks: [Annotation] { annotations.filter { $0.kind != .chapter } }

    // MARK: - Édition du texte (EDI-01)

    /// Ouvre l'édition d'un segment, après avoir validé celle d'un autre.
    func beginEditing(_ segment: Segment, undoManager: UndoManager?) {
        guard !isLocked, let id = segment.id, editingSegmentId != id else { return }
        commitPendingEdit(undoManager: undoManager)
        editingSegmentId = id
        editingText = segment.text
    }

    /// Écrit la saisie en cours, si elle diffère du texte enregistré.
    func commitPendingEdit(undoManager: UndoManager?) {
        guard let id = editingSegmentId else { return }
        let text = editingText
        editingSegmentId = nil
        editingText = ""
        guard let current = segments.first(where: { $0.id == id }), current.text != text else {
            return
        }
        perform(String(localized: "Edit Text"), undoManager: undoManager, scope: .pendingEdit) {
            try operations.updateText(segmentId: id, text: text)
        }
    }

    /// Abandonne la saisie sans rien écrire : « Annuler » enregistrait la saisie comme
    /// « Enregistrer », et corrompait donc la transcription par le bouton censé l'en protéger.
    func cancelEditing() {
        editingSegmentId = nil
        editingText = ""
    }

    // MARK: - Repères et chapitres (EDI-08, EDI-09)

    @discardableResult
    func addAnnotation(
        kind: AnnotationKind, at time: Double, text: String = "", undoManager: UndoManager?
    ) -> Annotation? {
        var created: Annotation?
        perform(kind.label, undoManager: undoManager, scope: .annotations) {
            let result = try operations.addAnnotation(
                Annotation(recordingId: recordingId, kind: kind, start: time, text: text))
            created = result.annotation
            return result.undo
        }
        reloadAnnotations()
        return created
    }

    func updateAnnotation(_ annotation: Annotation, text: String, undoManager: UndoManager?) {
        var value = annotation
        value.text = text
        perform(String(localized: "Edit Marker"), undoManager: undoManager, scope: .annotations) {
            try operations.updateAnnotation(value)
        }
        reloadAnnotations()
    }

    func deleteAnnotation(_ annotation: Annotation, undoManager: UndoManager?) {
        guard let id = annotation.id else { return }
        perform(String(localized: "Delete Marker"), undoManager: undoManager, scope: .annotations) {
            try operations.deleteAnnotation(id: id)
        }
        reloadAnnotations()
    }

    /// Remplace les chapitres ; ceux qu'on avait retouchés reviennent par ⌘Z.
    func generateChapters(undoManager: UndoManager?) {
        perform(String(localized: "Generate Chapters"), undoManager: undoManager, scope: .annotations) {
            try operations.generateChapters(recordingId: recordingId).undo
        }
        reloadAnnotations()
    }

    func clearChapters(undoManager: UndoManager?) {
        perform(String(localized: "Clear Chapters"), undoManager: undoManager, scope: .annotations) {
            try operations.clearChapters(recordingId: recordingId)
        }
        reloadAnnotations()
    }

    private func reloadAnnotations() {
        annotations = (try? store.annotations(recordingId: recordingId)) ?? []
    }

    // MARK: - Fils de discussion

    func openConversation(_ id: Int64) {
        openConversationId = id
        chatMessages = (try? store.messages(conversationId: id)) ?? []
    }

    /// Ouvre un fil neuf, sans l'écrire : une conversation naît de sa première question.
    ///
    /// Créer la ligne au clic laisserait des fils vides dans la liste dès qu'on ouvre l'onglet
    /// puis qu'on passe à autre chose, et l'utilisateur devrait faire le ménage d'une chose
    /// qu'il n'a pas demandée.
    func startNewConversation() {
        openConversationId = nil
        chatMessages = []
    }

    /// Une réponse est attendue dans le fil ouvert.
    var isAnsweringOpenConversation: Bool {
        pendingAnswerConversationId != nil && pendingAnswerConversationId == openConversationId
    }

    /// Une réponse est attendue, dans un fil ou un autre.
    ///
    /// Dérivé d'un état observé : `chatTask` ne l'est pas, et le bouton d'envoi qui le lisait
    /// restait grisé après un arrêt ou un échec, jusqu'à la frappe suivante.
    var isAnswering: Bool { pendingAnswerConversationId != nil }

    /// Échec à montrer dans le fil ouvert.
    var openConversationFailure: String? {
        guard let chatFailure, chatFailure.conversationId == openConversationId else { return nil }
        return chatFailure.message
    }

    /// Question du fil ouvert restée sans réponse, qu'on peut reposer.
    var unansweredQuestion: ChatMessage? {
        guard !isAnsweringOpenConversation else { return nil }
        return ConversationRules.unansweredQuestion(in: chatMessages)
    }

    func notices(forAnswer message: ChatMessage) -> [String] {
        message.id.flatMap { answerNotices[$0] } ?? []
    }

    /// Pose une question dans le fil ouvert, ou dans un fil neuf.
    ///
    /// La question est écrite avant la réponse : elle doit survivre à un échec du modèle, sans
    /// quoi l'utilisateur perdrait ce qu'il vient d'écrire au moment précis où il faudrait le
    /// réessayer.
    func ask(_ question: String, with runner: AnalysisRunner) {
        guard chatTask == nil, let value = document,
            let asked = appendQuestion(question)
        else { return }
        answer(
            question, history: asked.history, conversationId: asked.conversationId,
            document: value, runner: runner)
    }

    /// Repose la dernière question du fil ouvert, restée sans réponse, sans la réécrire.
    func retryUnansweredQuestion(with runner: AnalysisRunner) {
        guard chatTask == nil, let value = document, let conversationId = openConversationId,
            let question = ConversationRules.unansweredQuestion(in: chatMessages)
        else { return }
        answer(
            question.text,
            history: ConversationRules.history(before: question, in: chatMessages),
            conversationId: conversationId, document: value, runner: runner)
    }

    /// Arrête la réponse en cours. La question reste dans le fil, prête à être reposée.
    func stopAnswer() {
        chatTask?.cancel()
        chatTask = nil
        chatToken = nil
        pendingAnswerConversationId = nil
    }

    private func answer(
        _ question: String, history: [ChatMessage], conversationId: Int64,
        document value: TranscriptDocument, runner: AnalysisRunner
    ) {
        chatFailure = nil
        pendingAnswerConversationId = conversationId
        let token = UUID()
        chatToken = token
        chatTask = Task { [weak self] in
            do {
                let result = try await runner.answer(question: question, in: value, history: history)
                try Task.checkCancellation()
                self?.appendAnswer(
                    result.value, to: conversationId, notices: Self.notices(of: result))
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled {
                    self?.chatFailure = ChatFailure(
                        conversationId: conversationId, message: error.localizedDescription)
                }
            }
            guard let self, self.chatToken == token else { return }
            self.chatTask = nil
            self.chatToken = nil
            self.pendingAnswerConversationId = nil
        }
    }

    /// Écrit la question dans le fil ouvert, en créant le fil au besoin, et rend l'historique
    /// d'avant elle : la question est déjà dans l'invite, l'y répéter ferait croire au modèle
    /// qu'on la lui a posée deux fois.
    private func appendQuestion(_ text: String) -> (conversationId: Int64, history: [ChatMessage])? {
        do {
            let conversationId: Int64
            if let existing = openConversationId {
                conversationId = existing
            } else {
                guard let created = try store.createConversation(recordingId: recordingId).id
                else { return nil }
                conversationId = created
                openConversationId = created
            }
            let previous = chatMessages
            let message = try store.appendMessage(
                conversationId: conversationId, role: .user, text: text)
            chatMessages.append(message)
            reloadConversations()
            return (conversationId, previous)
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    /// Range la réponse dans le fil de sa question, qu'il soit ouvert ou non.
    private func appendAnswer(_ text: String, to conversationId: Int64, notices: [String]) {
        do {
            let message = try store.appendMessage(
                conversationId: conversationId, role: .assistant, text: text)
            if let id = message.id, !notices.isEmpty { answerNotices[id] = notices }
            if openConversationId == conversationId { chatMessages.append(message) }
            reloadConversations()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func deleteConversation(_ id: Int64) {
        if pendingAnswerConversationId == id { stopAnswer() }
        do {
            try store.deleteConversation(id: id)
        } catch {
            lastError = error.localizedDescription
        }
        reloadConversations()
        if openConversationId == id {
            if let next = conversations.first?.id {
                openConversation(next)
            } else {
                startNewConversation()
            }
        }
    }

    func renameConversation(_ id: Int64, to title: String) {
        do {
            try store.renameConversation(id: id, title: title)
        } catch {
            lastError = error.localizedDescription
        }
        reloadConversations()
    }

    private func reloadConversations() {
        conversations = (try? store.conversations(recordingId: recordingId)) ?? []
    }

    // MARK: - Résumé et notes

    /// Enregistre le résumé rendu par le modèle.
    func storeSummary(_ text: String) {
        do {
            summary = try store.saveSummary(recordingId: recordingId, text: text)
            exportedContentDidChange()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Enregistre le résumé retouché par l'utilisateur, marqué comme tel pour qu'une
    /// régénération demande confirmation avant de l'effacer.
    func storeEditedSummary(_ text: String) {
        do {
            summary = try store.saveSummary(recordingId: recordingId, text: text, isEdited: true)
            exportedContentDidChange()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func clearSummary() {
        do {
            try store.deleteSummary(recordingId: recordingId)
            summary = nil
            exportedContentDidChange()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Programme l'écriture des notes après une pause de frappe.
    ///
    /// Écrire à chaque caractère publierait une notification d'observation par frappe, donc
    /// une réconciliation du volet de détail : c'est le poste le plus cher de cette vue.
    func scheduleNotesSave() {
        notesFlushTask?.cancel()
        let text = notesDraft
        notesFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.writeNotes(text)
        }
    }

    /// Écrit le brouillon sans attendre, s'il diffère de ce qui est en base.
    func flushNotes() {
        notesFlushTask?.cancel()
        notesFlushTask = nil
        guard notesDraft != storedNotes else { return }
        writeNotes(notesDraft)
    }

    /// Une note qui ne s'écrit pas disparaissait sans un mot : l'échec est montré, et le
    /// brouillon reste différent de ce qui est en base, donc réessayé à la prochaine écriture.
    private func writeNotes(_ text: String) {
        do {
            try store.updateNotes(recordingId: recordingId, notes: text)
            storedNotes = text
            exportedContentDidChange()
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Note de l'export automatique

    /// Programme la réécriture de la note, regroupée avec les modifications qui suivent.
    private func exportedContentDidChange() {
        guard onExportedContentChange != nil else { return }
        exportRefreshPending = true
        exportRefreshTask?.cancel()
        exportRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.flushExportRefresh()
        }
    }

    /// Réécrit la note tout de suite si une modification l'attend : le document quitte
    /// l'écran, et le délai de regroupement n'aurait plus personne pour la déclencher.
    func flushExportRefresh() {
        if takePendingExportRefresh() { onExportedContentChange?(recordingId) }
    }

    /// Retire la réécriture en attente et dit s'il y en avait une, pour l'appelant qui la fait
    /// lui-même : à la fin de l'application, la réécriture passe sur le fil principal, la
    /// tâche détachée de `onExportedContentChange` n'ayant pas le temps de s'exécuter.
    func takePendingExportRefresh() -> Bool {
        exportRefreshTask?.cancel()
        exportRefreshTask = nil
        guard exportRefreshPending else { return false }
        exportRefreshPending = false
        return true
    }

    // MARK: - Corrections de diarisation

    /// Ce que touche une correction, qui décide de son sort pendant un traitement.
    private enum EditScope {
        /// Texte, locuteurs, relecture : la fin du traitement les remplace. Refusée pendant
        /// le verrou, annulation et rétablissement compris.
        case transcript
        /// Saisie validée au moment où le verrou se pose : elle est écrite malgré lui, pour
        /// partir dans la copie mise de côté, mais son annulation suit la règle du texte.
        case pendingEdit
        /// Repères et chapitres : le retraitement ne les remplace pas, ils restent permis.
        case annotations
    }

    /// Exécute une correction et l'inscrit dans l'historique de la fenêtre.
    private func perform(
        _ name: String, undoManager: UndoManager?, scope: EditScope = .transcript,
        action: () throws -> SpeakerOperations.UndoToken
    ) {
        guard !(scope == .transcript && isLocked) else {
            lastError = Self.lockedMessage
            return
        }
        guard !isWorkspaceMoving() else {
            lastError = AppModel.workspaceMoveInProgressMessage
            return
        }
        do {
            let token = try action()
            register(
                token, name: name, undoManager: undoManager,
                checksLock: scope != .annotations)
            // Repères et chapitres ne figurent pas dans la note exportée.
            if scope != .annotations, !token.isEmpty { exportedContentDidChange() }
        } catch {
            lastError = error.localizedDescription
        }
    }

    private static var lockedMessage: String {
        String(
            localized:
                "This recording is being processed. Corrections are possible again once processing is over.")
    }

    /// Inscrit un jeton dans l'historique. Un jeton vide (rien n'a changé) n'y entre pas : il
    /// ferait un ⌘Z qui ne fait rien.
    ///
    /// - Parameter checksLock: l'annulation et le rétablissement sont refusés, comme la
    ///   correction elle-même, pendant un traitement du même fichier.
    private func register(
        _ token: SpeakerOperations.UndoToken, name: String, undoManager: UndoManager?,
        checksLock: Bool = true
    ) {
        guard !token.isEmpty, let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.revert(token, name: name, undoManager: undoManager, checksLock: checksLock)
            }
        }
        undoManager.setActionName(name)
    }

    /// Défait une opération et inscrit le jeton rendu, qui la refait.
    ///
    /// Inscrit pendant une annulation, il va dans la pile de rétablissement : ⇧⌘Z remet
    /// exactement ce qui avait été fait, sans recalcul. L'ancien code défaisait sans rien
    /// réinscrire, malgré un commentaire qui annonçait l'inverse.
    ///
    /// Pendant un traitement, ⌘Z et ⇧⌘Z modifiaient une transcription annoncée en lecture
    /// seule, que la fin du travail remplaçait ensuite : la modification apparaissait puis
    /// disparaissait. Ils sont refusés comme les corrections, sans perdre l'entrée.
    private func revert(
        _ token: SpeakerOperations.UndoToken, name: String, undoManager: UndoManager?,
        checksLock: Bool
    ) {
        guard !(checksLock && isLocked) else {
            lastError = Self.lockedMessage
            keepInHistory(token, name: name, undoManager: undoManager, checksLock: checksLock)
            return
        }
        // Repères et chapitres compris : tout s'écrirait dans l'ancienne base.
        guard !isWorkspaceMoving() else {
            lastError = AppModel.workspaceMoveInProgressMessage
            keepInHistory(token, name: name, undoManager: undoManager, checksLock: checksLock)
            return
        }
        do {
            let inverse = try operations.revert(token)
            register(inverse, name: name, undoManager: undoManager, checksLock: checksLock)
            // ⌘Z sur une correction du texte ou des locuteurs change la note autant qu'elle.
            if checksLock { exportedContentDidChange() }
        } catch {
            lastError = error.localizedDescription
        }
        reloadAnnotations()
    }

    /// Remet à sa place une entrée qu'un ⌘Z ou un ⇧⌘Z refusé a retirée de l'historique.
    ///
    /// L'historique a déjà retiré l'entrée quand ce code s'exécute, et l'y réinscrire tout de
    /// suite la placerait dans la pile opposée : après un ⌘Z refusé, le suivant sauterait cette
    /// correction pour défaire la précédente, et ⇧⌘Z la déferait sous le nom « Rétablir ». Un
    /// rebond la remet en place sans toucher au document : inscrit maintenant, il part dans la
    /// pile opposée ; rejoué au tour suivant de la boucle, il réinscrit l'entrée, qui retombe
    /// dans sa pile d'origine. Si le rejeu n'a pas lieu, le rebond reste dans l'historique et
    /// fait la même chose quand on le déclenche.
    private func keepInHistory(
        _ token: SpeakerOperations.UndoToken, name: String, undoManager: UndoManager?,
        checksLock: Bool
    ) {
        guard let undoManager else { return }
        let wasUndoing = undoManager.isUndoing
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.register(token, name: name, undoManager: undoManager, checksLock: checksLock)
            }
        }
        undoManager.setActionName(name)
        Task { @MainActor in
            guard undoManager.groupingLevel == 0 else { return }
            if wasUndoing {
                if undoManager.canRedo { undoManager.redo() }
            } else if undoManager.canUndo {
                undoManager.undo()
            }
        }
    }

    /// DIA-05
    func rename(speakerId: Int64, to name: String, undoManager: UndoManager?) {
        perform(String(localized: "Rename Speaker"), undoManager: undoManager) {
            try operations.rename(speakerId: speakerId, to: name)
        }
    }

    /// Applique d'un coup les noms déduits du contenu, en une seule écriture donc un seul ⌘Z.
    func applySpeakerNames(_ names: [Int64: String], undoManager: UndoManager?) {
        guard !names.isEmpty else { return }
        perform(String(localized: "Name Speakers"), undoManager: undoManager) {
            try operations.renameSpeakers(names)
        }
    }

    /// DIA-06
    ///
    /// - Parameter name: nom à garder quand les locuteurs fusionnés portent des identités
    ///   différentes ; nil laisse le cœur choisir.
    func merge(
        speakerIds: [Int64], into survivor: Int64, name: String? = nil, undoManager: UndoManager?
    ) {
        perform(String(localized: "Merge Speakers"), undoManager: undoManager) {
            try operations.merge(speakerIds: speakerIds, into: survivor, name: name)
        }
    }

    /// DIA-07
    func splitSpeaker(speakerId: Int64, segmentIds: [Int64], undoManager: UndoManager?) {
        perform(String(localized: "Split Speaker"), undoManager: undoManager) {
            try operations.split(speakerId: speakerId, movingSegments: segmentIds)
        }
    }

    /// DIA-08
    func reassign(segmentIds: [Int64], to speakerId: Int64?, undoManager: UndoManager?) {
        perform(String(localized: "Reassign Segments"), undoManager: undoManager) {
            try operations.reassign(segmentIds: segmentIds, to: speakerId)
        }
    }

    /// DIA-09
    func splitSegment(segmentId: Int64, at time: Double, undoManager: UndoManager?) {
        perform(String(localized: "Split Segment"), undoManager: undoManager) {
            try operations.splitSegment(segmentId: segmentId, at: time)
        }
    }

    func mergeSegments(segmentIds: [Int64], undoManager: UndoManager?) {
        perform(String(localized: "Merge Segments"), undoManager: undoManager) {
            try operations.mergeSegments(segmentIds: segmentIds)
        }
    }

    /// EDI-01
    func updateText(segmentId: Int64, text: String, undoManager: UndoManager?) {
        perform(String(localized: "Edit Text"), undoManager: undoManager) {
            try operations.updateText(segmentId: segmentId, text: text)
        }
    }

    /// EDI-10 · Sort des passages de la file de relecture, ou les y remet.
    func markReviewed(segmentIds: [Int64], reviewed: Bool, undoManager: UndoManager?) {
        perform(
            reviewed ? String(localized: "Mark as Reviewed") : String(localized: "Back to Review"),
            undoManager: undoManager
        ) {
            try operations.markReviewed(segmentIds: segmentIds, reviewed: reviewed)
        }
    }

    /// EDI-07 · Remplace partout, en une écriture et un seul ⌘Z, horodatages des mots compris.
    /// Rend le nombre d'occurrences remplacées.
    func replaceAll(
        _ pattern: String, with replacement: String, options: DocumentSearch.Options,
        undoManager: UndoManager?
    ) throws -> Int {
        guard let value = document else { return 0 }
        guard !isLocked else {
            throw TranscriberError.invalidOperation(
                String(
                    localized:
                        "This recording is being processed. Corrections are possible again once processing is over."))
        }
        guard !isWorkspaceMoving() else {
            throw TranscriberError.invalidOperation(AppModel.workspaceMoveInProgressMessage)
        }
        let result = try search.replaceAll(pattern, with: replacement, in: value, options: options)
        register(result.token, name: String(localized: "Replace All"), undoManager: undoManager)
        if result.count > 0 { exportedContentDidChange() }
        return result.count
    }

    // MARK: - Bibliothèque de voix

    func people() -> [VoiceLibrary.PersonSummary] {
        (try? library.allPeople()) ?? []
    }

    /// Personnes connues classées par ressemblance avec la voix d'un locuteur.
    ///
    /// Un rapprochement resté sous le seuil n'apparaissait nulle part : la liste
    /// alphabétique des personnes ne disait rien de la voix, et l'utilisateur devait
    /// reconnaître lui-même quelqu'un que la machine avait déjà presque identifié.
    func voiceSuggestions(for speakerId: Int64) -> [VoiceLibrary.Candidate] {
        guard let speaker = speakers.first(where: { $0.id == speakerId }),
            let vector = speaker.embeddingVector
        else { return [] }
        return (try? library.candidates(for: vector)) ?? []
    }

    /// VOX-04 · L'utilisateur déclare qu'un locuteur est une personne connue. Annulable.
    func enroll(speakerId: Int64, personName: String, undoManager: UndoManager?) {
        perform(String(localized: "Identify Speaker"), undoManager: undoManager) {
            try operations.linkToPerson(speakerId: speakerId, personName: personName).undo
        }
    }

    /// Détache un locuteur de sa fiche, et retire de la fiche la voix qu'il y avait déposée.
    func detach(speakerId: Int64, undoManager: UndoManager?) {
        perform(String(localized: "Detach from Profile"), undoManager: undoManager) {
            try operations.detachFromPerson(speakerId: speakerId)
        }
    }

    // MARK: - Exports

    /// Écrit l'export, ou lève l'erreur : la feuille reste alors ouverte et la montre.
    func export(format: ExportFormat, options: ExportOptions, to url: URL) throws {
        guard let document else { return }
        try TranscriptExporter.write(document, format: format, options: options, to: url)
    }

    func copyToPasteboard(format: ExportFormat, options: ExportOptions) throws {
        guard let document else { return }
        let data = try TranscriptExporter.render(document, format: format, options: options)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(decoding: data, as: UTF8.self), forType: .string)
    }

    func exportTemplate(_ template: TemplateExporter.Template, to url: URL) throws {
        guard let document else { return }
        let text = TemplateExporter.render(template, document: document)
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    func copyTemplateToPasteboard(_ template: TemplateExporter.Template) {
        guard let document else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(
            TemplateExporter.render(template, document: document), forType: .string)
    }

    func suggestedFileName(extension ext: String) -> String {
        let base =
            document.map { TranscriptExporter.sanitize($0.recording.title) }
            ?? String(localized: "transcript")
        return "\(base).\(ext)"
    }

    func suggestedFileName(for format: ExportFormat) -> String {
        guard let document else { return "\(String(localized: "transcript")).\(format.fileExtension)" }
        return TranscriptExporter.suggestedFileName(for: document, format: format)
    }
}

/// Échec d'une réponse, rattaché au fil de sa question.
struct ChatFailure: Equatable {
    let conversationId: Int64
    let message: String
}
