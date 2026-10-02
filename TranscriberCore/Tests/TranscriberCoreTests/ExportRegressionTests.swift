import CoreText
import Foundation
import PDFKit
import XCTest

@testable import TranscriberCore

/// Non-régressions des exports : collisions de noms de fichier, échappement des formats
/// et neutralisation des fins de ligne saisies à la main dans un segment.
final class ExportRegressionTests: XCTestCase {

    // MARK: - Documents d'essai

    private func makeDocument(
        title: String = "Réunion", sourcePath: String = "/tmp/reunion.wav",
        texts: [String] = ["Bonjour et bienvenue"], speakerName: String = "Marie"
    ) -> TranscriptDocument {
        var recording = Recording(sourcePath: sourcePath, title: title, duration: 10)
        recording.id = 1
        recording.language = "fr"
        var speaker = Speaker(
            recordingId: 1, engineLabel: "S1", displayName: speakerName, isNamed: true,
            colorIndex: 0)
        speaker.id = 10
        let segments = texts.enumerated().map { index, text -> Segment in
            var segment = Segment(
                recordingId: 1, speakerId: 10, start: Double(index) * 3,
                end: Double(index) * 3 + 2.5, text: text, orderIndex: index)
            segment.id = Int64(100 + index)
            return segment
        }
        return TranscriptDocument(
            recording: recording, speakers: [speaker], segments: segments, words: [:])
    }

    /// Même document, mais avec des mots horodatés : les sous-titres empruntent alors
    /// l'autre branche de `cues`, celle qui réassemble le texte à partir des mots.
    private func makeTimedDocument(words tokens: [String]) -> TranscriptDocument {
        var document = makeDocument(texts: [tokens.joined(separator: " ")])
        var start = 0.0
        let list = tokens.enumerated().map { index, token -> Word in
            let word = Word(
                segmentId: 100, start: start, end: start + 0.5, text: token, orderIndex: index)
            start += 0.6
            return word
        }
        document.segments[0].end = start
        document.words = [100: list]
        return document
    }

    private func makeDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("export-regression-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func text(_ document: TranscriptDocument, _ format: ExportFormat) throws -> String {
        String(decoding: try TranscriptExporter.render(document, format: format), as: UTF8.self)
    }

    // MARK: - Constat 35 · collisions de noms dans un lot

    func testBatchExportKeepsBothFilesWhenTitlesDifferOnlyByCase() throws {
        let directory = makeDirectory()
        let documents = [makeDocument(title: "Bilan"), makeDocument(title: "BILAN")]
        let urls = try TranscriptExporter.exportBatch(documents, format: .txt, to: directory)
        XCTAssertEqual(urls.count, 2)
        // Le volume ignore la casse : deux noms jugés distincts s'écrasaient à l'écriture.
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(files.count, 2, "\(files)")
    }

    func testBatchExportKeepsBothFilesWhenTitlesDifferOnlyByUnicodeNormalization() throws {
        let directory = makeDirectory()
        let documents = [
            makeDocument(title: "Réunion".precomposedStringWithCanonicalMapping),
            makeDocument(title: "Réunion".decomposedStringWithCanonicalMapping),
        ]
        let urls = try TranscriptExporter.exportBatch(documents, format: .txt, to: directory)
        XCTAssertEqual(urls.count, 2)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(files.count, 2, "\(files)")
    }

    func testBatchExportNumbersThreeIdenticalTitlesInSequence() throws {
        let directory = makeDirectory()
        let documents = Array(repeating: makeDocument(title: "Bilan"), count: 3)
        let urls = try TranscriptExporter.exportBatch(documents, format: .txt, to: directory)
        XCTAssertEqual(
            urls.map(\.lastPathComponent), ["Bilan.txt", "Bilan (2).txt", "Bilan (3).txt"])
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(files.count, 3, "\(files)")
    }

    // MARK: - Constat 36 · chemin du média dans le XML Final Cut

    func testFinalCutXMLEncodesSourcePathAsURL() throws {
        let document = makeDocument(sourcePath: "/tmp/Rushes/Prise #2 & fin.mp4")
        let xml = try text(document, .fcpxml)
        // Un « # » non encodé couperait le chemin sur le fragment : le plan arrive hors ligne.
        XCTAssertTrue(
            xml.contains("src=\"file:///tmp/Rushes/Prise%20%232%20&amp;%20fin.mp4\""), xml)

        let source = xml.components(separatedBy: "src=\"")[1].components(separatedBy: "\"")[0]
            .replacingOccurrences(of: "&amp;", with: "&")
        XCTAssertEqual(URL(string: source)?.path, "/tmp/Rushes/Prise #2 & fin.mp4")
    }

    // MARK: - Constat 37 · sauts de ligne dans un segment édité

    func testSubtitleCuesNeverContainNewlineWhenWordsAreTimed() throws {
        let document = makeTimedDocument(words: ["Bonjour", "à", "tous.\n\nOn", "commence."])
        let cues = TranscriptExporter.cues(document, options: .default)
        XCTAssertFalse(cues.isEmpty)
        for cue in cues {
            for line in cue.lines {
                XCTAssertFalse(line.contains(where: \.isNewline), line.debugDescription)
            }
        }
        // Un saut de ligne dans une réplique ouvrait un bloc de sous-titre supplémentaire.
        let srt = try text(document, .srt)
        XCTAssertEqual(srt.components(separatedBy: "\n\n").count, cues.count + 1, srt)
    }

