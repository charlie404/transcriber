import SwiftUI
import TranscriberCore

/// Panneau latéral du détail : locuteurs, annotations, relecture et analyse locale.
struct InspectorView: View {

    enum Tab: String, CaseIterable, Identifiable {
        case speakers, annotations, notes, review, intelligence, chat
        var id: String { rawValue }

        var label: String {
            switch self {
            case .speakers: return String(localized: "Speakers")
            case .annotations: return String(localized: "Markers")
            case .notes: return String(localized: "Notes")
            case .review: return String(localized: "Review")
            case .intelligence: return String(localized: "Analysis")
            case .chat: return String(localized: "Chat")
            }
        }

        var symbol: String {
            switch self {
            case .speakers: return "person.2"
            case .annotations: return "bookmark"
            case .notes: return "note.text"
            case .review: return "checkmark.circle"
            case .intelligence: return "sparkles"
            case .chat: return "bubble.left.and.bubble.right"
            }
        }
    }

    @Bindable var document: DocumentModel
    @Bindable var playback: PlaybackController
    @State private var tab: Tab = .speakers

    var body: some View {
        VStack(spacing: 0) {
            // Icônes seules : à six panneaux, les libellés ne tiennent plus dans la largeur
            // de l'inspecteur, et le dernier onglet se retrouve tronqué. Le débordement dépend
            // de la langue, donc il ne se voit pas là où on développe : « Discussion » déborde
            // en français, « Besprechungsnotizen » bien avant en allemand. Le nom reste
            // accessible par l'infobulle et par l'accessibilité.
            Picker("Panel", selection: $tab) {
                ForEach(Tab.allCases) { tab in
                    Label(tab.label, systemImage: tab.symbol)
                        .labelStyle(.iconOnly)
                        .help(tab.label)
                        .accessibilityLabel(tab.label)
                        .tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)

            Divider()

            switch tab {
            case .speakers:
                SpeakerPanelView(document: document, playback: playback)
            case .annotations:
                AnnotationsPanel(document: document, playback: playback)
            case .notes:
                NotesPanel(document: document)
            case .review:
                ReviewPanel(document: document, playback: playback)
            case .intelligence:
                IntelligencePanel(document: document, playback: playback)
            case .chat:
                ChatPanel(document: document, playback: playback)
            }
        }
    }
}

/// EDI-08 et EDI-09 · Marque-pages, commentaires et chapitres ancrés à un instant.
struct AnnotationsPanel: View {

    @Bindable var document: DocumentModel
    @Bindable var playback: PlaybackController
    @State private var editing: Annotation?
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            List {
                if !document.chapters.isEmpty {
                    Section("Chapters") {
                        ForEach(document.chapters) { chapter in
                            row(chapter)
                        }
                    }
                }
                Section("Markers") {
                    if document.marks.isEmpty {
                        Text("No markers yet. Add one at the playhead.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(document.marks) { mark in
                        row(mark)
                    }
                }
            }
            .listStyle(.inset)

            Divider()
            HStack(spacing: 8) {
                Button {
                    document.addAnnotation(kind: .bookmark, at: playback.currentTime)
                } label: {
                    Label("Bookmark", systemImage: "bookmark")
                }
                Button {
                    let created = document.addAnnotation(kind: .comment, at: playback.currentTime)
                    editing = created
                    draft = ""
                } label: {
                    Label("Comment", systemImage: "text.bubble")
                }
                Spacer()
                Menu {
                    Button("Generate Chapters") { document.generateChapters() }
                    Button("Clear Chapters") { document.clearChapters() }
                } label: {
                    Image(systemName: "list.bullet.indent")
                }
                .menuStyle(.borderlessButton)
                .frame(width: 28)
                .help("Split into chapters")
            }
            .padding(10)
        }
        .sheet(item: $editing) { annotation in
            VStack(alignment: .leading, spacing: 12) {
                Text("Comment at \(TranscriptExporter.timecode(annotation.start, includeMilliseconds: false))")
                    .font(.headline)
                TextEditor(text: $draft)
                    .frame(height: 100)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                HStack {
                    Button("Delete", role: .destructive) {
                        document.deleteAnnotation(annotation)
                        editing = nil
                    }
                    Spacer()
                    Button("Save") {
                        document.updateAnnotation(annotation, text: draft)
                        editing = nil
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 380)
        }
    }

    private func label(for annotation: Annotation) -> String {
        if !annotation.text.isEmpty { return annotation.text }
        guard annotation.kind == .chapter,
            let rank = document.chapters.firstIndex(where: { $0.id == annotation.id })
        else { return annotation.kind.label }
        return Annotation.defaultChapterTitle(rank: rank)
    }

    private func row(_ annotation: Annotation) -> some View {
        Button {
            playback.seek(to: annotation.start)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: annotation.kind.symbolName)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    // Le titre par defaut n'est plus fige en base : il est calcule ici,
                    // pour qu'il suive la langue de l'interface d'un lancement a l'autre.
                    Text(label(for: annotation))
                        .lineLimit(2)
                    Text(TranscriptExporter.timecode(annotation.start, includeMilliseconds: false))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Edit") {
                draft = annotation.text
                editing = annotation
            }
            Button("Delete", role: .destructive) { document.deleteAnnotation(annotation) }
        }
    }
}

