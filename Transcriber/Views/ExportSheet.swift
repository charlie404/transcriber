import AppKit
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
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var format: ExportFormat = .txt
    @State private var options = ExportOptions.default
    @State private var templates: [TemplateExporter.Template] = []
    @State private var template: TemplateExporter.Template?
    @State private var useTemplate = false
    @State private var failure: String?

    /// Réglages que le format choisi honore : les autres sont grisés, parce que les cocher
    /// ne changeait rien au fichier et laissait croire que l'export ignorait le choix.
    private var adjustable: Set<ExportOption> {
        useTemplate ? [] : format.adjustableOptions
    }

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
                templateSection
            }

            GroupBox("Content") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Include Speakers", isOn: $options.includeSpeakers)
                        .disabled(!adjustable.contains(.speakers))
                    Toggle("Include Timecodes", isOn: $options.includeTimecodes)
                        .disabled(!adjustable.contains(.timecodes))
                    Toggle("One Paragraph per Speaker Turn", isOn: $options.groupBySpeaker)
                        .disabled(!adjustable.contains(.paragraphPerTurn))
                    if !useTemplate, adjustable.isEmpty {
                        Text("This format has a fixed layout: these options do not change it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }

            if adjustable.contains(.subtitleLayout) {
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
                                verbatim:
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

            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            HStack {
                Button {
                    copy()
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .help("Copy to the clipboard in the chosen format")
                .disabled(format.isBinary && !useTemplate)

                Spacer()
                Button("Close") { dismiss() }
                Button("Save…") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(useTemplate && template == nil)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear(perform: reloadTemplates)
        // Un gabarit déposé dans le Finder apparaît au retour dans l'application, sans
        // rouvrir la feuille.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            reloadTemplates()
        }
    }

    // MARK: - Gabarits

    /// Gabarits intégrés, puis ceux du dossier `Templates` : la feuille promettait des
    /// gabarits « avec vos propres intitulés » et n'en proposait que trois, figés.
    @ViewBuilder
    private var templateSection: some View {
        Picker("Template", selection: $template) {
            ForEach(templates.filter(\.isBuiltin)) { item in
                Text(item.name).tag(Optional(item))
            }
            let custom = templates.filter { !$0.isBuiltin }
            if !custom.isEmpty {
                Divider()
                ForEach(custom) { item in
                    Text(verbatim: "\(item.name) (.\(item.fileExtension))").tag(Optional(item))
                }
            }
        }
        Text(
            "Three templates are built in: Meeting Minutes, Article Quotes and Hearing Transcript. To add your own, put a text file in the Templates folder: its name becomes the template name, and its extension that of the export."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

        HStack {
            Button("Open the Templates Folder") { openTemplatesFolder() }
            Spacer()
        }
        .controlSize(.small)

        DisclosureGroup("Variables") {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(TemplateExporter.Variable.Scope.allCases, id: \.self) { scope in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(heading(for: scope))
                                .font(.caption.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                            ForEach(TemplateExporter.variables.filter { $0.scope == scope }) { variable in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(verbatim: variable.marker)
                                        .font(.caption.monospaced())
                                        .textSelection(.enabled)
                                    Text(variable.summary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 180)
        }
        .font(.caption)
    }

    private func heading(for scope: TemplateExporter.Variable.Scope) -> String {
        switch scope {
        case .document:
            return String(localized: "Anywhere in the template")
        case .segments:
            return String(localized: "Between {{#segments}} and {{/segments}}, repeated for each passage")
        case .speakers:
            return String(localized: "Between {{#speakers}} and {{/speakers}}, repeated for each speaker")
        }
    }

    private func reloadTemplates() {
        templates = model.exportTemplates()
        // Le gabarit choisi est retrouvé par son identifiant : son contenu a pu changer.
        if let current = template?.id {
            template = templates.first { $0.id == current } ?? templates.first
        } else {
            template = templates.first
        }
    }

    private func openTemplatesFolder() {
        do {
            NSWorkspace.shared.open(try model.exportTemplatesFolder())
        } catch {
            failure = error.localizedDescription
        }
    }

    // MARK: - Écriture

    private func copy() {
        failure = nil
        do {
            if useTemplate, let template {
                document.copyTemplateToPasteboard(template)
            } else {
                try document.copyToPasteboard(format: format, options: options)
            }
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }

    /// La feuille ne se ferme qu'une fois le fichier écrit : un export raté ressemblait à un
    /// export réussi.
    private func save() {
        failure = nil
        let panel = NSSavePanel()
        let extensionName = useTemplate ? (template?.fileExtension ?? "txt") : format.fileExtension
        panel.nameFieldStringValue = useTemplate
            ? document.suggestedFileName(extension: extensionName)
            : document.suggestedFileName(for: format)
        if let type = UTType(filenameExtension: extensionName) {
            panel.allowedContentTypes = [type]
        }
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if useTemplate, let template {
                try document.exportTemplate(template, to: url)
            } else {
                try document.export(format: format, options: options, to: url)
            }
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// DIA-02, DIA-03 · Réglages de diarisation propres à un fichier, avec relance ciblée.
struct DiarizationSettingsSheet: View {

    let controller: DetailController

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var automaticSpeakerCount = true
    @State private var speakerCount = 2
    @State private var threshold = DiarizationOptions.default.clusteringThreshold
    @State private var minDurationOn = DiarizationOptions.default.minDurationOn
    @State private var minDurationOff = DiarizationOptions.default.minDurationOff
    @State private var warning: ReprocessWarning?
    @State private var refusal: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Diarization Settings").font(.title3.bold())

            if hasOwnSettings {
                Text(
                    "This recording keeps its own threshold or number of speakers. Choosing the general values again makes it follow Settings ▸ Diarization."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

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
                    // Le conseil disait l'inverse : baisser le seuil scinde davantage, et
                    // l'utilisateur qui le suivait obtenait encore plus de locuteurs.
                    Text(
                        "The higher the threshold, the more similar voices are grouped together, so the fewer distinct speakers there are. Raise it if one person is split into several; lower it if two people are merged into one."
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
                    Text(
                        "Speech turns shorter than this are not kept as separate turns. Lower it to keep brief replies such as “yes”; raise it if short noises are taken for speakers."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Text("Minimum Silence Gap")
                        Spacer()
                        Text(String(format: "%.2f s", locale: .current, minDurationOff)).monospacedDigit()
                    }
                    Slider(value: $minDurationOff, in: 0.1...2.0, step: 0.05)
                    Text("Two turns of the same speaker separated by a shorter silence are joined.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(4)
            }

            if let refusal {
                Label(refusal, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Close") { dismiss() }
                Spacer()
                Button("Re-run Diarization Only") { request() }
                    .help("Recomputes the speakers without redoing the transcription")
                    .keyboardShortcut(.defaultAction)
                    .disabled(controller.isProcessing)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear(perform: load)
        .reprocessConfirmation($warning) { _ in start() }
    }

    private var options: DiarizationOptions {
        DiarizationOptions(
            numberOfSpeakers: automaticSpeakerCount ? nil : speakerCount,
            clusteringThreshold: threshold,
            minDurationOn: minDurationOn,
            minDurationOff: minDurationOff)
    }

    private var hasOwnSettings: Bool {
        guard let recording = controller.recording else { return false }
        return recording.clusteringThreshold != nil || recording.forcedSpeakerCount != nil
    }

    /// Valeurs propres au fichier quand il en a, sinon les réglages généraux.
    private func load() {
        let general = model.settings.processingOptions.diarization
        let recording = controller.recording
        threshold = recording?.clusteringThreshold ?? general.clusteringThreshold
        minDurationOn = general.minDurationOn
        minDurationOff = general.minDurationOff
        // 0 inscrit sur le fichier veut dire « automatique » contre un nombre général imposé.
        let count = recording?.forcedSpeakerCount ?? general.numberOfSpeakers ?? 0
        automaticSpeakerCount = count <= 0
        if count > 0 { speakerCount = count }
    }

    /// Relance confirmée quand le document porte des corrections : fusions, scissions et
    /// réattributions sont refaites par le calcul.
    private func request() {
        controller.document?.commitPendingEdit(undoManager: controller.undoManager)
        let edits = model.manualEditSummary(of: controller.recordingId)
        if edits?.isEmpty == true {
            start()
        } else {
            warning = ReprocessWarning(kind: .rediarize(choice: options), edits: edits)
        }
    }

    /// La relance passe par la file : avancement, annulation, et refus d'un second travail
    /// sur le même fichier. Les valeurs choisies ici sont retenues pour ce fichier.
    private func start() {
        refusal = nil
        // Le refus pendant un déplacement de l'espace se dit pour ce qu'il est : « déjà en
        // traitement » ferait chercher un travail qui n'existe pas.
        guard !model.isMovingWorkspace else {
            refusal = AppModel.workspaceMoveInProgressMessage
            return
        }
        let choice = options
        Task {
            if await model.queueRediarization(of: controller.recordingId, choice: choice) {
                dismiss()
            } else {
                refusal = String(
                    localized:
                        "This recording is already being processed. Wait for the current task to finish, or cancel it, then try again.")
            }
        }
    }
}
