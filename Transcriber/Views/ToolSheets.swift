import SwiftUI
import TranscriberCore

/// EDI-07 · Rechercher et remplacer dans la transcription courante.
struct FindReplaceSheet: View {

    @Bindable var document: DocumentModel
    @Bindable var playback: PlaybackController
    @Environment(\.dismiss) private var dismiss

    @State private var pattern = ""
    @State private var replacement = ""
    @State private var options = DocumentSearch.Options()
    @State private var matches: [DocumentSearch.Match] = []
    @State private var message: StatusMessage?
    @State private var lastUndo: [Int64: String]?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Find and Replace").font(.title3.bold())

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Find")
                    TextField("text or expression", text: $pattern)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(find)
                }
                GridRow {
                    Text("Replace With")
                    TextField("replacement", text: $replacement)
                        .textFieldStyle(.roundedBorder)
                }
            }

            HStack(spacing: 14) {
                Toggle("Regular Expression", isOn: $options.useRegularExpression)
                Toggle("Match Case", isOn: $options.caseSensitive)
                Toggle("Whole Words", isOn: $options.wholeWords)
            }
            .toggleStyle(.checkbox)
            .onChange(of: options) { _, _ in find() }

            if let message {
                Text(message.text)
                    .font(.caption)
                    .foregroundStyle(message.isError ? .orange : .secondary)
            }

            if !matches.isEmpty {
                List(matches) { match in
                    Button {
                        playback.seek(to: match.start)
                    } label: {
                        HStack(alignment: .top) {
                            Text(TranscriptExporter.timecode(match.start, includeMilliseconds: false))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 54, alignment: .leading)
                            Text(match.preview).lineLimit(2)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .frame(height: 180)
            }

            HStack {
                if lastUndo != nil {
                    Button("Undo Replacement") { undo() }
                }
                Spacer()
                Button("Close") { dismiss() }
                Button("Find") { find() }
                Button("Replace All") { replaceAll() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(pattern.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private func find() {
        guard let value = document.document, !pattern.isEmpty else {
            matches = []
            return
        }
        do {
            matches = try document.search.find(pattern, in: value, options: options)
            message = .info(
                matches.isEmpty
                    ? String(localized: "No matches.")
                    : String(localized: "Matches: \(matches.count)"))
        } catch {
            matches = []
            message = .failure(error)
        }
    }

    private func replaceAll() {
        guard let value = document.document else { return }
        do {
            let result = try document.search.replaceAll(
                pattern, with: replacement, in: value, options: options)
            lastUndo = result.undo
            message = .info(String(localized: "Replacements made: \(result.count)"))
            matches = []
        } catch {
            message = .failure(error)
        }
    }

    private func undo() {
        guard let lastUndo else { return }
        try? document.search.undoReplacement(lastUndo)
        self.lastUndo = nil
        message = .info(String(localized: "Replacement undone."))
    }
}

/// Un message de statut porte sa nature plutôt que de la laisser deviner : la couleur
/// était choisie en testant le préfixe « Error » du texte affiché, un test qui échouait
/// dans les huit langues où ce mot n'est pas « Error ».
private struct StatusMessage {
    let text: String
    let isError: Bool

    static func info(_ text: String) -> StatusMessage {
        StatusMessage(text: text, isError: false)
    }

    static func failure(_ error: Error) -> StatusMessage {
        StatusMessage(
            text: String(localized: "Error: \(error.localizedDescription)"), isError: true)
    }
}

/// ASR-09 · Comparaison de deux modèles sur le même audio, sans écraser la transcription.
struct ModelComparisonSheet: View {

    let recordingId: Int64
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var leftModel = "parakeet-tdt-0.6b-v3"
    @State private var rightModel = "parakeet-tdt-ctc-110m"
    @State private var result: ModelComparison.Result?
    @State private var progress: Double = 0
    @State private var isWorking = false
    @State private var message: String?

    private var models: [ModelDescriptor] {
        ModelCatalog.descriptors.filter { $0.role == .transcription }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Compare Two Models").font(.title3.bold())
            Text(
                "Both models transcribe the same extracted audio. The saved transcript is not modified."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Picker("Model A", selection: $leftModel) {
                    ForEach(models) { Text($0.name).tag($0.id) }
                }
                Picker("Model B", selection: $rightModel) {
                    ForEach(models) { Text($0.name).tag($0.id) }
                }
            }

            if isWorking {
                ProgressView(value: progress) {
                    Text("Transcribing…").font(.caption)
                }
            }

            if let message {
                Text(message).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let result {
                Text(
                    String(
                        format: String(localized: "Agreement: %.1f%%"), locale: .current,
                        result.agreement * 100)
                )
                .font(.headline)
                HStack(alignment: .top, spacing: 12) {
                    side(result.left)
                    Divider()
                    side(result.right)
                }
                .frame(height: 260)
            }

            HStack {
                Button("Close") { dismiss() }
                Spacer()
                Button("Compare") { compare() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking || leftModel == rightModel)
            }
        }
        .padding(20)
        .frame(width: 720)
    }

    private func side(_ side: ModelComparison.Side) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(side.modelName).font(.headline)
            Text(
                String(
                    format: String(localized: "%d words · %.1f s · confidence %.0f%%"),
                    locale: .current, side.wordCount,
                    side.processingSeconds, side.averageConfidence * 100)
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            ScrollView {
                Text(side.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func compare() {
        guard let store = model.store else { return }
        isWorking = true
        message = nil
        Task {
            do {
                result = try await ModelComparison(store: store).compare(
                    recordingId: recordingId, modelIds: (leftModel, rightModel),
                    computeUnits: model.settings.computeUnits,
                    progress: { value in Task { @MainActor in progress = value } })
            } catch {
                message = error.localizedDescription
            }
            isWorking = false
        }
    }
}

/// IMP-05 · Choix de la piste audio quand le conteneur en contient plusieurs.
struct TrackSelectionSheet: View {

    let recording: Recording
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var tracks: [AudioTrackInfo] = []
    @State private var selection: Int = 0
    @State private var isLoading = true
    @State private var channelMode: ChannelMode = .mixed

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Audio Track").font(.title3.bold())

            if isLoading {
                ProgressView()
            } else if tracks.count <= 1 {
                Text("This file contains only one audio track.")
                    .foregroundStyle(.secondary)
            } else {
                Picker("Track to Transcribe", selection: $selection) {
                    ForEach(tracks) { track in
                        Text(track.displayName).tag(track.id)
                    }
                }
                .pickerStyle(.radioGroup)
            }

            Picker("Channels", selection: $channelMode) {
                ForEach(ChannelMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            Text(
                "“Separate Sources” diarizes each channel independently: reserve it for recordings where each channel carries a distinct source."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Apply and Transcribe") {
                    model.updateChannelMode(
                        recording.id, mode: channelMode, audioTrackIndex: selection)
                    if let updated = model.recording(id: recording.id) { model.enqueue(updated) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task {
            channelMode = recording.channelMode
            selection = recording.audioTrackIndex
            if let info = try? await MediaInspector.inspect(recording.sourceURL) {
                tracks = info.audioTracks
            }
            isLoading = false
        }
    }
}
