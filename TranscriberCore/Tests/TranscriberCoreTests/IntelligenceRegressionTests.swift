import Foundation
import XCTest

@testable import TranscriberCore

/// Déduction des noms de locuteurs : ce qui protège l'utilisateur d'un modèle inventif.
///
/// Le modèle sur l'appareil est petit et propose volontiers un nom plausible qui n'a jamais
/// été prononcé. Les cas ci-dessous portent moins sur l'analyse de la réponse que sur les
/// refus : nom absent du texte, nom hors de la liste des participants, nom donné deux fois.
final class IntelligenceRegressionTests: XCTestCase {

    private func makeDocument() -> TranscriptDocument {
        let recording = Recording(id: 1, sourcePath: "/tmp/reunion.wav", title: "Réunion")
        let speakers = [
            Speaker(id: 10, recordingId: 1, engineLabel: "S1", displayName: "", colorIndex: 0),
            Speaker(id: 11, recordingId: 1, engineLabel: "S2", displayName: "", colorIndex: 1),
        ]
        let segments = [
            Segment(
                id: 100, recordingId: 1, speakerId: 10, start: 0, end: 3,
                text: "Bonjour, je suis Marie Dupont.", orderIndex: 0),
            Segment(
                id: 101, recordingId: 1, speakerId: 11, start: 3, end: 6,
                text: "Enchanté Marie, moi c'est Paul.", orderIndex: 1),
        ]
        return TranscriptDocument(
            recording: recording, speakers: speakers, segments: segments, words: [:])
    }

    /// Même entretien, avec la langue du fichier renseignée : c'est elle qui sert de repli
    /// quand la question est trop courte pour être reconnue.
    private func makeFrenchDocument() -> TranscriptDocument {
        var document = makeDocument()
        document.recording.language = "fr"
        return document
    }

    func testPromptUsesInvariantLabelsInsteadOfInterfaceNames() {
        let document = makeDocument()
        let labels = SpeakerNameInference.labels(for: document)
        let transcript = SpeakerNameInference.transcript(document, labels: labels)

        XCTAssertEqual(labels.map(\.label), ["SPEAKER_01", "SPEAKER_02"])
        XCTAssertTrue(transcript.hasPrefix("SPEAKER_01: Bonjour"))
        XCTAssertFalse(
            transcript.contains("Locuteur") || transcript.contains("Speaker 1"),
            "un nom affiché suit la langue de l'interface : l'analyse casserait en japonais")
    }

    func testParsesNamesDespiteMarkdownFullWidthColonsAndInvertedPairs() {
        let labels: Set<String> = ["SPEAKER_01", "SPEAKER_02", "SPEAKER_03"]
        let answer = """
            Here are the speakers:
            - **SPEAKER_01**: Marie Dupont
            SPEAKER_02：Paul
            Claire = SPEAKER_03
            """
        let parsed = SpeakerNameInference.parse(answer, labels: labels)
        XCTAssertEqual(parsed["SPEAKER_01"], "Marie Dupont")
        XCTAssertEqual(parsed["SPEAKER_02"], "Paul")
        XCTAssertEqual(
            parsed["SPEAKER_03"], "Claire", "le modèle inverse parfois la paire malgré la consigne")
    }

    func testDropsPlaceholderAnswersAndEchoedLabels() {
        XCTAssertNil(SpeakerNameInference.clean("UNKNOWN"))
        XCTAssertNil(SpeakerNameInference.clean("n/a"))
        XCTAssertNil(SpeakerNameInference.clean("SPEAKER_02"))
        XCTAssertNil(SpeakerNameInference.clean("   "))
        XCTAssertEqual(SpeakerNameInference.clean("**Marie Dupont**"), "**Marie Dupont**")
    }

    func testStripsRoleAndParenthesesFromNames() {
        XCTAssertEqual(SpeakerNameInference.clean("Marie Dupont (interviewer)"), "Marie Dupont")
        XCTAssertEqual(SpeakerNameInference.clean("Paul, journaliste"), "Paul")
        XCTAssertEqual(SpeakerNameInference.clean("\"Claire\""), "Claire")
    }

