import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

/// Post-traitement intelligent exécuté sur l'appareil (section 4.10).
///
/// Le modèle de langue du système ne quitte jamais la machine : ces fonctions respectent
/// donc la même règle que le reste de l'application. Elles restent facultatives, et
/// indisponibles sur les Mac où le modèle n'est pas présent.
public struct LocalIntelligence: Sendable {

    public enum Availability: Sendable, Equatable {
        case available
        case unsupportedDevice
        case notEnabled
        case modelNotReady
        case unavailableOSVersion

        public var isAvailable: Bool { self == .available }

        public var explanation: String {
            switch self {
            case .available:
                return NSLocalizedString(
                    "intelligence.availability.available", bundle: .module,
                    value: "The system language model is ready.", comment: "")
            case .unsupportedDevice:
                return NSLocalizedString(
                    "intelligence.availability.unsupportedDevice", bundle: .module,
                    value: "This Mac does not support the built-in language model.", comment: "")
            case .notEnabled:
                return NSLocalizedString(
                    "intelligence.availability.notEnabled", bundle: .module,
                    value: "Turn on Apple Intelligence in System Settings to use these features.",
                    comment: "")
            case .modelNotReady:
                return NSLocalizedString(
                    "intelligence.availability.modelNotReady", bundle: .module,
                    value: "The system is downloading the language model.", comment: "")
            case .unavailableOSVersion:
                return NSLocalizedString(
                    "intelligence.availability.unavailableOSVersion", bundle: .module,
                    value: "These features require a newer version of macOS.", comment: "")
            }
        }
    }

    /// Compte rendu structuré d'une réunion (LLM-02).
    public struct MeetingDigest: Sendable, Hashable, Codable {
        public var summary: String
        public var decisions: [String]
        public var actions: [String]
        public var questions: [String]

        public init(
            summary: String = "", decisions: [String] = [], actions: [String] = [],
            questions: [String] = []
        ) {
            self.summary = summary
            self.decisions = decisions
            self.actions = actions
            self.questions = questions
        }

        public var isEmpty: Bool {
            summary.isEmpty && decisions.isEmpty && actions.isEmpty && questions.isEmpty
        }

        /// Vrai quand au moins une décision, une action ou une question a été relevée.
        ///
        /// Distinct de `isEmpty` : un entretien rend souvent une synthèse seule, sans rien à
        /// lister. Le panneau qui ne montrait que les listes restait alors vide, sans un mot,
        /// et la fonction passait pour cassée.
        public var hasItems: Bool {
            !decisions.isEmpty || !actions.isEmpty || !questions.isEmpty
        }
    }

    public struct TitleSuggestion: Sendable, Hashable, Codable {
        public var title: String
        public var keywords: [String]
    }

    public init() {}

