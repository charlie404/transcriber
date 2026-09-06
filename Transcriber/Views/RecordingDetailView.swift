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

    var body: some View {
        Group {
            if let document, let recording = model.recording(id: recordingId) {
                content(document: document, recording: recording)
            } else {
                ProgressView()
            }
        }
        .task(id: recordingId) { setUp() }
        .onDisappear { playback.unload() }
        .onChange(of: model.playbackCommand) { _, command in
            guard let command else { return }
            switch command {
            case .toggle: playback.togglePlayPause()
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

    private func setUp() {
        guard let store = model.store else { return }
        document = DocumentModel(
            recordingId: recordingId, store: store,
            similarityThreshold: Float(model.settings.similarityThreshold))
        if let recording = model.recording(id: recordingId) {
            playback.load(recording: recording)
        }
    }

    @ViewBuilder
    private func content(document: DocumentModel, recording: Recording) -> some View {
        VStack(spacing: 0) {
            header(document: document, recording: recording)
            Divider()

            if document.segments.isEmpty {
                emptyState(recording: recording)
            } else {
                HSplitView {
                    VStack(spacing: 0) {
                        TimelineView(
                            document: document, playback: playback,
                            duration: max(recording.duration, playback.duration))
                        .frame(height: 92)
                        Divider()
                        TranscriptEditorView(
                            document: document, playback: playback,
                            followPlayback: $followPlayback)
                    }
                    .frame(minWidth: 460)

                    InspectorView(document: document, playback: playback)
                        .frame(minWidth: 280, idealWidth: 320, maxWidth: 420)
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
            }

            Spacer()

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
                Button {
                    showDiarizationSettings = true
                } label: {
                    Label("Diarization", systemImage: "slider.horizontal.3")
                }
                .help("Set the number of speakers and the clustering threshold")

                Button {
                    model.enqueue(recording)
                } label: {
                    Label(
                        recording.status == .done ? "Reprocess" : "Transcribe",
                        systemImage: "play.circle")
                }

                Button {
                    showExport = true
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .disabled(document.segments.isEmpty)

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
                }
                .menuIndicator(.hidden)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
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
                    Text(rate == 1 ? "1×" : String(format: "%g×", rate)).tag(rate)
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
