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
    /// Marqueurs pour Premiere Pro. La valeur brute reste celle d'origine : elle est écrite
    /// dans les réglages et passée à `transcriber --format` par des scripts.
    case premiereMarkers

    public var id: String { rawValue }

    public var fileExtension: String {
        switch self {
        case .markdown: return "md"
        // Premiere Pro n'importe aucune liste de marqueurs : il importe un XML Final Cut Pro 7,
        // dont il garde les marqueurs de séquence.
        case .premiereMarkers: return "xml"
        default: return rawValue
        }
    }

    /// Vrai pour les formats qui ne sont pas du texte lisible tel quel.
    public var isBinary: Bool {
        self == .docx || self == .pdf
    }

    /// Réglages qui changent réellement le fichier produit dans ce format.
    ///
    /// Les formats de données (tableurs, JSON, RTTM, montage) ont des colonnes fixes : une
    /// bascule restée active sur eux laissait croire que l'export ignorait les choix de
    /// l'utilisateur, qui retrouvait le même fichier quoi qu'il coche. L'interface grise ce
    /// qui n'est pas dans cet ensemble.
    public var adjustableOptions: Set<ExportOption> {
        switch self {
        case .txt, .markdown, .docx, .pdf: return [.speakers, .timecodes, .paragraphPerTurn]
        case .srt, .vtt: return [.speakers, .subtitleLayout]
        case .json, .csv, .tsv, .rttm, .fcpxml, .premiereMarkers: return []
        }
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
                "export.format.premiereMarkers", bundle: .module,
                value: "Premiere Pro Markers (.xml)", comment: "")
        }
    }
}

/// Réglage de la feuille d'export, pour savoir lesquels un format honore.
public enum ExportOption: String, Sendable, Hashable, CaseIterable {
    /// Nom du locuteur devant son texte.
    case speakers
    /// Horodatage de chaque paragraphe.
    case timecodes
    /// Un paragraphe par tour de parole plutôt qu'un par segment.
    case paragraphPerTurn
    /// Longueur de ligne, nombre de lignes et durées des sous-titres.
    case subtitleLayout
}

/// Réglages d'export, communs à tous les formats (EXP-01, EXP-13).
public struct ExportOptions: Sendable, Hashable {
    public var includeSpeakers: Bool
    public var includeTimecodes: Bool
    /// Un paragraphe par tour de parole : les segments consécutifs d'un même locuteur sont
    /// réunis sous un seul nom et un seul horodatage. Désactivé, chaque segment forme son
    /// propre paragraphe, avec son locuteur et son horodatage.
    public var groupBySpeaker: Bool

    // Sous-titres
    public var maxLineLength: Int
    public var maxLines: Int
    public var minSubtitleDuration: Double
    public var maxSubtitleDuration: Double

    /// Langue des dates et des noms de langue écrits dans le document.
    ///
    /// Les libellés viennent du paquet de ressources, qui reste en anglais pour la ligne de
    /// commande, alors que la date suivait la langue du système : un en-tête « Imported on
    /// 1 octobre 2026 » mêlait deux langues. La ligne de commande passe donc une locale
    /// anglaise, l'application garde celle de l'utilisateur.
    public var locale: Locale

    public static let `default` = ExportOptions()

    public init(
        includeSpeakers: Bool = true,
        includeTimecodes: Bool = true,
        groupBySpeaker: Bool = true,
        maxLineLength: Int = 42,
        maxLines: Int = 2,
        minSubtitleDuration: Double = 1.0,
        maxSubtitleDuration: Double = 6.0,
        locale: Locale = .current
    ) {
        self.includeSpeakers = includeSpeakers
        self.includeTimecodes = includeTimecodes
        self.groupBySpeaker = groupBySpeaker
        self.maxLineLength = maxLineLength
        self.maxLines = maxLines
        self.minSubtitleDuration = minSubtitleDuration
        self.maxSubtitleDuration = maxSubtitleDuration
        self.locale = locale
    }
}

/// Sort réservé à un fichier déjà présent dans le dossier d'un export par lot.
public enum ExistingFilePolicy: Sendable, Hashable {
    /// Le fichier présent est gardé et le nouveau reçoit un numéro : c'est le défaut, un
    /// homonyme étranger au lot (une note écrite à la main, une livraison précédente) ne
    /// disparaît jamais sans qu'on l'ait demandé.
    case keep
    /// Le fichier présent est remplacé, ce qu'on attend en réexportant le même lot.
    case replace
}

