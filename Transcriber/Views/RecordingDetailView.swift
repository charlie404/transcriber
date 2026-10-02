import SwiftUI
import TranscriberCore

/// Vue de détail d'un enregistrement : lecture synchronisée, éditeur, locuteurs, exports.
struct RecordingDetailView: View {

    let recordingId: Int64

    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager

    @State private var document: DocumentModel?
    @State private var playback = PlaybackController()
    @State private var showExport = false
    @State private var showDiarizationSettings = false
    @State private var showFindReplace = false
    @State private var showComparison = false
    @State private var showTrackSelection = false
    @State private var followPlayback = true
    @State private var showInspector = true
    /// Vrai entre le clic et la fin du montage du document, le temps de poser le voile.
    @State private var isPreparing = false

    var body: some View {
        Group {
            if let document, let recording = model.recording(id: recordingId) {
                content(document: document, recording: recording)
            } else {
                ProgressView()
            }
        }
        // Le voile est posé AU-DESSUS du contenu monté, jamais à sa place : remplacer le
        // sous-arbre par un état intermédiaire oblige AppKit à démonter puis remonter tout
        // le volet, ce qui coûte davantage que la construction qu'on croyait éviter.
        .overlay { if isPreparing { preparingVeil } }
        .task(id: recordingId) { await prepare() }
        .onDisappear { playback.unload() }
        .onChange(of: model.playbackCommand) { _, command in
            guard let command else { return }
            switch command {
            case .toggle: playback.togglePlayPause()
            // Lot A3 : pause seule, envoyée par la pédale réglée sur « Pause ».
            case .pause: playback.pause()
            case .skip(let delta): playback.skip(by: delta)
            case .rate(let faster): playback.cycleRate(forward: faster)
            }
            model.playbackCommand = nil
        }
        .onChange(of: model.pendingSeek?.time) { _, _ in
            guard let seek = model.pendingSeek, seek.recordingId == recordingId else { return }
            playback.seek(to: seek.time)
            model.pendingSeek = nil
        }
    }

    /// Montre le voile, laisse une image se dessiner, puis monte le document.
    ///
    /// Sans la suspension, le voile et le document seraient posés dans la même transaction :
    /// le fil principal partirait construire la transcription avant d'avoir rien dessiné, et
    /// l'utilisateur n'aurait aucun retour de son clic.
    private func prepare() async {
        isPreparing = true
        defer { isPreparing = false }
        try? await Task.sleep(for: .milliseconds(1))
        guard !Task.isCancelled else { return }
        setUp()
    }

    /// Voile d'attente : il masque la transcription précédente, qui resterait sinon à
    /// l'écran pendant le montage et donnerait à croire que le clic n'a rien fait.
    private var preparingVeil: some View {
        ZStack {
            Rectangle().fill(.regularMaterial)
            ProgressView()
                .controlSize(.large)
        }
        .transition(.opacity)
    }

    private func setUp() {
        guard let store = model.store else { return }
        // La pile d'annulation appartient a la fenetre, pas au document : sans ce nettoyage,
        // un ⌘Z apres changement de selection defait une operation sur l'enregistrement
        // precedent, qui n'est plus a l'ecran.
        if let previous = document {
            undoManager?.removeAllActions(withTarget: previous)
            previous.stopObserving()
        }
        document = DocumentModel(
            recordingId: recordingId, store: store,
            similarityThreshold: Float(model.settings.similarityThreshold))
        if let recording = model.recording(id: recordingId) {
            playback.load(recording: recording)
        }
        // `onChange` n'observe que les changements posterieurs a l'apparition de la vue :
        // un resultat de recherche, qui pose `pendingSeek` avant de creer cette vue,
        // n'etait jamais consomme.
        if let seek = model.pendingSeek, seek.recordingId == recordingId {
            playback.seek(to: seek.time)
            model.pendingSeek = nil
        }
    }

