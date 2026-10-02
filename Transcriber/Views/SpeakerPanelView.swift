import SwiftUI
import TranscriberCore

/// Panneau des locuteurs : renommage, fusion, scission, statistiques, enrôlement.
/// C'est ici que se joue la correction rapide de la diarisation.
struct SpeakerPanelView: View {

    @Bindable var document: DocumentModel
    @Bindable var playback: PlaybackController

    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager

    @State private var selection: Set<Int64> = []
    @State private var renaming: Int64?
    @State private var draftName = ""
    @State private var showEnroll: Speaker?
    @State private var showNameFromContext = false
    @State private var mergeChoice: MergeChoice?
    @State private var enrollOffer: EnrollOffer?

    /// Fusion de locuteurs qui portent des noms différents : l'utilisateur choisit lequel garder.
    private struct MergeChoice: Identifiable {
        let id = UUID()
        let speakerIds: [Int64]
        let candidates: [Speaker]
    }

    /// Proposition de mémoriser la voix d'un locuteur qu'on vient de nommer.
    private struct EnrollOffer: Equatable {
        let speakerId: Int64
        let name: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            List(selection: $selection) {
                ForEach(document.speakers) { speaker in
                    SpeakerRow(
                        speaker: speaker,
                        statistics: document.statistics.first { $0.speakerId == speaker.id },
                        totalDuration: document.document?.duration ?? 1,
                        isRenaming: renaming == speaker.id,
                        draftName: $draftName,
                        onCommitRename: { commitRename(speaker) },
                        onStartRename: { startRename(speaker) })
                    .tag(speaker.id ?? -1)
                    .contextMenu { menu(for: speaker) }
                }
            }
            .listStyle(.inset)

