import Foundation
import GRDB

/// Rechercher et remplacer dans une transcription, avec expressions régulières (EDI-07).
public struct DocumentSearch: Sendable {

    public struct Match: Sendable, Hashable, Identifiable {
        public var id: String { "\(segmentId)-\(range.location)" }
        public let segmentId: Int64
        public let segmentIndex: Int
        public let start: Double
        public let range: NSRange
        public let preview: String
        public let matchedText: String
    }

    public struct Options: Sendable, Hashable {
        public var useRegularExpression = false
        public var caseSensitive = false
        public var wholeWords = false

        public init(
            useRegularExpression: Bool = false, caseSensitive: Bool = false,
            wholeWords: Bool = false
        ) {
            self.useRegularExpression = useRegularExpression
            self.caseSensitive = caseSensitive
            self.wholeWords = wholeWords
        }
    }

    public let store: LibraryStore

    public init(store: LibraryStore) {
        self.store = store
    }

    public func find(_ pattern: String, in document: TranscriptDocument, options: Options = Options())
        throws -> [Match]
    {
        guard !pattern.isEmpty else { return [] }
        let regex = try Self.makeRegex(pattern, options: options)
        var matches: [Match] = []

        for (index, segment) in document.segments.enumerated() {
            guard let segmentId = segment.id else { continue }
            let text = segment.text
            let full = NSRange(text.startIndex..., in: text)
            regex.enumerateMatches(in: text, options: [], range: full) { result, _, _ in
                guard let result, let range = Range(result.range, in: text) else { return }
                matches.append(
                    Match(
                        segmentId: segmentId, segmentIndex: index, start: segment.start,
                        range: result.range,
                        preview: Self.preview(of: text, around: range),
                        matchedText: String(text[range])))
            }
        }
        return matches
    }

    /// Résultat d'un remplacement global.
    public struct Replacement: Sendable {
        /// Nombre d'occurrences remplacées.
        public let count: Int
        /// Textes d'origine, par segment.
        public let undo: [Int64: String]
        /// Jeton qui défait le remplacement entier d'un seul coup, mots et horodatages
        /// compris : c'est lui qu'il faut inscrire dans le gestionnaire d'annulation.
        public let token: SpeakerOperations.UndoToken
    }

    /// Remplace toutes les occurrences en une seule écriture, annulable d'un seul coup.
    ///
    /// Le remplacement passait segment par segment sans rien inscrire dans l'historique : une
    /// fois la feuille fermée, rien ne le défaisait, et l'annulation qu'elle proposait
    /// réécrivait le texte en recalculant les horodatages des mots touchés au lieu de les
    /// rendre.
    @discardableResult
    public func replaceAll(
        _ pattern: String, with replacement: String, in document: TranscriptDocument,
        options: Options = Options()
    ) throws -> Replacement {
        let regex = try Self.makeRegex(pattern, options: options)
        var previousTexts: [Int64: String] = [:]
        var updatedTexts: [Int64: String] = [:]
        var replaced = 0

        for segment in document.segments {
            guard let segmentId = segment.id else { continue }
            let text = segment.text
            let range = NSRange(text.startIndex..., in: text)
            let count = regex.numberOfMatches(in: text, options: [], range: range)
            guard count > 0 else { continue }

            let template = options.useRegularExpression
                ? replacement
                : NSRegularExpression.escapedTemplate(for: replacement)
            previousTexts[segmentId] = text
            updatedTexts[segmentId] = regex.stringByReplacingMatches(
                in: text, options: [], range: range, withTemplate: template)
            replaced += count
        }
        let token = try SpeakerOperations(store: store).updateTexts(updatedTexts)
        return Replacement(count: replaced, undo: previousTexts, token: token)
    }

    /// Défait un remplacement global à l'identique, mots et horodatages compris.
    public func undoReplacement(_ replacement: Replacement) throws {
        try SpeakerOperations(store: store).revert(replacement.token)
    }

    /// Restaure les textes d'origine après un remplacement global, en recalant les mots.
    ///
    /// Préférer `undoReplacement(_: Replacement)`, qui rend aussi les horodatages d'origine.
    public func undoReplacement(_ undo: [Int64: String]) throws {
        try SpeakerOperations(store: store).updateTexts(undo)
    }

