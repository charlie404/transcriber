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
            EnrollSheet(document: document, speaker: speaker)
        }
        .sheet(isPresented: $showNameFromContext) {
            NameFromContextSheet(document: document)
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
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    mergeSelection()
                } label: {
                    Label("Merge", systemImage: "arrow.triangle.merge")
                        .frame(maxWidth: .infinity)
                }
                .disabled(selection.count < 2)
                .help("Combine several speakers that were wrongly detected as separate")

                Button {
                    splitSelection()
                } label: {
                    Label("Split", systemImage: "arrow.triangle.branch")
                        .frame(maxWidth: .infinity)
                }
                .disabled(selection.count != 1 || document.selectedSegmentIds.isEmpty)
                .help("Move the selected segments to a new speaker")
            }

            Button {
                showNameFromContext = true
            } label: {
                Label("Name from Context", systemImage: "wand.and.stars")
                    .frame(maxWidth: .infinity)
            }
            .disabled(document.speakers.isEmpty)
            .help("Find speaker names in what is said, on this Mac")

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

    private var selectionCounter: some View {
        Text("Segments selected: \(document.selectedSegmentIds.count)")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private var assignButton: some View {
        Button("Assign") { assignSelection() }
            .disabled(selection.count != 1)
    }

    private var clearSelectionButton: some View {
        Button("Clear") { document.selectedSegmentIds = [] }
    }

    @ViewBuilder
    private func menu(for speaker: Speaker) -> some View {
        Button("Rename") { startRename(speaker) }
        Button("Identify as a Known Person…") { showEnroll = speaker }
        if speaker.personId != nil {
            Button("Detach from Profile") { document.detach(speakerId: speaker.id ?? -1) }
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
        renaming = speaker.id
        draftName = speaker.resolvedName
    }

    private func commitRename(_ speaker: Speaker) {
        defer { renaming = nil }
        guard let id = speaker.id, !draftName.isEmpty, draftName != speaker.resolvedName else { return }
        document.rename(speakerId: id, to: draftName, undoManager: undoManager)
    }

    private func mergeSelection() {
        let ids = Array(selection)
        guard let survivor = document.speakers.first(where: { ids.contains($0.id ?? -1) })?.id
        else { return }
        document.merge(speakerIds: ids, into: survivor, undoManager: undoManager)
        selection = [survivor]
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

    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""
    @State private var people: [VoiceLibrary.PersonSummary] = []
    @State private var suggestions: [VoiceLibrary.Candidate] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Identify “\(speaker.resolvedName)”").font(.headline)
            Text(
                "The voiceprint will be stored locally to recognize this person in your future files."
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
        document.enroll(speakerId: id, personName: trimmed)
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

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.undoManager) private var undoManager

    @State private var participants = ""
    @State private var proposals: [SpeakerNameInference.Proposal] = []
    @State private var chosen: Set<Int64> = []
    @State private var edited: [Int64: String] = [:]
    @State private var isWorking = false
    @State private var didRun = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Name Speakers from Context").font(.headline)
            // Le texte doit dire ce qui se passe vraiment : si l'utilisateur a branché un
            // service externe, c'est lui qui lira la transcription quand le modèle du
            // système n'est pas disponible. Promettre « rien ne sort » serait faux.
            Text(
                usesExternalService
                    ? String(
                        localized:
                            "The transcript is read by the external analysis service you turned on, so it leaves your Mac. Nothing is applied until you accept it.")
                    : String(
                        localized:
                            "The names people say in the recording are read on this Mac. Nothing is sent anywhere, and nothing is applied until you accept it.")
            )
            .font(.callout)
            .foregroundStyle(usesExternalService ? .orange : .secondary)
            .fixedSize(horizontal: false, vertical: true)

            TextField("Participants (optional, comma separated)", text: $participants)
                .textFieldStyle(.roundedBorder)
                .help("When you list the people present, only these names are proposed")

            if isWorking {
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

            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                if proposals.isEmpty {
                    Button("Find Names") { run() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(isWorking)
                } else {
                    Button("Apply") { apply() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(chosen.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    /// Vrai quand la déduction passera par le service externe : le modèle du système est
    /// indisponible et l'utilisateur a branché un service distant.
    private var usesExternalService: Bool {
        !LocalIntelligence.availability.isAvailable
            && model.settings.externalIntelligence.isEnabled
    }

    private func speakerName(_ speakerId: Int64) -> String {
        document.speakers.first { $0.id == speakerId }?.resolvedName ?? ""
    }

    private func run() {
        isWorking = true
        failure = nil
        let candidates = participants
            .components(separatedBy: CharacterSet(charactersIn: ",;"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        Task {
            do {
                let found = try await model.identifySpeakerNames(document, candidates: candidates)
                proposals = found
                // Un locuteur déjà nommé à la main, ou reconnu par sa voix, n'est pas coché :
                // une déduction ne doit pas défaire un travail fait.
                chosen = Set(
                    found.filter { proposal in
                        let speaker = document.speakers.first { $0.id == proposal.speakerId }
                        return speaker.map { !$0.isNamed && $0.personId == nil } ?? false
                    }.map(\.speakerId))
            } catch {
                failure = error.localizedDescription
            }
            didRun = true
            isWorking = false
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
