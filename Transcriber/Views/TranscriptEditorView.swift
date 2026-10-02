import AppKit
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

    /// Dernier passage désigné par un clic de sélection, point de départ d'un ⇧-clic.
    @State private var selectionAnchor: Int64?

    var body: some View {
        // L'instant courant est resolu ici en identifiants de segment et de mot. Le passer tel
        // quel a chaque tour de parole les rendait tous dependants de l'horloge : a chaque
        // battement, tous les segments visibles et leurs centaines de vues de mot etaient
        // reconstruits. Ainsi, seuls les deux tours de parole concernes par un changement se
        // redessinent, et le reste de la liste est ecarte par la comparaison de `SegmentView`.
        let active = document.segment(at: playback.currentTime)
        let activeSegmentId = active?.id
        let activeWordId = active.flatMap { document.word(at: playback.currentTime, in: $0)?.id }

        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(document.segments) { segment in
                        SegmentView(
                            segment: segment,
                            speaker: document.speaker(id: segment.speakerId),
                            words: document.words(of: segment),
                            isActive: segment.id != nil && segment.id == activeSegmentId,
                            activeWordId: segment.id == activeSegmentId ? activeWordId : nil,
                            showTimecodes: appModel.settings.showTimecodes,
                            showConfidence: appModel.settings.showConfidence,
                            isSelected: document.selectedSegmentIds.contains(segment.id ?? -1),
                            isEditing: document.editingSegmentId == segment.id,
                            isLocked: document.isLocked,
                            editingText: $document.editingText,
                            onSeek: { playback.seek(to: $0) },
                            onSelect: { select(segment, gesture: $0) },
                            onBeginEditing: { document.beginEditing(segment, undoManager: undoManager) },
                            onCommitEditing: { document.commitPendingEdit(undoManager: undoManager) },
                            onCancelEditing: { document.cancelEditing() },
                            onSplitHere: { splitHere(segment) },
                            onAssign: { assign(segment, to: $0) },
                            speakers: document.speakers)
                        .equatable()
                        .id(segment.id ?? -1)
                    }
                }
                .padding(20)
            }
            .onChange(of: activeSegmentId) { _, newValue in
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
                    .disabled(document.isLocked)
                }
            }
        }
    }

    /// Sélection par le menu contextuel, par ⌘-clic ou par ⇧-clic.
    private func select(_ segment: Segment, gesture: SegmentView.SelectionGesture) {
        guard let id = segment.id else { return }
        switch gesture {
        case .toggle:
            document.selectedSegmentIds = SegmentSelection.toggled(document.selectedSegmentIds, id)
        case .extend:
            document.selectedSegmentIds = SegmentSelection.extended(
                document.selectedSegmentIds, anchor: selectionAnchor, through: id,
                order: document.segments.compactMap(\.id))
        }
        selectionAnchor = id
    }

    /// Le cœur refuse un instant qui n'est pas strictement dans le segment. Le geste naturel,
    /// cliquer le premier mot puis « Scinder », place la tête au début du segment : l'échec
    /// était muet, il dit désormais quoi faire.
    private func splitHere(_ segment: Segment) {
        guard let id = segment.id else { return }
        let time = playback.currentTime
        guard time > segment.start, time < segment.end else {
            document.lastError = String(
                localized:
                    "Place the playhead inside this passage, after its first word, then split again. Clicking a word moves the playhead to it.")
            return
        }
        document.splitSegment(segmentId: id, at: time, undoManager: undoManager)
    }

    private func assign(_ segment: Segment, to speakerId: Int64?) {
        guard let id = segment.id else { return }
        document.reassign(segmentIds: [id], to: speakerId, undoManager: undoManager)
    }
}

/// Un tour de parole.
///
/// `Equatable` a la main, et non par synthese : les fermetures d'action ne se comparent pas,
/// et SwiftUI rejouerait donc le corps a chaque image. La comparaison ne porte que sur ce que
/// la vue affiche reellement, et les tableaux partages avec le document se comparent en temps
/// constant (Swift teste d'abord l'identite du tampon).
struct SegmentView: View, Equatable {

    enum SelectionGesture {
        /// ⌘-clic ou menu contextuel : ajoute ou retire ce passage.
        case toggle
        /// ⇧-clic : ajoute tout ce qui sépare ce passage du précédent clic.
        case extend
    }

    let segment: Segment
    let speaker: Speaker?
    let words: [Word]
    /// Le tour de parole en cours de lecture.
    let isActive: Bool
    /// Le mot lu, uniquement pour ce tour de parole ; `nil` partout ailleurs.
    let activeWordId: Int64?
    let showTimecodes: Bool
    let showConfidence: Bool
    let isSelected: Bool
    let isEditing: Bool
    /// Traitement en cours : le texte ne se modifie pas.
    let isLocked: Bool
    @Binding var editingText: String
    let onSeek: (Double) -> Void
    let onSelect: (SelectionGesture) -> Void
    let onBeginEditing: () -> Void
    let onCommitEditing: () -> Void
    let onCancelEditing: () -> Void
    let onSplitHere: () -> Void
    let onAssign: (Int64?) -> Void
    let speakers: [Speaker]

    @FocusState private var editorFocused: Bool

    private var color: Color {
        SpeakerPalette.color(for: speaker?.colorIndex ?? 0)
    }

