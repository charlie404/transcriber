import Foundation
import NaturalLanguage

// MARK: - Répondeurs

/// Ce qui produit une réponse à une invite : le modèle de macOS, un service, ou un double de
/// test. Tout le reste (budgets, tranches, garde contre la recopie) vit dans `AnalysisRunner`,
/// une seule fois pour tous les moteurs.
public protocol AnalysisResponder: Sendable {
    func respond(to request: IntelligencePrompts.Request) async throws -> AnalysisCompletion
}

/// Une réponse, et si le moteur l'a coupée faute de place.
public struct AnalysisCompletion: Sendable, Equatable {
    public var text: String
    /// Vrai quand le moteur a arrêté la réponse sur sa limite de longueur : une réponse
    /// tronquée se lit sinon comme une réponse courte, et rien ne dit qu'il en manque.
    public var isTruncated: Bool

    public init(text: String, isTruncated: Bool = false) {
        self.text = text
        self.isTruncated = isTruncated
    }
}

/// Le modèle de langue de macOS.
struct SystemModelResponder: AnalysisResponder {
    func respond(to request: IntelligencePrompts.Request) async throws -> AnalysisCompletion {
        AnalysisCompletion(
            text: try await LocalIntelligence.respondWithSystemModel(
                instructions: request.instructions, prompt: request.prompt))
    }
}

// MARK: - Fenêtres

/// Ce qu'un moteur peut lire en une fois, en caractères de transcription.
///
/// Le budget dépend du moteur. Celui du modèle de macOS est mesuré : sa fenêtre de 4 096
/// jetons est partagée entre invite et réponse, d'où 4 000 caractères pour le compte rendu
/// et 6 500 pour le résumé. L'appliquer aussi à Claude, à OpenAI ou à un Ollama de
/// 32 milliards de paramètres réduisait une réunion d'une heure à sa première et sa dernière
/// minute et à quelques lignes prises de loin en loin, alors que leur fenêtre la tenait
/// entière.
public struct AnalysisWindow: Sendable, Equatable {
    public var summary: Int
    public var digest: Int
    public var answer: Int
    public var title: Int
    public var speakerNames: Int
    /// Tours de conversation rappelés, pris sur le budget de la question.
    public var history: Int
    /// Taille d'une tranche quand la transcription ne tient pas d'un bloc dans le résumé.
    public var partialSummary: Int
    /// Texte source d'un lot de traduction : la réponse est aussi longue que lui.
    public var translation: Int
    /// Nombre de tranches au plus. Au-delà, chaque tranche est condensée, et la part lue est
    /// dite à l'utilisateur.
    public var maximumParts: Int

    public init(
        summary: Int, digest: Int, answer: Int, title: Int, speakerNames: Int, history: Int,
        partialSummary: Int, translation: Int, maximumParts: Int
    ) {
        self.summary = summary
        self.digest = digest
        self.answer = answer
        self.title = title
        self.speakerNames = speakerNames
        self.history = history
        self.partialSummary = partialSummary
        self.translation = translation
        self.maximumParts = maximumParts
    }

    /// Modèle de macOS. Douze tranches couvrent environ 70 000 caractères, soit une heure et
    /// quart de parole, en une à deux minutes de traitement.
    public static let systemModel = AnalysisWindow(
        summary: LocalIntelligence.Budget.summary, digest: LocalIntelligence.Budget.digest,
        answer: LocalIntelligence.Budget.answer, title: LocalIntelligence.Budget.title,
        speakerNames: LocalIntelligence.Budget.speakerNames,
        history: LocalIntelligence.Budget.history, partialSummary: 6000, translation: 2500,
        maximumParts: 12)

    /// Ollama, avec la fenêtre de 8 192 jetons que la requête demande (`num_ctx`). Sans cette
    /// demande, Ollama s'en tient à sa fenêtre par défaut et coupe le début de l'invite sans
    /// rien dire : c'est la transcription qui disparaissait.
    public static let localService = AnalysisWindow(
        summary: 16_000, digest: 12_000, answer: 14_000, title: 16_000, speakerNames: 16_000,
        history: 3000, partialSummary: 16_000, translation: 6000, maximumParts: 12)

    /// API d'Anthropic et d'OpenAI, Claude Code et Codex : des fenêtres de plus de cent mille
    /// jetons. 120 000 caractères tiennent deux heures de parole ; la traduction reste en lots
    /// de 8 000 caractères, la réponse étant bornée à 4 096 jetons chez Anthropic.
    public static let largeContext = AnalysisWindow(
        summary: 120_000, digest: 100_000, answer: 100_000, title: 30_000, speakerNames: 40_000,
        history: 8000, partialSummary: 100_000, translation: 8000, maximumParts: 6)

    /// Fenêtre du moteur effectivement choisi.
    public static func `for`(_ route: AnalysisEngine.Route) -> AnalysisWindow {
        switch route.engine {
        case .systemModel, .none:
            return .systemModel
        case .externalService:
            return route.configuration.provider == .ollama ? .localService : .largeContext
        }
    }
}

