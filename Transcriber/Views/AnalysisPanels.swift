import AppKit
import SwiftUI
import TranscriberCore
import UniformTypeIdentifiers

/// Moteur qui répond et ce que devient le contenu, en tête des panneaux d'analyse.
///
/// Les panneaux ne nommaient pas le moteur : avec Claude Code, une clé OpenAI ou un Ollama
/// distant, chaque clic faisait sortir la transcription sans que rien à cet endroit ne le
/// dise. La phrase vient du cœur, calculée par le même choix que le routage.
struct AnalysisEngineLine: View {

    let privacy: AnalysisEngine.Privacy

    var body: some View {
        if !privacy.engineName.isEmpty {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Answers: \(privacy.engineName)")
                        .font(.callout.weight(.medium))
                    Text(privacy.statement)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: privacy.leavesTheMac ? "network" : "lock.shield")
            }
            .foregroundStyle(privacy.leavesTheMac ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .accessibilityElement(children: .combine)
        }
    }
}

/// Pourquoi aucune analyse ne peut être lancée, et comment y remédier.
///
/// Sur macOS 14 ou 15, ou sans Apple Intelligence, les onglets Analyse et Discussion
/// restaient inertes : un motif sans issue, et un champ de question grisé sans explication.
struct AnalysisUnavailableNotice: View {

