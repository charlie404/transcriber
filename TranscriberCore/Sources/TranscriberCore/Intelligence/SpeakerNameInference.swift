import Foundation

/// Déduit le nom des locuteurs de ce qui se dit dans la transcription.
///
/// Dans un entretien, une réunion ou un podcast, les noms sont presque toujours prononcés
/// (« bonjour Marie », « je suis Paul Martin »). Les nommer à la main reste pourtant la
/// corvée qui suit chaque transcription : la bibliothèque de voix ne sait attribuer que des
/// personnes déjà enrôlées, et un premier fichier ne l'est jamais.
///
/// Deux précautions gouvernent tout ce fichier.
///
/// La première tient à la langue : l'invite désigne chaque locuteur par une étiquette
/// invariante `SPEAKER_01`, jamais par son nom affiché. `Speaker.resolvedName` est rendu dans
/// la langue de l'interface (« Locuteur 1 », « 話者 1 ») ; construire l'invite avec lui
/// casserait l'analyse de la réponse dans huit langues sur neuf.
///
/// La seconde tient au modèle : un petit modèle sur l'appareil invente volontiers un nom
/// plausible. Un nom n'est donc retenu que s'il apparaît textuellement dans la transcription,
/// ou, quand l'utilisateur fournit une liste de participants, que s'il figure dans cette
/// liste. Les propositions restent des propositions : elles sont présentées à cocher, jamais
/// appliquées d'office.
public enum SpeakerNameInference {

    /// Un nom proposé pour un locuteur donné.
    public struct Proposal: Sendable, Hashable, Identifiable {
        public var id: Int64 { speakerId }
        public let speakerId: Int64
        /// Étiquette invariante utilisée dans l'invite, conservée pour le diagnostic.
        public let label: String
        public let name: String

        public init(speakerId: Int64, label: String, name: String) {
            self.speakerId = speakerId
            self.label = label
            self.name = name
        }
    }

    /// Réponses qui disent « je ne sais pas » plutôt que de nommer.
    private static let placeholders: Set<String> = [
        "unknown", "n/a", "na", "unclear", "unnamed", "none", "not stated", "not mentioned",
        "inconnu", "indéterminé",
    ]

    // MARK: - Étiquettes

    /// Étiquette invariante d'un locuteur, dans l'ordre d'apparition.
    public static func label(forIndex index: Int) -> String {
        String(format: "SPEAKER_%02d", index + 1)
    }

    /// Associe chaque locuteur du document à son étiquette, dans l'ordre où il prend la
    /// parole : c'est cet ordre que le modèle voit, et il aide à relier une présentation
    /// initiale au bon locuteur.
    public static func labels(for document: TranscriptDocument) -> [(speakerId: Int64, label: String)] {
        var seen: [Int64] = []
        for segment in document.segments {
            guard let id = segment.speakerId, !seen.contains(id) else { continue }
            seen.append(id)
        }
        // Un locuteur qui n'a aucun segment reste candidat : il peut avoir été créé par une
        // correction de diarisation.
        for speaker in document.speakers {
            guard let id = speaker.id, !seen.contains(id) else { continue }
            seen.append(id)
        }
        return seen.enumerated().map { ($0.element, label(forIndex: $0.offset)) }
    }

    /// Transcription mise en forme avec les étiquettes invariantes, condensée comme le fait
    /// `LocalIntelligence.transcriptText` : début, fin, et échantillon du milieu.
    public static func transcript(
        _ document: TranscriptDocument, labels: [(speakerId: Int64, label: String)],
        limit: Int = 12000
    ) -> String {
        let labelById = Dictionary(uniqueKeysWithValues: labels.map { ($0.speakerId, $0.label) })
        var lines: [String] = []
        for segment in document.segments {
            let label = segment.speakerId.flatMap { labelById[$0] } ?? "SPEAKER_00"
            lines.append("\(label): \(segment.text)")
        }
        let joined = lines.joined(separator: "\n")
        guard joined.count > limit else { return joined }

        let headBudget = limit / 2
        let tailBudget = limit - headBudget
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
        // Le début porte les présentations, la fin les salutations : ce sont les deux
        // endroits où un nom se prononce.
        return (head + ["[…]"] + tail).joined(separator: "\n")
    }