// MARK: - Résultats

/// Part de la transcription qu'une analyse a réellement lue.
public struct TranscriptCoverage: Sendable, Equatable {

    public enum Method: Sendable, Equatable {
        /// La transcription entière, d'un bloc.
        case whole
        /// Tranche par tranche, puis fusion.
        case parts
        /// Le début, la fin et un échantillon régulier du milieu.
        case excerpt
        /// Le début et la fin seulement, là où l'on se présente et où l'on se salue : c'est ce
        /// que lit la déduction des noms.
        case beginningAndEnd
        /// Les passages les plus proches de la question posée.
        case relevantPassages
    }

    public var method: Method
    public var readCharacters: Int
    public var totalCharacters: Int
    /// Appels au moteur qui ont lu de la transcription.
    public var passes: Int

    public init(method: Method, readCharacters: Int, totalCharacters: Int, passes: Int) {
        self.method = method
        self.readCharacters = min(readCharacters, totalCharacters)
        self.totalCharacters = totalCharacters
        self.passes = passes
    }

    public var fraction: Double {
        totalCharacters == 0 ? 1 : min(1, Double(readCharacters) / Double(totalCharacters))
    }

    public var isComplete: Bool { readCharacters >= totalCharacters }

    /// Phrase qui dit ce qui a été lu, quand ce n'est pas tout. Sans elle, un résumé fondé sur
    /// un dixième d'une réunion se présentait comme le résumé de la réunion.
    public var notice: String? {
        guard !isComplete else { return nil }
        let percent = max(1, Int((fraction * 100).rounded()))
        switch method {
        case .relevantPassages:
            return String(
                format: NSLocalizedString(
                    "analysis.coverage.relevant", bundle: .module,
                    value: "Based on the passages closest to the question, %lld%% of the transcript.",
                    comment: ""), percent)
        case .parts:
            return String(
                format: NSLocalizedString(
                    "analysis.coverage.parts", bundle: .module,
                    value: "Based on %1$lld%% of the transcript, read in %2$lld parts.",
                    comment: ""), percent, passes)
        case .beginningAndEnd:
            // Annoncer un échantillon du milieu qui n'a pas été lu ferait croire qu'un nom
            // prononcé en cours d'enregistrement a pu être trouvé.
            return String(
                format: NSLocalizedString(
                    "analysis.coverage.beginningAndEnd", bundle: .module,
                    value: "Based on an excerpt, %lld%% of the transcript: its beginning and its end.",
                    comment: ""), percent)
        case .whole, .excerpt:
            return String(
                format: NSLocalizedString(
                    "analysis.coverage.excerpt", bundle: .module,
                    value:
                        "Based on an excerpt, %lld%% of the transcript: its beginning, its end and regular samples in between.",
                    comment: ""), percent)
        }
    }
}

/// Avancement d'une analyse en plusieurs appels.
public struct AnalysisProgress: Sendable, Equatable {
    public var completed: Int
    public var total: Int

    public var fraction: Double { total == 0 ? 0 : min(1, Double(completed) / Double(total)) }
}

/// Ce qu'une analyse rend, avec de quoi dire comment elle a été faite.
public struct AnalysisResult<Value: Sendable>: Sendable {
    public var value: Value
    public var coverage: TranscriptCoverage
    /// Moteur qui a répondu et ce qu'est devenu le contenu.
    public var privacy: AnalysisEngine.Privacy
    public var isTruncated: Bool
    /// Avertissement quand le modèle de macOS ne revendique pas la langue de la transcription.
    public var languageNotice: String?

    public var truncationNotice: String? {
        isTruncated
            ? NSLocalizedString(
                "analysis.truncated", bundle: .module,
                value: "The engine stopped this answer at its length limit: it may be incomplete.",
                comment: "")
            : nil
    }
}

/// Traduction d'une transcription, segment par segment.
public struct TranscriptTranslation: Sendable, Equatable {
    public var languageCode: String
    /// Texte traduit, par identifiant de segment.
    public var segments: [Int64: String]
    /// Segments que le moteur n'a pas rendus, même redemandés seuls.
    public var missingSegmentIds: [Int64]
}

// MARK: - Exécution

/// Exécute les analyses avec le moteur choisi, en tenant compte de ce qu'il peut lire.
///
/// L'interface et la ligne de commande passent par ici : le résumé, le compte rendu, la
/// question, les noms, le titre et la traduction suivent ainsi la même règle de budget, la
/// même garde contre la recopie, et la même déclaration de ce qui a été lu, quel que soit le
/// moteur. Une tâche annulée s'arrête avant l'appel suivant.
public struct AnalysisRunner: Sendable {

    public let route: AnalysisEngine.Route
    public let window: AnalysisWindow
    let responder: (any AnalysisResponder)?

