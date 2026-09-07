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
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let id = speaker.id else { return }
        document.enroll(speakerId: id, personName: trimmed)
        dismiss()
    }
}
