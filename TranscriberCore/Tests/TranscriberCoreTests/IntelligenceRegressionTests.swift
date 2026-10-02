import Foundation
import XCTest

#if canImport(FoundationModels)
import FoundationModels
#endif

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

    /// Document à deux voix construit à partir de répliques, dans l'ordre de parole.
    private func dialogue(_ turns: [(speaker: Int64, text: String)]) -> TranscriptDocument {
        let recording = Recording(id: 1, sourcePath: "/tmp/noms.wav", title: "Noms")
        let ids = Array(Set(turns.map(\.speaker))).sorted()
        let speakers = ids.enumerated().map { position, id in
            Speaker(
                id: id, recordingId: 1, engineLabel: "S\(position + 1)", displayName: "",
                colorIndex: position)
        }
        let segments = turns.enumerated().map { position, turn in
            Segment(
                id: Int64(100 + position), recordingId: 1, speakerId: turn.speaker,
                start: Double(position) * 5, end: Double(position) * 5 + 4, text: turn.text,
                orderIndex: position)
        }
        return TranscriptDocument(recording: recording, speakers: speakers, segments: segments)
    }

    /// Le contrôle « le nom figure dans le texte » cherchait une sous-chaîne : « Ana » passait
    /// dans « analyse », « Paul » dans « Pauline », et « Speaker » dans les étiquettes que
    /// l'invite elle-même ajoute.
    func testANameMustBeSaidAsAWholeWord() {
        let document = dialogue([
            (10, "Bonjour Pauline, on commence l'analyse du budget ?"),
            (11, "Oui, allons-y."),
        ])
        let labels = SpeakerNameInference.labels(for: document)
        let transcript = SpeakerNameInference.transcript(document, labels: labels)

        for invented in ["Ana", "Paul", "Speaker", "Bud"] {
            let proposals = SpeakerNameInference.proposals(
                from: ["SPEAKER_02": invented], labels: labels, transcript: transcript)
            XCTAssertTrue(
                proposals.isEmpty, "« \(invented) » n'est jamais prononcé comme un mot entier")
        }
        let accepted = SpeakerNameInference.proposals(
            from: ["SPEAKER_02": "pauline"], labels: labels, transcript: transcript)
        XCTAssertEqual(accepted.map(\.name), ["pauline"], "la casse ne compte pas")
    }

    func testAccentsDoNotPreventAMatch() {
        let document = dialogue([(10, "Merci Gaëlle d'être venue."), (11, "Avec plaisir.")])
        let labels = SpeakerNameInference.labels(for: document)
        let transcript = SpeakerNameInference.transcript(document, labels: labels)

        let proposals = SpeakerNameInference.proposals(
            from: ["SPEAKER_02": "Gaelle"], labels: labels, transcript: transcript)

        XCTAssertEqual(proposals.map(\.name), ["Gaelle"])
    }

    /// Avec une liste de participants, un participant jamais nommé dans l'enregistrement ne
    /// peut plus être proposé : la liste fixe l'orthographe, le texte fournit la preuve.
    func testAListedParticipantMustStillBeSaidInTheRecording() {
        let document = dialogue([
            (10, "Bonjour Paul, merci d'être là."),
            (11, "Merci à vous."),
        ])
        let labels = SpeakerNameInference.labels(for: document)
        let transcript = SpeakerNameInference.transcript(document, labels: labels)
        let candidates = ["Claire Martin", "Paul Dubois"]

        let proposals = SpeakerNameInference.proposals(
            from: ["SPEAKER_01": "Claire Martin", "SPEAKER_02": "Paul Dubois"], labels: labels,
            transcript: transcript, candidates: candidates)

        XCTAssertEqual(
            proposals.map(\.name), ["Paul Dubois"],
            "« Paul » est prononcé ; Claire n'est jamais nommée, sa proposition est une invention")
    }

    /// Mesuré sur noms.wav, trois fois sur trois : l'invité qui dit « Merci beaucoup Claire »
    /// recevait le prénom de l'animatrice, en plus d'elle.
    func testAFirstNameAlreadyGivenToAnotherSpeakerIsNotGivenAgain() {
        let document = dialogue([
            (10, "Bonjour à tous, je m'appelle Claire Martin. Aujourd'hui, je reçois Paul Dubois."),
            (11, "Merci beaucoup Claire, je suis ravi d'être avec vous."),
            (10, "Paul, combien de ruches entretenez-vous ?"),
            (11, "Trois ruches, Claire."),
        ])
        let labels = SpeakerNameInference.labels(for: document)
        let transcript = SpeakerNameInference.transcript(document, labels: labels)

        let proposals = SpeakerNameInference.proposals(
            from: ["SPEAKER_01": "Claire Martin", "SPEAKER_02": "Claire"], labels: labels,
            transcript: transcript)

        XCTAssertEqual(proposals.map(\.name), ["Claire Martin"])
    }

    /// Même défaut sans la proposition correcte pour l'animatrice : le prénom qu'elle s'est
    /// donné elle-même ne peut pas revenir à l'invité qui le lui adresse.
    func testANameSomeoneElseIntroducedThemselvesWithIsRefused() {
        let document = dialogue([
            (10, "Bonjour à tous, je m'appelle Claire Martin et vous écoutez Les racines."),
            (11, "Merci beaucoup Claire, je suis ravi d'être là."),
        ])
        let labels = SpeakerNameInference.labels(for: document)
        let transcript = SpeakerNameInference.transcript(document, labels: labels)

        let proposals = SpeakerNameInference.proposals(
            from: ["SPEAKER_02": "Claire"], labels: labels, transcript: transcript)

        XCTAssertTrue(proposals.isEmpty, "Claire s'est présentée elle-même : c'est SPEAKER_01")
    }

    func testASpeakerWhoIntroducesThemselvesKeepsTheirName() {
        let document = dialogue([
            (10, "Bonjour, je suis Marie Dupont."),
            (11, "Enchanté Marie."),
        ])
        let labels = SpeakerNameInference.labels(for: document)
        let transcript = SpeakerNameInference.transcript(document, labels: labels)

        let proposals = SpeakerNameInference.proposals(
            from: ["SPEAKER_01": "Marie Dupont"], labels: labels, transcript: transcript)

        XCTAssertEqual(proposals.map(\.name), ["Marie Dupont"])
    }

    /// L'ordre de parole tranchait seul : l'invité qui parlait le premier et disait « Claire »
    /// gardait ce prénom, et « Claire Martin » était refusé à l'animatrice qui ne s'était pas
    /// présentée par une formule de la liste.
    func testTheGuestWhoSpeaksFirstDoesNotTakeTheHostsName() {
        let document = dialogue([
            (11, "Bonjour Claire Martin, merci de me recevoir."),
            (10, "Bienvenue Paul. Parlons de vos ruches."),
            (11, "Avec plaisir, Claire."),
        ])
        let labels = SpeakerNameInference.labels(for: document)
        let transcript = SpeakerNameInference.transcript(document, labels: labels)

        let proposals = SpeakerNameInference.proposals(
            from: ["SPEAKER_01": "Claire", "SPEAKER_02": "Claire Martin"], labels: labels,
            transcript: transcript)

        XCTAssertEqual(proposals.map(\.name), ["Claire Martin"])
        XCTAssertEqual(
            proposals.first?.speakerId, 10,
            "l'invité dit « Claire » en s'adressant à elle : ce prénom n'est pas le sien")
    }

    /// « This is » et « sono » présentent un tiers aussi souvent que soi-même : l'animateur
    /// qui annonçait son invité faisait refuser à celui-ci son propre nom.
    func testAHostWhoAnnouncesTheGuestLeavesTheGuestTheirName() {
        let english = dialogue([
            (10, "Welcome to Roots. This is Paul Dubois, who keeps bees in Lyon."),
            (11, "Thank you, Claire, I'm glad to be here."),
        ])
        let italian = dialogue([
            (10, "Benvenuti. Oggi con me ci sono Paolo Rossi e Marta Bianchi."),
            (11, "Grazie dell'invito."),
        ])
        for (document, name) in [(english, "Paul Dubois"), (italian, "Paolo Rossi")] {
            let labels = SpeakerNameInference.labels(for: document)
            let transcript = SpeakerNameInference.transcript(document, labels: labels)

            let proposals = SpeakerNameInference.proposals(
                from: ["SPEAKER_02": name], labels: labels, transcript: transcript)

            XCTAssertEqual(proposals.map(\.name), [name], "l'animateur présente son invité")
        }
    }

    /// Pour les frontières de mot d'Unicode, « d'Alice », « qu'Anne » ou « Paul's » forment un
    /// seul mot : un prénom dit seulement ainsi passait pour jamais prononcé.
    func testANameSaidAfterAnElisionOrAsAPossessiveIsHeard() {
        let french = dialogue([
            (10, "C'est l'avis d'Alice qui compte, parce qu'Anne n'était pas là."),
            (11, "Je suis d'accord."),
        ])
        let english = dialogue([(10, "That was Paul's idea, not mine."), (11, "Indeed.")])
        for (document, name) in [(french, "Alice"), (french, "Anne"), (english, "Paul")] {
            let labels = SpeakerNameInference.labels(for: document)
            let transcript = SpeakerNameInference.transcript(document, labels: labels)

            let proposals = SpeakerNameInference.proposals(
                from: ["SPEAKER_02": name], labels: labels, transcript: transcript)

            XCTAssertEqual(proposals.map(\.name), [name], "« \(name) » est prononcé")
        }
    }

    /// Le chinois n'a pas d'espaces : « 我叫李明 » n'était pas lu comme une présentation, la
    /// formule étant suivie d'une lettre, et le nom pouvait revenir à son interlocuteur.
    func testAChineseSelfIntroductionIsRecognized() {
        let document = dialogue([(10, "你好。"), (11, "大家好，我叫李明。")])
        let labels = SpeakerNameInference.labels(for: document)
        let transcript = SpeakerNameInference.transcript(document, labels: labels)

        let toTheOther = SpeakerNameInference.proposals(
            from: ["SPEAKER_01": "李明"], labels: labels, transcript: transcript)
        let toHimself = SpeakerNameInference.proposals(
            from: ["SPEAKER_02": "李明"], labels: labels, transcript: transcript)

        XCTAssertTrue(toTheOther.isEmpty, "李明 s'est présenté lui-même : c'est SPEAKER_02")
        XCTAssertEqual(toHimself.map(\.name), ["李明"])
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

    /// Une recopie mise en liste, ou débarrassée de ses horodatages, passait pour une réponse.
    func testACopyMadeIntoABulletListIsStillRecognized() {
        let transcript = """
            [0:00] Mickael : Votre voiture est peut-être garée devant chez vous en ce moment.
            [0:17] Mickael : Les constructeurs y laissent parfois des failles logicielles béantes.
            [0:36] Gaëlle : Nous allons montrer comment on entre dans le système électronique.
            [1:04] Gaëlle : Le calculateur accepte la trame sans jamais vérifier qui l'envoie.
            [1:41] Mickael : Et la voiture obéit comme si la clé d'origine venait de parler.
            [2:12] Gaëlle : La réglementation impose la réparabilité et la sécurité à la fois.
            """
        let bulleted = """
            - Mickael : Votre voiture est peut-être garée devant chez vous en ce moment.
            - Mickael : Les constructeurs y laissent parfois des failles logicielles béantes.
            - Gaëlle : Nous allons montrer comment on entre dans le système électronique.
            * Gaëlle : Le calculateur accepte la trame sans jamais vérifier qui l'envoie.
            1. Mickael : Et la voiture obéit comme si la clé d'origine venait de parler.
            • [2:12] Gaëlle : La réglementation impose la réparabilité et la sécurité à la fois.
            """

        XCTAssertTrue(LocalIntelligence.quotesTheTranscript(bulleted, transcript: transcript))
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

    /// Sur macOS 27, le système lève `LanguageModelError` et non plus `GenerationError` : seul
    /// l'ancien type était reconnu, et un refus redevenait « Échec du moteur » suivi du message
    /// anglais du système.
    func testARefusalRaisedByMacOS27IsShownAsARefusal() throws {
        #if canImport(FoundationModels)
        guard #available(macOS 27.0, *) else { throw XCTSkip("Type d'erreur de macOS 27.") }
        let refused = TranscriberError.contentRefused.errorDescription

        let guardrail = LocalIntelligence.analysisError(
            from: LanguageModelError.guardrailViolation(.init(debugDescription: "unsafe")))
        let refusal = LocalIntelligence.analysisError(
            from: LanguageModelError.refusal(.init(explanation: "no", debugDescription: "no")))
        let tooLong = LocalIntelligence.analysisError(
            from: LanguageModelError.contextSizeExceeded(
                .init(contextSize: 4096, tokenCount: 5200, debugDescription: "exceeded")))

        XCTAssertEqual((guardrail as? TranscriberError)?.errorDescription, refused)
        XCTAssertEqual((refusal as? TranscriberError)?.errorDescription, refused)
        XCTAssertNotEqual((tooLong as? TranscriberError)?.errorDescription, refused)
        XCTAssertFalse(
            tooLong.localizedDescription.contains("exceeded"),
            "le message du système, en anglais, n'est pas montré tel quel")
        #else
        throw XCTSkip("FoundationModels indisponible.")
        #endif
    }

    func testARefusalRaisedByMacOS26IsStillRecognized() throws {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else { throw XCTSkip("Type d'erreur de macOS 26.") }
        let error = LocalIntelligence.analysisError(from: legacyGuardrailViolation())
        XCTAssertEqual(
            (error as? TranscriberError)?.errorDescription,
            TranscriberError.contentRefused.errorDescription)
        #else
        throw XCTSkip("FoundationModels indisponible.")
        #endif
    }

    #if canImport(FoundationModels)
    /// Le type de macOS 26 est déprécié depuis macOS 27 : la fonction qui le construit le dit,
    /// comme celle du cœur qui le lit.
    @available(macOS, introduced: 26.0, deprecated: 27.0)
    private func legacyGuardrailViolation() -> Error {
        LanguageModelSession.GenerationError.guardrailViolation(.init(debugDescription: "unsafe"))
    }
    #endif

    func testACancelledAnalysisIsACancellationNotAnEngineFailure() {
        XCTAssertTrue(LocalIntelligence.analysisError(from: CancellationError()) is CancellationError)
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

    /// Mesuré sur le modèle de macOS avec un entretien sans décision ni action : il remplit
    /// chaque section malgré la consigne, par « Aucune décision n'a été prise. » ou « Rien à
    /// décider. », que l'analyse rangeait comme de vraies entrées.
    func testANothingToReportLineIsNotTakenForAnEntry() {
        let digest = LocalIntelligence.parseDigest(
            """
            SUMMARY
            Entretien avec un apiculteur amateur.
            DECISIONS
            Aucune décision n'a été prise.
            ACTIONS
            - Rien à signaler
            - None.
            QUESTIONS
            - Aucune question en suspens.
            - Qui gardera les ruches en août ? [1:12]
            """)

        XCTAssertTrue(digest.decisions.isEmpty)
        XCTAssertTrue(digest.actions.isEmpty)
        XCTAssertEqual(digest.questions, ["Qui gardera les ruches en août ? [1:12]"])
        XCTAssertEqual(digest.summary, "Entretien avec un apiculteur amateur.")
        XCTAssertTrue(digest.hasItems, "la question restée ouverte est une vraie entrée")
    }

    /// Une vraie décision qui commence par une négation reste une décision.
    func testANegativeDecisionIsKept() {
        let digest = LocalIntelligence.parseDigest(
            """
            DECISIONS
            - Aucune embauche avant septembre [4:10]
            - No budget increase this year
            """)

        XCTAssertEqual(
            digest.decisions, ["Aucune embauche avant septembre [4:10]", "No budget increase this year"])
    }

    /// Mesuré : le modèle traduit parfois les marqueurs malgré la consigne (« SOMMAIRE »), et
    /// la section entière était perdue.
    func testTranslatedSectionMarkersAreRecognized() {
        let digest = LocalIntelligence.parseDigest(
            """
            SOMMAIRE
            Le point sur le budget.
            DÉCISIONS
            - Voter le budget en juin
            ACCIONES
            - María envía el acta
            OFFENE FRAGEN
            - Wer prüft den Vertrag?
            """)

        XCTAssertEqual(digest.summary, "Le point sur le budget.")
        XCTAssertEqual(digest.decisions, ["Voter le budget en juin"])
        XCTAssertEqual(digest.actions, ["María envía el acta"])
        XCTAssertEqual(digest.questions, ["Wer prüft den Vertrag?"])
    }

    /// Une réponse rédigée sans aucun marqueur était perdue en entier, et le panneau restait
    /// vide : elle est gardée comme synthèse.
    func testAnAnswerWithoutAnyMarkerIsKeptAsTheSummary() {
        let digest = LocalIntelligence.parseDigest(
            "L'entretien porte sur le jardin partagé.\nAucune décision n'est prise.")

        XCTAssertEqual(
            digest.summary, "L'entretien porte sur le jardin partagé. Aucune décision n'est prise.")
        XCTAssertFalse(digest.hasItems)
    }

    /// Un compte rendu fait d'une synthèse seule n'affichait rien : le panneau ne montrait que
    /// les trois listes.
    func testADigestWithOnlyASummaryIsNotEmptyButHasNoItems() {
        let digest = LocalIntelligence.parseDigest("SUMMARY\nUn entretien sans décision.")
        XCTAssertFalse(digest.isEmpty)
        XCTAssertFalse(digest.hasItems)
    }

    // MARK: - Résumé

    /// Mesuré : sur un enregistrement d'une seule phrase, trois résumés sur quatre inventaient
    /// des intervenants et un débat ; sur l'entretien de démonstration, deux sur trois
    /// prêtaient aux locuteurs des fonctions absentes du texte. L'invite demandait « each
    /// person's position » et fixait 180 mots même pour 27 mots de transcription.
    func testTheSummaryPromptForbidsInventedRolesAndSpeakers() {
        let request = IntelligencePrompts.summary(
            transcript: "Speaker 1: Bonjour et bienvenue.", maximumWords: 60, language: "fr")

        XCTAssertFalse(request.prompt.contains("position"))
        XCTAssertTrue(request.instructions.contains("never state a role"))
        XCTAssertTrue(request.prompt.contains("what each speaker says"))
    }

    /// Mesuré sur l'entretien de démonstration, deux locuteurs qui alternent : trois résumés
    /// sur quatre parlaient d'« un troisième » qui demandait des recommandations.
    func testTheSummaryPromptStatesExactlyWhoSpeaks() {
        let request = IntelligencePrompts.summary(
            transcript: "Speaker 1: Bonjour.\nSpeaker 2: Merci.", maximumWords: 20,
            language: "fr", speakers: ["Speaker 1", "Speaker 2"])

        XCTAssertTrue(request.prompt.contains("exactly 2 speakers: Speaker 1, Speaker 2"))
        XCTAssertTrue(request.prompt.contains("Never mention any other person"))
        XCTAssertFalse(
            IntelligencePrompts.summary(transcript: "x", maximumWords: 20).prompt
                .contains("exactly"),
            "sans locuteurs connus, aucune liste n'est annoncée")
    }

    /// Mesuré sur la bibliothèque de démonstration, trois locuteurs nommés : un résumé sur quatre
    /// seulement les nommait tous ; les autres écrivaient « un anonyme », « un speaker » ou
    /// aucun nom. Avec la consigne de reprendre chaque nom, quatre sur quatre.
    func testTheSummaryPromptAsksToCallEachSpeakerByName() {
        let request = IntelligencePrompts.summary(
            transcript: "Claire: Bonjour.\nJulien: Merci.", maximumWords: 20, language: "fr",
            speakers: ["Claire", "Julien"])

        XCTAssertTrue(request.prompt.contains("Refer to each of them by this name every time"))
        XCTAssertTrue(request.prompt.contains("never as a speaker, a host or an anonymous person"))
    }

    func testTheSummaryLengthFollowsTheTranscriptLength() {
        XCTAssertEqual(IntelligencePrompts.summaryWordLimit(transcriptWords: 27), 20)
        XCTAssertEqual(IntelligencePrompts.summaryWordLimit(transcriptWords: 300), 100)
        XCTAssertEqual(IntelligencePrompts.summaryWordLimit(transcriptWords: 50_000), 180)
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

    // MARK: - Ce que devient le contenu

    /// Le cas qui démentait la promesse à l'écran : Apple Intelligence prêt, un fournisseur
    /// distant activé. La feuille des noms affichait « Rien n'est envoyé nulle part » pendant
    /// que la transcription partait chez Anthropic.
    func testWithTheSystemModelReadyARemoteServiceTurnedOnStillSendsTheContent() {
        let route = AnalysisEngine.resolve(
            configuration: .init(isEnabled: true, provider: .anthropic),
            systemAvailability: .available)

        XCTAssertEqual(route.engine, .externalService)
        XCTAssertTrue(route.privacy.leavesTheMac)
        XCTAssertEqual(route.privacy.destination, .host("api.anthropic.com"))
        XCTAssertTrue(route.privacy.statement.contains("api.anthropic.com"))
    }

    func testTheSystemModelKeepsEverythingOnTheMac() {
        let route = AnalysisEngine.resolve(
            configuration: .init(isEnabled: false, provider: .openAI),
            systemAvailability: .available)

        XCTAssertEqual(route.engine, .systemModel)
        XCTAssertFalse(route.privacy.leavesTheMac)
        XCTAssertEqual(route.privacy.destination, .thisMac)
    }

    /// Ollama sur cette machine ne fait rien sortir, même quand le modèle du système manque :
    /// l'ancienne feuille affichait alors à tort l'avertissement orange.
    func testOllamaOnThisMacStaysLocal() {
        let route = AnalysisEngine.resolve(
            configuration: .init(isEnabled: true, provider: .ollama, model: "qwen2.5:14b"),
            systemAvailability: .notEnabled)

        XCTAssertEqual(route.engine, .externalService)
        XCTAssertFalse(route.privacy.leavesTheMac)
        XCTAssertEqual(route.privacy.destination, .thisMac)
        XCTAssertTrue(route.privacy.engineName.contains("qwen2.5:14b"))
    }

    func testOllamaOnAnotherMachineIsALeaving() {
        let route = AnalysisEngine.resolve(
            configuration: .init(
                isEnabled: true, provider: .ollama, endpoint: "http://192.168.1.20:11434/api/chat"),
            systemAvailability: .available)

        XCTAssertTrue(route.privacy.leavesTheMac)
        XCTAssertEqual(route.privacy.destination, .host("192.168.1.20"))
    }

    func testASubscriptionToolSendsTheContentToItsMaker() {
        let claude = AnalysisEngine.resolve(
            configuration: .init(isEnabled: true, provider: .claudeSubscription),
            systemAvailability: .available)
        let codex = AnalysisEngine.resolve(
            configuration: .init(isEnabled: true, provider: .codexSubscription),
            systemAvailability: .available)

        XCTAssertEqual(claude.privacy.destination, .tool(command: "claude", maker: "Anthropic"))
        XCTAssertEqual(codex.privacy.destination, .tool(command: "codex", maker: "OpenAI"))
        XCTAssertTrue(claude.privacy.leavesTheMac)
        XCTAssertTrue(claude.privacy.statement.contains("Anthropic"))
        XCTAssertTrue(claude.privacy.badge.contains("Anthropic"))
    }

    func testWithoutAnyEngineNothingIsSentAndTheReasonIsShown() {
        let route = AnalysisEngine.resolve(
            configuration: .init(isEnabled: false), systemAvailability: .notEnabled)

        XCTAssertFalse(route.engine.canRun)
        XCTAssertFalse(route.privacy.leavesTheMac)
        XCTAssertEqual(route.privacy.statement, LocalIntelligence.Availability.notEnabled.explanation)
    }

    /// La déclaration et le routage viennent du même choix : aucune combinaison de réglages ne
    /// peut annoncer un moteur et en employer un autre.
    func testTheDeclarationAlwaysFollowsTheRouting() {
        let availabilities: [LocalIntelligence.Availability] = [
            .available, .unsupportedDevice, .notEnabled, .modelNotReady, .unavailableOSVersion,
        ]
        for provider in ExternalIntelligence.Provider.allCases {
            for enabled in [true, false] {
                for availability in availabilities {
                    let configuration = ExternalIntelligence.Configuration(
                        isEnabled: enabled, provider: provider)
                    let route = AnalysisEngine.resolve(
                        configuration: configuration, systemAvailability: availability)
                    XCTAssertEqual(
                        route.engine,
                        AnalysisEngine.choice(
                            externalIsEnabled: enabled, systemAvailability: availability))
                    if route.engine == .externalService {
                        XCTAssertEqual(route.privacy.leavesTheMac, configuration.sendsDataOutside)
                    } else {
                        XCTAssertFalse(route.privacy.leavesTheMac)
                    }
                }
            }
        }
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

    /// Sans ces options, le CLAUDE.md global de l'utilisateur, ses crochets et ses compétences
    /// s'appliquaient à chaque analyse (un CLAUDE.md qui impose une langue de réponse l'emporte
    /// sur la langue de la transcription), et le modèle gardait ses outils face à un texte
    /// qu'un tiers a pu dicter dans une vidéo importée.
    func testClaudeCodeRunsWithoutToolsOrPersonalConfiguration() throws {
        let arguments = CommandLineIntelligence.arguments(
            for: .claudeSubscription, instructions: "i", prompt: "- une invite qui commence par un tiret",
            model: "")

        let tools = try XCTUnwrap(arguments.firstIndex(of: "--tools"))
        XCTAssertEqual(arguments[tools + 1], "", "« \"\" » désactive tous les outils")
        XCTAssertTrue(arguments.contains("--safe-mode"), "CLAUDE.md, crochets, compétences écartés")
        XCTAssertFalse(arguments.contains("--bare"), "--bare ne lit pas la connexion par abonnement")
        XCTAssertEqual(
            arguments.suffix(2), ["--", "- une invite qui commence par un tiret"],
            "l'invite suit « -- » : elle ne peut être lue ni comme une option ni comme un outil")
        XCTAssertGreaterThan(
            arguments.firstIndex(of: "--safe-mode") ?? 0, tools + 1,
            "la liste d'outils, variadique, est close par l'option suivante")
    }

    func testCodexRunsInAReadOnlySandboxWithoutSavingTheSession() throws {
        let arguments = CommandLineIntelligence.arguments(
            for: .codexSubscription, instructions: "i", prompt: "p", model: "")

        let sandbox = try XCTUnwrap(arguments.firstIndex(of: "--sandbox"))
        XCTAssertEqual(arguments[sandbox + 1], "read-only")
        XCTAssertTrue(arguments.contains("--ephemeral"), "aucune copie de la transcription dans ~/.codex")
        XCTAssertEqual(arguments.suffix(2), ["--", "i\n\np"])
    }

    /// Les conditions d'Anthropic admettent l'outil officiel, non modifié, connecté par
    /// l'utilisateur lui-même : l'avertissement le dit, et nomme l'éditeur qui reçoit le texte.
    func testTheSubscriptionWarningStatesTheMakersConditions() {
        let claude = ExternalIntelligence.Configuration(isEnabled: true, provider: .claudeSubscription)
        let codex = ExternalIntelligence.Configuration(isEnabled: true, provider: .codexSubscription)
        let format = NSLocalizedString(
            "intelligence.warning.subscriptionTerms", bundle: CoreResources.bundle,
            value:
                "Transcriber runs the official %1$@ tool you installed on this Mac, unmodified, with the account you signed in to it, and never handles your credentials. The transcript is sent to %2$@ under that account's terms and usage limits. This data leaves your Mac.",
            comment: "")

        XCTAssertEqual(claude.warning, String(format: format, "claude", "Anthropic"))
        XCTAssertEqual(codex.warning, String(format: format, "codex", "OpenAI"))
        XCTAssertTrue(claude.warning.contains("Anthropic"), "l'éditeur qui reçoit le texte est nommé")
        XCTAssertTrue(codex.warning.contains("OpenAI"))
    }

    /// « Claude Code (votre abonnement) » promettait un usage de l'abonnement que l'éditeur n'a
    /// pas confirmé pour une application tierce, sans dire qui reçoit la transcription.
    func testTheCommandLineProvidersNameTheCompanyThatReceivesTheTranscript() {
        XCTAssertTrue(
            ExternalIntelligence.Provider.claudeSubscription.displayName.contains("Anthropic"),
            ExternalIntelligence.Provider.claudeSubscription.displayName)
        XCTAssertTrue(
            ExternalIntelligence.Provider.codexSubscription.displayName.contains("OpenAI"),
            ExternalIntelligence.Provider.codexSubscription.displayName)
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

    func testAChosenModelIsPassedToCodexBeforeThePrompt() {
        let arguments = CommandLineIntelligence.arguments(
            for: .codexSubscription, instructions: "i", prompt: "p", model: "gpt-5")
        let model = arguments.firstIndex(of: "--model")
        XCTAssertEqual(model.map { arguments[$0 + 1] }, "gpt-5")
        XCTAssertLessThan(model ?? .max, arguments.firstIndex(of: "--") ?? 0)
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

    // MARK: - Clés d'API

    /// Secrets en mémoire : les tests ne touchent jamais au trousseau de l'utilisateur.
    final class MemorySecrets: SecretBackend, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String]

        init(_ values: [String: String] = [:]) { self.values = values }

        func secret(for account: String) -> String? {
            lock.withLock { values[account] }
        }

        func setSecret(_ value: String, for account: String) {
            lock.withLock { values[account] = value.isEmpty ? nil : value }
        }

        var accounts: Set<String> { lock.withLock { Set(values.keys) } }
    }

    func testEachProviderKeepsItsOwnKey() {
        let keys = APIKeyStore(backend: MemorySecrets())
        keys.setKey("sk-ant-anthropic", for: .anthropic)
        keys.setKey("sk-proj-openai", for: .openAI)

        XCTAssertEqual(keys.key(for: .anthropic), "sk-ant-anthropic")
        XCTAssertEqual(keys.key(for: .openAI), "sk-proj-openai")
        XCTAssertEqual(keys.key(for: .ollama), "", "Ollama ne prend pas de clé")
    }

    /// Passer d'Anthropic à OpenAI puis tester le service transmettait la clé secrète
    /// d'Anthropic aux serveurs d'OpenAI : une seule entrée de trousseau servait aux deux.
    func testSwitchingProviderNeverCarriesTheOtherProvidersKey() {
        let keys = APIKeyStore(backend: MemorySecrets())
        keys.setKey("sk-ant-anthropic", for: .anthropic)
        let anthropic = ExternalIntelligence.Configuration(
            isEnabled: true, provider: .anthropic, apiKey: "sk-ant-anthropic")

        let openAI = anthropic.switched(to: .openAI, keys: keys)
        XCTAssertEqual(openAI.apiKey, "", "aucune clé n'existe encore pour OpenAI")
        XCTAssertEqual(openAI.endpoint, ExternalIntelligence.Provider.openAI.defaultEndpoint)
        XCTAssertTrue(openAI.isEnabled)

        let back = openAI.switched(to: .anthropic, keys: keys)
        XCTAssertEqual(back.apiKey, "sk-ant-anthropic", "la clé d'Anthropic n'a pas été écrasée")
    }

    func testTheLegacyKeyMovesToTheConfiguredProvider() {
        let secrets = MemorySecrets([APIKeyStore.legacyAccount: "abc-123"])
        let keys = APIKeyStore(backend: secrets)

        XCTAssertEqual(keys.migrateLegacyKey(configuredProvider: .anthropic), .anthropic)
        XCTAssertEqual(keys.key(for: .anthropic), "abc-123")
        XCTAssertFalse(secrets.accounts.contains(APIKeyStore.legacyAccount))
    }

    /// Une clé saisie pour un fournisseur pendant qu'un autre était choisi rejoint celui dont
    /// elle porte le préfixe.
    func testTheLegacyKeyGoesToTheProviderItBelongsTo() {
        let keys = APIKeyStore(backend: MemorySecrets([APIKeyStore.legacyAccount: "sk-proj-123"]))

        XCTAssertEqual(keys.migrateLegacyKey(configuredProvider: .anthropic), .openAI)
        XCTAssertEqual(keys.key(for: .openAI), "sk-proj-123")
        XCTAssertEqual(keys.key(for: .anthropic), "")
    }

    func testMigrationNeverOverwritesAnExistingKeyAndRunsOnce() {
        let secrets = MemorySecrets([
            APIKeyStore.legacyAccount: "sk-ant-old", "externalIntelligence.anthropic": "sk-ant-new",
        ])
        let keys = APIKeyStore(backend: secrets)

        keys.migrateLegacyKey(configuredProvider: .anthropic)
        XCTAssertEqual(keys.key(for: .anthropic), "sk-ant-new")
        XCTAssertNil(keys.migrateLegacyKey(configuredProvider: .anthropic), "rien à migrer la seconde fois")
        XCTAssertFalse(secrets.accounts.contains(APIKeyStore.legacyAccount))
    }

    func testAKeyThatCannotBeAttributedIsKept() {
        let secrets = MemorySecrets([APIKeyStore.legacyAccount: "abc-123"])
        let keys = APIKeyStore(backend: secrets)

        XCTAssertNil(keys.migrateLegacyKey(configuredProvider: .ollama))
        XCTAssertTrue(
            secrets.accounts.contains(APIKeyStore.legacyAccount),
            "sans fournisseur à clé choisi ni préfixe connu, la clé n'est pas perdue")
    }

    // MARK: - Erreurs des services

    /// Une clé refusée affichait « Échec du moteur : réponse du service : » suivi de 400 octets
    /// de JSON en anglais.
    func testARefusedKeyIsSaidInPlainWords() {
        let body = Data(
            #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#
                .utf8)
        let error = ExternalIntelligence.serviceError(
            status: 401, data: body, provider: .anthropic, model: "claude-sonnet-5")

        XCTAssertEqual((error as? AnalysisServiceError)?.kind, .keyRefused)
        XCTAssertTrue(error.localizedDescription.contains("Anthropic"))
        XCTAssertFalse(error.localizedDescription.contains("{"), "pas de JSON à l'écran")
    }

    func testAnUnknownOllamaModelNamesTheModel() {
        let body = Data(#"{"error":"model \"qwen9:70b\" not found, try pulling it first"}"#.utf8)
        let error = ExternalIntelligence.serviceError(
            status: 404, data: body, provider: .ollama, model: "qwen9:70b")

        XCTAssertEqual((error as? AnalysisServiceError)?.kind, .unknownModel)
        XCTAssertTrue(error.localizedDescription.contains("qwen9:70b"))
    }

    func testAQuotaOrOverloadIsToldApartFromABug() {
        let quota = ExternalIntelligence.serviceError(
            status: 429, data: Data(), provider: .openAI, model: "gpt-4o-mini")
        let overloaded = ExternalIntelligence.serviceError(
            status: 529, data: Data(), provider: .anthropic, model: "claude-sonnet-5")

        XCTAssertEqual((quota as? AnalysisServiceError)?.kind, .rateLimited)
        XCTAssertEqual((overloaded as? AnalysisServiceError)?.kind, .unavailable)
        XCTAssertTrue(overloaded.localizedDescription.contains("529"))
    }

    func testARejectedRequestKeepsTheServiceExplanationWithoutTheJSON() {
        let body = Data(
            #"{"error":{"message":"This model's maximum context length is 128000 tokens.","type":"invalid_request_error"}}"#
                .utf8)
        let error = ExternalIntelligence.serviceError(
            status: 400, data: body, provider: .openAI, model: "gpt-4o-mini")

        XCTAssertEqual((error as? AnalysisServiceError)?.kind, .rejected)
        XCTAssertTrue(error.localizedDescription.contains("maximum context length is 128000"))
        XCTAssertFalse(error.localizedDescription.contains("invalid_request_error"))
    }

    /// Ollama arrêté affichait « Connexion au serveur impossible » sans nommer Ollama.
    func testAStoppedOllamaIsNamed() {
        let error = ExternalIntelligence.connectionError(
            URLError(.cannotConnectToHost), provider: .ollama, host: "127.0.0.1")
        let expected = NSLocalizedString(
            "intelligence.error.ollamaUnreachable", bundle: CoreResources.bundle,
            value: "Ollama does not answer at this address. Start it, then try again.", comment: "")

        XCTAssertEqual(error.localizedDescription, expected)
    }

    func testAnOfflineMacIsToldSo() {
        let error = ExternalIntelligence.connectionError(
            URLError(.notConnectedToInternet), provider: .openAI, host: "api.openai.com")
        XCTAssertEqual((error as? AnalysisServiceError)?.kind, .offline)
        XCTAssertTrue(error.localizedDescription.contains("OpenAI"))
    }

    func testACancelledRequestIsACancellationNotAFailure() {
        let error = ExternalIntelligence.connectionError(
            URLError(.cancelled), provider: .anthropic, host: "api.anthropic.com")
        XCTAssertTrue(error is CancellationError)
    }

    /// Une réponse coupée par la limite de jetons se lisait comme une réponse complète.
    func testAReplyCutByTheLengthLimitIsFlagged() throws {
        let anthropic = Data(
            #"{"content":[{"type":"text","text":"Début"}],"stop_reason":"max_tokens"}"#.utf8)
        let openAI = Data(
            #"{"choices":[{"message":{"content":"Début"},"finish_reason":"length"}]}"#.utf8)
        let ollama = Data(#"{"message":{"content":"Début"},"done_reason":"length"}"#.utf8)
        let complete = Data(
            #"{"content":[{"type":"text","text":"Fin."}],"stop_reason":"end_turn"}"#.utf8)

        XCTAssertTrue(try ExternalIntelligence.extractCompletion(from: anthropic, provider: .anthropic).isTruncated)
        XCTAssertTrue(try ExternalIntelligence.extractCompletion(from: openAI, provider: .openAI).isTruncated)
        XCTAssertTrue(try ExternalIntelligence.extractCompletion(from: ollama, provider: .ollama).isTruncated)
        XCTAssertFalse(try ExternalIntelligence.extractCompletion(from: complete, provider: .anthropic).isTruncated)
        XCTAssertEqual(try ExternalIntelligence.extractCompletion(from: openAI, provider: .openAI).text, "Début")
    }

    /// Sans fenêtre demandée, Ollama s'en tient à la sienne et coupe le début de l'invite.
    func testOllamaIsAskedForAWindowThatHoldsTheTranscript() throws {
        let request = try ExternalIntelligence.httpRequest(
            for: .init(isEnabled: true, provider: .ollama), instructions: "i", prompt: "p",
            timeout: 30)
        let body = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        let options = try XCTUnwrap(body["options"] as? [String: Any])

        XCTAssertEqual(options["num_ctx"] as? Int, ExternalIntelligence.ollamaContextTokens)
        XCTAssertEqual(ExternalIntelligence.ollamaContextTokens, 8192)
    }

    func testAnthropicLeavesRoomForLongNotes() throws {
        let request = try ExternalIntelligence.httpRequest(
            for: .init(isEnabled: true, provider: .anthropic, apiKey: "k"), instructions: "i",
            prompt: "p", timeout: 30)
        let body = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["max_tokens"] as? Int, 4096)
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "k")
    }

    func testAToolThatReachedItsUsageLimitSaysSo() {
        let error = CommandLineIntelligence.failure(
            detail: "\u{1B}[31mError:\u{1B}[0m Claude AI usage limit reached|1760000000",
            command: "claude", model: "")
        XCTAssertEqual((error as? AnalysisServiceError)?.kind, .rateLimited)
    }

    func testAToolErrorIsShortenedAndCleaned() {
        let noise = (1...30).map { "trace line \($0)" }.joined(separator: "\n")
        let error = CommandLineIntelligence.failure(
            detail: noise + "\n\u{1B}[1mfatal: something broke\u{1B}[0m", command: "codex",
            model: "")
        let message = error.localizedDescription

        XCTAssertFalse(message.contains("\u{1B}"), "les codes de couleur du terminal sont retirés")
        XCTAssertTrue(message.contains("fatal: something broke"), "la dernière ligne, la plus parlante, reste")
        XCTAssertLessThan(message.count, 400)
    }

    /// Les options `--tools ""` et `--safe-mode` n'existent pas dans les versions plus anciennes
    /// de claude. Sortie réelle de commander, sa bibliothèque d'arguments, relevée avec
    /// commander 12 et les options d'un claude antérieur à `--tools`.
    func testAnOutdatedClaudeCodeIsAskedToBeUpdated() {
        let error = CommandLineIntelligence.failure(
            detail: "error: unknown option '--tools'\n", command: "/opt/homebrew/bin/claude",
            model: "")

        XCTAssertEqual((error as? AnalysisServiceError)?.kind, .outdatedTool)
        XCTAssertTrue(error.localizedDescription.contains("claude"))
        XCTAssertTrue(
            error.localizedDescription.contains("unknown option '--tools'"),
            "l'option refusée reste citée pour qui cherche la cause")
        XCTAssertFalse(error.localizedDescription.contains("error:"))
    }

    /// clap, la bibliothèque d'arguments de codex, termine par « For more information, try
    /// '--help'. » : c'était la seule ligne affichée. Le deuxième cas est une sortie réelle de
    /// clap (deno 2.9), codes de couleur compris, qu'il émet même vers un tube.
    func testAnOutdatedCodexIsAskedToBeUpdated() {
        let standard = """
            error: unexpected argument '--ephemeral' found

              tip: to pass '--ephemeral' as a value, use '-- --ephemeral'

            Usage: codex exec [OPTIONS] [PROMPT] [COMMAND]

            For more information, try '--help'.

            """
        let colored =
            "\u{1B}[0m\u{1B}[1m\u{1B}[31merror\u{1B}[0m: unexpected argument '--sandbox' found\n"
        for (detail, option) in [(standard, "--ephemeral"), (colored, "--sandbox")] {
            let error = CommandLineIntelligence.failure(detail: detail, command: "codex", model: "gpt-5")
            let message = error.localizedDescription

            XCTAssertEqual((error as? AnalysisServiceError)?.kind, .outdatedTool, message)
            XCTAssertTrue(message.contains("unexpected argument '\(option)' found"), message)
            XCTAssertFalse(message.contains("For more information"), message)
            XCTAssertFalse(message.contains("\u{1B}"), message)
        }
    }

    /// Hors option inconnue, c'est la ligne d'erreur qui dit la cause, pas le conseil final.
    func testAToolFailureShowsItsErrorLineRatherThanItsLastLine() {
        let detail = """
            error: invalid value 'read-only' for '--sandbox <SANDBOX_MODE>'
              [possible values: workspace-write, danger-full-access]

            For more information, try '--help'.

            """
        let message = CommandLineIntelligence.failure(
            detail: detail, command: "codex", model: ""
        ).localizedDescription

        XCTAssertTrue(
            message.contains("invalid value 'read-only' for '--sandbox <SANDBOX_MODE>'"), message)
        XCTAssertFalse(message.contains("For more information"), message)
    }

    /// claude recopie l'erreur de l'API avec son JSON ; seule l'explication du service s'affiche,
    /// comme pour un appel HTTP direct.
    func testAnAPIErrorRelayedByTheToolKeepsOnlyItsExplanation() {
        let detail =
            #"API Error: 529 {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#
        let message = CommandLineIntelligence.failure(
            detail: detail, command: "claude", model: ""
        ).localizedDescription

        XCTAssertTrue(message.contains("API Error: 529 Overloaded"), message)
        XCTAssertFalse(message.contains("{"), "pas de JSON à l'écran : \(message)")
    }

    /// Un outil qui reprend l'invite dans sa sortie d'erreur ne doit pas faire lire la
    /// transcription comme son message : une réunion sur les quotas passait pour une limite
    /// d'usage atteinte, une phrase sur une option inconnue pour un outil trop ancien.
    func testTheEchoedPromptIsNeverReadAsTheToolsError() {
        let instructions = "You summarize the transcript."
        let prompt = """
            Speaker 1: Le quota de logements sociaux est atteint dans le quartier.
            Speaker 2: error: unknown option, affichait l'écran de la borne.
            """
        let detail = "user\n\(instructions)\n\n\(prompt)\nERROR: stream disconnected before completion\n"

        let error = CommandLineIntelligence.failure(
            detail: detail, command: "codex", model: "", sent: instructions + "\n" + prompt)
        let message = error.localizedDescription

        XCTAssertNil(error as? AnalysisServiceError, "ni limite d'usage ni outil trop ancien : \(message)")
        XCTAssertTrue(message.contains("stream disconnected before completion"), message)
        XCTAssertFalse(message.contains("quota"), message)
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

/// Répondeur de test : rend les réponses prévues, garde les invites reçues, et peut attendre
/// avant de répondre pour laisser le temps d'annuler.
actor ScriptedResponder: AnalysisResponder {
    private var replies: [AnalysisCompletion]
    private let fallback: @Sendable (IntelligencePrompts.Request) -> String
    private let delay: UInt64
    private(set) var requests: [IntelligencePrompts.Request] = []

    init(
        replies: [String] = [], truncated: Bool = false, delayMilliseconds: UInt64 = 0,
        fallback: @escaping @Sendable (IntelligencePrompts.Request) -> String = { _ in "Réponse." }
    ) {
        self.replies = replies.map { AnalysisCompletion(text: $0, isTruncated: truncated) }
        self.fallback = fallback
        self.delay = delayMilliseconds
    }

    func respond(to request: IntelligencePrompts.Request) async throws -> AnalysisCompletion {
        requests.append(request)
        if delay > 0 { try await Task.sleep(nanoseconds: delay * 1_000_000) }
        if !replies.isEmpty { return replies.removeFirst() }
        return AnalysisCompletion(text: fallback(request))
    }
}

/// Répondeur qui refuse une tranche donnée (toutes quand `refusedPart` est nil), comme le
/// garde-fou du modèle de macOS.
actor RefusingResponder: AnalysisResponder {
    private let refusedPart: Int?

    init(refusedPart: Int?) { self.refusedPart = refusedPart }

    func respond(to request: IntelligencePrompts.Request) async throws -> AnalysisCompletion {
        if request.instructions.contains("combine") {
            return AnalysisCompletion(text: "Résumé fusionné.")
        }
        if let refusedPart, !request.prompt.contains("part \(refusedPart) of") {
            return AnalysisCompletion(text: "Résumé partiel.")
        }
        throw TranscriberError.contentRefused
    }
}

/// Exécution des analyses : ce que chaque moteur lit, en combien de passages, et ce qui en
/// est dit à l'utilisateur.
final class AnalysisRunnerRegressionTests: XCTestCase {

    /// Transcription d'environ `characters` caractères, un passage distinctif au milieu.
    private func longDocument(characters: Int, language: String = "fr", marker: String? = nil)
        -> TranscriptDocument
    {
        var recording = Recording(id: 1, sourcePath: "/tmp/long.wav", title: "Long", duration: 7200)
        recording.language = language
        let speakers = [
            Speaker(id: 10, recordingId: 1, engineLabel: "S1", displayName: "", colorIndex: 0),
            Speaker(id: 11, recordingId: 1, engineLabel: "S2", displayName: "", colorIndex: 1),
        ]
        let sentence = "Nous parlons du calendrier des travaux et de la réunion du conseil de quartier."
        let count = max(1, characters / (sentence.count + 14))
        var segments: [Segment] = []
        for index in 0..<count {
            let text = (marker != nil && index == count / 2) ? marker! : "\(sentence) (\(index))"
            segments.append(
                Segment(
                    id: Int64(index + 1), recordingId: 1, speakerId: index % 2 == 0 ? 10 : 11,
                    start: Double(index) * 6, end: Double(index) * 6 + 5, text: text,
                    orderIndex: index))
        }
        return TranscriptDocument(recording: recording, speakers: speakers, segments: segments)
    }

    private func runner(
        _ responder: ScriptedResponder, window: AnalysisWindow = .systemModel,
        engine: AnalysisEngine = .systemModel
    ) -> AnalysisRunner {
        let configuration = ExternalIntelligence.Configuration(
            isEnabled: engine == .externalService, provider: .anthropic)
        let route = AnalysisEngine.Route(
            engine: engine, configuration: configuration,
            privacy: AnalysisEngine.privacy(of: engine, configuration: configuration))
        return AnalysisRunner(route: route, responder: responder, window: window)
    }

    // MARK: - Budget selon le moteur

    func testEachEngineGetsTheWindowItCanRead() {
        func window(_ provider: ExternalIntelligence.Provider, enabled: Bool = true) -> AnalysisWindow {
            AnalysisWindow.for(
                AnalysisEngine.resolve(
                    configuration: .init(isEnabled: enabled, provider: provider),
                    systemAvailability: .available))
        }
        XCTAssertEqual(window(.ollama, enabled: false), .systemModel)
        XCTAssertEqual(window(.ollama), .localService)
        for provider in [ExternalIntelligence.Provider.anthropic, .openAI, .claudeSubscription, .codexSubscription] {
            XCTAssertEqual(window(provider), .largeContext)
        }
        XCTAssertGreaterThan(AnalysisWindow.largeContext.summary, 50_000)
        XCTAssertEqual(AnalysisWindow.systemModel.summary, LocalIntelligence.Budget.summary)
    }

    /// Une heure de réunion se lit d'un bloc avec un modèle à grande fenêtre ; elle était
    /// réduite à 6 500 caractères quel que soit le moteur choisi.
    func testALargeContextEngineReadsAnHourInOnePass() async throws {
        let responder = ScriptedResponder(replies: ["Résumé complet."])
        let document = longDocument(characters: 50_000)

        let result = try await runner(responder, window: .largeContext, engine: .externalService)
            .summarize(document)

        let requests = await responder.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(result.coverage.isComplete)
        XCTAssertNil(result.coverage.notice)
        XCTAssertTrue(requests[0].prompt.contains("(400)"), "le milieu de la transcription est lu")
        XCTAssertEqual(result.value, "Résumé complet.")
    }

    // MARK: - Lecture par tranches

    func testAShortTranscriptIsReadInOnePass() async throws {
        let responder = ScriptedResponder(replies: ["Court."])
        let document = longDocument(characters: 2_000)
        let result = try await runner(responder).summarize(document)

        let requests = await responder.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(result.coverage.isComplete)
        XCTAssertEqual(result.coverage.passes, 1)
        let names = document.speakers.map(\.resolvedName).joined(separator: ", ")
        XCTAssertTrue(
            requests.first?.prompt.contains("exactly 2 speakers: \(names)") ?? false,
            "le nombre de locuteurs et leurs étiquettes sont dits au modèle")
    }

    /// Avec le modèle de macOS, une transcription longue est résumée tranche par tranche, puis
    /// les résumés sont fusionnés : aucune décision prise au milieu n'est sautée.
    func testALongTranscriptIsSummarizedPartByPartWithTheSystemModel() async throws {
        let responder = ScriptedResponder(fallback: { request in
            request.instructions.contains("combine") ? "Résumé fusionné." : "Résumé partiel."
        })
        let document = longDocument(characters: 40_000)

        let result = try await runner(responder).summarize(document)

        let requests = await responder.requests
        let partials = requests.filter { $0.prompt.contains("This is part") }
        XCTAssertGreaterThanOrEqual(partials.count, 6)
        XCTAssertTrue(partials.allSatisfy { $0.prompt.count <= LocalIntelligence.Budget.summary + 1_500 })
        XCTAssertTrue(partials.first?.prompt.contains("part 1 of \(partials.count)") ?? false)
        XCTAssertEqual(requests.count, partials.count + 1, "une fusion finale")
        XCTAssertEqual(result.value, "Résumé fusionné.")
        XCTAssertTrue(result.coverage.isComplete, "chaque tranche a été lue")
        XCTAssertEqual(result.coverage.passes, partials.count)
    }

    /// Au-delà du nombre de tranches permis, chaque tranche est condensée et l'utilisateur
    /// apprend quelle part de la transcription a été lue.
    func testBeyondTheMaximumNumberOfPartsTheCoverageIsStated() async throws {
        let responder = ScriptedResponder(fallback: { _ in "Résumé." })
        let document = longDocument(characters: 200_000)

        let result = try await runner(responder).summarize(document)

        let partials = await responder.requests.filter { $0.prompt.contains("This is part") }
        XCTAssertEqual(partials.count, AnalysisWindow.systemModel.maximumParts)
        XCTAssertFalse(result.coverage.isComplete)
        XCTAssertLessThan(result.coverage.fraction, 0.6)
        let percent = Int((result.coverage.fraction * 100).rounded())
        XCTAssertTrue(
            result.coverage.notice?.contains("\(percent)") ?? false,
            "la part lue est dite : \(result.coverage.notice ?? "rien")")
    }

    func testTheDigestOfALongTranscriptMergesItsParts() async throws {
        // Chaque tranche rapporte une décision qui lui est propre, nommée d'après le premier
        // segment qu'elle contient, et une décision commune à toutes.
        let responder = ScriptedResponder(fallback: { request in
            if request.instructions.contains("combine") { return "Synthèse fusionnée." }
            let first = request.prompt.range(of: #"\(\d+\)"#, options: .regularExpression)
                .map { String(request.prompt[$0]) } ?? "?"
            return """
                SUMMARY
                Partie \(first).
                DECISIONS
                - Décision \(first)
                - Voter le budget en juin
                ACTIONS
                - Action \(first)
                """
        })
        let document = longDocument(characters: 30_000)

        let result = try await runner(responder).digest(document)

        let partials = await responder.requests.filter { $0.prompt.contains("DECISIONS") }.count
        XCTAssertGreaterThan(partials, 1)
        XCTAssertEqual(result.value.decisions.first, "Décision (0)")
        XCTAssertEqual(
            result.value.decisions.filter { $0 == "Voter le budget en juin" }.count, 1,
            "une décision rapportée par deux tranches n'est listée qu'une fois")
        XCTAssertEqual(result.value.actions.count, partials)
        XCTAssertEqual(result.value.summary, "Synthèse fusionnée.")
        XCTAssertTrue(result.coverage.isComplete)
    }

    /// Une question sur une longue transcription lit les passages les plus proches d'elle,
    /// au lieu d'un échantillon régulier qui saute le passage qui y répond.
    func testAQuestionOnALongTranscriptReadsThePassagesClosestToIt() async throws {
        guard SemanticIndex.isAvailable(for: "fr") else {
            throw XCTSkip("Le plongement de mots français du système est indisponible ici.")
        }
        let marker = "L'apiculteur entretient trois ruches au fond du jardin depuis le printemps."
        let responder = ScriptedResponder(replies: ["Trois ruches [6:00]."])
        let document = longDocument(characters: 60_000, marker: marker)

        let result = try await runner(responder).answer(
            question: "Combien de ruches l'apiculteur entretient-il ?", in: document)

        let prompt = await responder.requests.first?.prompt ?? ""
        XCTAssertTrue(prompt.contains(marker), "le passage qui répond est dans l'invite")
        XCTAssertFalse(result.coverage.isComplete)
        XCTAssertNotNil(result.coverage.notice)
    }

    // MARK: - Annulation, troncature, absence de moteur

    func testCancellingStopsBeforeTheNextPart() async throws {
        let responder = ScriptedResponder(delayMilliseconds: 200, fallback: { _ in "Résumé." })
        let document = longDocument(characters: 40_000)
        let analysis = runner(responder)

        let task = Task { try await analysis.summarize(document) }
        try await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("une analyse annulée ne rend pas de résultat")
        } catch {
            XCTAssertTrue(error is CancellationError, "reçu \(error)")
        }
        let count = await responder.requests.count
        XCTAssertLessThanOrEqual(count, 1, "aucune tranche n'est lancée après l'annulation")
    }

    /// Deux essais qui recopient la transcription sans marqueur ne deviennent pas une synthèse.
    func testACopiedTranscriptIsNeverShownAsTheDigestSummary() async throws {
        let document = longDocument(characters: 2_500)
        let copy = TranscriptLines(document, timecodes: true).joined
        let responder = ScriptedResponder(replies: [copy, copy])

        let result = try await runner(responder).digest(document)

        let count = await responder.requests.count
        XCTAssertEqual(count, 2, "la recopie déclenche le second essai")
        XCTAssertTrue(result.value.isEmpty, "une transcription recopiée n'est pas une synthèse")
    }

    /// Une tranche que le garde-fou refuse ne fait pas échouer toute l'analyse : elle est
    /// sautée, et la part lue le dit.
    func testARefusedPartIsSkippedAndTheCoverageSaysSo() async throws {
        let responder = RefusingResponder(refusedPart: 2)
        let document = longDocument(characters: 40_000)
        let configuration = ExternalIntelligence.Configuration()
        let analysis = AnalysisRunner(
            route: .init(
                engine: .systemModel, configuration: configuration,
                privacy: AnalysisEngine.privacy(of: .systemModel, configuration: configuration)),
            responder: responder, window: .systemModel)

        let result = try await analysis.summarize(document)

        XCTAssertEqual(result.value, "Résumé fusionné.")
        XCTAssertFalse(result.coverage.isComplete)
        XCTAssertNotNil(result.coverage.notice)
    }

    func testWhenEveryPartIsRefusedTheRefusalIsReported() async throws {
        let responder = RefusingResponder(refusedPart: nil)
        let configuration = ExternalIntelligence.Configuration()
        let analysis = AnalysisRunner(
            route: .init(
                engine: .systemModel, configuration: configuration,
                privacy: AnalysisEngine.privacy(of: .systemModel, configuration: configuration)),
            responder: responder, window: .systemModel)

        do {
            _ = try await analysis.summarize(longDocument(characters: 40_000))
            XCTFail("toutes les tranches refusées : l'analyse échoue")
        } catch let error as TranscriberError {
            XCTAssertEqual(error.errorDescription, TranscriberError.contentRefused.errorDescription)
        }
    }

    func testATruncatedAnswerIsReported() async throws {
        let responder = ScriptedResponder(replies: ["Une réponse coupée"], truncated: true)
        let result = try await runner(responder, window: .largeContext, engine: .externalService)
            .summarize(longDocument(characters: 3_000))

        XCTAssertTrue(result.isTruncated)
        XCTAssertNotNil(result.truncationNotice)
    }

    func testWithoutAnEngineTheReasonIsThrown() async throws {
        let responder = ScriptedResponder()
        let analysis = runner(responder, engine: .none("Aucun moteur."))

        do {
            _ = try await analysis.summarize(longDocument(characters: 1_000))
            XCTFail("sans moteur, l'analyse échoue")
        } catch let error as TranscriberError {
            XCTAssertEqual(
                error.errorDescription,
                TranscriberError.modelUnavailable("Aucun moteur.").errorDescription)
        }
        let count = await responder.requests.count
        XCTAssertEqual(count, 0)
    }

    // MARK: - Titre, mots clés, traduction

    func testTitleAndKeywordsGoThroughTheChosenEngine() async throws {
        let responder = ScriptedResponder(replies: [
            "TITLE: « Le jardin partagé du canal »\nKEYWORDS: jardin, abeilles, jardin, mairie"
        ])
        let result = try await runner(responder, window: .largeContext, engine: .externalService)
            .titleAndKeywords(longDocument(characters: 4_000))

        XCTAssertEqual(result.value.title, "Le jardin partagé du canal")
        XCTAssertEqual(result.value.keywords, ["jardin", "abeilles", "mairie"])
    }

    func testATranscriptIsTranslatedSegmentBySegment() async throws {
        var recording = Recording(id: 1, sourcePath: "/tmp/a.wav", title: "A", duration: 30)
        recording.language = "fr"
        let segments = ["Bonjour.", "Merci d'être venu.", "Parlons du jardin."].enumerated().map {
            Segment(
                id: Int64($0.offset + 1), recordingId: 1, start: Double($0.offset),
                end: Double($0.offset) + 1, text: $0.element, orderIndex: $0.offset)
        }
        let document = TranscriptDocument(recording: recording, segments: segments)
        // Le modèle oublie la troisième ligne : elle est redemandée seule.
        let responder = ScriptedResponder(replies: [
            "1: Hello.\n2: Thank you for coming.", "1: Let's talk about the garden.",
        ])

        let result = try await runner(responder, window: .largeContext, engine: .externalService)
            .translate(document, to: "en")

        XCTAssertEqual(result.value.segments[1], "Hello.")
        XCTAssertEqual(result.value.segments[2], "Thank you for coming.")
        XCTAssertEqual(result.value.segments[3], "Let's talk about the garden.")
        XCTAssertTrue(result.value.missingSegmentIds.isEmpty)
        let first = await responder.requests.first
        XCTAssertTrue(first?.prompt.contains("English") ?? false, "la langue cible est nommée")
    }

    func testASegmentTheModelNeverTranslatesIsReportedMissing() async throws {
        var recording = Recording(id: 1, sourcePath: "/tmp/a.wav", title: "A", duration: 30)
        recording.language = "fr"
        let document = TranscriptDocument(
            recording: recording,
            segments: [Segment(id: 7, recordingId: 1, start: 0, end: 1, text: "Bonjour.", orderIndex: 0)])
        let responder = ScriptedResponder(replies: ["Je ne peux pas.", "Toujours pas."])

        let result = try await runner(responder, window: .largeContext, engine: .externalService)
            .translate(document, to: "en")

        XCTAssertEqual(result.value.missingSegmentIds, [7])
        XCTAssertNil(result.value.segments[7])
    }

    // MARK: - Langues du modèle de macOS

    /// Seize des vingt-cinq langues de transcription ne sont pas revendiquées par le modèle de
    /// macOS (mesuré : polonais, tchèque, russe, ukrainien…). Le résultat n'échoue pas, mais
    /// il n'est pas garanti : l'utilisateur doit le savoir avant de s'y fier.
    func testTheSystemModelWarnsAboutALanguageItDoesNotSupport() {
        XCTAssertNotNil(
            AnalysisRunner.languageNotice(code: "pl", engine: .systemModel, supports: { _ in false }))
        XCTAssertNil(
            AnalysisRunner.languageNotice(code: "fr", engine: .systemModel, supports: { _ in true }))
        XCTAssertNil(
            AnalysisRunner.languageNotice(
                code: "pl", engine: .externalService, supports: { _ in false }),
            "un service externe n'est pas concerné par la liste du modèle de macOS")
        XCTAssertNil(
            AnalysisRunner.languageNotice(code: nil, engine: .systemModel, supports: { _ in false }))
    }

    /// Le modèle de macOS est réellement interrogé : la liste qu'il revendique dépend du
    /// système, seul le français, langue de référence des mesures, est vérifié.
    func testTheSystemModelIsAskedWhichLanguagesItSupports() throws {
        guard LocalIntelligence.availability.isAvailable else {
            throw XCTSkip("Le modèle de langue du système est indisponible ici.")
        }
        XCTAssertEqual(LocalIntelligence.supportsLanguage("fr"), true)
        XCTAssertNotNil(LocalIntelligence.supportsLanguage("pl"))
    }

    func testTheLanguageNoticeNamesTheLanguage() {
        let notice = AnalysisRunner.languageNotice(
            code: "pl", engine: .systemModel, supports: { _ in false })
        XCTAssertTrue(notice?.contains(LanguageDetector.displayName(for: "pl")) ?? false)
    }

    // MARK: - Noms des locuteurs

    func testSpeakerNameProposalsCarryTheNameShownToday() async throws {
        let recording = Recording(id: 1, sourcePath: "/tmp/n.wav", title: "N")
        let speakers = [
            Speaker(id: 10, recordingId: 1, engineLabel: "S1", displayName: "", colorIndex: 0),
            Speaker(id: 11, recordingId: 1, engineLabel: "S2", displayName: "", colorIndex: 1),
        ]
        let segments = [
            Segment(
                id: 1, recordingId: 1, speakerId: 10, start: 0, end: 3,
                text: "Bonjour, je suis Marie Dupont.", orderIndex: 0),
            Segment(
                id: 2, recordingId: 1, speakerId: 11, start: 3, end: 6,
                text: "Enchanté Marie, moi c'est Paul.", orderIndex: 1),
        ]
        let document = TranscriptDocument(recording: recording, speakers: speakers, segments: segments)
        let responder = ScriptedResponder(replies: ["SPEAKER_01: Marie Dupont\nSPEAKER_02: Paul"])

        let result = try await runner(responder).identifySpeakerNames(document)

        XCTAssertEqual(result.value.map(\.name), ["Marie Dupont", "Paul"])
        XCTAssertEqual(result.value.last?.currentName, speakers[1].resolvedName)
    }

    /// La déduction des noms ne lit que le début et la fin d'une longue transcription :
    /// annoncer « des passages pris à intervalles réguliers » faisait croire qu'un nom prononcé
    /// au milieu avait pu être trouvé.
    func testSpeakerNamesReadOnlyTheBeginningAndTheEndAndSaySo() async throws {
        let marker = "Au milieu, Bernadette Lafont prend la parole."
        let responder = ScriptedResponder(replies: ["SPEAKER_01: unknown"])
        let document = longDocument(characters: 60_000, marker: marker)

        let result = try await runner(responder).identifySpeakerNames(document)

        let prompt = await responder.requests.first?.prompt ?? ""
        XCTAssertFalse(prompt.contains(marker), "le milieu n'est pas lu")
        XCTAssertEqual(result.coverage.method, .beginningAndEnd)
        let percent = max(1, Int((result.coverage.fraction * 100).rounded()))
        let expected = String(
            format: NSLocalizedString(
                "analysis.coverage.beginningAndEnd", bundle: CoreResources.bundle,
                value: "Based on an excerpt, %lld%% of the transcript: its beginning and its end.",
                comment: ""), percent)
        XCTAssertEqual(result.coverage.notice, expected)
    }
}