    // MARK: - Utilitaires

    static func makeRegex(_ pattern: String, options: Options) throws -> NSRegularExpression {
        var expression = options.useRegularExpression
            ? pattern : NSRegularExpression.escapedPattern(for: pattern)
        if options.wholeWords { expression = "\\b(?:\(expression))\\b" }
        var regexOptions: NSRegularExpression.Options = []
        if !options.caseSensitive { regexOptions.insert(.caseInsensitive) }
        do {
            return try NSRegularExpression(pattern: expression, options: regexOptions)
        } catch {
            throw TranscriberError.invalidOperation(
                String(
                    format: NSLocalizedString(
                        "error.invalidPattern", bundle: .module, value: "invalid expression: %@",
                        comment: ""), error.localizedDescription))
        }
    }

    static func preview(of text: String, around range: Range<String.Index>, padding: Int = 40)
        -> String
    {
        let start = text.index(
            range.lowerBound, offsetBy: -padding,
            limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(
            range.upperBound, offsetBy: padding, limitedBy: text.endIndex) ?? text.endIndex
        var preview = String(text[start..<end])
        if start > text.startIndex { preview = "…" + preview }
        if end < text.endIndex { preview += "…" }
        return preview
    }
}

/// EDI-10 · Parcours des passages à relire en priorité.
public struct ReviewQueue: Sendable {

    public struct Item: Sendable, Hashable, Identifiable {
        public var id: Int64 { segmentId }
        public let segmentId: Int64
        public let start: Double
        public let end: Double
        public let text: String
        public let reason: Reason

        public enum Reason: String, Sendable {
            case lowConfidence
            case uncertainSpeaker
            case overlap
            case inaudible

            public var label: String {
                switch self {
                case .lowConfidence:
                    return NSLocalizedString(
                        "review.reason.lowConfidence", bundle: .module,
                        value: "Low-Confidence Words", comment: "")
                case .uncertainSpeaker:
                    return NSLocalizedString(
                        "review.reason.uncertainSpeaker", bundle: .module,
                        value: "Uncertain Speaker", comment: "")
                case .overlap:
                    return NSLocalizedString(
                        "review.reason.overlap", bundle: .module, value: "Overlapping Voices",
                        comment: "")
                case .inaudible:
                    return NSLocalizedString(
                        "review.reason.inaudible", bundle: .module, value: "Inaudible Passage",
                        comment: "")
                }
            }
        }
    }

    public let document: TranscriptDocument
    public var confidenceThreshold: Double
    public var speakerQualityThreshold: Double

    public init(
        document: TranscriptDocument, confidenceThreshold: Double = 0.6,
        speakerQualityThreshold: Double = 0.5
    ) {
        self.document = document
        self.confidenceThreshold = confidenceThreshold
        self.speakerQualityThreshold = speakerQualityThreshold
    }

    /// Les passages douteux qui restent à relire, dans l'ordre du document.
    ///
    /// Un passage relu (corrigé, ou marqué comme relu) n'y figure plus : la liste se vide à
    /// mesure qu'on avance, et dit ce qu'il reste à voir.
    public var items: [Item] {
        var result: [Item] = []
        for segment in document.segments where !segment.isReviewed {
            guard let id = segment.id, let reason = reason(for: segment) else { continue }
            result.append(
                Item(
                    segmentId: id, start: segment.start, end: segment.end, text: segment.text,
                    reason: reason))
        }
        return result
    }

    /// Passages signalés que l'utilisateur a déjà relus.
    public var reviewedCount: Int {
        document.segments.filter { $0.isReviewed && reason(for: $0) != nil }.count
    }

    /// Motif pour lequel un passage mérite une relecture, le plus urgent d'abord.
    public func reason(for segment: Segment) -> Item.Reason? {
        if segment.isInaudible { return .inaudible }
        if segment.hasOverlap { return .overlap }
        if segment.speakerQuality < speakerQualityThreshold { return .uncertainSpeaker }
        if segment.averageConfidence < confidenceThreshold { return .lowConfidence }
        return nil
    }
}