    @ViewBuilder
    private func content(document: DocumentModel, recording: Recording) -> some View {
        VStack(spacing: 0) {
            header(document: document, recording: recording)
            Divider()

            // Colonne escamotable plutot qu'un HSplitView : un panneau lateral fixe ne
            // se laisse pas comprimer, et il volait sa largeur a la liste et a la barre
            // laterale des que la fenetre approchait sa taille minimale.
            //
            // `inspector` reste attache meme sans transcription : le detacher detruit son
            // NSSplitViewController, et le remonter au changement de selection impose a
            // AppKit de reconstruire la boucle de vues clavier puis de remettre en page tout
            // le sous-arbre. C'est le poste le plus cher d'un changement de selection ; la
            // liaison ci-dessous garde l'apparence d'avant en le laissant simplement replie.
            Group {
                if document.segments.isEmpty {
                    emptyState(recording: recording)
                } else {
                    VStack(spacing: 0) {
                        TimelineView(
                            document: document, playback: playback,
                            recordingDuration: recording.duration)
                        .frame(height: 92)
                        Divider()
                        TranscriptEditorView(
                            document: document, playback: playback,
                            followPlayback: $followPlayback)
                    }
                }
            }
            .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
            .inspector(
                isPresented: Binding(
                    get: { showInspector && !document.segments.isEmpty },
                    set: { showInspector = $0 })
            ) {
                InspectorView(document: document, playback: playback)
                    .inspectorColumnWidth(min: 230, ideal: 300, max: 420)
            }
            // L'inspecteur ne se comprime pas : sous cette largeur il prendrait la place
            // de l'éditeur, qui deviendrait illisible. On le replie, comme le font Mail
            // et Notes ; le bouton de la barre d'outils le rouvre.
            .background {
                GeometryReader { proxy in
                    Color.clear.onChange(of: proxy.size.width) { _, width in
                        if width < 560, showInspector { showInspector = false }
                    }
                }
            }

            Divider()
            PlaybackBar(playback: playback, followPlayback: $followPlayback)
        }
        .sheet(isPresented: $showExport) {
            ExportSheet(document: document)
        }
        .sheet(isPresented: $showDiarizationSettings) {
            DiarizationSettingsSheet(recordingId: recordingId)
        }
        .sheet(isPresented: $showFindReplace) {
            FindReplaceSheet(document: document, playback: playback)
        }
        .sheet(isPresented: $showComparison) {
            ModelComparisonSheet(recordingId: recordingId)
        }
        .sheet(isPresented: $showTrackSelection) {
            TrackSelectionSheet(recording: recording)
        }
        .onChange(of: model.editorCommand) { _, command in
            guard let command else { return }
            switch command {
            case .findReplace: showFindReplace = true
            case .compareModels: showComparison = true
            case .addBookmark: document.addAnnotation(kind: .bookmark, at: playback.currentTime)
            }
            model.editorCommand = nil
        }
    }

    @ViewBuilder
    private func header(document: DocumentModel, recording: Recording) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                TextField(
                    "Title",
                    text: Binding(
                        get: { recording.title },
                        set: { model.rename(recordingId: recordingId, title: $0) })
                )
                .textFieldStyle(.plain)
                .font(.title2.weight(.semibold))
                .lineLimit(1)

