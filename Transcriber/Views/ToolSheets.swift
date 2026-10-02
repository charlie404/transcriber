import SwiftUI
import TranscriberCore

/// EDI-07 · Rechercher et remplacer dans la transcription courante.
struct FindReplaceSheet: View {

    @Bindable var document: DocumentModel
    @Bindable var playback: PlaybackController
    /// Historique de la fenêtre du document : le remplacement s'y inscrit, pour qu'un ⌘Z le
    /// défasse encore une fois la feuille fermée.
    let undoManager: UndoManager?
    @Environment(\.dismiss) private var dismiss

    @State private var pattern = ""
    @State private var replacement = ""
    @State private var options = DocumentSearch.Options()
    @State private var matches: [DocumentSearch.Match] = []
    @State private var message: StatusMessage?
    @State private var canUndoReplacement = false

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
                if canUndoReplacement {
                    Button("Undo Replacement") { undo() }
                }
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                // Retour cherche, il ne remplace pas : « Tout remplacer » était le bouton par
                // défaut, et une expression trop large réécrivait tout le fichier sur un Retour.
                Button("Replace All") { replaceAll() }
                    .disabled(pattern.isEmpty || document.isLocked)
                Button("Find") { find() }
                    .keyboardShortcut(.defaultAction)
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
        do {
            let count = try document.replaceAll(
                pattern, with: replacement, options: options, undoManager: undoManager)
            canUndoReplacement = count > 0 && undoManager?.canUndo == true
            message = .info(String(localized: "Replacements made: \(count)"))
            matches = []
        } catch {
            message = .failure(error)
        }
    }

    /// Passe par l'historique de la fenêtre, comme ⌘Z : défaire le remplacement à côté de
    /// l'historique laisserait dans celui-ci une entrée périmée.
    private func undo() {
        guard let undoManager, undoManager.canUndo else { return }
        undoManager.undo()
        canUndoReplacement = false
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

    /// Posés à l'ouverture par `ComparisonDefaults` : un modèle anglais seul proposé d'office
    /// sur un fichier français rendait des mots anglais, et l'accord ne voulait rien dire.
    @State private var leftModel = ModelCatalog.defaultTranscriptionModelId
    /// nil tant qu'aucun second modèle ne couvre la langue du fichier : il reste à choisir.
    @State private var rightModel: String?
    @State private var didChooseDefaults = false
    @State private var result: ModelComparison.Result?
    @State private var progress: Double = 0
    @State private var isWorking = false
    @State private var message: String?

    private var models: [ModelDescriptor] {
        ModelCatalog.descriptors.filter { $0.role == .transcription }
    }

    private var language: String? { model.recording(id: recordingId)?.language }

    /// Nom de la langue au milieu d'une phrase, avec la casse de l'interface. Lu seulement
    /// pour une langue connue : la règle ne nomme la langue que dans ce cas.
    private var languageName: String {
        guard let language else { return "" }
        return Locale.current.localizedString(forLanguageCode: language) ?? language
    }

    /// Phrases des avertissements que la règle du cœur (`ComparisonDefaults.warnings`) retient
    /// pour la paire choisie.
    private var languageWarnings: [String] {
        ComparisonDefaults.warnings(language: language, left: leftModel, right: rightModel)
            .map { warning in
                switch warning {
                case .unknownLanguage:
                    return String(
                        localized:
                            "The language of this file is not known, so no second model is chosen for you. A model limited to one language only gives a meaningful comparison on a recording in that language."
                    )
                case .noModel:
                    return String(
                        localized:
                            "No model transcribes \(languageName): both texts would come out in another language, and the agreement would mean nothing."
                    )
                case .noOtherModel:
                    return String(localized: "No other model transcribes \(languageName).")
                case .notCovered(let id):
                    let name = ModelCatalog.descriptor(id: id)?.name ?? id
                    return String(
                        localized:
                            "“\(name)” does not transcribe \(languageName): its text would come out in another language, and the agreement would mean nothing."
                    )
                }
            }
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
                    if rightModel == nil {
                        Text("Choose…").tag(String?.none)
                    }
                    ForEach(models) { Text($0.name).tag(Optional($0.id)) }
                }
            }

            ForEach(languageWarnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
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
                    .disabled(isWorking || rightModel == nil || leftModel == rightModel)
            }
        }
        .padding(20)
        .frame(width: 720)
        .onAppear {
            guard !didChooseDefaults else { return }
            didChooseDefaults = true
            let pair = ComparisonDefaults.pair(
                language: language, current: model.recording(id: recordingId)?.asrModel)
            leftModel = pair.first
            rightModel = pair.second
        }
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
        guard let store = model.store, let rightModel else { return }
        let leftModel = leftModel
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
    let controller: DetailController
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var tracks: [AudioTrackInfo] = []
    @State private var selection: Int = 0
    @State private var isLoading = true
    @State private var channelMode: ChannelMode = .mixed
    @State private var warning: ReprocessWarning?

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
                Button("Apply and Transcribe") { requestApply() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(controller.isProcessing)
            }
        }
        .padding(20)
        .frame(width: 460)
        .reprocessConfirmation($warning) { _ in apply() }
        .task {
            channelMode = recording.channelMode
            selection = recording.audioTrackIndex
            if let info = try? await MediaInspector.inspect(recording.sourceURL) {
                tracks = info.audioTracks
            }
            isLoading = false
        }
    }

    /// Une nouvelle piste refait toute la transcription : les corrections partent avec elle,
    /// ce que la confirmation dit avant que rien ne change.
    private func requestApply() {
        guard let id = recording.id else { return }
        controller.document?.commitPendingEdit(undoManager: controller.undoManager)
        let edits = model.manualEditSummary(of: id)
        if edits?.isEmpty == true || (edits == nil && !controller.replacesTranscript) {
            apply()
        } else {
            warning = ReprocessWarning(kind: .applyTrack, edits: edits)
        }
    }

    private func apply() {
        model.updateChannelMode(recording.id, mode: channelMode, audioTrackIndex: selection)
        if let updated = model.recording(id: recording.id) { model.enqueue(updated) }
        dismiss()
    }
}
