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
                            // Rapporté au seul tour lu : passé tel quel, l'état de lecture
                            // redessinerait tous les tours à chaque lecture ou pause.
                            isPlayingHere: playback.isPlaying && segment.id != nil
                                && segment.id == activeSegmentId,
                            showTimecodes: appModel.settings.showTimecodes,
                            showConfidence: appModel.settings.showConfidence,
                            isSelected: document.selectedSegmentIds.contains(segment.id ?? -1),
                            isEditing: document.editingSegmentId == segment.id,
                            isLocked: document.isLocked,
                            editingText: $document.editingText,
                            onSeek: { playback.seek(to: $0) },
                            onPlay: {
                                playback.seek(to: segment.start)
                                playback.play()
                            },
                            onPause: { playback.pause() },
                            onSelect: { select(segment, gesture: $0) },
                            onBeginEditing: { document.beginEditing(segment, undoManager: undoManager) },
                            onCommitEditing: { document.commitPendingEdit(undoManager: undoManager) },
                            onCancelEditing: { document.cancelEditing() },
                            onSplitHere: { splitHere(segment) },
                            onAssign: { assign(segment, to: $0) },
                            onMarkReviewed: { markReviewed(segment) },
                            speakers: document.speakers)
                        .equatable()
                        .id(segment.id ?? -1)
                    }
                }
                // La gouttière du bouton de lecture prend sur la marge de gauche : le trait de
                // couleur reste où il était.
                .padding([.vertical, .trailing], 20)
                .padding(.leading, 20 - SegmentView.gutterWidth)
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

    private func markReviewed(_ segment: Segment) {
        guard let id = segment.id else { return }
        document.markReviewed(segmentIds: [id], reviewed: true, undoManager: undoManager)
    }
}

extension VerticalAlignment {
    /// Ligne du nom du locuteur : le bouton de lecture de la gouttière s'y aligne, quelle que
    /// soit la hauteur du texte du tour.
    fileprivate enum SpeakerLine: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[.top] }
    }

    fileprivate static let speakerLine = VerticalAlignment(SpeakerLine.self)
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
    /// La lecture est en cours dans ce tour : le bouton de survol devient une pause.
    let isPlayingHere: Bool
    let showTimecodes: Bool
    let showConfidence: Bool
    let isSelected: Bool
    let isEditing: Bool
    /// Traitement en cours : le texte ne se modifie pas.
    let isLocked: Bool
    @Binding var editingText: String
    let onSeek: (Double) -> Void
    /// Place la tête au début du tour et lance la lecture.
    let onPlay: () -> Void
    let onPause: () -> Void
    let onSelect: (SelectionGesture) -> Void
    let onBeginEditing: () -> Void
    let onCommitEditing: () -> Void
    let onCancelEditing: () -> Void
    let onSplitHere: () -> Void
    let onAssign: (Int64?) -> Void
    let onMarkReviewed: () -> Void
    let speakers: [Speaker]

    /// Largeur réservée à gauche du trait de couleur pour le bouton de lecture.
    static let gutterWidth: CGFloat = 20

    @FocusState private var editorFocused: Bool
    @State private var isHovering = false
    @State private var isExplainingSpeaker = false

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
            && lhs.isPlayingHere == rhs.isPlayingHere
            && lhs.isSelected == rhs.isSelected
            && lhs.isLocked == rhs.isLocked
            && lhs.showTimecodes == rhs.showTimecodes
            && lhs.showConfidence == rhs.showConfidence
            && lhs.speaker?.id == rhs.speaker?.id
            && lhs.speaker?.colorIndex == rhs.speaker?.colorIndex
            && lhs.speaker?.resolvedName == rhs.speaker?.resolvedName
    }

    var body: some View {
        HStack(alignment: .speakerLine, spacing: 0) {
            // Masqué hors survol sans quitter la gouttière : rien ne bouge au passage de la
            // souris. Le menu contextuel et l'action d'accessibilité portent le même geste pour
            // le clavier et VoiceOver, qui ne survolent rien.
            playButton
                .frame(width: Self.gutterWidth)
                .alignmentGuide(.speakerLine) { $0[VerticalAlignment.center] }
                .opacity(showsPlayButton ? 1 : 0)
                .allowsHitTesting(showsPlayButton)
                .accessibilityHidden(true)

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
                            .alignmentGuide(.speakerLine) { $0[VerticalAlignment.center] }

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
                            uncertainSpeakerButton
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
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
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
        .accessibilityAction(named: Text("Play From Here")) { onPlay() }
        .contextMenu {
            Button("Play From Here") { onPlay() }
            Divider()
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

    private var showsPlayButton: Bool { isHovering && !isEditing }

    private var playButton: some View {
        Button {
            isPlayingHere ? onPause() : onPlay()
        } label: {
            Image(systemName: isPlayingHere ? "pause.circle.fill" : "play.circle.fill")
                .font(.body)
                .foregroundStyle(color)
        }
        .buttonStyle(.plain)
        .help(isPlayingHere ? Text("Pause") : Text("Play from here"))
    }

    /// L'explication s'ouvre au clic : une bulle d'aide n'apparaît qu'après un temps d'arrêt
    /// du pointeur, et l'icône seule ne disait ni ce qu'elle signalait ni comment la lever.
    private var uncertainSpeakerButton: some View {
        let reason = ReviewQueue.Item.Reason.uncertainSpeaker
        return Button {
            isExplainingSpeaker = true
        } label: {
            Image(systemName: reason.symbolName)
                .foregroundStyle(reason.tint)
        }
        .buttonStyle(.plain)
        .help(Text("Uncertain speaker. Click for details."))
        .accessibilityLabel(reason.label)
        .popover(isPresented: $isExplainingSpeaker, arrowEdge: .bottom) {
            uncertainSpeakerExplanation
        }
    }

    private var uncertainSpeakerExplanation: some View {
        let reason = ReviewQueue.Item.Reason.uncertainSpeaker
        let name = speaker?.resolvedName ?? String(localized: "Unknown Speaker")
        return VStack(alignment: .leading, spacing: 12) {
            Label(reason.label, systemImage: reason.symbolName)
                .font(.headline)
                .foregroundStyle(reason.tint)
            Text(
                "Speaker detection is not sure that \(name) said this passage. Listen to it, then assign it to the right person or mark it as reviewed."
            )
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 320, alignment: .leading)
            HStack {
                // Le pointeur est dans cette fenêtre, plus sur le tour : le bouton de la
                // gouttière n'est pas visible tant qu'elle est ouverte.
                Button {
                    onPlay()
                } label: {
                    Image(systemName: "play.fill")
                }
                .help(Text("Play from here"))
                .accessibilityLabel(Text("Play From Here"))
                Spacer()
                // Confirmer le locuteur affiché lève aussi le signalement : la réattribution
                // remet la confiance à 1, même vers le même locuteur.
                Menu("Assign To") {
                    ForEach(speakers) { candidate in
                        Button(candidate.resolvedName) {
                            isExplainingSpeaker = false
                            onAssign(candidate.id)
                        }
                    }
                }
                .fixedSize()
                .disabled(isLocked)
                Button("Mark as Reviewed") {
                    isExplainingSpeaker = false
                    onMarkReviewed()
                }
                .disabled(isLocked)
            }
        }
        .padding(16)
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