    public init(route: AnalysisEngine.Route) {
        self.route = route
        self.window = .for(route)
        switch route.engine {
        case .systemModel: responder = SystemModelResponder()
        case .externalService: responder = ExternalIntelligence(configuration: route.configuration)
        case .none: responder = nil
        }
    }

    public init(
        configuration: ExternalIntelligence.Configuration,
        systemAvailability: LocalIntelligence.Availability = LocalIntelligence.availability
    ) {
        self.init(
            route: AnalysisEngine.resolve(
                configuration: configuration, systemAvailability: systemAvailability))
    }

    init(route: AnalysisEngine.Route, responder: any AnalysisResponder, window: AnalysisWindow) {
        self.route = route
        self.responder = responder
        self.window = window
    }

    /// Le modèle de macOS seul, comme le demande la ligne de commande.
    public static var systemModel: AnalysisRunner {
        AnalysisRunner(configuration: .init(isEnabled: false))
    }

    public typealias ProgressHandler = @Sendable (AnalysisProgress) -> Void

    // MARK: Résumé

    /// Résumé, tranche par tranche quand la transcription dépasse la fenêtre du moteur.
    ///
    /// `maximumWords` borne la longueur demandée ; elle reste aussi bornée par un tiers de la
    /// transcription.
    public func summarize(
        _ document: TranscriptDocument, maximumWords: Int? = nil, language: String? = nil,
        progress: ProgressHandler? = nil
    ) async throws -> AnalysisResult<String> {
        let responder = try requireResponder()
        let language = language ?? document.recording.language
        let lines = TranscriptLines(document, timecodes: false)
        let speakers = Self.speakerNames(document)
        let words = min(
            maximumWords ?? 180,
            IntelligencePrompts.summaryWordLimit(transcriptWords: Self.wordCount(document)))
        var calls = Calls(progress: progress)

        if lines.totalCharacters <= window.summary {
            calls.total = 1
            let text = try await calls.run(
                responder,
                IntelligencePrompts.summary(
                    transcript: lines.joined, maximumWords: words, language: language,
                    speakers: speakers))
            return result(
                text, calls: calls, document: document,
                coverage: .init(
                    method: .whole, readCharacters: lines.totalCharacters,
                    totalCharacters: lines.totalCharacters, passes: 1))
        }

        let parts = lines.parts(limit: window.partialSummary, maximum: window.maximumParts)
        // La fusion doit tenir dans la fenêtre : chaque résumé partiel est d'autant plus court
        // que les tranches sont nombreuses.
        let partialWords = max(30, min(120, window.summary / 8 / max(1, parts.count)))
        calls.total = parts.count + 1
        var partials: [String] = []
        var read = 0
        for (index, part) in parts.enumerated() {
            do {
                partials.append(
                    try await calls.run(
                        responder,
                        IntelligencePrompts.partialSummary(
                            transcript: part.text, part: index + 1, of: parts.count,
                            maximumWords: partialWords, language: language, speakers: speakers)))
                read += part.read
            } catch where Self.isRefusal(error) {
                continue
            }
        }
        guard !partials.isEmpty else { throw TranscriberError.contentRefused }
        let merged = try await merge(
            partials, maximumWords: words, language: language, speakers: speakers,
            responder: responder, calls: &calls)
        return result(
            merged, calls: calls, document: document,
            coverage: .init(
                method: .parts, readCharacters: read, totalCharacters: lines.totalCharacters,
                passes: partials.count))
    }

    /// Vrai pour un refus du garde-fou.
    ///
    /// Le garde-fou du modèle de macOS juge chaque invite à part : sur une longue transcription,
    /// il peut écarter une tranche et laisser passer les onze autres. Faire échouer toute
    /// l'analyse pour une tranche jetterait le travail fait sur le reste ; la tranche est
    /// sautée, et la part lue le dit.
    static func isRefusal(_ error: Error) -> Bool {
        if case TranscriberError.contentRefused = error { return true }
        return false
    }

    /// Fusionne des résumés partiels, par étages tant qu'ils ne tiennent pas ensemble dans la
    /// fenêtre.
    private func merge(
        _ partials: [String], maximumWords: Int, language: String?, speakers: [String],
        responder: any AnalysisResponder, calls: inout Calls
    ) async throws -> String {
        var current = partials.filter { !$0.isEmpty }
        guard current.count > 1 else { return current.first ?? "" }
        let budget = window.summary
        while current.count > 1 {
            if current.reduce(0, { $0 + $1.count + 12 }) <= budget {
                return try await calls.run(
                    responder,
                    IntelligencePrompts.mergedSummary(
                        partials: current, maximumWords: maximumWords, language: language,
                        speakers: speakers))
            }
            var batches: [[String]] = []
            var batch: [String] = []
            var length = 0
            for partial in current {
                if !batch.isEmpty, length + partial.count + 12 > budget {
                    batches.append(batch)
                    batch = []
                    length = 0
                }
                batch.append(partial)
                length += partial.count + 12
            }
            if !batch.isEmpty { batches.append(batch) }
            if batches.count == current.count {
                // Chaque résumé dépasse à lui seul sa part de fenêtre : on les raccourcit
                // plutôt que de boucler sans avancer.
                let share = max(200, budget / current.count - 12)
                current = current.map { String($0.prefix(share)) }
                continue
            }
            calls.total += batches.count
            var next: [String] = []
            for batch in batches {
                if batch.count == 1 {
                    next.append(batch[0])
                } else {
                    next.append(
                        try await calls.run(
                            responder,
                            IntelligencePrompts.mergedSummary(
                                partials: batch, maximumWords: maximumWords, language: language,
                                speakers: speakers)))
                }
            }
            current = next
        }
        return current.first ?? ""
    }