    func testSubtitleCuesNeverContainNewlineWithoutTimedWords() throws {
        let document = makeDocument(texts: ["Bonjour à tous.\n\nOn commence."])
        let cues = TranscriptExporter.cues(document, options: .default)
        XCTAssertFalse(cues.isEmpty)
        for cue in cues {
            for line in cue.lines {
                XCTAssertFalse(line.contains(where: \.isNewline), line.debugDescription)
            }
        }
        let srt = try text(document, .srt)
        XCTAssertEqual(srt.components(separatedBy: "\n\n").count, cues.count + 1, srt)
    }

    func testSubtitleWrappingKeepsNarrowNoBreakSpaceBeforePunctuation() {
        // L'espace fine insécable posée par `TranscriptMerger.joinWords` porte la propriété
        // White_Space : découper dessus détacherait la ponctuation française de son mot.
        let lines = TranscriptExporter.wrap("Bonjour\u{202F}? Oui", width: 42, maxLines: 2)
        XCTAssertEqual(lines, ["Bonjour\u{202F}? Oui"])
    }

    // MARK: - Constats 38 et 40 · tableurs et marqueurs de montage

    func testTsvKeepsOneRowPerSegmentWhenTextContainsNewline() throws {
        let document = makeDocument(texts: ["Bonjour à tous.\nOn commence.", "Passons au budget"])
        let rows = try text(document, .tsv).components(separatedBy: "\n")
        XCTAssertEqual(rows.count, document.segments.count + 1, "\(rows)")
        for row in rows {
            XCTAssertEqual(row.components(separatedBy: "\t").count, 6, row)
        }
        XCTAssertTrue(rows[1].contains("Bonjour à tous. On commence."), rows[1])
    }

    func testTsvTurnsWindowsLineBreakIntoASingleSpace() throws {
        let document = makeDocument(texts: ["Bonjour à tous.\r\nOn commence."])
        let rows = try text(document, .tsv).components(separatedBy: "\n")
        XCTAssertEqual(rows.count, 2, "\(rows)")
        XCTAssertTrue(rows[1].contains("Bonjour à tous. On commence."), rows[1])
    }

    func testCsvQuotesTextContainingWindowsLineBreak() throws {
        // « \r\n » est un seul Character en Swift : ni `contains("\n")` ni `contains("\r")`
        // ne le repèrent, le champ sortait donc sans guillemets.
        let document = makeDocument(texts: ["Bonjour à tous.\r\nOn commence."])
        let csv = try text(document, .csv)
        XCTAssertTrue(csv.contains("\"Bonjour à tous.\r\nOn commence.\""), csv.debugDescription)
    }

    func testCsvKeepsLineBreakInsideQuotes() throws {
        let document = makeDocument(texts: ["Bonjour à tous.\nOn commence."])
        let csv = try text(document, .csv)
        XCTAssertTrue(csv.contains("\"Bonjour à tous.\nOn commence.\""), csv.debugDescription)
    }

    func testPremiereMarkerKeepsTheTextOfAnEditedSegmentOnOneLine() throws {
        let document = makeDocument(
            texts: ["Bonjour à tous.\nOn commence.", "Passons\r\nau budget"])
        let xml = try XMLDocument(data: try TranscriptExporter.render(document, format: .premiereMarkers))
        let comments = try xml.nodes(forXPath: "/xmeml/sequence/marker/comment").map {
            $0.stringValue ?? ""
        }
        XCTAssertEqual(comments, ["Bonjour à tous. On commence.", "Passons au budget"])
    }

    // MARK: - Constat 39 · balisage WebVTT

    func testVttEscapesMarkupInCueText() throws {
        let document = makeDocument(
            texts: ["il gagnait <2000 euros par mois"], speakerName: "Marie & Paul")
        let vtt = try text(document, .vtt)
        XCTAssertTrue(vtt.contains("il gagnait &lt;2000 euros par mois"), vtt)
        XCTAssertTrue(vtt.contains("<v Marie &amp; Paul>"), vtt)
        XCTAssertFalse(vtt.contains("<2000"), vtt)
        XCTAssertFalse(vtt.contains("<v Marie & Paul>"), vtt)
    }

    func testSrtLeavesAngleBracketsUntouched() throws {
        // Le SRT n'a pas de tokeniseur de balises : la plupart des lecteurs afficheraient
        // « &lt; » littéralement.
        let document = makeDocument(texts: ["il gagnait <2000 euros par mois"])
        let srt = try text(document, .srt)
        XCTAssertTrue(srt.contains("<2000"), srt)
        XCTAssertFalse(srt.contains("&lt;"), srt)
    }

    // MARK: - Constat 56 · titre vide