    func testRejectsNameThatWasNeverSaidInTheTranscript() {
        let document = makeDocument()
        let labels = SpeakerNameInference.labels(for: document)
        let transcript = SpeakerNameInference.transcript(document, labels: labels)
        let parsed = ["SPEAKER_01": "Marie Dupont", "SPEAKER_02": "Jean-Michel Bernard"]

        let proposals = SpeakerNameInference.proposals(
            from: parsed, labels: labels, transcript: transcript)

        XCTAssertEqual(proposals.map(\.name), ["Marie Dupont"])
        XCTAssertFalse(
            proposals.contains { $0.name.contains("Jean-Michel") },
            "un nom absent du texte est une invention du modèle, pas une déduction")
    }

    func testKeepsOnlyTheNamesTheUserListedKeepingTheirCasing() {
        let document = makeDocument()
        let labels = SpeakerNameInference.labels(for: document)
        let transcript = SpeakerNameInference.transcript(document, labels: labels)
        let parsed = ["SPEAKER_01": "marie dupont", "SPEAKER_02": "Paul"]

        let proposals = SpeakerNameInference.proposals(
            from: parsed, labels: labels, transcript: transcript, candidates: ["Marie Dupont"])

        XCTAssertEqual(proposals.count, 1)
        XCTAssertEqual(
            proposals.first?.name, "Marie Dupont",
            "la casse retenue est celle que l'utilisateur a saisie")
        XCTAssertEqual(proposals.first?.speakerId, 10)
    }

    func testGivesTheSameNameToOnlyOneSpeaker() {
        let document = makeDocument()
        let labels = SpeakerNameInference.labels(for: document)
        let transcript = SpeakerNameInference.transcript(document, labels: labels)
        let parsed = ["SPEAKER_01": "Marie Dupont", "SPEAKER_02": "Marie Dupont"]

        let proposals = SpeakerNameInference.proposals(
            from: parsed, labels: labels, transcript: transcript)

        XCTAssertEqual(proposals.count, 1)
        XCTAssertEqual(proposals.first?.speakerId, 10, "le premier à parler garde le nom")
    }

    // MARK: - Instants cités par le modèle

    func testTurnsCitedMomentsIntoPlayablePieces() {
        let text = "Le budget est arrêté [1:30], la date reste ouverte [0:10]."
        let citations = CitedMoments.citations(
            in: text, segmentStarts: [0, 10, 90, 150], duration: 200)

        XCTAssertEqual(citations.map(\.time), [90, 10])
        XCTAssertEqual(citations.map(\.label), ["1:30", "0:10"])
    }

    func testDropsACitedMomentBeyondTheRecordingDuration() {
        let citations = CitedMoments.citations(
            in: "Il le dit à [45:00].", segmentStarts: [0, 30, 60], duration: 120)

        XCTAssertTrue(
            citations.isEmpty,
            "un clic vers un instant inexistant ruine la confiance dans tout le panneau")
    }

    func testSnapsACitedMomentToTheNearestSegmentStart() {
        let citations = CitedMoments.citations(
            in: "Vers [0:32] ils tranchent.", segmentStarts: [0, 30, 90], duration: 200)

        XCTAssertEqual(
            citations.first?.time, 30,
            "le modèle cite le début d'une idée, pas la trame exacte")
    }

    func testRejectsACitedMomentTooFarFromAnySegment() {
        let citations = CitedMoments.citations(
            in: "Vers [2:00] ils tranchent.", segmentStarts: [0, 30], duration: 300)

        XCTAssertTrue(
            citations.isEmpty, "aucun segment autour : le modèle a composé un horodatage")
    }

    func testReadsFullWidthBracketsAndColonsFromAnAsianAnswer() {
        let citations = CitedMoments.citations(
            in: "予算は【1：30】で決まりました。", segmentStarts: [0, 90], duration: 200)

        XCTAssertEqual(
            citations.first?.time, 90,
            "un modèle qui rédige en japonais écrit des crochets pleine chasse")
    }

    func testIgnoresBracketsThatAreNotTimecodes() {
        let citations = CitedMoments.citations(
            in: "Voir [note 3], [12:99] et [abc].", segmentStarts: [0, 60], duration: 300)

        XCTAssertTrue(citations.isEmpty)
    }

    // MARK: - Langue de la réponse