    // MARK: Compte rendu

    /// Décisions, actions et questions, tranche par tranche au besoin. Les listes des tranches
    /// sont mises bout à bout dans l'ordre, sans doublon ; leurs synthèses sont fusionnées.
    public func digest(
        _ document: TranscriptDocument, language: String? = nil,
        progress: ProgressHandler? = nil
    ) async throws -> AnalysisResult<LocalIntelligence.MeetingDigest> {
        let responder = try requireResponder()
        let language = language ?? document.recording.language
        let lines = TranscriptLines(document, timecodes: true)
        let speakers = Self.speakerNames(document)
        var calls = Calls(progress: progress)

        if lines.totalCharacters <= window.digest {
            calls.total = 1
            let transcript = lines.joined
            let answer = try await calls.runWithoutQuoting(
                responder,
                IntelligencePrompts.digest(
                    transcript: transcript, language: language, speakers: speakers),
                transcript: transcript)
            return result(
                Self.digest(from: answer, transcript: transcript), calls: calls, document: document,
                coverage: .init(
                    method: .whole, readCharacters: lines.totalCharacters,
                    totalCharacters: lines.totalCharacters, passes: 1))
        }

        let parts = lines.parts(limit: window.digest, maximum: window.maximumParts)
        calls.total = parts.count + 1
        var digests: [LocalIntelligence.MeetingDigest] = []
        var read = 0
        for part in parts {
            do {
                let answer = try await calls.runWithoutQuoting(
                    responder,
                    IntelligencePrompts.digest(
                        transcript: part.text, language: language, speakers: speakers),
                    transcript: part.text)
                digests.append(Self.digest(from: answer, transcript: part.text))
                read += part.read
            } catch where Self.isRefusal(error) {
                continue
            }
        }
        guard !digests.isEmpty else { throw TranscriberError.contentRefused }
        var merged = LocalIntelligence.MeetingDigest()
        merged.decisions = Self.mergedEntries(digests.map(\.decisions))
        merged.actions = Self.mergedEntries(digests.map(\.actions))
        merged.questions = Self.mergedEntries(digests.map(\.questions))
        merged.summary = try await merge(
            digests.map(\.summary), maximumWords: 120, language: language, speakers: speakers,
            responder: responder, calls: &calls)
        return result(
            merged, calls: calls, document: document,
            coverage: .init(
                method: .parts, readCharacters: read, totalCharacters: lines.totalCharacters,
                passes: digests.count))
    }

    /// Compte rendu lu dans une réponse. Une réponse sans marqueur devient la synthèse, sauf
    /// si elle recopie la transcription : les deux essais ont alors échoué, et afficher la
    /// transcription en guise de synthèse ne se distinguerait pas d'une panne.
    static func digest(from answer: String, transcript: String) -> LocalIntelligence.MeetingDigest {
        LocalIntelligence.parseDigest(
            answer,
            keepingUnmarkedText: !LocalIntelligence.quotesTheTranscript(answer, transcript: transcript))
    }

    /// Entrées des tranches dans l'ordre, une entrée rapportée deux fois n'apparaissant qu'une
    /// fois (comparée sans casse, sans accents et sans son horodatage).
    static func mergedEntries(_ lists: [[String]]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for entry in lists.joined() {
            var key = entry
            if let bracket = key.range(of: #"\s*[\[【［][0-9:：]+[\]】］]"#, options: .regularExpression) {
                key.removeSubrange(bracket)
            }
            key = key.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
            if seen.insert(key).inserted { result.append(entry) }
        }
        return result
    }

    // MARK: Question