    func testSuggestedFileNameFallsBackWhenTitleIsBlank() {
        XCTAssertEqual(
            TranscriptExporter.suggestedFileName(for: makeDocument(title: ""), format: .txt),
            "transcript.txt")
        XCTAssertEqual(
            TranscriptExporter.suggestedFileName(for: makeDocument(title: "   "), format: .txt),
            "transcript.txt")
        XCTAssertEqual(
            TranscriptExporter.suggestedFileName(for: makeDocument(title: "..."), format: .srt),
            "transcript.srt")
        // Un titre commençant par un point produisait un fichier caché.
        XCTAssertEqual(
            TranscriptExporter.suggestedFileName(for: makeDocument(title: ".notes"), format: .txt),
            "notes.txt")
        XCTAssertEqual(
            TranscriptExporter.suggestedFileName(
                for: makeDocument(title: "Réunion/bilan : 12h"), format: .txt),
            "Réunion-bilan - 12h.txt")
    }

    func testBatchExportKeepsExtensionForBlankTitles() throws {
        let directory = makeDirectory()
        let documents = [makeDocument(title: ""), makeDocument(title: "  ")]
        let urls = try TranscriptExporter.exportBatch(documents, format: .txt, to: directory)
        XCTAssertEqual(
            urls.map(\.lastPathComponent), ["transcript.txt", "transcript (2).txt"])
        for url in urls {
            XCTAssertFalse(url.lastPathComponent.hasPrefix("."), url.lastPathComponent)
        }
    }

    func testBatchExportDoesNotAppendAnEmptyExtensionToNumberedCopies() throws {
        // Un gabarit sans extension déclarée produisait « Bilan. (2). », un nom que le
        // Finder présente sans extension.
        let directory = makeDirectory()
        let template = TemplateExporter.Template(
            name: "Brut", fileExtension: "", content: "{{title}}")
        let documents = [makeDocument(title: "Bilan"), makeDocument(title: "Bilan")]
        let urls = try TranscriptExporter.exportBatch(
            documents, format: .txt, to: directory, template: template)
        XCTAssertEqual(urls.count, 2)
        XCTAssertFalse(urls[1].lastPathComponent.hasSuffix("."), urls[1].lastPathComponent)
    }
    // MARK: - Le résumé et les notes suivent le document

    func testMarkdownExportCarriesTheSummaryAndTheNotes() throws {
        var recording = Recording(
            id: 5, sourcePath: "/tmp/a.wav", title: "Comité", duration: 30)
        recording.notes = "Vérifier le chiffre de mars"
        let document = TranscriptDocument(
            recording: recording,
            speakers: [Speaker(id: 1, recordingId: 5, engineLabel: "S1", displayName: "Marie", isNamed: true)],
            segments: [Segment(id: 1, recordingId: 5, speakerId: 1, start: 0, end: 30, text: "Bonjour.")],
            words: [:], summary: "Les parties ont convenu d'un délai.")

        let markdown = String(
            decoding: try TranscriptExporter.render(document, format: .markdown), as: UTF8.self)

        XCTAssertTrue(
            markdown.contains("Les parties ont convenu d'un délai."),
            "un résumé écrit dans l'application doit se retrouver dans le fichier exporté")
        XCTAssertTrue(markdown.contains("Vérifier le chiffre de mars"))
        XCTAssertTrue(markdown.contains("Bonjour."))
    }

    func testJsonExportCarriesTheSummary() throws {
        let document = TranscriptDocument(
            recording: Recording(id: 6, sourcePath: "/tmp/b.wav", title: "Cours", duration: 10),
            segments: [Segment(id: 1, recordingId: 6, start: 0, end: 10, text: "Un.")],
            summary: "Résumé du cours.")

        let json = String(
            decoding: try TranscriptExporter.render(document, format: .json), as: UTF8.self)

        XCTAssertTrue(json.contains("\"summary\""))
        XCTAssertTrue(json.contains("Résumé du cours."))
    }

    // MARK: - Export automatique vers un dossier de notes

    private func makeSimpleDocument(title: String, id: Int64 = 7) -> TranscriptDocument {
        let recording = Recording(
            id: id, sourcePath: "/tmp/a.wav", title: title, duration: 12,
            importedAt: Date(timeIntervalSince1970: 1_800_000_000),
            recordedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let speaker = Speaker(
            id: 1, recordingId: id, engineLabel: "S1", displayName: "Marie", isNamed: true)
        let segment = Segment(
            id: 1, recordingId: id, speakerId: 1, start: 0, end: 12, text: "Bonjour à tous.")
        return TranscriptDocument(
            recording: recording, speakers: [speaker], segments: [segment], words: [:])
    }

    /// Le dossier est celui que l'utilisateur a désigné : il existe forcément au moment du
    /// choix, et l'exportateur refuse d'en recréer un.
    private func makeVaultFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func testWritesTheNoteInTheChosenFolder() throws {
        let folder = try makeVaultFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let settings = NoteExporter.Settings(
            isEnabled: true, folderPath: folder.path, format: .markdown,
            fileNameTemplate: "{{date}} {{title}}")
        let written = try NoteExporter().write(makeSimpleDocument(title: "Réunion"), settings: settings)

        // La date suit le fuseau de la machine, ce qui est le bon choix pour l'utilisateur :
        // le test calcule donc la même date plutôt que d'en figer une, sinon il échouerait
        // à l'est de Greenwich pour un défaut qui n'existe pas.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let expected = formatter.string(from: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(written.lastPathComponent, "\(expected) Réunion.md")
        XCTAssertTrue(
            try String(contentsOf: written, encoding: .utf8).contains("Bonjour à tous."))
    }

    func testKeepsTheFileInsideTheChosenFolderWhenTheTitleContainsSlashes() throws {
        let recording = Recording(
            id: 3, sourcePath: "/tmp/a.wav", title: "../../etc/passwd", duration: 1,
            recordedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let name = NoteExporter.fileName(
            for: recording, template: "{{title}}", format: .markdown)

        XCTAssertFalse(name.contains("/"), name)
        XCTAssertFalse(name.contains(".."), name)
    }

    func testRewritesTheSameFileWhenTheRecordingIsExportedTwice() throws {
        let folder = try makeVaultFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = NoteExporter.Settings(
            isEnabled: true, folderPath: folder.path, format: .markdown,
            fileNameTemplate: "{{title}}")

        let first = try NoteExporter().write(makeSimpleDocument(title: "Entretien"), settings: settings)
        let second = try NoteExporter().write(
            makeSimpleDocument(title: "Entretien renommé"), settings: settings,
            previousPath: first.path)

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: first.path),
            "renommer un enregistrement laisserait sinon un orphelin dans le coffre")
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
    }

