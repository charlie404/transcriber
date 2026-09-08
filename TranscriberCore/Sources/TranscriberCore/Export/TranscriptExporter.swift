import Foundation

/// Formats d'export (section 4.9 du cahier des charges).
public enum ExportFormat: String, Codable, Sendable, CaseIterable, Identifiable {
    case txt
    case markdown
    case json
    case srt
    case vtt
    case csv
    case tsv
    case rttm
    case docx
    case pdf
    case fcpxml
    case premiereMarkers

    public var id: String { rawValue }

    public var fileExtension: String {
        switch self {
        case .markdown: return "md"
        case .premiereMarkers: return "txt"
        default: return rawValue
        }
    }

    /// Vrai pour les formats qui ne sont pas du texte lisible tel quel.
    public var isBinary: Bool {
        self == .docx || self == .pdf
    }

    public var displayName: String {
        switch self {
        case .txt:
            return NSLocalizedString(
                "export.format.txt", bundle: .module, value: "Plain Text (.txt)", comment: "")
        case .markdown:
            return NSLocalizedString(
                "export.format.markdown", bundle: .module, value: "Markdown (.md)", comment: "")
        case .json:
            return NSLocalizedString(
                "export.format.json", bundle: .module, value: "Full JSON (.json)", comment: "")
        case .srt:
            return NSLocalizedString(
                "export.format.srt", bundle: .module, value: "SRT Subtitles (.srt)", comment: "")
        case .vtt:
            return NSLocalizedString(
                "export.format.vtt", bundle: .module, value: "WebVTT Subtitles (.vtt)", comment: "")
        case .csv:
            return NSLocalizedString(
                "export.format.csv", bundle: .module, value: "CSV (.csv)", comment: "")
        case .tsv:
            return NSLocalizedString(
                "export.format.tsv", bundle: .module, value: "TSV (.tsv)", comment: "")
        case .rttm:
            return NSLocalizedString(
                "export.format.rttm", bundle: .module, value: "RTTM (.rttm)", comment: "")
        case .docx:
            return NSLocalizedString(
                "export.format.docx", bundle: .module, value: "Word (.docx)", comment: "")
        case .pdf:
            return NSLocalizedString(
                "export.format.pdf", bundle: .module, value: "PDF (.pdf)", comment: "")
        case .fcpxml:
            return NSLocalizedString(
                "export.format.fcpxml", bundle: .module, value: "Final Cut Pro (.fcpxml)",
                comment: "")
        case .premiereMarkers:
            return NSLocalizedString(
                "export.format.premiereMarkers", bundle: .module, value: "Premiere Markers (.txt)",
                comment: "")
        }
    }
}

/// Réglages d'export, communs à tous les formats (EXP-01, EXP-13).
public struct ExportOptions: Sendable, Hashable {
    public var includeSpeakers: Bool
    public var includeTimecodes: Bool
    /// Un paragraphe par tour de parole plutôt qu'un texte continu.
    public var groupBySpeaker: Bool

    // Sous-titres
    public var maxLineLength: Int
    public var maxLines: Int
    public var minSubtitleDuration: Double
    public var maxSubtitleDuration: Double

    public static let `default` = ExportOptions()

    public init(
        includeSpeakers: Bool = true,
        includeTimecodes: Bool = true,
        groupBySpeaker: Bool = true,
        maxLineLength: Int = 42,
        maxLines: Int = 2,
        minSubtitleDuration: Double = 1.0,
        maxSubtitleDuration: Double = 6.0
    ) {
        self.includeSpeakers = includeSpeakers
        self.includeTimecodes = includeTimecodes
        self.groupBySpeaker = groupBySpeaker
        self.maxLineLength = maxLineLength
        self.maxLines = maxLines
        self.minSubtitleDuration = minSubtitleDuration
        self.maxSubtitleDuration = maxSubtitleDuration
    }
}

public enum TranscriptExporter {