    /// Réponse à une question, les tours précédents compris.
    ///
    /// Quand la transcription dépasse la fenêtre, ce sont les passages les plus proches de la
    /// question qui sont lus, avec leurs voisins et le début de l'enregistrement pour le
    /// contexte, plutôt qu'un échantillon régulier qui saute justement le passage qui répond.
    public func answer(
        question: String, in document: TranscriptDocument, history: [ChatMessage] = [],
        language: String? = nil
    ) async throws -> AnalysisResult<String> {
        let responder = try requireResponder()
        let recalled = LocalIntelligence.recalled(history, limit: window.history)
        let budget = max(1000, window.answer - recalled.count)
        let lines = TranscriptLines(document, timecodes: true)
        let selection: (text: String, read: Int, method: TranscriptCoverage.Method)
        if lines.totalCharacters <= budget {
            selection = (lines.joined, lines.totalCharacters, .whole)
        } else if let relevant = lines.relevant(
            to: question, language: document.recording.language, limit: budget)
        {
            selection = (relevant.text, relevant.read, .relevantPassages)
        } else {
            let condensed = lines.condensed(limit: budget)
            selection = (condensed.text, condensed.read, .excerpt)
        }
        var calls = Calls(progress: nil)
        calls.total = 1
        let text = try await calls.runWithoutQuoting(
            responder,
            IntelligencePrompts.answer(
                question: question, transcript: selection.text, history: recalled,
                language: language ?? LocalIntelligence.answerLanguage(for: question, in: document)),
            transcript: selection.text)
        return result(
            text, calls: calls, document: document,
            coverage: .init(
                method: selection.method, readCharacters: selection.read,
                totalCharacters: lines.totalCharacters, passes: 1))
    }

    // MARK: Noms des locuteurs

    /// Noms déduits de ce qui se dit. Le début et la fin de l'enregistrement sont lus en
    /// priorité : c'est là qu'on se présente et qu'on se salue.
    public func identifySpeakerNames(
        _ document: TranscriptDocument, candidates: [String] = []
    ) async throws -> AnalysisResult<[SpeakerNameInference.Proposal]> {
        let responder = try requireResponder()
        let labels = SpeakerNameInference.labels(for: document)
        let full = SpeakerNameInference.transcript(document, labels: labels, limit: .max)
        guard !labels.isEmpty else {
            return result(
                [], calls: Calls(progress: nil), document: document,
                coverage: .init(method: .whole, readCharacters: 0, totalCharacters: 0, passes: 0))
        }
        let transcript = SpeakerNameInference.transcript(
            document, labels: labels, limit: window.speakerNames)
        var calls = Calls(progress: nil)
        calls.total = 1
        let answer = try await calls.run(
            responder,
            IntelligencePrompts.speakerNames(
                transcript: transcript, labels: labels.map(\.label), candidates: candidates))
        let parsed = SpeakerNameInference.parse(answer, labels: Set(labels.map(\.label)))
        let proposals = SpeakerNameInference.proposals(
            from: parsed, labels: labels, transcript: transcript, candidates: candidates
        ).map {
            SpeakerNameInference.Proposal(
                speakerId: $0.speakerId, label: $0.label, name: $0.name,
                currentName: document.speaker(id: $0.speakerId)?.resolvedName)
        }
        let complete = transcript.count >= full.count
        return result(
            proposals, calls: calls, document: document,
            coverage: .init(
                method: complete ? .whole : .beginningAndEnd,
                readCharacters: complete ? full.count : transcript.count,
                totalCharacters: full.count, passes: 1))
    }

    // MARK: Titre et mots clés

    public func titleAndKeywords(
        _ document: TranscriptDocument, language: String? = nil
    ) async throws -> AnalysisResult<LocalIntelligence.TitleSuggestion> {
        let responder = try requireResponder()
        let lines = TranscriptLines(document, timecodes: false)
        let selection =
            lines.totalCharacters <= window.title
            ? (text: lines.joined, read: lines.totalCharacters)
            : lines.condensed(limit: window.title)
        var calls = Calls(progress: nil)
        calls.total = 1
        let answer = try await calls.run(
            responder,
            IntelligencePrompts.titleAndKeywords(
                transcript: selection.text, language: language ?? document.recording.language))
        return result(
            LocalIntelligence.parseTitleSuggestion(answer, fallbackTitle: document.recording.title),
            calls: calls, document: document,
            coverage: .init(
                method: selection.read >= lines.totalCharacters ? .whole : .excerpt,
                readCharacters: selection.read, totalCharacters: lines.totalCharacters, passes: 1))
    }

    // MARK: Traduction

