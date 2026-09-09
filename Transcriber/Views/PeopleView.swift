import SwiftUI
import TranscriberCore

/// Bibliothèque de voix : fiches des personnes reconnues d'un fichier à l'autre (VOX-03).
struct PeopleView: View {

    @Environment(AppModel.self) private var model

    @State private var people: [VoiceLibrary.PersonSummary] = []
    @State private var selection: Set<Int64> = []
    @State private var appearances: [SearchHit] = []
    @State private var showPurgeConfirmation = false
    /// Profils que la confirmation de suppression s'apprête à effacer.
    @State private var deletionTargets: [Int64] = []

    /// Profil unique désigné : la fiche détaillée n'a de sens que sur un seul.
    private var singleSelection: Int64? {
        selection.count == 1 ? selection.first : nil
    }

    var body: some View {
        // Sans hauteur imposée, le HSplitView se règle sur la hauteur de son contenu et se
        // retrouve centré au milieu du volet : la liste des personnes flottait à mi-écran.
        HSplitView {
            list
                .frame(minWidth: 220, idealWidth: 290, maxWidth: 400, maxHeight: .infinity)
            detail
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .confirmationDialog(
            deletionTargets.count == 1
                ? Text("Delete this profile?")
                : Text("Delete \(deletionTargets.count) profiles?"),
            isPresented: Binding(
                get: { !deletionTargets.isEmpty },
                set: { if !$0 { deletionTargets = [] } })
        ) {
            Button("Delete", role: .destructive) {
                delete(deletionTargets)
                deletionTargets = []
            }
            Button("Cancel", role: .cancel) { deletionTargets = [] }
        } message: {
            Text(
                "Their voiceprints are deleted. The transcripts and the names already assigned in your files are kept."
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
                    let targets = RecordingSelection.targets(
                        clicked: summary.person.id ?? -1, selection: selection,
                        visibleOrder: people.compactMap(\.person.id))
                    Button("Delete Profile", role: .destructive) {
                        deletionTargets = targets
                    }
                }
            }
        }
        .onDeleteCommand { deletionTargets = orderedSelection() }
        .onKeyPress(.deleteForward) {
            guard !selection.isEmpty else { return .ignored }
            deletionTargets = orderedSelection()
            return .handled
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

    /// Même montage que la bibliothèque : l'état vide reste monté et la fiche se superpose.
    /// Remplacer le sous-arbre de ce volet ferait retomber la liste des personnes sur son
    /// `minWidth`. Mesuré ici : 400 points à l'ouverture, 220 dès le premier clic.
    private var detail: some View {
        ContentUnavailableView(
            "No Profile Selected", systemImage: "person.crop.circle",
            description: Text("Choose a person to see their appearances.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(selectedSummary == nil ? 1 : 0)
        .accessibilityHidden(selectedSummary != nil)
        .overlay { selectedProfile }
    }

    /// Fiche désignée, `nil` dès que la sélection n'en compte pas exactement une.
    private var selectedSummary: VoiceLibrary.PersonSummary? {
        guard let selection = singleSelection else { return nil }
        return people.first(where: { $0.person.id == selection })
    }

    @ViewBuilder
    private var selectedProfile: some View {
        if let summary = selectedSummary {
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
        }
    }

    private func reload() {
        people = model.voiceLibrary.map { (try? $0.allPeople()) ?? [] } ?? []
        // Un profil supprimé ou fusionné doit quitter la sélection, sinon le compteur de la
        // confirmation annonce plus de fiches que la liste n'en contient.
        selection = RecordingSelection.pruned(selection, keeping: people.compactMap(\.person.id))
    }

    private func orderedSelection() -> [Int64] {
        RecordingSelection.ordered(selection, following: people.compactMap(\.person.id))
    }

    private func loadAppearances() {
        guard let selection = singleSelection, let library = model.voiceLibrary else {
            appearances = []
            return
        }
        appearances = (try? library.appearances(personId: selection)) ?? []
    }

    /// Un seul rechargement pour tout le lot : `reload` relit la bibliothèque de voix entière,
    /// l'appeler par profil rendrait la suppression d'une longue sélection visiblement lente.
    private func delete(_ ids: [Int64]) {
        guard let library = model.voiceLibrary else { return }
        for id in ids { try? library.deletePerson(id) }
        reload()
    }

    private func purge() {
        try? model.voiceLibrary?.purgeAll()
        reload()
        appearances = []
    }
}