    /// Une consigne que le modèle ne suit pas ne se contente pas d'être ignorée.
    ///
    /// Mesuré sur le modèle de macOS, même transcription et même question française : la
    /// consigne générique « answer in the language of the question » a rendu, quarante
    /// secondes plus tard, cinq mille caractères de transcription recopiée ; en nommant la
    /// langue, la réponse attendue est arrivée en français en neuf secondes.
    func testTheAnswerNamesTheLanguageOfTheQuestion() {
        let document = makeFrenchDocument()

        XCTAssertEqual(
            LocalIntelligence.answerLanguage(for: "ça parle de quoi ?", in: document), "fr")
        XCTAssertEqual(
            LocalIntelligence.answerLanguage(for: "what is it about?", in: document), "en")

        let request = IntelligencePrompts.answer(
            question: "ça parle de quoi ?", transcript: "[0:00] Marie : bonjour.",
            language: LocalIntelligence.answerLanguage(
                for: "ça parle de quoi ?", in: document))
        XCTAssertTrue(
            request.instructions.contains("in French"),
            "la langue doit être nommée : la formule générique fait répondre en anglais")
        XCTAssertFalse(request.instructions.contains("language of the question"))
    }

    func testAQuestionTooShortToBeRecognizedFallsBackOnTheRecording() {
        let document = makeFrenchDocument()

        XCTAssertEqual(
            LocalIntelligence.answerLanguage(for: "?", in: document), "fr",
            "à défaut de reconnaître la question, la langue du fichier vaut mieux que l'anglais")
        XCTAssertEqual(LocalIntelligence.answerLanguage(for: "   ", in: document), "fr")
    }

    func testTheLanguageOfAShortQuestionIsStillRecognized() {
        // Le seuil de `detect(in:)` est calibré sur une transcription : une question de trois
        // mots passerait dessous et retomberait sur la langue du fichier.
        XCTAssertEqual(LanguageDetector.detectQuestion("qui parle ?"), "fr")
        XCTAssertEqual(LanguageDetector.detectQuestion("who is speaking?"), "en")
        XCTAssertNil(LanguageDetector.detectQuestion("?"))
    }

    // MARK: - Réponses qui recopient la transcription

    /// Le modèle recopie parfois la transcription au lieu de répondre : mesuré, deux fois sur
    /// quatre pour la même question française, cinq mille caractères contre cent à six cents
    /// pour une vraie réponse. Rien ne le signale à l'écran, la réponse est simplement fausse.
    func testAnAnswerMadeOfCopiedTurnsIsRecognized() {
        let transcript = """
            [0:00] Mickael : Votre voiture est peut-être garée devant chez vous en ce moment.
            [0:17] Mickael : Les constructeurs y laissent parfois des failles logicielles béantes.
            [0:36] Gaëlle : Nous allons montrer comment on entre dans le système électronique.
            [1:04] Gaëlle : Le calculateur accepte la trame sans jamais vérifier qui l'envoie.
            [1:41] Mickael : Et la voiture obéit comme si la clé d'origine venait de parler.
            [2:12] Gaëlle : La réglementation impose la réparabilité et la sécurité à la fois.
            """
        let copied = """
            [0:00] Mickael : Votre voiture est peut-être garée devant chez vous en ce moment.
            [0:17] Mickael : Les constructeurs y laissent parfois des failles logicielles béantes.
            [0:36] Gaëlle : Nous allons montrer comment on entre dans le système électronique.
            [1:04] Gaëlle : Le calculateur accepte la trame sans jamais vérifier qui l'envoie.
            [1:41] Mickael : Et la voiture obéit comme si la clé d'origine venait de parler.
            [2:12] Gaëlle : La réglementation impose la réparabilité et la sécurité à la fois.
            """

        XCTAssertTrue(LocalIntelligence.quotesTheTranscript(copied, transcript: transcript))
    }

    func testARealAnswerIsNotTakenForACopy() {
        let transcript = """
            [0:00] Mickael : Votre voiture est peut-être garée devant chez vous en ce moment.
            [0:17] Mickael : Les constructeurs y laissent parfois des failles logicielles béantes.
            [0:36] Gaëlle : Nous allons montrer comment on entre dans le système électronique.
            [1:04] Gaëlle : Le calculateur accepte la trame sans jamais vérifier qui l'envoie.
            [1:41] Mickael : Et la voiture obéit comme si la clé d'origine venait de parler.
            [2:12] Gaëlle : La réglementation impose la réparabilité et la sécurité à la fois.
            """

        XCTAssertFalse(
            LocalIntelligence.quotesTheTranscript(
                "L'entretien porte sur la sécurité informatique des voitures modernes.",
                transcript: transcript),
            "une réponse brève reste une réponse, même quand elle reprend des mots du texte")
        XCTAssertFalse(
            LocalIntelligence.quotesTheTranscript(
                """
                L'entretien porte sur la sécurité informatique des voitures modernes et sur la
                façon dont un boîtier suffit désormais à en ouvrir une. L'invitée montre une
                intrusion en direct, puis explique ce que les constructeurs verrouillent au nom
                de la sécurité, et ce que la réglementation européenne les oblige à ouvrir.
                [0:17] Mickael : Les constructeurs y laissent parfois des failles logicielles béantes.
                """, transcript: transcript),
            "citer une ligne à l'appui d'une réponse rédigée n'est pas recopier la transcription")
    }

