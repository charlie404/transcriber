import Foundation

/// Export bureautique DOCX (EXP-06). Le document est écrit directement au format
/// OpenXML, sans passer par une bibliothèque tierce.
public enum DocxExporter {

    public static func render(
        _ document: TranscriptDocument, options: ExportOptions = .default
    ) throws -> Data {
        var archive = ZipArchive()
        archive.addFile(name: "[Content_Types].xml", string: contentTypes)
        archive.addFile(name: "_rels/.rels", string: rootRelationships)
        archive.addFile(name: "word/_rels/document.xml.rels", string: documentRelationships)
        archive.addFile(name: "word/styles.xml", string: styles)
        archive.addFile(name: "word/document.xml", string: body(document, options: options))
        return archive.data()
    }

    static func body(_ document: TranscriptDocument, options: ExportOptions) -> String {
        var paragraphs = ""
        paragraphs += paragraph(text: document.recording.title, style: "Title")

        var meta: [String] = [
            String(
                format: NSLocalizedString(
                    "export.meta.duration", bundle: .module, value: "Duration: %@", comment: ""),
                TranscriptExporter.timecode(document.duration, includeMilliseconds: false))
        ]
        if let language = document.recording.language {
            meta.append(
                String(
                    format: NSLocalizedString(
                        "export.meta.language", bundle: .module, value: "Language: %@", comment: ""),
                    TranscriptExporter.languageName(for: language, locale: options.locale)))
        }
        if !document.speakers.isEmpty {
            meta.append(
                String(
                    format: NSLocalizedString(
                        "export.meta.speakers", bundle: .module, value: "Speakers: %@", comment: ""),
                    document.speakers.map(\.resolvedName).joined(separator: ", ")))
        }
        paragraphs += paragraph(text: meta.joined(separator: "  ·  "), style: "Subtitle")

        // Un paragraphe par tour de parole, ou par segment si l'utilisateur a décoché le
        // regroupement : la bascule de la feuille d'export était ignorée ici, le document
        // regroupait toujours.
        for turn in TranscriptExporter.paragraphs(
            of: document, grouped: options.groupBySpeaker)
        {
            guard let first = turn.first else { continue }
            let speaker = options.includeSpeakers ? document.speaker(id: first.speakerId) : nil
            if let speaker {
                var heading = speaker.resolvedName
                if options.includeTimecodes {
                    heading += "  (" + TranscriptExporter.timecode(
                        first.start, includeMilliseconds: false) + ")"
                }
                paragraphs += paragraph(text: heading, style: "Heading2")
            }
            var line = TranscriptExporter.text(of: turn)
            if options.includeTimecodes, speaker == nil {
                line = "[" + TranscriptExporter.timecode(first.start, includeMilliseconds: false)
                    + "] " + line
            }
            paragraphs += paragraph(text: line, style: nil)
        }

        return """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
            <w:body>\(paragraphs)
            <w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1134" w:right="1134" w:bottom="1134" w:left="1134"/></w:sectPr>
            </w:body></w:document>
            """
    }

    static func paragraph(text: String, style: String?) -> String {
        let styleTag = style.map { "<w:pPr><w:pStyle w:val=\"\($0)\"/></w:pPr>" } ?? ""
        return "<w:p>\(styleTag)<w:r><w:t xml:space=\"preserve\">\(escape(text))</w:t></w:r></w:p>"
    }

    static func escape(_ text: String) -> String {
        TranscriptExporter.escapeXML(text)
    }

    private static let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
        <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
        </Types>
        """

    private static let rootRelationships = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """

    private static let documentRelationships = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        </Relationships>
        """

    private static let styles = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
        <w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/><w:pPr><w:spacing w:after="120"/></w:pPr><w:rPr><w:b/><w:sz w:val="48"/></w:rPr></w:style>
        <w:style w:type="paragraph" w:styleId="Subtitle"><w:name w:val="Subtitle"/><w:pPr><w:spacing w:after="240"/></w:pPr><w:rPr><w:color w:val="666666"/><w:sz w:val="20"/></w:rPr></w:style>
        <w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:pPr><w:spacing w:before="240" w:after="60"/></w:pPr><w:rPr><w:b/><w:sz w:val="24"/></w:rPr></w:style>
        </w:styles>
        """
}
