import AppKit
import SwiftUI
import TranscriberCore

/// Vue de détail d'un enregistrement : lecture synchronisée, éditeur, locuteurs, exports.
struct RecordingDetailView: View {

    let recordingId: Int64

    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @Environment(\.controlActiveState) private var controlActiveState

    /// Lecteur, document, feuilles et demandes de retraitement, partagés avec les menus.
    @State private var controller: DetailController?
    @State private var followPlayback = true
    @State private var inspectorRequest = InspectorLayout.Request(wantsInspector: true)
    @State private var inspectorWidth = InspectorLayout.idealWidth
    /// Largeur du volet sous l'en-tête, relevée pour le bouton de l'inspecteur.
    @State private var detailWidth: Double = 0
    @State private var confirmDiscardAudio = false
    /// Vrai entre le clic et la fin du montage du document, le temps de poser le voile.
    @State private var isPreparing = false

    var body: some View {
        Group {
            if let controller, let document = controller.document,
                let recording = model.recording(id: recordingId)
            {
                content(controller: controller, document: document, recording: recording)
            } else {
                ProgressView()
            }
        }
        // Le voile est posé AU-DESSUS du contenu monté, jamais à sa place : remplacer le
        // sous-arbre par un état intermédiaire oblige AppKit à démonter puis remonter tout
        // le volet, ce qui coûte davantage que la construction qu'on croyait éviter.
        .overlay { if isPreparing { preparingVeil } }
        .task(id: recordingId) { await prepare() }
        .onDisappear(perform: tearDown)
        .onChange(of: model.playbackCommand) { _, command in handlePedal(command) }
        .onChange(of: model.pendingSeek?.time) { _, _ in
            guard let seek = model.pendingSeek, seek.recordingId == recordingId else { return }
            controller?.playback.seek(to: seek.time)
            model.pendingSeek = nil
        }
        .onChange(of: controlActiveState) { _, state in
            if state == .key, let controller { PedalTarget.shared.activate(controller) }
        }
        // Quitter ne passe pas par `onDisappear` : sans ce relais, une correction en cours de
        // saisie disparaissait avec l'application.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            controller?.document?.commitPendingEdit(undoManager: nil)
            controller?.document?.flushNotes()
        }
    }

    /// Montre le voile, laisse une image se dessiner, puis monte le document.
    ///
    /// Sans la suspension, le voile et le document seraient posés dans la même transaction :
    /// le fil principal partirait construire la transcription avant d'avoir rien dessiné, et
    /// l'utilisateur n'aurait aucun retour de son clic.
    private func prepare() async {
        isPreparing = true
        defer { isPreparing = false }
        try? await Task.sleep(for: .milliseconds(1))
        guard !Task.isCancelled else { return }
        setUp()
    }

    /// Voile d'attente : il masque la transcription précédente, qui resterait sinon à
    /// l'écran pendant le montage et donnerait à croire que le clic n'a rien fait.
    private var preparingVeil: some View {
        ZStack {
            Rectangle().fill(.regularMaterial)
            ProgressView()
                .controlSize(.large)
        }
        .transition(.opacity)
    }

    private func setUp() {
        guard let store = model.store else { return }
        let controller: DetailController
        if let existing = self.controller {
            controller = existing
        } else {
            controller = DetailController(recordingId: recordingId, model: model)
            self.controller = controller
            // Une commande de pédale posée quand aucun volet n'était à l'écran est périmée :
            // la jouer maintenant surprendrait, et la laisser posée rendrait muette la
            // suivante, identique.
            model.playbackCommand = nil
        }
        controller.undoManager = undoManager
        PedalTarget.shared.activate(controller)
        // La pile d'annulation appartient a la fenetre, pas au document : sans ce nettoyage,
        // un ⌘Z apres changement de selection defait une operation sur l'enregistrement
        // precedent, qui n'est plus a l'ecran.
        var carriedError: String?
        if let previous = controller.document {
            undoManager?.removeAllActions(withTarget: previous)
            previous.stopObserving()
            // Une saisie ou une note qui n'a pas pu s'écrire en quittant le fichier précédent
            // est signalée ici : le volet qui l'aurait montrée n'est plus à l'écran.
            carriedError = previous.lastError
        }
        let document = DocumentModel(
            recordingId: recordingId, store: store,
            similarityThreshold: Float(model.settings.similarityThreshold))
        if let carriedError { document.lastError = carriedError }
        controller.attach(document, recordingId: recordingId)
        document.isLocked = controller.syncProcessingState()
        if let recording = model.recording(id: recordingId) {
            controller.playback.load(recording: recording)
        }
        // `onChange` n'observe que les changements posterieurs a l'apparition de la vue :
        // un resultat de recherche, qui pose `pendingSeek` avant de creer cette vue,
        // n'etait jamais consomme.
        if let seek = model.pendingSeek, seek.recordingId == recordingId {
            controller.playback.seek(to: seek.time)
            model.pendingSeek = nil
        }
    }

    /// Le volet quitte l'écran : la saisie en cours et les notes sont écrites, les analyses
    /// arrêtées, l'observation de la base aussi. Si la vue revient, `prepare` remonte tout.
    private func tearDown() {
        guard let controller else { return }
        controller.document?.stopObserving()
        controller.playback.unload()
        PedalTarget.shared.remove(controller)
    }

    /// La pédale n'est servie que par le volet le plus récemment actif, qui consomme la
    /// commande : deux fenêtres ouvertes lançaient deux lectures à la fois.
    private func handlePedal(_ command: AppModel.PlaybackCommand?) {
        guard let command, let controller, PedalTarget.shared.isCurrent(controller) else { return }
        switch command {
        case .toggle: controller.togglePlayback()
        // Pédale réglée sur « Pause » : elle ne doit jamais relancer la lecture.
        case .pause: controller.playback.pause()
        case .skip(let delta): controller.skip(by: delta)
        case .rate(let faster): controller.changeRate(faster: faster)
        }
        model.playbackCommand = nil
    }

    // MARK: - Contenu

    @ViewBuilder
    private func content(
        controller: DetailController, document: DocumentModel, recording: Recording
    ) -> some View {
        @Bindable var controller = controller
        VStack(spacing: 0) {
            header(controller: controller, document: document, recording: recording)
            Divider()
            detailBody(controller: controller, document: document, recording: recording)
            Divider()
            PlaybackBar(playback: controller.playback, followPlayback: $followPlayback)
        }
        // Un cadre sans alignement centre son contenu dès qu'il déborde, et le débordement se
        // répartit alors des deux côtés : le titre perdait ses premières lettres. Calé à
        // gauche, un dépassement résiduel ne rogne que la fin de la ligne.
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusedSceneValue(\.detailController, controller)
        .sheet(isPresented: $controller.showExport) {
            ExportSheet(document: document)
        }
        .sheet(isPresented: $controller.showDiarizationSettings) {
            DiarizationSettingsSheet(controller: controller)
        }
        .sheet(isPresented: $controller.showFindReplace) {
            FindReplaceSheet(
                document: document, playback: controller.playback, undoManager: undoManager)
        }
        .sheet(isPresented: $controller.showComparison) {
            ModelComparisonSheet(recordingId: recordingId)
        }
        .sheet(isPresented: $controller.showTrackSelection) {
            TrackSelectionSheet(recording: recording, controller: controller)
        }
        .sheet(isPresented: $controller.showVersions) {
            TranscriptVersionsSheet(recordingId: recordingId) {
                // La transcription a été remplacée : l'historique décrit des lignes qui
                // n'existent plus, et la sélection désigne d'anciens segments.
                undoManager?.removeAllActions(withTarget: document)
                document.selectedSegmentIds = []
            }
        }
        .reprocessConfirmation($controller.pendingReprocess) { controller.confirm($0) }
        .confirmationDialog(
            Text("Delete the audio of “\(recording.title)”?"),
            isPresented: $confirmDiscardAudio, titleVisibility: .visible
        ) {
            Button("Delete Working Copies", role: .destructive) {
                discardAudio(includingOriginal: false, document: document)
            }
            if model.isCapturedHere(recording) {
                Button("Delete Working Copies and Original", role: .destructive) {
                    discardAudio(includingOriginal: true, document: document)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(discardAudioMessage(for: recording))
        }
        .alert(
            "The action could not be completed",
            isPresented: Binding(
                get: { document.lastError != nil },
                set: { if !$0 { document.lastError = nil } })
        ) {
            Button("OK") { document.lastError = nil }
        } message: {
            Text(document.lastError ?? "")
        }
        // Le volet lit déjà la file pour son avancement : c'est lui qui recopie l'état dans le
        // contrôleur, aux seules transitions, pour les menus.
        .onChange(of: controller.processingNow, initial: true) { _, _ in
            document.isLocked = controller.syncProcessingState()
        }
        .onChange(of: jobPhase) { old, new in
            // Fin d'un traitement qui a remplacé la transcription : l'historique et la
            // sélection désignent des lignes qui n'existent plus. Un ⌘Z levait une erreur
            // muette, ou réinsérait des locuteurs sans segment.
            if old == .active, new == .done {
                undoManager?.removeAllActions(withTarget: document)
                document.selectedSegmentIds = []
            }
        }
        // Un fichier que seul FFmpeg sait lire n'a pas de source lisible avant sa première
        // transcription : le lecteur restait vide jusqu'à ce qu'on change de sélection.
        .onChange(of: "\(recording.sourcePath)|\(recording.normalizedAudioPath ?? "")") { _, _ in
            if let current = model.recording(id: recordingId) {
                controller.playback.load(recording: current)
            }
        }
    }

    /// Phase du travail de ce fichier, sans l'avancement : comparer l'état complet ferait
    /// passer `onChange` à chaque battement.
    private enum JobPhase { case none, active, done, ended }

    private var jobPhase: JobPhase {
        guard let job = model.job(for: recordingId) else { return .none }
        switch job.state {
        case .waiting, .running: return .active
        case .done: return .done
        case .failed, .cancelled: return .ended
        }
    }

    /// Ce que la suppression garde et ce qu'elle emporte.
    ///
    /// Pour un format que seul FFmpeg décode (MKV, WebM, OGG…), la copie de travail est la
    /// seule source que le lecteur sache ouvrir : la confirmation ne disait pas que la lecture
    /// et le clic sur les mots cesseraient de marcher.
    private func discardAudioMessage(for recording: Recording) -> String {
        if model.isCapturedHere(recording) {
            return String(
                localized:
                    "The transcript, the speakers, the notes and the summary are kept. The working copies of the audio are deleted. This recording was made with Transcriber and its original exists nowhere else: it is kept unless you choose to delete it too, in which case playback stops working for good.")
        }
        let kept = String(
            localized:
                "The transcript, the speakers, the notes and the summary are kept. Only the working copies of the audio made by Transcriber are deleted: your original file is not touched.")
        guard MediaFormats.requiresFFmpeg.contains(recording.sourceURL.pathExtension.lowercased())
        else { return kept }
        let playback = String(
            localized:
                "Transcriber cannot play this file format directly: after the deletion, playback and clicking on words stop working until the file is processed again.")
        return kept + "\n\n" + playback
    }

    private func discardAudio(includingOriginal: Bool, document: DocumentModel) {
        do {
            try model.discardWorkingAudio(of: recordingId, includingOriginal: includingOriginal)
        } catch {
            document.lastError = error.localizedDescription
        }
    }

    // MARK: - Texte et inspecteur

    /// Texte à gauche, inspecteur à droite quand la place le permet.
    ///
    /// Plus de vue scindée AppKit (`.inspector`) : elle imposait au volet une largeur minimale
    /// qui le faisait déborder à la taille d'ouverture de la fenêtre, et posait sur le haut du
    /// volet une bande floue de la hauteur d'une barre d'outils, qui brouillait la forme
    /// d'onde et parfois les onglets de l'inspecteur. Ici la largeur offerte décide
    /// (`InspectorLayout`), et l'inspecteur reste monté dans tous les cas : il se décale et
    /// s'efface au lieu d'être retiré, ce qui évite de reconstruire ses vues AppKit à chaque
    /// changement.
    private func detailBody(
        controller: DetailController, document: DocumentModel, recording: Recording
    ) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let placement = InspectorLayout.placement(
                availableWidth: width, request: inspectorRequest, preferredWidth: inspectorWidth)
            let hasTranscript = !document.segments.isEmpty
            let (docked, panelWidth, visible, floating): (Double, Double, Bool, Bool) = {
                guard hasTranscript else { return (0, InspectorLayout.clamped(inspectorWidth), false, false) }
                switch placement {
                case .docked(let width): return (width, width, true, false)
                case .floating(let width): return (0, width, true, true)
                case .hidden: return (0, InspectorLayout.clamped(inspectorWidth), false, false)
                }
            }()

            ZStack(alignment: .topTrailing) {
                mainColumn(controller: controller, document: document, recording: recording)
                    .padding(.trailing, docked > 0 ? docked + InspectorLayout.dividerWidth : 0)

                InspectorView(document: document, playback: controller.playback)
                    .frame(width: panelWidth, height: proxy.size.height)
                    .background(.background)
                    .overlay(alignment: .leading) {
                        if !floating { resizeHandle(availableWidth: width) }
                    }
                    .shadow(color: .black.opacity(floating ? 0.18 : 0), radius: 8, x: -2)
                    .offset(x: visible ? 0 : panelWidth + 12)
                    .opacity(visible ? 1 : 0)
                    .allowsHitTesting(visible)
                    // Effacé, il sort aussi de la navigation au clavier : Tab se posait sur
                    // des champs invisibles. Désactiver ne démonte rien.
                    .disabled(!visible)
                    .accessibilityHidden(!visible)
            }
            .frame(width: width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
            .onChange(of: width, initial: true) { _, value in detailWidth = value }
        }
    }

    @ViewBuilder
    private func mainColumn(
        controller: DetailController, document: DocumentModel, recording: Recording
    ) -> some View {
        Group {
            if document.segments.isEmpty {
                emptyState(controller: controller, recording: recording)
            } else {
                VStack(spacing: 0) {
                    TimelineView(
                        document: document, playback: controller.playback,
                        recordingDuration: recording.duration)
                    .frame(height: 92)
                    Divider()
                    TranscriptEditorView(
                        document: document, playback: controller.playback,
                        followPlayback: $followPlayback)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Filet entre le texte et l'inspecteur, qui se glisse pour régler la largeur.
    private func resizeHandle(availableWidth: Double) -> some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: InspectorLayout.dividerWidth)
            .frame(maxHeight: .infinity)
            .overlay {
                Color.clear
                    .frame(width: 8)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let start = resizeStart ?? InspectorLayout.clamped(inspectorWidth)
                                if resizeStart == nil { resizeStart = start }
                                let maximum = availableWidth - InspectorLayout.textMinimumWidth
                                    - InspectorLayout.dividerWidth
                                inspectorWidth = InspectorLayout.clamped(
                                    min(start - value.translation.width, maximum))
                            }
                            .onEnded { _ in resizeStart = nil }
                    )
            }
            .accessibilityHidden(true)
    }

    /// Largeur de l'inspecteur au début d'un glissement du séparateur.
    @State private var resizeStart: Double?

    // MARK: - En-tête

    @ViewBuilder
    private func header(
        controller: DetailController, document: DocumentModel, recording: Recording
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                TextField(
                    "Title",
                    text: Binding(
                        get: { recording.title },
                        set: { model.rename(recordingId: recordingId, title: $0) })
                )
                .textFieldStyle(.plain)
                .font(.title2.weight(.semibold))
                .lineLimit(1)

                // Sans cette contrainte, une colonne étroite comprime les libellés jusqu'à
                // les casser à un caractère par ligne au lieu de les tronquer : le bandeau
                // devenait illisible dès la largeur minimale de la fenêtre.
                HStack(spacing: 8) {
                    Text(TranscriptExporter.timecode(recording.duration, includeMilliseconds: false))
                    if let language = recording.language {
                        Label(LanguageDetector.displayName(for: language), systemImage: "globe")
                    }
                    if let model = recording.asrModel {
                        Label(model, systemImage: "cpu")
                    }
                    if !document.speakers.isEmpty {
                        Label("Speakers: \(document.speakers.count)", systemImage: "person.2")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            }
            // Une largeur plancher, pas une priorite : donner la priorite au titre affamait
            // les boutons, qui basculaient en icones seules meme dans une fenetre large. Le
            // plancher tient dans le volet le plus étroit (340 points) avec le rang de
            // boutons le plus court : à 140, l'en-tête réclamait 382 points et débordait.
            .frame(minWidth: 100, alignment: .leading)

            Spacer(minLength: 8)

            // Pendant le premier traitement, l'état vide montre déjà l'avancement et son
            // bouton Annuler : les doubler dans l'en-tête faisait deux commandes identiques à
            // quelques centimètres l'une de l'autre.
            if let progress = runningProgress, !document.segments.isEmpty {
                // Même repli que les boutons : la barre de 160 points, l'étape et « Abbrechen »
                // réclamaient 386 points, plus que le volet le plus étroit.
                ViewThatFits(in: .horizontal) {
                    processingStatus(progress, compact: false)
                    processingStatus(progress, compact: true)
                }
            } else if isWaiting, !document.segments.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        Label("Waiting in the Queue", systemImage: "hourglass")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Button("Cancel") { model.cancel(recordingId) }
                    }
                    HStack(spacing: 8) {
                        Image(systemName: "hourglass")
                            .foregroundStyle(.secondary)
                            .help("Waiting in the Queue")
                            .accessibilityLabel("Waiting in the Queue")
                        cancelIconButton
                    }
                }
            } else {
                // Le même rang de boutons en trois tailles : libellés visibles tant qu'ils
                // tiennent, icônes seules ensuite, puis Diarisation et Exporter rangés dans le
                // menu Plus. Sans ce repli, les boutons gardent leur largeur et c'est le titre
                // du document qui disparaît.
                ViewThatFits(in: .horizontal) {
                    actions(
                        controller: controller, document: document, recording: recording,
                        size: .labels)
                    actions(
                        controller: controller, document: document, recording: recording,
                        size: .icons)
                    actions(
                        controller: controller, document: document, recording: recording,
                        size: .minimal)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// Avancement d'un retraitement, en deux tailles.
    @ViewBuilder
    private func processingStatus(_ progress: PipelineProgress, compact: Bool) -> some View {
        if compact {
            // L'étape passe dans l'infobulle, Annuler devient une icône : seuls la barre et le
            // cadenas restent, ce qui tient à côté du titre dans le volet le plus étroit.
            HStack(spacing: 8) {
                Image(systemName: "lock")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Read-only during processing")
                progressBar(progress)
                    .frame(minWidth: 40, idealWidth: 80, maxWidth: 80)
                    .help(progressLabel(progress))
                    .accessibilityLabel(progressLabel(progress))
                cancelIconButton
            }
            .help("The transcript is read-only until processing is over.")
        } else {
            HStack(spacing: 12) {
                VStack(alignment: .trailing, spacing: 2) {
                    progressBar(progress).frame(width: 160)
                    HStack(spacing: 6) {
                        Image(systemName: "lock")
                            .accessibilityLabel("Read-only during processing")
                        Text(progressLabel(progress))
                        if let remaining = progress.estimatedRemaining, remaining > 1 {
                            Text("· \(remainingLabel(remaining))")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help("The transcript is read-only until processing is over.")
                }
                Button("Cancel") { model.cancel(recordingId) }
            }
        }
    }

    private var cancelIconButton: some View {
        Button {
            model.cancel(recordingId)
        } label: {
            Label("Cancel", systemImage: "xmark.circle")
                .labelStyle(.iconOnly)
        }
        .help("Cancel")
        .accessibilityLabel("Cancel")
    }

    /// Taille du rang de boutons de l'en-tête.
    private enum ActionsSize {
        /// Icônes et libellés.
        case labels
        /// Icônes seules.
        case icons
        /// Icônes seules, Diarisation et Exporter rangés dans le menu Plus.
        case minimal
    }

    @ViewBuilder
    private func actions(
        controller: DetailController, document: DocumentModel, recording: Recording,
        size: ActionsSize
    ) -> some View {
        let hasTranscript = !document.segments.isEmpty
        let busy = controller.isProcessing
        let compact = size != .labels
        HStack(spacing: 8) {
            if size != .minimal {
                Button {
                    controller.showDiarizationSettings = true
                } label: {
                    Label("Diarization", systemImage: "slider.horizontal.3")
                        .labelStyle(AdaptiveLabelStyle(compact: compact))
                }
                .disabled(!hasTranscript || busy)
                .help("Set the number of speakers and the clustering threshold")
                .accessibilityLabel("Diarization")
            }

            Button {
                controller.requestTranscription()
            } label: {
                Label(
                    controller.replacesTranscript ? "Reprocess" : "Transcribe",
                    systemImage: "play.circle")
                    .labelStyle(AdaptiveLabelStyle(compact: compact))
            }
            .disabled(busy)
            .help(controller.replacesTranscript ? "Reprocess" : "Transcribe")
            .accessibilityLabel(controller.replacesTranscript ? "Reprocess" : "Transcribe")

            if size != .minimal {
                Button {
                    controller.showExport = true
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                        .labelStyle(AdaptiveLabelStyle(compact: compact))
                }
                .disabled(!hasTranscript)
                .help("Export")
                .accessibilityLabel("Export")
            }

            Menu {
                if size == .minimal {
                    Button("Diarization…") { controller.showDiarizationSettings = true }
                        .disabled(!hasTranscript || busy)
                    Button("Export…") { controller.showExport = true }
                        .disabled(!hasTranscript)
                    Divider()
                }
                Button("Find and Replace…") { controller.showFindReplace = true }
                    .disabled(!hasTranscript || busy)
                Button("Compare Two Models…") { controller.showComparison = true }
                Button("Track and Channels…") { controller.showTrackSelection = true }
                    .disabled(busy)
                Divider()
                Button("Bookmark at Playhead") { controller.addBookmark() }
                    .disabled(!hasTranscript)
                Button("Generate Chapters") { document.generateChapters(undoManager: undoManager) }
                    .disabled(!hasTranscript)
                Divider()
                Button("Restore Previous Version…") {
                    // La saisie en cours part dans la version mise de côté : la restauration
                    // reprend les identifiants d'origine, et la saisie restée ouverte aurait
                    // été écrite par-dessus la version restaurée au premier clic ailleurs.
                    document.commitPendingEdit(undoManager: undoManager)
                    controller.showVersions = true
                }
                .disabled(busy || !model.hasPreviousTranscript(recordingId))
                Divider()
                Button("Delete Audio, Keep Text…") { confirmDiscardAudio = true }
                    .disabled(busy)
            } label: {
                Label("More", systemImage: "ellipsis.circle")
                    .labelStyle(AdaptiveLabelStyle(compact: compact))
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
            .accessibilityLabel("More")

            Button {
                inspectorRequest = InspectorLayout.toggled(
                    inspectorRequest, availableWidth: detailWidth, preferredWidth: inspectorWidth)
            } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
                    .labelStyle(.iconOnly)
            }
            .disabled(!hasTranscript)
            .help("Show or hide the inspector")
            .accessibilityLabel("Inspector")
        }
    }

    // MARK: - État vide

    @ViewBuilder
    private func emptyState(controller: DetailController, recording: Recording) -> some View {
        VStack(spacing: 14) {
            if isWaiting {
                ContentUnavailableView {
                    Label("Waiting in the Queue", systemImage: "hourglass")
                } description: {
                    Text("This file is processed once the files before it are done.")
                } actions: {
                    Button("Cancel") { model.cancel(recordingId) }
                }
            } else if let progress = runningProgress {
                // Proposer « Transcrire maintenant » pendant que le traitement tourne serait
                // incoherent : on montre l'etape en cours.
                ContentUnavailableView {
                    Label("Processing", systemImage: "waveform.badge.magnifyingglass")
                } description: {
                    Text(progressLabel(progress))
                } actions: {
                    progressBar(progress)
                        .frame(width: 220)
                    Button("Cancel") { model.cancel(recordingId) }
                }
            } else if let message = recording.errorMessage, recording.status == .failed {
                ContentUnavailableView {
                    Label("Processing failed", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { controller.requestTranscription() }
                }
            } else if recording.status == .noSpeech || recording.status == .done {
                // Le traitement a abouti sans trouver personne : inviter à transcrire de
                // nouveau donnerait le même résultat.
                ContentUnavailableView {
                    Label("No Speech Detected", systemImage: "waveform.slash")
                } description: {
                    Text(
                        "Processing finished without finding anyone speaking in this file. If someone does speak, check the audio track and channels, then transcribe again."
                    )
                } actions: {
                    Button("Track and Channels…") { controller.showTrackSelection = true }
                    Button("Transcribe Again") { controller.requestTranscription() }
                }
            } else {
                ContentUnavailableView {
                    Label("Not Transcribed Yet", systemImage: "text.badge.plus")
                } description: {
                    Text("Start processing to get the transcript and the speakers.")
                } actions: {
                    Button("Transcribe Now") { controller.requestTranscription() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Avancement

    private var isWaiting: Bool {
        model.job(for: recordingId)?.state == .waiting
    }

    private var runningProgress: PipelineProgress? {
        guard let job = model.job(for: recordingId), case .running(let progress) = job.state
        else { return nil }
        return progress
    }

    /// Barre qui suit l'activité quand elle se mesure à part (téléchargement des modèles,
    /// pendant lequel l'avancement global reste à zéro), et qui tourne sans fin quand rien ne
    /// se mesure : une barre immobile fait croire à un blocage et pousse à annuler.
    @ViewBuilder
    private func progressBar(_ progress: PipelineProgress) -> some View {
        if progress.isIndeterminate {
            ProgressView().progressViewStyle(.linear)
        } else {
            ProgressView(value: progress.activityFraction ?? progress.overall)
                .progressViewStyle(.linear)
        }
    }

    /// L'activité, quand il y en a une, dit mieux que l'étape ce qui se passe.
    private func progressLabel(_ progress: PipelineProgress) -> String {
        progress.activityLabel ?? stepLabel(progress.step)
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

    private func remainingLabel(_ seconds: Double) -> String {
        let minutes = Int(seconds) / 60
        if minutes >= 1 { return String(localized: "≈ \(minutes) min remaining") }
        return String(localized: "≈ \(Int(seconds)) s remaining")
    }
}

/// Barre de transport (EDI-04, EDI-06).
struct PlaybackBar: View {

    @Bindable var playback: PlaybackController
    @Binding var followPlayback: Bool

    var body: some View {
        // Deux tailles : à la largeur minimale du volet, les deux horodatages à la
        // milliseconde et le sélecteur de vitesse débordaient, et la barre sortait du cadre.
        ViewThatFits(in: .horizontal) {
            bar(compact: false)
            bar(compact: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func bar(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 14) {
            // 3 secondes, comme le menu Lecture et la pédale : « gobackward.3 » n'existe pas
            // dans SF Symbols, les deux boutons s'affichaient vides.
            Button {
                playback.skip(by: -3)
            } label: {
                Image(systemName: "gobackward")
            }
            .help("Skip Back 3 Seconds (⌥⌘←)")
            .accessibilityLabel("Skip Back 3 Seconds")

            Button {
                playback.togglePlayPause()
            } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 22)
            }
            .keyboardShortcut(.space, modifiers: [])
            .help("Play/Pause (Space)")
            .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")

            Button {
                playback.skip(by: 3)
            } label: {
                Image(systemName: "goforward")
            }
            .help("Skip Forward 3 Seconds (⌥⌘→)")
            .accessibilityLabel("Skip Forward 3 Seconds")

            Text(TranscriptExporter.timecode(playback.currentTime, includeMilliseconds: !compact))
                .monospacedDigit()
                .font(.callout)
                .accessibilityHidden(true)

            Slider(
                value: Binding(
                    get: { playback.currentTime },
                    set: { playback.seek(to: $0) }),
                in: 0...max(playback.duration, 0.1))
                .frame(minWidth: compact ? 60 : 100)
                .accessibilityLabel("Playback position")
                .accessibilityValue(TranscriptExporter.timecode(playback.currentTime, includeMilliseconds: false))

            if !compact {
                Text(TranscriptExporter.timecode(playback.duration))
                    .monospacedDigit()
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Picker("Speed", selection: $playback.rate) {
                ForEach(PlaybackController.availableRates, id: \.self) { rate in
                    Text(rate == 1 ? "1×" : "\(rate.formatted(.number.precision(.fractionLength(0...2))))×")
                        .tag(rate)
                }
            }
            .labelsHidden()
            .frame(width: 76)
            .help("Playback speed, pitch-corrected")

            Toggle(isOn: $followPlayback) {
                Image(systemName: "text.viewfinder")
            }
            .toggleStyle(.button)
            .help("Follow playback in the text")
            .accessibilityLabel("Follow playback in the text")
        }
    }
}

/// Libellé qui se réduit à son icône quand le bandeau manque de place.
/// Un ternaire entre `.iconOnly` et `.titleAndIcon` ne compile pas : ce sont deux types.
private struct AdaptiveLabelStyle: LabelStyle {

    let compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        if compact {
            configuration.icon
        } else {
            HStack(spacing: 4) {
                configuration.icon
                configuration.title
            }
        }
    }
}