            Divider()
            actions
        }
        .sheet(item: $showEnroll) { speaker in
            EnrollSheet(document: document, speaker: speaker, undoManager: undoManager)
        }
        .sheet(isPresented: $showNameFromContext) {
            NameFromContextSheet(document: document, undoManager: undoManager)
        }
        .confirmationDialog(
            "Which name should the merged speaker keep?",
            isPresented: Binding(get: { mergeChoice != nil }, set: { if !$0 { mergeChoice = nil } }),
            titleVisibility: .visible,
            presenting: mergeChoice
        ) { choice in
            ForEach(choice.candidates) { candidate in
                Button(candidate.resolvedName) {
                    guard let survivor = candidate.id else { return }
                    document.merge(
                        speakerIds: choice.speakerIds, into: survivor, undoManager: undoManager)
                    selection = [survivor]
                    mergeChoice = nil
                }
            }
            Button("Cancel", role: .cancel) { mergeChoice = nil }
        } message: { _ in
            Text(
                "The speakers you are merging carry different names. The merged speaker keeps the one you choose and its link to a person; Edit ▸ Undo brings the others back."
            )
        }
        .onChange(of: document.recordingId) { _, _ in
            selection = []
            enrollOffer = nil
        }
    }

    private var header: some View {
        HStack {
            Text("Speakers").font(.headline)
            Spacer()
            Text(document.speakers.count, format: .number)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var actions: some View {
        let locked = document.isLocked
        let route = model.detailAnalysisRoute
        VStack(spacing: 8) {
            if let offer = enrollOffer {
                enrollOfferBanner(offer)
            }

            HStack(spacing: 8) {
                Button {
                    mergeSelection()
                } label: {
                    Label("Merge", systemImage: "arrow.triangle.merge")
                        .frame(maxWidth: .infinity)
                }
                .disabled(selection.count < 2 || locked)
                .help("Combine several speakers that were wrongly detected as separate")

                Button {
                    splitSelection()
                } label: {
                    Label("Split", systemImage: "arrow.triangle.branch")
                        .frame(maxWidth: .infinity)
                }
                .disabled(selection.count != 1 || document.selectedSegmentIds.isEmpty || locked)
                .help("Move the selected segments to a new speaker")
            }

            Button {
                showNameFromContext = true
            } label: {
                Label("Name from Context", systemImage: "wand.and.stars")
                    .frame(maxWidth: .infinity)
            }
            .disabled(document.speakers.isEmpty || locked || !route.engine.canRun)
            // L'infobulle disait « sur ce Mac » sans condition, alors que le moteur choisi peut
            // envoyer la transcription ailleurs.
            .help(String(localized: "Find speaker names in what is said.") + " " + route.privacy.statement)

            if !document.selectedSegmentIds.isEmpty {
                // « Auswahl aufheben » et « Zuweisen » ne tiennent pas sur une rangee dans
                // un inspecteur de 280 points : on empile plutot que de rogner les libelles.
                ViewThatFits(in: .horizontal) {
                    HStack {
                        selectionCounter
                        Spacer()
                        assignButton
                        clearSelectionButton
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        selectionCounter
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 8) {
                            assignButton.frame(maxWidth: .infinity)
                            clearSelectionButton.frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
        .padding(12)
    }

    /// Nommer un locuteur ne mémorise aucune voix : seule l'identification le fait. Le texte
    /// de l'écran Personnes poussait au premier geste, et personne n'était reconnu ensuite.
    private func enrollOfferBanner(_ offer: EnrollOffer) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recognize “\(offer.name)” in your next files?")
                .font(.callout.weight(.medium))
            Text("Transcriber remembers this speaker’s voiceprint, on this Mac only.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Remember Voice") {
                    document.enroll(
                        speakerId: offer.speakerId, personName: offer.name, undoManager: undoManager)
                    enrollOffer = nil
                }
                .disabled(document.isLocked)
                Button("Not Now") { enrollOffer = nil }
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private var selectionCounter: some View {
        Text("Segments selected: \(document.selectedSegmentIds.count)")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private var assignButton: some View {
        Button("Assign") { assignSelection() }
            .disabled(selection.count != 1 || document.isLocked)
    }

    private var clearSelectionButton: some View {
        Button("Clear") { document.selectedSegmentIds = [] }
    }

    @ViewBuilder
    private func menu(for speaker: Speaker) -> some View {
        Button("Rename") { startRename(speaker) }
            .disabled(document.isLocked)
        Button("Identify as a Known Person…") { showEnroll = speaker }
            .disabled(document.isLocked)
        if speaker.personId != nil {
            Button("Detach from Profile") {
                document.detach(speakerId: speaker.id ?? -1, undoManager: undoManager)
            }
            .disabled(document.isLocked)
        }
        Divider()
        Button("Play an Excerpt") {
            if let segment = document.segments.first(where: { $0.speakerId == speaker.id }) {
                playback.seek(to: segment.start)
                playback.play()
            }
        }
        Button("Select All Their Segments") {
            document.selectedSegmentIds = Set(
                document.segments.filter { $0.speakerId == speaker.id }.compactMap(\.id))
        }
    }

    // MARK: - Actions

    private func startRename(_ speaker: Speaker) {
        guard !document.isLocked else { return }
        renaming = speaker.id
        draftName = speaker.resolvedName
    }

    private func commitRename(_ speaker: Speaker) {
        defer { renaming = nil }
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = speaker.id, !name.isEmpty, name != speaker.resolvedName else { return }
        document.rename(speakerId: id, to: name, undoManager: undoManager)
        // Un locuteur qui a sa propre empreinte et aucune fiche peut être reconnu dans les
        // fichiers suivants, à condition de le dire : on le propose, sans l'imposer.
        if speaker.hasVoicePrint, speaker.personId == nil {
            enrollOffer = EnrollOffer(speakerId: id, name: name)
        }
    }

    /// Le survivant était le premier de la liste, même anonyme : fusionner « Locuteur 1 » et
    /// « Marie » pouvait donner « Locuteur 1 » et couper le lien vers la fiche de Marie.
    private func mergeSelection() {
        let chosen = document.speakers.filter { selection.contains($0.id ?? -1) }
        let ids = chosen.compactMap(\.id)
        guard ids.count >= 2 else { return }
        if let survivor = SpeakerOperations.preferredSurvivor(among: chosen) {
            document.merge(speakerIds: ids, into: survivor, undoManager: undoManager)
            selection = [survivor]
            return
        }
        // Deux identités s'opposent : le cœur ne choisit pas à la place de l'utilisateur.
        var seen = Set<String>()
        let candidates = chosen.filter { speaker in
            guard speaker.isNamed || speaker.personId != nil else { return false }
            return seen.insert(speaker.resolvedName.lowercased()).inserted
        }
        mergeChoice = MergeChoice(speakerIds: ids, candidates: candidates)
    }

    private func splitSelection() {
        guard let speakerId = selection.first else { return }
        document.splitSpeaker(
            speakerId: speakerId, segmentIds: Array(document.selectedSegmentIds),
            undoManager: undoManager)
        document.selectedSegmentIds = []
    }

    private func assignSelection() {
        guard let speakerId = selection.first else { return }
        document.reassign(
            segmentIds: Array(document.selectedSegmentIds), to: speakerId, undoManager: undoManager)
        document.selectedSegmentIds = []
    }
}

struct SpeakerRow: View {

    let speaker: Speaker
    let statistics: SpeakerStatistics?
    let totalDuration: Double
    let isRenaming: Bool
    @Binding var draftName: String
    let onCommitRename: () -> Void
    let onStartRename: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(SpeakerPalette.color(for: speaker.colorIndex))
                .frame(width: 12, height: 12)
                .padding(.top, 3)

            VStack(alignment: .leading, spacing: 3) {
                if isRenaming {
                    TextField("Name", text: $draftName)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(onCommitRename)
                } else {
                    HStack(spacing: 4) {
                        Text(speaker.resolvedName).fontWeight(.medium)
                        if speaker.personId != nil {
                            Image(systemName: "person.crop.circle.badge.checkmark")
                                .foregroundStyle(.secondary)
                                .help("Recognized from the voice library")
                                .accessibilityLabel("Recognized from the voice library")
                        }
                    }
                    .onTapGesture(count: 2, perform: onStartRename)
                }

                if let statistics {
                    HStack(spacing: 6) {
                        Text(TranscriptExporter.timecode(statistics.speakingTime, includeMilliseconds: false))
                        Text(verbatim: "·")
                        Text("\(statistics.turnCount) turns")
                        if statistics.wordsPerMinute > 0 {
                            Text(verbatim: "·")
                            Text("\(Int(statistics.wordsPerMinute)) words/min")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                    ProgressView(
                        value: min(1, statistics.speakingTime / max(totalDuration, 0.001))
                    )
                    .tint(SpeakerPalette.color(for: speaker.colorIndex))
                }
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(speaker.resolvedName)
        .accessibilityValue(
            statistics.map {
                String(
                    localized:
                        "\(Int($0.speakingTime)) seconds of speaking time, \($0.turnCount) turns")
            } ?? "")
    }
}

/// VOX-04 · Rattacher un locuteur à une personne de la bibliothèque de voix.
struct EnrollSheet: View {

    @Bindable var document: DocumentModel
    let speaker: Speaker
    /// Historique de la fenêtre du document : une feuille a sa propre fenêtre, et ⌘Z dans la
    /// fenêtre principale doit défaire ce qu'elle a fait.
    let undoManager: UndoManager?

    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""
    @State private var people: [VoiceLibrary.PersonSummary] = []
    @State private var suggestions: [VoiceLibrary.Candidate] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Identify “\(speaker.resolvedName)”").font(.headline)
            // Un locuteur né d'une scission, ou dont la voix mêlait deux personnes, n'a pas
            // d'empreinte : le rattachement se fait, mais promettre une reconnaissance dans
            // les fichiers suivants serait faux.
            Text(
                speaker.hasVoicePrint
                    ? String(
                        localized:
                            "The voiceprint will be stored locally to recognize this person in your future files.")
                    : String(
                        localized:
                            "This speaker has no voiceprint of its own: it comes from a split, or its voice was mixed with someone else’s. Only the name and the link to the person are kept, and this person will not be recognized in your next files.")
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            TextField("Person’s name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)

            if !suggestions.isEmpty {
                Text("Closest Voices").font(.caption).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(suggestions.prefix(3)) { candidate in
                        Button {
                            name = candidate.personName
                        } label: {
                            HStack {
                                Text(candidate.personName)
                                Spacer()
                                // Le score se lit : il dit si la machine hésite, ce qu'une
                                // liste alphabétique cachait entièrement.
                                Text(candidate.similarity, format: .percent.precision(.fractionLength(0)))
                                    .foregroundStyle(.secondary)
                                    .font(.caption)
                                    .monospacedDigit()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !people.isEmpty {
                Text("Known People").font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(people) { summary in
                            Button {
                                name = summary.person.name
                            } label: {
                                HStack {
                                    Text(summary.person.name)
                                    Spacer()
                                    Text("\(summary.recordingCount) files")
                                        .foregroundStyle(.secondary)
                                        .font(.caption)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 140)
            }

            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            name = speaker.resolvedName
            people = document.people()
            suggestions = document.voiceSuggestions(for: speaker.id ?? -1)
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let id = speaker.id else { return }
        document.enroll(speakerId: id, personName: trimmed, undoManager: undoManager)
        dismiss()
    }
}

/// Propose les noms que le modèle a lus dans la transcription.
///
/// Les propositions restent des propositions : chacune se coche et se corrige avant d'être
/// appliquée. Un modèle sur l'appareil se trompe, et écrire d'office six noms faux dans la
/// base coûterait plus de temps qu'il n'en fait gagner. Les locuteurs déjà nommés ou
/// rattachés à une personne sont décochés d'emblée.
struct NameFromContextSheet: View {

    @Bindable var document: DocumentModel
    /// Historique de la fenêtre du document, pour annuler les noms appliqués.
    let undoManager: UndoManager?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var participants = ""
    @State private var proposals: [SpeakerNameInference.Proposal] = []
    @State private var chosen: Set<Int64> = []
    @State private var edited: [Int64: String] = [:]
    @State private var notices: [String] = []
    @State private var task: Task<Void, Never>?
    @State private var didRun = false
    @State private var failure: String?

    var body: some View {
        let route = model.detailAnalysisRoute
        VStack(alignment: .leading, spacing: 14) {
            Text("Name Speakers from Context").font(.headline)
            // La phrase vient du cœur, calculée par le même choix que l'appel : quand le
            // service activé l'emportait sur le modèle du système, cette feuille écrivait
            // « Rien n'est envoyé nulle part » pendant que la transcription partait.
            if let reason = route.engine.unavailabilityReason {
                AnalysisUnavailableNotice(reason: reason)
            } else {
                Text(
                    route.privacy.statement + " "
                        + String(localized: "Nothing is applied until you accept it.")
                )
                .font(.callout)
                .foregroundStyle(route.privacy.leavesTheMac ? .orange : .secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            TextField("Participants (optional, comma separated)", text: $participants)
                .textFieldStyle(.roundedBorder)
                .help("When you list the people present, only these names are proposed")

            if task != nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading the transcript…").foregroundStyle(.secondary)
                }
            } else if let failure {
                Text(failure).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else if didRun, proposals.isEmpty {
                Text("No name was said clearly enough to propose one.")
                    .foregroundStyle(.secondary)
            }

            if !proposals.isEmpty {
                List {
                    ForEach(proposals) { proposal in
                        HStack {
                            Toggle(
                                isOn: Binding(
                                    get: { chosen.contains(proposal.speakerId) },
                                    set: { on in
                                        if on { chosen.insert(proposal.speakerId) }
                                        else { chosen.remove(proposal.speakerId) }
                                    })
                            ) {
                                Text(speakerName(proposal.speakerId))
                                    .foregroundStyle(.secondary)
                            }
                            .toggleStyle(.checkbox)
                            Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                            TextField(
                                "Name",
                                text: Binding(
                                    get: { edited[proposal.speakerId] ?? proposal.name },
                                    set: { edited[proposal.speakerId] = $0 })
                            )
                            .textFieldStyle(.roundedBorder)
                        }
                    }
                }
                .frame(minHeight: 120, maxHeight: 220)
            }

            if didRun {
                AnalysisNotices(notices: notices)
            }

            HStack {
                // Fermer la feuille arrête aussi la demande : un service externe continuait de
                // recevoir la transcription après « Annuler ».
                Button("Cancel") {
                    task?.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                if proposals.isEmpty {
                    Button("Find Names") { run() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(task != nil || !route.engine.canRun)
                } else {
                    Button("Apply") { apply() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(chosen.isEmpty || document.isLocked)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
        .onDisappear { task?.cancel() }
    }

    private func speakerName(_ speakerId: Int64) -> String {
        document.speakers.first { $0.id == speakerId }?.resolvedName ?? ""
    }

    private func run() {
        guard let value = document.document else { return }
        failure = nil
        let runner = model.detailAnalysisRunner
        let candidates = participants
            .components(separatedBy: CharacterSet(charactersIn: ",;"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        task = Task {
            do {
                let result = try await runner.identifySpeakerNames(value, candidates: candidates)
                try Task.checkCancellation()
                proposals = result.value
                notices = DocumentModel.notices(of: result)
                // Un locuteur déjà nommé à la main, ou reconnu par sa voix, n'est pas coché :
                // une déduction ne doit pas défaire un travail fait.
                chosen = Set(
                    result.value.filter { proposal in
                        let speaker = document.speakers.first { $0.id == proposal.speakerId }
                        return speaker.map { !$0.isNamed && $0.personId == nil } ?? false
                    }.map(\.speakerId))
                didRun = true
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled {
                    failure = error.localizedDescription
                    didRun = true
                }
            }
            task = nil
        }
    }

    private func apply() {
        var names: [Int64: String] = [:]
        for proposal in proposals where chosen.contains(proposal.speakerId) {
            names[proposal.speakerId] = edited[proposal.speakerId] ?? proposal.name
        }
        document.applySpeakerNames(names, undoManager: undoManager)
        dismiss()
    }
}
