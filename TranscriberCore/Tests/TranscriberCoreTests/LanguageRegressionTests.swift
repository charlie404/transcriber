import AVFoundation
import Foundation
import XCTest

@testable import TranscriberCore

/// Langue des transcriptions : détection, consigne transmise au moteur, langue retenue,
/// lexique et hésitations.
///
/// Les phrases étrangères viennent du corpus FLEURS (Google, CC BY 4.0).
final class LanguageRegressionTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("language-regression-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    // MARK: - G3-04 · détection automatique

    func testRecognizesTheFiveLanguagesTheSystemIgnores() {
        let samples: [(String, String)] = [
            ("et", "Tagasivoolu hoovuste puhul põrkab veevool rannast tagasi, tihtipeale karist või millestki sarnasest."),
            ("et", "Saarestik asub poolsaarest 120 km põhjapool. Suurim on Kuningas George’i saar, asulaga Villa Las Estrellas."),
            ("lv", "Tas mums ir devis vilcienus, automašīnas un daudzus citus transportlīdzekļus."),
            ("lv", "Viņš nosauca baumas par \"politiskām pļāpām un muļķībām\"."),
            ("lt", "Nuo Asunsjono įkūrimo 1537 metais Paragvajui pavyko išsaugoti savo vietinį charakterį ir tapatybę."),
            ("lt", "20 procentų vandens, iš planetos upių tekančio į vandenynus, išteka iš Amazonės."),
            ("mt", "Ħafna teleskopji moderni ta’ riċerka huma faċilitajiet enormi f’żoni remoti b’kundizzjonijiet atmosferiċi favorevoli."),
            ("mt", "Matul is-sittinijiet, Brzezinski ħadem għal John F. Kennedy bħala l-konsulent tiegħu u mbagħad għall-amministrazzjoni ta' Lyndon B. Johnson."),
            ("sl", "Rastline ustvarjajo kisik, ki ga ljudje dihajo, in sprejemajo ogljikov dioksid, ki ga ljudje iztisnejo iz pljuč (oziroma izdihnejo)."),
            ("sl", "To je pomemben način ločevanja nekaterih glagolov in predmetov."),
        ]
        for (code, text) in samples {
            XCTAssertEqual(
                LanguageDetector.detect(in: text), code,
                "rangée ailleurs, la langue faisait rédiger le résumé dans une autre langue : \(text)")
        }
    }

    func testRussianWithTransliteratedNamesStaysRussian() {
        for text in [
            "энергия кундалини энергия просветления в кундалини-йоге пробуждается через позы йоги дыхательные упражнения мантры и визуализации",
            "лаккха сингх исполнил чхаппан бхог бхаджан певец раджу кханделвал пел вместе с ним",
            "джанкарло физикелла потерял контроль над управлением своим автомобилем и завершил гонку вскоре после старта",
        ] {
            XCTAssertEqual(LanguageDetector.detect(in: text), "ru", "classé kazakh avec une certitude de 1,00 : \(text)")
        }
    }

    func testLanguagesTheSystemKnowsAreStillRecognized() {
        let samples: [(String, String)] = [
            ("fr", "L'accident a eu lieu en terrain montagneux, et il semblerait que cela ait été causé par un incendie."),
            ("en", "The accident took place in mountainous terrain and appears to have been caused by a fire."),
            ("cs", "kůra je silná přibližně 70 km na přivrácené straně a okolo 100 km na odvrácené straně"),
            ("da", "nordmarianernes beredskabskontor meddelte at der ikke var rapporteret om skader i nationen"),
            ("de", "wenn sie den film das vermächtnis der tempelritter gesehen haben denken sie vielleicht dass auf die rückseite eine schatzkarte gezeichnet wurde"),
            ("el", "κάποια άτομα έχουν μη σταθερούς πυρήνες και αυτό τα οδηγεί στη διάσπαση αν τους ασκηθεί μικρή πίεση"),
            ("fi", "rolando mendoza ampui matkailijoita päin m16-kiväärillä"),
            ("fi", "saaristoissa ja järvillä et välttämättä tarvitse purren kokoista venettä"),
            ("hu", "huszadik századi kutatás kimutatta hogy a genetikai változatosságnak két variációja van rejtett és kifejezett"),
            ("nl", "bij een verkeersstroom wordt gekeken naar de bewegingen van individuele bestuurders en voertuigen tussen twee punten"),
            ("pl", "zgodnie z oświadczeniem biura gubernatora wśród rannych było dziewiętnastu policjantów"),
            ("pt", "giancarlo fisichella perdeu o controle do carro e acabou a corrida logo após a largada"),
            ("ro", "compoziția acestor cristale se potrivește cu a celor întâlnite în urina animalelor de companie afectate"),
            ("sv", "enligt guvernörsstaben var nitton av de skadade poliser"),
            ("bg", "В метрото редовните съобщения се правят само на каталонски, но автоматизираната система обявява прекъсвания."),
            ("hr", "Prizori se prikazuju na piramidama, a razne piramide su osvijetljene."),
            ("hr", "Znanstvenike zanima kako nastaju planeti, osobito kako je nastala Zemlja, s kojom su se kometi davno sudarali."),
            ("sk", "MS je ochorenie, ktoré postihuje centrálnu nervovú sústavu, ktorú tvorí mozog, miecha a očný nerv."),
            ("uk", "Комісія стала відповіддю Мартеллі на масштабні протести проти режиму, які розпочались у жовтні."),
        ]
        for (code, text) in samples {
            XCTAssertEqual(LanguageDetector.detect(in: text), code, text)
        }
    }

    func testRepairStaysAwayFromLanguagesTheSystemCannotVerify() async throws {
        let audio = scratch.appendingPathComponent("audio.wav")
        try writeTone(seconds: 12, to: audio)
        let text = "Nuo Asunsjono įkūrimo 1537 metais Paragvajui pavyko išsaugoti savo vietinį charakterį ir tapatybę"
        let words = text.split(separator: " ").enumerated().map { index, piece in
            TranscribedWord(text: String(piece), start: Double(index) * 0.5, end: Double(index) * 0.5 + 0.4)
        }
        let segment = TranscriptMerger.MergedSegment(
            speakerLabel: "S1", start: 0, end: words.last!.end, text: text, words: words,
            averageConfidence: 1, speakerQuality: 1)
        let engine = ScriptedTranscriptionEngine(excerptResponses: ["The two blocks posed one on the other"])
        let result = try await LanguageRepair.repair(
            segments: [segment], audioURL: audio, engine: engine, expectedLanguage: "lt")

        XCTAssertEqual(result.segments, [segment], "la reprise abîmait un texte lituanien juste")
        XCTAssertNotNil(result.outcome.abandonedReason)
    }

    // MARK: - G3-02 · consigne transmise au décodeur

    func testImposedFrenchStillReachesTheFileDecoder() {
        // La liste de blocage que l'indice active protège la parole spontanée de la bascule
        // vers l'anglais ; la retirer n'a été mesuré que sur de la lecture.
        XCTAssertEqual(
            ParakeetEngine.fileDecoderHint(for: "fr")?.rawValue, "fr",
            "le français imposé n'atteignait plus le décodeur, sans mesure sur un enregistrement spontané")
        XCTAssertEqual(ParakeetEngine.fileDecoderHint(for: "ru")?.rawValue, "ru")
        XCTAssertEqual(ParakeetEngine.fileDecoderHint(for: "pl")?.rawValue, "pl")
        XCTAssertNil(ParakeetEngine.fileDecoderHint(for: nil))
        XCTAssertEqual(ParakeetEngine.excerptDecoderHint(for: "fr")?.rawValue, "fr")
    }

    // MARK: - G3-03 · un retraitement en automatique redétecte la langue

    func testAutomaticModeLetsTheEngineDetectTheLanguageOnEveryPass() async throws {
        let (store, workspace, id) = try makeRecording()
        let engine = C2LanguageRecordingEngine(
            output: TranscriptionOutput(
                text: "bonjour tout le monde", words: makeWords("bonjour tout le monde", from: 0.5),
                language: "fr"))
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace, transcriptionEngine: engine,
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: 6)]))
        var options = ProcessingOptions.default
        options.identifySpeakers = false
        options.languageRepair = LanguageRepair.Options(isEnabled: false)

        try await pipeline.process(recordingId: id, options: options) { _ in }
        try await pipeline.process(recordingId: id, options: options) { _ in }
        let received = await engine.receivedLanguages
        XCTAssertEqual(
            received, [nil, nil],
            "le second passage recevait la langue du premier, avec l'effet d'une langue imposée")

        options.language = "fr"
        try await pipeline.process(recordingId: id, options: options) { _ in }
        let forced = await engine.receivedLanguages
        XCTAssertEqual(forced.last, "fr")
    }

    // MARK: - D3-13 · la langue retenue est celle qui domine

    func testRecordedLanguageIsTheDominantOneRatherThanTheOpening() async throws {
        let (store, workspace, id) = try makeRecording(seconds: 60)
        var time = 0.3
        var all: [TranscribedWord] = []
        func say(_ sentence: String) {
            for piece in sentence.split(separator: " ") {
                all.append(TranscribedWord(text: String(piece), start: time, end: time + 0.3))
                time += 0.35
            }
            time += 1.5
        }
        say("Welcome to the show uh and thank you all for joining us tonight.")
        for _ in 0..<5 {
            say("Nous avons euh beaucoup travaillé sur ce projet pendant toute l'année dernière.")
            say("Les résultats sont encourageants et l'équipe est prête pour la suite du programme.")
        }
        let pipeline = TranscriptionPipeline(
            store: store, workspace: workspace,
            transcriptionEngine: C2LanguageRecordingEngine(
                output: TranscriptionOutput(text: "", words: all, language: "en")),
            diarizationEngine: ScriptedDiarizationEngine(
                segments: [DiarizedSegment(speakerLabel: "S1", start: 0, end: time)]))
        var options = ProcessingOptions.default
        options.identifySpeakers = false
        options.languageRepair = LanguageRepair.Options(isEnabled: false)
        options.postProcessing = TextPostProcessor.Options(removeFillers: true)
        try await pipeline.process(recordingId: id, options: options) { _ in }

        let document = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(
            document.recording.language, "fr",
            "un générique anglais faisait classer anglaise une émission française")
        XCTAssertFalse(
            document.segments.contains { $0.text.contains("euh") },
            "les hésitations retirées doivent être celles de la langue du document")
    }

    // MARK: - D3-06 · le lexique ne réécrit pas les mots courants

    func testLexiconLeavesCommonWordsThatResembleItsNames() async {
        let options = TextPostProcessor.Options(
            lexicon: ["Anne", "Marie", "Martin", "Lyon", "Claire", "Orange", "Léa", "Luc", "Pierre"])
        let sentence = "cette année le marié est venu ce matin voir le lion clair les oranges lui et la pierre"
        let words = sentence.split(separator: " ").enumerated().map { index, piece in
            TranscribedWord(text: String(piece), start: Double(index), end: Double(index) + 0.5)
        }
        let result = await TextPostProcessor.apply(options, to: words, language: "fr")
        XCTAssertEqual(
            result.map(\.text).joined(separator: " "), sentence,
            "« cette année » devenait « cette Anne », « ce matin » « ce Martin »")
    }

    func testLexiconStillRestoresMisheardNames() async {
        let options = TextPostProcessor.Options(lexicon: ["Kubernetes", "Bertrand", "Léa"])
        let words = ["Kubernetis", "Bertrant,", "Lea"].enumerated().map { index, text in
            TranscribedWord(text: text, start: Double(index), end: Double(index) + 0.5)
        }
        let result = await TextPostProcessor.apply(options, to: words, language: "fr")
        XCTAssertEqual(result.map(\.text), ["Kubernetes", "Bertrand,", "Léa"])
    }

    func testLexiconCorrectsTwoLettersOffASevenLetterName() async {
        XCTAssertEqual(
            TextPostProcessor.closestLexiconEntry(for: "Sarkosi", in: ["Sarkozy"], isKnownWord: { _ in false }),
            "Sarkozy", "un nom de sept lettres entendu avec deux erreurs n'était plus corrigé")
        let words = [TranscribedWord(text: "Sarkosi.", start: 0, end: 0.5)]
        let result = await TextPostProcessor.apply(
            TextPostProcessor.Options(lexicon: ["Sarkozy"]), to: words, language: "fr")
        XCTAssertEqual(result.map(\.text), ["Sarkozy."])
    }

    func testLexiconWithoutTranscriptLanguageLeavesWordsAlone() async {
        // La langue de l'interface n'a rien à dire de celle du fichier : sans langue établie,
        // aucun dictionnaire n'arbitre, et aucun mot n'est ramené vers une entrée.
        let options = TextPostProcessor.Options(lexicon: ["Martin", "Kubernetes"])
        let words = ["matin", "kubernets"].enumerated().map { index, text in
            TranscribedWord(text: text, start: Double(index), end: Double(index) + 0.5)
        }
        let result = await TextPostProcessor.apply(options, to: words, language: nil)
        XCTAssertEqual(
            result.map(\.text), ["matin", "kubernets"],
            "sans langue de transcription, le dictionnaire de l'interface arbitrait")
        let known = await LanguageDictionary.knownWords(among: ["kubernets"], language: nil)
        XCTAssertEqual(known, ["kubernets"])
    }

    func testDictionaryQueriesCoverEveryWordTheCorrectionAsksAbout() {
        let options = TextPostProcessor.Options(lexicon: ["Martin", "Pierre", "Léa"])
        let words = ["ce", "matin", "pierre", "Pierre", "les", "Kubernetis"].map {
            TranscribedWord(text: $0, start: 0, end: 0.5)
        }
        let queries = TextPostProcessor.dictionaryQueries(options, in: words)
        // Ni « Pierre » déjà juste, ni « les » proche d'une entrée trop courte, ni un mot sans
        // entrée voisine : seuls les mots que la correction pourrait réécrire.
        XCTAssertEqual(queries, ["matin", "pierre"])
        var asked: Set<String> = []
        _ = TextPostProcessor.apply(
            options, to: words, language: "fr", isKnownWord: { asked.insert($0); return true })
        XCTAssertTrue(asked.isSubset(of: queries))
    }

    func testLexiconNeverPullsAKnownWordTowardsAnEntry() {
        let known: (String) -> Bool = { ["année", "matin", "pierre", "les"].contains($0.lowercased()) }
        XCTAssertNil(TextPostProcessor.closestLexiconEntry(for: "année", in: ["Anne"], isKnownWord: known))
        XCTAssertNil(TextPostProcessor.closestLexiconEntry(for: "matin", in: ["Martin"], isKnownWord: known))
        XCTAssertNil(TextPostProcessor.closestLexiconEntry(for: "pierre", in: ["Pierre"], isKnownWord: known))
        XCTAssertEqual(
            TextPostProcessor.closestLexiconEntry(for: "Pierre", in: ["PIERRE"], isKnownWord: known), "PIERRE",
            "un nom écrit avec sa majuscule suit la graphie du lexique")
        // Une entrée courte ne sert qu'à l'égalité, jamais à une correction approchée.
        XCTAssertNil(TextPostProcessor.closestLexiconEntry(for: "lez", in: ["Léa"], isKnownWord: { _ in false }))
    }

    // MARK: - D3-19 · les hésitations françaises gardent « bref »

    func testFrenchFillersKeepTheAdjectiveBref() {
        let options = TextPostProcessor.Options(removeFillers: true)
        let words = ["un", "bref", "échange", "euh", "voilà"].enumerated().map { index, text in
            TranscribedWord(text: text, start: Double(index), end: Double(index) + 0.5)
        }
        XCTAssertEqual(
            TextPostProcessor.apply(options, to: words, language: "fr").map(\.text),
            ["un", "bref", "échange", "voilà"], "« un bref échange » devenait « un échange »")
        XCTAssertFalse(TextPostProcessor.Options.frenchFillers.contains { $0.contains(" ") })
    }

    // MARK: - G3-08 · marge de silence autour d'un audio court

    func testShortAudioIsPaddedAndItsTimesBroughtBack() {
        XCTAssertTrue(ParakeetEngine.needsPadding(sampleCount: 3 * 16000))
        XCTAssertFalse(
            ParakeetEngine.needsPadding(sampleCount: 14 * 16000),
            "au-delà d'une fenêtre du modèle, la marge provoquerait un découpage")
        XCTAssertEqual(ParakeetEngine.padded([Float](repeating: 1, count: 100)).count, 100 + 32000)
        let words = [
            TranscribedWord(text: "a", start: 0.4, end: 0.9),
            TranscribedWord(text: "b", start: 1.5, end: 2.0),
            TranscribedWord(text: "c", start: 4.2, end: 4.8),
        ]
        let unpadded = ParakeetEngine.unpadded(words, duration: 3)
        XCTAssertEqual(unpadded.map(\.start), [0, 0.5, 3])
        XCTAssertEqual(unpadded[1].end, 1.0, accuracy: 0.0001)
        XCTAssertTrue(unpadded.allSatisfy { $0.end <= 3 && $0.start <= $0.end })
    }

    // MARK: - Outillage

    private func writeTone(seconds: Double, to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        let file = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(seconds * 16000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for index in 0..<Int(frames) {
            buffer.floatChannelData![0][index] = 0.05 * sin(Float(index) / 40)
        }
        try file.write(from: buffer)
    }

    private func makeWords(_ text: String, from start: Double) -> [TranscribedWord] {
        text.split(separator: " ").enumerated().map { index, piece in
            TranscribedWord(
                text: String(piece), start: start + Double(index) * 0.4,
                end: start + Double(index) * 0.4 + 0.35)
        }
    }

    private func makeRecording(seconds: Double = 6) throws -> (LibraryStore, Workspace, Int64) {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let workspace = Workspace(root: scratch.appendingPathComponent("workspace", isDirectory: true))
        try workspace.prepare()
        let audio = scratch.appendingPathComponent("source.wav")
        try writeTone(seconds: seconds, to: audio)
        let inserted = try store.insert(
            Recording(sourcePath: audio.path, title: "Émission", duration: seconds, fileFormat: "wav"))
        return (store, workspace, try XCTUnwrap(inserted.id))
    }
}