    public static func render(
        _ document: TranscriptDocument, format: ExportFormat, options: ExportOptions = .default
    ) throws -> Data {
        let text: String
        switch format {
        case .txt: text = renderText(document, options: options)
        case .markdown: text = renderMarkdown(document, options: options)
        case .json: return try renderJSON(document)
        case .srt: text = renderSRT(document, options: options)
        case .vtt: text = renderVTT(document, options: options)
        case .csv: text = renderSeparated(document, separator: ",", options: options)
        case .tsv: text = renderSeparated(document, separator: "\t", options: options)
        case .rttm: text = renderRTTM(document)
        case .docx: return try DocxExporter.render(document, options: options)
        case .pdf: return try PdfExporter.render(document, options: options)
        case .fcpxml: text = EditorialExporter.finalCutXML(document)
        case .premiereMarkers: text = EditorialExporter.premiereMarkers(document)
        }
        return Data(text.utf8)
    }

    public static func write(
        _ document: TranscriptDocument, format: ExportFormat, options: ExportOptions = .default,
        to url: URL
    ) throws {
        let data = try render(document, format: format, options: options)
        try data.write(to: url, options: .atomic)
    }

    /// EXP-12 · Exporte une sélection entière dans un dossier, un fichier par transcription.
    @discardableResult
    public static func exportBatch(
        _ documents: [TranscriptDocument],
        format: ExportFormat,
        options: ExportOptions = .default,
        to directory: URL,
        template: TemplateExporter.Template? = nil
    ) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var written: [URL] = []
        var usedKeys: Set<String> = []

