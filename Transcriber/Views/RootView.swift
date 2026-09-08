import SwiftUI
import TranscriberCore
import UniformTypeIdentifiers

/// Fenêtre principale : barre latérale, liste, détail (UI-01).
struct RootView: View {

    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        NavigationSplitView {
            SidebarView()
                // Ces largeurs ne jouent aucun rôle dans la marge de tête : la colonne garde
                // exactement la largeur déclarée même quand le contenu déborde de la fenêtre,
                // elle n'est jamais comprimée. Le retrait de la barre latérale se règle à la
                // racine de la scène (TranscriberApp), par l'alignement du cadre.
                .navigationSplitViewColumnWidth(min: 270, ideal: 280, max: 360)
        } detail: {
            detail
        }
        // Un seul importateur : deux `.fileImporter` empilés ici ne présentaient que le
        // dernier, et le bouton d'import de fichiers restait sans effet visible.
        .fileImporter(
            isPresented: Binding(
                get: { model.importTarget != nil },
                set: { if !$0 { model.importTarget = nil } }),
            allowedContentTypes: model.importTarget == .folders
                ? [.folder] : MediaFormats.contentTypes,
            allowsMultipleSelection: true
        ) { result in
            model.importTarget = nil
            if case .success(let urls) = result { model.importFiles(urls) }
        }
        .alert(item: $model.alert) { item in
            Alert(
                title: Text(item.title), message: Text(item.message),
                dismissButton: .default(Text("OK")))
        }
        .overlay(alignment: .top) {
            if let error = model.startupError {
                Text("Unable to start: \(error)")
                    .padding()
                    .background(.red.opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(.white)
                    .padding()
            }
        }
        .sheet(isPresented: $model.presentResumePrompt) { ResumePromptView() }
        .sheet(isPresented: $model.presentRecordingRecovery) { RecordingRecoveryView() }
        .sheet(isPresented: $model.presentStreamImport) { StreamImportSheet() }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.sidebarSelection {
        case .queue: QueueView()
        case .people: PeopleView()
        case .search: SearchView()
        case .recorder: RecorderView()
        case .library, .folder, .tag, .none: LibraryView()
        }
    }
}

/// Barre latérale : sections, dossiers imbriqués (ORG-02) et étiquettes (ORG-03).
struct SidebarView: View {

    @Environment(AppModel.self) private var model
    @State private var renamingFolder: Int64?
    @State private var draftName = ""
    @FocusState private var renameFieldFocused: Bool