    nonisolated static func == (lhs: SegmentView, rhs: SegmentView) -> Bool {
        // Le tour de parole en cours d'edition depend du texte saisi, qui vit dans le document
        // et n'apparait pas ici : on le laisse toujours se redessiner.
        if lhs.isEditing || rhs.isEditing { return false }
        return lhs.segment == rhs.segment
            && lhs.words == rhs.words
            && lhs.speakers == rhs.speakers
            && lhs.isActive == rhs.isActive
            && lhs.activeWordId == rhs.activeWordId
            && lhs.isSelected == rhs.isSelected
            && lhs.isLocked == rhs.isLocked
            && lhs.showTimecodes == rhs.showTimecodes
            && lhs.showConfidence == rhs.showConfidence
            && lhs.speaker?.id == rhs.speaker?.id
            && lhs.speaker?.colorIndex == rhs.speaker?.colorIndex
            && lhs.speaker?.resolvedName == rhs.speaker?.resolvedName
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

                    // Un passage relu (corrigé, réattribué ou marqué comme tel) n'est plus à
                    // revoir : l'icône restait sur un segment déjà traité.
                    if segment.speakerQuality < 0.5, !segment.isReviewed {
                        Image(systemName: "questionmark.circle")
                            .foregroundStyle(.orange)
                            .help("Low-confidence assignment, review this first")
                            .accessibilityLabel("Low-confidence assignment, review this first")
                    }

                    Spacer()
                }

                if isEditing {
                    TextEditor(text: $editingText)
                        .font(.body)
                        .frame(minHeight: 60)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6).strokeBorder(color.opacity(0.5)))
                        .focused($editorFocused)
                        .onAppear { editorFocused = true }
                        // Cliquer ailleurs valide la saisie, comme un renommage dans le Finder.
                        .onChange(of: editorFocused) { wasFocused, focused in
                            if wasFocused, !focused { onCommitEditing() }
                        }
                    HStack {
                        Spacer()
                        Button("Cancel") { onCancelEditing() }
                            .keyboardShortcut(.cancelAction)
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
        .onTapGesture(count: 2) { if !isLocked { onBeginEditing() } }
        .onTapGesture { _ = selectWithModifiers() }
        // Atteignable au clavier (Tab, quand la navigation au clavier est active), et Retour
        // ouvre l'édition : le double-clic était le seul chemin.
        .focusable(!isEditing, interactions: .activate)
        .onKeyPress(.return) {
            guard !isEditing, !isLocked else { return .ignored }
            onBeginEditing()
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            String(
                localized:
                    "\(speaker?.resolvedName ?? String(localized: "Unknown Speaker")), at \(TranscriptExporter.timecode(segment.start, includeMilliseconds: false))"))
        .accessibilityValue(segment.text)
        .accessibilityHint("Double-click to edit the text")
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
        .accessibilityAction(named: Text("Edit Text")) { if !isLocked { onBeginEditing() } }
        .contextMenu {
            Button("Edit Text") { onBeginEditing() }
                .disabled(isLocked)
            Button("Select/Deselect") { onSelect(.toggle) }
            Divider()
            Menu("Assign To") {
                ForEach(speakers) { candidate in
                    Button(candidate.resolvedName) { onAssign(candidate.id) }
                }
                Divider()
                Button("No Speaker") { onAssign(nil) }
            }
            .disabled(isLocked)
            Button("Split at Playhead") { onSplitHere() }
                .disabled(isLocked)
            Divider()
            Button("Copy Text") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(segment.text, forType: .string)
            }
        }
    }

    /// ⌘-clic ajoute ou retire le passage, ⇧-clic étend la sélection ; un clic simple ne
    /// sélectionne rien, il positionne la lecture quand il tombe sur un mot.
    @discardableResult
    private func selectWithModifiers() -> Bool {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            onSelect(.toggle)
            return true
        }
        if flags.contains(.shift) {
            onSelect(.extend)
            return true
        }
        return false
    }

    /// Rendu mot à mot : surlignage du mot lu, clic pour s'y positionner (EDI-02, EDI-03).
    @ViewBuilder
    private var wordsView: some View {
        if words.isEmpty {
            Text(segment.text)
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
                .onTapGesture { if !selectWithModifiers() { onSeek(segment.start) } }
        } else {
            // L'écart entre deux mots vaut une espace du corps de texte (3,5 points environ) :
            // il en faisait plus du double, et le texte paraissait justifié. Un point sépare
            // encore les fonds de deux mots surlignés voisins.
            FlowLayout(spacing: 1, lineSpacing: 3) {
                ForEach(words) { word in
                    let isCurrent = word.id != nil && word.id == activeWordId
                    Text(word.text)
                        .accessibilityHidden(true)
                        .padding(.horizontal, 1.5)
                        .background(
                            isCurrent
                                ? color.opacity(0.28) : (lowConfidence(word) ? Color.orange.opacity(0.16) : .clear),
                            in: RoundedRectangle(cornerRadius: 3)
                        )
                        .onTapGesture { if !selectWithModifiers() { onSeek(word.start) } }
                        .help(
                            showConfidence
                                ? String(
                                    format: String(localized: "Confidence %.0f%%"),
                                    locale: .current, word.confidence * 100)
                                : "")
                }
            }
        }
    }

    private func lowConfidence(_ word: Word) -> Bool {
        showConfidence && word.confidence < 0.55
    }
}

/// Disposition en flux pour aligner les mots comme un paragraphe, à gauche.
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