/// Attribue à chaque fichier d'un lot un nom libre au sens du volume de destination.
///
/// Deux enregistrements peuvent porter le même titre, et un dossier contenir déjà le nom
/// visé. La base et l'extension sont données séparément : déduire l'extension du nom
/// prendrait « 3 » pour celle d'un titre « Réunion v2.3 » exporté sans extension.
public struct BatchFileNamer: Sendable {
    private var usedKeys: Set<String>

    /// - Parameter names: noms déjà pris, typiquement le contenu du dossier de destination.
    public init(reserving names: [String] = []) {
        usedKeys = Set(names.map(TranscriptExporter.volumeKey))
    }

    public mutating func uniqueName(base: String, fileExtension: String) -> String {
        func compose(_ stem: String) -> String {
            fileExtension.isEmpty ? stem : "\(stem).\(fileExtension)"
        }
        var name = compose(base)
        var suffix = 2
        while usedKeys.contains(TranscriptExporter.volumeKey(name)) {
            name = compose("\(base) (\(suffix))")
            suffix += 1
        }
        usedKeys.insert(TranscriptExporter.volumeKey(name))
        return name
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
        case .premiereMarkers: text = EditorialExporter.premiereXML(document)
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
    ///
    /// - Parameter existingFiles: sort d'un fichier déjà présent sous le nom visé. Par
    ///   défaut il est gardé : l'écriture atomique le remplaçait sans un mot, alors que le
    ///   message final ne disait que le nombre de fichiers écrits.
    @discardableResult
    public static func exportBatch(
        _ documents: [TranscriptDocument],
        format: ExportFormat,
        options: ExportOptions = .default,
        to directory: URL,
        template: TemplateExporter.Template? = nil,
        existingFiles: ExistingFilePolicy = .keep
    ) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var namer = BatchFileNamer(
            reserving: existingFiles == .keep ? existingNames(in: directory) : [])
        var written: [URL] = []

        for document in documents {
            let (base, fileExtension) = suggestedNameParts(
                for: document, format: format, template: template)
            let url = directory.appendingPathComponent(
                namer.uniqueName(base: base, fileExtension: fileExtension))
            if let template {
                try Data(
                    TemplateExporter.render(template, document: document, locale: options.locale)
                        .utf8
                ).write(to: url, options: .atomic)
            } else {
                try write(document, format: format, options: options, to: url)
            }
            written.append(url)
        }
        return written
    }

    /// Fichiers du dossier qu'un export par lot remplacerait avec `.replace`, pour que
    /// l'appelant puisse demander avant d'écrire.
    public static func existingFiles(
        for documents: [TranscriptDocument], format: ExportFormat,
        template: TemplateExporter.Template? = nil, in directory: URL
    ) -> [URL] {
        let present = Set(existingNames(in: directory).map(volumeKey))
        guard !present.isEmpty else { return [] }
        var namer = BatchFileNamer()
        return documents.compactMap { document in
            let (base, fileExtension) = suggestedNameParts(
                for: document, format: format, template: template)
            let name = namer.uniqueName(base: base, fileExtension: fileExtension)
            return present.contains(volumeKey(name)) ? directory.appendingPathComponent(name) : nil
        }
    }