    let reason: String
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(reason, systemImage: "info.circle")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Text(
                "Analysis uses the macOS language model, which needs macOS 26 and Apple Intelligence, or an external service you choose in Settings ▸ Analysis."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack { buttons }
                VStack(alignment: .leading) { buttons }
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var buttons: some View {
        if LocalIntelligence.availability == .notEnabled {
            Button("Open System Settings") {
                // Volet « Apple Intelligence et Siri » des Réglages Système.
                if let url = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        // Un bouton plutôt que `SettingsLink`, qui ne laisse rien faire avant d'ouvrir : les
        // réglages s'ouvraient sur le dernier onglet consulté, et l'utilisateur devait
        // chercher Analyse parmi huit.
        Button("Open Settings…") {
            SettingsPane.select(.analysis)
            openSettings()
        }
    }
}

/// Phrases que l'analyse dit d'elle-même : part lue, réponse coupée, langue mal prise en charge.
struct AnalysisNotices: View {

    let notices: [String]

    var body: some View {
        ForEach(notices, id: \.self) { notice in
            Label(notice, systemImage: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Section 4.10 · Résumé, compte rendu, titre et traduction, avec le moteur choisi.
struct IntelligencePanel: View {

    @Bindable var document: DocumentModel
    @Bindable var playback: PlaybackController
    @Environment(AppModel.self) private var model

    @State private var summary = ""
    @State private var isEditingSummary = false
    @State private var confirmRegenerate = false
    @State private var titleApplied = false
    @State private var tagsApplied = false
    /// Langues proposées par le menu Traduire, calculées hors du fil principal.
    @State private var translationChoices: [TranslationChoice] = []

    var body: some View {
        let route = model.analysisRoute
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                AnalysisEngineLine(privacy: route.privacy)

                if let reason = route.engine.unavailabilityReason {
                    AnalysisUnavailableNotice(reason: reason)
                } else if let value = document.document,
                    let notice = AnalysisRunner(route: route).languageNotice(for: value)
                {
                    // Avant de lancer : le modèle de macOS ne revendique pas la langue du
                    // fichier, le résultat est incertain.
                    Label(notice, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                actions(route: route)

                if let activity = document.analysisActivity {
                    activityRow(activity)
                }

                if let failure = document.analysisFailure {
                    Text(failure).font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }

                if let result = document.titleSuggestion {
                    titleBox(result)
                }

                if !summary.isEmpty {
                    summaryBox
                }

                // Affiché même vide : un compte rendu sans rien à relever le dit, au lieu de
                // laisser le panneau tel qu'avant le clic.
                if let notes = document.meetingNotes {
                    meetingNotesBox(notes)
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
            titleApplied = false
            tagsApplied = false
        }
        .onChange(of: document.summary?.text) { _, text in
            if !isEditingSummary { summary = text ?? "" }
        }
        .onChange(of: document.titleSuggestion) { _, _ in
            titleApplied = false
            tagsApplied = false
        }
        // Interroger le modèle de macOS sur 34 langues coûte une trentaine de millisecondes :
        // dans le corps du panneau, ce calcul se refaisait à chaque avancement d'une analyse.
        // Il ne dépend que du moteur et de la langue du fichier.
        .task(
            id: TranslationTargetsKey(
                engine: route.engine, language: document.document?.recording.language)
        ) {
            translationChoices = await Self.translationChoices(
                engine: route.engine, language: document.document?.recording.language)
        }
        .confirmationDialog(
            "Replace the summary you edited?", isPresented: $confirmRegenerate,
            titleVisibility: .visible
        ) {
            Button("Replace", role: .destructive) { document.summarize(with: model.analysisRunner) }
            Button("Keep Mine", role: .cancel) {}
        } message: {
            Text("The text you wrote will be lost.")
        }
        .sheet(item: $document.translation) { result in
            TranslationSheet(result: result)
        }
    }

    // MARK: Boutons

    private func actions(route: AnalysisEngine.Route) -> some View {
        let disabled = document.isAnalyzing || !route.engine.canRun || document.segments.isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(summary.isEmpty ? "Summarize" : "Regenerate") {
                    // Un résumé retravaillé à la main ne s'écrase pas sur un clic.
                    if document.summary?.isEdited == true {
                        confirmRegenerate = true
                    } else {
                        document.summarize(with: model.analysisRunner)
                    }
                }
                Button("Meeting Notes") { document.makeMeetingNotes(with: model.analysisRunner) }
            }
            HStack(spacing: 8) {
                Button("Suggest a Title") {
                    document.suggestTitleAndKeywords(with: model.analysisRunner)
                }
                .help("Suggest a title and keywords from the transcript")
                Menu("Translate") {
                    let targets = translationChoices
                    ForEach(targets.filter(\.isReliable), id: \.code) { target in
                        translationButton(target)
                    }
                    // Le modèle de macOS ne revendique pas ces langues : elles restent
                    // proposées, mais rangées à part, et l'avertissement suit la traduction.
                    let flagged = targets.filter { !$0.isReliable }
                    if !flagged.isEmpty {
                        Section("Not Supported by the macOS Model") {
                            ForEach(flagged, id: \.code) { target in
                                translationButton(target)
                            }
                        }
                    }
                }
                .fixedSize()
                .disabled(translationChoices.isEmpty)
                .help("Translate the whole transcript, to copy or save")
            }
        }
        .disabled(disabled)
    }

    /// Cible de traduction telle que le menu l'affiche.
    struct TranslationChoice: Sendable {
        let code: String
        let name: String
        let isReliable: Bool
    }

    private struct TranslationTargetsKey: Equatable {
        let engine: AnalysisEngine
        let language: String?
    }

    private func translationButton(_ target: TranslationChoice) -> some View {
        Button(target.name) {
            document.translate(to: target.code, with: model.analysisRunner)
        }
    }

    /// Langues proposées à la traduction, rangées par nom. Le cœur écarte celle du fichier et
    /// signale celles que le modèle de macOS ne revendique pas : l'avertissement ne portait
    /// que sur la langue du fichier, et traduire vers le polonais ne disait rien.
    private static func translationChoices(engine: AnalysisEngine, language: String?) async
        -> [TranslationChoice]
    {
        await Task.detached(priority: .userInitiated) {
            TranscriptTranslation.targets(
                sourceLanguage: language, engine: engine,
                supports: LocalIntelligence.supportsLanguage
            )
            .map { target in
                TranslationChoice(
                    code: target.code,
                    name: Locale.current.localizedString(forIdentifier: target.code)?
                        .capitalized(with: .current) ?? target.code,
                    isReliable: target.isReliable)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }.value
    }

    private func activityRow(_ activity: AnalysisActivity) -> some View {
        HStack(spacing: 8) {
            if let progress = activity.progress, progress.total > 1 {
                ProgressView(value: progress.fraction)
                    .progressViewStyle(.linear)
                    .frame(width: 80)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(activityLabel(activity))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("Stop") { document.stopAnalysis() }
                .controlSize(.small)
        }
    }

    private func activityLabel(_ activity: AnalysisActivity) -> String {
        switch activity.kind {
        case .summary: return String(localized: "Summarizing…")
        case .meetingNotes: return String(localized: "Writing the meeting notes…")
        case .title: return String(localized: "Looking for a title…")
        case .translation(let code):
            let language = Locale.current.localizedString(forIdentifier: code) ?? code
            return String(localized: "Translating into \(language)…")
        }
    }

    // MARK: Résultats

    private func titleBox(_ result: TitleSuggestionResult) -> some View {
        GroupBox("Suggested Title") {
            VStack(alignment: .leading, spacing: 8) {
                Text(result.suggestion.title)
                    .font(.headline)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if !result.suggestion.keywords.isEmpty {
                    Text(result.suggestion.keywords.joined(separator: ", "))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                AnalysisNotices(notices: result.notices)
                ViewThatFits(in: .horizontal) {
                    HStack { titleButtons(result) }
                    VStack(alignment: .leading) { titleButtons(result) }
                }
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    @ViewBuilder
    private func titleButtons(_ result: TitleSuggestionResult) -> some View {
        Button(titleApplied ? "Title Applied" : "Use This Title") {
            model.rename(recordingId: document.recordingId, title: result.suggestion.title)
            titleApplied = true
        }
        .disabled(titleApplied || result.suggestion.title.isEmpty)
        if !result.suggestion.keywords.isEmpty {
            Button(tagsApplied ? "Tags Added" : "Add Keywords as Tags") {
                for keyword in result.suggestion.keywords {
                    model.addTag(named: keyword, to: document.recordingId)
                }
                tagsApplied = true
            }
            .disabled(tagsApplied)
        }
        Button("Dismiss") { document.titleSuggestion = nil }
    }

    private var summaryBox: some View {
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
                AnalysisNotices(notices: document.summaryNotices)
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
                    .accessibilityLabel("Copy the summary")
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

    /// Compte rendu : synthèse, puis décisions, actions et questions.
    ///
    /// La synthèse que l'invite réclame n'était affichée nulle part, et un entretien sans
    /// décision ni action laissait le panneau vide, sans un mot.
    private func meetingNotesBox(_ notes: LocalIntelligence.MeetingDigest) -> some View {
        GroupBox("Meeting Notes") {
            VStack(alignment: .leading, spacing: 10) {
                if !notes.summary.isEmpty {
                    Text(playableText(notes.summary))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                if !notes.hasItems {
                    Text("No decision, action item or open question was found.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                section(String(localized: "Decisions"), notes.decisions)
                section(String(localized: "Action Items"), notes.actions)
                section(String(localized: "Open Questions"), notes.questions)
                AnalysisNotices(notices: document.meetingNotesNotices)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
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
        }
    }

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
}

struct BulletLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().frame(width: 4, height: 4).foregroundStyle(.secondary)
            configuration.title
        }
    }
}

/// Traduction de toute la transcription, à copier ou à enregistrer.
///
/// La transcription en base n'est pas touchée : la traduction vit dans une copie qui garde
/// horodatages et locuteurs.
struct TranslationSheet: View {

    let result: TranslationResult
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?

    private var language: String {
        Locale.current.localizedString(forIdentifier: result.translation.languageCode)
            ?? result.translation.languageCode
    }

    var body: some View {
        let translated = result.translatedDocument
        let missing = Set(result.translation.missingSegmentIds)
        VStack(alignment: .leading, spacing: 12) {
            Text("Translation into \(language)").font(.title3.bold())
            AnalysisNotices(notices: result.notices)
            if !missing.isEmpty {
                Text("Passages left in the original language: \(missing.count)")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            List(translated.segments) { segment in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(translated.speaker(id: segment.speakerId)?.resolvedName ?? String(localized: "Unknown Speaker"))
                            .font(.caption.weight(.semibold))
                        Text(TranscriptExporter.timecode(segment.start, includeMilliseconds: false))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if let id = segment.id, missing.contains(id) {
                            Text("Not translated")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    Text(segment.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
            .frame(minHeight: 260)

            if let failure {
                Text(failure).font(.caption).foregroundStyle(.red)
            }

            HStack {
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    copy(translated)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                Button("Save…") { save(translated) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 520)
    }

    private func copy(_ document: TranscriptDocument) {
        do {
            let data = try TranscriptExporter.render(document, format: .txt, options: .default)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(String(decoding: data, as: UTF8.self), forType: .string)
        } catch {
            failure = error.localizedDescription
        }
    }

    private func save(_ document: TranscriptDocument) {
        let panel = NSSavePanel()
        let base = TranscriptExporter.sanitize(document.recording.title)
        panel.nameFieldStringValue = "\(base) (\(result.translation.languageCode)).txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try TranscriptExporter.write(document, format: .txt, options: .default, to: url)
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}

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
    @State private var renaming: Conversation?
    @State private var newTitle = ""
    @State private var deleting: Conversation?

    var body: some View {
        let route = model.analysisRoute
        VStack(spacing: 0) {
            header
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                AnalysisEngineLine(privacy: route.privacy)
                if let reason = route.engine.unavailabilityReason {
                    AnalysisUnavailableNotice(reason: reason)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, route.privacy.engineName.isEmpty && route.engine.canRun ? 0 : 8)
            transcript
            Divider()
            composer(canRun: route.engine.canRun)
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
        // Un fil se supprimait d'un clic sur une icône voisine du crayon, sans retour possible.
        .confirmationDialog(
            Text("Delete the conversation “\(deleting.map(title(of:)) ?? "")”?"),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { conversation in
            Button("Delete Conversation", role: .destructive) {
                if let id = conversation.id { document.deleteConversation(id) }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { _ in
            Text(
                "Its questions and answers are deleted for good. The recording, its transcript and the other conversations are kept."
            )
        }
    }

    private func title(of conversation: Conversation) -> String {
        conversation.title.isEmpty ? String(localized: "Untitled") : conversation.title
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
                                title(of: conversation),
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
            .accessibilityLabel("New conversation")

            if let open = document.conversations.first(where: { $0.id == document.openConversationId }) {
                Button {
                    newTitle = open.title
                    renaming = open
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .help("Rename this conversation")
                .accessibilityLabel("Rename this conversation")

                Button {
                    deleting = open
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete this conversation")
                .accessibilityLabel("Delete this conversation")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var openTitle: String {
        guard let open = document.conversations.first(where: { $0.id == document.openConversationId })
        else { return String(localized: "New Conversation") }
        return title(of: open)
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
                        VStack(alignment: .leading, spacing: 4) {
                            ChatBubble(message: message, document: document)
                            if message.role == .assistant {
                                AnalysisNotices(notices: document.notices(forAnswer: message))
                            }
                        }
                        .id(message.id)
                    }
                    if document.isAnsweringOpenConversation {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Thinking…").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Stop") { document.stopAnswer() }
                                .controlSize(.small)
                        }
                        .id(Self.thinkingAnchor)
                    }
                    if let failure = document.openConversationFailure {
                        Label(failure, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    // Une question restée sans réponse (échec, arrêt) se repose telle quelle,
                    // sans la réécrire ni la doubler dans l'historique.
                    if document.unansweredQuestion != nil, !document.isAnswering {
                        Button("Ask Again") {
                            document.retryUnansweredQuestion(with: model.analysisRunner)
                        }
                        .controlSize(.small)
                        .disabled(!model.analysisRoute.engine.canRun)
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
            .onChange(of: document.isAnsweringOpenConversation) { _, working in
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

    private func composer(canRun: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask a question", text: $draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...5)
                .onSubmit(send)
                .disabled(!canRun)
            Button {
                send()
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
            }
            .buttonStyle(.borderless)
            .disabled(
                document.isAnswering || !canRun
                    || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .help("Send the question")
            .accessibilityLabel("Send the question")
        }
        .padding(12)
    }

    private func send() {
        let asked = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty, !document.isAnswering else { return }
        let route = model.analysisRoute
        guard route.engine.canRun else { return }
        draft = ""
        document.ask(asked, with: AnalysisRunner(route: route))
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