/// EDI-10 · Parcours des passages à revoir en priorité.
struct ReviewPanel: View {

    @Bindable var document: DocumentModel
    @Bindable var playback: PlaybackController
    @State private var index = 0

    private var items: [ReviewQueue.Item] {
        guard let value = document.document else { return [] }
        return ReviewQueue(document: value).items
    }

    var body: some View {
        VStack(spacing: 0) {
            if items.isEmpty {
                ContentUnavailableView(
                    "Nothing to Review", systemImage: "checkmark.seal",
                    description: Text("No uncertain passages were flagged."))
            } else {
                List(Array(items.enumerated()), id: \.element.id) { offset, item in
                    Button {
                        index = offset
                        playback.seek(to: item.start)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Label(item.reason.label, systemImage: symbol(for: item.reason))
                                    .font(.caption)
                                    .foregroundStyle(color(for: item.reason))
                                Spacer()
                                Text(TranscriptExporter.timecode(item.start, includeMilliseconds: false))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Text(item.text).lineLimit(2).font(.callout)
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(
                        offset == index ? Color.accentColor.opacity(0.12) : Color.clear)
                }
                .listStyle(.inset)

                Divider()
                HStack {
                    Text("\(index + 1) of \(items.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        step(-1)
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .disabled(index == 0)
                    Button {
                        step(1)
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .disabled(index >= items.count - 1)
                }
                .padding(10)
            }
        }
    }

    private func step(_ delta: Int) {
        let items = self.items
        guard !items.isEmpty else { return }
        index = min(max(0, index + delta), items.count - 1)
        playback.seek(to: items[index].start)
    }

    private func symbol(for reason: ReviewQueue.Item.Reason) -> String {
        switch reason {
        case .lowConfidence: return "questionmark.circle"
        case .uncertainSpeaker: return "person.crop.circle.badge.questionmark"
        case .overlap: return "waveform.badge.exclamationmark"
        case .inaudible: return "ear.trianglebadge.exclamationmark"
        }
    }

    private func color(for reason: ReviewQueue.Item.Reason) -> Color {
        switch reason {
        case .lowConfidence: return .orange
        case .uncertainSpeaker: return .purple
        case .overlap: return .red
        case .inaudible: return .secondary
        }
    }
}

/// Section 4.10 · Résumé, compte rendu et questions, avec le modèle du système.
struct IntelligencePanel: View {

    @Bindable var document: DocumentModel
    @Bindable var playback: PlaybackController
    @Environment(AppModel.self) private var model

    @State private var summary = ""
    @State private var isEditingSummary = false
    @State private var confirmRegenerate = false
    @State private var digest = LocalIntelligence.MeetingDigest()
    @State private var isWorking = false
    @State private var message: String?


    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let reason = model.analysisEngine.unavailabilityReason {
                    Label(reason, systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Button(summary.isEmpty ? "Summarize" : "Regenerate") {
                        // Un résumé retravaillé à la main ne s'écrase pas sur un clic.
                        if document.summary?.isEdited == true {
                            confirmRegenerate = true
                        } else {
                            summarize()
                        }
                    }
                    Button("Meeting Notes") { run { digest = try await model.digest(document) } }
                    if isWorking { ProgressView().controlSize(.small) }
                }
                .disabled(isWorking || !canRun)

                if let message {
                    Text(message).font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !summary.isEmpty {
                    GroupBox("Summary") {
                        VStack(alignment: .leading, spacing: 8) {
                            if isEditingSummary {
                                TextEditor(text: $summary)
                                    .font(.body)
                                    .frame(minHeight: 140)
                                    .scrollContentBackground(.hidden)
                            } else {
                                Text(playableText(summary))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            HStack {
                                Text("\(wordCount) words")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                Spacer()
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(summary, forType: .string)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                }
                                .buttonStyle(.borderless)
                                .help("Copy the summary")
                                Button(isEditingSummary ? "Done" : "Edit") {
                                    if isEditingSummary { document.storeEditedSummary(summary) }
                                    isEditingSummary.toggle()
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        .padding(4)
                    }
                }

                if !digest.isEmpty {
                    section(String(localized: "Decisions"), digest.decisions)
                    section(String(localized: "Action Items"), digest.actions)
                    section(String(localized: "Open Questions"), digest.questions)
                }

            }
            .padding(12)
        }
        // Le lien d'un instant cité ne doit pas partir vers macOS, qui ne connaît pas ce
        // schéma : il pilote le lecteur et s'arrête là.
        .environment(
            \.openURL,
            OpenURLAction { url in
                guard let seconds = CitedMoments.time(fromLink: url) else { return .systemAction }
                playback.seek(to: seconds)
                playback.play()
                return .handled
            }
        )
        // Le résumé persisté se recharge avec le fichier : il ne dépend plus de la vie de
        // cette vue.
        .task(id: document.recordingId) {
            summary = document.summary?.text ?? ""
            isEditingSummary = false
        }
        .confirmationDialog(
            "Replace the summary you edited?", isPresented: $confirmRegenerate,
            titleVisibility: .visible
        ) {
            Button("Replace", role: .destructive) { summarize() }
            Button("Keep Mine", role: .cancel) {}
        } message: {
            Text("The text you wrote will be lost.")
        }
    }

    private var canRun: Bool { model.analysisEngine.canRun }

    /// Compte de mots par segmentation linguistique : le japonais et le chinois n'ont pas
    /// d'espaces, un découpage sur les blancs y rendrait toujours un.
    private var wordCount: Int {
        var count = 0
        summary.enumerateSubstrings(in: summary.startIndex..., options: .byWords) { _, _, _, _ in
            count += 1
        }
        return count
    }

    /// Transforme en liens les instants que le modèle a cités, quand ils existent vraiment
    /// dans le fichier.
    ///
    /// Un seul `Text` porte tout : un bouton par puce ferait remonter autant de sous-arbres
    /// AppKit, ce qui est le poste le plus cher de ce volet.
    private func playableText(_ raw: String) -> AttributedString {
        guard let value = document.document else { return AttributedString(raw) }
        // Le découpage vit dans le cœur, où il est testé : perdre un morceau de la réponse
        // ressemblerait à un modèle avare, et rien à l'écran ne distinguerait les deux.
        return CitedMoments.attributed(raw, document: value)
    }

    private func summarize() {
        run {
            let text = try await model.summarize(document)
            summary = text
            document.storeSummary(text)
            isEditingSummary = false
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            GroupBox(title) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(items, id: \.self) { item in
                        Label {
                            Text(playableText(item))
                        } icon: {
                            Image(systemName: "circle.fill")
                        }
                        .labelStyle(BulletLabelStyle())
                        .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
        }
    }

    private func run(_ operation: @escaping () async throws -> Void) {
        isWorking = true
        message = nil
        Task {
            do {
                try await operation()
            } catch {
                message = error.localizedDescription
            }
            isWorking = false
        }
    }
}

struct BulletLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().frame(width: 4, height: 4).foregroundStyle(.secondary)
            configuration.title
        }
    }
}

/// Notes libres attachées à un enregistrement.
///
/// Elles servent au contexte que la transcription ne porte pas : qui a organisé la réunion,
/// ce qu'il reste à vérifier, le numéro d'un dossier. Elles sont cherchables depuis la
/// recherche de la bibliothèque et suivent le fichier dans les exports.
/// LLM-07 · Conversation tenue sur une transcription, gardée d'une session à l'autre.
///
/// Une question isolée obligeait à tout redire à chaque tour, et sa réponse disparaissait au
/// changement de sélection. Le fil, lui, est écrit en base : il porte les tours précédents dans
/// l'invite, ce qui permet à « et lui, il en dit quoi ? » d'avoir un sens, et il se retrouve
/// des semaines plus tard.
struct ChatPanel: View {

    @Bindable var document: DocumentModel
    @Bindable var playback: PlaybackController
    @Environment(AppModel.self) private var model

    @State private var draft = ""
    @State private var isWorking = false
    @State private var message: String?
    @State private var renaming: Conversation?
    @State private var newTitle = ""

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            transcript
            Divider()
            composer
        }
        .environment(
            \.openURL,
            OpenURLAction { url in
                guard let seconds = CitedMoments.time(fromLink: url) else { return .systemAction }
                playback.seek(to: seconds)
                playback.play()
                return .handled
            }
        )
        .alert("Rename the Conversation", isPresented: .constant(renaming != nil)) {
            TextField("Title", text: $newTitle)
            Button("Rename") {
                if let conversation = renaming, let id = conversation.id {
                    document.renameConversation(id, to: newTitle)
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    /// Choix du fil, création, renommage, suppression.
    private var header: some View {
        HStack(spacing: 8) {
            Menu {
                Button("New Conversation") { document.startNewConversation() }
                if !document.conversations.isEmpty {
                    Divider()
                    ForEach(document.conversations) { conversation in
                        Button {
                            if let id = conversation.id { document.openConversation(id) }
                        } label: {
                            Label(
                                conversation.title.isEmpty
                                    ? String(localized: "Untitled") : conversation.title,
                                systemImage: conversation.id == document.openConversationId
                                    ? "checkmark" : "bubble.left")
                        }
                    }
                }
            } label: {
                Label(openTitle, systemImage: "bubble.left.and.bubble.right")
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)

            Spacer()

            Button {
                document.startNewConversation()
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .buttonStyle(.borderless)
            .help("New conversation")

            if let open = document.conversations.first(where: { $0.id == document.openConversationId }) {
                Button {
                    newTitle = open.title
                    renaming = open
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .help("Rename this conversation")

                Button {
                    if let id = open.id { document.deleteConversation(id) }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete this conversation")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var openTitle: String {
        guard let open = document.conversations.first(where: { $0.id == document.openConversationId })
        else { return String(localized: "New Conversation") }
        return open.title.isEmpty ? String(localized: "Untitled") : open.title
    }

    /// Les tours, du plus ancien au plus récent.
    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if document.chatMessages.isEmpty {
                        emptyState
                    }
                    ForEach(document.chatMessages) { message in
                        ChatBubble(message: message, document: document)
                            .id(message.id)
                    }
                    if isWorking {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Thinking…").font(.caption).foregroundStyle(.secondary)
                        }
                        .id(Self.thinkingAnchor)
                    }
                    if let message {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Le dernier tour reste visible : dans un échange, ce qui vient d'être dit est ce
            // qu'on lit, et remonter à la main après chaque réponse serait le geste de trop.
            .onChange(of: document.chatMessages.count) { _, _ in
                guard let last = document.chatMessages.last?.id else { return }
                withAnimation { proxy.scrollTo(last, anchor: .bottom) }
            }
            .onChange(of: isWorking) { _, working in
                guard working else { return }
                withAnimation { proxy.scrollTo(Self.thinkingAnchor, anchor: .bottom) }
            }
        }
    }

    private static let thinkingAnchor = Int64(-1)

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Ask anything about this recording.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("The answer follows the language of your question, and cites moments you can click.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 4)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask a question", text: $draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...5)
                .onSubmit(send)
                .disabled(isWorking || !model.analysisEngine.canRun)
            Button {
                send()
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
            }
            .buttonStyle(.borderless)
            .disabled(
                isWorking || !model.analysisEngine.canRun
                    || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(12)
    }

    private func send() {
        let asked = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty, !isWorking else { return }
        if let reason = model.analysisEngine.unavailabilityReason {
            message = reason
            return
        }
        // L'historique passé au modèle est celui d'avant cette question : la question elle-même
        // est déjà dans l'invite, l'y répéter ferait croire au modèle qu'on la lui a posée deux
        // fois.
        let history = document.appendQuestion(asked)
        draft = ""
        message = nil
        isWorking = true
        Task {
            do {
                let answer = try await model.answer(
                    question: asked, in: document, history: history)
                document.appendAnswer(answer)
            } catch {
                message = error.localizedDescription
            }
            isWorking = false
        }
    }
}

/// Un tour, aligné selon qui parle.
private struct ChatBubble: View {

    let message: ChatMessage
    let document: DocumentModel

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 4) {
                Text(playable)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                message.role == .user
                    ? AnyShapeStyle(Color.accentColor.opacity(0.18))
                    : AnyShapeStyle(.quaternary),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            if message.role == .assistant { Spacer(minLength: 40) }
        }
    }

    /// Les instants cités restent cliquables dans un fil comme ailleurs.
    private var playable: AttributedString {
        guard let value = document.document else { return AttributedString(message.text) }
        return CitedMoments.attributed(message.text, document: value)
    }
}

struct NotesPanel: View {

    @Bindable var document: DocumentModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Notes").font(.headline)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(document.notesDraft, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .disabled(document.notesDraft.isEmpty)
                .help("Copy the notes")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            TextEditor(text: $document.notesDraft)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .onChange(of: document.notesDraft) { _, _ in document.scheduleNotesSave() }

            Divider()
            Text("Saved automatically. Searchable from the library.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
        // Quitter l'onglet ne doit pas attendre l'anti-rebond : l'utilisateur croirait
        // avoir perdu sa saisie.
        .onDisappear { document.flushNotes() }
    }
}