    static func existingNames(in directory: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    /// Base et extension du fichier d'un document. Un gabarit sans extension déclarée ne
    /// doit pas produire « Bilan. », un nom que le Finder présente sans extension.
    static func suggestedNameParts(
        for document: TranscriptDocument, format: ExportFormat,
        template: TemplateExporter.Template?
    ) -> (base: String, fileExtension: String) {
        (sanitize(document.recording.title), template?.fileExtension ?? format.fileExtension)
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

    // MARK: - Paragraphes

    /// Découpe le document en paragraphes : les segments consécutifs d'un même locuteur
    /// quand le regroupement est demandé, chaque segment seul sinon.
    static func paragraphs(of document: TranscriptDocument, grouped: Bool) -> [[Segment]] {
        var result: [[Segment]] = []
        for segment in document.segments {
            if grouped, let previous = result.last?.last, previous.speakerId == segment.speakerId {
                result[result.count - 1].append(segment)
            } else {
                result.append([segment])
            }
        }
        return result
    }

    /// Texte d'un paragraphe : ses segments mis bout à bout.
    static func text(of paragraph: [Segment]) -> String {
        paragraph.map { $0.text.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func speakerLabel(_ name: String) -> String {
        String(
            format: NSLocalizedString(
                "export.speakerPrefix", bundle: .module, value: "%@: ", comment: ""),
            name)
    }

    /// Nom de la langue dans la locale de l'export, majuscule initiale seulement :
    /// « Portugais du Brésil » et non « Portugais Du Brésil ».
    static func languageName(for code: String, locale: Locale) -> String {
        guard let name = locale.localizedString(forLanguageCode: code), let first = name.first
        else { return code.uppercased() }
        return String(first).uppercased(with: locale) + name.dropFirst()
    }

    static func dateFormatter(locale: Locale) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .long
        formatter.timeStyle = .short
        return formatter
    }

    // MARK: - Texte

    static func renderText(_ document: TranscriptDocument, options: ExportOptions) -> String {
        paragraphs(of: document, grouped: options.groupBySpeaker).compactMap { paragraph in
            guard let first = paragraph.first else { return nil }
            var prefix = ""
            if options.includeTimecodes {
                prefix += "[\(timecode(first.start, includeMilliseconds: false))] "
            }
            if options.includeSpeakers, let speaker = document.speaker(id: first.speakerId) {
                prefix += speakerLabel(speaker.resolvedName)
            }
            return prefix + text(of: paragraph)
        }.joined(separator: "\n")
    }

    // MARK: - Markdown

    static func renderMarkdown(_ document: TranscriptDocument, options: ExportOptions) -> String {
        var out = "# \(document.recording.title)\n\n"
        let formatter = dateFormatter(locale: options.locale)
        // La date de la prise de son quand on la connaît : un entretien enregistré lundi et
        // importé vendredi est un entretien de lundi. Faute de mieux, la date d'import, sous
        // son propre libellé pour ne pas la faire passer pour l'autre.
        if let recordedAt = document.recording.recordedAt {
            out +=
                "- "
                + String(
                    format: NSLocalizedString(
                        "export.meta.recordedOn", bundle: .module, value: "Recorded on %@",
                        comment: ""),
                    formatter.string(from: recordedAt)) + "\n"
        } else {
            out +=
                "- "
                + String(
                    format: NSLocalizedString(
                        "export.meta.importedOn", bundle: .module, value: "Imported on %@",
                        comment: ""),
                    formatter.string(from: document.recording.importedAt)) + "\n"
        }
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
                    languageName(for: language, locale: options.locale)) + "\n"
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
        out += "\n---\n"

        // Une ligne vide entre deux paragraphes : deux lignes qui se suivent forment un seul
        // paragraphe une fois le Markdown rendu, et des passages sans locuteur se fondaient
        // ainsi en un bloc.
        for paragraph in paragraphs(of: document, grouped: options.groupBySpeaker) {
            guard let first = paragraph.first else { continue }
            out += "\n"
            let stamp =
                options.includeTimecodes
                ? "`\(timecode(first.start, includeMilliseconds: false))`" : nil
            if options.includeSpeakers, let speaker = document.speaker(id: first.speakerId) {
                out += "**\(speaker.resolvedName)**"
                if let stamp { out += " · \(stamp)" }
                out += "\n\n"
            } else if let stamp {
                out += stamp + " "
            }
            out += text(of: paragraph) + "\n"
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
            /// Absent quand l'appelant a demandé le document sans les mots.
            let words: [Word]?
        }
        /// Identifiant de l'enregistrement : c'est lui qu'un script passe ensuite à
        /// `transcriber export`, `summarize` ou `notes`.
        let id: Int64?
        let title: String
        let summary: String?
        let notes: String?
        let sourcePath: String
        let duration: Double
        let language: String?
        let asrModel: String?
        let diarizationModel: String?
        let importedAt: Date
        /// Moment de la prise de son, quand on le connaît.
        let recordedAt: Date?
        let speakers: [Speaker]
        let segments: [Segment]
    }

    /// - Parameters:
    ///   - includeWords: les mots horodatés pèsent les neuf dixièmes du fichier ; un agent
    ///     qui lit la transcription n'en a pas besoin.
    ///   - range: tranche de segments à rendre, pour lire un long document par morceaux.
    static func renderJSON(
        _ document: TranscriptDocument, includeWords: Bool = true, segments range: Range<Int>? = nil
    ) throws -> Data {
        let selected =
            range.map { Array(document.segments[$0.clamped(to: document.segments.indices)]) }
            ?? document.segments
        let export = JSONExport(
            id: document.recording.id,
            title: document.recording.title,
            summary: document.summary,
            notes: document.recording.notes,
            sourcePath: document.recording.sourcePath,
            duration: document.duration,
            language: document.recording.language,
            asrModel: document.recording.asrModel,
            diarizationModel: document.recording.diarizationModel,
            importedAt: document.recording.importedAt,
            recordedAt: document.recording.recordedAt,
            speakers: document.speakers.map {
                JSONExport.Speaker(
                    id: $0.id ?? 0, name: $0.resolvedName, personId: $0.personId,
                    speakingTime: $0.speakingTime)
            },
            segments: selected.map { segment in
                JSONExport.Segment(
                    id: segment.id ?? 0,
                    speakerId: segment.speakerId,
                    speaker: document.speaker(id: segment.speakerId)?.resolvedName,
                    start: segment.start,
                    end: segment.end,
                    text: segment.text,
                    confidence: segment.averageConfidence,
                    speakerQuality: segment.speakerQuality,
                    words: includeWords
                        ? (document.words[segment.id ?? -1] ?? []).map {
                            JSONExport.Word(
                                text: $0.text, start: $0.start, end: $0.end,
                                confidence: $0.confidence)
                        } : nil)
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

    /// Place offerte au texte d'un sous-titre, une fois retiré ce que le format écrit devant
    /// la première ligne : le nom du locuteur en SRT.
    struct SubtitleLayout {
        let width: Int
        /// Lignes disponibles pour le texte.
        let textLines: Int
        let firstLineWidth: Int
        /// Le préfixe occupe seul la première ligne : un nom trop long ne laisserait à côté
        /// de lui que quelques caractères, et le texte s'y émietterait.
        let prefixOnOwnLine: Bool

        init(width: Int, maxLines: Int, reserve: Int) {
            let width = max(1, width)
            let maxLines = max(1, maxLines)
            self.width = width
            if reserve <= 0 {
                firstLineWidth = width
                textLines = maxLines
                prefixOnOwnLine = false
            } else if width - reserve >= min(12, width / 2) || maxLines == 1 {
                firstLineWidth = max(1, width - reserve)
                textLines = maxLines
                prefixOnOwnLine = false
            } else {
                firstLineWidth = width
                textLines = maxLines - 1
                prefixOnOwnLine = true
            }
        }

        /// Nombre de caractères qu'un sous-titre peut porter.
        var budget: Int { max(10, firstLineWidth + width * (textLines - 1)) }

        func wrap(_ text: String) -> [String] {
            TranscriptExporter.wrap(
                text, width: width, maxLines: textLines, firstLineWidth: firstLineWidth)
        }

        /// Vrai quand le texte demande plus de lignes que le sous-titre n'en offre.
        func overflows(_ text: String) -> Bool {
            TranscriptExporter.lines(text, width: width, firstLineWidth: firstLineWidth).count
                > textLines
        }
    }

    public static func cues(_ document: TranscriptDocument, options: ExportOptions) -> [Cue] {
        cues(document, options: options, firstLineReserve: { _ in 0 })
    }

    /// - Parameter firstLineReserve: caractères pris sur la première ligne par ce que le
    ///   format écrit devant le texte. Sans cette réserve, « - Locuteur 1: » s'ajoutait à une
    ///   ligne déjà pleine, et la moitié des lignes d'un SRT dépassait la longueur réglée.
    static func cues(
        _ document: TranscriptDocument, options: ExportOptions,
        firstLineReserve: (String?) -> Int
    ) -> [Cue] {
        var cues: [Cue] = []

        for segment in document.segments {
            let speaker = document.speaker(id: segment.speakerId)?.resolvedName
            let layout = SubtitleLayout(
                width: options.maxLineLength, maxLines: options.maxLines,
                reserve: firstLineReserve(speaker))
            let words = document.words[segment.id ?? -1] ?? []

            if words.isEmpty {
                // Pas de mots horodatés : on découpe le texte proportionnellement.
                let chunks = splitText(segment.text, limit: layout.budget)
                    .flatMap { fittedText($0, layout: layout) }
                let step = segment.duration / Double(max(1, chunks.count))
                for (index, chunk) in chunks.enumerated() {
                    cues.append(
                        Cue(
                            start: segment.start + step * Double(index),
                            end: segment.start + step * Double(index + 1),
                            lines: layout.wrap(chunk),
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
            //    Une part dont les mots ne tiennent pas dans les lignes offertes, la coupure
            //    se faisant entre les mots, est recoupée.
            for block in blocks {
                let parts = balancedSplit(
                    block, budget: layout.budget, maxDuration: options.maxSubtitleDuration)
                for part in parts.flatMap({ fittedWords($0, layout: layout) }) {
                    guard let first = part.first, let last = part.last else { continue }
                    let text = joinedText(of: part)
                    guard !text.isEmpty else { continue }
                    var end = last.end
                    if end - first.start < options.minSubtitleDuration {
                        end = first.start + options.minSubtitleDuration
                    }
                    cues.append(
                        Cue(start: first.start, end: end, lines: layout.wrap(text), speaker: speaker))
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

    static func joinedText(of words: [Word]) -> String {
        TranscriptMerger.joinWords(
            words.map {
                TranscribedWord(
                    text: $0.text, start: $0.start, end: $0.end, confidence: $0.confidence)
            })
    }

    /// Recoupe en deux moitiés de longueurs comparables une part qui déborde.
    static func fittedWords(_ part: [Word], layout: SubtitleLayout) -> [[Word]] {
        guard part.count > 1, layout.overflows(joinedText(of: part)) else { return [part] }
        let middle = balancedMiddle(part.map { $0.text.count })
        return fittedWords(Array(part[..<middle]), layout: layout)
            + fittedWords(Array(part[middle...]), layout: layout)
    }

    static func fittedText(_ text: String, layout: SubtitleLayout) -> [String] {
        let words = text.split(whereSeparator: { $0 == " " || $0.isNewline }).map(String.init)
        guard words.count > 1, layout.overflows(text) else { return [text] }
        let middle = balancedMiddle(words.map(\.count))
        return fittedText(words[..<middle].joined(separator: " "), layout: layout)
            + fittedText(words[middle...].joined(separator: " "), layout: layout)
    }

    /// Indice de coupure qui partage des longueurs en deux moitiés proches, sans jamais
    /// laisser une moitié vide.
    static func balancedMiddle(_ lengths: [Int]) -> Int {
        let total = lengths.reduce(0, +)
        var running = 0
        for (index, length) in lengths.enumerated() {
            running += length
            if running * 2 >= total { return min(max(1, index + 1), lengths.count - 1) }
        }
        return max(1, lengths.count / 2)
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
        func prefix(for speaker: String?) -> String? {
            guard options.includeSpeakers, let speaker else { return nil }
            return "- " + speakerLabel(speaker)
        }
        var out = ""
        let list = cues(
            document, options: options, firstLineReserve: { prefix(for: $0)?.count ?? 0 })
        for (index, cue) in list.enumerated() {
            out += "\(index + 1)\n"
            out += "\(srtTimecode(cue.start)) --> \(srtTimecode(cue.end))\n"
            if let prefix = prefix(for: cue.speaker) {
                let layout = SubtitleLayout(
                    width: options.maxLineLength, maxLines: options.maxLines,
                    reserve: prefix.count)
                if layout.prefixOnOwnLine {
                    out += prefix.trimmingCharacters(in: .whitespaces) + "\n"
                        + cue.lines.joined(separator: "\n") + "\n\n"
                } else {
                    out += prefix + cue.lines.joined(separator: "\n") + "\n\n"
                }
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

    /// Lignes d'un texte coupé entre les mots, sans limite de nombre. Un texte édité à la
    /// main peut porter un saut de ligne : le traiter comme une séparation de mots évite
    /// qu'il coupe le bloc de sous-titre en deux. Ne pas découper sur `isWhitespace`, qui
    /// avalerait l'espace fine insécable posée avant « ;:?!» » par
    /// `TranscriptMerger.joinWords`.
    static func lines(_ text: String, width: Int, firstLineWidth: Int? = nil) -> [String] {
        let words = text.split(whereSeparator: { $0 == " " || $0.isNewline })
        var lines: [String] = []
        var current = ""
        for word in words {
            let limit = lines.isEmpty ? (firstLineWidth ?? width) : width
            if current.isEmpty {
                current = String(word)
            } else if current.count + word.count + 1 <= limit {
                current += " " + word
            } else {
                lines.append(current)
                current = String(word)
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }

    /// Découpe un texte en lignes sans couper les mots ; au-delà de `maxLines`, le surplus
    /// est rassemblé dans la dernière ligne.
    static func wrap(_ text: String, width: Int, maxLines: Int, firstLineWidth: Int? = nil)
        -> [String]
    {
        let lines = lines(text, width: width, firstLineWidth: firstLineWidth)
        let maxLines = max(1, maxLines)
        guard lines.count > maxLines else { return lines }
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

    /// Texte prêt à entrer dans un document XML : échappement des cinq entités, et retrait
    /// des caractères de contrôle que XML 1.0 interdit. Un seul de ces caractères, venu
    /// d'un texte collé dans un segment, rend tout le fichier illisible pour Word, Final Cut
    /// ou Premiere.
    static func escapeXML(_ text: String) -> String {
        var cleaned = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x9, 0xA, 0xD, 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF:
                cleaned.append(scalar)
            default:
                continue
            }
        }
        return String(cleaned)
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