    /// Traduction de toute la transcription, par lots de segments numérotés.
    ///
    /// Chaque segment garde sa place : la traduction se range ainsi sous le bon horodatage et
    /// le bon locuteur. Un segment que le moteur omet est redemandé seul, une fois ; s'il
    /// manque encore, il est signalé plutôt que remplacé par un texte inventé.
    public func translate(
        _ document: TranscriptDocument, to languageCode: String,
        progress: ProgressHandler? = nil
    ) async throws -> AnalysisResult<TranscriptTranslation> {
        let responder = try requireResponder()
        let items = document.segments.compactMap { segment -> (id: Int64, text: String)? in
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let id = segment.id, !text.isEmpty else { return nil }
            return (id, text.components(separatedBy: .newlines).joined(separator: " "))
        }
        let budget = Self.translationBudget(window: window, target: languageCode)
        var batches: [[(id: Int64, text: String)]] = []
        var batch: [(id: Int64, text: String)] = []
        var length = 0
        for item in items {
            if !batch.isEmpty, length + item.text.count + 6 > budget {
                batches.append(batch)
                batch = []
                length = 0
            }
            batch.append(item)
            length += item.text.count + 6
        }
        if !batch.isEmpty { batches.append(batch) }

        var calls = Calls(progress: progress)
        calls.total = batches.count
        var translated: [Int64: String] = [:]
        var missing: [(id: Int64, text: String)] = []
        for batch in batches {
            let found = try await translateBatch(
                batch, to: languageCode, responder: responder, calls: &calls)
            translated.merge(found) { first, _ in first }
            missing += batch.filter { found[$0.id] == nil }
        }
        var stillMissing: [Int64] = []
        if !missing.isEmpty {
            calls.total += missing.count
            for item in missing {
                let found = try await translateBatch(
                    [item], to: languageCode, responder: responder, calls: &calls)
                if let text = found[item.id] {
                    translated[item.id] = text
                } else {
                    stillMissing.append(item.id)
                }
            }
        }
        let total = items.reduce(0) { $0 + $1.text.count }
        let read = items.filter { translated[$0.id] != nil }.reduce(0) { $0 + $1.text.count }
        return result(
            TranscriptTranslation(
                languageCode: languageCode, segments: translated, missingSegmentIds: stillMissing),
            calls: calls, document: document,
            coverage: .init(
                method: batches.count > 1 ? .parts : .whole, readCharacters: read,
                totalCharacters: total, passes: batches.count))
    }

    private func translateBatch(
        _ batch: [(id: Int64, text: String)], to languageCode: String,
        responder: any AnalysisResponder, calls: inout Calls
    ) async throws -> [Int64: String] {
        let answer = try await calls.run(
            responder,
            IntelligencePrompts.segmentTranslation(
                lines: batch.enumerated().map { ($0.offset + 1, $0.element.text) },
                toLanguageCode: languageCode))
        var found: [Int64: String] = [:]
        for (number, text) in IntelligencePrompts.numberedLines(in: answer) {
            guard number >= 1, number <= batch.count, !text.isEmpty else { continue }
            if found[batch[number - 1].id] == nil { found[batch[number - 1].id] = text }
        }
        return found
    }

    /// Un caractère japonais ou chinois coûte deux à trois fois plus de jetons qu'une lettre
    /// latine : le lot rétrécit d'autant pour que la réponse tienne.
    static func translationBudget(window: AnalysisWindow, target: String) -> Int {
        let base = SemanticIndex.baseLanguageCode(for: target) ?? target
        return ["ja", "zh", "ko"].contains(base) ? window.translation / 3 : window.translation
    }

    // MARK: Langue

    /// Avertissement à montrer avant de lancer une analyse quand le modèle de macOS ne
    /// revendique pas la langue de la transcription.
    public func languageNotice(for document: TranscriptDocument) -> String? {
        Self.languageNotice(
            code: document.recording.language, engine: route.engine,
            supports: LocalIntelligence.supportsLanguage)
    }

    /// Mesuré sur macOS 27 : le modèle du système refuse de revendiquer 16 des 25 langues de
    /// transcription (polonais, tchèque, russe, ukrainien, grec, hongrois, roumain…). Il répond
    /// quand même, dans la bonne langue, mais rien ne garantit la qualité : mesuré sur un
    /// entretien russe, il prêtait aux locuteurs des rôles qu'ils n'avaient pas.
    static func languageNotice(
        code: String?, engine: AnalysisEngine, supports: (String) -> Bool?
    ) -> String? {
        guard engine == .systemModel, let code = SemanticIndex.resolvedLanguageCode(for: code),
            supports(code) == false
        else { return nil }
        return String(
            format: NSLocalizedString(
                "analysis.language.unsupported", bundle: .module,
                value:
                    "The macOS language model does not support %@: the result may be unreliable. An external service, in Settings ▸ Analysis, may handle this language better.",
                comment: ""),
            LanguageDetector.displayName(for: SemanticIndex.baseLanguageCode(for: code) ?? code))
    }

    // MARK: Outils

    private func requireResponder() throws -> any AnalysisResponder {
        if case .none(let reason) = route.engine { throw TranscriberError.modelUnavailable(reason) }
        guard let responder else {
            throw TranscriberError.modelUnavailable(LocalIntelligence.availability.explanation)
        }
        return responder
    }

    private func result<Value: Sendable>(
        _ value: Value, calls: Calls, document: TranscriptDocument, coverage: TranscriptCoverage
    ) -> AnalysisResult<Value> {
        AnalysisResult(
            value: value, coverage: coverage, privacy: route.privacy, isTruncated: calls.truncated,
            languageNotice: languageNotice(for: document))
    }