    // MARK: - Analyse de la réponse

    /// Lit les lignes « SPEAKER_01: Marie Dupont » rendues par le modèle.
    ///
    /// Tolère ce qu'un modèle ajoute spontanément : habillage Markdown, puces, deux-points
    /// pleine chasse des claviers idéographiques, et carte inversée (« Marie: SPEAKER_01 »),
    /// qu'il rend une fois sur dix malgré la consigne.
    public static func parse(_ answer: String, labels: Set<String>) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in answer.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            // Puces et habillage Markdown.
            while let first = line.first, "-*•#>".contains(first) {
                line.removeFirst()
                line = line.trimmingCharacters(in: .whitespaces)
            }
            line = line.replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespaces)

            let separators: [Character] = [":", "：", "="]
            guard let index = line.firstIndex(where: { separators.contains($0) }) else { continue }
            let left = String(line[line.startIndex..<index]).trimmingCharacters(in: .whitespaces)
            let right = String(line[line.index(after: index)...])
                .trimmingCharacters(in: .whitespaces)
            guard !left.isEmpty, !right.isEmpty else { continue }

            if labels.contains(left.uppercased()) {
                result[left.uppercased()] = right
            } else if labels.contains(right.uppercased()) {
                // Carte inversée : le modèle a mis le nom d'abord.
                result[right.uppercased()] = left
            }
        }
        return result
    }

    // MARK: - Assainissement

    /// Nettoie un nom proposé et rend nil quand il ne vaut rien.
    ///
    /// Retire les parenthèses (« Marie Dupont (interviewer) »), le rôle après une virgule
    /// (« Paul, journaliste »), les guillemets, et rejette les formules d'ignorance.
    public static func clean(_ raw: String) -> String? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let open = name.firstIndex(of: "(") { name = String(name[name.startIndex..<open]) }
        if let comma = name.firstIndex(of: ",") { name = String(name[name.startIndex..<comma]) }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”«».·-–—"))
        guard !name.isEmpty, name.count <= 60 else { return nil }
        guard !placeholders.contains(name.lowercased()) else { return nil }
        // « SPEAKER_02 » comme nom : le modèle a recopié l'étiquette au lieu de nommer.
        guard !name.uppercased().hasPrefix("SPEAKER_") else { return nil }
        // Un nom doit porter au moins une lettre.
        guard name.rangeOfCharacter(from: .letters) != nil else { return nil }
        return name
    }

    /// Retient les propositions défendables.
    ///
    /// Un nom absent de la transcription est écarté : c'est la seule barrière efficace contre
    /// l'invention. Quand une liste de participants est fournie, seuls ces noms sont acceptés,
    /// avec la casse que l'utilisateur a saisie. Un même nom n'est jamais attribué à deux
    /// locuteurs : le premier dans l'ordre de parole le garde.
    public static func proposals(
        from parsed: [String: String], labels: [(speakerId: Int64, label: String)],
        transcript: String, candidates: [String] = []
    ) -> [Proposal] {
        let haystack = transcript.lowercased()
        let candidateByLowercased = Dictionary(
            candidates.compactMap { candidate -> (String, String)? in
                guard let cleaned = clean(candidate) else { return nil }
                return (cleaned.lowercased(), cleaned)
            }, uniquingKeysWith: { first, _ in first })

        var used: Set<String> = []
        var result: [Proposal] = []
        for (speakerId, label) in labels {
            guard let raw = parsed[label], let cleaned = clean(raw) else { continue }
            let key = cleaned.lowercased()

            let name: String
            if !candidateByLowercased.isEmpty {
                // Une liste fournie fait autorité : hors de cette liste, rien n'est accepté.
                guard let match = candidateByLowercased[key] else { continue }
                name = match
            } else {
                guard haystack.contains(key) else { continue }
                name = cleaned
            }
            guard !used.contains(name.lowercased()) else { continue }
            used.insert(name.lowercased())
            result.append(Proposal(speakerId: speakerId, label: label, name: name))
        }
        return result
    }
}