    // MARK: - Compte rendu

    /// Le refus du garde-fou est une réponse du modèle, pas une panne de l'application.
    ///
    /// Mesuré sur un entretien français consacré à la sécurité informatique des voitures : le
    /// compte rendu était refusé quatre fois sur quatre en moins d'une seconde, alors que le
    /// résumé du même fichier aboutissait. Le message brut du système, « Detected content
    /// likely to be unsafe », s'affichait tel quel, en anglais, sous l'intitulé « Échec du
    /// moteur » : rien n'indiquait que le fichier n'y était pour rien.
    func testAGuardrailRefusalIsNotShownAsAnEngineFailure() {
        let refusal = TranscriberError.contentRefused.errorDescription ?? ""
        let failure =
            TranscriberError.engineFailure("Detected content likely to be unsafe")
            .errorDescription ?? ""

        XCTAssertFalse(refusal.isEmpty)
        XCTAssertNotEqual(refusal, failure)
        XCTAssertFalse(
            refusal.contains("unsafe"),
            "le message du système n'explique rien à l'utilisateur et ne se traduit pas")
    }

    /// Une invite qui décrit la charpente sans dire ce qu'on veut y lire laisse le modèle
    /// remplir avec ce qu'il a sous les yeux : mesuré, dix mille caractères de transcription
    /// recopiée sous les quatre marqueurs, au lieu d'un compte rendu.
    func testTheDigestPromptAsksForAReportRatherThanQuotations() {
        let request = IntelligencePrompts.digest(transcript: "[0:00] Marie : bonjour.", language: "fr")

        XCTAssertTrue(request.instructions.contains("never copy a sentence"))
        XCTAssertTrue(
            request.prompt.contains("in your own words"),
            "sans cette consigne le modèle recopie la transcription au lieu de la synthétiser")
        for marker in [
            IntelligencePrompts.summaryMarker, IntelligencePrompts.decisionsMarker,
            IntelligencePrompts.actionsMarker, IntelligencePrompts.questionsMarker,
        ] {
            XCTAssertTrue(request.prompt.contains(marker))
        }
    }

    func testParsedEntriesKeepNoLeftoverBullet() {
        let digest = LocalIntelligence.parseDigest(
            """
            SUMMARY
            Le point sur le budget.
            ACTIONS
            - - Marie rédige la note [12:04]
            - Paul relit le contrat
            """)

        XCTAssertEqual(digest.summary, "Le point sur le budget.")
        XCTAssertEqual(
            digest.actions, ["Marie rédige la note [12:04]", "Paul relit le contrat"],
            "le modèle double parfois la puce, et le tiret restant s'affichait dans l'entrée")
    }

    /// L'astérisque est à la fois une puce Markdown et une marque de gras : mesuré sur le
    /// modèle de macOS, il écrit « *   Gaëlle est invitée », mais aussi « **Marie** rédige ».
    func testAMarkdownBulletIsRemovedWithoutEatingBoldText() {
        let digest = LocalIntelligence.parseDigest(
            """
            ACTIONS
            *   Gaëlle présente ses outils [3:10]
            **Marie** rédige la note
            """)

        XCTAssertEqual(
            digest.actions, ["Gaëlle présente ses outils [3:10]", "**Marie** rédige la note"])
    }

    func testKeepsTimecodesInTheTranscriptSentToTheModel() {
        let document = makeDocument()
        let plain = LocalIntelligence().transcriptText(document)
        let stamped = LocalIntelligence().transcriptText(document, includeTimecodes: true)

        XCTAssertFalse(plain.contains("[0:00]"))
        XCTAssertTrue(
            stamped.hasPrefix("[0:00] "),
            "sans horodatage dans l'invite, le modèle ne peut citer aucun instant")
        XCTAssertTrue(stamped.contains("[0:03]"))
    }

