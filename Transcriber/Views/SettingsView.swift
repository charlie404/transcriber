import SwiftUI
import TranscriberCore

/// Réglages (section 4.12) et gestionnaire de modèles (ASR-02).
struct SettingsView: View {

    @Environment(AppModel.self) private var model
    /// Onglet affiché. Mémorisé pour qu'un bouton « Ouvrir les réglages… » mène à l'onglet
    /// qui règle le problème signalé (`SettingsPane.open`) : `SettingsLink` seul rouvre le
    /// dernier onglet consulté, que l'utilisateur devait ensuite chercher.
    @AppStorage(SettingsPane.storageKey) private var pane = SettingsPane.general

    var body: some View {
        TabView(selection: $pane) {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsPane.general)
            DiarizationSettingsView()
                .tabItem { Label("Diarization", systemImage: "person.2.wave.2") }
                .tag(SettingsPane.diarization)
            AudioSettingsView()
                .tabItem { Label("Audio", systemImage: "waveform") }
                .tag(SettingsPane.audio)
            ModelsSettingsView()
                .tabItem { Label("Models", systemImage: "cpu") }
                .tag(SettingsPane.models)
            TextSettingsView()
                .tabItem { Label("Text", systemImage: "textformat") }
                .tag(SettingsPane.text)
            IntelligenceSettingsView()
                .tabItem { Label("Analysis", systemImage: "sparkles") }
                .tag(SettingsPane.analysis)
            AutomationSettingsView()
                .tabItem { Label("Automation", systemImage: "gearshape.2") }
                .tag(SettingsPane.automation)
            PrivacySettingsView()
                .tabItem { Label("Privacy", systemImage: "lock.shield") }
                .tag(SettingsPane.privacy)
        }
        // Huit onglets avec leur libellé : la largeur se juge dans la langue la plus longue
        // des neuf, pas dans celle où l'on développe.
        .frame(width: 700, height: 560)
        // Pendant un déplacement de l'espace de travail, un modèle téléchargé, une voix
        // renommée ou une durée de conservation appliquée viseraient l'ancien dossier.
        .disabled(model.isMovingWorkspace)
    }
}

/// Onglets des réglages.
enum SettingsPane: String {
    case general, diarization, audio, models, text, analysis, automation, privacy

    static let storageKey = "settings.selectedPane"

    /// À appeler juste avant d'ouvrir les réglages (`SettingsLink`, `openSettings`) pour
    /// qu'ils s'ouvrent sur cet onglet.
    static func select(_ pane: SettingsPane) {
        UserDefaults.standard.set(pane.rawValue, forKey: storageKey)
    }
}

/// Tailles affichées dans les réglages.
enum ByteSize {
    /// Une taille nulle s'écrivait « Zéro ko » : on garde des chiffres.
    static func string(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: bytes)
    }
}

struct GeneralSettingsView: View {

    @Environment(AppModel.self) private var model
    @AppStorage(AppLanguage.overrideKey) private var languageOverride = ""
    @State private var showRelaunchPrompt = false

