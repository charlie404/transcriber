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
    }

    /// LLM-01 · Résumé de la transcription.
    ///
    /// `language` permet d'imposer la langue de rédaction ; par défaut, c'est celle détectée
    /// ou choisie pour l'enregistrement, jamais celle de l'interface.
    public func summarize(
        _ document: TranscriptDocument, maximumWords: Int = 180, language: String? = nil
    ) async throws -> String {
        try await respond(
            IntelligencePrompts.summary(
                transcript: transcriptText(document, limit: Budget.summary),
                maximumWords: maximumWords,
                language: language ?? document.recording.language))
    }

    /// LLM-02 · Décisions, actions et questions en suspens.
    public func digest(_ document: TranscriptDocument, language: String? = nil) async throws
        -> MeetingDigest
    {
        let answer = try await respond(
            IntelligencePrompts.digest(
                transcript: transcriptText(
                    document, limit: Budget.digest, includeTimecodes: true),
                language: language ?? document.recording.language))
        return Self.parseDigest(answer)
    }

    /// LLM-03 · Titre et mots clés.
    public func titleAndKeywords(_ document: TranscriptDocument, language: String? = nil)
        async throws -> TitleSuggestion
    {
        let answer = try await respond(
            IntelligencePrompts.titleAndKeywords(
                transcript: transcriptText(document, limit: Budget.title),
                language: language ?? document.recording.language))

        var title = document.recording.title
        var keywords: [String] = []
        for line in answer.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let upper = trimmed.uppercased()
            // Les préfixes français d'origine restent acceptés : une réponse encore en vol,
            // ou un résultat mis en cache avant ce changement, doit rester lisible.
            if let value = Self.value(
                afterAnyOf: [IntelligencePrompts.titlePrefix, "TITRE:"], in: trimmed,
                uppercased: upper)
            {
                title = value
            } else if let value = Self.value(
                afterAnyOf: [IntelligencePrompts.keywordsPrefix, "MOTS:"], in: trimmed,
                uppercased: upper)
            {
                keywords = value
                    .components(separatedBy: Self.keywordSeparators)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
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
        question: String, in document: TranscriptDocument, language: String? = nil
    ) async throws -> String {
        try await respond(
            IntelligencePrompts.answer(
                question: question,
                transcript: transcriptText(
                    document, limit: Budget.answer, includeTimecodes: true),
                language: language))
    }

    /// Noms des locuteurs déduits de ce qui se dit dans la transcription.
    ///
    /// La liste rendue ne contient que des propositions défendables : un nom qui n'apparaît
    /// pas dans le texte est écarté, et une liste de participants, si elle est fournie, fait
    /// autorité. L'appelant décide ensuite lesquelles appliquer.
    public func identifySpeakerNames(
        _ document: TranscriptDocument, candidates: [String] = []
    ) async throws -> [SpeakerNameInference.Proposal] {
        let labels = SpeakerNameInference.labels(for: document)
        guard !labels.isEmpty else { return [] }
        let transcript = SpeakerNameInference.transcript(
            document, labels: labels, limit: Budget.speakerNames)
        let answer = try await respond(
            IntelligencePrompts.speakerNames(
                transcript: transcript, labels: labels.map(\.label), candidates: candidates))
        let parsed = SpeakerNameInference.parse(answer, labels: Set(labels.map(\.label)))
        return SpeakerNameInference.proposals(
            from: parsed, labels: labels, transcript: transcript, candidates: candidates)
    }

    /// ASR-10 · Traduction de la transcription, sur l'appareil.
    public func translate(_ text: String, to languageCode: String) async throws -> String {
        try await respond(IntelligencePrompts.translation(of: text, toLanguageCode: languageCode))
    }

    // MARK: - Exécution

    private func respond(_ request: IntelligencePrompts.Request) async throws -> String {
        try await respond(instructions: request.instructions, prompt: request.prompt)
    }

    private func respond(instructions: String, prompt: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            guard Self.availability.isAvailable else {
                throw TranscriberError.modelUnavailable(Self.availability.explanation)
            }
            let session = LanguageModelSession(instructions: instructions)
            do {
                let response = try await session.respond(to: prompt)
                return response.content.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                throw TranscriberError.engineFailure(error.localizedDescription)
            }
        }
        #endif
        throw TranscriberError.modelUnavailable(Self.availability.explanation)
    }

    /// Le modèle a une fenêtre limitée : les transcriptions longues sont réduites en
    /// conservant le début, la fin, et un échantillonnage régulier du milieu.
    public func transcriptText(
        _ document: TranscriptDocument, limit: Int = 12000, includeTimecodes: Bool = false
    ) -> String {
        var lines: [String] = []
        for segment in document.segments {
            let speaker = document.speaker(id: segment.speakerId)?.resolvedName ?? "?"
            // L'horodatage permet au modèle de citer un instant, donc à la réponse de devenir
            // cliquable. Sans lui, aucune citation n'est possible.
            if includeTimecodes {
                lines.append("[\(Self.timecode(segment.start))] \(speaker): \(segment.text)")
            } else {
                lines.append("\(speaker): \(segment.text)")
            }
        }


        let joined = lines.joined(separator: "\n")
        guard joined.count > limit else { return joined }

        // Le budget est exprimé en caractères, pas en nombre de lignes : une transcription
        // de trois heures et une d'une minute doivent produire la même taille d'invite.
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
        if !middle.isEmpty {
            // Un pas régulier donne un aperçu représentatif de tout le déroulé.
            let averageLength = max(1, middle.reduce(0) { $0 + $1.count + 1 } / middle.count)
            let wanted = max(1, middleBudget / averageLength)
            let step = max(1, middle.count / wanted)
            var length = 0
            for index in stride(from: 0, to: middle.count, by: step) {
                let line = middle[index]
                if length + line.count > middleBudget { break }
                sampled.append(line)
                length += line.count + 1
            }
        }

        var condensed = head
        if !sampled.isEmpty || !middle.isEmpty { condensed.append("[…]") }
        condensed.append(contentsOf: sampled)
        if !middle.isEmpty { condensed.append("[…]") }
        condensed.append(contentsOf: tail)
        return condensed.joined(separator: "\n")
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

    /// Séparateurs acceptés entre deux mots clés. La virgule ASCII ne suffit pas : un modèle
    /// qui répond en japonais ou en chinois emploie naturellement la virgule idéographique ou
    /// sa variante pleine chasse.
    private static let keywordSeparators = CharacterSet(charactersIn: ",;、，；")

    /// Marqueurs de section reconnus, anciens marqueurs français compris.
    private static let sectionMarkers: [String: String] = [
        IntelligencePrompts.summaryMarker: "resume",
        "RESUME": "resume",
        "RÉSUMÉ": "resume",
        IntelligencePrompts.decisionsMarker: "decisions",
        "DÉCISIONS": "decisions",
        IntelligencePrompts.actionsMarker: "actions",
        IntelligencePrompts.questionsMarker: "questions",
    ]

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
        var digest = MeetingDigest()
        var section = ""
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
            if let bullet = value.first, Self.bulletPrefixes.contains(bullet) {
                value = String(value.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            switch section {
            case "resume":
                digest.summary += digest.summary.isEmpty ? value : " " + value
            case "decisions": digest.decisions.append(value)
            case "actions": digest.actions.append(value)
            case "questions": digest.questions.append(value)
            default: break
            }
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

    /// LLM-01 · Résumé de la transcription.
    public static func summary(
        transcript: String, maximumWords: Int = 180, language: String? = nil
    ) -> Request {
        let directive = languageDirective(for: language)
        return Request(
            instructions: """
                You summarize interview and meeting transcripts.
                You stay strictly faithful to the content: you never add information that is
                absent from the text, and you never invent a figure or a name.
                \(directive)
                """,
            prompt: """
                Summarize the transcript below in \(maximumWords) words or fewer, as prose,
                without any bullet list. Mention the salient points and each person's
                position.
                \(directive)

                \(transcript)
                """)
    }

    /// LLM-02 · Compte rendu structuré d'une réunion.
    public static func digest(transcript: String, language: String? = nil) -> Request {
        let directive = languageDirective(for: language)
        return Request(
            instructions: """
                You analyze meeting transcripts. You invent nothing: if a section is absent
                from the transcript, you leave it empty.
                Each line of the transcript starts with the moment it was said, in square
                brackets. End a decision, an action or a question with the moment it was
                raised, for example [12:04], and only with a moment that appears in the
                transcript.
                \(directive)
                """,
            prompt: """
                From the transcript below, produce exactly four sections, in this order, each
                introduced by its marker alone on its line, with one entry per line prefixed
                by a dash:

                \(summaryMarker)
                \(decisionsMarker)
                \(actionsMarker)
                \(questionsMarker)

                Reproduce these four markers exactly as written above, in English capital
                letters, even when the rest of your answer is in another language.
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
    public static func answer(question: String, transcript: String, language: String? = nil)
        -> Request
    {
        let directive = answerLanguageDirective(for: language)
        return Request(
            instructions: """
                You answer questions about a transcript.
                You rely only on the transcript provided. If the answer is not in it, say so
                plainly instead of guessing.
                Each line of the transcript starts with the moment it was said, in square
                brackets. When you point at a passage, cite that moment the same way, for
                example [12:04]. Only cite a moment that appears in the transcript.
                \(directive)
                """,
            prompt: """
                Transcript:
                \(transcript)

                Question: \(question)

                \(directive)
                """)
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
