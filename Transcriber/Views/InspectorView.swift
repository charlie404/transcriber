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
    @Environment(\.undoManager) private var undoManager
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
                    document.addAnnotation(
                        kind: .bookmark, at: playback.currentTime, undoManager: undoManager)
                } label: {
                    Label("Bookmark", systemImage: "bookmark")
                }
                Button {
                    let created = document.addAnnotation(
                        kind: .comment, at: playback.currentTime, undoManager: undoManager)
                    editing = created
                    draft = ""
                } label: {
                    Label("Comment", systemImage: "text.bubble")
                }
                Spacer()
                Menu {
                    Button("Generate Chapters") { document.generateChapters(undoManager: undoManager) }
                    Button("Clear Chapters") { document.clearChapters(undoManager: undoManager) }
                        .disabled(document.chapters.isEmpty)
                } label: {
                    Image(systemName: "list.bullet.indent")
                }
                .menuStyle(.borderlessButton)
                .frame(width: 28)
                .help("Split into chapters")
                .accessibilityLabel("Split into chapters")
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
                        document.deleteAnnotation(annotation, undoManager: undoManager)
                        editing = nil
                    }
                    Spacer()
                    Button("Save") {
                        document.updateAnnotation(annotation, text: draft, undoManager: undoManager)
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
            Button("Delete", role: .destructive) {
                document.deleteAnnotation(annotation, undoManager: undoManager)
            }
        }
    }
}

/// EDI-10 · Parcours des passages à revoir en priorité.
///
/// La liste se vide à mesure qu'on avance : un passage corrigé, réattribué ou marqué comme
/// relu en sort. Elle ne bougeait jamais, et sur un long fichier on ne savait plus ce qu'il
/// restait à voir.
struct ReviewPanel: View {

    @Bindable var document: DocumentModel
    @Bindable var playback: PlaybackController
    @Environment(\.undoManager) private var undoManager
    @State private var index = 0

    var body: some View {
        let queue = document.document.map { ReviewQueue(document: $0) }
        let items = queue?.items ?? []
        let reviewed = reviewedPassages(queue)
        // Le rang survit au changement de document et à la sortie d'un passage : borné ici,
        // il ne peut plus afficher « 7 sur 3 ».
        let current = items.isEmpty ? 0 : min(max(0, index), items.count - 1)

        VStack(spacing: 0) {
            if items.isEmpty, reviewed.isEmpty {
                // Sans hauteur infinie, l'état vide se replie sur sa taille idéale et la barre
                // d'onglets descend au milieu du panneau.
                ContentUnavailableView(
                    "Nothing to Review", systemImage: "checkmark.seal",
                    description: Text("No uncertain passages were flagged."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if items.isEmpty {
                        Text("All the flagged passages have been reviewed.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(items.enumerated()), id: \.element.id) { offset, item in
                        Button {
                            index = offset
                            playback.seek(to: item.start)
                        } label: {
                            itemRow(item.text, reason: item.reason, start: item.start)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(
                            offset == current ? Color.accentColor.opacity(0.12) : Color.clear)
                        .contextMenu {
                            Button("Mark as Reviewed") { mark([item.segmentId], reviewed: true) }
                                .disabled(document.isLocked)
                        }
                    }
                    if !reviewed.isEmpty {
                        Section("Reviewed") {
                            ForEach(reviewed) { entry in
                                Button {
                                    playback.seek(to: entry.segment.start)
                                } label: {
                                    itemRow(entry.segment.text, reason: entry.reason, start: entry.segment.start)
                                        .opacity(0.6)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("Back to Review") { mark([entry.id], reviewed: false) }
                                    .disabled(document.isLocked)
                                }
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }

            if !items.isEmpty {
                Divider()
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(current + 1) of \(items.count)")
                        if !reviewed.isEmpty {
                            Text("Reviewed: \(reviewed.count)")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Spacer()
                    Button("Mark as Reviewed") { mark([items[current].segmentId], reviewed: true) }
                        .disabled(document.isLocked)
                        .help("Take this passage out of the list. Edit ▸ Undo puts it back.")
                    Button {
                        step(-1, items: items, from: current)
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .disabled(current == 0)
                    .help("Previous Passage")
                    .accessibilityLabel("Previous Passage")
                    Button {
                        step(1, items: items, from: current)
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .disabled(current >= items.count - 1)
                    .help("Next Passage")
                    .accessibilityLabel("Next Passage")
                }
                .padding(10)
            }
        }
        .onChange(of: document.recordingId) { _, _ in index = 0 }
    }

    private func itemRow(_ text: String, reason: ReviewQueue.Item.Reason, start: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Label(reason.label, systemImage: reason.symbolName)
                    .font(.caption)
                    .foregroundStyle(reason.tint)
                Spacer()
                Text(TranscriptExporter.timecode(start, includeMilliseconds: false))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(text).lineLimit(2).font(.callout)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 2)
    }

    /// Passage signalé que l'utilisateur a déjà relu.
    private struct ReviewedPassage: Identifiable {
        let id: Int64
        let segment: Segment
        let reason: ReviewQueue.Item.Reason
    }

    /// Passages signalés déjà relus, dans l'ordre du document : ils restent visibles, et
    /// « Remettre à relire » les rend à la liste.
    private func reviewedPassages(_ queue: ReviewQueue?) -> [ReviewedPassage] {
        guard let queue, queue.reviewedCount > 0 else { return [] }
        return queue.document.segments.compactMap { segment in
            guard segment.isReviewed, let id = segment.id, let reason = queue.reason(for: segment)
            else { return nil }
            return ReviewedPassage(id: id, segment: segment, reason: reason)
        }
    }

    private func mark(_ segmentIds: [Int64], reviewed: Bool) {
        document.markReviewed(segmentIds: segmentIds, reviewed: reviewed, undoManager: undoManager)
    }

    private func step(_ delta: Int, items: [ReviewQueue.Item], from current: Int) {
        guard !items.isEmpty else { return }
        index = min(max(0, current + delta), items.count - 1)
        playback.seek(to: items[index].start)
    }

}

/// Icône et teinte d'un motif de relecture, partagées par l'onglet Relecture et l'éditeur :
/// l'éditeur marquait le locuteur incertain du « ? » orange que cet onglet réserve aux mots
/// peu sûrs, et la même icône y désignait deux défauts différents.
extension ReviewQueue.Item.Reason {
    var symbolName: String {
        switch self {
        case .lowConfidence: return "questionmark.circle"
        case .uncertainSpeaker: return "person.crop.circle.badge.questionmark"
        case .overlap: return "waveform.badge.exclamationmark"
        case .inaudible: return "ear.trianglebadge.exclamationmark"
        }
    }

    var tint: Color {
        switch self {
        case .lowConfidence: return .orange
        case .uncertainSpeaker: return .purple
        case .overlap: return .red
        case .inaudible: return .secondary
        }
    }
}

/// Notes libres attachées à un enregistrement.
///
/// Elles servent au contexte que la transcription ne porte pas : qui a organisé la réunion,
/// ce qu'il reste à vérifier, le numéro d'un dossier. Elles sont cherchables depuis la
/// recherche de la bibliothèque et suivent le fichier dans les exports.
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
                .accessibilityLabel("Copy the notes")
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
