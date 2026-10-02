import Foundation

/// Gabarits d'export (EXP-11) : trois gabarits intégrés, et ceux que l'utilisateur dépose
/// dans le dossier `Templates` de l'espace de travail, un fichier texte par gabarit.
///
/// Un gabarit est du texte qui contient des variables `{{nom}}` et des blocs répétés
/// `{{#segments}}…{{/segments}}` et `{{#speakers}}…{{/speakers}}`. Volontairement minimal :
/// aucun code n'est exécuté, un gabarit ne peut donc rien faire d'autre que mettre en forme
/// la transcription. La liste des variables est `variables`. Une variable inconnue reste
/// écrite telle quelle : la faute de frappe se voit dans le fichier produit au lieu de
/// disparaître sans laisser de trace.
///
/// Pour un fichier déposé, le nom du fichier (sans extension) devient le nom du gabarit et
/// son extension celle des fichiers exportés : `Compte rendu client.md` produit du Markdown.
public enum TemplateExporter {

    public struct Template: Sendable, Hashable, Codable, Identifiable {
        public var id: String
        public var name: String
        public var fileExtension: String
        public var content: String
        /// Fichier d'où vient un gabarit de l'utilisateur ; nil pour un gabarit intégré.
        public var fileURL: URL?

        public init(
            id: String = UUID().uuidString, name: String, fileExtension: String, content: String,
            fileURL: URL? = nil
        ) {
            self.id = id
            self.name = name
            self.fileExtension = fileExtension
            self.content = content
            self.fileURL = fileURL
        }

        public var isBuiltin: Bool { id.hasPrefix("builtin.") }
    }

    /// Variable utilisable dans un gabarit, pour la documenter à l'écran et dans l'aide.
    public struct Variable: Sendable, Hashable, Identifiable {
        /// Où la variable a un sens : dans tout le document, ou dans l'un des deux blocs
        /// répétés.
        public enum Scope: String, Sendable, Hashable, CaseIterable {
            case document
            case segments
            case speakers
        }

        public var id: String { "\(scope.rawValue).\(name)" }
        public let name: String
        public let scope: Scope
        /// Ce que la variable vaut, dans la langue de l'interface.
        public let summary: String

        /// Marqueur à recopier dans un gabarit.
        public var marker: String { "{{\(name)}}" }
    }

    public static let builtins: [Template] = [
        Template(
            id: "builtin.compteRendu",
            name: NSLocalizedString(
                "export.template.meetingMinutes.name", bundle: .module, value: "Meeting Minutes",
                comment: ""),
            fileExtension: "md",
            content: NSLocalizedString(
                "export.template.meetingMinutes.content", bundle: .module,
                value: """
                    # {{title}}

                    *{{date}} · {{duration}} · {{speakerCount}} participants*

                    ## Participants
                    {{#speakers}}
                    - **{{name}}**: {{speakingTime}} ({{turnCount}} turns)
                    {{/speakers}}

                    ## Discussion
                    {{#segments}}
                    **{{speaker}}** ({{start}}): {{text}}
                    {{/segments}}
                    """, comment: "")),
        Template(
            id: "builtin.citations",
            name: NSLocalizedString(
                "export.template.quotes.name", bundle: .module, value: "Article Quotes",
                comment: ""),
            fileExtension: "md",
            content: NSLocalizedString(
                "export.template.quotes.content", bundle: .module,
                value: """
                    # Quotes: {{title}}

                    {{#segments}}
                    > {{text}}
                    > ({{speaker}}, {{start}})

                    {{/segments}}
                    """, comment: "")),
        Template(
            id: "builtin.verbatim",
            name: NSLocalizedString(
                "export.template.verbatim.name", bundle: .module, value: "Hearing Transcript",
                comment: ""),
            fileExtension: "txt",
            content: NSLocalizedString(
                "export.template.verbatim.content", bundle: .module,
                value: """
                    {{title}}
                    Duration: {{duration}}

                    {{#segments}}
                    [{{start}} – {{end}}] {{speaker}}
                    {{text}}

                    {{/segments}}
                    """, comment: "")),
    ]

