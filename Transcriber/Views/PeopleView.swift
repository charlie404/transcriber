import SwiftUI
import TranscriberCore

/// Bibliothèque de voix : fiches des personnes reconnues d'un fichier à l'autre (VOX-03).
struct PeopleView: View {

    @Environment(AppModel.self) private var model

    @State private var people: [VoiceLibrary.PersonSummary] = []
    @State private var selection: Int64?
    @State private var appearances: [SearchHit] = []
    @State private var showPurgeConfirmation = false

    var body: some View {
        HSplitView {
            list
                .frame(minWidth: 260, idealWidth: 300, maxWidth: 400)
            detail
                .frame(minWidth: 400)
        }
        .navigationTitle("People")
        .toolbar {
            ToolbarItem {
                Button(role: .destructive) {
                    showPurgeConfirmation = true
                } label: {
                    Label("Erase All", systemImage: "trash")
                }
                .help("Delete all remembered voiceprints")
            }
        }
        .confirmationDialog(
            "Erase the voice library?", isPresented: $showPurgeConfirmation
        ) {
            Button("Erase All", role: .destructive) { purge() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "All voiceprints and profiles will be permanently deleted. The transcripts and the names already assigned in your files are kept."
            )
        }
        .task { reload() }
        .onChange(of: selection) { _, _ in loadAppearances() }
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(people) { summary in
                VStack(alignment: .leading, spacing: 3) {
                    Text(summary.person.name).fontWeight(.medium)
                    HStack(spacing: 6) {
                        Text("Files: \(summary.recordingCount)")
                        Text(verbatim: "·")
                        Text("Voiceprints: \(summary.embeddingCount)")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .tag(summary.person.id ?? -1)
                .contextMenu {
                    Button("Delete Profile", role: .destructive) {
                        delete(summary.person.id)
                    }
                }
            }
        }
        .overlay {
            if people.isEmpty {
                ContentUnavailableView(
                    "No People", systemImage: "person.2",
                    description: Text(
                        "Name a speaker in a transcript to remember their voice."))
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let selection, let summary = people.first(where: { $0.person.id == selection }) {
            VStack(alignment: .leading, spacing: 12) {
                Text(summary.person.name).font(.title2.bold())
                HStack(spacing: 14) {
                    Label("Files: \(summary.recordingCount)", systemImage: "waveform")
                    Label(
                        TranscriptExporter.timecode(
                            summary.totalSpeakingTime, includeMilliseconds: false),
                        systemImage: "clock")
                    Label("Voiceprints: \(summary.embeddingCount)", systemImage: "waveform.badge.mic")
                }
                .font(.callout)
                .foregroundStyle(.secondary)

                Divider()
                Text("Appearances").font(.headline)

                List(appearances) { hit in
                    Button {
                        model.open(hit: hit)
                        model.sidebarSelection = .library
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(hit.recordingTitle).font(.callout.weight(.medium))
                                Spacer()
                                Text(
                                    TranscriptExporter.timecode(hit.start, includeMilliseconds: false)
                                )
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            }
                            Text(hit.snippet).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        } else {
            ContentUnavailableView(
                "No Profile Selected", systemImage: "person.crop.circle",
                description: Text("Choose a person to see their appearances."))
        }
    }

    private func reload() {
        people = model.voiceLibrary.map { (try? $0.allPeople()) ?? [] } ?? []
    }

    private func loadAppearances() {
        guard let selection, let library = model.voiceLibrary else {
            appearances = []
            return
        }
        appearances = (try? library.appearances(personId: selection)) ?? []
    }

    private func delete(_ id: Int64?) {
        guard let id, let library = model.voiceLibrary else { return }
        try? library.deletePerson(id)
        reload()
    }

    private func purge() {
        try? model.voiceLibrary?.purgeAll()
        reload()
        appearances = []
    }
}
