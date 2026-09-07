import SwiftUI
import TranscriberCore

/// Enregistrement micro et audio système, avec vumètres et transcription en direct.
struct RecorderView: View {

    @Environment(AppModel.self) private var model
    @State private var lastResult: RecordingResult?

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
                if recorder.sources.systemAudio {
                    Text(
                        "Capturing system audio requires the screen recording permission, requested the first time you use it."
                    )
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
                                        "Microphone access is denied: the recording would contain only silence."),
                            actionable: recorder.microphonePermission == .denied,
                            pane: .microphone)
                    }
                    if screenMissing {
                        permissionRow(
                            message: String(
                                localized:
                                    "Capturing system audio requires the screen recording permission. Once granted, relaunch Transcriber."),
                            actionable: true,
                            pane: .screenRecording)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }
        }
    }

    private func permissionRow(
        message: String, actionable: Bool, pane: RecordingModel.PrivacyPane
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Label(message, systemImage: "lock.circle")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if actionable {
                Button("Open System Settings") { recorder.openPrivacySettings(pane) }
            }
        }
    }

    private var deviceSection: some View {
        @Bindable var recorder = model.recorder

        return GroupBox("Input") {
            HStack {
                Picker("Device", selection: $recorder.selectedDeviceID) {
                    ForEach(recorder.availableDevices) { device in
                        Text(device.name + (device.isDefault ? String(localized: " (Default)") : ""))
                            .tag(Optional(device.id))
                    }
                }
                Button {
                    recorder.refreshDevices()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh the device list")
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

    private var liveSection: some View {
        GroupBox("Live Transcription") {
            ScrollView {
                Text(
                    recorder.liveText.isEmpty
                        ? String(localized: "Waiting for speech…") : recorder.liveText
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(recorder.liveText.isEmpty ? .secondary : .primary)
                .textSelection(.enabled)
            }
            .frame(height: 140)
            .padding(6)
        }
    }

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
                        || model.isMenuBarRecording)
                .help(
                    model.isMenuBarRecording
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

            if let warning = recorder.warning {
                Label(warning, systemImage: "waveform.badge.exclamationmark")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func resultSection(_ result: RecordingResult) -> some View {
        GroupBox("Last Recording") {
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
            .padding(6)
        }
    }

    // MARK: - Actions

    private func toggle() async {
        if recorder.isRecording {
            guard let result = await recorder.stop() else { return }
            lastResult = result
            model.importRecording(result)
        } else {
            // Une capture depuis la barre des menus tourne peut-etre deja : deux sessions
            // sur le meme micro ecriraient deux fichiers rivaux.
            guard !model.isMenuBarRecording else { return }
            await recorder.start(
                workspace: model.workspace,
                engine: recorder.liveTranscriptionEnabled
                    ? ParakeetEngine(
                        modelId: model.settings.defaultASRModel,
                        computeUnits: model.settings.computeUnits) : nil)
        }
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