    var body: some View {
        @Bindable var settings = model.settings

        Form {
            Picker("Default Language", selection: $settings.defaultLanguage) {
                Text("Automatic Detection").tag("auto")
                Divider()
                ForEach(LanguageDetector.supportedCodes, id: \.self) { code in
                    Text(LanguageDetector.displayName(for: code)).tag(code)
                }
            }

            // Imposer une langue abîme les passages dans une autre : le réglage dit quand
            // l'imposer, et quand laisser la détection faire.
            Group {
                if settings.defaultLanguage == "auto" {
                    Text(
                        "Automatic detection suits recordings that mix languages. If a whole recording is in one language, choosing it gives a better result on long recordings."
                    )
                } else {
                    Text(
                        "Set a language only when the whole recording is in it: passages in another language are transcribed as if they were in this one. For mixed recordings, keep Automatic Detection."
                    )
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Toggle("Repair Passages That Switched Language", isOn: $settings.repairLanguageDrift)
            Text(
                "Multilingual models sometimes switch to another language in the middle of a recording, and stay there. The affected passages are located, then re-transcribed separately, outside the context that caused the error."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Picker("Default Model", selection: $settings.defaultASRModel) {
                ForEach(ModelCatalog.descriptors.filter { $0.role == .transcription }) { descriptor in
                    Text(descriptor.name).tag(descriptor.id)
                }
            }
            .onChange(of: settings.defaultASRModel) { _, _ in model.applyEngineSettingsIfNeeded() }
            ModelLanguageNotes(modelId: settings.defaultASRModel, language: settings.defaultLanguage)
            // La légende tient parce que la file change de pipeline entre deux fichiers
            // (`JobQueue.replacePipeline`) : elle attendait d'être vide, et le reste d'un lot
            // partait avec l'ancien modèle.
            if model.activeJobCount > 0 {
                Text(
                    "The file being transcribed keeps the model it started with. Model and compute unit changes apply from the next file."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Picker("Theme", selection: $settings.theme) {
                ForEach(AppSettings.Theme.allCases) { Text($0.label).tag($0) }
            }
            .onChange(of: settings.theme) { _, _ in model.applyAppearance() }

            // La langue de l'interface, distincte de la langue de transcription réglée
            // plus haut. Elle prend le pas sur celle du système et demande une relance :
            // macOS choisit la localisation du bundle une seule fois, au lancement.
            Picker("Interface Language", selection: $languageOverride) {
                Text(
                    String(
                        localized: "language.system", defaultValue: "System",
                        comment: "Settings > General, first entry of the Interface Language pop-up: follow the language chosen in macOS System Settings. Use the wording macOS itself uses for this idea.")
                ).tag("")
                Divider()
                ForEach(AppLanguage.allCases) { language in
                    Text(verbatim: language.nativeName).tag(language.code)
                }
            }
            Text("Changing the interface language restarts Transcriber.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Section {
                Toggle("Start Transcription on Import", isOn: $settings.autoStartProcessing)
                Toggle("Notify When Processing Finishes", isOn: $settings.notifyOnCompletion)
                    .onChange(of: settings.notifyOnCompletion) { _, enabled in
                        // PRI-07 : l'autorisation n'est demandée qu'au moment où elle sert.
                        if enabled { model.requestNotificationPermission() }
                    }
                Toggle("Show Timecodes in the Editor", isOn: $settings.showTimecodes)
                Toggle("Flag Low-Confidence Words", isOn: $settings.showConfidence)
                Toggle("Show Transcriber in the Menu Bar", isOn: $settings.showMenuBarExtra)
                if !settings.showMenuBarExtra, model.isMenuBarRecording || model.isMenuBarStarting {
                    Text("The icon stays in the menu bar until the recording started from it stops.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("Folder Watching") {
                HStack {
                    Text(settings.watchedFolderPath ?? String(localized: "No watched folder"))
                        .foregroundStyle(settings.watchedFolderPath == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button {
                        Task { await model.chooseWatchedFolder() }
                    } label: {
                        if model.folderWatchProblem == nil {
                            Text("Choose…")
                        } else {
                            Text("Choose Another Folder…")
                        }
                    }
                    if settings.watchedFolderPath != nil {
                        Button("Stop Watching") { model.stopWatchingFolder() }
                    }
                }
                if let problem = model.folderWatchProblem {
                    Label(problem.localizedDescription, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Le dossier passe par l'import ordinaire : sans « Lancer la transcription dès
                // l'import », les fichiers attendent. Le texte le dit au lieu de promettre une
                // transcription automatique.
                Group {
                    if settings.autoStartProcessing {
                        Text("Any file placed in this folder is imported and transcribed automatically.")
                    } else {
                        Text(
                            "Any file placed in this folder is imported. It is not transcribed automatically, because Start Transcription on Import is off."
                        )
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Section("Hardware") {
                Picker("Compute Units", selection: $settings.computeUnitsName) {
                    ForEach(AppSettings.computeUnitChoices, id: \.id) { choice in
                        Text(choice.label).tag(choice.id)
                    }
                }
                .onChange(of: settings.computeUnitsName) { _, _ in model.applyEngineSettingsIfNeeded() }
                Text(
                    "The automatic setting lets each model choose between the Neural Engine, the GPU, and the CPU. The other values are mainly useful for diagnostics."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            UpdatesSettingsSection()
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onChange(of: languageOverride) { _, newValue in
            AppLanguage.applyOverride(newValue)
            showRelaunchPrompt = true
        }
        .alert("Restart Transcriber?", isPresented: $showRelaunchPrompt) {
            Button("Restart Now") { Task { await model.relaunchForLanguageChange() } }
            Button("Later", role: .cancel) {}
        } message: {
            Text(model.relaunchWarning)
        }
    }
}

/// Langues que traite le modèle choisi, et avertissement quand il ne traite pas celle des
/// fichiers.
///
/// Le modèle léger ne transcrit que l'anglais, et rien ne le disait : un fichier français
/// en ressortait en mots anglais, sans accents.
struct ModelLanguageNotes: View {

    let modelId: String
    let language: String

    var body: some View {
        if let descriptor = ModelCatalog.descriptor(id: modelId), let coverage = descriptor.languages {
            VStack(alignment: .leading, spacing: 4) {
                Text(coverage.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let warning = warning(coverage: coverage) {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func warning(coverage: LanguageCoverage) -> String? {
        let name = LanguageDetector.displayName(for: language)
        switch ModelCatalog.advice(forModel: modelId, language: language) {
        // Les noms de langue vont entre parenthèses : dans une phrase, ils demanderaient un
        // article ou une casse que chaque langue règle à sa façon.
        case .unsupported:
            let fallback =
                ModelCatalog.descriptor(id: ModelCatalog.defaultTranscriptionModelId)?.name ?? ""
            return String(
                localized:
                    "This model does not support the language set above (\(name)): it would turn the speech into words of another language. Choose \(fallback) instead.")
        case .supported(.limited):
            return coverage.caveat(for: language)
                ?? String(
                    localized:
                        "This model is noticeably less accurate in the language set above (\(name)).")
        case .supported:
            return coverage.caveat(for: language)
        case .automatic:
            guard coverage.isSingleLanguage, let only = coverage.supportedCodes.first else {
                return nil
            }
            return String(
                localized:
                    "This model supports a single language (\(LanguageDetector.displayName(for: only))): with automatic detection, a recording in another language comes out as words of that language.")
        }
    }
}

struct DiarizationSettingsView: View {

    @Environment(AppModel.self) private var model
    @State private var preview: VoiceLibrary.ThresholdPreview?

    var body: some View {
        @Bindable var settings = model.settings

        Form {
            Section("Voice Clustering") {
                VStack(alignment: .leading) {
                    HStack {
                        Text("Threshold")
                        Spacer()
                        Text(settings.clusteringThreshold, format: .number.precision(.fractionLength(2)))
                            .monospacedDigit()
                    }
                    Slider(value: $settings.clusteringThreshold, in: 0.3...0.9, step: 0.01)
                    Text(
                        "A high threshold groups similar voices together, so fewer speakers. A low threshold tells more people apart, at the risk of splitting one person in two."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("Segmentation") {
                VStack(alignment: .leading) {
                    HStack {
                        Text("Minimum Turn Length")
                        Spacer()
                        Text(String(format: "%.2f s", locale: .current, settings.minDurationOn)).monospacedDigit()
                    }
                    Slider(value: $settings.minDurationOn, in: 0.05...1, step: 0.05)
                }
                VStack(alignment: .leading) {
                    HStack {
                        Text("Minimum Silence Gap")
                        Spacer()
                        Text(String(format: "%.2f s", locale: .current, settings.minDurationOff)).monospacedDigit()
                    }
                    Slider(value: $settings.minDurationOff, in: 0.1...2, step: 0.05)
                }
                Toggle(
                    "Diarize Each Channel Separately When Sources Are Distinct",
                    isOn: $settings.diarizeByChannel)
            }

            Section("Voice Library") {
                Toggle("Recognize People Already Named", isOn: $settings.identifySpeakers)
                VStack(alignment: .leading) {
                    HStack {
                        Text("Minimum Similarity")
                        Spacer()
                        Text(settings.similarityThreshold, format: .number.precision(.fractionLength(2)))
                            .monospacedDigit()
                    }
                    Slider(value: $settings.similarityThreshold, in: 0.4...0.95, step: 0.01)
                        .onChange(of: settings.similarityThreshold) { _, _ in refreshPreview() }

                    // VOX-06 · L'effet du seuil est montré sur le fichier sélectionné.
                    if let preview {
                        Text(
                            "Selected file: \(preview.matchCount) matches out of \(preview.candidates.count) speakers."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        ForEach(preview.borderline.prefix(3)) { candidate in
                            HStack {
                                Image(
                                    systemName: candidate.wouldMatch
                                        ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(candidate.wouldMatch ? .green : .secondary)
                                Text(verbatim: "\(candidate.speakerName) → \(candidate.personName)")
                                Spacer()
                                Text(candidate.similarity, format: .number.precision(.fractionLength(2)))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .font(.caption)
                        }
                    } else {
                        Text(
                            "Select a processed file in the library to preview the effect of the threshold."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .task { refreshPreview() }
    }

    private func refreshPreview() {
        preview = model.previewSimilarity()
    }
}

struct AudioSettingsView: View {

    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings

        Form {
            Section("Preprocessing") {
                Toggle("Normalize Loudness", isOn: $settings.normalizeLoudness)
                Text(
                    "Useful for recordings that are too quiet: the level is aligned without ever clipping."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                Toggle("Reduce Background Noise", isOn: $settings.reduceNoise)
                Text(
                    "The background noise is estimated on the quietest passages, then removed. Keep it for noisy takes: on a clean recording it adds nothing and makes processing longer."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                Toggle("Skip Silences During Transcription", isOn: $settings.removeSilences)
                // Aucune mesure ne montre un traitement plus rapide : le texte dit ce que fait
                // l'option, et de quoi elle dépend.
                Text(
                    "Passages without speech are set aside before transcription, and the timestamps stay those of the original file. This relies on the Silero VAD model: if it is missing and cannot be downloaded, the whole file is transcribed and a warning says so."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Section("Transcription Foot Pedal") {
                Toggle("Use a USB Foot Pedal", isOn: $settings.pedalEnabled)
                    .onChange(of: settings.pedalEnabled) { _, _ in model.configurePedal() }
                if settings.pedalEnabled {
                    pedalStatus
                    Picker("Left Pedal", selection: $settings.pedalMapping.left) {
                        ForEach(pedalActions, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    Picker("Middle Pedal", selection: $settings.pedalMapping.middle) {
                        ForEach(pedalActions, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    Picker("Right Pedal", selection: $settings.pedalMapping.right) {
                        ForEach(pedalActions, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    Text(
                        "Pedals that identify themselves as foot pedals, such as the VEC Infinity, work without any installation or permission."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        // Une réaffectation s'applique dès la pression suivante : le contrôleur gardait
        // celle de son démarrage jusqu'à la relance de l'application.
        .onChange(of: settings.pedalMapping) { _, _ in model.updatePedalMapping() }
    }

    /// Ce que l'écoute a trouvé : sans cela, une pédale muette ne disait pas si elle était
    /// absente, refusée ou simplement pas reconnue.
    @ViewBuilder
    private var pedalStatus: some View {
        switch model.pedalStatus {
        case .stopped:
            EmptyView()
        case .listening(let device):
            if let device {
                VStack(alignment: .leading, spacing: 2) {
                    Label(
                        String(localized: "Connected: \(device.isEmpty ? String(localized: "Pedal") : device)"),
                        systemImage: "checkmark.circle"
                    )
                    .foregroundStyle(.green)
                    if let button = model.pedalLastButton {
                        Text("Last pedal pressed: \(pedalName(button))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Label(
                    "No pedal detected. Plug it in: it is recognized as soon as it is connected.",
                    systemImage: "cable.connector"
                )
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        case .keyboardPedal(let device):
            Label(
                String(
                    localized:
                        "\(device.isEmpty ? String(localized: "This pedal") : device) behaves like a keyboard: it types keys instead of sending pedal presses. Program it, with its maker's tool, to send the shortcuts of the Playback menu."
                ),
                systemImage: "keyboard"
            )
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        case .failed(let code):
            Label(
                String(
                    localized:
                        "The pedal could not be opened (error \(Int(code))). Unplug it and plug it back in, then turn this option off and on again."
                ),
                systemImage: "exclamationmark.triangle"
            )
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func pedalName(_ button: Int) -> String {
        switch button {
        case 1: return String(localized: "Left Pedal")
        case 2: return String(localized: "Middle Pedal")
        default: return String(localized: "Right Pedal")
        }
    }

    private var pedalActions: [(String, String)] {
        [
            ("play", String(localized: "Play/Pause")),
            ("rewind", String(localized: "Skip Back")),
            ("forward", String(localized: "Skip Forward")),
            ("pause", String(localized: "Pause")),
        ]
    }
}

struct ModelsSettingsView: View {

    @Environment(AppModel.self) private var model
    @State private var states: [ModelState] = []
    @State private var legacyCopies: [LegacyModelCopy] = []
    /// Téléchargements et reprises lancés depuis cet écran, avec leur avancement.
    @State private var progress: [String: ModelInstallProgress] = [:]
    @State private var tasks: [String: Task<Void, Never>] = [:]
    /// Téléchargements lancés ailleurs, par un traitement ou une comparaison.
    @State private var installingElsewhere: Set<String> = []
    @State private var error: String?
    @State private var pendingRemoval: ModelState?
    @State private var pendingLegacyRemoval: LegacyModelCopy?

    var body: some View {
        Form {
            Section {
                ForEach(states) { state in
                    row(state)
                }
            } footer: {
                Text("Models are downloaded on demand and stored in the workspace, on your Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !legacyCopies.isEmpty {
                Section("Copies in the Former FluidAudio Folder") {
                    Text(
                        "Earlier versions stored models in a folder shared with other apps built on FluidAudio. Transcriber still uses a complete copy found there; moving it into the workspace lets it travel with your library."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    ForEach(legacyCopies) { copy in
                        legacyRow(copy)
                    }
                }
            }

            Section("Location") {
                HStack {
                    Text(verbatim: ModelCatalog.modelsDirectory.path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Show in Finder") { reveal(ModelCatalog.modelsDirectory) }
                }
            }

            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .task {
            refresh()
            await followDownloadsStartedElsewhere()
        }
        .alert(
            pendingRemoval.map { String(localized: "Remove \($0.descriptor.name)?") } ?? "",
            isPresented: Binding(
                get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            presenting: pendingRemoval
        ) { state in
            Button("Remove", role: .destructive) { remove(state) }
            Button("Cancel", role: .cancel) {}
        } message: { state in
            Text(
                "The model files (\(ByteSize.string(state.sizeOnDiskBytes))) are deleted from this Mac. Your recordings and transcripts are kept. Transcribing with this model will require downloading it again."
            )
        }
        .alert(
            String(localized: "Delete the Copy in the Former FluidAudio Folder?"),
            isPresented: Binding(
                get: { pendingLegacyRemoval != nil },
                set: { if !$0 { pendingLegacyRemoval = nil } }),
            presenting: pendingLegacyRemoval
        ) { copy in
            Button("Delete", role: .destructive) { removeLegacy(copy) }
            Button("Cancel", role: .cancel) {}
        } message: { copy in
            Text(
                "The folder \(copy.folderName) (\(ByteSize.string(copy.sizeOnDiskBytes))) is deleted. Other apps built on FluidAudio may use it. Your recordings and transcripts are kept, and a model installed in the workspace keeps working."
            )
        }
    }

    // MARK: - Rangées

    private func row(_ state: ModelState) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol(for: state.descriptor.role))
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(state.descriptor.name).fontWeight(.medium)
                Text(state.descriptor.details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let coverage = state.descriptor.languages {
                    Text(coverage.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                status(state)
            }

            Spacer()

            actions(state)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func status(_ state: ModelState) -> some View {
        if let current = progress[state.id] {
            VStack(alignment: .leading, spacing: 2) {
                ProgressView(value: current.fraction)
                Text(progressLabel(current))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        } else if installingElsewhere.contains(state.id) {
            VStack(alignment: .leading, spacing: 2) {
                ProgressView().progressViewStyle(.linear)
                Text("Downloading for a transcription in progress…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else if state.isInstalled {
            Text(installedLabel(state))
                .font(.caption)
                .foregroundStyle(.green)
                .fixedSize(horizontal: false, vertical: true)
        } else if state.hasInterruptedDownload {
            Text("Download interrupted. Resume it to finish the installation.")
                .font(.caption)
                .foregroundStyle(.orange)
        } else {
            Text("\(ByteSize.string(state.descriptor.downloadSizeBytes)) to download")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func actions(_ state: ModelState) -> some View {
        if progress[state.id] != nil {
            Button("Cancel") { tasks[state.id]?.cancel() }
        } else if installingElsewhere.contains(state.id) {
            EmptyView()
        } else if state.isInstalled {
            HStack {
                Button {
                    reveal(location(of: state))
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.borderless)
                .help("Show in Finder")
                .accessibilityLabel("Show in Finder")
                if state.location == .legacy,
                    let copy = legacyCopies.first(where: { $0.descriptor?.id == state.id })
                {
                    Button("Move to Workspace") { adopt(copy) }
                } else {
                    Button("Remove") { pendingRemoval = state }
                }
            }
        } else if state.hasInterruptedDownload {
            Button("Resume Download") { install(state.descriptor) }
        } else {
            Button("Download") { install(state.descriptor) }
        }
    }

    private func legacyRow(_ copy: LegacyModelCopy) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: copy.descriptor?.name ?? copy.folderName)
                Group {
                    if copy.descriptor == nil {
                        Text("\(ByteSize.string(copy.sizeOnDiskBytes)) · no longer used by Transcriber")
                    } else if copy.isComplete {
                        Text("\(ByteSize.string(copy.sizeOnDiskBytes)) · complete")
                    } else {
                        Text("\(ByteSize.string(copy.sizeOnDiskBytes)) · incomplete")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if let current = progress[copy.id] {
                    ProgressView(value: current.fraction)
                }
            }
            Spacer()
            if copy.descriptor != nil, copy.isComplete, progress[copy.id] == nil,
                states.first(where: { $0.id == copy.descriptor?.id })?.location != .workspace
            {
                Button("Move to Workspace") { adopt(copy) }
            }
            Button("Delete…") { pendingLegacyRemoval = copy }
                .disabled(progress[copy.id] != nil)
        }
    }

    // MARK: - Libellés

    private func installedLabel(_ state: ModelState) -> String {
        let size = ByteSize.string(state.sizeOnDiskBytes)
        switch state.location {
        case .legacy:
            return String(localized: "Installed · \(size) · in the former FluidAudio folder")
        case .workspace, nil:
            return String(localized: "Installed · \(size) · in the workspace")
        }
    }

    private func progressLabel(_ value: ModelInstallProgress) -> String {
        switch value.stage {
        case .downloading:
            return String(
                localized:
                    "\(ByteSize.string(value.completedBytes)) of \(ByteSize.string(value.totalBytes))")
        case .verifying:
            return String(localized: "Checking the download…")
        case .finishing:
            return String(localized: "Installing…")
        }
    }

    private func symbol(for role: ModelDescriptor.Role) -> String {
        switch role {
        case .transcription: return "text.bubble"
        case .diarization: return "person.2.wave.2"
        case .voiceActivity: return "waveform.badge.magnifyingglass"
        }
    }

    private func location(of state: ModelState) -> URL {
        if state.location == .legacy,
            let copy = legacyCopies.first(where: { $0.descriptor?.id == state.id })
        {
            return copy.url
        }
        return state.descriptor.directory
    }

    // MARK: - Gestes

    private func refresh() {
        states = ModelCatalog.states()
        legacyCopies = ModelCatalog.legacyModelCopies()
    }

    /// Un téléchargement lancé par un traitement se montre ici, au lieu d'un bouton
    /// « Télécharger » qui en proposait un second.
    private func followDownloadsStartedElsewhere() async {
        while !Task.isCancelled {
            let elsewhere = Set(
                ModelCatalog.descriptors
                    .filter { ModelCatalog.isInstalling($0) && tasks[$0.id] == nil }
                    .map(\.id))
            if elsewhere != installingElsewhere {
                installingElsewhere = elsewhere
                refresh()
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func install(_ descriptor: ModelDescriptor) {
        error = nil
        let id = descriptor.id
        progress[id] = ModelInstallProgress(
            stage: .downloading, completedBytes: 0, totalBytes: descriptor.downloadSizeBytes)
        tasks[id] = Task {
            do {
                try await ModelCatalog.install(descriptor) { value in
                    Task { @MainActor in
                        if progress[id] != nil { progress[id] = value }
                    }
                }
                if let pipeline = model.pipeline { model.prepareEngines(pipeline) }
            } catch {
                // Une annulation demandée n'est pas une erreur à montrer.
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            progress[id] = nil
            tasks[id] = nil
            refresh()
        }
    }

    private func adopt(_ copy: LegacyModelCopy) {
        error = nil
        let id = copy.id
        progress[id] = ModelInstallProgress(
            stage: .verifying, completedBytes: 0, totalBytes: copy.sizeOnDiskBytes)
        tasks[id] = Task {
            do {
                try await ModelCatalog.adopt(copy, removingOriginal: false) { value in
                    Task { @MainActor in
                        if progress[id] != nil { progress[id] = value }
                    }
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            progress[id] = nil
            tasks[id] = nil
            refresh()
        }
    }

    private func remove(_ state: ModelState) {
        do {
            try ModelCatalog.remove(state.descriptor)
        } catch {
            self.error = error.localizedDescription
        }
        refresh()
    }

    private func removeLegacy(_ copy: LegacyModelCopy) {
        do {
            try ModelCatalog.removeLegacyCopy(copy)
        } catch {
            self.error = error.localizedDescription
        }
        refresh()
    }

    private func reveal(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }
}

struct TextSettingsView: View {

    @Environment(AppModel.self) private var model
    @State private var newTerm = ""

    var body: some View {
        @Bindable var settings = model.settings

        Form {
            Section("Custom Vocabulary") {
                // La règle réelle du correcteur : un mot que le correcteur orthographique du
                // système connaît dans la langue de la transcription n'est jamais remplacé.
                Text(
                    "Proper nouns, jargon, and acronyms to enforce in the output: a word very close to one of them is replaced by it. A word that the macOS spelling checker knows in the language of the transcript is never replaced."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                HStack {
                    TextField("Add a Term", text: $newTerm)
                        .onSubmit(addTerm)
                    Button("Add", action: addTerm)
                        .disabled(newTerm.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                if !settings.lexicon.isEmpty {
                    List {
                        ForEach(settings.lexicon, id: \.self) { term in
                            HStack {
                                Text(term)
                                Spacer()
                                Button {
                                    settings.lexicon.removeAll { $0 == term }
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.plain)
                                .help("Remove \(term)")
                                .accessibilityLabel("Remove \(term)")
                            }
                        }
                    }
                    .frame(height: 140)
                }
            }

            Section("Cleanup") {
                // Le filtre ne retire que des hésitations d'un seul mot, propres à la langue de
                // la transcription : « you know » n'en fait pas partie.
                Toggle("Remove Filler Words (uh, um, hmm…)", isOn: $settings.removeFillers)
                Text(
                    "Only one-word hesitations are removed, from a list specific to the language of the transcript. Words that can carry meaning are always kept."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private func addTerm() {
        let term = newTerm.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty, !model.settings.lexicon.contains(term) else { return }
        model.settings.lexicon.append(term)
        newTerm = ""
    }
}

struct IntelligenceSettingsView: View {

    @Environment(AppModel.self) private var model

    /// Modèles servis par Ollama, relus à l'ouverture et après chaque téléchargement.
    @State private var ollamaModels: [OllamaCatalog.Model] = []
    @State private var isListing = false
    @State private var modelToPull = ""
    @State private var pullStatus: String?
    @State private var pullFraction: Double?
    @State private var isPulling = false
    @State private var testResult: String?
    @State private var isTesting = false
    @State private var failure: String?
    /// Configuration qui ferait sortir les transcriptions, en attente de confirmation.
    @State private var pendingConfiguration: ExternalIntelligence.Configuration?

    var body: some View {
        @Bindable var settings = model.settings
        let availability = LocalIntelligence.availability
        let configuration = settings.externalIntelligence

        Form {
            Section("System Model") {
                Label(
                    availability.explanation,
                    systemImage: availability.isAvailable ? "checkmark.seal" : "info.circle")
                    .fixedSize(horizontal: false, vertical: true)
                // L'ancien texte disait que tout passait par ce modèle « quand il est
                // disponible », ce qui laissait croire qu'un service activé ne servait qu'en
                // secours. C'est le contraire : le service choisi commande.
                Group {
                    if configuration.isEnabled {
                        Text("The external service below is turned on, so it answers instead of this model.")
                    } else {
                        Text("Summaries, meeting notes, and questions run on your Mac with this model.")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Section("External Service") {
                Toggle(
                    "Use an External Service",
                    isOn: Binding(
                        get: { model.settings.externalIntelligence.isEnabled },
                        set: { setEnabled($0) }))

                if configuration.isEnabled {
                    Label(
                        configuration.warning,
                        systemImage: configuration.sendsDataOutside
                            ? "exclamationmark.triangle.fill" : "checkmark.shield")
                        .foregroundStyle(configuration.sendsDataOutside ? .orange : .green)
                        .fixedSize(horizontal: false, vertical: true)

                    Picker(
                        "Provider",
                        selection: Binding(
                            get: { model.settings.externalIntelligence.provider },
                            set: { choose($0) })
                    ) {
                        ForEach(ExternalIntelligence.Provider.allCases) {
                            Text($0.displayName).tag($0)
                        }
                    }

                    if configuration.provider.usesCommandLine {
                        commandLineFields
                    } else if configuration.provider == .ollama {
                        ollamaFields
                    } else {
                        TextField("Endpoint", text: $settings.externalIntelligence.endpoint)
                        TextField("Model", text: $settings.externalIntelligence.model)
                        // Une clé par fournisseur : changer de fournisseur charge la sienne.
                        SecureField("API Key", text: $settings.externalIntelligence.apiKey)
                        Text("The key is stored in the Keychain, never in the settings.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        Button("Test the Service") { testService() }
                            .disabled(isTesting)
                        if isTesting { ProgressView().controlSize(.small) }
                        if let testResult {
                            Text(testResult)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }

                    // L'échec ne s'affiche que service activé : sous « Désactivé », un
                    // « Connexion au serveur impossible » inquiétait sans rien désigner.
                    if let failure {
                        Label(failure, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(
                        "Disabled: no transcript is sent outside your Mac. Ollama, pointed at your own machine, stays local."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .task {
            // Service coupé, Ollama n'est pas interrogé : ouvrir l'onglet contactait sinon une
            // adresse restée en réglage, éventuellement distante.
            let current = model.settings.externalIntelligence
            if current.isEnabled, current.provider == .ollama { listOllamaModels() }
        }
        .alert(
            String(localized: "Send Transcripts Outside Your Mac?"),
            isPresented: Binding(
                get: { pendingConfiguration != nil },
                set: { if !$0 { pendingConfiguration = nil } }),
            presenting: pendingConfiguration
        ) { next in
            Button("Use This Service") { apply(next) }
            Button("Cancel", role: .cancel) {}
        } message: { next in
            Text(privacyStatement(for: next))
        }
    }

    /// Dit où partira le contenu, avec les mots de la déclaration de confidentialité.
    private func privacyStatement(for configuration: ExternalIntelligence.Configuration) -> String {
        var enabled = configuration
        enabled.isEnabled = true
        return AnalysisEngine.resolve(
            configuration: enabled, systemAvailability: LocalIntelligence.availability
        ).privacy.statement
    }

    /// Activer un service qui fait sortir les transcriptions se confirme, destination
    /// nommée : un simple interrupteur suffisait à envoyer chaque analyse chez un éditeur.
    private func setEnabled(_ enabled: Bool) {
        var next = model.settings.externalIntelligence
        next.isEnabled = enabled
        failure = nil
        if enabled, next.sendsDataOutside {
            pendingConfiguration = next
        } else {
            apply(next)
        }
    }

    /// Changer de fournisseur charge sa propre clé : la clé Anthropic partait chez OpenAI,
    /// ou l'inverse, au premier essai qui suivait.
    private func choose(_ provider: ExternalIntelligence.Provider) {
        guard provider != model.settings.externalIntelligence.provider else { return }
        let next = model.settings.externalIntelligence.switched(to: provider)
        testResult = nil
        failure = nil
        ollamaModels = []
        if next.isEnabled, next.sendsDataOutside {
            pendingConfiguration = next
        } else {
            apply(next)
        }
    }

    private func apply(_ configuration: ExternalIntelligence.Configuration) {
        model.settings.externalIntelligence = configuration
        pendingConfiguration = nil
        if configuration.isEnabled, configuration.provider == .ollama { listOllamaModels() }
    }

    /// Réglages d'un assistant en ligne de commande : une commande à trouver, pas de clé.
    @ViewBuilder
    private var commandLineFields: some View {
        @Bindable var settings = model.settings
        TextField("Command", text: $settings.externalIntelligence.command)
        // Dire tout de suite si la commande existe évite de découvrir l'échec au moment
        // d'analyser un entretien, quand il est trop tard pour comprendre pourquoi.
        if let path = CommandLineIntelligence.resolve(settings.externalIntelligence.command) {
            Label(path.path, systemImage: "checkmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Label("Not found on this Mac. Install the tool, or give its full path.",
                systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        TextField("Model (optional)", text: $settings.externalIntelligence.model)
        Text(
            "The tool signs in with your own subscription. Sign in once in Terminal; no API key is needed here."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Réglages d'Ollama : l'adresse, les modèles déjà là, et de quoi en poser un de plus.
    @ViewBuilder
    private var ollamaFields: some View {
        @Bindable var settings = model.settings
        let configured = settings.externalIntelligence.model
        TextField("Endpoint", text: $settings.externalIntelligence.endpoint)

        if ollamaModels.isEmpty {
            HStack {
                TextField("Model", text: $settings.externalIntelligence.model)
                Button("Refresh") { listOllamaModels() }
                    .disabled(isListing)
            }
        } else {
            HStack {
                Picker("Model", selection: $settings.externalIntelligence.model) {
                    ForEach(ollamaModels) { installed in
                        Text(installed.name + " · " + installed.formattedSize)
                            .tag(installed.name)
                    }
                    // Le modèle réglé reste affiché, même absent : le remplacer à l'ouverture
                    // de l'onglet réécrivait les préférences sans aucun geste.
                    if !configured.isEmpty, !ollamaModels.contains(where: { $0.name == configured }) {
                        Text("\(configured) (not installed)").tag(configured)
                    }
                }
                Button("Refresh") { listOllamaModels() }
                    .disabled(isListing)
            }
            if !configured.isEmpty, !ollamaModels.contains(where: { $0.name == configured }) {
                Label(
                    "This model is not installed in Ollama: choose another one, or download it below.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            }
        }

        HStack {
            // Libellé court et exemple en filigrane : dans un formulaire, un libellé de deux
            // lignes écrase la zone de saisie posée à sa droite, au point de la rendre
            // invisible et le champ inutilisable.
            TextField("Download a Model", text: $modelToPull, prompt: Text(verbatim: "qwen2.5:14b"))
            Button("Download") { pullModel() }
                .disabled(isPulling || modelToPull.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        if isPulling || pullStatus != nil {
            VStack(alignment: .leading, spacing: 4) {
                if let fraction = pullFraction {
                    ProgressView(value: fraction)
                } else if isPulling {
                    ProgressView().controlSize(.small)
                }
                if let pullStatus {
                    Text(pullStatus).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        Text("Models are downloaded by Ollama itself, on this Mac. Nothing is sent to the app.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func listOllamaModels() {
        let endpoint = model.settings.externalIntelligence.endpoint
        isListing = true
        failure = nil
        Task {
            do {
                ollamaModels = try await OllamaCatalog.installedModels(chatEndpoint: endpoint)
            } catch {
                failure = describe(error, endpoint: endpoint)
            }
            isListing = false
        }
    }

    /// Une connexion refusée remontait le texte du système, « Connexion au serveur
    /// impossible », sans dire de quel serveur il s'agissait ni quoi faire.
    private func describe(_ error: Error, endpoint: String) -> String {
        if let urlError = error as? URLError,
            [.cannotConnectToHost, .cannotFindHost, .timedOut, .networkConnectionLost,
             .notConnectedToInternet, .dnsLookupFailed].contains(urlError.code)
        {
            let host = URL(string: endpoint)?.host ?? endpoint
            return String(
                localized: "Ollama does not answer at \(host). Start Ollama, then try again.")
        }
        return error.localizedDescription
    }

    private func pullModel() {
        let name = modelToPull.trimmingCharacters(in: .whitespaces)
        let endpoint = model.settings.externalIntelligence.endpoint
        isPulling = true
        failure = nil
        pullStatus = nil
        pullFraction = nil
        Task {
            do {
                try await OllamaCatalog.pull(name, chatEndpoint: endpoint) { step in
                    Task { @MainActor in
                        pullStatus = step.status
                        pullFraction = step.fraction
                    }
                }
                pullStatus = String(localized: "Downloaded.")
                pullFraction = nil
                modelToPull = ""
                listOllamaModels()
                model.settings.externalIntelligence.model = name
            } catch {
                failure = describe(error, endpoint: endpoint)
                pullStatus = nil
            }
            isPulling = false
        }
    }

    /// Un aller-retour minuscule, pour savoir avant d'analyser si le service répond.
    private func testService() {
        isTesting = true
        testResult = nil
        failure = nil
        let endpoint = model.settings.externalIntelligence.endpoint
        Task {
            do {
                let answer = try await model.testExternalService()
                testResult = answer
            } catch {
                failure = describe(error, endpoint: endpoint)
            }
            isTesting = false
        }
    }
}

extension OllamaCatalog.Model {
    /// Taille lisible, la seule information qui aide à choisir entre deux variantes.
    var formattedSize: String {
        ByteSize.string(sizeBytes)
    }
}

struct AutomationSettingsView: View {

    @Environment(AppModel.self) private var model

    /// Le dossier est choisi par un panneau : c'est ce geste qui accorde l'accès à un
    /// dossier gardé par le système, comme le Bureau ou un coffre synchronisé. En feuille,
    /// pour que les réglages ne repassent pas derrière la fenêtre principale.
    private func chooseExportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = String(localized: "Choose")
        Task {
            guard let url = await FilePanel.choose(panel) else { return }
            model.settings.noteExport.folderPath = url.path
        }
    }

    var body: some View {
        @Bindable var settings = model.settings

        Form {
            // L'aide renvoyait ici pour le démarrage automatique, qui n'existait que dans le
            // menu de la barre des menus : une icône masquée par l'encoche ou un gestionnaire
            // de barre des menus le rendait introuvable, et impossible à couper.
            Section("Call Recording") {
                Toggle(
                    "Start When a Call Begins",
                    isOn: Binding(
                        get: { model.settings.automaticCallRecording },
                        set: { model.requestAutomaticCallRecording($0) }))
                    .disabled(MicrophoneActivityMonitor.availability != .available)
                Text(
                    "Recording starts once another app has been using the microphone for a few seconds, which usually means a call has begun, and stops about ten seconds after the call ends. Siri and dictation do not trigger it."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                if let limitation = model.callRecordingLimitation {
                    HStack(alignment: .firstTextBaseline) {
                        Label(limitation, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        if MicrophoneActivityMonitor.availability == .available,
                            let url = permissionToFix?.settingsURL
                        {
                            Spacer()
                            Button("Open System Settings") { NSWorkspace.shared.open(url) }
                        }
                    }
                }
                Label(
                    "Tell the other participants that the call is recorded: in many countries, recording a conversation requires their consent.",
                    systemImage: "person.2"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Section("Post-Processing Scripts") {
                Text(
                    "Each script receives the context through environment variables and the full transcript as JSON on its standard input."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                ForEach(model.settings.postProcessingScripts, id: \.id) { script in
                    ScriptRow(script: script)
                }

                Button("Add a Script…") { addScript() }
            }

            Section("Automatic Export") {
                Text(
                    "When a transcript is finished, write it to a folder of your choice, for example a notes vault. Nothing is sent anywhere; the file is written on this Mac."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                Toggle("Export each finished transcript", isOn: $settings.noteExport.isEnabled)

                HStack {
                    Text(settings.noteExport.folderPath ?? String(localized: "No folder chosen"))
                        .foregroundStyle(settings.noteExport.folderPath == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Choose…") { chooseExportFolder() }
                }

                Picker("Format", selection: $settings.noteExport.format) {
                    Text("Markdown").tag(ExportFormat.markdown)
                    Text("Plain Text").tag(ExportFormat.txt)
                    Text("JSON").tag(ExportFormat.json)
                }

                TextField("File name", text: $settings.noteExport.fileNameTemplate)
                    .help("Available: {{date}}, {{title}}, {{id}}")
            }

            CommandLineSettingsSections()

            Section("Online Import") {
                Toggle("Allow Import from a URL", isOn: $settings.allowStreamImport)
                DownloaderStatusView()
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    /// Autorisation à ouvrir dans Réglages Système pour lever la limite affichée.
    private var permissionToFix: CapturePermissions.Kind? {
        if CapturePermissions.microphone == .denied { return .microphone }
        if CapturePermissions.screenRecording != .granted { return .screenRecording }
        return nil
    }

    /// Une ligne par script : extraite pour que le liant du commutateur reste lisible.
    struct ScriptRow: View {
        let script: PostProcessingScript
        @Environment(AppModel.self) private var model

        var body: some View {
            HStack {
                Toggle(isOn: enabledBinding) { EmptyView() }
                    .labelsHidden()
                    .accessibilityLabel(script.name)
                VStack(alignment: .leading, spacing: 1) {
                    Text(script.name)
                    Text(script.path)
                        .font(.caption)
                        .foregroundStyle(script.isExecutable ? Color.secondary : Color.orange)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button {
                    model.removeScript(script)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.plain)
                .help("Remove \(script.name)")
                .accessibilityLabel("Remove \(script.name)")
            }
        }

        private var enabledBinding: Binding<Bool> {
            Binding(
                get: { script.isEnabled },
                set: { model.setScript(script, enabled: $0) })
        }
    }

    private func addScript() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        Task {
            guard let url = await FilePanel.choose(panel) else { return }
            model.addScript(
                PostProcessingScript(name: url.lastPathComponent, path: url.path))
        }
    }
}

struct PrivacySettingsView: View {

    @Environment(AppModel.self) private var model
    @State private var usage: Workspace.Usage?
    @State private var message: String?
    @State private var confirmRetention = false

    var body: some View {
        @Bindable var settings = model.settings

        Form {
            Section {
                Label(
                    "Transcription and diarization run entirely on your Mac.",
                    systemImage: "checkmark.shield")
                Label(
                    "No account, no telemetry, no identifier transmitted.",
                    systemImage: "checkmark.shield")
                Label(
                    "The network is used only for what you ask for, and every case is listed below.",
                    systemImage: "arrow.down.circle")
            } header: {
                Text("Offline Operation")
            }

            // La promesse « rien ne sort de la machine » ne vaut que si l'on peut la
            // vérifier : cette table est la liste complète des connexions possibles, tenue
            // à jour par un test qui recense les adresses écrites dans le code.
            Section("Outgoing Connections") {
                ForEach(NetworkDisclosure.all) { surface in
                    VStack(alignment: .leading, spacing: 2) {
                        // La destination, dans la langue de l'interface : les hôtes seuls
                        // laissaient en anglais « l'adresse que vous collez » et les autres
                        // descriptions, et restaient vides pour certaines entrées.
                        Text(surface.localizedDestination)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        if !surface.hosts.isEmpty {
                            Text(verbatim: surface.hosts.joined(separator: ", "))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        // Les libellés localisés, et non ceux destinés aux programmes : cette
                        // table est ce qui permet à l'utilisateur de vérifier la promesse.
                        Text(surface.localizedTrigger)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(surface.localizedSetting)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                }
            }

            Section("Network") {
                Toggle("Allow Model Downloads", isOn: $settings.allowModelDownloads)
                Text(
                    "Turn this off for strictly offline operation. Models already installed keep working."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Section("Workspace") {
                HStack {
                    Text(model.workspace.root.path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Open") { NSWorkspace.shared.open(model.workspace.root) }
                    Button("Move…") { moveWorkspace() }
                        .disabled(model.workspaceMoveBlocker != nil || model.isMovingWorkspace)
                }
                if model.isMovingWorkspace {
                    ProgressView("Moving the workspace…")
                        .progressViewStyle(.linear)
                        .font(.caption)
                } else if let blocker = model.workspaceMoveBlocker {
                    Text(blocker)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let usage {
                    // La jauge compte aussi les modèles, le journal de la base et le reste
                    // (exports, outils) : elle sous-estimait l'espace de plus d'un gigaoctet.
                    Text(
                        "Database \(ByteSize.string(usage.databaseBytes)) · Audio \(ByteSize.string(usage.mediaBytes)) · Recordings \(ByteSize.string(usage.recordingsBytes)) · Models \(ByteSize.string(usage.modelsBytes)) · Other \(ByteSize.string(usage.otherBytes))"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    Text("Total: \(ByteSize.string(usage.totalBytes))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(
                    "Transcripts, voiceprints, normalized audio, and models are stored here, and nowhere else."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Section("Retention") {
                Picker("Delete Audio After", selection: $settings.purgeAudioAfterDays) {
                    Text("Never").tag(0)
                    Text("30 Days").tag(30)
                    Text("90 Days").tag(90)
                    Text("180 Days").tag(180)
                    Text("1 Year").tag(365)
                }
                Text(
                    "Applied at launch and once a day. Transcripts are kept. Only the working copies of the audio are deleted: original files you imported and recordings made with Transcriber stay where they are."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                if let run = model.lastRetention {
                    retentionSummary(run)
                }
                Button("Apply Now") { confirmRetention = true }
                    .disabled(settings.purgeAudioAfterDays == 0)
            }

            if let message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .task { await refreshUsage() }
        .alert("Delete Old Audio Now?", isPresented: $confirmRetention) {
            Button("Delete Audio", role: .destructive) {
                Task {
                    let run = await model.applyRetention()
                    message = run?.failure
                    await refreshUsage()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "The working copies of the audio of recordings older than \(settings.purgeAudioAfterDays) days are deleted. Their transcripts are kept, and so are the original files you imported and the recordings made with Transcriber."
            )
        }
    }

    @ViewBuilder
    private func retentionSummary(_ run: RetentionRun) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Last applied: \(run.date.formatted(date: .abbreviated, time: .shortened))")
            if let report = run.report {
                Text(
                    "Audio removed from \(report.recordingIds.count) recordings · \(ByteSize.string(report.freedBytes)) freed"
                )
            } else if let failure = run.failure {
                Text(failure).foregroundStyle(.orange)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func refreshUsage() async {
        let workspace = model.workspace
        usage = await Task.detached { workspace.usage() }.value
    }

    private func moveWorkspace() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = String(localized: "Move Here")
        Task {
            guard let url = await FilePanel.choose(panel) else { return }
            message = await model.moveWorkspace(
                to: url.appendingPathComponent(Workspace.bundleIdentifier))
            await refreshUsage()
        }
    }
}
