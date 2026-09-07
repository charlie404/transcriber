import Foundation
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

    func testPremiereMarkersKeepOneRowWhenTextContainsNewline() throws {
        let document = makeDocument(
            texts: ["Bonjour à tous.\nOn commence.", "Passons\r\nau budget"])
        let lines = try text(document, .premiereMarkers).components(separatedBy: "\n")
        XCTAssertEqual(lines.count, document.segments.count + 1, "\(lines)")
        for line in lines {
            XCTAssertEqual(line.components(separatedBy: "\t").count, 6, line)
        }
        XCTAssertTrue(lines[1].contains("Bonjour à tous. On commence."), lines[1])
        // « \r\n » traité en premier, sinon la cellule porterait deux espaces.
        XCTAssertTrue(lines[2].contains("Passons au budget"), lines[2])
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
}
