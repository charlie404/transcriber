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
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
        } detail: {
            detail
        }
        .fileImporter(
            isPresented: $model.presentImporter,
            allowedContentTypes: MediaFormats.contentTypes,
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result { model.importFiles(urls) }
        }
        .fileImporter(
            isPresented: $model.presentFolderImporter,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: true
        ) { result in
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

    var body: some View {
        @Bindable var model = model

        List(selection: $model.sidebarSelection) {
            Section {
                Label("Library", systemImage: "waveform")
                    .badge(model.recordings.count)
                    .tag(AppModel.SidebarItem.library)
                Label("Record", systemImage: "record.circle")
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
            OfflineBadge().padding(10)
        }
        .task { model.refreshOrganisation() }
    }

    @ViewBuilder
    private func folderRow(_ node: FolderNode) -> some View {
        Group {
            if renamingFolder == node.id {
                TextField("Name", text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        model.renameFolder(node.id, to: draftName)
                        renamingFolder = nil
                    }
            } else {
                Label(node.name, systemImage: "folder")
                    .badge(node.recordingCount)
            }
        }
        .tag(AppModel.SidebarItem.folder(node.id))
        .contextMenu {
            Button("Rename") {
                draftName = node.name
                renamingFolder = node.id
            }
            Button("New Subfolder") { model.createFolder(parentId: node.id) }
            Divider()
            Button("Delete", role: .destructive) { model.deleteFolder(node.id) }
        }
        .dropDestination(for: RecordingTransfer.self) { items, _ in
            model.move(recordingIds: items.map(\.id), toFolder: node.id)
            return true
        }
    }
}

/// Identifiant transporté lors d'un glisser-déposer d'enregistrement.
struct RecordingTransfer: Codable, Transferable {
    let id: Int64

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
                    model.interruptedRecordings = []
                    dismiss()
                }
                Spacer()
                Button("Resume") {
                    model.enqueueAll(model.interruptedRecordings)
                    model.interruptedRecordings = []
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

/// IMP-09 · Import depuis une adresse en ligne, si l'utilisateur a installé yt-dlp.
struct StreamImportSheet: View {

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var isWorking = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import from a URL").font(.title3.bold())

            if StreamImporter.isAvailable {
                Text(
                    "The audio is fetched by yt-dlp, installed on your Mac. Transcription stays entirely on-device."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                TextField("https://…", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isWorking)
            } else {
                Label(StreamImporter.installationHint, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let message {
                Text(message).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Close") { dismiss() }
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
                Button("Import") { start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!StreamImporter.isAvailable || address.isEmpty || isWorking)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func start() {
        isWorking = true
        message = nil
        Task {
            do {
                let url = try await StreamImporter().download(
                    address, into: model.workspace.recordingsDirectory)
                model.importFiles([url])
                dismiss()
            } catch {
                message = error.localizedDescription
            }
            isWorking = false
        }
    }
}