    func testEachAnalysisGetsABudgetSmallEnoughForItsAnswer() {
        // Mesuré sur le modèle de macOS : une invite de 4 800 caractères rend un compte
        // rendu complet, à 6 800 la réponse est tronquée, à 8 800 l'appel échoue. Le budget
        // doit donc décroître quand la réponse attendue s'allonge.
        XCTAssertLessThan(
            LocalIntelligence.Budget.digest, LocalIntelligence.Budget.summary,
            "le compte rendu rend la réponse la plus longue : c'est lui qui doit le moins lire")
        XCTAssertLessThanOrEqual(LocalIntelligence.Budget.summary, 7000)
        XCTAssertLessThanOrEqual(LocalIntelligence.Budget.answer, LocalIntelligence.Budget.summary)
    }

    func testCondensedTranscriptStaysWithinItsBudget() {
        let recording = Recording(id: 1, sourcePath: "/tmp/a.wav", title: "Long", duration: 7200)
        var segments: [Segment] = []
        for index in 0..<800 {
            segments.append(
                Segment(
                    id: Int64(index + 1), recordingId: 1, start: Double(index) * 9,
                    end: Double(index) * 9 + 8,
                    text: "Une phrase de longueur ordinaire prononcée dans la réunion.",
                    orderIndex: index))
        }
        let document = TranscriptDocument(recording: recording, segments: segments)

        let text = LocalIntelligence().transcriptText(
            document, limit: LocalIntelligence.Budget.digest, includeTimecodes: true)

        XCTAssertLessThanOrEqual(
            text.count, LocalIntelligence.Budget.digest + 200,
            "un entretien de deux heures doit être condensé, sinon l'appel échoue sur la fenêtre")
        XCTAssertTrue(text.contains("[0:00]"))
    }

    func testLinkedAnswerKeepsEveryWordOfTheOriginalText() {
        let document = TranscriptDocument(
            recording: Recording(id: 1, sourcePath: "/tmp/a.wav", title: "R", duration: 400),
            segments: [
                Segment(id: 1, recordingId: 1, start: 0, end: 60, text: "un"),
                Segment(id: 2, recordingId: 1, start: 73, end: 130, text: "deux"),
                Segment(id: 3, recordingId: 1, start: 182, end: 240, text: "trois"),
            ])
        let raw = "Décision prise [1:13] par le comité, appliquée dès [3:02] selon la note."

        let attributed = CitedMoments.attributed(raw, document: document)

        XCTAssertEqual(
            String(attributed.characters), raw,
            "reconstruire le texte morceau par morceau ne doit en perdre aucun : la puce afficherait alors le seul horodatage")
        let links = attributed.runs.compactMap { $0.link }
        XCTAssertEqual(links.count, 2)
        XCTAssertEqual(CitedMoments.time(fromLink: links[0]), 73)
        XCTAssertEqual(CitedMoments.time(fromLink: links[1]), 182)
    }

    func testTextWithoutAnyCitedMomentComesBackUnchanged() {
        let document = TranscriptDocument(
            recording: Recording(id: 1, sourcePath: "/tmp/a.wav", title: "R", duration: 100),
            segments: [Segment(id: 1, recordingId: 1, start: 0, end: 100, text: "un")])
        let raw = "Aucun instant cité ici."

        let attributed = CitedMoments.attributed(raw, document: document)

        XCTAssertEqual(String(attributed.characters), raw)
        XCTAssertTrue(attributed.runs.allSatisfy { $0.link == nil })
    }

    func testAnyOtherLinkIsLeftToTheSystem() throws {
        let external = try XCTUnwrap(URL(string: "https://example.com"))
        XCTAssertNil(
            CitedMoments.time(fromLink: external),
            "une adresse ordinaire doit suivre son chemin normal, pas déplacer la lecture")
    }

    // MARK: - Écriture

    func testRenamingManySpeakersIsOneUndoableStep() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recording = try store.insert(
            Recording(sourcePath: "/tmp/a.wav", title: "Réunion", duration: 10))
        let id = try XCTUnwrap(recording.id)
        try store.replaceTranscript(
            recordingId: id,
            speakers: [
                Speaker(recordingId: id, engineLabel: "S1", displayName: "", colorIndex: 0),
                Speaker(recordingId: id, engineLabel: "S2", displayName: "", colorIndex: 1),
            ],
            segments: [
                (Segment(recordingId: id, start: 0, end: 5, text: "un", orderIndex: 0), []),
                (Segment(recordingId: id, start: 5, end: 10, text: "deux", orderIndex: 1), []),
            ],
            labelForSegment: [0: "S1", 1: "S2"])

