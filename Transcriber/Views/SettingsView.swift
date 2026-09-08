import SwiftUI
import TranscriberCore

/// Réglages (section 4.12) et gestionnaire de modèles (ASR-02).
struct SettingsView: View {

    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
            DiarizationSettingsView()
                .tabItem { Label("Diarization", systemImage: "person.2.wave.2") }
            AudioSettingsView()
                .tabItem { Label("Audio", systemImage: "waveform") }
            ModelsSettingsView()
                .tabItem { Label("Models", systemImage: "cpu") }
            TextSettingsView()
                .tabItem { Label("Text", systemImage: "textformat") }
            IntelligenceSettingsView()
                .tabItem { Label("Analysis", systemImage: "sparkles") }
            AutomationSettingsView()
                .tabItem { Label("Automation", systemImage: "gearshape.2") }
            PrivacySettingsView()
                .tabItem { Label("Privacy", systemImage: "lock.shield") }
        }
        .frame(width: 620, height: 540)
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

            if settings.defaultLanguage == "auto" {
                Text(
                    "Choosing the language explicitly improves the result noticeably on a long recording: the multilingual model is less likely to switch to another language."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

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

            Picker("Theme", selection: $settings.theme) {
                ForEach(AppSettings.Theme.allCases) { Text($0.label).tag($0) }
            }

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
            }

            Section("Folder Watching") {
                HStack {
                    Text(settings.watchedFolderPath ?? String(localized: "No watched folder"))
                        .foregroundStyle(settings.watchedFolderPath == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Choose…") { chooseWatchedFolder() }
                    if settings.watchedFolderPath != nil {
                        Button("Remove") {
                            settings.watchedFolderPath = nil
                            model.startWatchingIfNeeded()
                        }
                    }
                }
                Text("Any file placed in this folder is imported and transcribed automatically.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Hardware") {
                Picker("Compute Units", selection: $settings.computeUnitsName) {
                    ForEach(AppSettings.computeUnitChoices, id: \.id) { choice in
                        Text(choice.label).tag(choice.id)
                    }
                }
                Text(
                    "The automatic setting lets each model choose between the Neural Engine, the GPU, and the CPU. The other values are mainly useful for diagnostics."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onChange(of: languageOverride) { _, newValue in
            AppLanguage.applyOverride(newValue)
            showRelaunchPrompt = true
        }
        .alert("Restart Transcriber?", isPresented: $showRelaunchPrompt) {
            Button("Restart Now") { AppLanguage.relaunch() }
            Button("Later", role: .cancel) {}
        } message: {
            Text("The language change takes effect after restarting.")
        }
    }

    private func chooseWatchedFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        Task {
            guard let url = await FilePanel.choose(panel) else { return }
            model.settings.watchedFolderPath = url.path
            model.startWatchingIfNeeded()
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
                Text(
                    "Passages without speech are set aside before transcription: processing is faster and the timestamps stay those of the original file."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Section("Transcription Foot Pedal") {
                Toggle("Use a USB Foot Pedal", isOn: $settings.pedalEnabled)
                    .onChange(of: settings.pedalEnabled) { _, _ in model.configurePedal() }
                if settings.pedalEnabled {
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
                        "Dictation foot pedals appear as standard devices: no installation is required."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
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

    @State private var states: [ModelState] = []
    @State private var busy: Set<String> = []
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Models are downloaded on demand and stored on your Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)

            List {
                ForEach(states) { state in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: symbol(for: state.descriptor.role))
                            .foregroundStyle(.secondary)
                            .frame(width: 22)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(state.descriptor.name).fontWeight(.medium)
                            Text(state.descriptor.details)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if state.isInstalled {
                                Text(
                                    "Installed · \(ByteCountFormatter.string(fromByteCount: state.sizeOnDiskBytes, countStyle: .file))"
                                )
                                .font(.caption)
                                .foregroundStyle(.green)
                            } else {
                                Text("About \(state.descriptor.approximateSizeMB) MB to download")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer()

                        if busy.contains(state.id) {
                            ProgressView().controlSize(.small)
                        } else if state.isInstalled {
                            Button("Remove") { remove(state) }
                        } else {
                            Button("Download") { install(state) }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            if let error {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
        }
        .padding()
        .task { states = ModelCatalog.states() }
    }

    private func symbol(for role: ModelDescriptor.Role) -> String {
        switch role {
        case .transcription: return "text.bubble"
        case .diarization: return "person.2.wave.2"
        case .voiceActivity: return "waveform.badge.magnifyingglass"
        }
    }

    private func install(_ state: ModelState) {
        busy.insert(state.id)
        Task {
            do {
                try await ModelCatalog.install(state.descriptor)
            } catch {
                self.error = error.localizedDescription
            }
            busy.remove(state.id)
            states = ModelCatalog.states()
        }
    }

    private func remove(_ state: ModelState) {
        do {
            try ModelCatalog.remove(state.descriptor)
        } catch {
            self.error = error.localizedDescription
        }
        states = ModelCatalog.states()
    }
}

struct TextSettingsView: View {

    @Environment(AppModel.self) private var model
    @State private var newTerm = ""

    var body: some View {
        @Bindable var settings = model.settings

        Form {
            Section("Custom Vocabulary") {
                Text(
                    "Proper nouns, jargon, and acronyms enforced in the output: a very close word is corrected automatically."
                )
                .font(.caption)
                .foregroundStyle(.secondary)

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
                            }
                        }
                    }
                    .frame(height: 140)
                }
            }

            Section("Cleanup") {
                Toggle("Remove Filler Words (uh, um, you know…)", isOn: $settings.removeFillers)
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
                Text(
                    configuration.isEnabled
                        ? "The external service below is turned on, so it answers instead of this model."
                        : "Summaries, meeting notes, and questions run on your Mac with this model."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Section("External Service") {
                Toggle("Use an External Service", isOn: $settings.externalIntelligence.isEnabled)

                if configuration.isEnabled {
                    Label(
                        configuration.warning,
                        systemImage: configuration.sendsDataOutside
                            ? "exclamationmark.triangle.fill" : "checkmark.shield")
                        .foregroundStyle(configuration.sendsDataOutside ? .orange : .green)
                        .fixedSize(horizontal: false, vertical: true)

                    Picker("Provider", selection: $settings.externalIntelligence.provider) {
                        ForEach(ExternalIntelligence.Provider.allCases) {
                            Text($0.displayName).tag($0)
                        }
                    }
                    .onChange(of: settings.externalIntelligence.provider) { _, provider in
                        settings.externalIntelligence.endpoint = provider.defaultEndpoint
                        settings.externalIntelligence.model = provider.defaultModel
                        settings.externalIntelligence.command = provider.defaultCommand
                        testResult = nil
                        ollamaModels = []
                        if provider == .ollama { listOllamaModels() }
                    }

                    if configuration.provider.usesCommandLine {
                        commandLineFields
                    } else if configuration.provider == .ollama {
                        ollamaFields
                    } else {
                        TextField("Endpoint", text: $settings.externalIntelligence.endpoint)
                        TextField("Model", text: $settings.externalIntelligence.model)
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
                } else {
                    Text(
                        "Disabled: no transcript is sent outside your Mac. Ollama, pointed at your own machine, stays local."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .task {
            if model.settings.externalIntelligence.provider == .ollama { listOllamaModels() }
        }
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
                }
                Button("Refresh") { listOllamaModels() }
                    .disabled(isListing)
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
                // Un modèle réglé mais absent de la machine ferait échouer la première
                // analyse : mieux vaut retenir celui qui est là.
                if !ollamaModels.isEmpty,
                    !ollamaModels.contains(where: { $0.name == model.settings.externalIntelligence.model })
                {
                    model.settings.externalIntelligence.model = ollamaModels[0].name
                }
            } catch {
                failure = error.localizedDescription
            }
            isListing = false
        }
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
                failure = error.localizedDescription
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
        Task {
            do {
                let answer = try await model.testExternalService()
                testResult = answer
            } catch {
                failure = error.localizedDescription
            }
            isTesting = false
        }
    }
}

extension OllamaCatalog.Model {
    /// Taille lisible, la seule information qui aide à choisir entre deux variantes.
    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

struct AutomationSettingsView: View {

    @Environment(AppModel.self) private var model

    /// Le dossier est choisi par un panneau : c'est ce geste qui accorde l'accès à un
    /// dossier gardé par le système, comme le Bureau ou un coffre synchronisé.
    private func chooseExportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = String(localized: "Choose")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.settings.noteExport.folderPath = url.path
    }

    var body: some View {
        @Bindable var settings = model.settings

        Form {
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

            Section("MCP Server") {
                Text(
                    "The “transcriber mcp” command exposes the library to a local agent, over JSON-RPC on standard input and output. No network socket is opened."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Button("Copy the Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(
                        "transcriber mcp --workspace \(model.workspace.root.path)", forType: .string)
                }
            }

            Section("Online Import") {
                Toggle("Allow Import from a URL", isOn: $settings.allowStreamImport)
                DownloaderStatusView()
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    /// Une ligne par script : extraite pour que le liant du commutateur reste lisible.
    struct ScriptRow: View {
        let script: PostProcessingScript
        @Environment(AppModel.self) private var model

        var body: some View {
            HStack {
                Toggle(isOn: enabledBinding) { EmptyView() }
                    .labelsHidden()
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
                        Text(surface.hosts.joined(separator: ", "))
                            .font(.callout)
                            .monospaced()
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
                }
                if let usage {
                    Text(
                        "Database \(format(usage.databaseBytes)) · Audio \(format(usage.mediaBytes)) · Recordings \(format(usage.recordingsBytes))"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Text(
                    "Transcripts, voiceprints, and normalized audio are stored here, and nowhere else."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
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
                    "Transcripts are kept: only the normalized audio files are deleted."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Button("Apply Now") { message = model.purgeOldAudio() }
            }

            if let message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .task { usage = model.workspace.usage() }
    }

    private func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func moveWorkspace() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = String(localized: "Move Here")
        Task {
            guard let url = await FilePanel.choose(panel) else { return }
            message = model.moveWorkspace(
                to: url.appendingPathComponent(Workspace.bundleIdentifier))
            usage = model.workspace.usage()
        }
    }
}
