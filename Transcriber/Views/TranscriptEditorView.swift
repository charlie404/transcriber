import SwiftUI
import TranscriberCore

/// Éditeur de transcription : segments attribués, mot surligné pendant la lecture,
/// clic pour se positionner, édition directe du texte (EDI-01 à EDI-04, EDI-12).
struct TranscriptEditorView: View {

    @Bindable var document: DocumentModel
    @Bindable var playback: PlaybackController
    @Binding var followPlayback: Bool

    @Environment(AppModel.self) private var appModel
    @Environment(\.undoManager) private var undoManager

    @State private var editingSegmentId: Int64?
    @State private var editingText: String = ""

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(document.segments) { segment in
                        SegmentView(
                            segment: segment,
                            speaker: document.speaker(id: segment.speakerId),
                            words: document.words(of: segment),
                            currentTime: playback.currentTime,
                            showTimecodes: appModel.settings.showTimecodes,
                            showConfidence: appModel.settings.showConfidence,
                            isSelected: document.selectedSegmentIds.contains(segment.id ?? -1),
                            isEditing: editingSegmentId == segment.id,
                            editingText: $editingText,
                            onSeek: { playback.seek(to: $0) },
                            onSelect: { toggleSelection(segment) },
                            onBeginEditing: { beginEditing(segment) },
                            onCommitEditing: { commitEditing(segment) },
                            onSplitHere: { splitHere(segment) },
                            onAssign: { assign(segment, to: $0) },
                            speakers: document.speakers)
                        .id(segment.id ?? -1)
                    }
                }
                .padding(20)
            }
            .onChange(of: currentSegmentId) { _, newValue in
                guard followPlayback, let newValue else { return }
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(newValue, anchor: .center)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup {
                if document.selectedSegmentIds.count >= 2 {
                    Button("Merge Segments") {
                        document.mergeSegments(
                            segmentIds: Array(document.selectedSegmentIds),
                            undoManager: undoManager)
                        document.selectedSegmentIds = []
                    }
                }
            }
        }
    }

    private var currentSegmentId: Int64? {
        document.segment(at: playback.currentTime)?.id
    }

    private func toggleSelection(_ segment: Segment) {
        guard let id = segment.id else { return }
        if document.selectedSegmentIds.contains(id) {
            document.selectedSegmentIds.remove(id)
        } else {
            document.selectedSegmentIds.insert(id)
        }
    }

    private func beginEditing(_ segment: Segment) {
        editingSegmentId = segment.id
        editingText = segment.text
    }

    private func commitEditing(_ segment: Segment) {
        guard let id = segment.id else { return }
        if editingText != segment.text {
            document.updateText(segmentId: id, text: editingText, undoManager: undoManager)
        }
        editingSegmentId = nil
    }

    private func splitHere(_ segment: Segment) {
        guard let id = segment.id else { return }
        document.splitSegment(
            segmentId: id, at: playback.currentTime, undoManager: undoManager)
    }

    private func assign(_ segment: Segment, to speakerId: Int64?) {
        guard let id = segment.id else { return }
        document.reassign(segmentIds: [id], to: speakerId, undoManager: undoManager)
    }
}

/// Un tour de parole.
struct SegmentView: View {

    let segment: Segment
    let speaker: Speaker?
    let words: [Word]
    let currentTime: Double
    let showTimecodes: Bool
    let showConfidence: Bool
    let isSelected: Bool
    let isEditing: Bool
    @Binding var editingText: String
    let onSeek: (Double) -> Void
    let onSelect: () -> Void
    let onBeginEditing: () -> Void
    let onCommitEditing: () -> Void
    let onSplitHere: () -> Void
    let onAssign: (Int64?) -> Void
    let speakers: [Speaker]

    private var color: Color {
        SpeakerPalette.color(for: speaker?.colorIndex ?? 0)
    }

    private var isActive: Bool {
        currentTime >= segment.start && currentTime < segment.end
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Rectangle()
                .fill(color)
                .frame(width: 3)
                .opacity(isActive ? 1 : 0.45)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(speaker?.resolvedName ?? String(localized: "Unknown Speaker"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(color)

                    if showTimecodes {
                        Button {
                            onSeek(segment.start)
                        } label: {
                            Text(TranscriptExporter.timecode(segment.start, includeMilliseconds: false))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }

                    if segment.speakerQuality < 0.5 {
                        Image(systemName: "questionmark.circle")
                            .foregroundStyle(.orange)
                            .help("Low-confidence assignment, review this first")
                    }

                    Spacer()
                }

                if isEditing {
                    TextEditor(text: $editingText)
                        .font(.body)
                        .frame(minHeight: 60)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6).strokeBorder(color.opacity(0.5)))
                        .onSubmit { onCommitEditing() }
                    HStack {
                        Spacer()
                        Button("Cancel") { onCommitEditing() }
                        Button("Save") { onCommitEditing() }
                            .keyboardShortcut(.return, modifiers: .command)
                    }
                } else {
                    wordsView
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? color.opacity(0.12) : (isActive ? Color.primary.opacity(0.04) : .clear))
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onBeginEditing() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            String(
                localized:
                    "\(speaker?.resolvedName ?? String(localized: "Unknown Speaker")), at \(TranscriptExporter.timecode(segment.start, includeMilliseconds: false))"))
        .accessibilityValue(segment.text)
        .accessibilityHint("Double-click to edit the text")
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
        .contextMenu {
            Button("Edit Text") { onBeginEditing() }
            Button("Select/Deselect") { onSelect() }
            Divider()
            Menu("Assign To") {
                ForEach(speakers) { candidate in
                    Button(candidate.resolvedName) { onAssign(candidate.id) }
                }
                Divider()
                Button("No Speaker") { onAssign(nil) }
            }
            Button("Split at Playhead") { onSplitHere() }
            Divider()
            Button("Copy Text") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(segment.text, forType: .string)
            }
        }
    }

    /// Rendu mot à mot : surlignage du mot lu, clic pour s'y positionner (EDI-02, EDI-03).
    @ViewBuilder
    private var wordsView: some View {
        if words.isEmpty {
            Text(segment.text)
                .textSelection(.enabled)
                .onTapGesture { onSeek(segment.start) }
        } else {
            FlowLayout(spacing: 4, lineSpacing: 3) {
                ForEach(words) { word in
                    let isCurrent = currentTime >= word.start && currentTime < word.end
                    Text(word.text)
                        .accessibilityHidden(true)
                        .padding(.horizontal, 2)
                        .background(
                            isCurrent
                                ? color.opacity(0.28) : (lowConfidence(word) ? Color.orange.opacity(0.16) : .clear),
                            in: RoundedRectangle(cornerRadius: 3)
                        )
                        .onTapGesture { onSeek(word.start) }
                        .help(
                            showConfidence
                                ? String(format: String(localized: "Confidence %.0f%%"), word.confidence * 100)
                                : "")
                }
            }
        }
    }

    private func lowConfidence(_ word: Word) -> Bool {
        showConfidence && word.confidence < 0.55
    }
}

/// Disposition en flux pour aligner les mots comme un paragraphe.
struct FlowLayout: Layout {

    var spacing: CGFloat = 4
    var lineSpacing: CGFloat = 3

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 600
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + lineHeight)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
