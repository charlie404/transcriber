import Foundation
import Observation
import SwiftUI
import TranscriberCore

/// État de l'éditeur pour un enregistrement : document observé, sélection, corrections.
@MainActor
@Observable
final class DocumentModel {

    let recordingId: Int64
    private let store: LibraryStore
    private let operations: SpeakerOperations
    private let library: VoiceLibrary
    /// Rechercher-remplacer sur le document courant (EDI-07).
    let search: DocumentSearch

    private(set) var document: TranscriptDocument?
    private(set) var statistics: [SpeakerStatistics] = []
    private(set) var waveform: [Float] = []
    private(set) var annotations: [Annotation] = []
    var selectedSegmentIds: Set<Int64> = []
    var lastError: String?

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

    private var observationTask: Task<Void, Never>?
    private var notesFlushTask: Task<Void, Never>?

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
        // Le brouillon en attente part maintenant : la vue disparaît, et l'anti-rebond
        // n'aurait plus personne pour le déclencher.
        flushNotes()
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

    // MARK: - Reperes et chapitres (EDI-08, EDI-09)

    @discardableResult
    func addAnnotation(kind: AnnotationKind, at time: Double, text: String = "") -> Annotation? {
        do {
            let created = try store.addAnnotation(
                Annotation(recordingId: recordingId, kind: kind, start: time, text: text))
            reloadAnnotations()
            return created
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    func updateAnnotation(_ annotation: Annotation, text: String) {
        var value = annotation
        value.text = text
        try? store.updateAnnotation(value)
        reloadAnnotations()
    }

    func deleteAnnotation(_ annotation: Annotation) {
        guard let id = annotation.id else { return }
        try? store.deleteAnnotation(id: id)
        reloadAnnotations()
    }

    func generateChapters() {
        do {
            _ = try store.generateChapters(recordingId: recordingId)
            reloadAnnotations()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func clearChapters() {
        for chapter in chapters { deleteAnnotation(chapter) }
    }

    private func reloadAnnotations() {
        annotations = (try? store.annotations(recordingId: recordingId)) ?? []
    }

    // MARK: - Résumé et notes

    /// Enregistre le résumé rendu par le modèle.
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

    /// Écrit la question, puis la réponse, dans le fil courant.
    ///
    /// Les deux tours sont enregistrés séparément : la question doit survivre à un échec du
    /// modèle, sans quoi l'utilisateur perdrait ce qu'il vient d'écrire au moment précis où
    /// il faudrait le réessayer.
    func appendQuestion(_ text: String) -> [ChatMessage] {
        do {
            let conversationId: Int64
            if let existing = openConversationId {
                conversationId = existing
            } else {
                guard let created = try store.createConversation(recordingId: recordingId).id
                else { return chatMessages }
                conversationId = created
                openConversationId = created
            }
            let previous = chatMessages
            let message = try store.appendMessage(
                conversationId: conversationId, role: .user, text: text)
            chatMessages.append(message)
            reloadConversations()
            return previous
        } catch {
            lastError = error.localizedDescription
            return chatMessages
        }
    }

    func appendAnswer(_ text: String) {
        guard let conversationId = openConversationId else { return }
        do {
            let message = try store.appendMessage(
                conversationId: conversationId, role: .assistant, text: text)
            chatMessages.append(message)
            reloadConversations()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func deleteConversation(_ id: Int64) {
        try? store.deleteConversation(id: id)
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
        try? store.renameConversation(id: id, title: title)
        reloadConversations()
    }

    private func reloadConversations() {
        conversations = (try? store.conversations(recordingId: recordingId)) ?? []
    }

    func storeSummary(_ text: String) {
        summary = try? store.saveSummary(recordingId: recordingId, text: text)
    }

    /// Enregistre le résumé retouché par l'utilisateur, marqué comme tel pour qu'une
    /// régénération demande confirmation avant de l'effacer.
    func storeEditedSummary(_ text: String) {
        summary = try? store.saveSummary(recordingId: recordingId, text: text, isEdited: true)
    }

    func clearSummary() {
        try? store.deleteSummary(recordingId: recordingId)
        summary = nil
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
            try? self.store.updateNotes(recordingId: self.recordingId, notes: text)
            self.storedNotes = text
        }
    }

    /// Écrit le brouillon sans attendre, s'il diffère de ce qui est en base.
    func flushNotes() {
        notesFlushTask?.cancel()
        notesFlushTask = nil
        guard notesDraft != storedNotes else { return }
        try? store.updateNotes(recordingId: recordingId, notes: notesDraft)
        storedNotes = notesDraft
    }

    // MARK: - Corrections de diarisation

    private func perform(
        _ name: String, undoManager: UndoManager?,
        action: () throws -> SpeakerOperations.UndoToken
    ) {
        do {
            let token = try action()
            undoManager?.setActionName(name)
            undoManager?.registerUndo(withTarget: self) { target in
                MainActor.assumeIsolated {
                    target.revert(token, name: name, undoManager: undoManager)
                }
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func revert(
        _ token: SpeakerOperations.UndoToken, name: String, undoManager: UndoManager?
    ) {
        do {
            try operations.revert(token)
            // On ne peut pas rejouer l'opération sans refaire le calcul : on réinscrit
            // simplement l'inverse pour permettre un aller-retour cohérent.
            undoManager?.setActionName(name)
        } catch {
            lastError = error.localizedDescription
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
    func merge(speakerIds: [Int64], into survivor: Int64, undoManager: UndoManager?) {
        perform(String(localized: "Merge Speakers"), undoManager: undoManager) {
            try operations.merge(speakerIds: speakerIds, into: survivor)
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

    /// VOX-04 · L'utilisateur déclare qu'un locuteur est une personne connue.
    func enroll(speakerId: Int64, personName: String) {
        do {
            _ = try library.enroll(speakerId: speakerId, personName: personName)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func detach(speakerId: Int64) {
        do {
            try library.detach(speakerId: speakerId)
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Exports

    func export(format: ExportFormat, options: ExportOptions, to url: URL) {
        guard let document else { return }
        do {
            try TranscriptExporter.write(document, format: format, options: options, to: url)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func copyToPasteboard(format: ExportFormat, options: ExportOptions) {
        guard let document, let data = try? TranscriptExporter.render(document, format: format, options: options)
        else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(decoding: data, as: UTF8.self), forType: .string)
    }

    func exportTemplate(_ template: TemplateExporter.Template, to url: URL) {
        guard let document else { return }
        do {
            let text = TemplateExporter.render(template, document: document)
            try Data(text.utf8).write(to: url, options: .atomic)
        } catch {
            lastError = error.localizedDescription
        }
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