    /// Locuteurs tels que la transcription les nomme, dans l'ordre où ils prennent la parole.
    static func speakerNames(_ document: TranscriptDocument) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        for segment in document.segments {
            guard let name = document.speaker(id: segment.speakerId)?.resolvedName else { continue }
            if seen.insert(name).inserted { names.append(name) }
        }
        return names
    }

    /// Nombre de mots prononcés, découpage linguistique compris : le japonais et le chinois
    /// n'ont pas d'espaces, un découpage sur les blancs y rendrait un mot par segment.
    static func wordCount(_ document: TranscriptDocument) -> Int {
        var count = 0
        for segment in document.segments {
            segment.text.enumerateSubstrings(
                in: segment.text.startIndex..., options: [.byWords, .substringNotRequired]
            ) { _, _, _, _ in count += 1 }
        }
        return count
    }

    /// Appels d'une analyse : avancement, troncature, annulation.
    struct Calls {
        let progress: ProgressHandler?
        var total = 0
        var completed = 0
        var truncated = false

        init(progress: ProgressHandler?) { self.progress = progress }

        mutating func run(
            _ responder: any AnalysisResponder, _ request: IntelligencePrompts.Request
        ) async throws -> String {
            try Task.checkCancellation()
            let completion = try await responder.respond(to: request)
            // Un moteur qui ignore l'annulation rend quand même sa réponse : elle n'est pas
            // utilisée, et aucun appel ne part après.
            try Task.checkCancellation()
            if completion.isTruncated { truncated = true }
            completed += 1
            progress?(AnalysisProgress(completed: completed, total: max(total, completed)))
            return completion.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// Un second essai quand le moteur a recopié la transcription au lieu de répondre.
        ///
        /// Mesuré sur le modèle de macOS, la même question française posée quatre fois : deux
        /// réponses reprenaient la transcription ligne à ligne, cinq mille caractères là où une
        /// vraie réponse en fait cent à six cents. Le tirage change à chaque appel, d'où
        /// l'efficacité d'un second essai ; deux au plus, la réponse rendue restant celle du
        /// premier si le second recopie aussi.
        mutating func runWithoutQuoting(
            _ responder: any AnalysisResponder, _ request: IntelligencePrompts.Request,
            transcript: String
        ) async throws -> String {
            let first = try await run(responder, request)
            guard LocalIntelligence.quotesTheTranscript(first, transcript: transcript) else {
                return first
            }
            total += 1
            let second = try await run(responder, request)
            return LocalIntelligence.quotesTheTranscript(second, transcript: transcript)
                ? first : second
        }
    }
}

// MARK: - Lignes de transcription

/// Transcription mise en lignes « locuteur : texte », et les manières d'en tirer une invite
/// qui tient dans un budget.
struct TranscriptLines {
    let lines: [String]
    /// Texte seul de chaque ligne, pour juger de sa proximité avec une question.
    let texts: [String]

    init(_ document: TranscriptDocument, timecodes: Bool) {
        var lines: [String] = []
        var texts: [String] = []
        for segment in document.segments {
            let speaker = document.speaker(id: segment.speakerId)?.resolvedName ?? "?"
            // L'horodatage permet au modèle de citer un instant, donc à la réponse de devenir
            // cliquable. Sans lui, aucune citation n'est possible.
            lines.append(
                timecodes
                    ? "[\(LocalIntelligence.timecode(segment.start))] \(speaker): \(segment.text)"
                    : "\(speaker): \(segment.text)")
            texts.append(segment.text)
        }
        self.lines = lines
        self.texts = texts
    }

    init(lines: [String], texts: [String] = []) {
        self.lines = lines
        self.texts = texts
    }

    var joined: String { lines.joined(separator: "\n") }

    var totalCharacters: Int {
        lines.reduce(0) { $0 + $1.count } + max(0, lines.count - 1)
    }

    /// Début, fin, et échantillon régulier du milieu, dans la limite donnée.
    ///
    /// Le budget est exprimé en caractères, pas en nombre de lignes : une transcription de
    /// trois heures et une d'une minute doivent produire la même taille d'invite.
    func condensed(limit: Int) -> (text: String, read: Int) {
        let total = totalCharacters
        guard total > limit else { return (joined, total) }
        let headBudget = limit / 4
        let tailBudget = limit / 4
        let middleBudget = limit - headBudget - tailBudget

        var head: [String] = []
        var headLength = 0
        for line in lines {
            if headLength + line.count > headBudget { break }
            head.append(line)
            headLength += line.count + 1
        }
        var tail: [String] = []
        var tailLength = 0
        for line in lines.reversed() {
            if tailLength + line.count > tailBudget { break }
            tail.insert(line, at: 0)
            tailLength += line.count + 1
        }
        let middle = Array(lines.dropFirst(head.count).dropLast(tail.count))
        var sampled: [String] = []
        var sampledLength = 0
        if !middle.isEmpty {
            // Un pas régulier donne un aperçu représentatif de tout le déroulé.
            let averageLength = max(1, middle.reduce(0) { $0 + $1.count + 1 } / middle.count)
            let wanted = max(1, middleBudget / averageLength)
            let step = max(1, middle.count / wanted)
            for index in stride(from: 0, to: middle.count, by: step) {
                let line = middle[index]
                if sampledLength + line.count > middleBudget { break }
                sampled.append(line)
                sampledLength += line.count + 1
            }
        }
        var condensed = head
        if !sampled.isEmpty || !middle.isEmpty { condensed.append("[…]") }
        condensed.append(contentsOf: sampled)
        if !middle.isEmpty { condensed.append("[…]") }
        condensed.append(contentsOf: tail)
        return (condensed.joined(separator: "\n"), headLength + sampledLength + tailLength)
    }