    var body: some View {
        @Bindable var model = model

        List(selection: $model.sidebarSelection) {
            Section {
                Label("Library", systemImage: "waveform")
                    .badge(model.recordings.count)
                    .tag(AppModel.SidebarItem.library)
                Label("Record", systemImage: "record.circle")
                    // Sans ce reperage, une capture lancee puis quittee ne se signale
                    // nulle part : l'utilisateur croit avoir tout arrete.
                    .badge(model.isRecordingAnywhere ? Text("Recording") : nil)
                    .tag(AppModel.SidebarItem.recorder)
                Label("Queue", systemImage: "list.bullet.indent")
                    .badge(model.activeJobCount)
                    .tag(AppModel.SidebarItem.queue)
                Label("People", systemImage: "person.2")
                    .tag(AppModel.SidebarItem.people)
                Label("Search", systemImage: "magnifyingglass")
                    .tag(AppModel.SidebarItem.search)
            }

            Section("Folders") {
                OutlineGroup(model.folderTree, children: \.optionalChildren) { node in
                    folderRow(node)
                }
                Button {
                    model.createFolder()
                } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if !model.tags.isEmpty {
                Section("Tags") {
                    ForEach(model.tags, id: \.tag.id) { entry in
                        Label(entry.tag.name, systemImage: "tag")
                            .badge(entry.count)
                            .tag(AppModel.SidebarItem.tag(entry.tag.id ?? -1))
                            .contextMenu {
                                Button("Delete Tag", role: .destructive) {
                                    model.deleteTag(entry.tag.id)
                                }
                            }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 8) {
                OfflineBadge()
                HelpButton()
            }
            .padding(10)
        }
        .task { model.refreshOrganisation() }
    }

    @ViewBuilder
    private func folderRow(_ node: FolderNode) -> some View {
        Group {
            if renamingFolder == node.id {
                TextField("Name", text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .focused($renameFieldFocused)
                    .onSubmit { commitRename(node) }
                    // Cliquer ailleurs vaut validation, comme dans le Finder : perdre le nom
                    // saisi parce qu'on a cliqué à côté est la déception classique du
                    // renommage en place.
                    .onChange(of: renameFieldFocused) { _, focused in
                        if !focused, renamingFolder == node.id { commitRename(node) }
                    }
                    .onExitCommand { renamingFolder = nil }
                    .task { renameFieldFocused = true }
            } else {
                Label(node.name, systemImage: "folder")
                    .badge(node.recordingCount)
                    // En geste simultané : un TapGesture ordinaire capterait le clic avant la
                    // liste et le dossier ne se sélectionnerait plus.
                    .simultaneousGesture(
                        TapGesture(count: 2).onEnded { startRename(node) })
            }
        }
        .tag(AppModel.SidebarItem.folder(node.id))
        .contextMenu {
            Button("Rename") { startRename(node) }
            Button("New Subfolder") { model.createFolder(parentId: node.id) }
            Divider()
            Button("Delete", role: .destructive) { model.deleteFolder(node.id) }
        }
        .dropDestination(for: RecordingTransfer.self) { items, _ in
            model.move(recordingIds: droppedIds(items), toFolder: node.id)
            return true
        }
    }

    private func startRename(_ node: FolderNode) {
        draftName = node.name
        renamingFolder = node.id
    }

    private func commitRename(_ node: FolderNode) {
        model.renameFolder(node.id, to: draftName)
        renamingFolder = nil
    }

    /// Le lot voyage avec la ligne saisie : c'est la bibliothèque qui l'a figé au départ du
    /// glisser, la sélection n'est plus consultable ici.
    private func droppedIds(_ items: [RecordingTransfer]) -> [Int64] {
        var ids: [Int64] = []
        for item in items {
            for id in item.batch ?? [item.id] where !ids.contains(id) { ids.append(id) }
        }
        return ids
    }
}

/// Identifiant transporté lors d'un glisser-déposer d'enregistrement.
struct RecordingTransfer: Codable, Transferable {
    let id: Int64

    /// Lot auquel appartenait la ligne saisie, figé au début du glisser. La liste ramène la
    /// sélection à la seule ligne relâchée avant que le dépôt n'arrive : relire la sélection
    /// à ce moment-là ne rendrait qu'un fichier, et glisser une sélection de dix n'en
    /// rangerait qu'un. Facultatif pour qu'une charge écrite par une version antérieure se
    /// décode encore.
    var batch: [Int64]?

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .transcriberRecording)
    }
}

extension UTType {
    static let transcriberRecording = UTType(
        exportedAs: "com.boldhouse.transcriber.recording-reference")
}

/// PRI-06 · Rappel visible que rien ne sort de la machine.
struct OfflineBadge: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.shield")
            VStack(alignment: .leading, spacing: 1) {
                Text("On-Device Processing").font(.caption).bold()
                Text("No data leaves your Mac")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("On-device processing, no data leaves your Mac")
    }
}

/// AID-01 · Accès à l'aide depuis la barre latérale, pour ceux qui ne pensent pas au menu Aide.
struct HelpButton: View {

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            openWindow(id: HelpWindow.id)
        } label: {
            Image(systemName: "questionmark.circle")
                .imageScale(.large)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Open Transcriber Help")
        .accessibilityLabel("Open Transcriber Help")
    }
}

/// Proposition de reprise après une interruption brutale (critère d'acceptation 8).
struct ResumePromptView: View {

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Processing Interrupted", systemImage: "arrow.clockwise.circle")
                .font(.title3.bold())
            Text(
                "Files still being processed when the app last closed: \(model.interruptedRecordings.count). The work already done has been kept."
            )
            .fixedSize(horizontal: false, vertical: true)

            ForEach(model.interruptedRecordings) { recording in
                HStack {
                    Image(systemName: "doc.text")
                    Text(recording.title)
                    Spacer()
                    Text(stageLabel(recording.stage)).foregroundStyle(.secondary).font(.callout)
                }
            }

