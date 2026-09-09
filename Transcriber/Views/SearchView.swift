import SwiftUI
import TranscriberCore

/// Recherche plein texte (ORG-04), filtrée (ORG-05) et par le sens (ORG-06).
struct SearchView: View {

    enum Mode: String, CaseIterable, Identifiable {
        case keywords, semantic
        var id: String { rawValue }
        var label: String {
            switch self {
            case .keywords: return String(localized: "Keywords")
            case .semantic: return String(localized: "By Meaning")
            }
        }
    }

    @Environment(AppModel.self) private var model
    @State private var mode: Mode = .keywords
    @State private var filters = SearchFilters()
    @State private var semanticResults: [SemanticIndex.Result] = []
    @State private var results: [SearchHit] = []
    @State private var noteResults: [NoteHit] = []
    @State private var options: (languages: [String], speakers: [String]) = ([], [])
    @State private var isIndexing = false
    /// Requête déjà passée au moteur, pour distinguer « rien trouvé » de « pas encore cherché ».
    @State private var searched: String?
    @State private var message: String?
    @State private var showFilters = false

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            resultList
        }
        .navigationTitle("Search")
        .task {
            options = model.filterOptions()
            filters.query = model.searchText
            run()
        }
    }

    // MARK: - Contrôles

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 240)
                .labelsHidden()
                .onChange(of: mode) { _, _ in run() }

                TextField("Word, phrase, or idea", text: $filters.query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(run)
                    // La recherche plein texte est locale et bornée : la relancer à chaque
                    // frappe coûte moins qu'un écran qui attend une validation sans le dire.
                    // La recherche par le sens calcule un vecteur et relit tout l'index à
                    // chaque appel : elle attend la validation, et l'écran l'annonce.
                    .onChange(of: filters.query) { _, _ in
                        if mode == .keywords {
                            run()
                        } else {
                            semanticResults = []
                            message = nil
                        }
                    }

                Button {
                    showFilters.toggle()
                } label: {
                    Label("Filters", systemImage: showFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .help("Restrict by folder, speaker, or language")
            }

            if showFilters { filterBar }

            if mode == .semantic {
                HStack(spacing: 8) {
                    if isIndexing {
                        ProgressView(value: model.indexingProgress)
                            .progressViewStyle(.linear)
                            .frame(width: 120)
                        Text("Indexing…").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(
                            "Semantic search finds a passage when you no longer remember its exact words. It requires a local index."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        Spacer()
                        Button("Index the Library") { buildIndex() }
                    }
                }
            }

            if let message {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(12)
    }

    private var filterBar: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                Picker("Folder", selection: $filters.folderId) {
                    Text("All").tag(Int64?.none)
                    ForEach(model.folderTree) { node in
                        Text(node.name).tag(Optional(node.id))
                    }
                }
                Picker("Speaker", selection: $filters.speakerName) {
                    Text("All").tag(String?.none)
                    ForEach(options.speakers, id: \.self) { Text($0).tag(Optional($0)) }
                }
                Picker("Language", selection: $filters.language) {
                    Text("All").tag(String?.none)
                    ForEach(options.languages, id: \.self) {
                        Text(LanguageDetector.displayName(for: $0)).tag(Optional($0))
                    }
                }
            }
            GridRow {
                Toggle("Uncertain Passages Only", isOn: $filters.onlyLowConfidence)
                    .gridCellColumns(2)
                Button("Reset") {
                    let query = filters.query
                    filters = SearchFilters()
                    filters.query = query
                    run()
                }
            }
        }
        .onChange(of: filters) { _, _ in run() }
    }

    // MARK: - Résultats

    @ViewBuilder
    private var resultList: some View {
        if mode == .semantic {
            if semanticResults.isEmpty {
                emptyState
            } else {
                List(semanticResults) { result in
                    Button {
                        model.open(
                            hit: SearchHit(
                                segmentId: result.segmentId, recordingId: result.recordingId,
                                recordingTitle: result.recordingTitle,
                                speakerName: result.speakerName, start: result.start,
                                snippet: result.text))
                        model.sidebarSelection = .library
                    } label: {
                        resultRow(
                            title: result.recordingTitle, speaker: result.speakerName,
                            start: result.start, text: Text(result.text),
                            trailing: String(format: "%.0f%%", locale: .current, result.similarity * 100))
                    }
                    .buttonStyle(.plain)
                }
            }
        } else if results.isEmpty && noteResults.isEmpty {
            emptyState
        } else {
            List {
                // Les notes viennent en tête : elles portent ce que l'utilisateur a écrit
                // lui-même, et elles sont peu nombreuses.
                if !noteResults.isEmpty {
                    Section("Notes") {
                        ForEach(noteResults) { hit in
                            Button {
                                model.selection = hit.recordingId
                                model.sidebarSelection = .library
                            } label: {
                                resultRow(
                                    title: hit.recordingTitle, speaker: nil, start: nil,
                                    text: highlighted(hit.snippet), trailing: nil)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if !results.isEmpty {
                    Section("Transcripts") {
                        ForEach(results) { hit in
                            Button {
                                model.open(hit: hit)
                                model.sidebarSelection = .library
                            } label: {
                                resultRow(
                                    title: hit.recordingTitle, speaker: hit.speakerName,
                                    start: hit.start, text: highlighted(hit.snippet),
                                    trailing: nil)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    /// Le cadre extensible n'est pas décoratif : `ContentUnavailableView` s'en tient à sa
    /// hauteur idéale, le `VStack` racine se replie alors sur son contenu et le volet de
    /// détail centre le tout. Les contrôles descendaient ainsi au milieu de la page dès que
    /// la liste était vide, alors qu'ils tiennent le haut dès qu'une `List` remplit l'espace.
    private var emptyState: some View {
        let trimmed = filters.query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Annoncer « aucun résultat » avant d'avoir cherché ferait conclure que le passage
        // n'existe pas, alors que la requête n'est même pas partie.
        let pending = !trimmed.isEmpty && trimmed != searched
        return ContentUnavailableView(
            trimmed.isEmpty || pending ? "Search" : "No Results",
            systemImage: "magnifyingglass",
            description: Text(
                trimmed.isEmpty
                    ? "Search for a word or an idea across all your transcripts."
                    : pending
                        ? "Press Return to search."
                        : "No passage matches “\(filters.query)”."))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// `start` est nul pour une note : elle ne se situe nulle part dans l'audio, afficher
    /// « 00:00 » laisserait croire à un passage du début.
    private func resultRow(
        title: String, speaker: String?, start: Double?, text: Text, trailing: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title).fontWeight(.medium)
                if let speaker { Text("· \(speaker)").foregroundStyle(.secondary) }
                Spacer()
                if let trailing {
                    Text(trailing).foregroundStyle(.secondary).monospacedDigit()
                }
                if let start {
                    Text(TranscriptExporter.timecode(start, includeMilliseconds: false))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "note.text").foregroundStyle(.secondary)
                }
            }
            .font(.callout)

            text.font(.body).foregroundStyle(.secondary).lineLimit(3)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 3)
    }

    /// Le moteur encadre les correspondances avec ⟦ ⟧ ; on les met en valeur.
    private func highlighted(_ snippet: String) -> Text {
        var result = Text(verbatim: "")
        var remainder = Substring(snippet)
        while let open = remainder.firstIndex(of: "⟦"), let close = remainder.firstIndex(of: "⟧"),
            open < close
        {
            result = result + Text(remainder[remainder.startIndex..<open])
            let match = remainder[remainder.index(after: open)..<close]
            result = result + Text(match).bold().foregroundColor(.primary)
            remainder = remainder[remainder.index(after: close)...]
        }
        return result + Text(remainder)
    }

    // MARK: - Actions

    private func run() {
        message = nil
        model.searchText = filters.query
        searched = filters.query.trimmingCharacters(in: .whitespacesAndNewlines)
        switch mode {
        case .keywords:
            results = model.search(filters: filters)
            // Une note ne vit pas dans la transcription : sans cette recherche, la promesse
            // « retrouvable depuis la bibliothèque » affichée sous l'éditeur était fausse.
            noteResults = model.searchNotes(filters.query)
        case .semantic:
            do {
                semanticResults = try model.semanticSearch(filters)
                if semanticResults.isEmpty, !filters.query.isEmpty {
                    message = String(localized: "No similar passage found. Consider indexing the library.")
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func buildIndex() {
        isIndexing = true
        Task {
            let outcome = await model.buildSemanticIndex()
            isIndexing = false
            message = outcome
            run()
        }
    }
}
