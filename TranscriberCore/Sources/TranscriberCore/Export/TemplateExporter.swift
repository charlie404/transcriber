import Foundation

/// Gabarits d'export personnalisables (EXP-11).
///
/// Le gabarit est du texte contenant des variables `{{nom}}` et des blocs répétés
/// `{{#segments}}…{{/segments}}`. Volontairement minimal : aucun code n'est exécuté,
/// un gabarit ne peut donc rien faire d'autre que mettre en forme la transcription.
public enum TemplateExporter {

    public struct Template: Sendable, Hashable, Codable, Identifiable {
        public var id: String
        public var name: String
        public var fileExtension: String
        public var content: String

        public init(id: String = UUID().uuidString, name: String, fileExtension: String, content: String) {
            self.id = id
            self.name = name
            self.fileExtension = fileExtension
            self.content = content
        }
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

    public static func render(_ template: Template, document: TranscriptDocument) -> String {
        var output = template.content

        output = expandLoop(in: output, name: "segments") { emit in
            for segment in document.segments {
                emit([
                    "speaker": document.speaker(id: segment.speakerId)?.resolvedName ?? "",
                    "text": segment.text,
                    "start": TranscriptExporter.timecode(segment.start, includeMilliseconds: false),
                    "end": TranscriptExporter.timecode(segment.end, includeMilliseconds: false),
                    "confidence": String(format: "%.0f %%", segment.averageConfidence * 100),
                ])
            }
        }

        output = expandLoop(in: output, name: "speakers") { emit in
            for speaker in document.speakers {
                let turns = document.segments.filter { $0.speakerId == speaker.id }
                emit([
                    "name": speaker.resolvedName,
                    "speakingTime": TranscriptExporter.timecode(
                        turns.reduce(0) { $0 + $1.duration }, includeMilliseconds: false),
                    "turnCount": String(turns.count),
                ])
            }
        }

        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .short

        let globals: [String: String] = [
            "title": document.recording.title,
            "date": formatter.string(from: document.recording.importedAt),
            "duration": TranscriptExporter.timecode(document.duration, includeMilliseconds: false),
            "language": document.recording.language.map(LanguageDetector.displayName(for:)) ?? "",
            "model": document.recording.asrModel ?? "",
            "speakerCount": String(document.speakers.count),
            "source": document.recording.sourcePath,
            "fullText": document.segments.map(\.text).joined(separator: "\n"),
        ]
        return substitute(globals, in: output)
    }

    // MARK: - Moteur

    static func expandLoop(
        in template: String, name: String, iterate: ((([String: String]) -> Void)) -> Void
    ) -> String {
        let opening = "{{#\(name)}}"
        let closing = "{{/\(name)}}"
        guard let start = template.range(of: opening), let end = template.range(of: closing),
            start.upperBound <= end.lowerBound
        else { return template }

        var block = String(template[start.upperBound..<end.lowerBound])
        // Une ouverture seule sur sa ligne ne doit pas produire de ligne vide.
        if block.hasPrefix("\n") { block.removeFirst() }

        var rendered = ""
        iterate { values in
            rendered += substitute(values, in: block)
        }
        return template.replacingCharacters(in: start.lowerBound..<end.upperBound, with: rendered)
    }

    static func substitute(_ values: [String: String], in text: String) -> String {
        var output = text
        for (key, value) in values {
            output = output.replacingOccurrences(of: "{{\(key)}}", with: value)
        }
        return output
    }
}