        let document = try XCTUnwrap(store.loadDocument(recordingId: id))
        let first = try XCTUnwrap(document.speakers.first?.id)
        let second = try XCTUnwrap(document.speakers.last?.id)

        let operations = SpeakerOperations(store: store)
        let token = try operations.renameSpeakers([first: "Marie Dupont", second: "Paul"])

        let named = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertEqual(named.speakers.compactMap { $0.isNamed ? $0.displayName : nil }.sorted(),
            ["Marie Dupont", "Paul"])

        try operations.revert(token)
        let reverted = try XCTUnwrap(store.loadDocument(recordingId: id))
        XCTAssertTrue(
            reverted.speakers.allSatisfy { !$0.isNamed },
            "l'annulation doit rendre les locuteurs à leur étiquette recalculée")
    }
}

/// Choix du moteur d'analyse, fournisseurs par abonnement, modèles servis par Ollama.
///
/// Trois surfaces où l'interface promet quelque chose que le code doit tenir : le réglage qui
/// désigne le moteur, la commande qui porte l'abonnement, et la liste des modèles installés.
final class AnalysisEngineRegressionTests: XCTestCase {

    // MARK: - Choix du moteur

    /// Le service externe activé l'emporte, y compris sur un Mac où Apple Intelligence marche.
    ///
    /// Avant, le service n'était essayé que si le modèle du système manquait : sur cette
    /// machine, activer Ollama et nommer un modèle ne changeait rien, et rien ne le disait.
    func testTheChosenExternalServiceWinsOverTheSystemModel() {
        XCTAssertEqual(
            AnalysisEngine.choice(externalIsEnabled: true, systemAvailability: .available),
            .externalService,
            "activer le service est une décision explicite, pas un repli")
        XCTAssertEqual(
            AnalysisEngine.choice(externalIsEnabled: false, systemAvailability: .available),
            .systemModel,
            "décoché, le modèle du système reprend la main")
    }

    func testWithoutAnyEngineTheReasonIsCarried() {
        let engine = AnalysisEngine.choice(
            externalIsEnabled: false, systemAvailability: .notEnabled)

        XCTAssertFalse(engine.canRun)
        XCTAssertEqual(engine.unavailabilityReason, LocalIntelligence.Availability.notEnabled.explanation)
        XCTAssertTrue(
            AnalysisEngine.choice(externalIsEnabled: true, systemAvailability: .notEnabled).canRun,
            "un service externe répond même quand le modèle du système est absent")
    }

    // MARK: - Fournisseurs par abonnement

    func testASubscriptionProviderNeedsACommandInsteadOfAKeyAndAnEndpoint() {
        let configuration = ExternalIntelligence.Configuration(
            isEnabled: true, provider: .claudeSubscription)

        XCTAssertEqual(configuration.command, "claude")
        XCTAssertTrue(configuration.endpoint.isEmpty)
        XCTAssertFalse(configuration.provider.needsAPIKey)
        XCTAssertTrue(
            configuration.sendsDataOutside,
            "l'outil parle à son éditeur : les données sortent, comme avec une clé")
    }

    /// L'appel doit rester sans trace et sans accès : ni session enregistrée dans l'historique
    /// de l'utilisateur, ni serveur MCP chargé pour aller explorer la machine.
    func testTheSubscriptionCallLeavesNoSessionAndLoadsNoServer() {
        let arguments = CommandLineIntelligence.arguments(
            for: .claudeSubscription, instructions: "Tu résumes.", prompt: "Voici le texte.",
            model: "")

        XCTAssertTrue(arguments.contains("--no-session-persistence"))
        XCTAssertTrue(arguments.contains("--strict-mcp-config"))
        XCTAssertEqual(arguments.last, "Voici le texte.", "l'invite est le dernier argument")
        XCTAssertTrue(arguments.contains("--system-prompt"))
        XCTAssertFalse(
            arguments.contains("--model"),
            "un modèle vide passerait une chaîne vide que l'outil refuse")
    }

    func testAChosenModelIsPassedToTheTool() {
        let arguments = CommandLineIntelligence.arguments(
            for: .claudeSubscription, instructions: "i", prompt: "p", model: "opus")
        XCTAssertEqual(arguments.firstIndex(of: "--model").map { arguments[$0 + 1] }, "opus")
    }