    // MARK: - Variables documentées

    public static var variables: [Variable] {
        [
            Variable(
                name: "title", scope: .document,
                summary: NSLocalizedString(
                    "export.template.variable.title", bundle: .module,
                    value: "Title of the recording", comment: "")),
            Variable(
                name: "date", scope: .document,
                summary: NSLocalizedString(
                    "export.template.variable.date", bundle: .module,
                    value: "Date of the recording, or of the import when it is unknown",
                    comment: "")),
            Variable(
                name: "importedDate", scope: .document,
                summary: NSLocalizedString(
                    "export.template.variable.importedDate", bundle: .module,
                    value: "Date the file was added to the library", comment: "")),
            Variable(
                name: "duration", scope: .document,
                summary: NSLocalizedString(
                    "export.template.variable.duration", bundle: .module,
                    value: "Duration of the recording", comment: "")),
            Variable(
                name: "language", scope: .document,
                summary: NSLocalizedString(
                    "export.template.variable.language", bundle: .module,
                    value: "Language of the transcript", comment: "")),
            Variable(
                name: "model", scope: .document,
                summary: NSLocalizedString(
                    "export.template.variable.model", bundle: .module,
                    value: "Transcription model", comment: "")),
            Variable(
                name: "speakerCount", scope: .document,
                summary: NSLocalizedString(
                    "export.template.variable.speakerCount", bundle: .module,
                    value: "Number of speakers", comment: "")),
            Variable(
                name: "source", scope: .document,
                summary: NSLocalizedString(
                    "export.template.variable.source", bundle: .module,
                    value: "Path of the original file", comment: "")),
            Variable(
                name: "summary", scope: .document,
                summary: NSLocalizedString(
                    "export.template.variable.summary", bundle: .module,
                    value: "Summary of the recording, when there is one", comment: "")),
            Variable(
                name: "notes", scope: .document,
                summary: NSLocalizedString(
                    "export.template.variable.notes", bundle: .module,
                    value: "Notes attached to the recording", comment: "")),
            Variable(
                name: "fullText", scope: .document,
                summary: NSLocalizedString(
                    "export.template.variable.fullText", bundle: .module,
                    value: "Whole transcript, one segment per line", comment: "")),
            Variable(
                name: "speaker", scope: .segments,
                summary: NSLocalizedString(
                    "export.template.variable.segmentSpeaker", bundle: .module,
                    value: "Speaker of the segment", comment: "")),
            Variable(
                name: "text", scope: .segments,
                summary: NSLocalizedString(
                    "export.template.variable.segmentText", bundle: .module,
                    value: "Text of the segment", comment: "")),
            Variable(
                name: "start", scope: .segments,
                summary: NSLocalizedString(
                    "export.template.variable.segmentStart", bundle: .module,
                    value: "Time at which the segment starts", comment: "")),
            Variable(
                name: "end", scope: .segments,
                summary: NSLocalizedString(
                    "export.template.variable.segmentEnd", bundle: .module,
                    value: "Time at which the segment ends", comment: "")),
            Variable(
                name: "confidence", scope: .segments,
                summary: NSLocalizedString(
                    "export.template.variable.segmentConfidence", bundle: .module,
                    value: "Recognition confidence of the segment", comment: "")),
            Variable(
                name: "name", scope: .speakers,
                summary: NSLocalizedString(
                    "export.template.variable.speakerName", bundle: .module,
                    value: "Name of the speaker", comment: "")),
            Variable(
                name: "speakingTime", scope: .speakers,
                summary: NSLocalizedString(
                    "export.template.variable.speakingTime", bundle: .module,
                    value: "Speaking time of the speaker", comment: "")),
            Variable(
                name: "turnCount", scope: .speakers,
                summary: NSLocalizedString(
                    "export.template.variable.turnCount", bundle: .module,
                    value: "Number of speaking turns", comment: "")),
        ]
    }

    // MARK: - Gabarits de l'utilisateur

