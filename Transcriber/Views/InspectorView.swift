import SwiftUI
import TranscriberCore

/// Panneau latéral du détail : locuteurs, annotations, relecture et analyse locale.
struct InspectorView: View {

    enum Tab: String, CaseIterable, Identifiable {
        case speakers, annotations, review, intelligence
        var id: String { rawValue }

        var label: String {
            switch self {
            case .speakers: return String(localized: "Speakers")
            case .annotations: return String(localized: "Markers")
            case .review: return String(localized: "Review")
            case .intelligence: return String(localized: "Analysis")
            }
        }

        var symbol: String {
            switch self {
            case .speakers: return "person.2"
            case .annotations: return "bookmark"
            case .review: return "checkmark.circle"
            case .intelligence: return "sparkles"
            }
        }
    }

    @Bindable var document: DocumentModel
    @Bindable var playback: PlaybackController
    @State private var tab: Tab = .speakers

    var body: some View {
        VStack(spacing: 0) {
            Picker("Panel", selection: $tab) {
                ForEach(Tab.allCases) { tab in
                    Label(tab.label, systemImage: tab.symbol).tag(tab)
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
            case .review:
                ReviewPanel(document: document, playback: playback)
            case .intelligence:
                IntelligencePanel(document: document)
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
    @Environment(AppModel.self) private var model

    @State private var summary = ""
    @State private var digest = LocalIntelligence.MeetingDigest()
    @State private var question = ""
    @State private var answer = ""
    @State private var isWorking = false
    @State private var message: String?

    private var availability: LocalIntelligence.Availability { LocalIntelligence.availability }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !availability.isAvailable && !model.settings.externalIntelligence.isEnabled {
                    Label(availability.explanation, systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Button("Summarize") { run { summary = try await model.summarize(document) } }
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
                        Text(summary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(4)
                    }
                }

                if !digest.isEmpty {
                    section(String(localized: "Decisions"), digest.decisions)
                    section(String(localized: "Action Items"), digest.actions)
                    section(String(localized: "Open Questions"), digest.questions)
                }

                GroupBox("Ask a Question") {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("What do they say about the budget?", text: $question)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { ask() }
                        if !answer.isEmpty {
                            Text(answer)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(4)
                }
                .disabled(isWorking || !canRun)
            }
            .padding(12)
        }
    }

    private var canRun: Bool {
        availability.isAvailable || model.settings.externalIntelligence.isEnabled
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            GroupBox(title) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(items, id: \.self) { item in
                        Label(item, systemImage: "circle.fill")
                            .labelStyle(BulletLabelStyle())
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
        }
    }

    private func ask() {
        let asked = question
        run { answer = try await model.answer(question: asked, in: document) }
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