    func testCodexReceivesTheInstructionsWithThePrompt() {
        let arguments = CommandLineIntelligence.arguments(
            for: .codexSubscription, instructions: "Tu résumes.", prompt: "Voici le texte.",
            model: "")

        XCTAssertEqual(arguments.first, "exec")
        XCTAssertEqual(
            arguments.last, "Tu résumes.\n\nVoici le texte.",
            "codex n'a pas de consigne système séparée, les deux textes voyagent ensemble")
    }

    func testAnAbsoluteCommandThatDoesNotExistIsNotResolved() {
        XCTAssertNil(CommandLineIntelligence.resolve("/usr/bin/pas-un-programme"))
        XCTAssertNil(CommandLineIntelligence.resolve("   "))
        XCTAssertEqual(
            CommandLineIntelligence.resolve("/bin/sh")?.path, "/bin/sh",
            "un chemin absolu exécutable est pris tel quel")
    }

    /// L'environnement du sous-processus décide de l'accès aux identifiants de l'abonnement.
    ///
    /// Mesuré : avec le seul PATH, l'outil répond « Not logged in » alors que la même commande
    /// répond dans un terminal.
    func testTheToolReceivesEnoughEnvironmentToFindItsCredentials() {
        let environment = CommandLineIntelligence.environment()

        XCTAssertEqual(environment["HOME"], NSHomeDirectory())
        XCTAssertEqual(environment["USER"], NSUserName())
        XCTAssertNotNil(environment["TMPDIR"])
        XCTAssertTrue(environment["PATH"]?.contains("/opt/homebrew/bin") ?? false)
    }

    /// Un réglage enregistré avant l'arrivée d'un champ doit survivre à la mise à jour.
    func testSettingsSavedBeforeTheCommandFieldKeepTheirProviderAndModel() throws {
        let saved = """
            {"isEnabled":true,"provider":"ollama","endpoint":"http://127.0.0.1:11434/api/chat","model":"qwen2.5:14b","apiKey":""}
            """
        let configuration = try JSONDecoder().decode(
            ExternalIntelligence.Configuration.self, from: Data(saved.utf8))

        XCTAssertTrue(configuration.isEnabled)
        XCTAssertEqual(configuration.provider, .ollama)
        XCTAssertEqual(configuration.model, "qwen2.5:14b")
        XCTAssertFalse(
            configuration.sendsDataOutside, "Ollama sur la machine ne fait rien sortir")
    }

    // MARK: - Modèles servis par Ollama

    func testTheServiceRootIsDerivedFromTheChatAddress() {
        XCTAssertEqual(
            OllamaCatalog.baseURL(fromChatEndpoint: "http://127.0.0.1:11434/api/chat")?
                .absoluteString, "http://127.0.0.1:11434")
        XCTAssertNil(OllamaCatalog.baseURL(fromChatEndpoint: "pas une adresse"))
    }

    func testInstalledModelsAreListedNewestFirstWithTheirSize() {
        // Réponse réelle de `/api/tags`, horodatage à la nanoseconde compris : c'est ce que
        // le démon écrit, et un analyseur qui n'accepte que les millisecondes rendrait des
        // dates nulles, donc un ordre arbitraire.
        let payload = """
            {"models":[
              {"name":"mistral:latest","size":4113301824,"modified_at":"2025-03-02T10:11:12.000Z"},
              {"name":"qwen2.5:32b","size":19851349669,"modified_at":"2026-06-23T09:20:56.219156138+02:00"},
              {"name":"qwen2.5:14b","size":8988112040,"modified_at":"2026-07-01T08:00:00.123456789+02:00"}
            ]}
            """
        let models = OllamaCatalog.parseTags(Data(payload.utf8))

        XCTAssertEqual(models.map(\.name), ["qwen2.5:14b", "qwen2.5:32b", "mistral:latest"])
        XCTAssertEqual(models.first?.sizeBytes, 8_988_112_040)
        XCTAssertNotNil(
            models.first?.modifiedAt,
            "une date à la nanoseconde reste une date : sans elle, l'ordre serait arbitraire")
    }