    /// Au-delà, le fichier n'est pas un gabarit : un média ou une archive déposé là par
    /// erreur serait sinon chargé en entier à chaque ouverture de la feuille d'export.
    static let maximumTemplateBytes = 512 * 1024

    /// Gabarits intégrés, puis ceux de l'utilisateur.
    public static func availableTemplates(in workspace: Workspace) -> [Template] {
        builtins + userTemplates(in: workspace)
    }

    /// Gabarits déposés dans le dossier `Templates`, triés par nom. Un fichier illisible,
    /// trop gros ou qui n'est pas du texte est ignoré : il ne doit pas empêcher d'exporter
    /// avec les autres.
    public static func userTemplates(in workspace: Workspace) -> [Template] {
        let directory = workspace.templatesDirectory
        guard
            let entries = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles])
        else { return [] }
        return entries.compactMap { try? template(at: $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Lit un gabarit dans un fichier texte.
    public static func template(at url: URL) throws -> Template {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else {
            throw TranscriberError.invalidOperation(
                String(
                    format: NSLocalizedString(
                        "export.template.notAFile", bundle: .module,
                        value: "This template is not a file: %@", comment: ""),
                    url.lastPathComponent))
        }
        guard (values.fileSize ?? 0) <= maximumTemplateBytes else {
            throw TranscriberError.invalidOperation(
                String(
                    format: NSLocalizedString(
                        "export.template.tooLarge", bundle: .module,
                        value: "This template is larger than 512 KB: %@", comment: ""),
                    url.lastPathComponent))
        }
        guard let content = String(data: try Data(contentsOf: url), encoding: .utf8) else {
            throw TranscriberError.invalidOperation(
                String(
                    format: NSLocalizedString(
                        "export.template.notText", bundle: .module,
                        value: "This template is not UTF-8 text: %@", comment: ""),
                    url.lastPathComponent))
        }
        let fileExtension = url.pathExtension.lowercased()
        return Template(
            id: "user.\(url.lastPathComponent)",
            name: url.deletingPathExtension().lastPathComponent,
            fileExtension: fileExtension.isEmpty ? "txt" : fileExtension,
            content: content,
            fileURL: url)
    }

    /// Retrouve un gabarit par son identifiant, son nom ou son nom de fichier, sans tenir
    /// compte de la casse pour les deux derniers.
    public static func template(matching reference: String, in workspace: Workspace)
        -> Template?
    {
        let candidates = availableTemplates(in: workspace)
        if let exact = candidates.first(where: { $0.id == reference }) { return exact }
        let key = reference.lowercased()
        return candidates.first {
            $0.name.lowercased() == key || $0.fileURL?.lastPathComponent.lowercased() == key
        }
    }

    /// Crée au besoin le dossier des gabarits et rend son adresse, pour que l'interface
    /// puisse l'ouvrir dans le Finder.
    @discardableResult
    public static func prepareTemplatesDirectory(in workspace: Workspace) throws -> URL {
        try FileManager.default.createDirectory(
            at: workspace.templatesDirectory, withIntermediateDirectories: true)
        return workspace.templatesDirectory
    }

    // MARK: - Rendu

    /// - Parameter locale: langue des dates et du nom de la langue, celle de l'interface
    ///   par défaut ; la ligne de commande passe une locale anglaise.
    public static func render(
        _ template: Template, document: TranscriptDocument, locale: Locale = .current
    ) -> String {
        let segments = document.segments.map { segment -> [String: String] in
            [
                "speaker": document.speaker(id: segment.speakerId)?.resolvedName ?? "",
                "text": segment.text,
                "start": TranscriptExporter.timecode(segment.start, includeMilliseconds: false),
                "end": TranscriptExporter.timecode(segment.end, includeMilliseconds: false),
                "confidence": String(format: "%.0f %%", segment.averageConfidence * 100),
            ]
        }
        let speakers = document.speakers.map { speaker -> [String: String] in
            let turns = document.segments.filter { $0.speakerId == speaker.id }
            return [
                "name": speaker.resolvedName,
                "speakingTime": TranscriptExporter.timecode(
                    turns.reduce(0) { $0 + $1.duration }, includeMilliseconds: false),
                "turnCount": String(turns.count),
            ]
        }

        let formatter = TranscriptExporter.dateFormatter(locale: locale)
        let globals: [String: String] = [
            "title": document.recording.title,
            // La date de la prise de son : un compte rendu daté du jour de l'import faisait
            // passer un entretien de lundi pour une réunion de vendredi.
            "date": formatter.string(from: document.recording.effectiveDate),
            "importedDate": formatter.string(from: document.recording.importedAt),
            "duration": TranscriptExporter.timecode(document.duration, includeMilliseconds: false),
            "language": document.recording.language.map {
                TranscriptExporter.languageName(for: $0, locale: locale)
            } ?? "",
            "model": document.recording.asrModel ?? "",
            "speakerCount": String(document.speakers.count),
            "source": document.recording.sourcePath,
            "summary": document.summary ?? "",
            "notes": document.recording.notes ?? "",
            "fullText": document.segments.map(\.text).joined(separator: "\n"),
        ]
        return expand(
            template.content, globals: globals,
            blocks: ["segments": segments, "speakers": speakers])
    }

    // MARK: - Moteur

    /// Remplace les variables et déroule les blocs en une seule passe.
    ///
    /// Le texte inséré n'est jamais relu : un segment dont le texte contient `{{title}}`
    /// reste tel quel au lieu de recevoir le titre. Chaque occurrence d'un bloc est
    /// déroulée, pas seulement la première. Dans un bloc, la variable de la ligne courante
    /// l'emporte sur celle du document du même nom.
    static func expand(
        _ content: String, globals: [String: String], blocks: [String: [[String: String]]]
    ) -> String {
        var output = ""
        var cursor = content.startIndex
        while let open = content.range(of: "{{", range: cursor..<content.endIndex) {
            output += content[cursor..<open.lowerBound]
            guard let close = content.range(of: "}}", range: open.upperBound..<content.endIndex)
            else {
                output += content[open.lowerBound...]
                return output
            }
            let name = content[open.upperBound..<close.lowerBound]
                .trimmingCharacters(in: .whitespaces)
            let tag = String(content[open.lowerBound..<close.upperBound])

            if name.hasPrefix("#") {
                let blockName = String(name.dropFirst())
                if let rows = blocks[blockName],
                    let end = content.range(
                        of: "{{/\(blockName)}}", range: close.upperBound..<content.endIndex)
                {
                    var body = String(content[close.upperBound..<end.lowerBound])
                    // Une ouverture seule sur sa ligne ne doit pas produire de ligne vide.
                    if body.hasPrefix("\n") { body.removeFirst() }
                    for row in rows {
                        output += substitute(body, values: row, globals: globals)
                    }
                    cursor = end.upperBound
                    continue
                }
                output += tag
            } else if let value = globals[name] {
                output += value
            } else {
                output += tag
            }
            cursor = close.upperBound
        }
        output += content[cursor...]
        return output
    }

    /// Remplace les variables d'une ligne de bloc, sans relire ce qui vient d'être inséré.
    static func substitute(
        _ text: String, values: [String: String], globals: [String: String]
    ) -> String {
        var output = ""
        var cursor = text.startIndex
        while let open = text.range(of: "{{", range: cursor..<text.endIndex),
            let close = text.range(of: "}}", range: open.upperBound..<text.endIndex)
        {
            output += text[cursor..<open.lowerBound]
            let name = text[open.upperBound..<close.lowerBound]
                .trimmingCharacters(in: .whitespaces)
            output += values[name] ?? globals[name] ?? String(text[open.lowerBound..<close.upperBound])
            cursor = close.upperBound
        }
        output += text[cursor...]
        return output
    }
}

extension Workspace {
    /// Gabarits d'export de l'utilisateur, un fichier texte par gabarit.
    public var templatesDirectory: URL {
        root.appendingPathComponent("Templates", isDirectory: true)
    }
}
