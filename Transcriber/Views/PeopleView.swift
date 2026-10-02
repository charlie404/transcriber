import SwiftUI
import TranscriberCore

/// Bibliothèque de voix : fiches des personnes reconnues d'un fichier à l'autre (VOX-03).
struct PeopleView: View {

    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager

    @State private var people: [VoiceLibrary.PersonSummary] = []
    /// Fiche en cours de renommage, et nom saisi.
    @State private var renaming: VoiceLibrary.PersonSummary?
    @State private var newName = ""
    @State private var failure: String?
    @State private var undoTarget = ProfileUndoTarget()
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
        //
        // Mêmes bornes de liste que la bibliothèque, pour que le diviseur tombe au même endroit
        // d'un écran à l'autre ; le plancher de la fiche fait reculer la liste quand la fenêtre
        // rétrécit, au lieu de laisser la liste garder sa largeur et la fiche déborder.
        HSplitView {
            list
                .frame(minWidth: 240, idealWidth: 300, maxWidth: 420, maxHeight: .infinity)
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
        // Un nom mal tapé à l'enrôlement ne se corrigeait qu'en supprimant la fiche et ses
        // empreintes.
        .alert(
            "Rename the Profile",
            isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
            presenting: renaming
        ) { summary in
            TextField("Name", text: $newName)
            Button("Rename") { rename(summary) }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: { _ in
            Text(
                "Speakers who still carry the old name in your transcripts take the new one. A name you gave a speaker separately is kept."
            )
        }
        .alert(
            "The profile could not be renamed",
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
        ) {
            Button("OK") { failure = nil }
        } message: {
            Text(failure ?? "")
        }
        .task { reload() }
        .onChange(of: selection) { _, _ in loadAppearances() }
    }

    private func startRenaming(_ summary: VoiceLibrary.PersonSummary) {
        newName = summary.person.name
        renaming = summary
    }

    /// Renomme la fiche et les locuteurs qui portent encore son nom, en une opération que
    /// ⌘Z défait.
    private func rename(_ summary: VoiceLibrary.PersonSummary) {
        defer { renaming = nil }
        guard let id = summary.person.id, let operations = model.speakerOperations else { return }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != summary.person.name else { return }
        do {
            let token = try operations.renamePerson(personId: id, to: name)
            undoTarget.register(
                token, name: String(localized: "Rename Profile"), operations: operations,
                undoManager: undoManager
            ) { touched in
                reload()
                refreshExportedNotes(of: touched)
            }
            refreshExportedNotes(of: token.recordingIds)
        } catch {
            failure = error.localizedDescription
        }
        reload()
    }

    /// Le nouveau nom passe dans les transcriptions de chaque fichier où la personne parle :
    /// les notes de l'export automatique de ces fichiers sont réécrites, comme après un
    /// nommage dans le volet de détail.
    private func refreshExportedNotes(of recordingIds: Set<Int64>) {
        for id in recordingIds.sorted() { model.refreshExportedNote(recordingId: id) }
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
                    Button("Rename…") { startRenaming(summary) }
                    Divider()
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
                // Nommer un locuteur ne mémorise aucune voix : l'ancien texte poussait à ce
                // geste, et la bibliothèque de voix paraissait en panne.
                ContentUnavailableView(
                    "No People", systemImage: "person.2",
                    description: Text(
                        "In a transcript, right-click a speaker and choose “Identify as a Known Person…” to remember their voice and recognize them in your next files."))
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
                HStack {
                    Text(summary.person.name).font(.title2.bold())
                    Spacer()
                    Button("Rename…") { startRenaming(summary) }
                }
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

/// Cible d'annulation des opérations sur les fiches, qui n'appartiennent à aucun document.
@MainActor
final class ProfileUndoTarget {

    /// Inscrit le jeton ; son annulation inscrit le jeton inverse, qui donne ⇧⌘Z.
    ///
    /// - Parameter onChange: reçoit les enregistrements que l'annulation ou le rétablissement
    ///   vient de toucher.
    func register(
        _ token: SpeakerOperations.UndoToken, name: String, operations: SpeakerOperations,
        undoManager: UndoManager?, onChange: @escaping @MainActor (Set<Int64>) -> Void
    ) {
        guard !token.isEmpty, let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                guard let inverse = try? operations.revert(token) else { return }
                target.register(
                    inverse, name: name, operations: operations, undoManager: undoManager,
                    onChange: onChange)
                onChange(inverse.recordingIds)
            }
        }
        undoManager.setActionName(name)
    }
}