    func testAPullReportsItsProgressAndItsFailures() {
        let step = OllamaCatalog.parseProgressLine(
            #"{"status":"downloading","completed":500,"total":1000}"#)
        XCTAssertEqual(step?.progress?.fraction, 0.5)
        XCTAssertFalse(step?.progress?.isFinished ?? true)

        XCTAssertTrue(
            OllamaCatalog.parseProgressLine(#"{"status":"success"}"#)?.progress?.isFinished ?? false)
        XCTAssertNil(
            OllamaCatalog.parseProgressLine(#"{"status":"pulling"}"#)?.progress?.fraction,
            "sans taille totale, aucune fraction ne peut être affichée")
        XCTAssertEqual(
            OllamaCatalog.parseProgressLine(#"{"error":"model not found"}"#)?.failure,
            "model not found")
        XCTAssertNil(OllamaCatalog.parseProgressLine("   "))
    }
}

/// Conversation suivie sur une transcription : ce que le modèle reçoit du passé de l'échange.
final class ChatContextRegressionTests: XCTestCase {

    private func history(_ turns: [(ChatMessage.Role, String)]) -> [ChatMessage] {
        turns.enumerated().map { index, turn in
            ChatMessage(
                id: Int64(index + 1), conversationId: 1, role: turn.0, text: turn.1)
        }
    }

    /// Sans les tours précédents, « et lui ? » n'a pas de référent : le modèle répond à côté,
    /// et l'utilisateur croit avoir déjà donné le contexte.
    func testThePreviousTurnsReachThePrompt() {
        let recalled = LocalIntelligence.recalled(
            history([(.user, "De quoi parlent-ils ?"), (.assistant, "Du budget.")]))
        let request = IntelligencePrompts.answer(
            question: "Et lui ?", transcript: "[0:00] Marie : bonjour.", history: recalled,
            language: "fr")

        XCTAssertTrue(request.prompt.contains("De quoi parlent-ils ?"))
        XCTAssertTrue(request.prompt.contains("Du budget."))
        XCTAssertTrue(request.instructions.contains("This is a conversation"))
    }

    func testAFirstQuestionCarriesNoRecall() {
        let request = IntelligencePrompts.answer(
            question: "De quoi parlent-ils ?", transcript: "[0:00] Marie : bonjour.",
            history: "", language: "fr")

        XCTAssertFalse(
            request.prompt.contains("Earlier turns"),
            "annoncer un historique vide ferait chercher au modèle ce qui n'existe pas")
    }

    /// Les derniers tours priment : c'est le tour précédent qui donne son sens à la question,
    /// pas le premier de la séance.
    func testTheRecallKeepsTheLatestTurnsWithinItsBudget() {
        let long = String(repeating: "a", count: 300)
        let turns = (1...20).map { (ChatMessage.Role.user, "\($0) " + long) }

        let recalled = LocalIntelligence.recalled(history(turns), limit: 1000)

        XCTAssertLessThanOrEqual(recalled.count, 1000)
        XCTAssertTrue(recalled.contains("20 "), "le dernier tour doit toujours être là")
        XCTAssertFalse(recalled.contains("1 " + long), "le plus ancien cède la place")
    }

    func testAnEmptyTurnIsNotRecalled() {
        let recalled = LocalIntelligence.recalled(
            history([(.user, "   "), (.assistant, "Du budget.")]))
        XCTAssertEqual(recalled, "A: Du budget.")
    }

    /// La fenêtre est partagée : l'historique se prend sur la transcription, il ne s'y ajoute
    /// pas. Sans cela, un échange qui s'allonge finirait par produire une réponse tronquée,
    /// puis un appel refusé, sans qu'aucun réglage n'ait changé.
    func testTheRecallIsTakenFromTheTranscriptBudget() {
        let recording = Recording(id: 1, sourcePath: "/tmp/a.wav", title: "Long", duration: 7200)
        var segments: [Segment] = []
        for index in 0..<600 {
            segments.append(
                Segment(
                    id: Int64(index + 1), recordingId: 1, start: Double(index) * 9,
                    end: Double(index) * 9 + 8,
                    text: "Une phrase de longueur ordinaire prononcée dans la réunion.",
                    orderIndex: index))
        }
        let document = TranscriptDocument(recording: recording, segments: segments)
        let recalled = String(repeating: "b", count: 1200)

        let withoutHistory = LocalIntelligence().transcriptText(
            document, limit: LocalIntelligence.Budget.answer, includeTimecodes: true)
        let withHistory = LocalIntelligence().transcriptText(
            document, limit: LocalIntelligence.Budget.answer - recalled.count,
            includeTimecodes: true)

        XCTAssertLessThan(withHistory.count, withoutHistory.count)
        XCTAssertLessThanOrEqual(
            withHistory.count + recalled.count, LocalIntelligence.Budget.answer + 200,
            "invite et réponse partagent la même fenêtre : leur somme est ce qui compte")
    }
}