        for document in documents {
            let suggested =
                template.map { "\(sanitize(document.recording.title)).\($0.fileExtension)" }
                ?? suggestedFileName(for: document, format: format)
            // Deux enregistrements peuvent porter le même titre : on ne les écrase pas.
            // La base et l'extension sont figées avant la boucle, sinon trois homonymes
            // donneraient « Bilan (2) (3).txt » au lieu de « Bilan (3).txt ».
            let base = (suggested as NSString).deletingPathExtension
            let ext = (suggested as NSString).pathExtension
            var name = suggested
            var suffix = 2
            while usedKeys.contains(volumeKey(name)) {
                name = ext.isEmpty ? "\(base) (\(suffix))" : "\(base) (\(suffix)).\(ext)"
                suffix += 1
            }
            usedKeys.insert(volumeKey(name))

            let url = directory.appendingPathComponent(name)
            if let template {
                try Data(TemplateExporter.render(template, document: document).utf8)
                    .write(to: url, options: .atomic)
            } else {
                try write(document, format: format, options: options, to: url)
            }
            written.append(url)
        }
        return written
    }

    /// Un titre vide ou commençant par un point produirait un fichier caché, introuvable
    /// dans le Finder. Le repli reste en anglais et figé : `suggestedFileName` sert aussi
    /// la CLI, surface destinée aux programmes.
    public static func sanitize(_ name: String) -> String {
        let cleaned =
            name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .drop(while: { $0 == "." })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "transcript" : cleaned
    }

    /// Clé de comparaison des noms de fichier, alignée sur le volume de destination :
    /// APFS et HFS+ ignorent la casse et la normalisation Unicode, deux noms qui n'en
    /// diffèrent que là désignent le même fichier.
    static func volumeKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    public static func suggestedFileName(for document: TranscriptDocument, format: ExportFormat)
        -> String
    {
        "\(sanitize(document.recording.title)).\(format.fileExtension)"
    }

    // MARK: - Texte

    static func renderText(_ document: TranscriptDocument, options: ExportOptions) -> String {
        var lines: [String] = []
        var lastSpeakerId: Int64??

        for segment in document.segments {
            var prefix = ""
            if options.includeTimecodes {
                prefix += "[\(timecode(segment.start, includeMilliseconds: false))] "
            }
            if options.includeSpeakers, let speaker = document.speaker(id: segment.speakerId) {
                if !options.groupBySpeaker || lastSpeakerId == nil
                    || lastSpeakerId! != segment.speakerId
                {
                    prefix += String(
                        format: NSLocalizedString(
                            "export.speakerPrefix", bundle: .module, value: "%@: ", comment: ""),
                        speaker.resolvedName)
                } else if !prefix.isEmpty {
                    prefix += ""
                }
            }
            lines.append(prefix + segment.text)
            lastSpeakerId = .some(segment.speakerId)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Markdown

    static func renderMarkdown(_ document: TranscriptDocument, options: ExportOptions) -> String {
        var out = "# \(document.recording.title)\n\n"
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .short
        out +=
            "- "
            + String(
                format: NSLocalizedString(
                    "export.meta.importedOn", bundle: .module, value: "Imported on %@", comment: ""),
                formatter.string(from: document.recording.importedAt)) + "\n"
        out +=
            "- "
            + String(
                format: NSLocalizedString(
                    "export.meta.duration", bundle: .module, value: "Duration: %@", comment: ""),
                timecode(document.duration, includeMilliseconds: false)) + "\n"
        if let language = document.recording.language {
            out +=
                "- "
                + String(
                    format: NSLocalizedString(
                        "export.meta.language", bundle: .module, value: "Language: %@", comment: ""),
                    LanguageDetector.displayName(for: language)) + "\n"
        }
        if let model = document.recording.asrModel {
            out +=
                "- "
                + String(
                    format: NSLocalizedString(
                        "export.meta.model", bundle: .module, value: "Model: %@", comment: ""),
                    model) + "\n"
        }
        if !document.speakers.isEmpty {
            out +=
                "- "
                + String(
                    format: NSLocalizedString(
                        "export.meta.speakers", bundle: .module, value: "Speakers: %@", comment: ""),
                    document.speakers.map(\.resolvedName).joined(separator: ", ")) + "\n"
        }
        // Le résumé vient en tête : c'est ce qu'on lit d'abord dans un compte rendu, et il
        // manquait aux exports alors que les notes y étaient déjà.
        if let summary = document.summary, !summary.isEmpty {
            out += "\n## "
                + NSLocalizedString(
                    "export.meta.summary", bundle: .module, value: "Summary", comment: "")
                + "\n\n" + summary + "\n"
        }
        // Les notes précèdent la transcription : elles portent le contexte qui manque au
        // texte lui-même, et c'est ce qu'on relit en premier.
        if let notes = document.recording.notes, !notes.isEmpty {
            out += "\n## "
                + NSLocalizedString("export.meta.notes", bundle: .module, value: "Notes", comment: "")
                + "\n\n" + notes + "\n"
        }
        out += "\n---\n\n"

        var lastSpeakerId: Int64??
        for segment in document.segments {
            let changed = lastSpeakerId == nil || lastSpeakerId! != segment.speakerId
            if options.includeSpeakers, changed,
                let speaker = document.speaker(id: segment.speakerId)
            {
                out += "\n**\(speaker.resolvedName)**"
                if options.includeTimecodes {
                    out += " · `\(timecode(segment.start, includeMilliseconds: false))`"
                }
                out += "\n\n"
            } else if options.includeTimecodes, !options.includeSpeakers {
                out += "`\(timecode(segment.start, includeMilliseconds: false))` "
            }
            out += segment.text + "\n"
            lastSpeakerId = .some(segment.speakerId)
        }
        return out
    }

    // MARK: - JSON

    struct JSONExport: Encodable {
        struct Speaker: Encodable {
            let id: Int64
            let name: String
            let personId: Int64?
            let speakingTime: Double
        }
        struct Word: Encodable {
            let text: String
            let start: Double
            let end: Double
            let confidence: Double
        }
        struct Segment: Encodable {
            let id: Int64
            let speakerId: Int64?
            let speaker: String?
            let start: Double
            let end: Double
            let text: String
            let confidence: Double
            let speakerQuality: Double
            let words: [Word]
        }
        let title: String
        let summary: String?
        let notes: String?
        let sourcePath: String
        let duration: Double
        let language: String?
        let asrModel: String?
        let diarizationModel: String?
        let importedAt: Date
        let speakers: [Speaker]
        let segments: [Segment]
    }

    static func renderJSON(_ document: TranscriptDocument) throws -> Data {
        let export = JSONExport(
            title: document.recording.title,
            summary: document.summary,
            notes: document.recording.notes,
            sourcePath: document.recording.sourcePath,
            duration: document.duration,
            language: document.recording.language,
            asrModel: document.recording.asrModel,
            diarizationModel: document.recording.diarizationModel,
            importedAt: document.recording.importedAt,
            speakers: document.speakers.map {
                JSONExport.Speaker(
                    id: $0.id ?? 0, name: $0.resolvedName, personId: $0.personId,
                    speakingTime: $0.speakingTime)
            },
            segments: document.segments.map { segment in
                JSONExport.Segment(
                    id: segment.id ?? 0,
                    speakerId: segment.speakerId,
                    speaker: document.speaker(id: segment.speakerId)?.resolvedName,
                    start: segment.start,
                    end: segment.end,
                    text: segment.text,
                    confidence: segment.averageConfidence,
                    speakerQuality: segment.speakerQuality,
                    words: (document.words[segment.id ?? -1] ?? []).map {
                        JSONExport.Word(
                            text: $0.text, start: $0.start, end: $0.end, confidence: $0.confidence)
                    })
            })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(export)
    }

    // MARK: - Sous-titres

    /// Bloc de sous-titre calé sur les mots (EXP-13).
    public struct Cue: Sendable, Hashable {
        public let start: Double
        public let end: Double
        public let lines: [String]
        public let speaker: String?
    }

    public static func cues(_ document: TranscriptDocument, options: ExportOptions) -> [Cue] {
        var cues: [Cue] = []
        let budget = max(10, options.maxLineLength * options.maxLines)

        for segment in document.segments {
            let speaker = document.speaker(id: segment.speakerId)?.resolvedName
            let words = document.words[segment.id ?? -1] ?? []

            if words.isEmpty {
                // Pas de mots horodatés : on découpe le texte proportionnellement.
                let chunks = splitText(segment.text, limit: budget)
                let step = segment.duration / Double(max(1, chunks.count))
                for (index, chunk) in chunks.enumerated() {
                    cues.append(
                        Cue(
                            start: segment.start + step * Double(index),
                            end: segment.start + step * Double(index + 1),
                            lines: wrap(chunk, width: options.maxLineLength, maxLines: options.maxLines),
                            speaker: speaker))
                }
                continue
            }

            // 1. Couper d'abord là où c'est naturel : fin de phrase et vraie respiration.
            var blocks: [[Word]] = []
            var current: [Word] = []
            for word in words {
                if let previous = current.last {
                    let endsSentence = previous.text.hasSuffix(".") || previous.text.hasSuffix("?")
                        || previous.text.hasSuffix("!") || previous.text.hasSuffix("…")
                    let breathes = word.start - previous.end > 0.6
                    if endsSentence || breathes {
                        blocks.append(current)
                        current = []
                    }
                }
                current.append(word)
            }
            if !current.isEmpty { blocks.append(current) }

            // 2. Subdiviser en parts équilibrées plutôt que de remplir au maximum : un bloc
            //    trop long ne doit pas laisser un mot orphelin dans le dernier sous-titre.
            for block in blocks {
                for part in balancedSplit(block, budget: budget, maxDuration: options.maxSubtitleDuration) {
                    guard let first = part.first, let last = part.last else { continue }
                    let text = TranscriptMerger.joinWords(
                        part.map {
                            TranscribedWord(
                                text: $0.text, start: $0.start, end: $0.end,
                                confidence: $0.confidence)
                        })
                    guard !text.isEmpty else { continue }
                    var end = last.end
                    if end - first.start < options.minSubtitleDuration {
                        end = first.start + options.minSubtitleDuration
                    }
                    cues.append(
                        Cue(
                            start: first.start, end: end,
                            lines: wrap(text, width: options.maxLineLength, maxLines: options.maxLines),
                            speaker: speaker))
                }
            }
        }

        cues.sort { $0.start < $1.start }
        // Deux sous-titres ne doivent jamais se chevaucher.
        for index in cues.indices.dropLast() where cues[index].end > cues[index + 1].start {
            cues[index] = Cue(
                start: cues[index].start, end: max(cues[index].start, cues[index + 1].start - 0.001),
                lines: cues[index].lines, speaker: cues[index].speaker)
        }
        return cues
    }

    /// Répartit des mots en autant de sous-titres que nécessaire, de longueurs comparables.
    static func balancedSplit(_ words: [Word], budget: Int, maxDuration: Double) -> [[Word]] {
        guard !words.isEmpty else { return [] }
        let totalLength = words.reduce(0) { $0 + $1.text.count + 1 } - 1
        let totalDuration = (words.last?.end ?? 0) - (words.first?.start ?? 0)
        let partsByLength = Int(ceil(Double(totalLength) / Double(budget)))
        let partsByDuration = maxDuration > 0 ? Int(ceil(totalDuration / maxDuration)) : 1
        let parts = max(1, max(partsByLength, partsByDuration))
        guard parts > 1 else { return [words] }

        let target = Double(totalLength) / Double(parts)
        var result: [[Word]] = []
        var current: [Word] = []
        var length = 0

        for word in words {
            let projected = length + word.text.count + (current.isEmpty ? 0 : 1)
            // On ferme le sous-titre courant dès que l'ajout du mot l'éloignerait davantage
            // de la longueur visée que la coupure immédiate.
            if !current.isEmpty, result.count < parts - 1,
                Double(projected) - target > target - Double(length)
            {
                result.append(current)
                current = [word]
                length = word.text.count
            } else {
                current.append(word)
                length = projected
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    static func renderSRT(_ document: TranscriptDocument, options: ExportOptions) -> String {
        var out = ""
        for (index, cue) in cues(document, options: options).enumerated() {
            out += "\(index + 1)\n"
            out += "\(srtTimecode(cue.start)) --> \(srtTimecode(cue.end))\n"
            if options.includeSpeakers, let speaker = cue.speaker {
                out +=
                    "- "
                    + String(
                        format: NSLocalizedString(
                            "export.speakerPrefix", bundle: .module, value: "%@: ", comment: ""),
                        speaker) + cue.lines.joined(separator: "\n") + "\n\n"
            } else {
                out += cue.lines.joined(separator: "\n") + "\n\n"
            }
        }
        return out
    }

    static func renderVTT(_ document: TranscriptDocument, options: ExportOptions) -> String {
        var out = "WEBVTT\n\n"
        for (index, cue) in cues(document, options: options).enumerated() {
            out += "\(index + 1)\n"
            out += "\(vttTimecode(cue.start)) --> \(vttTimecode(cue.end))\n"
            if options.includeSpeakers, let speaker = cue.speaker {
                out += "<v \(escapeVTT(speaker))>"
                    + cue.lines.map(escapeVTT).joined(separator: "\n") + "\n\n"
            } else {
                out += cue.lines.map(escapeVTT).joined(separator: "\n") + "\n\n"
            }
        }
        return out
    }

    // MARK: - Tableurs et RTTM

    static func renderSeparated(
        _ document: TranscriptDocument, separator: String, options: ExportOptions
    ) -> String {
        func escape(_ value: String) -> String {
            guard separator == "," else {
                // En TSV le séparateur d'enregistrement est la fin de ligne : une cellule
                // qui en contient décalerait toutes les colonnes suivantes. « \r\n » passe
                // en premier, sinon les deux passes suivantes produiraient deux espaces.
                return
                    value
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\t", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
            }
            // Le CSV, lui, garde la fin de ligne à l'intérieur des guillemets (RFC 4180).
            // Le test porte sur `isNewline` : « \r\n » est un seul Character en Swift, que
            // ni `contains("\n")` ni `contains("\r")` ne repèrent.
            let needsQuotes =
                value.contains(",") || value.contains("\"") || value.contains(where: \.isNewline)
            let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
            return needsQuotes ? "\"\(escaped)\"" : escaped
        }
        var rows = [
            ["start", "end", "duration", "speaker", "text", "confidence"]
                .map(escape).joined(separator: separator)
        ]
        for segment in document.segments {
            rows.append(
                [
                    String(format: "%.3f", segment.start),
                    String(format: "%.3f", segment.end),
                    String(format: "%.3f", segment.duration),
                    document.speaker(id: segment.speakerId)?.resolvedName ?? "",
                    segment.text,
                    String(format: "%.3f", segment.averageConfidence),
                ].map(escape).joined(separator: separator))
        }
        return rows.joined(separator: "\n")
    }

    /// Format d'échange standard NIST pour la diarisation (EXP-09).
    static func renderRTTM(_ document: TranscriptDocument) -> String {
        let name =
            document.recording.sourceURL.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: " ", with: "_")
        return document.segments.map { segment in
            let speaker =
                document.speaker(id: segment.speakerId)?.resolvedName
                .replacingOccurrences(of: " ", with: "_") ?? "unknown"
            return String(
                format: "SPEAKER %@ 1 %.3f %.3f <NA> <NA> %@ <NA> <NA>", name, segment.start,
                segment.duration, speaker)
        }.joined(separator: "\n")
    }

    // MARK: - Utilitaires

    public static func timecode(_ seconds: Double, includeMilliseconds: Bool = true) -> String {
        let value = max(0, seconds)
        let hours = Int(value) / 3600
        let minutes = (Int(value) % 3600) / 60
        let secs = Int(value) % 60
        if includeMilliseconds {
            let ms = Int((value - floor(value)) * 1000)
            return String(format: "%02d:%02d:%02d.%03d", hours, minutes, secs, ms)
        }
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secs) }
        return String(format: "%02d:%02d", minutes, secs)
    }

    static func srtTimecode(_ seconds: Double) -> String {
        let value = max(0, seconds)
        let hours = Int(value) / 3600
        let minutes = (Int(value) % 3600) / 60
        let secs = Int(value) % 60
        let ms = Int(((value - floor(value)) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, secs, min(ms, 999))
    }

    static func vttTimecode(_ seconds: Double) -> String {
        srtTimecode(seconds).replacingOccurrences(of: ",", with: ".")
    }

    /// Le texte d'une réplique WebVTT est balisé : « < » y ouvre un span et la fin de la
    /// ligne serait avalée à l'affichage. Échapper « > » écarte du même coup la séquence
    /// « --> », qui ferait sauter le lecteur au sous-titre suivant. Le SRT, lui, n'a pas
    /// de balisage : y échapper afficherait « &lt; » littéralement.
    static func escapeVTT(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Découpe un texte en lignes sans couper les mots. Un texte édité à la main peut
    /// porter un saut de ligne : le traiter comme une séparation de mots évite qu'il coupe
    /// le bloc de sous-titre en deux. Ne pas découper sur `isWhitespace`, qui avalerait
    /// l'espace fine insécable posée avant « ;:?!» » par `TranscriptMerger.joinWords`.
    static func wrap(_ text: String, width: Int, maxLines: Int) -> [String] {
        let words = text.split(whereSeparator: { $0 == " " || $0.isNewline })
        var lines: [String] = []
        var current = ""
        for word in words {
            if current.isEmpty {
                current = String(word)
            } else if current.count + word.count + 1 <= width {
                current += " " + word
            } else {
                lines.append(current)
                current = String(word)
            }
        }
        if !current.isEmpty { lines.append(current) }
        guard lines.count > maxLines else { return lines }
        // Trop de lignes : on rassemble le surplus dans la dernière.
        var trimmed = Array(lines.prefix(maxLines - 1))
        trimmed.append(lines.dropFirst(maxLines - 1).joined(separator: " "))
        return trimmed
    }

    static func splitText(_ text: String, limit: Int) -> [String] {
        guard text.count > limit else { return [text] }
        var chunks: [String] = []
        var current = ""
        for word in text.split(whereSeparator: { $0 == " " || $0.isNewline }) {
            if current.count + word.count + 1 > limit, !current.isEmpty {
                chunks.append(current)
                current = String(word)
            } else {
                current = current.isEmpty ? String(word) : current + " " + word
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }
}
