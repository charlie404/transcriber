import SwiftUI
import TranscriberCore

/// Enregistrement micro et audio système, avec vumètres et transcription en direct.
struct RecorderView: View {

    @Environment(AppModel.self) private var model
    @State private var lastResult: RecordingResult?
    /// Explication montrée avant la demande d'enregistrement d'écran, quand on lance une
    /// capture du son du système sans l'autorisation.
    @State private var explainsSystemAudio = false

    private var recorder: RecordingModel { model.recorder }

    var body: some View {
        @Bindable var recorder = model.recorder

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                sourcesSection
                permissionsSection
                if recorder.sources.microphone { deviceSection }
                metersSection
                if recorder.liveTranscriptionEnabled { liveSection }
                controlSection
                if let lastResult { resultSection(lastResult) }
            }
            .padding(20)
            .frame(maxWidth: 720, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Record")
        .task {
            recorder.refreshDevices()
            recorder.refreshPermissions()
        }
        // L'accès au micro accordé dans Réglages Système vaut sans relance : l'écran doit le
        // voir au retour, au lieu de garder affiché un refus qui n'existe plus.
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in
            recorder.refreshPermissions()
        }
        // « Continuer » laissait croire que la capture partait, alors que le bouton ne fait que
        // présenter la demande de macOS, valable après relance : seul « Enregistrer le micro
        // seul » enregistre tout de suite.
        .alert("Allow System Audio?", isPresented: $explainsSystemAudio) {
            Button("Request Permission") { recorder.requestScreenRecordingAccess() }
            if recorder.sources.microphone {
                Button("Record Microphone Only") {
                    recorder.sources.systemAudio = false
                    Task { await start() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "macOS files the sound of other apps under Screen Recording: Transcriber records only the sound, never the screen. Once Transcriber is allowed, quit and reopen it, as macOS applies this permission at the next launch."
            )
        }
    }

    // MARK: - Sections

    private var sourcesSection: some View {
        @Bindable var recorder = model.recorder

        return GroupBox("Sources") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Microphone", isOn: $recorder.sources.microphone)
                Toggle("System Audio", isOn: $recorder.sources.systemAudio)
                if recorder.sources.isStereoSplit {
                    Label(
                        "The microphone is recorded on the left channel and system audio on the right: each channel is diarized separately, so echo cannot merge two people.",
                        systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
        .disabled(recorder.isRecording)
    }

    /// Les autorisations manquantes sont annoncées avant l'enregistrement : refusées, elles
    /// ne provoquent aucune erreur visible, seulement un fichier muet.
    @ViewBuilder
    private var permissionsSection: some View {
        let microphoneMissing = recorder.sources.microphone && recorder.microphonePermission != .granted
        let screenMissing = recorder.sources.systemAudio && recorder.screenPermission != .granted

        if microphoneMissing || screenMissing {
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    if microphoneMissing {
                        permissionRow(
                            message: recorder.microphonePermission == .undetermined
                                ? String(
                                    localized:
                                        "Microphone access will be requested the first time you record.")
                                : String(
                                    localized:
                                        "Microphone access is denied: the recording would contain only silence.")
                        ) {
                            if recorder.microphonePermission == .denied {
                                Button("Open System Settings") {
                                    recorder.openPrivacySettings(.microphone)
                                }
                            }
                        }
                    }
                    if screenMissing { screenPermissionRow }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }
        }
    }

    /// La demande d'enregistrement d'écran part de ce bouton, après l'explication : ouvrir
    /// Réglages Système d'emblée montrait une liste où Transcriber n'apparaît qu'après une
    /// première demande, et la demande système, qui parle d'écran, inquiétait sans contexte.
    @ViewBuilder
    private var screenPermissionRow: some View {
        if recorder.screenAccessRequested {
            permissionRow(
                message: String(
                    localized:
                        "Permission requested. Once Transcriber is allowed in System Settings ▸ Privacy & Security ▸ Screen Recording, quit and reopen it: macOS applies the permission at the next launch."
                )
            ) {
                Button("Open System Settings") { recorder.openPrivacySettings(.screenRecording) }
            }
        } else {
            permissionRow(
                message: String(
                    localized:
                        "To record the sound of other apps, macOS asks for the Screen Recording permission. Transcriber records only the sound, never the screen."
                )
            ) {
                Button("Request Permission") { recorder.requestScreenRecordingAccess() }
            }
        }
    }

    private func permissionRow<Action: View>(
        message: String, @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Label(message, systemImage: "lock.circle")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            action()
        }
    }

    private var deviceSection: some View {
        @Bindable var recorder = model.recorder
        let defaultName = recorder.availableDevices.first(where: \.isDefault)?.name

        return GroupBox("Input") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    // Suivre l'entrée par défaut est un choix à part entière : c'est lui qui
                    // survit au débranchement d'un casque entre deux réunions.
                    Picker("Device", selection: $recorder.selectedDeviceUID) {
                        Text(
                            defaultName.map { String(localized: "System Default (\($0))") }
                                ?? String(localized: "System Default")
                        )
                        .tag(String?.none)
                        Divider()
                        ForEach(recorder.availableDevices) { device in
                            Text(device.name).tag(Optional(device.uid))
                        }
                    }
                    Button {
                        recorder.refreshDevices()
                    } label: {
                        Label("Refresh the device list", systemImage: "arrow.clockwise")
                            .labelStyle(.iconOnly)
                    }
                    .help("Refresh the device list")
                }
                if let forgotten = recorder.forgottenDeviceName {
                    Text("“\(forgotten)” is no longer connected. The system default input is used.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(6)
        }
        .disabled(recorder.isRecording)
    }

    private var metersSection: some View {
        GroupBox("Levels") {
            VStack(alignment: .leading, spacing: 10) {
                if recorder.sources.microphone {
                    LevelMeter(
                        label: String(localized: "Mic"), level: recorder.levels.microphone,
                        color: .blue)
                }
                if recorder.sources.systemAudio {
                    LevelMeter(
                        label: String(
                            localized: "source.system", defaultValue: "System",
                            comment: "Recording screen: name of the audio source that captures the sound coming from the apps, as opposed to the microphone. Means system audio. Keep it short, it labels a level meter."),
                        level: recorder.levels.system,
                        color: .orange)
                }
                if !recorder.sources.microphone && !recorder.sources.systemAudio {
                    Text("Choose at least one source.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(6)
        }
    }

    /// Le texte suit sa fin : sans ancrage, une ScrollView garde son décalage en haut, et le
    /// texte nouveau tombait sous le bord passé huit lignes, de quoi croire le direct arrêté.
    private var liveSection: some View {
        GroupBox("Live Transcription") {
            VStack(alignment: .leading, spacing: 6) {
                if let error = recorder.liveError {
                    Label(
                        String(localized: "Live transcription stopped: \(error)"),
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            if recorder.liveTextIsTruncated {
                                Text(
                                    "Only the last few minutes are shown here. The full transcript comes with processing."
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            Text(
                                recorder.liveText.isEmpty
                                    ? String(localized: "Waiting for speech…") : recorder.liveText
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(recorder.liveText.isEmpty ? .secondary : .primary)
                            .textSelection(.enabled)
                            Color.clear.frame(height: 1).id(Self.liveEnd)
                        }
                    }
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: recorder.liveText) { _, _ in
                        proxy.scrollTo(Self.liveEnd, anchor: .bottom)
                    }
                }
                .frame(height: 140)
            }
            .padding(6)
        }
    }

    private static let liveEnd = "live-end"

    private var controlSection: some View {
        @Bindable var recorder = model.recorder

        return VStack(alignment: .leading, spacing: 12) {
            Toggle("Show Transcript While Recording", isOn: $recorder.liveTranscriptionEnabled)
                .disabled(recorder.isRecording)

            HStack(spacing: 16) {
                Button {
                    Task { await toggle() }
                } label: {
                    Label(
                        recorder.isRecording ? "Stop" : "Record",
                        systemImage: recorder.isRecording ? "stop.circle.fill" : "record.circle")
                        .frame(minWidth: 130)
                }
                .buttonStyle(.borderedProminent)
                .tint(recorder.isRecording ? .red : .accentColor)
                .disabled(
                    (!recorder.sources.microphone && !recorder.sources.systemAudio)
                        || model.isMenuBarCaptureActive || recorder.state == .preparing)
                .help(
                    model.isMenuBarCaptureActive
                        ? String(localized: "A recording started from the menu bar is running.")
                        : String(localized: "Start or stop the recording"))

                if recorder.isRecording {
                    Text(TranscriptExporter.timecode(recorder.elapsed))
                        .monospacedDigit()
                        .font(.title3)
                }

                if case .failed(let message) = recorder.state {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ForEach(recorder.alerts, id: \.self) { alert in
                alertRow(alert)
            }
        }
    }

    /// Une anomalie qui rend la suite inutile (plus rien n'arrive sur le disque) met l'arrêt
    /// en avant : continuer ne ferait qu'allonger la partie perdue.
    private func alertRow(_ alert: CaptureAlert) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Label(
                alert.message,
                systemImage: alert.requiresStopping
                    ? "exclamationmark.octagon.fill" : "waveform.badge.exclamationmark"
            )
            .foregroundStyle(alert.requiresStopping ? .red : .orange)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if alert.requiresStopping {
                Button("Stop Now") { Task { await toggle() } }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            } else if let permission = alert.relatedPermission {
                Button("Open System Settings") { recorder.openPrivacySettings(permission) }
            }
        }
    }

    private func resultSection(_ result: RecordingResult) -> some View {
        GroupBox("Last Recording") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(result.url.lastPathComponent).fontWeight(.medium)
                        Text(
                            TranscriptExporter.timecode(result.duration, includeMilliseconds: false)
                                + (result.isChannelSeparated
                                    ? String(localized: " · two separate channels") : "")
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([result.url])
                    }
                }
                // Le silence du son du système est légitime quand personne d'autre n'a parlé :
                // le rappel se formule comme une vérification, pas comme une panne.
                if recorder.endedWithoutSystemSound {
                    HStack(alignment: .top, spacing: 10) {
                        Label(
                            "No system sound was received during this recording. If other participants were speaking, check Screen Recording in System Settings ▸ Privacy & Security.",
                            systemImage: "speaker.slash"
                        )
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Open System Settings") {
                            recorder.openPrivacySettings(.screenRecording)
                        }
                    }
                }
            }
            .padding(6)
        }
    }

    // MARK: - Actions

    private func toggle() async {
        if recorder.isRecording {
            // L'enregistrement est importé par l'arrêt lui-même (`RecordingModel.onFinished`).
            if let result = await recorder.stop() {
                lastResult = result
            } else if case .failed = recorder.state {
                // Le début de la capture est sur le disque : le proposer tout de suite, au lieu
                // de le laisser au balayage du lancement suivant.
                lastResult = nil
                model.offerRecoveryAfterFailedStop()
            }
        } else {
            // Une capture de la barre des menus peut tourner, démarrer ou refermer son
            // fichier : deux sessions sur le même micro écriraient deux fichiers rivaux, et
            // l'échec de son arrêt ouvrirait la reprise par-dessus celle-ci.
            guard !model.isMenuBarCaptureActive else { return }
            if recorder.sources.systemAudio {
                recorder.refreshPermissions()
                if recorder.screenPermission != .granted {
                    explainsSystemAudio = true
                    return
                }
            }
            await start()
        }
    }

    private func start() async {
        // Le moteur du traitement sert aussi au direct : en construire un par séance
        // rechargeait les modèles à chaque enregistrement, et les gardait en double à côté
        // de ceux de la file. Il est lu ici, une fois, et la capture le garde jusqu'à son
        // arrêt : un changement de modèle pendant la capture remplace `model.pipeline` pour
        // les fichiers suivants, sans changer de moteur au milieu du texte en direct. Un
        // moteur à part n'est construit que sans bibliothèque ouverte, donc sans pipeline.
        let engine: (any TranscriptionEngine)? =
            recorder.liveTranscriptionEnabled
            ? (model.pipeline?.transcriptionEngine
                ?? ParakeetEngine(
                    modelId: model.settings.defaultASRModel,
                    computeUnits: model.settings.computeUnits))
            : nil
        await recorder.start(
            workspace: model.workspace, engine: engine,
            language: model.settings.resolvedLanguage,
            workspaceMoveInProgress: model.isMovingWorkspace)
    }
}

/// Vumètre par périphérique (REC-04).
struct LevelMeter: View {

    let label: String
    let level: Float
    let color: Color

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.caption)
                .frame(width: 62, alignment: .leading)

            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(.quaternary)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(level > 0.95 ? Color.red : color)
                        .frame(width: geometry.size.width * CGFloat(min(1, max(0, level))))
                        .animation(.linear(duration: 0.08), value: level)
                }
            }
            .frame(height: 10)

            Text(String(format: "%3.0f", level * 100))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 30, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label), level \(Int(level * 100)) percent")
    }
}