                // Sans cette contrainte, une colonne étroite comprime les libellés jusqu'à
                // les casser à un caractère par ligne au lieu de les tronquer : le bandeau
                // devenait illisible dès la largeur minimale de la fenêtre.
                HStack(spacing: 8) {
                    Text(TranscriptExporter.timecode(recording.duration, includeMilliseconds: false))
                    if let language = recording.language {
                        Label(LanguageDetector.displayName(for: language), systemImage: "globe")
                    }
                    if let model = recording.asrModel {
                        Label(model, systemImage: "cpu")
                    }
                    if !document.speakers.isEmpty {
                        Label("Speakers: \(document.speakers.count)", systemImage: "person.2")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            }
            // Une largeur plancher, pas une priorite : donner la priorite au titre affamait
            // les boutons, qui basculaient en icones seules meme dans une fenetre large.
            .frame(minWidth: 140, alignment: .leading)

            Spacer(minLength: 8)

            if let job = model.job(for: recordingId), case .running(let progress) = job.state {
                VStack(alignment: .trailing, spacing: 2) {
                    ProgressView(value: progress.overall).frame(width: 160)
                    HStack(spacing: 6) {
                        Text(stepLabel(progress.step))
                        if let remaining = progress.estimatedRemaining, remaining > 1 {
                            Text("· \(remainingLabel(remaining))")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                Button("Cancel") { model.cancel(recordingId) }
            } else {
                // Le même rang de boutons en deux tailles : libellés visibles tant qu'ils
                // tiennent, icônes seules ensuite. Sans ce repli, les boutons gardent leur
                // largeur et c'est le titre du document qui disparaît.
                ViewThatFits(in: .horizontal) {
                    actions(document: document, recording: recording, compact: false)
                    actions(document: document, recording: recording, compact: true)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func actions(document: DocumentModel, recording: Recording, compact: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                showDiarizationSettings = true
            } label: {
                Label("Diarization", systemImage: "slider.horizontal.3")
                    .labelStyle(AdaptiveLabelStyle(compact: compact))
            }
            .help("Set the number of speakers and the clustering threshold")

            Button {
                model.enqueue(recording)
            } label: {
                Label(
                    recording.status == .done ? "Reprocess" : "Transcribe",
                    systemImage: "play.circle")
                    .labelStyle(AdaptiveLabelStyle(compact: compact))
            }
            .help(recording.status == .done ? "Reprocess" : "Transcribe")

            Button {
                showExport = true
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
                    .labelStyle(AdaptiveLabelStyle(compact: compact))
            }
            .disabled(document.segments.isEmpty)
            .help("Export")

            Menu {
                Button("Find and Replace…") { showFindReplace = true }
                    .disabled(document.segments.isEmpty)
                Button("Compare Two Models…") { showComparison = true }
                Button("Track and Channels…") { showTrackSelection = true }
                Divider()
                Button("Bookmark at Playhead") {
                    document.addAnnotation(kind: .bookmark, at: playback.currentTime)
                }
                Button("Generate Chapters") { document.generateChapters() }
                Divider()
                Button("Delete Audio, Keep Text") {
                    model.discardAudio(recordingId: recordingId)
                }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
                    .labelStyle(AdaptiveLabelStyle(compact: compact))
            }
            .menuIndicator(.hidden)
            .fixedSize()

            Button {
                showInspector.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
                    .labelStyle(.iconOnly)
            }
            .help("Show or hide the speakers panel")
        }
    }

    @ViewBuilder
    private func emptyState(recording: Recording) -> some View {
        VStack(spacing: 14) {
            if let job = model.job(for: recordingId), case .running(let progress) = job.state {
                // Proposer « Transcrire maintenant » pendant que le traitement tourne serait
                // incoherent : on montre l'etape en cours.
                ContentUnavailableView {
                    Label("Processing", systemImage: "waveform.badge.magnifyingglass")
                } description: {
                    Text(stepLabel(progress.step))
                } actions: {
                    ProgressView(value: progress.overall)
                        .progressViewStyle(.linear)
                        .frame(width: 220)
                    Button("Cancel") { model.cancel(recordingId) }
                }
            } else if let message = recording.errorMessage, recording.status == .failed {
                ContentUnavailableView {
                    Label("Processing failed", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { model.enqueue(recording) }
                }
            } else {
                ContentUnavailableView {
                    Label("Not Transcribed Yet", systemImage: "text.badge.plus")
                } description: {
                    Text("Start processing to get the transcript and the speakers.")
                } actions: {
                    Button("Transcribe Now") { model.enqueue(recording) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func stepLabel(_ step: PipelineProgress.Step) -> String {
        switch step {
        case .preparing: return String(localized: "Preparing")
        case .extracting: return String(localized: "Extracting Audio")
        case .diarizing: return String(localized: "Diarizing")
        case .transcribing: return String(localized: "Transcribing")
        case .merging: return String(localized: "Merging")
        case .finishing: return String(localized: "Finishing")
        }
    }

    private func remainingLabel(_ seconds: Double) -> String {
        let minutes = Int(seconds) / 60
        if minutes >= 1 { return String(localized: "≈ \(minutes) min remaining") }
        return String(localized: "≈ \(Int(seconds)) s remaining")
    }
}

/// Barre de transport (EDI-04, EDI-06).
struct PlaybackBar: View {

    @Bindable var playback: PlaybackController
    @Binding var followPlayback: Bool

    var body: some View {
        HStack(spacing: 14) {
            Button {
                playback.skip(by: -3)
            } label: {
                Image(systemName: "gobackward.3")
            }
            .help("Skip Back 3 Seconds (⌘←)")

            Button {
                playback.togglePlayPause()
            } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 22)
            }
            .keyboardShortcut(.space, modifiers: [])
            .help("Play/Pause (Space)")

            Button {
                playback.skip(by: 3)
            } label: {
                Image(systemName: "goforward.3")
            }
            .help("Skip Forward 3 Seconds (⌘→)")

            Text(TranscriptExporter.timecode(playback.currentTime))
                .monospacedDigit()
                .font(.callout)
                .accessibilityHidden(true)

            Slider(
                value: Binding(
                    get: { playback.currentTime },
                    set: { playback.seek(to: $0) }),
                in: 0...max(playback.duration, 0.1))
                .accessibilityLabel("Playback position")
                .accessibilityValue(TranscriptExporter.timecode(playback.currentTime, includeMilliseconds: false))

            Text(TranscriptExporter.timecode(playback.duration))
                .monospacedDigit()
                .font(.callout)
                .foregroundStyle(.secondary)

            Picker("Speed", selection: $playback.rate) {
                ForEach(PlaybackController.availableRates, id: \.self) { rate in
                    Text(rate == 1 ? "1×" : "\(rate.formatted(.number.precision(.fractionLength(0...2))))×")
                        .tag(rate)
                }
            }
            .labelsHidden()
            .frame(width: 76)
            .help("Playback speed, pitch-corrected")

            Toggle(isOn: $followPlayback) {
                Image(systemName: "text.viewfinder")
            }
            .toggleStyle(.button)
            .help("Follow playback in the text")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

/// Libellé qui se réduit à son icône quand le bandeau manque de place.
/// Un ternaire entre `.iconOnly` et `.titleAndIcon` ne compile pas : ce sont deux types.
private struct AdaptiveLabelStyle: LabelStyle {

    let compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        if compact {
            configuration.icon
        } else {
            HStack(spacing: 4) {
                configuration.icon
                configuration.title
            }
        }
    }
}

