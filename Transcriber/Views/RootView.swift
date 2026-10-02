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
            // Rangés dans le dossier ou sous l'étiquette affichés : importés à la racine, ils
            // n'apparaissaient pas dans la liste qu'on regardait.
            if case .success(let urls) = result {
                model.importFiles(urls, into: model.sidebarSelection)
            }
        }
        .alert(item: $model.alert) { item in
            Alert(
                title: Text(item.title), message: Text(item.message),
                dismissButton: .default(Text("OK")))
        }
        // Pas de bandeau d'erreur de démarrage ici : `StartupProblemView` se superpose à la
        // fenêtre avec la cause et ses issues.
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
    @Environment(\.undoManager) private var undoManager
    @State private var renamingFolder: Int64?
    @State private var draftName = ""
    @FocusState private var renameFieldFocused: Bool
    /// Dossier dont la suppression attend sa confirmation, avec ce qu'elle toucherait.
    @State private var folderDeletion: PendingFolderDeletion?
    /// Étiquette portée par des fichiers dont la suppression attend sa confirmation.
    @State private var tagDeletion: PendingTagDeletion?

    var body: some View {
        @Bindable var model = model

        List(selection: $model.sidebarSelection) {
            Section {
                Label("Library", systemImage: "waveform")
                    .badge(model.recordings.count)
                    .tag(AppModel.SidebarItem.library)
                    // Un dossier déposé ici remonte à la racine de l'arborescence ; des
                    // enregistrements sortent de leur dossier, comme « Déplacer vers ▸ Aucun
                    // dossier ».
                    .dropDestination(for: RecordingTransfer.self) { items, _ in
                        let folders = items.compactMap(\.folder)
                        if folders.isEmpty {
                            model.move(recordingIds: droppedIds(items), toFolder: nil)
                        } else {
                            for folder in folders { model.moveFolder(folder, under: nil) }
                        }
                        return true
                    }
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
                        Label {
                            Text(entry.tag.name)
                        } icon: {
                            Image(systemName: "tag")
                                .foregroundStyle(SpeakerPalette.color(for: entry.tag.colorIndex))
                        }
                        .badge(entry.count)
                        .tag(AppModel.SidebarItem.tag(entry.tag.id ?? -1))
                        .contextMenu {
                            Button("Delete Tag…", role: .destructive) {
                                askTagDeletion(entry.tag, count: entry.count)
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
        .confirmationDialog(
            Text("Delete the folder “\(folderDeletion?.name ?? "")”?"),
            isPresented: Binding(
                get: { folderDeletion != nil },
                set: { if !$0 { folderDeletion = nil } })
        ) {
            if let pending = folderDeletion {
                if pending.impact.subfolderCount > 0 {
                    Button("Delete Folder, Keep Subfolders", role: .destructive) {
                        deleteFolder(pending.id, mode: .keepContents)
                    }
                    Button("Delete Folder and Subfolders", role: .destructive) {
                        deleteFolder(pending.id, mode: .deleteSubfolders)
                    }
                } else {
                    Button("Delete Folder", role: .destructive) {
                        deleteFolder(pending.id, mode: .keepContents)
                    }
                }
            }
            Button("Cancel", role: .cancel) { folderDeletion = nil }
        } message: {
            if let pending = folderDeletion {
                Text(SidebarConfirmations.folderMessage(pending.impact, isTopLevel: pending.isTopLevel))
            }
        }
        // Porteur à part : deux confirmations posées sur la même vue peuvent s'annuler.
        .background { tagConfirmation }
    }

    private var tagConfirmation: some View {
        Color.clear
            .confirmationDialog(
                Text("Delete the tag “\(tagDeletion?.name ?? "")”?"),
                isPresented: Binding(
                    get: { tagDeletion != nil },
                    set: { if !$0 { tagDeletion = nil } })
            ) {
                Button("Delete Tag", role: .destructive) {
                    if let pending = tagDeletion { deleteTag(pending.id) }
                    tagDeletion = nil
                }
                Button("Cancel", role: .cancel) { tagDeletion = nil }
            } message: {
                Text(
                    [
                        String(
                            localized:
                                "The tag is removed from \(tagDeletion?.count ?? 0) recordings. The recordings themselves are kept."
                        ),
                        String(localized: "Edit ▸ Undo brings the tag back."),
                    ].joined(separator: " "))
            }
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
        // Même fournisseur que les rangées de la bibliothèque : il laisse la liste gérer la
        // souris, là où `draggable` et `onDrag` avalent une partie des clics.
        .itemProvider { folderDragItem(node) }
        .contextMenu {
            Button("Rename") { startRename(node) }
            Button("New Subfolder") { model.createFolder(parentId: node.id) }
            if node.folder.parentId != nil {
                Button("Move to Top Level") { model.moveFolder(node.id, under: nil) }
            }
            Divider()
            Button("Delete…", role: .destructive) { askFolderDeletion(node) }
        }
        .dropDestination(for: RecordingTransfer.self) { items, _ in
            let folders = items.compactMap(\.folder)
            if !folders.isEmpty {
                // Un dossier déposé sur un autre s'y range ; le cœur refuse les boucles.
                for folder in folders { model.moveFolder(folder, under: node.id) }
            } else {
                model.move(recordingIds: droppedIds(items), toFolder: node.id)
            }
            return true
        }
    }

    private func folderDragItem(_ node: FolderNode) -> NSItemProvider {
        let payload = try? JSONEncoder().encode(
            RecordingTransfer(id: -1, batch: [], folder: node.id))
        let provider = NSItemProvider()
        provider.registerDataRepresentation(
            forTypeIdentifier: UTType.transcriberRecording.identifier, visibility: .ownProcess
        ) { completion in
            completion(payload, nil)
            return nil
        }
        return provider
    }

    private func startRename(_ node: FolderNode) {
        draftName = node.name
        renamingFolder = node.id
    }

    private func commitRename(_ node: FolderNode) {
        model.renameFolder(node.id, to: draftName)
        renamingFolder = nil
    }

    /// Un dossier vide part sans question, l'annulation suffit ; un dossier qui range des
    /// fichiers ou des sous-dossiers demande confirmation, chiffres à l'appui.
    private func askFolderDeletion(_ node: FolderNode) {
        guard let impact = model.folderDeletionImpact(node.id) else { return }
        if impact.subfolderCount == 0, impact.recordingCount == 0 {
            deleteFolder(node.id, mode: .keepContents)
        } else {
            folderDeletion = PendingFolderDeletion(
                id: node.id, name: node.name, impact: impact,
                isTopLevel: node.folder.parentId == nil)
        }
    }

    /// La suppression s'inscrit dans Édition ▸ Annuler : un clic de travers détruisait le
    /// classement sans retour, et il fallait tout reclasser à la main.
    private func deleteFolder(_ id: Int64, mode: FolderDeletionMode) {
        folderDeletion = nil
        guard let deletion = model.deleteFolder(id, mode: mode), !deletion.isEmpty else { return }
        undoManager?.registerUndo(withTarget: model) { target in
            MainActor.assumeIsolated { target.restoreFolders(deletion) }
        }
        undoManager?.setActionName(String(localized: "Delete Folder"))
    }

    private func askTagDeletion(_ tag: Tag, count: Int) {
        guard let id = tag.id else { return }
        if count == 0 {
            deleteTag(id)
        } else {
            tagDeletion = PendingTagDeletion(id: id, name: tag.name, count: count)
        }
    }

    /// Comme un dossier, une étiquette supprimée revient par Édition ▸ Annuler, posée sur les
    /// mêmes enregistrements : la suppression la retirait de tous ses fichiers sans retour.
    private func deleteTag(_ id: Int64) {
        guard let deletion = model.deleteTagKeepingUndo(id) else { return }
        undoManager?.registerUndo(withTarget: model) { target in
            MainActor.assumeIsolated { target.restoreTag(deletion) }
        }
        undoManager?.setActionName(String(localized: "Delete Tag"))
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

struct PendingFolderDeletion {
    let id: Int64
    let name: String
    let impact: FolderDeletionImpact
    let isTopLevel: Bool
}

struct PendingTagDeletion {
    let id: Int64
    let name: String
    let count: Int
}

/// Ce que disent les confirmations de la barre latérale.
enum SidebarConfirmations {

    /// Un dossier racine n'a pas de dossier au-dessus : ses enregistrements restent dans la
    /// bibliothèque, hors de tout dossier.
    static func folderMessage(_ impact: FolderDeletionImpact, isTopLevel: Bool) -> String {
        var parts: [String] = []
        if impact.subfolderCount > 0 {
            parts.append(String(localized: "It contains \(impact.subfolderCount) subfolders."))
        }
        let recordings = impact.recordingCount + impact.nestedRecordingCount
        if recordings > 0 {
            parts.append(String(localized: "It holds \(recordings) recordings: none is deleted."))
            parts.append(
                isTopLevel
                    ? String(localized: "Recordings filed in it stay in the library, outside any folder.")
                    : String(localized: "Recordings filed in it move up to the folder above."))
        }
        parts.append(String(localized: "Edit ▸ Undo brings the folder back."))
        return parts.joined(separator: " ")
    }
}

/// Identifiant transporté lors d'un glisser-déposer d'enregistrement ou de dossier.
struct RecordingTransfer: Codable, Transferable {
    let id: Int64

    /// Lot auquel appartenait la ligne saisie, figé au début du glisser. La liste ramène la
    /// sélection à la seule ligne relâchée avant que le dépôt n'arrive : relire la sélection
    /// à ce moment-là ne rendrait qu'un fichier, et glisser une sélection de dix n'en
    /// rangerait qu'un. Facultatif pour qu'une charge écrite par une version antérieure se
    /// décode encore.
    var batch: [Int64]?

    /// Dossier glissé dans la barre latérale, à la place d'enregistrements. Un seul type de
    /// charge pour les deux : deux `dropDestination` posés sur la même rangée ne répondent
    /// pas tous les deux.
    var folder: Int64? = nil

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .transcriberRecording)
    }
}

extension UTType {
    static let transcriberRecording = UTType(
        exportedAs: "com.boldhouse.transcriber.recording-reference")
}

/// PRI-06 · Ce que devient le contenu, dit en permanence au bas de la barre latérale.
///
/// Le badge affirmait sans condition qu'aucune donnée ne quitte le Mac, y compris quand le
/// service d'analyse externe envoyait chaque résumé chez Anthropic ou OpenAI. Il lit
/// désormais `AppModel.analysisRoute`, le choix qui route les analyses : « traitement
/// local » seulement si rien ne sort, sinon la destination. Un calcul à part, même
/// identique, pourrait diverger du routage sans que rien ne le montre.
struct OfflineBadge: View {

    @Environment(AppModel.self) private var model

    var body: some View {
        let privacy = model.analysisRoute.privacy
        let leaves = privacy.leavesTheMac
        HStack(spacing: 6) {
            Image(systemName: leaves ? "arrow.up.forward.circle" : "lock.shield")
                .foregroundStyle(leaves ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
            VStack(alignment: .leading, spacing: 1) {
                Text(leaves ? "On-Device Transcription" : "On-Device Processing")
                    .font(.caption).bold()
                Text(privacy.badge)
                    .font(.caption2)
                    .foregroundStyle(leaves ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(8)
        .background(
            leaves ? AnyShapeStyle(.orange.opacity(0.12)) : AnyShapeStyle(.quaternary.opacity(0.5)),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .help(privacy.statement)
        .accessibilityElement(children: .combine)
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
///
/// Toute la file laissée en plan est proposée, celui qui tournait comme ceux qui attendaient
/// leur tour : le texte ne parlait que des fichiers « en cours de traitement », et un lot de
/// dix interrompu au premier en annonçait dix en cours. La reprise passe par le modèle
/// (`resumeInterruptedWork`), qui remet chaque travail en file avec sa nature (traitement
/// complet ou nouvelle diarisation) et ses réglages.
struct ResumePromptView: View {

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    /// Hauteur des rangées telles qu'elles se dessinent, relevée plutôt qu'estimée d'après une
    /// hauteur de ligne supposée.
    @State private var rowsHeight: CGFloat = 0

    /// Plafond de la liste. Toute la file est proposée : un dossier de trente fichiers importé
    /// puis interrompu par ⌘Q demandait environ 1 000 points de rangées, la feuille dépassait
    /// l'écran d'un portable et « Ignorer » sortait du cadre. Au-delà du plafond, la liste
    /// défile, et l'en-tête comme les boutons restent en place.
    private static let maxRowsHeight: CGFloat = 280

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Processing Interrupted", systemImage: "arrow.clockwise.circle")
                .font(.title3.bold())
            Text(
                "Files being processed or waiting in the queue when the app last closed: \(model.interruptedRecordings.count). The work already done has been kept."
            )
            .fixedSize(horizontal: false, vertical: true)

            // La liste prend la hauteur mesurée de ses rangées jusqu'au plafond : une file de
            // deux fichiers ne laisse pas de vide sous elles, une file de trente défile.
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.interruptedRecordings) { recording in
                        HStack {
                            Image(systemName: "doc.text")
                                .accessibilityHidden(true)
                            Text(recording.title)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(recording.title)
                            Spacer()
                            Text(statusLabel(recording)).foregroundStyle(.secondary).font(.callout)
                                .fixedSize()
                        }
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowsHeight = $0 }
            }
            .frame(height: min(rowsHeight, Self.maxRowsHeight))

            HStack {
                Button("Ignore") {
                    model.dismissInterruptedWork()
                    model.finishResumePrompt()
                    dismiss()
                }
                Spacer()
                Button("Resume") {
                    model.resumeInterruptedWork()
                    model.finishResumePrompt()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    /// Le travail qui tournait dit où il s'est arrêté ; les autres attendaient leur tour.
    /// L'étape enregistrée d'un fichier en attente peut être celle d'un traitement antérieur
    /// (« Terminé » pour un retraitement demandé), et les étapes décrivent le traitement
    /// complet, pas une nouvelle diarisation, qui se nomme donc pour ce qu'elle est.
    private func statusLabel(_ recording: Recording) -> String {
        let job = model.interruptedJobs.first { $0.recordingId == recording.id }
        guard job?.wasRunning ?? true else { return String(localized: "Waiting") }
        if job?.kind == .rediarization { return String(localized: "Diarization") }
        return stageLabel(recording.stage)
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
        // Relevée au clic : le média va dans le dossier qu'on regardait en le demandant.
        let destination = model.sidebarSelection
        task = Task {
            do {
                let url = try await importer.download(address, into: directory) { step in
                    Task { @MainActor in progress = step }
                }
                model.importFiles([url], into: destination)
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

/// Enregistrements retrouvés après un plantage, une coupure, un ⌘Q pendant une capture, ou
/// un arrêt qui a échoué.
///
/// L'audio est intact sur le disque : seul l'en-tête du fichier était faux, et il vient
/// d'être réparé. Les toutes dernières secondes peuvent manquer, ce que le texte annonce
/// plutôt que de promettre une restitution parfaite.
///
/// Chaque enregistrement se décide à part : « Supprimer » effaçait d'un clic tous ceux qui
/// avaient été retrouvés, sans confirmation, et l'on ne pouvait pas garder l'un et écarter
/// l'autre.
struct RecordingRecoveryView: View {

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Enregistrements cochés, ceux sur lesquels portent les deux boutons.
    @State private var chosen: Set<String> = []
    @State private var confirmsDeletion = false

    private var chosenRecoveries: [RecordingRecovery.Pending] {
        model.pendingRecoveries.filter { chosen.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Recording Recovered", systemImage: "waveform.badge.exclamationmark")
                .font(.title3.bold())
            Text(
                model.recorder.recoveryFollowsFailedStop
                    ? String(
                        localized:
                            "The recording could not be finished properly. What was recorded until then was found on disk and can be added to the library."
                    )
                    : String(
                        localized:
                            "Transcriber closed while recording. The audio was found on disk and repaired; the last few seconds may be missing."
                    )
            )
            .fixedSize(horizontal: false, vertical: true)

            ForEach(model.pendingRecoveries) { pending in
                HStack {
                    Toggle(
                        isOn: Binding(
                            get: { chosen.contains(pending.id) },
                            set: { isOn in
                                if isOn { chosen.insert(pending.id) } else { chosen.remove(pending.id) }
                            })
                    ) {
                        HStack {
                            Image(systemName: pending.marker.hasSystemAudio ? "speaker.wave.2" : "mic")
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(pending.audioURL.deletingPathExtension().lastPathComponent)
                                Text(pending.marker.startedAt, style: .date)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .toggleStyle(.checkbox)
                    Spacer()
                    Text(durationLabel(pending.duration))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            HStack {
                Button("Delete…", role: .destructive) { confirmsDeletion = true }
                    .disabled(chosen.isEmpty)
                Spacer()
                // Fermer sans choisir garde les fichiers : ils seront proposés au lancement
                // suivant.
                Button("Decide Later") { dismiss() }
                Button("Add to Library") {
                    for pending in chosenRecoveries { model.restoreRecording(pending) }
                    finishIfEmpty()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 460)
        .onAppear { chosen = Set(model.pendingRecoveries.map(\.id)) }
        .onDisappear { model.recorder.recoveryFollowsFailedStop = false }
        .confirmationDialog(
            Text("Delete \(chosen.count) recovered recordings?"),
            isPresented: $confirmsDeletion
        ) {
            Button("Delete Permanently", role: .destructive) {
                for pending in chosenRecoveries { model.discardRecovery(pending) }
                finishIfEmpty()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Their audio (\(durationLabel(chosenRecoveries.reduce(0) { $0 + $1.duration }))) is erased from your Mac for good. Recordings left unchecked are kept. This cannot be undone."
            )
        }
    }

    /// Les enregistrements laissés de côté restent affichés, pour qu'on décide de leur sort.
    private func finishIfEmpty() {
        chosen = chosen.intersection(model.pendingRecoveries.map(\.id))
        if model.pendingRecoveries.isEmpty { dismiss() }
    }

    private func durationLabel(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