    public static var availability: Availability {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible: return .unsupportedDevice
                case .appleIntelligenceNotEnabled: return .notEnabled
                case .modelNotReady: return .modelNotReady
                @unknown default: return .modelNotReady
                }
            @unknown default:
                return .modelNotReady
            }
        }
        #endif
        return .unavailableOSVersion
    }

    // MARK: - Fonctions

    /// Budgets de transcription, calibrés sur le modèle de macOS par la mesure.
    ///
    /// La fenêtre est partagée entre l'invite et la réponse : ce n'est donc pas la taille de
    /// l'invite seule qui compte. Mesuré sur ce modèle, avec la même transcription allongée :
    /// une invite de 4 800 caractères rend un compte rendu complet de 5 400 caractères ; à
    /// 6 800, la réponse tombe à 32 caractères, tronquée faute de place ; à 8 800, l'appel
    /// échoue par dépassement de fenêtre. Le budget dépend donc de la longueur de la réponse
    /// attendue, et l'ancienne valeur unique de 12 000 caractères promettait un traitement
    /// que le modèle ne pouvait pas rendre : sur un fichier long, le compte rendu échouait,
    /// et le résumé revenait tronqué sans que rien ne le signale.
    public enum Budget {
        /// Compte rendu : quatre sections, la réponse la plus longue.
        public static let digest = 4000
        /// Résumé : deux cents mots au plus, soit environ 1 400 caractères.
        public static let summary = 6500
        /// Question libre : réponse de longueur moyenne.
        public static let answer = 5500
        /// Titre et mots clés : réponse très courte.
        public static let title = 6000
        /// Noms des locuteurs : une ligne par locuteur, réponse très courte.
        public static let speakerNames = 6000
        /// Tours précédents rappelés dans une conversation.
        ///
        /// Ce budget est pris **sur** celui de la question, pas en plus : la fenêtre est
        /// partagée, et ajouter l'historique sans rien retirer ferait exactement ce que les
        /// mesures interdisent, une invite trop longue pour laisser place à la réponse. Un
        /// échange qui s'allonge lit donc un peu moins de transcription, ce qui est le bon
        /// arbitrage : les derniers tours disent de quoi on parle mieux qu'un fragment de
        /// transcription supplémentaire.
        public static let history = 2000
    }

    /// Exécuteur limité au modèle de macOS : ces fonctions sont celles de la ligne de
    /// commande, qui n'emploie que lui. Elles suivent les mêmes règles que l'interface
    /// (lecture par tranches, garde contre la recopie, budgets mesurés) parce qu'elles passent
    /// par le même code.
    private var runner: AnalysisRunner { .systemModel }

    /// LLM-01 · Résumé de la transcription.
    ///
    /// `language` permet d'imposer la langue de rédaction ; par défaut, c'est celle détectée
    /// ou choisie pour l'enregistrement, jamais celle de l'interface. Une transcription trop
    /// longue pour la fenêtre du modèle est résumée tranche par tranche.
    public func summarize(
        _ document: TranscriptDocument, maximumWords: Int = 180, language: String? = nil
    ) async throws -> String {
        try await runner.summarize(document, maximumWords: maximumWords, language: language).value
    }

    /// LLM-02 · Décisions, actions et questions en suspens.
    public func digest(_ document: TranscriptDocument, language: String? = nil) async throws
        -> MeetingDigest
    {
        try await runner.digest(document, language: language).value
    }

    /// LLM-03 · Titre et mots clés.
    public func titleAndKeywords(_ document: TranscriptDocument, language: String? = nil)
        async throws -> TitleSuggestion
    {
        try await runner.titleAndKeywords(document, language: language).value
    }

    /// Lit la réponse « TITLE: … / KEYWORDS: … ».
    ///
    /// Le titre perd ses guillemets et son point final, que le modèle ajoute volontiers, et
    /// reste sous 80 caractères ; les mots clés sont dédoublonnés sans tenir compte de la
    /// casse, huit au plus.
    static func parseTitleSuggestion(_ answer: String, fallbackTitle: String) -> TitleSuggestion {
        var title = fallbackTitle
        var keywords: [String] = []
        let wrapping = CharacterSet(charactersIn: "\"'“”«»‘’*").union(.whitespaces)
        for line in answer.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let upper = trimmed.uppercased()
            // Les préfixes français d'origine restent acceptés : une réponse encore en vol,
            // ou un résultat mis en cache avant ce changement, doit rester lisible.
            if let value = Self.value(
                afterAnyOf: [IntelligencePrompts.titlePrefix, "TITRE:"], in: trimmed,
                uppercased: upper)
            {
                var cleaned = value.trimmingCharacters(in: wrapping)
                if cleaned.hasSuffix("."), !cleaned.hasSuffix("..") { cleaned.removeLast() }
                cleaned = cleaned.trimmingCharacters(in: wrapping)
                if !cleaned.isEmpty { title = String(cleaned.prefix(80)) }
            } else if let value = Self.value(
                afterAnyOf: [IntelligencePrompts.keywordsPrefix, "MOTS:"], in: trimmed,
                uppercased: upper)
            {
                var seen = Set<String>()
                let trailing = wrapping.union(CharacterSet(charactersIn: ".。"))
                keywords = value
                    .components(separatedBy: Self.keywordSeparators)
                    .map { $0.trimmingCharacters(in: trailing) }
                    .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
                keywords = Array(keywords.prefix(8))
            }
        }
        return TitleSuggestion(title: title, keywords: keywords)
    }

    /// Horodatage court, tel que le modèle doit le citer : « 12:04 », « 1:02:03 ».
    static func timecode(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    /// LLM-04 · Question libre sur une transcription.
    ///
    /// Seul cas où la réponse ne suit pas la langue de l'enregistrement : c'est un échange
    /// avec l'utilisateur, pas un document. Une question posée en français sur un entretien
    /// allemand doit recevoir une réponse en français. `language`, s'il est fourni, impose
    /// malgré tout la langue de rédaction.
    public func answer(
        question: String, in document: TranscriptDocument, history: [ChatMessage] = [],
        language: String? = nil
    ) async throws -> String {
        try await runner.answer(
            question: question, in: document, history: history, language: language
        ).value
    }

    /// Les derniers tours d'un échange, mis en forme pour l'invite.
    ///
    /// On garde la fin plutôt que le début : c'est le tour précédent qui donne son sens à
    /// « et lui ? ». Les tours sont pris entiers, jamais coupés en deux, car une réponse
    /// tronquée au milieu d'une phrase se lit comme une affirmation que personne n'a faite.
    public static func recalled(_ history: [ChatMessage], limit: Int = Budget.history) -> String {
        var kept: [String] = []
        var length = 0
        for message in history.reversed() {
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let line = (message.role == .user ? "Q: " : "A: ") + text
            if length + line.count > limit { break }
            kept.insert(line, at: 0)
            length += line.count + 1
        }
        return kept.joined(separator: "\n")
    }

    /// Langue de rédaction d'une réponse : celle de la question, à défaut celle du fichier.
    ///
    /// Nommer la langue n'est pas une préciosité de rédaction. Mesuré sur le modèle de macOS,
    /// même transcription et même question française : la consigne générique « answer in the
    /// language of the question » a rendu quarante secondes plus tard cinq mille caractères de
    /// transcription recopiée, quand « Write your answer in French » a rendu la réponse
    /// attendue, en français, en neuf secondes. Une consigne que le modèle ne sait pas suivre
    /// ne se contente pas d'être ignorée, elle fait dérailler toute la réponse.
    ///
    /// Une question trop courte pour être reconnue retombe sur la langue du fichier, jamais
    /// sur le défaut anglais du modèle : l'utilisateur qui interroge un entretien le fait
    /// presque toujours dans la langue qu'il vient de lire.
    public static func answerLanguage(for question: String, in document: TranscriptDocument)
        -> String?
    {
        LanguageDetector.detectQuestion(question) ?? document.recording.language
    }

    /// Noms des locuteurs déduits de ce qui se dit dans la transcription.
    ///
    /// La liste rendue ne contient que des propositions défendables (voir
    /// `SpeakerNameInference.proposals`). L'appelant décide ensuite lesquelles appliquer.
    public func identifySpeakerNames(
        _ document: TranscriptDocument, candidates: [String] = []
    ) async throws -> [SpeakerNameInference.Proposal] {
        try await runner.identifySpeakerNames(document, candidates: candidates).value
    }

    /// ASR-10 · Traduction d'un texte court, sur l'appareil. Une transcription entière passe
    /// par `AnalysisRunner.translate`, qui la découpe en lots qui tiennent dans la fenêtre.
    public func translate(_ text: String, to languageCode: String) async throws -> String {
        try await Self.respondWithSystemModel(
            IntelligencePrompts.translation(of: text, toLanguageCode: languageCode))
    }

    /// Vrai quand le modèle de macOS revendique cette langue, faux sinon, nil quand on ne peut
    /// pas le savoir (modèle absent, système trop ancien).
    public static func supportsLanguage(_ code: String) -> Bool? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            guard availability.isAvailable else { return nil }
            return model.supportsLocale(Locale(identifier: code))
        }
        #endif
        return nil
    }

    // MARK: - Exécution

    /// Longueur minimale d'une ligne prise en compte dans la comparaison, et longueur à partir
    /// de laquelle une réponse peut être une recopie.
    ///
    /// Une réponse utile cite quelques mots ; celle qui déraille reprend des tours de parole
    /// entiers, horodatage compris. Les planchers épargnent donc la réponse courte qui cite
    /// une phrase, et la ligne brève qu'un modèle peut écrire de lui-même.
    private static let quotedLineFloor = 40
    private static let quotingAnswerFloor = 400

    /// Une réponse faite pour moitié de lignes reprises telles quelles de la transcription.
    ///
    /// Les lignes sont comparées sans leur puce ni leur horodatage : une recopie mise en liste
    /// (« - Mickael : … »), ou débarrassée de ses instants, reste une recopie, et la comparer
    /// ligne pour ligne la laissait passer pour une réponse.
    public static func quotesTheTranscript(_ answer: String, transcript: String) -> Bool {
        guard answer.count >= quotingAnswerFloor else { return false }
        let source = Set(
            transcript.components(separatedBy: .newlines)
                .map(comparableLine)
                .filter { $0.count >= quotedLineFloor })
        guard !source.isEmpty else { return false }
        var copied = 0
        for line in answer.components(separatedBy: .newlines) {
            let comparable = comparableLine(line)
            guard comparable.count >= quotedLineFloor, source.contains(comparable) else { continue }
            copied += line.trimmingCharacters(in: .whitespaces).count
        }
        return copied * 2 > answer.count
    }

    /// Ligne débarrassée de sa puce, de sa numérotation et de son horodatage de tête.
    static func comparableLine(_ line: String) -> String {
        var value = Substring(line.trimmingCharacters(in: .whitespaces))
        while true {
            let before = value
            if let first = value.first, bulletPrefixes.contains(first) || spacedBulletPrefixes.contains(first) {
                value = value.dropFirst()
            } else if let dot = value.firstIndex(where: { $0 == "." || $0 == ")" }),
                dot > value.startIndex, value[value.startIndex..<dot].allSatisfy(\.isNumber),
                value.distance(from: value.startIndex, to: dot) <= 3
            {
                value = value[value.index(after: dot)...]
            } else if value.first == "[" || value.first == "【" || value.first == "［",
                let close = value.firstIndex(where: { $0 == "]" || $0 == "】" || $0 == "］" }),
                CitedMoments.parseTimecode(String(value[value.index(after: value.startIndex)..<close]))
                    != nil
            {
                value = value[value.index(after: close)...]
            }
            value = value.drop(while: \.isWhitespace)
            if value == before { break }
        }
        return String(value)
    }

    static func respondWithSystemModel(_ request: IntelligencePrompts.Request) async throws
        -> String
    {
        try await respondWithSystemModel(instructions: request.instructions, prompt: request.prompt)
    }

    static func respondWithSystemModel(instructions: String, prompt: String) async throws
        -> String
    {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            guard availability.isAvailable else {
                throw TranscriberError.modelUnavailable(availability.explanation)
            }
            let session = LanguageModelSession(model: model, instructions: instructions)
            do {
                let response = try await session.respond(to: prompt)
                return response.content.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                throw analysisError(from: error)
            }
        }
        #endif
        throw TranscriberError.modelUnavailable(availability.explanation)
    }

    /// Traduit une erreur du modèle de macOS en ce que l'utilisateur doit lire.
    ///
    /// Un refus du garde-fou n'est pas une panne du moteur : le message brut du système, en
    /// anglais et sans sujet (« Detected content likely to be unsafe »), laissait croire à un
    /// défaut de l'application sur un fichier parfaitement ordinaire. Depuis macOS 27, le
    /// système lève `LanguageModelError` et non plus `GenerationError` (constaté sur ce Mac :
    /// le dépassement de fenêtre a pour type `LanguageModelError`, et `is GenerationError`
    /// vaut faux) ; seul l'ancien type était reconnu, si bien qu'un refus s'affichait de
    /// nouveau comme « Échec du moteur » suivi du message anglais. Les deux sont lus.
    /// Une tâche annulée rend `CancellationError`, pas une panne.
    static func analysisError(from error: Error) -> Error {
        if error is CancellationError || Task.isCancelled { return CancellationError() }
        if error is TranscriberError { return error }
        #if canImport(FoundationModels)
        if #available(macOS 27.0, *), let modelError = error as? LanguageModelError {
            return converted(modelError)
        }
        if #available(macOS 26.0, *) {
            if let generationError = error as? LanguageModelSession.GenerationError {
                return converted(generationError)
            }
        }
        #endif
        return TranscriberError.engineFailure(error.localizedDescription)
    }

    #if canImport(FoundationModels)
    @available(macOS 27.0, *)
    private static func converted(_ error: LanguageModelError) -> Error {
        switch error {
        case .guardrailViolation, .refusal:
            return TranscriberError.contentRefused
        case .contextSizeExceeded:
            return TranscriberError.engineFailure(tooLongMessage)
        case .unsupportedLanguageOrLocale(let detail):
            return TranscriberError.engineFailure(
                unsupportedLanguageMessage(detail.languageCode.identifier))
        case .timeout:
            return TranscriberError.engineFailure(timeoutMessage)
        case .rateLimited:
            return TranscriberError.engineFailure(busyMessage)
        default:
            return TranscriberError.engineFailure(error.localizedDescription)
        }
    }

    /// Le type de macOS 26, encore levé quand le système l'emploie : la fonction est marquée
    /// pour macOS 26, où il n'est pas déprécié.
    @available(macOS 26.0, *)
    private static func converted(_ error: LanguageModelSession.GenerationError) -> Error {
        switch error {
        case .guardrailViolation, .refusal:
            return TranscriberError.contentRefused
        case .exceededContextWindowSize:
            return TranscriberError.engineFailure(tooLongMessage)
        case .unsupportedLanguageOrLocale:
            return TranscriberError.engineFailure(unsupportedLanguageMessage(nil))
        case .rateLimited, .concurrentRequests:
            return TranscriberError.engineFailure(busyMessage)
        case .assetsUnavailable:
            return TranscriberError.modelUnavailable(Availability.modelNotReady.explanation)
        default:
            return TranscriberError.engineFailure(error.localizedDescription)
        }
    }
    #endif

    private static var tooLongMessage: String {
        NSLocalizedString(
            "intelligence.error.tooLong", bundle: .module,
            value: "the text sent is longer than the macOS language model can read at once",
            comment: "")
    }

    private static var timeoutMessage: String {
        NSLocalizedString(
            "intelligence.error.timeout", bundle: .module,
            value: "the macOS language model took too long to answer", comment: "")
    }

    private static var busyMessage: String {
        NSLocalizedString(
            "intelligence.error.busy", bundle: .module,
            value: "the macOS language model is busy; try again in a moment", comment: "")
    }

    private static func unsupportedLanguageMessage(_ code: String?) -> String {
        guard let code, !code.isEmpty else {
            return NSLocalizedString(
                "intelligence.error.unsupportedLanguage", bundle: .module,
                value: "the macOS language model does not support the language of this text",
                comment: "")
        }
        return String(
            format: NSLocalizedString(
                "intelligence.error.unsupportedLanguageNamed", bundle: .module,
                value: "the macOS language model does not support %@", comment: ""),
            LanguageDetector.displayName(for: code))
    }

    /// Le modèle du système, réglé pour transformer un contenu que l'utilisateur possède déjà.
    ///
    /// Les garde-fous par défaut jugent l'invite avant de produire quoi que ce soit : mesuré
    /// sur un entretien français consacré à la sécurité informatique des voitures, le compte
    /// rendu était refusé quatre fois sur quatre en moins d'une seconde, quand le résumé du
    /// même fichier passait. Le refus dépend de l'invite autant que du contenu, il frappe donc
    /// une fonction et pas une autre, ce qui le fait passer pour une panne.
    ///
    /// Rien n'est produit ici : le texte vient d'un fichier de l'utilisateur, la réponse ne
    /// sort pas de sa machine et n'est lue que par lui. C'est le cas que
    /// `permissiveContentTransformations` prévoit, et avec ce réglage les quatre mêmes appels
    /// aboutissent. Le garde-fou reste actif pour le reste, d'où le refus toujours traité.
    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    static var model: SystemLanguageModel {
        SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
    }
    #endif

    /// Le modèle a une fenêtre limitée : les transcriptions longues sont réduites en
    /// conservant le début, la fin, et un échantillonnage régulier du milieu.
    public func transcriptText(
        _ document: TranscriptDocument, limit: Int = 12000, includeTimecodes: Bool = false
    ) -> String {
        TranscriptLines(document, timecodes: includeTimecodes).condensed(limit: limit).text
    }

    /// Habillage toléré autour d'un marqueur de section : deux-points, dièses de titre
    /// Markdown, astérisques de mise en gras. Les variantes pleine chasse accompagnent leurs
    /// équivalents ASCII, espace idéographique U+3000 compris : un modèle qui rédige en
    /// japonais ou en chinois les emploie naturellement, et c'est désormais le cas courant
    /// puisque la réponse suit la langue de la transcription. Le tiret en est absent
    /// volontairement, faute de quoi une entrée « - Actions » serait prise pour un marqueur ;
    /// le point idéographique aussi, car il termine les phrases du contenu et le retirer
    /// amputerait la dernière phrase de chaque section.
    private static let markerDecorations = CharacterSet(charactersIn: " :#*\u{3000}：＃＊")

    /// Deux-points acceptés entre un marqueur et son contenu, variante pleine chasse comprise.
    private static let markerColons: Set<Character> = [":", "："]

    /// Puces acceptées en tête d'entrée. Le point médian et le tiret pleine chasse sont ceux
    /// qu'emploie une liste rédigée en japonais ou en chinois.
    private static let bulletPrefixes: Set<Character> = ["-", "•", "・", "－"]

    /// Puces qui ne valent que suivies d'un blanc. L'astérisque sert aussi la mise en gras :
    /// le modèle écrit « *   Marie rédige la note », mais aussi « **Marie** rédige la note »,
    /// et retirer l'étoile sans regarder la suite ampute le second cas.
    private static let spacedBulletPrefixes: Set<Character> = ["*", "＊"]

    /// Séparateurs acceptés entre deux mots clés. La virgule ASCII ne suffit pas : un modèle
    /// qui répond en japonais ou en chinois emploie naturellement la virgule idéographique ou
    /// sa variante pleine chasse.
    private static let keywordSeparators = CharacterSet(charactersIn: ",;、，；")

    /// Marqueurs de section reconnus : ceux de l'invite, les anciens marqueurs français, et
    /// leurs traductions dans les langues de l'application.
    ///
    /// L'invite exige les marqueurs anglais, mais le modèle de macOS les traduit parfois quand
    /// il rédige dans une autre langue (mesuré : « SOMMAIRE »), et la section entière était
    /// alors perdue, ses lignes rangées dans la précédente.
    private static let sectionMarkers: [String: String] = {
        var markers: [String: String] = [:]
        let names: [(String, [String])] = [
            (
                "resume",
                [
                    IntelligencePrompts.summaryMarker, "RESUME", "RÉSUMÉ", "SOMMAIRE", "SYNTHÈSE",
                    "SYNTHESE", "RESUMEN", "ZUSAMMENFASSUNG", "RIASSUNTO", "SINTESI", "RESUMO",
                    "SAMENVATTING", "要約", "概要", "摘要", "总结", "總結",
                ]
            ),
            (
                "decisions",
                [
                    IntelligencePrompts.decisionsMarker, "DÉCISIONS", "DECISIONES",
                    "ENTSCHEIDUNGEN", "BESCHLÜSSE", "DECISIONI", "DECISÕES", "DECISOES",
                    "BESLUITEN", "決定事項", "決定", "决定", "决策", "决定事项",
                ]
            ),
            (
                "actions",
                [
                    IntelligencePrompts.actionsMarker, "ACCIONES", "AKTIONEN", "MASSNAHMEN",
                    "MAẞNAHMEN", "AUFGABEN", "AZIONI", "AÇÕES", "ACOES", "ACTIES", "アクション",
                    "行动", "行动项", "待办事项",
                ]
            ),
            (
                "questions",
                [
                    IntelligencePrompts.questionsMarker, "QUESTIONS EN SUSPENS",
                    "QUESTIONS OUVERTES", "PREGUNTAS", "PREGUNTAS ABIERTAS", "FRAGEN",
                    "OFFENE FRAGEN", "DOMANDE", "DOMANDE APERTE", "PERGUNTAS",
                    "PERGUNTAS EM ABERTO", "VRAGEN", "OPEN VRAGEN", "質問", "未解決の質問", "问题",
                    "未解决的问题",
                ]
            ),
        ]
        for (section, spellings) in names {
            for spelling in spellings { markers[spelling] = section }
        }
        return markers
    }()

    /// Lignes entières, repliées, qui disent qu'une section est vide.
    private static let nothingWords: Set<String> = [
        "none", "nothing", "n/a", "na", "nil", "rien", "aucun", "aucune", "neant", "sans objet",
        "ninguno", "ninguna", "nada", "keine", "keiner", "nichts", "entfallt", "nessuno",
        "nessuna", "niente", "nulla", "nenhum", "nenhuma", "geen", "niets", "なし", "特になし",
        "ありません", "无", "没有", "暂无", "無",
    ]

    /// Négations suivies du nom de la section : « Aucune décision », « No open questions ».
    private static let nothingPattern = try? NSRegularExpression(
        pattern: """
            ^(no|not any|aucune?|pas de|pas d'|ningun[oa]?|sin|kein[e]?[rn]?|nessun[oa]?|\
            nenhum[a]?|geen)\\b.{0,24}\\b(decision|decisions|decisio|decisao|decisoes|\
            decisiones|decisione|decisioni|entscheidung|entscheidungen|beschluss|besluit|\
            besluiten|action|actions|accion|acciones|aktion|aktionen|massnahme|massnahmen|\
            aufgabe|aufgaben|azione|azioni|acao|acoes|actie|acties|question|questions|\
            pregunta|preguntas|frage|fragen|domanda|domande|pergunta|perguntas|vraag|vragen|\
            point|points|item|items|sujet|tema|punto)
            """, options: [.caseInsensitive])

    /// Vrai pour une ligne qui dit seulement que la section est vide.
    ///
    /// Mesuré sur le modèle de macOS, quatre fois sur quatre avec un entretien sans décision :
    /// il remplit chaque section malgré la consigne (« Décisions : rien à décider. », « Aucune
    /// décision n'a été prise. »), et ces phrases s'affichaient comme des décisions. Une vraie
    /// décision peut commencer par une négation (« Aucune embauche avant septembre ») : seule
    /// est écartée la ligne vide de sens, faite d'un mot de néant ou d'une négation suivie du
    /// nom d'une section, et jamais une ligne qui cite un instant, puisque rien n'y a été dit.
    static func saysNothing(_ entry: String) -> Bool {
        guard !entry.contains("[") else { return false }
        let folded = entry.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        guard !folded.isEmpty else { return true }
        if nothingWords.contains(folded) { return true }
        let firstWord = folded.split(whereSeparator: { !$0.isLetter && $0 != "/" }).first.map(String.init)
        if let firstWord, ["rien", "nothing", "nada", "nichts", "niente", "niets"].contains(firstWord) {
            return true
        }
        let range = NSRange(folded.startIndex..<folded.endIndex, in: folded)
        return nothingPattern?.firstMatch(in: folded, range: range) != nil
    }

    /// Forme comparable d'un marqueur : casse ignorée, habillage retiré.
    private static func normalizedMarker(_ text: String) -> String {
        text.uppercased().trimmingCharacters(in: markerDecorations)
    }

    /// Ramène les deux-points pleine chasse sur leur équivalent ASCII, un caractère pour un :
    /// les préfixes restent ainsi écrits en ASCII, et les longueurs mesurées sur eux restent
    /// valables sur la ligne d'origine.
    private static func asciiColons(_ text: String) -> String {
        String(text.map { markerColons.contains($0) ? ":" : $0 })
    }

    public static func parseDigest(_ answer: String) -> MeetingDigest {
        parseDigest(answer, keepingUnmarkedText: true)
    }

    /// `keepingUnmarkedText` vaut faux quand la réponse recopie la transcription : sans
    /// marqueur, elle n'est alors pas une synthèse mais la transcription elle-même.
    static func parseDigest(_ answer: String, keepingUnmarkedText: Bool) -> MeetingDigest {
        var digest = MeetingDigest()
        var section = ""
        var unmarked: [String] = []
        for rawLine in answer.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            // Les marqueurs sont volontairement invariables : seul le contenu suit la langue
            // de la transcription. Un marqueur ne vaut que s'il occupe toute la ligne, ou s'il
            // introduit le contenu par un deux-points : une action rédigée « Resume the
            // negotiation with the vendor. » ou une décision « Decisions on the vendor were
            // postponed. » est du contenu, pas un changement de section. Les anciens marqueurs
            // français restent reconnus, pour qu'une réponse encore en vol ou un compte rendu
            // mis en cache avant ce changement continue d'être analysé correctement.
            var content = line
            if let name = Self.sectionMarkers[Self.normalizedMarker(line)] {
                section = name
                continue
            }
            if let colon = line.firstIndex(where: { Self.markerColons.contains($0) }),
                let name = Self.sectionMarkers[Self.normalizedMarker(String(line[..<colon]))]
            {
                // « ACTIONS : Marie rédige la note » : le modèle a rassemblé le marqueur et la
                // première entrée sur une seule ligne, il ne faut perdre ni l'un ni l'autre.
                section = name
                content = String(line[line.index(after: colon)...])
                    .trimmingCharacters(in: Self.markerDecorations)
                if content.isEmpty { continue }
            }
            var value = content
            // Les puces se répètent : l'invite en demande une, le modèle écrit parfois
            // « - - Marie rédige la note ». Une seule passe laissait le tiret superflu dans
            // l'entrée affichée, à côté de la puce dessinée par la vue.
            while let bullet = value.first,
                Self.bulletPrefixes.contains(bullet)
                    || (Self.spacedBulletPrefixes.contains(bullet)
                        && value.dropFirst().first?.isWhitespace == true)
            {
                value = String(value.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            if section.isEmpty {
                unmarked.append(value)
                continue
            }
            if section != "resume", Self.saysNothing(value) { continue }
            switch section {
            case "resume":
                digest.summary += digest.summary.isEmpty ? value : " " + value
            case "decisions": digest.decisions.append(value)
            case "actions": digest.actions.append(value)
            case "questions": digest.questions.append(value)
            default: break
            }
        }
        // Une réponse sans aucun marqueur était perdue en entier et laissait le panneau vide :
        // elle devient la synthèse. Quand des marqueurs existent, ce qui les précède n'est
        // qu'un préambule (« Voici le compte rendu : ») et reste écarté.
        if section.isEmpty, !unmarked.isEmpty, keepingUnmarkedText {
            digest.summary = unmarked.joined(separator: " ")
        }
        return digest
    }

    /// Retire le premier préfixe reconnu, sans dépendre d'une longueur écrite en dur.
    ///
    /// Les deux-points pleine chasse sont ramenés sur l'ASCII avant comparaison, sans changer
    /// le nombre de caractères : « KEYWORDS： A、B、C » est donc reconnu comme la ligne des
    /// mots clés, et le découpage sur la virgule idéographique peut opérer. L'espace après les
    /// deux-points reste facultatif, le contenu étant ensuite débarrassé de ses blancs,
    /// idéographiques compris.
    private static func value(afterAnyOf prefixes: [String], in line: String, uppercased: String)
        -> String?
    {
        let normalized = asciiColons(uppercased)
        for prefix in prefixes where normalized.hasPrefix(prefix) {
            return String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }
}

// MARK: - Consignes adressées au modèle

/// Invites envoyées au modèle de langue, local comme externe.
///
/// Ce ne sont pas des textes d'interface : elles ne sont jamais traduites et ne passent donc
/// pas par NSLocalizedString. Elles sont rédigées en anglais et demandent au modèle d'écrire
/// sa réponse dans la langue de la transcription analysée, pas dans celle de l'interface :
/// le résumé d'un entretien en allemand doit être en allemand, y compris pour un lecteur
/// japonais. Deux exceptions : la question libre, dont la réponse suit la langue de la
/// question posée, et la traduction, dont la langue cible est choisie par l'utilisateur.
public enum IntelligencePrompts {

    /// Couple consigne système / invite, prêt aussi bien pour `LocalIntelligence` que pour
    /// `ExternalIntelligence`.
    public struct Request: Sendable, Hashable {
        public var instructions: String
        public var prompt: String

        public init(instructions: String, prompt: String) {
            self.instructions = instructions
            self.prompt = prompt
        }
    }

    // MARK: Marqueurs de structure

    /// Marqueurs attendus dans la réponse du modèle.
    ///
    /// Ils restent en ASCII, en anglais et identiques quelle que soit la langue de la
    /// réponse : le contenu suit la transcription, la charpente non, faute de quoi l'analyse
    /// de la réponse casserait dans les neuf langues de l'application.
    public static let summaryMarker = "SUMMARY"
    public static let decisionsMarker = "DECISIONS"
    public static let actionsMarker = "ACTIONS"
    public static let questionsMarker = "QUESTIONS"
    public static let titlePrefix = "TITLE:"
    public static let keywordsPrefix = "KEYWORDS:"

    // MARK: Langue de rédaction

    /// Codes ISO qui ne désignent aucune langue réelle : mieux vaut alors la formule
    /// générique que de nommer une langue absurde dans la consigne.
    private static let placeholderCodes: Set<String> = ["und", "mul", "zxx", "mis"]

    /// Nom anglais d'un code langue, pour pouvoir nommer la langue dans une consigne.
    ///
    /// Volontairement distinct de `LanguageDetector.displayName(for:)`, qui rend le nom dans
    /// la langue de l'interface et ne sert qu'à l'affichage.
    public static func englishName(forLanguageCode code: String) -> String? {
        let trimmed = code.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !placeholderCodes.contains(trimmed.lowercased()) else {
            return nil
        }
        let english = Locale(identifier: "en_US")
        if let name = english.localizedString(forLanguageCode: trimmed) { return name }
        // "pt-BR", "zh-Hans" : on retombe sur la sous-étiquette principale.
        let base = trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)
        guard let base, base != trimmed, !placeholderCodes.contains(base.lowercased()) else {
            return nil
        }
        return english.localizedString(forLanguageCode: base)
    }

    /// Consigne de langue de rédaction. Quand le code est connu, la langue est nommée : un
    /// modèle suit une consigne explicite bien plus fidèlement qu'une formule générique.
    public static func languageDirective(for code: String?) -> String {
        guard let code, let name = englishName(forLanguageCode: code) else {
            return "Write your answer in the same language as the transcript."
        }
        return "Write your answer in \(name), the language of the transcript."
    }

    /// Consigne de langue pour une question libre. Ici, c'est la question qui commande, pas
    /// la transcription : un lecteur francophone qui interroge un entretien allemand attend
    /// une réponse en français. Une langue explicitement demandée par l'appelant reste
    /// prioritaire.
    public static func answerLanguageDirective(for code: String?) -> String {
        guard let code, let name = englishName(forLanguageCode: code) else {
            return "Answer in the language of the question, not in the language of the transcript."
        }
        return "Write your answer in \(name)."
    }

    // MARK: Invites

    /// Noms des locuteurs, déduits du contenu.
    ///
    /// Les locuteurs sont désignés par des étiquettes invariantes plutôt que par leur nom
    /// affiché, qui suit la langue de l'interface : l'analyse de la réponse doit fonctionner
    /// à l'identique sur une interface japonaise et sur une interface française.
    public static func speakerNames(
        transcript: String, labels: [String], candidates: [String] = []
    ) -> Request {
        let list = labels.joined(separator: ", ")
        let roster =
            candidates.isEmpty
            ? ""
            : """

                The people in this recording are: \(candidates.joined(separator: ", ")).
                Use only these names. Never invent a name that is not in this list.
                """
        return Request(
            instructions: """
                You identify who is speaking in a transcript, using only what is said in it.
                A name counts only when the transcript states it: someone introduces
                themselves, or another speaker addresses them by name.
                You never guess from the topic, the tone, or a role. When a speaker is never
                named, you answer UNKNOWN for that speaker.
                Answer in English structure regardless of the transcript language.
                """,
            prompt: """
                Below is a transcript where each speaker is written as an invariant label.
                For every label, give the person's name as stated in the transcript, or
                UNKNOWN.\(roster)

                Answer with one line per speaker, nothing else, in this exact form:
                \(labels.first ?? "SPEAKER_01"): Name
                Labels to answer for: \(list)

                \(transcript)
                """)
    }

    /// Longueur du résumé : un tiers de la transcription, entre 20 et 180 mots.
    ///
    /// Un plafond fixe de 180 mots, demandé pour une transcription de 27, laissait au modèle
    /// cent cinquante mots à remplir avec ce qui n'avait pas été dit : mesuré, trois résumés
    /// sur quatre d'un enregistrement d'une phrase inventaient des intervenants et un débat.
    public static func summaryWordLimit(transcriptWords: Int) -> Int {
        min(180, max(20, transcriptWords / 3))
    }

    /// Règle commune aux invites qui rédigent à partir de la transcription.
    ///
    /// « Never add information » ne suffisait pas : mesuré sur l'entretien de démonstration,
    /// deux résumés sur trois prêtaient aux locuteurs des fonctions absentes du texte
    /// (« responsable des transports urbains »). Le modèle tient un rôle pour une
    /// reformulation, pas pour un ajout ; il faut le nommer pour l'interdire.
    static let faithfulnessRule = """
        You stay strictly faithful to the content: you never add information that is absent
        from the text, and you never invent a figure or a name. You never state a role, a job
        title, an affiliation or a participant that the transcript does not mention: refer to
        an unnamed speaker by the label the transcript uses.
        """

    /// Liste des locuteurs, à donner au modèle avec l'interdiction d'en citer d'autres.
    ///
    /// Mesuré sur l'entretien de démonstration (deux locuteurs qui alternent) : trois résumés
    /// sur quatre parlaient d'« un troisième » qui demandait des recommandations, le modèle
    /// comptant les tours de parole comme autant de personnes. Le nombre exact, avec les
    /// étiquettes, l'en empêche.
    static func speakerRoster(_ speakers: [String]) -> String {
        guard !speakers.isEmpty else { return "" }
        let count = speakers.count == 1 ? "one speaker" : "\(speakers.count) speakers"
        return "The transcript has exactly \(count): \(speakers.joined(separator: ", ")). "
            + "Refer to each of them by this name every time, never as a speaker, a host or "
            + "an anonymous person. Never mention any other person as taking part."
    }

    /// LLM-01 · Résumé de la transcription.
    public static func summary(
        transcript: String, maximumWords: Int = 180, language: String? = nil,
        speakers: [String] = []
    ) -> Request {
        let directive = languageDirective(for: language)
        return Request(
            instructions: """
                You summarize interview and meeting transcripts.
                \(faithfulnessRule)
                \(directive)
                """,
            prompt: """
                Summarize the transcript below in \(maximumWords) words or fewer, as prose,
                without any bullet list. Mention the salient points and what each speaker says
                or asks. A short transcript gets a short summary.
                \(speakerRoster(speakers))
                \(directive)

                \(transcript)
                """)
    }

    /// Résumé d'une tranche d'une transcription trop longue pour être lue d'un bloc.
    ///
    /// Le numéro de la tranche est dit au modèle : sans lui, il résume chaque morceau comme un
    /// entretien complet, avec une ouverture et une conclusion qui n'existent pas.
    public static func partialSummary(
        transcript: String, part: Int, of parts: Int, maximumWords: Int, language: String? = nil,
        speakers: [String] = []
    ) -> Request {
        let directive = languageDirective(for: language)
        return Request(
            instructions: """
                You summarize one part of a longer interview or meeting transcript.
                \(faithfulnessRule)
                \(directive)
                """,
            prompt: """
                This is part \(part) of \(parts) of the same recording. Summarize what is said
                in this part only, in \(maximumWords) words or fewer, as prose, without any
                bullet list. Do not introduce or conclude the recording as a whole.
                \(speakerRoster(speakers))
                \(directive)

                \(transcript)
                """)
    }

    /// Fusion des résumés de tranches en un résumé de l'enregistrement entier.
    public static func mergedSummary(
        partials: [String], maximumWords: Int, language: String? = nil, speakers: [String] = []
    ) -> Request {
        let directive = languageDirective(for: language)
        let parts = partials.enumerated()
            .map { "Part \($0.offset + 1):\n\($0.element)" }
            .joined(separator: "\n\n")
        return Request(
            instructions: """
                You combine summaries of consecutive parts of one recording into a single
                summary.
                \(faithfulnessRule)
                \(directive)
                """,
            prompt: """
                Below are summaries of consecutive parts of the same recording, in order.
                Write one summary of the whole recording in \(maximumWords) words or fewer, as
                prose, without any bullet list, keeping the order in which topics come up.
                Use only what these summaries say.
                \(speakerRoster(speakers))
                \(directive)

                \(parts)
                """)
    }

    /// LLM-02 · Compte rendu structuré d'une réunion.
    ///
    /// L'invite dit ce qu'attend chaque section et interdit la citation. Sans cela, mesuré sur
    /// un entretien de trente minutes, le modèle recopiait la transcription sous les quatre
    /// marqueurs : dix mille caractères de citations horodatées au lieu d'un compte rendu, et
    /// une fois sur deux un appel qui finissait par déborder la fenêtre après une minute. Une
    /// consigne qui décrit la charpente attendue sans dire ce qu'on veut y lire laisse le
    /// modèle remplir avec ce qu'il a sous les yeux.
    public static func digest(
        transcript: String, language: String? = nil, speakers: [String] = []
    ) -> Request {
        let directive = languageDirective(for: language)
        return Request(
            instructions: """
                You report on meeting and interview transcripts, in your own words.
                You never copy a sentence from the transcript: every line you write is your
                own wording of what was said. You invent nothing either: when the transcript
                holds nothing for a section, you leave that section empty.
                Each line of the transcript starts with the moment it was said, in square
                brackets. End a decision, an action or a question with the moment it was
                raised, for example [12:04], and only with a moment that appears in the
                transcript.
                \(directive)
                """,
            prompt: """
                Report on the transcript below in exactly four sections, in this order, each
                introduced by its marker alone on its line:

                \(summaryMarker): one paragraph of prose, 120 words or fewer, in your own words.
                \(decisionsMarker): what the speakers settled, one short line per decision.
                \(actionsMarker): what someone is to do next, one short line per action.
                \(questionsMarker): what was raised and left unanswered, one short line each.

                Write every entry in your own words, never as a quotation, and keep it under
                twenty words. A section with nothing to report stays empty: write no line
                under it at all, not even a dash or a sentence saying that it is empty. An
                interview often has neither decision nor action.
                Reproduce these four markers exactly as written above, in English capital
                letters, even when the rest of your answer is in another language.
                \(speakerRoster(speakers))
                \(directive)

                \(transcript)
                """)
    }

    /// LLM-03 · Titre et mots clés.
    public static func titleAndKeywords(transcript: String, language: String? = nil) -> Request {
        let directive = languageDirective(for: language)
        return Request(
            instructions: """
                You name documents factually.
                \(directive)
                """,
            prompt: """
                Suggest a short title (under 60 characters) for the transcript below, then
                five keywords. Answer exactly in this form, keeping both prefixes in English
                capital letters even when the title and the keywords are in another language:
                \(titlePrefix) ...
                \(keywordsPrefix) word1, word2, word3, word4, word5

                \(directive)

                \(transcript)
                """)
    }

    /// LLM-04 · Question libre sur une transcription.
    ///
    /// `language` n'est pas la langue de la transcription mais celle imposée à la réponse ;
    /// laissé nil, le modèle répond dans la langue de la question.
    public static func answer(
        question: String, transcript: String, history: String = "", language: String? = nil
    ) -> Request {
        let directive = answerLanguageDirective(for: language)
        // Les tours précédents sont donnés comme un rappel, avant la transcription : sans
        // eux, « et lui, il en pense quoi ? » n'a pas de référent et le modèle répond à côté
        // ou demande des précisions que l'utilisateur croit avoir déjà données.
        let recall = history.isEmpty
            ? ""
            : """

                Earlier turns of this conversation, oldest first:
                \(history)

                """
        return Request(
            instructions: """
                You answer questions about a transcript, in your own words.
                You rely only on the transcript provided. If the answer is not in it, say so
                plainly instead of guessing. You never reproduce the transcript: you answer
                the question that was asked, briefly, and quote at most a few words when they
                carry the answer.
                Each line of the transcript starts with the moment it was said, in square
                brackets. When you point at a passage, cite that moment the same way, for
                example [12:04]. Only cite a moment that appears in the transcript.
                This is a conversation: the question may refer to what was just said, and
                your answer continues it rather than starting over.
                \(directive)
                """,
            prompt: """
                Transcript:
                \(transcript)
                \(recall)
                Answer the question below from that transcript, in one short paragraph of your
                own words, never by copying lines of the transcript.

                Question: \(question)

                \(directive)
                """)
    }

    /// Traduction d'un lot de segments numérotés.
    ///
    /// Le numéro de chaque ligne revient dans la réponse : c'est ce qui permet de ranger chaque
    /// traduction sous son segment, donc sous son horodatage et son locuteur. Sans numéros, un
    /// modèle qui fusionne deux phrases décale tout le reste du lot.
    public static func segmentTranslation(
        lines: [(number: Int, text: String)], toLanguageCode code: String
    ) -> Request {
        let name = englishName(forLanguageCode: code) ?? LanguageDetector.displayName(for: code)
        let body = lines.map { "\($0.number): \($0.text)" }.joined(separator: "\n")
        return Request(
            instructions: """
                You translate transcripts faithfully, with no comment and no addition. You
                translate every numbered line on its own and keep its number.
                """,
            prompt: """
                Translate each numbered line below into \(name). Answer with exactly one line per
                number, in the same order, written as the number, a colon and the translation,
                for example "1: ...". Never merge two lines, never skip one, add nothing else.

                \(body)
                """)
    }

    /// Lignes « 12: texte » d'une réponse, numérotation pleine chasse comprise.
    public static func numberedLines(in answer: String) -> [(number: Int, text: String)] {
        answer.components(separatedBy: .newlines).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let digits = trimmed.prefix(while: \.isNumber)
            // Seuls le numéro et son séparateur sont ramenés en ASCII : la traduction elle-même
            // garde ses caractères pleine chasse.
            guard !digits.isEmpty,
                let number = Int(String(digits).folding(options: .widthInsensitive, locale: nil))
            else { return nil }
            var rest = trimmed.dropFirst(digits.count).drop(while: \.isWhitespace)
            guard let separator = rest.first, ":.)：．）".contains(separator) else { return nil }
            rest = rest.dropFirst().drop(while: \.isWhitespace)
            return (number, String(rest).trimmingCharacters(in: .whitespaces))
        }
    }

    /// ASR-10 · Traduction. La langue cible est ici choisie par l'utilisateur, la réponse ne
    /// suit donc ni la transcription ni l'interface.
    public static func translation(of text: String, toLanguageCode code: String) -> Request {
        // Le nom anglais est mieux reconnu par le modèle que le nom localisé, destiné à
        // l'affichage.
        let name = englishName(forLanguageCode: code) ?? LanguageDetector.displayName(for: code)
        return Request(
            instructions: "You translate faithfully, with no comment and no addition.",
            prompt: """
                Translate the text below into \(name). Return the translation only.

                \(text)
                """)
    }
}