    func testRefusesToExportWhenTheChosenFolderDisappeared() throws {
        let folder = try makeVaultFolder()
        try FileManager.default.removeItem(at: folder)
        let settings = NoteExporter.Settings(
            isEnabled: true, folderPath: folder.path, format: .markdown)

        XCTAssertThrowsError(
            try NoteExporter().write(makeSimpleDocument(title: "A"), settings: settings),
            "recréer un coffre déplacé y écrirait des notes que l'utilisateur ne retrouverait jamais")
    }

    func testDoesNotOverwriteAnotherRecordingThatRendersTheSameFileName() throws {
        let folder = try makeVaultFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = NoteExporter.Settings(
            isEnabled: true, folderPath: folder.path, format: .markdown,
            fileNameTemplate: "{{title}}")

        let first = try NoteExporter().write(
            makeSimpleDocument(title: "Comité", id: 1), settings: settings)
        let second = try NoteExporter().write(
            makeSimpleDocument(title: "Comité", id: 2), settings: settings)

        XCTAssertNotEqual(
            first.path, second.path,
            "deux enregistrements du même titre écraseraient sinon la note l'un de l'autre")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2)
    }

    func testRefusesToExportWithoutAFolder() {
        let settings = NoteExporter.Settings(isEnabled: true, folderPath: nil)
        XCTAssertThrowsError(
            try NoteExporter().write(makeSimpleDocument(title: "A"), settings: settings))
    }

    // MARK: - Lot C6 · documents d'essai

    /// Locale figée des tests qui comparent une date ou un nom de langue.
    private let posix = Locale(identifier: "en_US_POSIX")

    /// Deux interventions de Marie à la suite, puis une de Paul : le seul cas où regrouper
    /// par tour de parole change quelque chose.
    private func makeConversation(withWords: Bool = false) -> TranscriptDocument {
        var recording = Recording(
            id: 5, sourcePath: "/tmp/Rushes/Prise #2 & fin.mp4", title: "Comité Zéphyr",
            duration: 30, mediaKind: .video,
            importedAt: Date(timeIntervalSince1970: 1_788_480_000),
            recordedAt: Date(timeIntervalSince1970: 1_788_134_400))
        recording.language = "fr"
        let marie = Speaker(
            id: 1, recordingId: 5, engineLabel: "S1", displayName: "Marie", isNamed: true,
            colorIndex: 0)
        let paul = Speaker(
            id: 2, recordingId: 5, engineLabel: "S2", displayName: "Paul", isNamed: true,
            colorIndex: 1)
        let texts = [
            "Bonjour et bienvenue dans cette émission consacrée aux finances locales.",
            "Nous parlerons du budget de la commune et des travaux prévus cette année.",
            "Merci de m'accueillir, je suis ravi d'être parmi vous ce matin.",
        ]
        let speakers: [Int64] = [1, 1, 2]
        var segments: [Segment] = []
        var words: [Int64: [Word]] = [:]
        var clock = 0.0
        for (index, text) in texts.enumerated() {
            let id = Int64(100 + index)
            let start = clock
            var list: [Word] = []
            for (order, token) in text.split(separator: " ").map(String.init).enumerated() {
                list.append(
                    Word(
                        segmentId: id, start: clock, end: clock + 0.3, text: token,
                        orderIndex: order))
                clock += 0.35
            }
            segments.append(
                Segment(
                    id: id, recordingId: 5, speakerId: speakers[index], start: start, end: clock,
                    text: text, orderIndex: index))
            if withWords { words[id] = list }
            clock += 0.5
        }
        return TranscriptDocument(
            recording: recording, speakers: [marie, paul], segments: segments, words: words)
    }

    private func label(_ name: String) -> String {
        String(
            format: NSLocalizedString(
                "export.speakerPrefix", bundle: CoreResources.bundle, value: "%@: ", comment: ""),
            name)
    }

    /// Lignes affichées d'un SRT : tout ce qui suit le numéro et la ligne d'horodatage.
    private func displayedLines(ofSRT srt: String) -> [[String]] {
        srt.components(separatedBy: "\n\n").compactMap { block in
            let lines = block.components(separatedBy: "\n")
            guard lines.count > 2 else { return nil }
            return Array(lines.dropFirst(2))
        }
    }

    // MARK: - D7-08 · largeur des lignes de sous-titres

    func testSrtLinesStayWithinTheChosenLengthWithTheSpeakerName() throws {
        var document = makeConversation(withWords: true)
        document.speakers[0].displayName = "Marie-Christine Dupont"
        let srt = try text(document, .srt)
        let blocks = displayedLines(ofSRT: srt)
        XCTAssertFalse(blocks.isEmpty)
        for block in blocks {
            XCTAssertLessThanOrEqual(block.count, ExportOptions.default.maxLines, "\(block)")
            for line in block {
                // Avant correction, « - Marie-Christine Dupont: » s'ajoutait à une ligne déjà
                // coupée à 42 caractères.
                XCTAssertLessThanOrEqual(
                    line.count, ExportOptions.default.maxLineLength, line.debugDescription)
            }
        }
        XCTAssertTrue(srt.contains("- \(label("Marie-Christine Dupont"))"), srt)
    }

    func testSrtLinesStayWithinTheChosenLengthWithoutTimedWords() throws {
        var document = makeConversation(withWords: false)
        document.speakers[1].displayName = "Paul-Henri Martin"
        var options = ExportOptions.default
        options.maxLineLength = 32
        let srt = String(
            decoding: try TranscriptExporter.render(document, format: .srt, options: options),
            as: UTF8.self)
        for block in displayedLines(ofSRT: srt) {
            for line in block {
                XCTAssertLessThanOrEqual(line.count, 32, line.debugDescription)
            }
        }
    }

    func testSrtPutsAVeryLongSpeakerNameOnItsOwnLine() throws {
        var document = makeConversation(withWords: true)
        document.speakers[0].displayName = "Jean-Christophe de La Rochefoucauld"
        let srt = try text(document, .srt)
        let prefix = "- \(label("Jean-Christophe de La Rochefoucauld"))"
            .trimmingCharacters(in: .whitespaces)
        let blocks = displayedLines(ofSRT: srt).filter { $0.first == prefix }
        XCTAssertFalse(blocks.isEmpty, srt)
        for block in blocks {
            XCTAssertLessThanOrEqual(block.count, ExportOptions.default.maxLines, "\(block)")
            for line in block.dropFirst() {
                XCTAssertLessThanOrEqual(line.count, ExportOptions.default.maxLineLength, line)
            }
        }
    }

    func testVttLinesStayWithinTheChosenLength() throws {
        let vtt = try text(makeConversation(withWords: true), .vtt)
        for block in vtt.components(separatedBy: "\n\n").dropFirst() {
            for line in block.components(separatedBy: "\n").dropFirst(2) {
                let shown = line.replacingOccurrences(
                    of: "^<v [^>]*>", with: "", options: .regularExpression)
                XCTAssertLessThanOrEqual(shown.count, ExportOptions.default.maxLineLength, line)
            }
        }
    }

    // MARK: - D7-09 · style de paragraphe du PDF

    func testPdfParagraphStyleKeepsItsThreeSpacings() {
        let style = PdfExporter.paragraphStyle(spacingBefore: 10, spacingAfter: 6)
        var before: CGFloat = -1
        var after: CGFloat = -1
        var lineSpacing: CGFloat = -1
        let size = MemoryLayout<CGFloat>.size
        XCTAssertTrue(
            CTParagraphStyleGetValueForSpecifier(style, .paragraphSpacingBefore, size, &before))
        XCTAssertTrue(CTParagraphStyleGetValueForSpecifier(style, .paragraphSpacing, size, &after))
        XCTAssertTrue(
            CTParagraphStyleGetValueForSpecifier(style, .lineSpacingAdjustment, size, &lineSpacing))
        XCTAssertEqual(before, 10)
        XCTAssertEqual(after, 6)
        XCTAssertEqual(lineSpacing, 2)
    }

    // MARK: - D7-17 · pied de page du PDF

    func testPdfFooterIsPrintedAtTheBottomOfThePage() throws {
        let data = try TranscriptExporter.render(makeConversation(), format: .pdf)
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        let page = try XCTUnwrap(pdf.page(at: 0))
        let height = page.bounds(for: .mediaBox).height
        // Le titre s'imprime deux fois : en tête du document et dans le pied de page.
        let occurrences = pdf.findString("Zéphyr", withOptions: [])
        XCTAssertEqual(occurrences.count, 2)
        let lowest = try XCTUnwrap(occurrences.map { $0.bounds(for: page).midY }.min())
        XCTAssertLessThan(lowest, height / 8, "le pied de page doit se trouver en bas de page")
    }

    // MARK: - D7-10 · date de l'enregistrement

    func testMeetingMinutesAreDatedFromTheRecordingNotTheImport() throws {
        let document = makeConversation()
        let template = try XCTUnwrap(
            TemplateExporter.builtins.first { $0.id == "builtin.compteRendu" })
        let output = TemplateExporter.render(template, document: document, locale: posix)

        let formatter = TranscriptExporter.dateFormatter(locale: posix)
        let recorded = formatter.string(from: try XCTUnwrap(document.recording.recordedAt))
        let imported = formatter.string(from: document.recording.importedAt)
        XCTAssertNotEqual(recorded, imported)
        XCTAssertTrue(output.contains(recorded), output)
        XCTAssertFalse(output.contains(imported), output)
    }

    func testMarkdownHeaderGivesTheRecordingDate() throws {
        let document = makeConversation()
        var options = ExportOptions.default
        options.locale = posix
        let markdown = String(
            decoding: try TranscriptExporter.render(document, format: .markdown, options: options),
            as: UTF8.self)
        let formatter = TranscriptExporter.dateFormatter(locale: posix)
        let recorded = formatter.string(from: try XCTUnwrap(document.recording.recordedAt))
        let expected = String(
            format: NSLocalizedString(
                "export.meta.recordedOn", bundle: CoreResources.bundle, value: "Recorded on %@",
                comment: ""), recorded)
        XCTAssertTrue(markdown.contains(expected), markdown)
        XCTAssertFalse(markdown.contains(formatter.string(from: document.recording.importedAt)))
    }

    func testJsonExportCarriesTheIdentifierAndTheRecordingDate() throws {
        let data = try TranscriptExporter.render(makeConversation(), format: .json)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["id"] as? Int, 5)
        let recordedAt = try XCTUnwrap(object["recordedAt"] as? String)
        XCTAssertEqual(
            ISO8601DateFormatter().date(from: recordedAt),
            Date(timeIntervalSince1970: 1_788_134_400))
        XCTAssertNotNil(object["importedAt"])
    }

    // MARK: - D11-25 · une seule langue dans l'en-tête

    func testHeaderDateAndLanguageFollowTheExportLocale() throws {
        let document = makeConversation()
        var english = ExportOptions.default
        english.locale = posix
        let markdown = String(
            decoding: try TranscriptExporter.render(document, format: .markdown, options: english),
            as: UTF8.self)
        XCTAssertTrue(markdown.contains("French"), markdown)
        XCTAssertFalse(markdown.contains("Français"), markdown)
        XCTAssertFalse(markdown.contains("août"), markdown)

        var french = ExportOptions.default
        french.locale = Locale(identifier: "fr_FR")
        let localized = String(
            decoding: try TranscriptExporter.render(document, format: .markdown, options: french),
            as: UTF8.self)
        XCTAssertTrue(localized.contains("Français"), localized)
        XCTAssertTrue(DocxExporter.body(document, options: english).contains("French"))
    }

    // MARK: - D7-11 · un paragraphe par tour de parole

    func testOneParagraphPerTurnJoinsConsecutiveSegmentsOfTheSameSpeaker() throws {
        let document = makeConversation()
        let joined = "\(document.segments[0].text) \(document.segments[1].text)"
        let lines = try text(document, .txt).components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 2, "\(lines)")
        XCTAssertEqual(lines[0], "[00:00] \(label("Marie"))\(joined)")
        let third = TranscriptExporter.timecode(
            document.segments[2].start, includeMilliseconds: false)
        XCTAssertTrue(lines[1].hasPrefix("[\(third)] \(label("Paul"))"), lines[1])

        let markdown = try text(document, .markdown)
        XCTAssertEqual(markdown.components(separatedBy: "**Marie**").count - 1, 1, markdown)
        XCTAssertTrue(markdown.contains(joined), markdown)

        let body = DocxExporter.body(document, options: .default)
        XCTAssertEqual(body.components(separatedBy: ">Marie  (").count - 1, 1, body)

        let pdfText = PdfExporter.attributedTranscript(document, options: .default).string
        XCTAssertTrue(pdfText.contains(joined), pdfText)
    }

    func testUncheckingParagraphPerTurnGivesEachSegmentItsOwnSpeakerAndTimecode() throws {
        let document = makeConversation()
        var options = ExportOptions.default
        options.groupBySpeaker = false

        let lines = String(
            decoding: try TranscriptExporter.render(document, format: .txt, options: options),
            as: UTF8.self
        ).components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 3, "\(lines)")
        let second = TranscriptExporter.timecode(
            document.segments[1].start, includeMilliseconds: false)
        XCTAssertEqual(lines[1], "[\(second)] \(label("Marie"))\(document.segments[1].text)")

        let markdown = String(
            decoding: try TranscriptExporter.render(document, format: .markdown, options: options),
            as: UTF8.self)
        XCTAssertEqual(markdown.components(separatedBy: "**Marie**").count - 1, 2, markdown)

        let body = DocxExporter.body(document, options: options)
        XCTAssertEqual(body.components(separatedBy: ">Marie  (").count - 1, 2, body)
    }

    /// Chaque format honore exactement les réglages qu'il déclare : ceux qu'il annonce
    /// changent le fichier, les autres le laissent identique. C'est ce qui permet à la
    /// feuille d'export de griser une bascule sans mentir.
    func testEveryFormatHonoursExactlyTheOptionsItDeclares() throws {
        let document = makeConversation(withWords: true)

        func output(_ format: ExportFormat, _ options: ExportOptions) throws -> Data {
            // Le PDF porte sa date de création : on compare le texte composé, pas les octets.
            if format == .pdf {
                return Data(
                    PdfExporter.attributedTranscript(document, options: options).string.utf8)
            }
            return try TranscriptExporter.render(document, format: format, options: options)
        }

        for format in ExportFormat.allCases {
            let reference = try output(format, .default)
            for option in ExportOption.allCases {
                var changed = ExportOptions.default
                switch option {
                case .speakers: changed.includeSpeakers = false
                case .timecodes: changed.includeTimecodes = false
                case .paragraphPerTurn: changed.groupBySpeaker = false
                case .subtitleLayout: changed.maxLineLength = 20
                }
                let differs = try output(format, changed) != reference
                XCTAssertEqual(
                    differs, format.adjustableOptions.contains(option),
                    "\(format.rawValue) / \(option.rawValue)")
            }
        }
    }

    // MARK: - D7-12 · export par lot et fichiers déjà présents

    func testBatchExportKeepsAForeignFileThatHasTheSameName() throws {
        let directory = makeDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let foreign = directory.appendingPathComponent("Bilan.txt")
        try "Notes écrites à la main".write(to: foreign, atomically: true, encoding: .utf8)

        let urls = try TranscriptExporter.exportBatch(
            [makeDocument(title: "Bilan")], format: .txt, to: directory)

        XCTAssertEqual(urls.map(\.lastPathComponent), ["Bilan (2).txt"])
        XCTAssertEqual(try String(contentsOf: foreign, encoding: .utf8), "Notes écrites à la main")
    }

    func testBatchExportReplacesExistingFilesOnlyWhenAsked() throws {
        let directory = makeDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let existing = directory.appendingPathComponent("bilan.TXT")
        try "ancien".write(to: existing, atomically: true, encoding: .utf8)
        let documents = [makeDocument(title: "Bilan"), makeDocument(title: "Bilan")]

        XCTAssertEqual(
            TranscriptExporter.existingFiles(for: documents, format: .txt, in: directory)
                .map(\.lastPathComponent), ["Bilan.txt"])

        let urls = try TranscriptExporter.exportBatch(
            documents, format: .txt, to: directory, existingFiles: .replace)
        // Deux homonymes du lot restent distincts même en remplaçant ce qui existait.
        XCTAssertEqual(urls.map(\.lastPathComponent), ["Bilan.txt", "Bilan (2).txt"])
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 2)
        XCTAssertNotEqual(try String(contentsOf: urls[0], encoding: .utf8), "ancien")
    }

    // MARK: - D7-15 · marqueurs importables par Premiere Pro

    func testPremiereMarkersAreAFinalCut7SequenceWithOneMarkerPerSegment() throws {
        let document = makeConversation()
        let data = try TranscriptExporter.render(document, format: .premiereMarkers)
        XCTAssertEqual(ExportFormat.premiereMarkers.fileExtension, "xml")
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("<!DOCTYPE xmeml>"))

        let xml = try XMLDocument(data: data)
        XCTAssertEqual(xml.rootElement()?.name, "xmeml")
        let markers = try xml.nodes(forXPath: "/xmeml/sequence/marker")
        XCTAssertEqual(markers.count, document.segments.count)

        func value(_ path: String, in node: XMLNode) throws -> String? {
            try node.nodes(forXPath: path).first?.stringValue
        }
        let first = try XCTUnwrap(markers.first)
        XCTAssertEqual(try value("name", in: first), "Marie")
        XCTAssertEqual(try value("comment", in: first), document.segments[0].text)
        XCTAssertEqual(try value("in", in: first), "0")
        let expectedOut = Int((document.segments[0].end * 25).rounded())
        XCTAssertEqual(try value("out", in: first), String(expectedOut))
        // La séquence porte le média, piste image comprise pour une vidéo : les marqueurs
        // se lisent alignés sur l'audio.
        XCTAssertEqual(try xml.nodes(forXPath: "//clipitem").count, 2)
    }

    func testPremiereMarkersPointAtTheSourceFileEvenWithSpecialCharacters() throws {
        let document = makeConversation()
        let xml = try XMLDocument(
            data: try TranscriptExporter.render(document, format: .premiereMarkers))
        let pathURL = try XCTUnwrap(try xml.nodes(forXPath: "//file/pathurl").first?.stringValue)
        XCTAssertTrue(pathURL.hasPrefix("file://localhost/"), pathURL)
        XCTAssertEqual(URL(string: pathURL)?.path, document.recording.sourcePath)
    }

    func testExportedXMLDropsTheControlCharactersThatXMLForbids() throws {
        var document = makeConversation()
        document.segments[0].text = "Bonjour\u{0007} à\u{0001} tous"
        for format in [ExportFormat.premiereMarkers, .fcpxml] {
            XCTAssertNoThrow(
                try XMLDocument(data: try TranscriptExporter.render(document, format: format)),
                format.rawValue)
        }
        XCTAssertNoThrow(
            try XMLDocument(xmlString: DocxExporter.body(document, options: .default)))
    }

    // MARK: - D7-05 · gabarits de l'utilisateur

    private func makeWorkspaceWithTemplates(_ files: [String: Data]) throws -> Workspace {
        let workspace = Workspace(root: makeDirectory())
        let folder = try TemplateExporter.prepareTemplatesDirectory(in: workspace)
        for (name, data) in files {
            try data.write(to: folder.appendingPathComponent(name))
        }
        return workspace
    }

    private var binaryBytes: Data { Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x80, 0x81]) }

    func testUserTemplatesAreReadFromTheTemplatesFolderOfTheWorkspace() throws {
        let workspace = try makeWorkspaceWithTemplates([
            "Compte rendu client.md": Data(
                "# {{title}}\n{{#segments}}{{speaker}} : {{text}}\n{{/segments}}".utf8),
            "Brut": Data("{{fullText}}".utf8),
            ".DS_Store": Data([0, 1, 2]),
            "image.png": binaryBytes,
        ])
        try FileManager.default.createDirectory(
            at: workspace.templatesDirectory.appendingPathComponent("Archives"),
            withIntermediateDirectories: true)

        let user = TemplateExporter.userTemplates(in: workspace)
        XCTAssertEqual(user.map(\.name), ["Brut", "Compte rendu client"])
        XCTAssertEqual(user.map(\.fileExtension), ["txt", "md"])
        XCTAssertEqual(user.map(\.id), ["user.Brut", "user.Compte rendu client.md"])
        XCTAssertFalse(user.contains { $0.isBuiltin })
        XCTAssertEqual(
            TemplateExporter.availableTemplates(in: workspace).count,
            TemplateExporter.builtins.count + 2)

        let found = try XCTUnwrap(
            TemplateExporter.template(matching: "compte rendu CLIENT", in: workspace))
        let output = TemplateExporter.render(found, document: makeConversation())
        XCTAssertTrue(output.hasPrefix("# Comité Zéphyr\nMarie : Bonjour"), output)
        XCTAssertEqual(
            TemplateExporter.template(matching: "Compte rendu client.md", in: workspace)?.id,
            found.id)
        XCTAssertEqual(
            TemplateExporter.template(matching: "builtin.verbatim", in: workspace)?.id,
            "builtin.verbatim")
        XCTAssertNil(TemplateExporter.template(matching: "inexistant", in: workspace))
    }

    func testATemplateThatIsNotTextIsRefusedWithItsName() throws {
        let workspace = try makeWorkspaceWithTemplates(["image.png": binaryBytes])
        XCTAssertThrowsError(
            try TemplateExporter.template(
                at: workspace.templatesDirectory.appendingPathComponent("image.png"))
        ) { error in
            XCTAssertTrue(error.localizedDescription.contains("image.png"), "\(error)")
        }
    }

    func testBatchExportWithAUserTemplateUsesItsExtension() throws {
        let workspace = try makeWorkspaceWithTemplates([
            "Fiche.csv": Data("{{title}};{{duration}}".utf8)
        ])
        let template = try XCTUnwrap(TemplateExporter.userTemplates(in: workspace).first)
        let urls = try TranscriptExporter.exportBatch(
            [makeConversation()], format: .txt, to: makeDirectory(), template: template)
        XCTAssertEqual(urls.map(\.lastPathComponent), ["Comité Zéphyr.csv"])
        XCTAssertEqual(try String(contentsOf: urls[0], encoding: .utf8), "Comité Zéphyr;00:30")
    }

    func testTemplateExpandsEveryOccurrenceOfABlock() {
        let template = TemplateExporter.Template(
            name: "Double", fileExtension: "txt",
            content:
                "{{#speakers}}- {{name}}\n{{/speakers}}--\n{{#speakers}}* {{name}}\n{{/speakers}}")
        let output = TemplateExporter.render(template, document: makeConversation())
        XCTAssertEqual(output, "- Marie\n- Paul\n--\n* Marie\n* Paul\n")
    }

    func testTemplateNeverReinterpretsTheTextItInserts() {
        var document = makeConversation()
        document.segments[0].text = "Voir {{title}} et {{#speakers}}"
        let template = TemplateExporter.Template(
            name: "Texte", fileExtension: "txt",
            content: "{{#segments}}{{text}}|{{/segments}}{{titre}}")
        let output = TemplateExporter.render(template, document: document)
        XCTAssertTrue(output.hasPrefix("Voir {{title}} et {{#speakers}}|"), output)
        // Une variable mal orthographiée reste visible au lieu de disparaître.
        XCTAssertTrue(output.hasSuffix("{{titre}}"), output)
    }

    func testEveryDocumentedVariableIsReplaced() {
        var document = makeConversation()
        document.summary = "Résumé"
        document.recording.notes = "Note"
        document.recording.asrModel = "parakeet-tdt-0.6b-v3"
        let variables = TemplateExporter.variables
        func markers(_ scope: TemplateExporter.Variable.Scope) -> String {
            variables.filter { $0.scope == scope }.map(\.marker).joined(separator: "|")
        }
        let content = """
            \(markers(.document))
            {{#segments}}\(markers(.segments))
            {{/segments}}{{#speakers}}\(markers(.speakers))
            {{/speakers}}
            """
        let output = TemplateExporter.render(
            TemplateExporter.Template(name: "Tout", fileExtension: "txt", content: content),
            document: document)
        XCTAssertFalse(output.contains("{{"), output)
        XCTAssertTrue(variables.allSatisfy { !$0.summary.isEmpty })
        XCTAssertEqual(Set(variables.map(\.id)).count, variables.count)
    }
}