            HStack {
                Button("Ignore") {
                    model.finishResumePrompt()
                    dismiss()
                }
                Spacer()
                Button("Resume") {
                    model.enqueueAll(model.interruptedRecordings)
                    model.finishResumePrompt()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    private func stageLabel(_ stage: ProcessingStage) -> String {
        switch stage {
        case .imported: return String(localized: "Imported")
        case .normalized: return String(localized: "Audio extracted")
        case .diarized: return String(localized: "Diarization done")
        case .transcribed: return String(localized: "Transcription done")
        case .merged, .completed: return String(localized: "Finished")
        }
    }
}

/// IMP-09 · Import depuis une adresse en ligne, si un téléchargeur est installé.
struct StreamImportSheet: View {

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var task: Task<Void, Never>?
    @State private var progress: StreamImporter.Progress?
    @State private var message: String?

    private var isWorking: Bool { task != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import from a URL").font(.title3.bold())

            if !model.settings.allowStreamImport {
                // Le reglage nomme est la seule cause du blocage : le dire, plutot que de
                // laisser un bouton inerte sans explication.
                Label(
                    String(localized: "Import from a URL is turned off in Settings ▸ Automation."),
                    systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(
                    "The audio is fetched by yt-dlp, installed on your Mac. Transcription stays entirely on-device."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                if model.downloader != nil {
                    TextField("https://…", text: $address)
                        .textFieldStyle(.roundedBorder)
                        .disabled(isWorking)
                        .onSubmit { start() }
                }

                // L'état du téléchargeur est montré ici, et pas seulement dans les réglages :
                // l'échec se rencontre à cet endroit, et sa cause la plus fréquente est l'âge
                // du binaire, que rien n'annonçait avant de buter dessus.
                if model.downloader == nil || model.downloader?.isStale() == true
                    || model.downloaderInstall != nil
                {
                    DownloaderStatusView(compact: model.downloader == nil)
                }
            }

            if let progress {
                // Sans part connue, une barre à zéro laisserait croire que rien n'avance :
                // c'est l'indicateur indéterminé qui dit « en cours, sans savoir combien ».
                Group {
                    if let fraction = progress.fraction {
                        ProgressView(value: fraction, total: 1) {
                            Text(Self.label(for: progress))
                        }
                    } else {
                        ProgressView { Text(Self.label(for: progress)) }
                            .progressViewStyle(.linear)
                    }
                }
                .font(.caption)
            }

            if let message {
                Text(message).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            HStack {
                Button("Close") { dismiss() }
                Spacer()
                if isWorking {
                    Button("Cancel") { cancel() }
                }
                Button("Import") { start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        !model.settings.allowStreamImport || model.downloader == nil
                            || address.isEmpty || isWorking)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onDisappear { cancel() }
    }

    static func label(for progress: StreamImporter.Progress) -> String {
        switch progress.stage {
        case .preparing: return String(localized: "Contacting the site…")
        case .downloading: return String(localized: "Downloading the audio…")
        case .converting: return String(localized: "Extracting the audio track…")
        }
    }

    private func start() {
        guard !address.isEmpty, !isWorking, model.downloader != nil else { return }
        message = nil
        progress = StreamImporter.Progress(stage: .preparing)
        let importer = model.streamImporter
        let directory = model.workspace.recordingsDirectory
        let address = address
        task = Task {
            do {
                let url = try await importer.download(address, into: directory) { step in
                    Task { @MainActor in progress = step }
                }
                model.importFiles([url])
                task = nil
                dismiss()
            } catch is CancellationError {
                task = nil
                progress = nil
            } catch {
                message = error.localizedDescription
                task = nil
                progress = nil
                // Un échec vient souvent d'un téléchargeur dépassé : relever son état remonte
                // l'avertissement d'âge à côté du message, au lieu de le laisser deviner.
                model.refreshDownloader()
            }
        }
    }

    private func cancel() {
        task?.cancel()
        task = nil
        progress = nil
    }
}

/// Enregistrements retrouvés après un plantage, une coupure ou un ⌘Q pendant une capture.
///
/// L'audio est intact sur le disque : seul l'en-tête du fichier était faux, et il vient
/// d'être réparé. Les toutes dernières secondes peuvent manquer, ce que le texte annonce
/// plutôt que de promettre une restitution parfaite.
struct RecordingRecoveryView: View {

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Recording Recovered", systemImage: "waveform.badge.exclamationmark")
                .font(.title3.bold())
            Text(
                "Transcriber closed while recording. The audio was found on disk and repaired; the last few seconds may be missing."
            )
            .fixedSize(horizontal: false, vertical: true)

            ForEach(model.pendingRecoveries) { pending in
                HStack {
                    Image(systemName: pending.marker.hasSystemAudio ? "speaker.wave.2" : "mic")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pending.audioURL.deletingPathExtension().lastPathComponent)
                        Text(pending.marker.startedAt, style: .date)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(durationLabel(pending.duration))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            HStack {
                Button("Delete", role: .destructive) {
                    for pending in model.pendingRecoveries { model.discardRecovery(pending) }
                    dismiss()
                }
                Spacer()
                Button("Add to Library") {
                    for pending in model.pendingRecoveries { model.restoreRecording(pending) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    private func durationLabel(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
