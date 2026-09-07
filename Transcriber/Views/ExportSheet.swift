import SwiftUI
import TranscriberCore
import UniformTypeIdentifiers

/// Feuille d'export (section 4.9) avec options de sous-titres (EXP-13).
struct ExportSheet: View {

    /// Duree en secondes, avec l'unite et le separateur decimal de la langue d'affichage.
    static func seconds(_ value: Double) -> String {
        Measurement(value: value, unit: UnitDuration.seconds)
            .formatted(
                .measurement(
                    width: .abbreviated, usage: .asProvided,
                    numberFormatStyle: .number.precision(.fractionLength(1))))
    }


    @Bindable var document: DocumentModel
    @Environment(\.dismiss) private var dismiss

    @State private var format: ExportFormat = .txt
    @State private var options = ExportOptions.default
    @State private var template: TemplateExporter.Template?
    @State private var useTemplate = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export Transcript").font(.title3.bold())

            Picker("Format", selection: $format) {
                ForEach(ExportFormat.allCases) { format in
                    Text(format.displayName).tag(format)
                }
            }
            .pickerStyle(.menu)
            .disabled(useTemplate)

            Toggle("Use a Template", isOn: $useTemplate)
            if useTemplate {
                Picker("Template", selection: $template) {
                    ForEach(TemplateExporter.builtins) { item in
                        Text(item.name).tag(Optional(item))
                    }
                }
                .onAppear { if template == nil { template = TemplateExporter.builtins.first } }
                Text(
                    "A template formats the transcript with your own headings: meeting notes, article quotes, hearing transcript."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            GroupBox("Content") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Include Speakers", isOn: $options.includeSpeakers)
                    Toggle("Include Timecodes", isOn: $options.includeTimecodes)
                        .disabled(format == .srt || format == .vtt)
                    Toggle("One Paragraph per Speaker Turn", isOn: $options.groupBySpeaker)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }

            if format == .srt || format == .vtt {
                GroupBox("Subtitles") {
                    VStack(alignment: .leading, spacing: 8) {
                        Stepper(
                            "Line Length: \(options.maxLineLength) characters",
                            value: $options.maxLineLength, in: 20...80)
                        Stepper(
                            "Lines per Subtitle: \(options.maxLines)",
                            value: $options.maxLines, in: 1...4)
                        HStack {
                            Text("Duration")
                            Spacer()
                            // Measurement porte l'unite et le separateur decimal de la
                            // langue : « 0,5 s » en francais, « 0.5秒 » en japonais, sans
                            // qu'aucune de ces deux formes ait a vivre dans le catalogue.
                            Text(
                                "\(Self.seconds(options.minSubtitleDuration)) – \(Self.seconds(options.maxSubtitleDuration))"
                            )
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        }
                        Slider(value: $options.minSubtitleDuration, in: 0.5...3, step: 0.1) {
                            Text("Minimum Duration")
                        }
                        Slider(value: $options.maxSubtitleDuration, in: 3...12, step: 0.5) {
                            Text("Maximum Duration")
                        }
                    }
                    .padding(4)
                }
            }

            HStack {
                Button {
                    if useTemplate, let template {
                        document.copyTemplateToPasteboard(template)
                    } else {
                        document.copyToPasteboard(format: format, options: options)
                    }
                    dismiss()
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .help("Copy to the clipboard in the chosen format")
                .disabled(format.isBinary && !useTemplate)

                Spacer()
                Button("Close") { dismiss() }
                Button("Save…") { save() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func save() {
        let panel = NSSavePanel()
        let extensionName = useTemplate ? (template?.fileExtension ?? "txt") : format.fileExtension
        panel.nameFieldStringValue = useTemplate
            ? document.suggestedFileName(extension: extensionName)
            : document.suggestedFileName(for: format)
        if let type = UTType(filenameExtension: extensionName) {
            panel.allowedContentTypes = [type]
        }
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            if useTemplate, let template {
                document.exportTemplate(template, to: url)
            } else {
                document.export(format: format, options: options, to: url)
            }
            dismiss()
        }
    }
}

/// DIA-02, DIA-03 · Réglages de diarisation propres à un fichier, avec relance ciblée.
struct DiarizationSettingsSheet: View {

    let recordingId: Int64

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var automaticSpeakerCount = true
    @State private var speakerCount = 2
    @State private var threshold: Double = 0.6
    @State private var minDurationOn: Double = 0.2
    @State private var minDurationOff: Double = 0.5

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Diarization Settings").font(.title3.bold())

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Detect the Number of Speakers Automatically", isOn: $automaticSpeakerCount)
                    if !automaticSpeakerCount {
                        Stepper("Number of Speakers: \(speakerCount)", value: $speakerCount, in: 1...20)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Clustering Threshold")
                        Spacer()
                        Text(threshold, format: .number.precision(.fractionLength(2))).monospacedDigit()
                    }
                    Slider(value: $threshold, in: 0.3...0.9, step: 0.01)
                    Text(
                        "The higher the threshold, the more similar voices are grouped together, so the fewer distinct speakers there are. Lower it if a single person is split into several."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(4)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Minimum Turn Length")
                        Spacer()
                        Text(String(format: "%.2f s", locale: .current, minDurationOn)).monospacedDigit()
                    }
                    Slider(value: $minDurationOn, in: 0.05...1.0, step: 0.05)
                    HStack {
                        Text("Minimum Silence Gap")
                        Spacer()
                        Text(String(format: "%.2f s", locale: .current, minDurationOff)).monospacedDigit()
                    }
                    Slider(value: $minDurationOff, in: 0.1...2.0, step: 0.05)
                }
                .padding(4)
            }

            HStack {
                Button("Close") { dismiss() }
                Spacer()
                Button("Re-run Diarization Only") {
                    model.rediarize(recordingId: recordingId, options: options)
                    dismiss()
                }
                .help("Recomputes the speakers without redoing the transcription")
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear(perform: load)
    }

    private var options: DiarizationOptions {
        DiarizationOptions(
            numberOfSpeakers: automaticSpeakerCount ? nil : speakerCount,
            clusteringThreshold: threshold,
            minDurationOn: minDurationOn,
            minDurationOff: minDurationOff)
    }

    private func load() {
        let settings = model.settings
        threshold = model.recording(id: recordingId)?.clusteringThreshold ?? settings.clusteringThreshold
        minDurationOn = settings.minDurationOn
        minDurationOff = settings.minDurationOff
        if let forced = model.recording(id: recordingId)?.forcedSpeakerCount, forced > 0 {
            automaticSpeakerCount = false
            speakerCount = forced
        }
    }
}
