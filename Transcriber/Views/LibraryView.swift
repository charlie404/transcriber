import SwiftUI
import TranscriberCore
import UniformTypeIdentifiers

/// Bibliothèque : liste des fichiers traités, avec tri, filtres et zone de dépôt (ORG-01).
struct LibraryView: View {

    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var isTargeted = false
    @State private var taggingTargets: [Int64] = []
    @State private var newTagName = ""
    /// Enregistrements que la confirmation de suppression s'apprête à effacer.
    @State private var deletionTargets: [Int64] = []
    @State private var filter: StatusFilter = .all
    @State private var sortOrder: [KeyPathComparator<Recording>] = [
        .init(\.effectiveDate, order: .reverse)
    ]
    /// Trier par date d'enregistrement plutôt que par date d'import : une bibliothèque
    /// remplie en une soirée n'a sinon qu'une seule date, celle de la soirée.
    @State private var sortByRecordedDate = true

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
                        .frame(minWidth: 240, idealWidth: 340, maxWidth: 520, maxHeight: .infinity)
                    detail
                        .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Sort By", selection: $sortByRecordedDate) {
                        Text("Recording Date").tag(true)
                        Text("Import Date").tag(false)
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
                .help("Choose which date orders the list")
                .onChange(of: sortByRecordedDate) { _, byRecorded in
                    sortOrder = [
                        byRecorded
                            ? KeyPathComparator(\Recording.effectiveDate, order: .reverse)
                            : KeyPathComparator(\Recording.importedAt, order: .reverse)
                    ]
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.importTarget = .files
                } label: {
                    Label("Import", systemImage: "plus")
                }
                .help("Import audio or video files")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.importTarget = .folders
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
                .disabled(!model.settings.allowStreamImport)
                .help(
                    model.settings.allowStreamImport
                        ? String(localized: "Get the audio from an online page")
                        : String(localized: "Turn on Allow Import from a URL in Settings ▸ Automation"))
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            handleDrop(providers)
        }
        .sheet(isPresented: Binding(
            get: { !taggingTargets.isEmpty },
            set: { if !$0 { taggingTargets = [] } })
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Text("New Tag").font(.headline)
                if taggingTargets.count > 1 {
                    Text("\(taggingTargets.count) files selected")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                TextField("Name", text: $newTagName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { confirmNewTag() }
                HStack {
                    Button("Cancel") { taggingTargets = [] }
                    Spacer()
                    Button("Add") { confirmNewTag() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 320)
        }
        .confirmationDialog(
            deletionTargets.count == 1
                ? Text("Delete this file permanently?")
                : Text("Delete \(deletionTargets.count) files permanently?"),
            isPresented: Binding(
                get: { !deletionTargets.isEmpty },
                set: { if !$0 { deletionTargets = [] } })
        ) {
            Button("Delete Permanently", role: .destructive) {
                model.delete(recordingIds: deletionTargets)
                deletionTargets = []
            }
            Button("Cancel", role: .cancel) { deletionTargets = [] }
        } message: {
            Text(
                "The audio and the transcript are erased from your Mac for good. This cannot be undone."
            )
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

            List(selection: $model.selectedRecordingIds) {
                ForEach(filtered) { recording in
                    RecordingRow(
                        recording: recording, job: model.job(for: recording.id ?? -1),
                        tags: model.tags(of: recording.id ?? -1))
                        .tag(recording.id ?? -1)
                        .itemProvider { dragItem(for: recording) }
                        .contextMenu { contextMenu(for: recording) }
                }
            }
            .listStyle(.inset)
            .frame(maxHeight: .infinity)
            // ⌫ passe par la chaîne de réponse, ⌦ n'y arrive pas : les deux touches sont
            // demandées, il faut donc les deux mécanismes.
            .onDeleteCommand { askDeletion(of: Array(model.selectedRecordingIds)) }
            .onKeyPress(.deleteForward) {
                guard !model.selectedRecordingIds.isEmpty else { return .ignored }
                askDeletion(of: Array(model.selectedRecordingIds))
                return .handled
            }
            // Un changement de dossier ou de filtre laisserait dans la sélection des lignes
            // devenues invisibles : le compteur mentirait, et une suppression emporterait des
            // fichiers que l'utilisateur ne voit plus.
            .onChange(of: filter) { _, _ in pruneSelection() }
            .onChange(of: model.sidebarSelection) { _, _ in pruneSelection() }
        }
        .frame(maxHeight: .infinity)
    }

    /// L'état vide reste monté et la sélection se **superpose**, elle ne le remplace pas.
    ///
    /// Remplacer le sous-arbre du second volet d'un `HSplitView` logé dans la colonne de
    /// détail d'un `NavigationSplitView` fait rejouer la répartition du diviseur, et la
    /// colonne de gauche retombe alors sur son `minWidth`. Mesuré sur l'application : 520
    /// points au lancement, 240 dès le premier clic, et ni la désélection, ni le masquage
    /// de l'inspecteur, ni un glissement du diviseur ne la rétablissent.
    private var detail: some View {
        ContentUnavailableView(
            "No File Selected", systemImage: "waveform",
            description: Text("Choose a recording to open it.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(hasDetailSelection ? 0 : 1)
        .accessibilityHidden(hasDetailSelection)
        .overlay { selectedDetail }
    }

    private var hasDetailSelection: Bool {
        if model.selectedRecordingIds.count > 1 { return true }
        if let id = model.selection { return model.recording(id: id) != nil }
        return false
    }

    @ViewBuilder
    private var selectedDetail: some View {
        if model.selectedRecordingIds.count > 1 {
            MultipleSelectionView(
                recordings: model.selectedRecordings,
                onTag: { taggingTargets = Array(model.selectedRecordingIds) },
                onDelete: { askDeletion(of: Array(model.selectedRecordingIds)) })
        } else if let id = model.selection, model.recording(id: id) != nil {
            RecordingDetailView(recordingId: id)
        }
    }

    /// `itemProvider`, ni `onDrag` ni `draggable` : les deux autres posent sur la rangée un
    /// geste qui avale le clic, `draggable` celui tenu avec Maj ou Commande, `onDrag` le clic
    /// simple. La zone morte de `onDrag` épouse le contenu dessiné, donc les textes : mesurée
    /// en balayant une rangée de 520 points par pas de 20, elle couvrait le titre et la ligne
    /// « durée · format · date · langue », et laissait passer l'icône et le vide à droite. Un
    /// clic au milieu d'une rangée tombant souvent sur ce vide, le défaut paraissait
    /// intermittent alors qu'il ne l'est pas. `itemProvider` laisse la liste gérer elle-même
    /// la souris et ne fait que lui fournir la charge à glisser : clic simple, ⌘-clic, ⇧-clic
    /// et glisser d'un lot fonctionnent tous depuis le texte.
    private func dragItem(for recording: Recording) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(
            forTypeIdentifier: UTType.transcriberRecording.identifier, visibility: .all
        ) { completion in
            let payload = try? JSONEncoder().encode(
                RecordingTransfer(id: recording.id ?? -1, batch: targets(for: recording)))
            completion(payload, nil)
            return nil
        }
        return provider
    }

    /// Cibles d'une action lancée depuis une ligne : toute la sélection si la ligne en fait
    /// partie, sinon cette seule ligne (convention macOS, voir `RecordingSelection`).
    private func targets(for recording: Recording) -> [Int64] {
        RecordingSelection.targets(
            clicked: recording.id ?? -1, selection: model.selectedRecordingIds,
            visibleOrder: filtered.compactMap(\.id))
    }

    private func askDeletion(of ids: [Int64]) {
        guard !ids.isEmpty else { return }
        deletionTargets = RecordingSelection.ordered(
            Set(ids), following: filtered.compactMap(\.id))
    }

    private func confirmNewTag() {
        model.addTag(named: newTagName, to: taggingTargets)
        newTagName = ""
        taggingTargets = []
    }

    private func pruneSelection() {
        model.selectedRecordingIds = RecordingSelection.pruned(
            model.selectedRecordingIds, keeping: filtered.compactMap(\.id))
    }

    @ViewBuilder
    private func contextMenu(for recording: Recording) -> some View {
        let ids = targets(for: recording)
        let batch = ids.count > 1

        if batch {
            // Rappel de la portée du geste : sans lui, rien ne distingue un menu qui va
            // supprimer un fichier d'un menu qui va en supprimer douze.
            Text("\(ids.count) files selected")
            Divider()
        }

        Button("Transcribe") { model.enqueue(recordingIds: ids) }
        Menu("Move To") {
            Button("No Folder") { model.move(recordingIds: ids, toFolder: nil) }
            ForEach(model.folderTree) { node in
                Button(node.name) { model.move(recordingIds: ids, toFolder: node.id) }
            }
        }
        Menu("Tag") {
            ForEach(model.tags, id: \.tag.id) { entry in
                Button(entry.tag.name) { model.addTag(named: entry.tag.name, to: ids) }
            }
            Divider()
            Button("New Tag…") { taggingTargets = ids }
        }
        if ids.contains(where: { model.recording(id: $0)?.status == .processing }) {
            Button("Cancel") { model.cancel(recordingIds: ids) }
        }
        Divider()
        if !batch {
            Button("Open in a Window") { openWindow(value: recording.id ?? -1) }
        }
        Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting(
                ids.compactMap { model.recording(id: $0)?.sourceURL })
        }
        Button("Delete Audio, Keep Text") { model.discardAudio(recordingIds: ids) }
        Divider()
        Button("Delete Permanently", role: .destructive) { askDeletion(of: ids) }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        // Les rappels de loadObject arrivent sur des files quelconques : déposer plusieurs
        // fichiers d'un coup les fait se croiser sur le même tableau. L'accumulation doit
        // donc etre sérialisée, sans quoi le dépôt en perd, ou plante.
        let collected = DroppedURLs()
        let group = DispatchGroup()
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { collected.append(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let urls = collected.all()
            guard !urls.isEmpty else { return }
            model.importFiles(urls)
        }
        return true
    }
}

/// Accumulateur des adresses d'un glisser-déposer, écrit depuis plusieurs files.
private final class DroppedURLs: @unchecked Sendable {

    private let lock = NSLock()
    private var urls: [URL] = []

    func append(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        urls.append(url)
    }

    func all() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }
}

/// Volet de détail quand plusieurs fichiers sont sélectionnés : ouvrir l'un d'eux au hasard
/// n'aurait pas de sens, mais laisser le volet vide priverait la sélection de toute action
/// visible pour qui n'ouvre jamais un menu contextuel.
struct MultipleSelectionView: View {

    @Environment(AppModel.self) private var model

    let recordings: [Recording]
    let onTag: () -> Void
    let onDelete: () -> Void

    private var ids: [Int64] { recordings.compactMap(\.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(recordings.count) files selected")
                    .font(.title2.bold())
                Text(
                    "Total length: \(TranscriptExporter.timecode(recordings.reduce(0) { $0 + $1.duration }, includeMilliseconds: false))"
                )
                .foregroundStyle(.secondary)
            }

            Divider()

            HStack(spacing: 10) {
                Button("Transcribe") { model.enqueue(recordingIds: ids) }
                Menu("Move To") {
                    Button("No Folder") { model.move(recordingIds: ids, toFolder: nil) }
                    ForEach(model.folderTree) { node in
                        Button(node.name) { model.move(recordingIds: ids, toFolder: node.id) }
                    }
                }
                .fixedSize()
                Menu("Tag") {
                    ForEach(model.tags, id: \.tag.id) { entry in
                        Button(entry.tag.name) { model.addTag(named: entry.tag.name, to: ids) }
                    }
                    Divider()
                    Button("New Tag…", action: onTag)
                }
                .fixedSize()
                Spacer()
            }

            HStack(spacing: 10) {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting(recordings.map(\.sourceURL))
                }
                Button("Delete Audio, Keep Text") { model.discardAudio(recordingIds: ids) }
                Button("Delete Permanently", role: .destructive, action: onDelete)
                Spacer()
            }

            Divider()

            List(recordings) { recording in
                HStack(spacing: 8) {
                    Image(systemName: recording.mediaKind == .video ? "film" : "waveform")
                        .foregroundStyle(.secondary)
                    Text(recording.title).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(
                        TranscriptExporter.timecode(
                            recording.duration, includeMilliseconds: false)
                    )
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                }
            }
            .listStyle(.inset)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Ligne d'un enregistrement, avec sa progression par étape.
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
                        Text(verbatim: "·")
                        Text(recording.effectiveDate, format: .dateTime.day().month().year())
                            .help(
                                recording.recordedAt == nil
                                    ? String(localized: "Import date")
                                    : String(localized: "Recording date"))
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
        case .noSpeech:
            Image(systemName: "waveform.slash").foregroundStyle(.secondary)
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
            Button("Choose Files…") { model.importTarget = .files }
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
    }
}
