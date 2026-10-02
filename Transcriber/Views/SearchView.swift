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
    @State private var semanticOutcome: SemanticIndex.Outcome?
    @State private var semanticTask: Task<Void, Never>?
    @State private var isSearchingMeaning = false
    @State private var results: [SearchHit] = []
    @State private var noteResults: [NoteHit] = []
    @State private var titleResults: [NoteHit] = []
    @State private var options: (languages: [String], speakers: [String]) = ([], [])
    @State private var isIndexing = false
    @State private var indexProgress: Double = 0
    @State private var indexStatus: SemanticIndex.Status?
    /// Requête déjà passée au moteur, pour distinguer « rien trouvé » de « pas encore cherché ».
    @State private var searched: String?
    @State private var message: String?
    @State private var showFilters = false
    @State private var period: SearchPeriod = .any
    @State private var customStart = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
    @State private var customEnd = Date()
    /// Langues couvertes par la recherche par le sens, nommées dans la langue de l'interface.
    @State private var coveredLanguages: String?
    /// Motif d'un résultat vide, préparé avec le résultat.
    @State private var semanticEmptyMessage: String?

    /// Critères hors requête : leur changement relance la recherche, dans les deux modes.
    /// Observer `filters` en entier relançait la recherche par le sens à chaque frappe dès
    /// que la barre de filtres était ouverte.
    private var criteria: SearchFilters {
        var copy = filters
        copy.query = ""
        return copy
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            resultList
        }
        .navigationTitle("Search")
        .task {
            // La base rend ces listes dans l'ordre des octets (« Paul, Zoé, Élise ») et les
            // langues par code : on les range comme le Finder, sur ce qui s'affiche.
            let found = model.filterOptions()
            options = (
                languages: found.languages.sorted {
                    LanguageDetector.displayName(for: $0)
                        .localizedStandardCompare(LanguageDetector.displayName(for: $1))
                        == .orderedAscending
                },
                speakers: found.speakers.sorted {
                    $0.localizedStandardCompare($1) == .orderedAscending
                })
            filters.query = model.searchText
            run()
        }
        .task(id: mode) {
            guard mode == .semantic else { return }
            if coveredLanguages == nil { coveredLanguages = await Self.loadCoveredLanguages() }
            await loadIndexStatus()
        }
        .onChange(of: criteria) { _, _ in run() }
        .onDisappear { semanticTask?.cancel() }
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
                    // La recherche par le sens relit l'index à chaque appel : elle attend la
                    // validation, et l'écran l'annonce.
                    .onChange(of: filters.query) { _, _ in
                        if mode == .keywords {
                            run()
                        } else {
                            semanticTask?.cancel()
                            isSearchingMeaning = false
                            message = nil
                            // Un champ vidé n'attend rien : ses anciens résultats partent,
                            // l'écran revient à l'invitation.
                            if filters.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                semanticOutcome = nil
                                semanticEmptyMessage = nil
                                searched = nil
                            }
                        }
                    }

                Button {
                    showFilters.toggle()
                } label: {
                    Label("Filters", systemImage: showFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .help("Restrict by folder, tag, speaker, language, or date")
            }

            if showFilters { filterBar }

            if mode == .semantic { semanticHeader }
            if mode == .semantic, showsPreviousMeaningResults { meaningStatus }

            if let message {
                Text(message).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
    }

    private var filterBar: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                // Sous-dossiers compris, avec leur chemin : seuls les dossiers racine étaient
                // proposés, et filtrer sur l'un d'eux ignorait ce qu'il range plus bas.
                Picker("Folder", selection: $filters.folderId) {
                    Text("All").tag(Int64?.none)
                    ForEach(FolderNode.flattened(model.folderTree)) { entry in
                        Text(entry.path.joined(separator: " ▸ ")).tag(Optional(entry.id))
                    }
                }
                Picker("Tag", selection: tagSelection) {
                    Text("All").tag(Int64?.none)
                    ForEach(model.tags, id: \.tag.id) { entry in
                        Text(entry.tag.name).tag(entry.tag.id)
                    }
                }
                Picker("Speaker", selection: $filters.speakerName) {
                    Text("All").tag(String?.none)
                    ForEach(options.speakers, id: \.self) { Text($0).tag(Optional($0)) }
                }
            }
            GridRow {
                Picker("Language", selection: $filters.language) {
                    Text("All").tag(String?.none)
                    ForEach(options.languages, id: \.self) {
                        Text(LanguageDetector.displayName(for: $0)).tag(Optional($0))
                    }
                }
                Picker("Date", selection: $period) {
                    ForEach(SearchPeriod.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: period) { _, _ in applyPeriod() }
                if period == .custom {
                    HStack(spacing: 6) {
                        DatePicker("From", selection: $customStart, displayedComponents: .date)
                        DatePicker("To", selection: $customEnd, displayedComponents: .date)
                    }
                    .onChange(of: customStart) { _, _ in applyPeriod() }
                    .onChange(of: customEnd) { _, _ in applyPeriod() }
                }
            }
            GridRow {
                Toggle("Uncertain Passages Only", isOn: $filters.onlyLowConfidence)
                    .gridCellColumns(2)
                Button("Reset") {
                    let query = filters.query
                    filters = SearchFilters()
                    filters.query = query
                    period = .any
                }
            }
        }
    }

    private var tagSelection: Binding<Int64?> {
        Binding(
            get: { filters.tagIds.first },
            set: { filters.tagIds = $0.map { [$0] } ?? [] })
    }

    /// Bornes calculées par le cœur (`SearchFilters.setPeriod`), où elles sont testées.
    private func applyPeriod() {
        filters.setPeriod(period, customStart: customStart, customEnd: customEnd)
    }

    /// Ce que couvre l'index, et ce qui reste à faire. Un traitement terminé indexe déjà son
    /// enregistrement : le bouton ne s'affiche que s'il reste quelque chose à indexer, pour
    /// ne pas laisser croire qu'il faut le relancer après chaque traitement.
    @ViewBuilder
    private var semanticHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(
                [
                    String(
                        localized:
                            "Search by meaning finds a passage when you no longer remember its exact words."
                    ),
                    coveredLanguages.map { String(localized: "Covered languages: \($0).") },
                ]
                .compactMap { $0 }.joined(separator: " ")
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                if isIndexing {
                    ProgressView(value: indexProgress)
                        .progressViewStyle(.linear)
                        .frame(width: 120)
                    Text("Indexing…").font(.caption).foregroundStyle(.secondary)
                } else if let status = indexStatus {
                    if status.isUpToDate {
                        Label("Every finished transcript is indexed.", systemImage: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(status.staleRecordingIds.count) transcripts are not indexed yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Index Now") { buildIndex() }
                            .controlSize(.small)
                    }
                }
                Spacer()
            }

            if let status = indexStatus, !status.unsupportedRecordings.isEmpty {
                Text(
                    "Not covered: \(Self.unsupportedList(status.unsupportedRecordings)). These transcripts are found by keywords only."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Vrai quand la liste montre les résultats d'une recherche par le sens qui ne correspond
    /// plus au champ : nouvelle requête pas encore validée, ou en cours.
    ///
    /// Modifier la requête laissait les passages précédents affichés sans rien dire, et
    /// l'invite comme l'indicateur d'attente ne vivaient que dans l'état vide : l'écran
    /// montrait des résultats qui ne répondaient plus au champ.
    private var showsPreviousMeaningResults: Bool {
        guard semanticOutcome?.results.isEmpty == false else { return false }
        return isSearchingMeaning
            || SearchFeedback.meaning(query: filters.query, searched: searched) == .awaitingSubmission
    }

    @ViewBuilder
    private var meaningStatus: some View {
        HStack(spacing: 6) {
            if isSearchingMeaning {
                ProgressView().controlSize(.small)
                Text("Searching…")
            } else {
                Image(systemName: "return").accessibilityHidden(true)
                Text("Press Return to search.")
            }
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    /// « néerlandais (3), japonais (1) », nommés dans la langue de l'interface.
    private static func unsupportedList(_ counts: [String: Int]) -> String {
        let items = counts.map { code, count in
            (name: LanguageDetector.displayName(for: code), count: count)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        .map { "\($0.name) (\($0.count))" }
        return ListFormatter.localizedString(byJoining: items)
    }

    // MARK: - Résultats

    @ViewBuilder
    private var resultList: some View {
        if mode == .semantic {
            if let outcome = semanticOutcome, !outcome.results.isEmpty {
                let relevance = SemanticIndex.relativeRelevance(of: outcome.results)
                // Atténués tant qu'ils ne répondent plus au champ, mais gardés : les vider
                // ferait perdre un passage qu'on regardait pour une frappe de trop.
                List(outcome.results) { result in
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
                            relevance: relevance[result.segmentId])
                    }
                    .buttonStyle(.plain)
                }
                .opacity(showsPreviousMeaningResults ? 0.45 : 1)
            } else {
                emptyState
            }
        } else if results.isEmpty && noteResults.isEmpty && titleResults.isEmpty {
            emptyState
        } else {
            List {
                // Les titres d'abord : un fichier se cherche souvent par le nom qu'on lui a
                // donné, que la transcription ne contient pas.
                if !titleResults.isEmpty {
                    Section("Recordings") {
                        ForEach(titleResults) { hit in
                            Button {
                                model.selection = hit.recordingId
                                model.sidebarSelection = .library
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "waveform")
                                        .foregroundStyle(.secondary)
                                        .accessibilityHidden(true)
                                    highlighted(hit.snippet).fontWeight(.medium)
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                                .padding(.vertical, 3)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                // Les notes ensuite : elles portent ce que l'utilisateur a écrit lui-même,
                // et elles sont peu nombreuses.
                if !noteResults.isEmpty {
                    Section("Notes") {
                        ForEach(noteResults) { hit in
                            Button {
                                model.selection = hit.recordingId
                                model.sidebarSelection = .library
                            } label: {
                                resultRow(
                                    title: hit.recordingTitle, speaker: nil, start: nil,
                                    text: highlighted(hit.snippet), relevance: nil)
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
                                    relevance: nil)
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
    @ViewBuilder
    private var emptyState: some View {
        if mode == .semantic, isSearchingMeaning {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let feedback =
                mode == .semantic
                ? SearchFeedback.meaning(query: filters.query, searched: searched)
                : SearchFeedback.keywords(filters: filters, searched: searched)
            ContentUnavailableView(
                feedback == .noMatch ? "No Results" : "Search",
                systemImage: "magnifyingglass",
                description: Text(description(for: feedback)))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func description(for feedback: SearchFeedback) -> String {
        switch feedback {
        case .invitation:
            return String(localized: "Search for a word or an idea across all your transcripts.")
        case .needsMoreCharacters:
            return String(localized: "Type at least two characters to search.")
        case .awaitingSubmission:
            return String(localized: "Press Return to search.")
        case .noMatch:
            if mode == .semantic {
                // Le vrai motif : langue non couverte, rien d'indexé, requête sans mot porteur
                // de sens. Le conseil d'indexer s'affichait même quand il n'y changeait rien.
                return semanticEmptyMessage
                    ?? String(localized: "No passage matches “\(filters.query)”.")
            }
            return String(localized: "No passage matches “\(filters.query)”.")
        }
    }

    /// `start` est nul pour une note : elle ne se situe nulle part dans l'audio, afficher
    /// « 00:00 » laisserait croire à un passage du début.
    private func resultRow(
        title: String, speaker: String?, start: Double?, text: Text, relevance: Double?
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title).fontWeight(.medium)
                if let speaker { Text("· \(speaker)").foregroundStyle(.secondary) }
                Spacer()
                if let relevance { RelevanceBar(value: relevance) }
                if let start {
                    Text(TranscriptExporter.timecode(start, includeMilliseconds: false))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "note.text")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Note")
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
        let trimmed = filters.query.trimmingCharacters(in: .whitespacesAndNewlines)
        switch mode {
        case .keywords:
            searched = trimmed
            results = model.search(filters: filters)
            // Une note ne vit pas dans la transcription : sans cette recherche, la promesse
            // « retrouvable depuis la bibliothèque » affichée sous l'éditeur était fausse.
            noteResults = model.searchNotes(filters.query)
            titleResults = model.searchTitles(filters: filters)
        case .semantic:
            semanticTask?.cancel()
            guard !trimmed.isEmpty else {
                semanticOutcome = nil
                semanticEmptyMessage = nil
                searched = nil
                isSearchingMeaning = false
                return
            }
            let current = filters
            isSearchingMeaning = true
            // Hors du fil principal : l'appel synchrone figeait la fenêtre le temps de relire
            // tout l'index.
            semanticTask = Task {
                do {
                    let outcome = try await model.semanticSearchOutcome(current)
                    let explanation = await Self.explain(outcome.emptyReason)
                    guard !Task.isCancelled else { return }
                    semanticOutcome = outcome
                    semanticEmptyMessage = explanation
                    searched = trimmed
                    isSearchingMeaning = false
                    if outcome.refreshedRecordings > 0 || outcome.pendingRecordings > 0 {
                        await loadIndexStatus()
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    semanticOutcome = nil
                    semanticEmptyMessage = nil
                    searched = trimmed
                    isSearchingMeaning = false
                    message = error.localizedDescription
                }
            }
        }
    }

    private func loadIndexStatus() async {
        indexStatus = await model.loadSemanticIndexStatus()
    }

    /// Hors du fil principal : savoir si une langue est couverte charge son plongement de
    /// mots, et la liste passe en revue les vingt-cinq langues de transcription.
    private nonisolated static func loadCoveredLanguages() async -> String {
        SemanticIndex.supportedLanguagesList()
    }

    /// Même raison : le motif « langue non couverte » cite la liste des langues couvertes.
    private nonisolated static func explain(_ reason: SemanticIndex.EmptyReason?) async -> String? {
        reason?.message
    }

    private func buildIndex() {
        isIndexing = true
        indexProgress = 0
        Task {
            do {
                _ = try await model.refreshSemanticIndex { fraction in
                    Task { @MainActor in indexProgress = fraction }
                }
            } catch {
                message = error.localizedDescription
            }
            isIndexing = false
            await loadIndexStatus()
            if mode == .semantic, searched != nil { run() }
        }
    }
}

/// Pertinence d'un passage rapportée au meilleur résultat de la liste.
///
/// La similarité brute n'est pas un pourcentage : une reformulation fidèle tourne autour de
/// 0,3. Affichée en « 31 % », elle faisait passer le meilleur résultat pour médiocre.
struct RelevanceBar: View {

    let value: Double

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.quaternary)
            Capsule().fill(.secondary).frame(width: 36 * max(0.08, min(1, value)))
        }
        .frame(width: 36, height: 4)
        .help("Relevance compared with the best result")
        .accessibilityElement()
        .accessibilityLabel("Relevance")
        .accessibilityValue(Text("\(Int((value * 100).rounded())) percent of the best result"))
    }
}

extension SearchPeriod {
    var label: String {
        switch self {
        case .any: return String(localized: "Any Date")
        case .week: return String(localized: "Past Week")
        case .month: return String(localized: "Past Month")
        case .year: return String(localized: "Past Year")
        case .custom: return String(localized: "Custom Range")
        }
    }
}
