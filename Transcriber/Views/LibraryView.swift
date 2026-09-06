import SwiftUI
import TranscriberCore
import UniformTypeIdentifiers

/// Bibliothèque : liste des fichiers traités, avec tri, filtres et zone de dépôt (ORG-01).
struct LibraryView: View {

    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var isTargeted = false
    @State private var taggingRecordingId: Int64?
    @State private var newTagName = ""
    @State private var filter: StatusFilter = .all
    @State private var sortOrder: [KeyPathComparator<Recording>] = [
        .init(\.importedAt, order: .reverse)
    ]

    enum StatusFilter: String, CaseIterable, Identifiable {
        case all, pending, processing, done, failed
        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: return String(localized: "All")
            case .pending: return String(localized: "Pending")
            case .processing: return String(
                localized: "library.filter.processing", defaultValue: "Processing",
                comment: "Library status filter, segmented control: shows only the files currently being processed. This one IS a state. Keep it short, the control is narrow.")
            case .done: return String(localized: "Done")
            case .failed: return String(localized: "Failed")
            }
        }
    }

    private var filtered: [Recording] {
        let visible = model.visibleRecordings
        let base: [Recording]
        switch filter {
        case .all: base = visible
        case .pending: base = visible.filter { $0.status == .pending }
        case .processing: base = visible.filter { $0.status == .processing }
        case .done: base = visible.filter { $0.status == .done }
        case .failed: base = visible.filter { $0.status == .failed || $0.status == .cancelled }
        }
        return base.sorted(using: sortOrder)
    }

    var body: some View {
        @Bindable var model = model

        Group {
            if model.recordings.isEmpty {
                EmptyLibraryView(isTargeted: isTargeted)
            } else {
                HSplitView {
                    recordingList
                        .frame(minWidth: 320, idealWidth: 380, maxWidth: 520, maxHeight: .infinity)
                    if let id = model.selection, model.recording(id: id) != nil {
                        RecordingDetailView(recordingId: id)
                            .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView(
                            "No File Selected", systemImage: "waveform",
                            description: Text("Choose a recording to open it."))
                        .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.presentImporter = true
                } label: {
                    Label("Import", systemImage: "plus")
                }
                .help("Import audio or video files")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.presentFolderImporter = true
                } label: {
                    Label("Import Folder", systemImage: "folder.badge.plus")
                }
                .help("Import a whole folder, including its subfolders")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.presentStreamImport = true
                } label: {
                    Label("Import from a URL", systemImage: "link")
                }
                .help("Get the audio from an online page")
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            handleDrop(providers)
        }
        .sheet(item: Binding(
            get: { taggingRecordingId.map { IdentifiedInt64(value: $0) } },
            set: { taggingRecordingId = $0?.value })
        ) { item in
            VStack(alignment: .leading, spacing: 12) {
                Text("New Tag").font(.headline)
                TextField("Name", text: $newTagName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        model.addTag(named: newTagName, to: item.value)
                        newTagName = ""
                        taggingRecordingId = nil
                    }
                HStack {
                    Button("Cancel") { taggingRecordingId = nil }
                    Spacer()
                    Button("Add") {
                        model.addTag(named: newTagName, to: item.value)
                        newTagName = ""
                        taggingRecordingId = nil
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 320)
        }
        .overlay {
            if isTargeted, !model.recordings.isEmpty {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }

    private var recordingList: some View {
        @Bindable var model = model

        return VStack(spacing: 0) {
            // Le segmenté ne tient pas dans une colonne étroite : on retombe alors sur un
            // menu, plutôt que de laisser les libellés se faire rogner.
            ViewThatFits(in: .horizontal) {
                Picker("Filter", selection: $filter) {
                    ForEach(StatusFilter.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Picker("Filter", selection: $filter) {
                    ForEach(StatusFilter.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(8)

            List(selection: $model.selection) {
                ForEach(filtered) { recording in
                    RecordingRow(
                        recording: recording, job: model.job(for: recording.id ?? -1),
                        tags: model.tags(of: recording.id ?? -1))
                        .tag(recording.id ?? -1)
                        .draggable(RecordingTransfer(id: recording.id ?? -1))
                        .contextMenu { contextMenu(for: recording) }
                }
            }
            .listStyle(.inset)
            .frame(maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private func contextMenu(for recording: Recording) -> some View {
        Button("Transcribe") { model.enqueue(recording) }
        Menu("Move To") {
            Button("No Folder") {
                model.move(recordingIds: [recording.id ?? -1], toFolder: nil)
            }
            ForEach(model.folderTree) { node in
                Button(node.name) {
                    model.move(recordingIds: [recording.id ?? -1], toFolder: node.id)
                }
            }
        }
        Menu("Tag") {
            ForEach(model.tags, id: \.tag.id) { entry in
                Button(entry.tag.name) {
                    model.addTag(named: entry.tag.name, to: recording.id ?? -1)
                }
            }
            Divider()
            Button("New Tag…") { taggingRecordingId = recording.id }
        }
        if recording.status == .processing {
            Button("Cancel") { model.cancel(recording.id ?? -1) }
        }
        Divider()
        Button("Open in a Window") { openWindow(value: recording.id ?? -1) }
        Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([recording.sourceURL])
        }
        Button("Delete Audio, Keep Text") {
            model.discardAudio(recordingId: recording.id ?? -1)
        }
        Divider()
        Button("Delete Permanently", role: .destructive) {
            model.delete(recordingIds: [recording.id ?? -1])
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var urls: [URL] = []
        let group = DispatchGroup()
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { urls.append(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            guard !urls.isEmpty else { return }
            model.importFiles(urls)
        }
        return true
    }
}

/// Ligne d'un enregistrement, avec sa progression par étape.
struct IdentifiedInt64: Identifiable {
    let value: Int64
    var id: Int64 { value }
}

struct RecordingRow: View {

    let recording: Recording
    let job: JobItem?
    var tags: [Tag] = []

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: recording.mediaKind == .video ? "film" : "waveform")
                .foregroundStyle(.secondary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 3) {
                Text(recording.title)
                    .lineLimit(1)
                    // Le milieu d'un nom de fichier est le moins informatif : on garde le
                    // debut et la fin plutot que de couper la fin.
                    .truncationMode(.middle)
                    .help(recording.title)

                if case .running(let progress) = job?.state {
                    // Pendant le traitement, l'avancement remplace les metadonnees : la
                    // rangee garde une hauteur stable et rien n'est tronque.
                    ProgressView(value: progress.overall)
                        .progressViewStyle(.linear)
                    HStack(spacing: 6) {
                        Text(stepLabel(progress.step))
                        Spacer()
                        Text("\(Int(progress.overall * 100))%").monospacedDigit()
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 6) {
                        Text(
                            TranscriptExporter.timecode(
                                recording.duration, includeMilliseconds: false))
                        Text(verbatim: "·")
                        Text(recording.fileFormat.uppercased())
                        if let language = recording.language {
                            Text(verbatim: "·")
                            Text(LanguageDetector.displayName(for: language))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    if !tags.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(tags) { tag in
                                Text(tag.name)
                                    .font(.caption2)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(.quaternary, in: Capsule())
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            statusBadge
        }
        .padding(.vertical, 4)
        // Sans cela, la rangee conserve la hauteur mesuree avant l'apparition de la barre
        // de progression, et le libelle d'etape se retrouve coupe.
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(recording.title)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch recording.status {
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                .help(recording.errorMessage ?? "")
        case .processing:
            ProgressView().controlSize(.small)
        case .cancelled:
            Image(systemName: "slash.circle").foregroundStyle(.secondary)
        case .pending:
            Image(systemName: "clock").foregroundStyle(.secondary)
        }
    }

    private func stepLabel(_ step: PipelineProgress.Step) -> String {
        switch step {
        case .preparing: return String(localized: "Preparing")
        case .extracting: return String(localized: "Extracting Audio")
        case .diarizing: return String(localized: "Diarizing")
        case .transcribing: return String(localized: "Transcribing")
        case .merging: return String(localized: "Merging")
        case .finishing: return String(localized: "Finishing")
        }
    }
}

struct EmptyLibraryView: View {

    let isTargeted: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "waveform.badge.plus")
                .font(.system(size: 56))
                .foregroundStyle(.tertiary)
            Text("Drop your audio or video files here")
                .font(.title2.weight(.medium))
            Text(
                "Everything is processed on your Mac: no account, no uploads, no time limit."
            )
            .foregroundStyle(.secondary)
            Button("Choose Files…") { model.presentImporter = true }
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
    }
}
