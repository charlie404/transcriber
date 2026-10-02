import CoreGraphics
import CoreText
import Foundation

/// Export PDF paginé (EXP-07), composé avec CoreText : pas de dépendance, pas de rendu web.
public enum PdfExporter {

    public static func render(
        _ document: TranscriptDocument, options: ExportOptions = .default
    ) throws -> Data {
        let pageSize = CGSize(width: 595, height: 842)  // A4 en points
        let margin: CGFloat = 56
        let textRect = CGRect(
            x: margin, y: margin, width: pageSize.width - margin * 2,
            height: pageSize.height - margin * 2)

        let attributed = attributedTranscript(document, options: options)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)

        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "export.pdf.creationFailed", bundle: .module,
                    value: "cannot create the PDF file", comment: ""))
        }
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "export.pdf.contextUnavailable", bundle: .module,
                    value: "PDF drawing context unavailable", comment: ""))
        }

        var position = 0
        let length = attributed.length
        var pageNumber = 1

        repeat {
            context.beginPDFPage(nil)
            context.textMatrix = .identity
            context.translateBy(x: 0, y: pageSize.height)
            context.scaleBy(x: 1, y: -1)

            let path = CGPath(rect: textRect, transform: nil)
            let frame = CTFramesetterCreateFrame(
                framesetter, CFRangeMake(position, 0), path, nil)

            context.saveGState()
            context.translateBy(x: 0, y: pageSize.height)
            context.scaleBy(x: 1, y: -1)
            CTFrameDraw(frame, context)
            context.restoreGState()

            drawFooter(
                context: context, pageSize: pageSize, margin: margin, page: pageNumber,
                title: document.recording.title)

            let visible = CTFrameGetVisibleStringRange(frame)
            position += visible.length
            pageNumber += 1
            context.endPDFPage()
        } while position < length && pageNumber < 5000

        context.closePDF()
        return data as Data
    }

    static func attributedTranscript(
        _ document: TranscriptDocument, options: ExportOptions
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()

        let titleFont = CTFontCreateWithName("Helvetica-Bold" as CFString, 22, nil)
        let metaFont = CTFontCreateWithName("Helvetica" as CFString, 9, nil)
        let speakerFont = CTFontCreateWithName("Helvetica-Bold" as CFString, 11, nil)
        let bodyFont = CTFontCreateWithName("Helvetica" as CFString, 11, nil)

        result.append(
            NSAttributedString(
                string: document.recording.title + "\n",
                attributes: [.font: titleFont, .paragraphStyle: paragraphStyle(spacingAfter: 6)]))

        var meta: [String] = [
            TranscriptExporter.timecode(document.duration, includeMilliseconds: false)
        ]
        if let language = document.recording.language {
            meta.append(TranscriptExporter.languageName(for: language, locale: options.locale))
        }
        if let model = document.recording.asrModel { meta.append(model) }
        result.append(
            NSAttributedString(
                string: meta.joined(separator: "  ·  ") + "\n\n",
                attributes: [
                    .font: metaFont, .foregroundColor: CGColor(gray: 0.45, alpha: 1),
                    .paragraphStyle: paragraphStyle(spacingAfter: 14),
                ]))

        // Un paragraphe par tour de parole, ou par segment si l'utilisateur a décoché le
        // regroupement : la bascule de la feuille d'export était ignorée ici.
        for turn in TranscriptExporter.paragraphs(of: document, grouped: options.groupBySpeaker) {
            guard let first = turn.first else { continue }
            let speaker = options.includeSpeakers ? document.speaker(id: first.speakerId) : nil
            if let speaker {
                var heading = speaker.resolvedName
                if options.includeTimecodes {
                    heading += "   " + TranscriptExporter.timecode(
                        first.start, includeMilliseconds: false)
                }
                result.append(
                    NSAttributedString(
                        string: heading + "\n",
                        attributes: [
                            .font: speakerFont,
                            .foregroundColor: color(forSpeaker: speaker.colorIndex),
                            .paragraphStyle: paragraphStyle(spacingBefore: 10, spacingAfter: 2),
                        ]))
            }
            var line = TranscriptExporter.text(of: turn)
            if options.includeTimecodes, speaker == nil {
                line = "[" + TranscriptExporter.timecode(first.start, includeMilliseconds: false)
                    + "] " + line
            }
            result.append(
                NSAttributedString(
                    string: line + "\n",
                    attributes: [.font: bodyFont, .paragraphStyle: paragraphStyle(spacingAfter: 4)]))
        }
        return result
    }

    /// Les réglages ne portent qu'un pointeur vers leur valeur, lu par
    /// `CTParagraphStyleCreate` et non à leur construction. Un `&valeur` passé à chaque
    /// initialiseur ne vaut que le temps de cet appel : le style relisait ensuite une pile
    /// que le compilateur était libre de réutiliser. Les trois valeurs vivent donc dans un
    /// tampon qui reste valide jusqu'à la création du style.
    static func paragraphStyle(spacingBefore: CGFloat = 0, spacingAfter: CGFloat = 0)
        -> CTParagraphStyle
    {
        let values: [CGFloat] = [spacingBefore, spacingAfter, 2]
        let specifiers: [CTParagraphStyleSpecifier] = [
            .paragraphSpacingBefore, .paragraphSpacing, .lineSpacingAdjustment,
        ]
        return values.withUnsafeBufferPointer { buffer in
            let settings = specifiers.indices.map { index in
                CTParagraphStyleSetting(
                    spec: specifiers[index], valueSize: MemoryLayout<CGFloat>.size,
                    value: buffer.baseAddress! + index)
            }
            return CTParagraphStyleCreate(settings, settings.count)
        }
    }

    /// Palette alignée sur celle de l'interface, pour que le PDF reste lisible en couleur.
    static func color(forSpeaker index: Int) -> CGColor {
        let palette: [(CGFloat, CGFloat, CGFloat)] = [
            (0.15, 0.47, 0.85), (0.86, 0.36, 0.16), (0.20, 0.62, 0.42), (0.60, 0.32, 0.72),
            (0.85, 0.60, 0.10), (0.24, 0.62, 0.72), (0.78, 0.30, 0.50), (0.45, 0.50, 0.25),
            (0.35, 0.40, 0.75), (0.70, 0.45, 0.30),
        ]
        let component = palette[((index % palette.count) + palette.count) % palette.count]
        return CGColor(red: component.0, green: component.1, blue: component.2, alpha: 1)
    }

    static func drawFooter(
        context: CGContext, pageSize: CGSize, margin: CGFloat, page: Int, title: String
    ) {
        let font = CTFontCreateWithName("Helvetica" as CFString, 8, nil)
        let text = NSAttributedString(
            string: "\(title)  ·  \(page)",
            attributes: [.font: font, .foregroundColor: CGColor(gray: 0.55, alpha: 1)])
        let line = CTLineCreateWithAttributedString(text)
        context.saveGState()
        // La page est retournée pour la composition du texte ; ce second retournement
        // revient au repère PDF, origine en bas à gauche. La ligne se pose donc à mi-marge
        // du bas : placée à `hauteur - marge / 2`, elle s'imprimait en haut de la page,
        // collée au titre, comme un en-tête.
        context.translateBy(x: 0, y: pageSize.height)
        context.scaleBy(x: 1, y: -1)
        context.textPosition = CGPoint(x: margin, y: margin / 2)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