    /// Tranches consécutives de `limit` caractères au plus.
    ///
    /// Au-delà de `maximum` tranches, la transcription est découpée en `maximum` régions de
    /// taille égale, chacune condensée : tout le déroulé reste représenté, et la part lue
    /// diminue au lieu que le temps de traitement explose.
    func parts(limit: Int, maximum: Int) -> [(text: String, read: Int)] {
        var packs: [[String]] = []
        var current: [String] = []
        var length = 0
        for original in lines {
            let line = original.count > limit ? String(original.prefix(limit)) : original
            if !current.isEmpty, length + 1 + line.count > limit {
                packs.append(current)
                current = []
                length = 0
            }
            length += (current.isEmpty ? 0 : 1) + line.count
            current.append(line)
        }
        if !current.isEmpty { packs.append(current) }
        if packs.count <= max(1, maximum) {
            // Le saut de ligne qui sépare deux tranches compte avec la première : la somme des
            // parts lues vaut alors exactement la transcription entière.
            return packs.enumerated().map { index, pack in
                let length = pack.reduce(0) { $0 + $1.count } + pack.count - 1
                return (pack.joined(separator: "\n"), length + (index < packs.count - 1 ? 1 : 0))
            }
        }
        let target = Double(totalCharacters) / Double(maximum)
        var regions: [[String]] = []
        var region: [String] = []
        var regionLength = 0
        for line in lines {
            region.append(line)
            regionLength += line.count + 1
            if Double(regionLength) >= target, regions.count < maximum - 1 {
                regions.append(region)
                region = []
                regionLength = 0
            }
        }
        if !region.isEmpty { regions.append(region) }
        return regions.map { TranscriptLines(lines: $0).condensed(limit: limit) }
    }

    /// Les lignes les plus proches de la question, avec leurs voisines et le début de
    /// l'enregistrement, dans l'ordre chronologique. Rend nil quand la proximité ne peut pas
    /// se mesurer : langue sans plongement, question dans une autre langue que la
    /// transcription, ou aucun mot de la question proche d'un mot du texte.
    func relevant(to question: String, language: String?, limit: Int) -> (text: String, read: Int)? {
        guard let identifier = SemanticTerms.resolvedIdentifier(for: language),
            let embedding = SemanticTerms.embedding(for: identifier)
        else { return nil }
        // Les plongements sont propres à une langue : une question française ne se mesure pas
        // à une transcription allemande.
        if let asked = LanguageDetector.detectQuestion(question),
            SemanticIndex.modelKey(for: asked) != SemanticIndex.modelKey(for: identifier)
        {
            return nil
        }
        let nlLanguage = NLLanguage(rawValue: identifier)
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        let questionTerms = SemanticTerms.terms(
            in: question, language: nlLanguage, embedding: embedding, tagger: tagger)
        guard !questionTerms.isEmpty, texts.count == lines.count else { return nil }

        var vocabulary = TermVocabulary()
        let ids = texts.map { text in
            vocabulary.ids(
                for: SemanticTerms.joined(
                    SemanticTerms.terms(
                        in: text, language: nlLanguage, embedding: embedding, tagger: tagger)))
        }
        let scorer = SoftTermScorer(
            queryTerms: questionTerms, vocabulary: vocabulary.terms,
            documentFrequency: vocabulary.documentFrequency, documentCount: ids.count,
            embedding: embedding)
        let scores = ids.map { scorer.score($0) }
        guard scores.contains(where: { $0 > 0 }) else { return nil }

        var selected = Set<Int>()
        var used = 0
        // Le début dit qui parle et de quoi : un sixième du budget lui revient.
        for index in lines.indices {
            if used + lines[index].count + 1 > limit / 6 { break }
            selected.insert(index)
            used += lines[index].count + 1
        }
        let order = scores.indices.filter { scores[$0] > 0 }.sorted {
            scores[$0] == scores[$1] ? $0 < $1 : scores[$0] > scores[$1]
        }
        for index in order {
            for neighbor in [index, index - 1, index + 1]
            where lines.indices.contains(neighbor) && !selected.contains(neighbor) {
                let cost = lines[neighbor].count + 1
                guard used + cost <= limit else { continue }
                selected.insert(neighbor)
                used += cost
            }
            if used >= limit - 40 { break }
        }
        var output: [String] = []
        var previous: Int?
        for index in selected.sorted() {
            if let previous, index > previous + 1 { output.append("[…]") }
            output.append(lines[index])
            previous = index
        }
        return (output.joined(separator: "\n"), used)
    }
}
