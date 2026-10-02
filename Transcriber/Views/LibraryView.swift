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
    /// Enregistrements dont la confirmation s'apprête à retirer l'audio.
    @State private var audioTargets: [Int64] = []
    /// Retranscription en attente de confirmation, avec ce qu'elle remplacerait.
    @State private var retranscription: RetranscriptionRequest?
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
                    // La liste cède la place au détail, qui a besoin du texte et de
                    // l'inspecteur côte à côte : à la largeur minimale de la fenêtre, les deux
                    // volets partagés à parts égales rognaient le titre et l'inspecteur. Le
                    // plancher du détail fait reculer le diviseur ; celui de la liste reste
                    // assez large pour un titre et le filtre replié en menu.
                    recordingList
                        .frame(minWidth: 240, idealWidth: 300, maxWidth: 420, maxHeight: .infinity)
                    detail
                        .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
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
                // Sans bibliothèque ouverte, ou pendant son déplacement, l'import n'aurait
                // nulle part où écrire.
                .disabled(!model.isLibraryAvailable)
                .help("Import audio or video files")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.importTarget = .folders
                } label: {
                    Label("Import Folder", systemImage: "folder.badge.plus")
                }
                .disabled(!model.isLibraryAvailable)
                .help("Import a whole folder, including its subfolders")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.presentStreamImport = true
                } label: {
                    Label("Import from a URL", systemImage: "link")
                }
                .disabled(!model.settings.allowStreamImport || !model.isLibraryAvailable)
                .help(
                    model.settings.allowStreamImport
                        ? String(localized: "Get the audio from an online page")
                        : String(localized: "Turn on Allow Import from a URL in Settings ▸ Automation"))
            }
        }
        // Aucun type accepté tant que la bibliothèque n'est pas disponible : la zone ne
        // s'allume pas, et le Finder montre que le dépôt est refusé.
        .onDrop(of: model.isLibraryAvailable ? [.fileURL] : [], isTargeted: $isTargeted) {
            providers in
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
            Text(LibraryConfirmations.deletionMessage(
                ownership: model.audioOwnership(of: deletionTargets),
                single: deletionTargets.count == 1
                    ? model.recording(id: deletionTargets.first) : nil))
        }
        // Chaque confirmation a son porteur : plusieurs présentations du même genre posées
        // sur une seule vue peuvent s'annuler en silence, comme deux `.fileImporter`.
        .background { audioConfirmation }
        .background { retranscriptionConfirmation }
        .overlay {
            if isTargeted, !model.recordings.isEmpty {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }

    private var audioConfirmation: some View {
        Color.clear
            .confirmationDialog(
                audioTargets.count == 1
                    ? Text("Delete the audio of “\(model.recording(id: audioTargets.first)?.title ?? "")”?")
                    : Text("Delete the audio of \(audioTargets.count) files?"),
                isPresented: Binding(
                    get: { !audioTargets.isEmpty },
                    set: { if !$0 { audioTargets = [] } })
            ) {
                let ownership = model.audioOwnership(of: audioTargets)
                Button("Delete Audio Copies", role: .destructive) {
                    model.deleteAudioKeepingText(
                        recordingIds: audioTargets, includingCapturedOriginals: false)
                    audioTargets = []
                }
                if !ownership.captured.isEmpty {
                    Button("Also Delete Recorded or Downloaded Files", role: .destructive) {
                        model.deleteAudioKeepingText(
                            recordingIds: audioTargets, includingCapturedOriginals: true)
                        audioTargets = []
                    }
                }
                Button("Cancel", role: .cancel) { audioTargets = [] }
            } message: {
                Text(LibraryConfirmations.audioMessage(
                    ownership: model.audioOwnership(of: audioTargets),
                    single: audioTargets.count == 1))
            }
    }

    private var retranscriptionConfirmation: some View {
        Color.clear
            .confirmationDialog(
                retranscription?.title ?? "",
                isPresented: Binding(
                    get: { retranscription != nil },
                    set: { if !$0 { retranscription = nil } })
            ) {
                Button(retranscription?.confirmLabel ?? "", role: .destructive) {
                    if let request = retranscription { perform(request) }
                    retranscription = nil
                }
                Button("Cancel", role: .cancel) { retranscription = nil }
            } message: {
                Text(retranscription?.message ?? "")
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
                actions: actions)
        } else if let id = model.selection, model.recording(id: id) != nil {
            RecordingDetailView(recordingId: id)
        }
    }

    /// Gestes communs au menu contextuel et au volet de sélection multiple.
    private var actions: SelectionActions {
        SelectionActions(
            newTag: { taggingTargets = $0 },
            delete: { askDeletion(of: $0) },
            deleteAudio: { audioTargets = $0 },
            transcribe: { askTranscription(of: $0, again: false) },
            transcribeAgain: { askTranscription(of: $0, again: true) })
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
    ///
    /// La charge est encodée ici, sur le fil principal, au début du glisser. Le gestionnaire
    /// de `registerDataRepresentation` est appelé sur le fil qui demande la donnée : y lire la
    /// sélection et la liste, que l'observation de la base réassigne sur le fil principal,
    /// était une course, et le lot n'était figé qu'à la lecture de la charge.
    private func dragItem(for recording: Recording) -> NSItemProvider {
        let payload = try? JSONEncoder().encode(
            RecordingTransfer(id: recording.id ?? -1, batch: targets(for: recording)))
        let provider = NSItemProvider()
        provider.registerDataRepresentation(
            forTypeIdentifier: UTType.transcriberRecording.identifier, visibility: .all
        ) { completion in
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

    /// Une transcription sans correction à perdre part tout de suite ; celle qui en
    /// remplacerait se confirme, chiffres à l'appui. La règle est celle du volet de détail
    /// (`ReprocessRules`), additionnée sur le lot : le registre des corrections décide, pas
    /// le statut.
    ///
    /// « Transcrire » passe aussi par là : une retranscription qui échoue laisse en place le
    /// document corrigé, avec le statut « échec », et le fichier compte alors parmi les non
    /// terminés. Ne peser que les fichiers terminés remplaçait ces corrections sans un mot.
    private func askTranscription(of ids: [Int64], again: Bool) {
        let batch = model.transcriptionBatch(for: ids)
        let targets = again ? batch.alreadyTranscribed : batch.toTranscribe
        guard !targets.isEmpty else { return }
        let edits = model.editsToConfirm(of: targets)
        let request = RetranscriptionRequest(ids: targets, edits: edits, again: again)
        if ReprocessRules.needsConfirmation(edits) {
            retranscription = request
        } else {
            perform(request)
        }
    }

    /// « Transcrire » repasse par le tri du modèle (`enqueue(recordingIds:)`) : un fichier
    /// terminé entre la question et le clic n'est pas retraité sans confirmation.
    /// « Transcrire à nouveau » retraite exactement les fichiers confirmés.
    private func perform(_ request: RetranscriptionRequest) {
        if request.again {
            model.retranscribe(recordingIds: request.ids)
        } else {
            model.enqueue(recordingIds: request.ids)
        }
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

        TranscribeMenuItems(ids: ids, actions: actions)
        Menu("Move To") {
            MoveToMenuItems(ids: ids)
        }
        Menu("Tag") {
            TagMenuItems(ids: ids, onNewTag: { taggingTargets = ids })
        }
        if ids.contains(where: { model.recording(id: $0)?.status == .processing }) {
            Button("Cancel") { model.cancel(recordingIds: ids) }
        }
        // Le message de la rangée n'est pas sélectionnable, sans quoi il avalerait le clic de
        // sélection : la copie passe par ici.
        if !batch, recording.status == .failed, let message = recording.errorMessage {
            Button("Copy Error Message") { FailureLine.copy(message) }
        }
        Divider()
        if !batch {
            Button("Open in a Window") { openWindow(value: recording.id ?? -1) }
        }
        Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting(
                ids.compactMap { model.recording(id: $0)?.sourceURL })
        }
        Button("Delete Audio, Keep Text…") { audioTargets = ids }
        Divider()
        Button("Delete Permanently", role: .destructive) { askDeletion(of: ids) }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard model.isLibraryAvailable else { return false }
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
        // La destination est relevée au moment du dépôt, pas à l'arrivée des adresses :
        // l'utilisateur a pu changer de dossier entre-temps.
        let destination = model.sidebarSelection
        group.notify(queue: .main) {
            let urls = collected.all()
            guard !urls.isEmpty else { return }
            model.importFiles(urls, into: destination)
        }
        return true
    }
}

/// Transcription en attente de confirmation, parce qu'elle remplacerait des corrections.
struct RetranscriptionRequest {
    let ids: [Int64]
    /// Nil quand la base n'a pas pu répondre.
    let edits: ReprocessRules.BatchEdits?
    /// Vrai pour « Transcrire à nouveau » des fichiers terminés, faux pour « Transcrire » des
    /// fichiers non terminés.
    let again: Bool

    /// Un fichier seul se confirme avec les mots du volet de détail : même geste, même
    /// fichier, et les deux confirmations ne citaient pas les mêmes corrections.
    private var detailWarning: ReprocessWarning {
        ReprocessWarning(kind: .reprocess, edits: edits?.edits ?? [])
    }

    /// Les mots du volet supposent une transcription en place. C'est sûr quand la base a cité
    /// des corrections, ou pour un fichier terminé. Quand la base n'a pas répondu, « Transcrire »
    /// peut viser un fichier jamais transcrit : l'annoncer « de nouveau » serait faux.
    private var speaksLikeDetailPane: Bool {
        guard ids.count == 1 else { return false }
        if let edits, !edits.edits.isEmpty { return true }
        return again
    }

    var title: String {
        if speaksLikeDetailPane { return detailWarning.title }
        return again
            ? String(localized: "Transcribe \(ids.count) files again?")
            : String(localized: "Transcribe \(ids.count) files?")
    }

    var confirmLabel: String {
        if speaksLikeDetailPane { return detailWarning.confirmLabel }
        return again ? String(localized: "Transcribe Again") : String(localized: "Transcribe")
    }

    var message: String {
        if ids.count == 1, let edits, !edits.edits.isEmpty { return detailWarning.message }
        return LibraryConfirmations.retranscriptionMessage(edits: edits, count: ids.count, again: again)
    }
}

/// Gestes qui passent par une confirmation tenue par la bibliothèque.
struct SelectionActions {
    let newTag: ([Int64]) -> Void
    let delete: ([Int64]) -> Void
    let deleteAudio: ([Int64]) -> Void
    let transcribe: ([Int64]) -> Void
    let transcribeAgain: ([Int64]) -> Void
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

// MARK: - Menus partagés

/// « Transcrire » ne vise que ce qui n'est pas encore transcrit ; retranscrire un fichier
/// terminé est une autre action, qui remplace ses corrections et se confirme.
struct TranscribeMenuItems: View {

    @Environment(AppModel.self) private var model
    let ids: [Int64]
    let actions: SelectionActions

    var body: some View {
        let plan = model.transcriptionBatch(for: ids)
        let mixed = !plan.toTranscribe.isEmpty && !plan.alreadyTranscribed.isEmpty
        if !plan.toTranscribe.isEmpty {
            Button(
                mixed
                    ? String(localized: "Transcribe Unfinished Files (\(plan.toTranscribe.count))")
                    : String(localized: "Transcribe")
            ) {
                actions.transcribe(ids)
            }
        }
        if !plan.alreadyTranscribed.isEmpty {
            Button(
                mixed
                    ? String(localized: "Transcribe Finished Files Again (\(plan.alreadyTranscribed.count))…")
                    : String(localized: "Transcribe Again…")
            ) {
                actions.transcribeAgain(ids)
            }
        }
    }
}

/// Dossiers et sous-dossiers, dans l'ordre du Finder que rend le cœur.
///
/// Seuls les dossiers racine étaient proposés : un fichier ne se rangeait dans « Clients ▸
/// Client A » qu'en le faisant glisser.
struct MoveToMenuItems: View {

    @Environment(AppModel.self) private var model
    let ids: [Int64]

    var body: some View {
        Button("No Folder") { model.move(recordingIds: ids, toFolder: nil) }
        Divider()
        FolderMenuLevel(nodes: model.folderTree) { folderId in
            model.move(recordingIds: ids, toFolder: folderId)
        }
    }
}

/// Un niveau de l'arborescence : un dossier qui a des sous-dossiers devient un sous-menu,
/// dont la première entrée est le dossier lui-même.
struct FolderMenuLevel: View {

    let nodes: [FolderNode]
    let choose: (Int64) -> Void

    var body: some View {
        ForEach(nodes) { node in
            if node.children.isEmpty {
                Button(node.name) { choose(node.id) }
            } else {
                Menu(node.name) {
                    Button(node.name) { choose(node.id) }
                    Divider()
                    FolderMenuLevel(nodes: node.children, choose: choose)
                }
            }
        }
    }
}

/// Étiquettes en bascules cochées, état mixte pour un lot.
///
/// Le menu ne faisait qu'ajouter : une étiquette posée par erreur, même sur un seul fichier,
/// ne se retirait qu'en la supprimant de toute la bibliothèque. L'état est lu ici, quand le
/// menu se construit, et non pour chaque rangée de la liste.
struct TagMenuItems: View {

    @Environment(AppModel.self) private var model
    let ids: [Int64]
    let onNewTag: () -> Void

    var body: some View {
        let membership = model.tagMembership(of: ids)
        ForEach(model.tags, id: \.tag.id) { entry in
            if let tagId = entry.tag.id {
                Toggle(sources: sources(membership[tagId] ?? .off, tagId: tagId), isOn: \.self) {
                    Text(entry.tag.name)
                }
            }
        }
        if !model.tags.isEmpty { Divider() }
        Button("New Tag…", action: onNewTag)
    }

    /// Une source par état distinct : deux valeurs qui diffèrent font afficher la bascule en
    /// état mixte. Seule la première agit, sur toute la sélection d'un coup.
    private func sources(_ state: TagMembership, tagId: Int64) -> [Binding<Bool>] {
        let model = model
        let ids = ids
        let primary = Binding<Bool>(
            get: { state != .off },
            set: { model.setTag(tagId, on: ids, applied: $0) })
        guard state == .mixed else { return [primary] }
        return [primary, Binding<Bool>(get: { false }, set: { _ in })]
    }
}

// MARK: - Textes des confirmations

/// Ce que disent les confirmations : ce qui sera perdu, ce qui sera gardé.
enum LibraryConfirmations {

    static func deletionMessage(ownership: AudioOwnership, single: Recording?) -> String {
        var parts = [
            String(
                localized:
                    "The transcript, its notes and Transcriber's copies of the audio are erased from your Mac for good."
            )
        ]
        if let single {
            if ownership.captured.isEmpty {
                parts.append(String(localized: "The original file stays where it is: \(single.sourcePath)"))
            } else {
                parts.append(String(localized: "The file recorded or downloaded by Transcriber is deleted too."))
            }
        } else {
            if !ownership.imported.isEmpty {
                parts.append(
                    String(localized: "\(ownership.imported.count) imported files stay where they are on your disk."))
            }
            if !ownership.captured.isEmpty {
                parts.append(
                    String(
                        localized:
                            "\(ownership.captured.count) files recorded or downloaded by Transcriber are deleted too."))
            }
        }
        parts.append(String(localized: "This cannot be undone."))
        return parts.joined(separator: " ")
    }

    static func audioMessage(ownership: AudioOwnership, single: Bool) -> String {
        var parts = [
            String(
                localized:
                    "Transcriber's working copies of the audio are deleted. The transcript, notes and analyses are kept."
            )
        ]
        if single {
            if ownership.captured.isEmpty {
                parts.append(String(localized: "The original file stays where it is on your disk."))
            } else {
                parts.append(
                    String(
                        localized:
                            "This file was recorded or downloaded by Transcriber: its original is kept unless you also delete it. Without it, playback and clicking on words stop working."
                    ))
            }
        } else {
            if !ownership.imported.isEmpty {
                parts.append(
                    String(localized: "\(ownership.imported.count) imported files stay where they are on your disk."))
            }
            if !ownership.captured.isEmpty {
                parts.append(
                    String(
                        localized:
                            "\(ownership.captured.count) files were recorded or downloaded by Transcriber: their originals are kept unless you also delete them. Without them, playback and clicking on words stop working."
                    ))
            }
        }
        return parts.joined(separator: " ")
    }

    /// Texte d'une demande de lot, ou d'un fichier seul dont la base n'a pas su dire les
    /// corrections. Une phrase par nombre : une chaîne à deux nombres ne se décline pas au
    /// pluriel sur le bon des deux dans toutes les langues.
    ///
    /// - Parameter again: vrai pour des fichiers terminés, qui ont tous une transcription. Faux
    ///   pour « Transcrire », où un fichier jamais transcrit n'a rien à perdre : sans réponse de
    ///   la base, le remplacement ne s'annonce qu'au conditionnel.
    static func retranscriptionMessage(
        edits: ReprocessRules.BatchEdits?, count: Int, again: Bool
    ) -> String {
        guard let edits, !edits.edits.isEmpty else {
            let kept =
                count <= 1
                ? String(
                    localized:
                        "The current version is kept: More ▸ Restore Previous Version brings it back.")
                : String(localized: "A copy of each current version is kept, so you can restore it.")
            let replaced =
                again
                ? String(
                    localized: "The new transcript replaces the current one, including any corrections.")
                : String(
                    localized:
                        "Transcriber could not check for corrections. If a transcript already exists, the new one replaces it, corrections included.")
            return replaced + " " + kept
        }
        // Les noms ne partent pas avec le reste : ils suivent les locuteurs qui parlent aux
        // mêmes instants. « Elles seront remplacées », dit de toute la liste, noms compris,
        // annonçait une perte que le volet de détail, pour le même geste, ne prédisait pas.
        return [
            String(
                localized:
                    "Corrections in \(edits.correctedRecordings.count) of these files: \(corrections(edits.edits))."
            ),
            String(
                localized:
                    "Text corrections, merges, splits and reassignments are replaced; names follow the speakers who speak at the same moments."
            ),
            String(localized: "A copy of each current version is kept, so you can restore it."),
        ].joined(separator: "\n\n")
    }

    /// Corrections dans l'ordre et avec les mots de la confirmation du volet de détail
    /// (`ReprocessWarning`), dans la langue de l'interface.
    private static func corrections(_ edits: [(kind: ManualEdit.Kind, count: Int)]) -> String {
        ListFormatter.localizedString(byJoining: edits.map { phrase(for: $0.kind, count: $0.count) })
    }

    /// Mêmes clés que `ReprocessWarning`, qui garde sa version privée : une correction se
    /// nomme pareil dans les deux confirmations.
    private static func phrase(for kind: ManualEdit.Kind, count: Int) -> String {
        switch kind {
        case .text: return String(localized: "\(count) text corrections")
        case .speakerName: return String(localized: "\(count) speaker names")
        case .personLink: return String(localized: "\(count) speakers linked to a person")
        case .speakerMerge: return String(localized: "\(count) speaker merges")
        case .speakerSplit: return String(localized: "\(count) speaker splits")
        case .reassignment: return String(localized: "\(count) reassigned segments")
        case .segmentSplit: return String(localized: "\(count) split segments")
        case .segmentMerge: return String(localized: "\(count) merged segments")
        case .review: return String(localized: "\(count) passages marked as reviewed")
        }
    }
}

/// Volet de détail quand plusieurs fichiers sont sélectionnés : ouvrir l'un d'eux au hasard
/// n'aurait pas de sens, mais laisser le volet vide priverait la sélection de toute action
/// visible pour qui n'ouvre jamais un menu contextuel.
struct MultipleSelectionView: View {

    @Environment(AppModel.self) private var model

    let recordings: [Recording]
    let actions: SelectionActions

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

            // Deux rangées qui passent à la ligne plutôt que de rogner. Au plancher du volet,
            // 520 points utiles, la première rangée d'une sélection mixte mesurait jusqu'à 880
            // points (portugais, deux boutons et deux menus) et la seconde 595 (français) :
            // les boutons tronqués ne se distinguaient plus.
            FlowLayout(spacing: 10, lineSpacing: 8) {
                transcribeControl
                Menu("Move To") {
                    MoveToMenuItems(ids: ids)
                }
                .fixedSize()
                Menu("Tag") {
                    TagMenuItems(ids: ids, onNewTag: { actions.newTag(ids) })
                }
                .fixedSize()
            }

            FlowLayout(spacing: 10, lineSpacing: 8) {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting(recordings.map(\.sourceURL))
                }
                Button("Delete Audio, Keep Text…") { actions.deleteAudio(ids) }
                Button("Delete Permanently", role: .destructive) { actions.delete(ids) }
            }

            Divider()

            List(recordings) { recording in
                HStack(spacing: 8) {
                    Image(systemName: recording.mediaKind == .video ? "film" : "waveform")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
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

    /// Mêmes règles que le menu contextuel : les fichiers terminés ne repartent que par
    /// « Transcrire à nouveau », confirmé s'ils portent des corrections.
    ///
    /// Une sélection mixte regroupe les deux gestes sous un menu qui porte leurs nombres :
    /// deux boutons côte à côte, à libellés longs, se faisaient tronquer jusqu'à ne plus se
    /// distinguer (« Transcrire les fichi… », « Transcrire à nouvea… »).
    @ViewBuilder
    private var transcribeControl: some View {
        let plan = model.transcriptionBatch(for: ids)
        if !plan.toTranscribe.isEmpty, !plan.alreadyTranscribed.isEmpty {
            Menu("Transcribe") {
                TranscribeMenuItems(ids: ids, actions: actions)
            }
            .fixedSize()
        } else if !plan.toTranscribe.isEmpty {
            Button("Transcribe") { actions.transcribe(ids) }
        } else if !plan.alreadyTranscribed.isEmpty {
            Button("Transcribe Again…") { actions.transcribeAgain(ids) }
        }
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
                    let shown = ProgressPresentation(progress)
                    PipelineProgressBar(presentation: shown)
                    HStack(spacing: 6) {
                        Text(ProgressText.caption(shown))
                        Spacer()
                        if let percent = shown.percent {
                            Text("\(percent)%").monospacedDigit()
                        }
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

                    if recording.status == .failed, let message = recording.errorMessage {
                        FailureLine(message: message)
                    }

                    if !tags.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(tags) { tag in
                                HStack(spacing: 3) {
                                    Circle()
                                        .fill(SpeakerPalette.color(for: tag.colorIndex))
                                        .frame(width: 6, height: 6)
                                    Text(tag.name)
                                }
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
            // La promesse suit le moteur d'analyse réel : avec un service externe activé, la
            // transcription reste sur le Mac, mais pas tout.
            Text(
                model.analysisRoute.privacy.leavesTheMac
                    ? String(localized: "Transcription runs on your Mac: no account, no time limit.")
                    : String(
                        localized:
                            "Everything is processed on your Mac: no account, no uploads, no time limit.")
            )
            .foregroundStyle(.secondary)
            Button("Choose Files…") { model.importTarget = .files }
                .controlSize(.large)
                .disabled(!model.isLibraryAvailable)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
    }
}
