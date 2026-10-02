import Foundation

/// Repère les instants cités par le modèle et n'en garde que ceux qui existent vraiment.
///
/// Une réponse qui dit « il l'annonce à [12:04] » ne vaut que si l'on peut y aller. Deux
/// précautions rendent la chose sûre.
///
/// La première tient au modèle : il reçoit une transcription condensée et invente volontiers
/// un instant plausible. Un instant hors du fichier, ou trop loin de tout segment, retombe
/// donc en texte simple plutôt que d'envoyer l'utilisateur sur du vide. Un clic qui ne mène
/// nulle part ruine la confiance dans tout le panneau.
///
/// La seconde tient à la langue : l'analyse ne porte que sur des chiffres, des deux-points et
/// des crochets, mais un modèle qui rédige en japonais ou en chinois écrit spontanément des
/// crochets pleine chasse. Ils sont donc acceptés au même titre.
public enum CitedMoments {

    /// Un instant cité, situé dans le document.
    public struct Citation: Sendable, Hashable {
        /// Étendue dans le texte rendu, telle qu'elle a été écrite.
        public let range: Range<String.Index>
        /// Instant retenu, recalé sur le début du segment le plus proche.
        public let time: Double
        /// Texte de la citation, sans les crochets.
        public let label: String

        public init(range: Range<String.Index>, time: Double, label: String) {
            self.range = range
            self.time = time
            self.label = label
        }
    }

    /// Schéma des liens internes posés sur les instants cités. L'application l'intercepte
    /// pour déplacer la lecture ; aucun navigateur n'a à le connaître.
    public static let linkScheme = "transcriber-seek"

    /// Rend le texte avec ses instants cités transformés en liens, le reste inchangé.
    ///
    /// Le texte est reconstruit morceau par morceau : c'est le seul endroit où une erreur
    /// d'index ferait disparaître une partie de la réponse, défaut qu'aucune capture ne
    /// distingue d'un modèle qui aurait simplement peu écrit.
    public static func attributed(_ text: String, document: TranscriptDocument) -> AttributedString {
        let found = citations(in: text, document: document)
        guard !found.isEmpty else { return AttributedString(text) }

        var result = AttributedString()
        var cursor = text.startIndex
        for citation in found {
            result.append(AttributedString(String(text[cursor..<citation.range.lowerBound])))
            var piece = AttributedString(String(text[citation.range]))
            // Le lien suffit : SwiftUI le met en évidence. Le style de soulignement vit dans
            // SwiftUI, que le cœur ne lie pas et n'a pas à lier.
            piece.link = URL(string: "\(linkScheme)://\(citation.time)")
            result.append(piece)
            cursor = citation.range.upperBound
        }
        result.append(AttributedString(String(text[cursor...])))
        return result
    }

    /// Instant désigné par un lien interne, ou nil pour toute autre adresse.
    public static func time(fromLink url: URL) -> Double? {
        guard url.scheme == linkScheme else { return nil }
        let value = url.host() ?? url.absoluteString
            .replacingOccurrences(of: "\(linkScheme)://", with: "")
        return Double(value.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    }

    /// Écart maximal toléré entre l'instant cité et le début d'un segment réel.
    ///
    /// Au-delà, ce n'est plus une imprécision de lecture mais une invention : le modèle a
    /// composé un horodatage qui ne correspond à rien de ce qu'il a lu.
    public static let snapTolerance: Double = 30

    /// Instants cités dans un texte, validés contre les segments d'un document.
    public static func citations(in text: String, document: TranscriptDocument) -> [Citation] {
        let starts = document.segments.map(\.start).sorted()
        return citations(in: text, segmentStarts: starts, duration: document.duration)
    }

    /// Variante testable sans document complet.
    public static func citations(
        in text: String, segmentStarts: [Double], duration: Double
    ) -> [Citation] {
        var result: [Citation] = []
        var index = text.startIndex

        while index < text.endIndex {
            guard let open = text[index...].firstIndex(where: { isOpening($0) }) else { break }
            guard let close = text[text.index(after: open)...].firstIndex(where: { isClosing($0) })
            else { break }

            let inner = String(text[text.index(after: open)..<close])
            index = text.index(after: close)

            guard let seconds = parseTimecode(inner) else { continue }
            guard duration <= 0 || seconds <= duration + snapTolerance else { continue }
            guard let snapped = snap(seconds, to: segmentStarts) else { continue }
            result.append(
                Citation(range: open..<index, time: snapped, label: inner))
        }
        return result
    }

    /// Ramène un instant au début du segment le plus proche, ou l'écarte s'il n'en approche
    /// aucun. Sans segments connus, l'instant est pris tel quel.
    static func snap(_ seconds: Double, to starts: [Double]) -> Double? {
        guard !starts.isEmpty else { return max(0, seconds) }
        var best = starts[0]
        var bestDistance = abs(starts[0] - seconds)
        for start in starts.dropFirst() {
            let distance = abs(start - seconds)
            if distance < bestDistance {
                best = start
                bestDistance = distance
            }
        }
        // Un segment qui commence après l'instant cité reste acceptable : le modèle cite le
        // début d'une idée, pas la trame exacte.
        return bestDistance <= snapTolerance ? best : nil
    }

    /// Lit « 12:04 », « 1:02:03 », et leurs variantes pleine chasse. Rend nil pour tout le
    /// reste, y compris une plage « 12:04-12:30 » dont seul le début nous intéresse.
    static func parseTimecode(_ raw: String) -> Double? {
        let normalized = raw
            .replacingOccurrences(of: "：", with: ":")
            .trimmingCharacters(in: .whitespaces)
        // Une plage cite deux instants : le premier suffit pour se placer.
        let head = normalized.split(whereSeparator: { "-\u{2013}\u{2014}~".contains($0) }).first.map(String.init)
        guard let candidate = head?.trimmingCharacters(in: .whitespaces), !candidate.isEmpty else {
            return nil
        }
        let pieces = candidate.split(separator: ":", omittingEmptySubsequences: false)
        guard pieces.count == 2 || pieces.count == 3 else { return nil }

        var total: Double = 0
        for piece in pieces {
            let digits = String(piece).folding(options: .widthInsensitive, locale: nil)
            guard !digits.isEmpty, digits.allSatisfy({ $0.isNumber }), let value = Double(digits)
            else { return nil }
            total = total * 60 + value
        }
        // Minutes et secondes doivent rester lisibles : « 12:99 » n'est pas un horodatage.
        if let last = pieces.last.map(String.init),
            let seconds = Double(last.folding(options: .widthInsensitive, locale: nil)),
            seconds >= 60
        {
            return nil
        }
        return total
    }

    private static func isOpening(_ character: Character) -> Bool {
        character == "[" || character == "【" || character == "［"
    }

    private static func isClosing(_ character: Character) -> Bool {
        character == "]" || character == "】" || character == "］"
    }
}
