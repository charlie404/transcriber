import AVFoundation
import FluidAudio
import Foundation
import IOKit.hid
import XCTest

@testable import TranscriberCore

/// Non-régressions du lot « automation » : verrou de téléchargement, script de fin de
/// traitement, frontière MCP, ligne de commande et français des ressources du cœur.
final class AutomationRegressionTests: XCTestCase {

    private var previousOfflineMode = false
    private var previousConsent = false

    override func setUp() {
        super.setUp()
        previousOfflineMode = ModelHub.offlineMode
        previousConsent = ModelCatalog.downloadsAllowed
    }

    override func tearDown() {
        // Le verrou est un état global du processus : le laisser armé ferait échouer les
        // suites suivantes pour une raison sans rapport avec ce qu'elles testent.
        ModelHub.offlineMode = previousOfflineMode
        // L'accord aussi : laissé donné, un moteur préparé par une suite suivante sans
        // dossier de modèles isolé installerait son modèle dans l'espace de travail réel.
        ModelCatalog.setDownloadsAllowed(previousConsent)
        super.tearDown()
    }

    // MARK: - Verrou de téléchargement des modèles

    func testRefusingDownloadsArmsTheOfflineLockOfTheEngines() {
        ModelCatalog.setDownloadsAllowed(false)
        XCTAssertTrue(ModelHub.offlineMode)
        XCTAssertFalse(ModelCatalog.downloadsAllowed)

        // Le verrou des moteurs reste armé même quand l'utilisateur permet les
        // téléchargements. Seul le catalogue télécharge, à une révision figée et vérifiée ;
        // l'accord ne gouverne plus que ses téléchargements automatiques.
        ModelCatalog.setDownloadsAllowed(true)
        XCTAssertTrue(ModelHub.offlineMode)
        XCTAssertTrue(ModelCatalog.downloadsAllowed)
    }

    func testFailedInstallLeavesTheOfflineLockAsItWas() async {
        ModelCatalog.setDownloadsAllowed(false)
        let unknown = ModelDescriptor(
            id: "modele-inconnu", name: "Modèle inconnu", role: .transcription, details: "",
            approximateSizeMB: 0, directory: URL(fileURLWithPath: "/dev/null"))
        do {
            try await ModelCatalog.install(unknown)
            XCTFail("l'installation d'un modèle inconnu doit échouer")
        } catch {
            XCTAssertFalse(ModelCatalog.downloadsAllowed)
        }
    }

    // MARK: - Script de fin de traitement

    func testStopsAScriptThatNeverReadsItsStandardInput() async throws {
        let directory = try makeTemporaryDirectory()
        let script = try makeScript(
            in: directory, body: "sleep 10\n", named: "sourd.sh")

        let started = Date()
        let outcomes = await ScriptRunner().run(
            [script], for: makeLargeDocument(), workspace: Workspace(root: directory), timeout: 1)
        let elapsed = Date().timeIntervalSince(started)

        let outcome = try XCTUnwrap(outcomes.first)
        XCTAssertFalse(outcome.succeeded)
        // Le JSON dépasse les 64 Kio d'un tube : avant correction, l'écriture bloquait et le
        // garde-temps n'était armé qu'à la sortie du script, dix secondes plus tard.
        XCTAssertLessThan(elapsed, 5)
    }

    func testKeepsTheOutputOfAScriptThatWritesMoreThanAPipeHolds() async throws {
        let directory = try makeTemporaryDirectory()
        let script = try makeScript(
            in: directory,
            body: """
                cat > /dev/null
                i=0
                while [ $i -lt 4000 ]; do
                  echo "0123456789012345678901234567890123456789012345678901234567890123"
                  i=$((i + 1))
                done
                """,
            named: "bavard.sh")

        let outcomes = await ScriptRunner().run(
            [script], for: makeLargeDocument(), workspace: Workspace(root: directory), timeout: 20)

        let outcome = try XCTUnwrap(outcomes.first)
        XCTAssertTrue(outcome.succeeded, outcome.errorOutput)
        XCTAssertGreaterThan(outcome.output.utf8.count, 64 * 1024)
    }

    func testSurvivesAScriptThatExitsWithoutReadingItsStandardInput() async throws {
        let directory = try makeTemporaryDirectory()
        let script = try makeScript(in: directory, body: "exit 0\n", named: "pressé.sh")

        let outcomes = await ScriptRunner().run(
            [script], for: makeLargeDocument(), workspace: Workspace(root: directory), timeout: 10)

        // Sans F_SETNOSIGPIPE, l'écriture sur un tube que le script vient de fermer tue le
        // processus hôte par SIGPIPE : ce test n'atteignait même pas son assertion.
        let outcome = try XCTUnwrap(outcomes.first)
        XCTAssertTrue(outcome.succeeded, outcome.errorOutput)
    }

    // MARK: - Environnement et échecs des scripts

    func testScriptGetsItsHomeIdentityTemporaryFolderAndAUTF8Locale() async throws {
        let directory = try makeTemporaryDirectory()
        let script = try makeScript(
            in: directory,
            body: """
                cat > /dev/null
                echo "home=$HOME"
                echo "user=$USER"
                echo "logname=$LOGNAME"
                echo "tmp=$TMPDIR"
                echo "lang=$LANG"
                if [ -x ./environnement.sh ]; then echo "cwd=script"; fi
                echo "upper=$(printf 'é' | tr '[:lower:]' '[:upper:]')"
                """,
            named: "environnement.sh")

        let outcomes = await ScriptRunner().run(
            [script], for: makeLargeDocument(), workspace: Workspace(root: directory), timeout: 20)

        let outcome = try XCTUnwrap(outcomes.first)
        XCTAssertTrue(outcome.succeeded, outcome.errorOutput)
        var values: [String: String] = [:]
        for line in outcome.output.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { values[parts[0]] = parts[1] }
        }
        XCTAssertEqual(values["home"], NSHomeDirectory())
        XCTAssertEqual(values["user"], NSUserName())
        XCTAssertEqual(values["logname"], NSUserName())
        XCTAssertFalse((values["tmp"] ?? "").isEmpty)
        XCTAssertTrue(values["lang"]?.hasSuffix(".UTF-8") == true, "\(values)")
        // Le script s'exécute depuis son dossier : un chemin relatif y désigne ses voisins.
        XCTAssertEqual(values["cwd"], "script")
        XCTAssertEqual(values["upper"], "É")
    }

    func testScriptVariablesAreTheDocumentedOnesAndAvoidTheCommandLineNames() {
        let environment = ScriptRunner.environment(
            for: makeLargeDocument(), workspace: Workspace(root: URL(fileURLWithPath: "/tmp/ws")))
        let documented = Set(PostProcessingScript.environmentVariables.map(\.name))
        XCTAssertEqual(Set(environment.keys.filter { $0.hasPrefix("TRANSCRIBER_") }), documented)
        XCTAssertTrue(PostProcessingScript.environmentVariables.allSatisfy { !$0.summary.isEmpty })
        // `transcriber` lit ces deux noms comme une langue imposée et un nombre de locuteurs.
        XCTAssertNil(environment["TRANSCRIBER_LANGUAGE"])
        XCTAssertNil(environment["TRANSCRIBER_SPEAKERS"])
    }

    func testFailureSummaryGivesTheCodeAndTheFirstErrorLine() async throws {
        let directory = try makeTemporaryDirectory()
        let script = try makeScript(
            in: directory,
            body: "cat > /dev/null\necho '' >&2\necho 'notes.md introuvable' >&2\nexit 3\n",
            named: "échoue.sh")

        let outcomes = await ScriptRunner().run(
            [script], for: makeLargeDocument(), workspace: Workspace(root: directory), timeout: 20)

        let summary = try XCTUnwrap(outcomes.first?.failureSummary)
        XCTAssertTrue(summary.contains("échoue.sh"), summary)
        XCTAssertTrue(summary.contains("3"), summary)
        XCTAssertTrue(summary.contains("notes.md introuvable"), summary)

        let success = try makeScript(in: directory, body: "cat > /dev/null\n", named: "ok.sh")
        let passed = await ScriptRunner().run(
            [success], for: makeLargeDocument(), workspace: Workspace(root: directory), timeout: 20)
        XCTAssertNil(passed.first?.failureSummary)
    }

    func testFailureSummaryOfAScriptStoppedAtTheTimeLimitSaysSo() async throws {
        let directory = try makeTemporaryDirectory()
        // Ce qu'un script écrit avant de dépasser le délai venait en tête de la sortie
        // d'erreur : le résumé montrait « Uploading… » et taisait la cause de l'échec.
        let script = try makeScript(
            in: directory, body: "cat > /dev/null\necho 'Uploading…' >&2\nsleep 10\n",
            named: "lent.sh")

        let outcomes = await ScriptRunner().run(
            [script], for: makeLargeDocument(), workspace: Workspace(root: directory), timeout: 1)

        let outcome = try XCTUnwrap(outcomes.first)
        let summary = try XCTUnwrap(outcome.failureSummary)
        let notice = String(
            format: NSLocalizedString(
                "script.timedOut", bundle: CoreResources.bundle,
                value: "The script ran longer than %lld seconds and was stopped.", comment: ""),
            Int64(1))
        XCTAssertTrue(summary.contains(notice), summary)
        XCTAssertTrue(summary.contains("lent.sh"), summary)
        // La sortie du script reste disponible pour qui veut la lire en entier.
        XCTAssertTrue(outcome.errorOutput.contains("Uploading…"), outcome.errorOutput)
    }

    func testFailureSummaryOfAScriptKilledByASignalNamesTheSignal() async throws {
        let directory = try makeTemporaryDirectory()
        let script = try makeScript(
            in: directory, body: "cat > /dev/null\nkill -SEGV $$\n", named: "plante.sh")

        let outcomes = await ScriptRunner().run(
            [script], for: makeLargeDocument(), workspace: Workspace(root: directory), timeout: 20)

        // Le numéro du signal passait pour un code de sortie : « failed with code 11 ».
        let summary = try XCTUnwrap(outcomes.first?.failureSummary)
        let notice = String(
            format: NSLocalizedString(
                "script.signal", bundle: CoreResources.bundle,
                value: "The script was stopped by signal %lld (%@).", comment: ""),
            Int64(SIGSEGV), "SIGSEGV")
        XCTAssertTrue(summary.contains(notice), summary)
    }

    // MARK: - Pédale de transcription

    func testPedalListeningNeverOpensAKeyboard() {
        for criterion in FootPedalController.matchingCriteria {
            let isKeyboard =
                criterion[kIOHIDDeviceUsagePageKey] == kHIDPage_GenericDesktop
                && [kHIDUsage_GD_Keyboard, kHIDUsage_GD_Keypad].contains(
                    criterion[kIOHIDDeviceUsageKey] ?? -1)
            XCTAssertFalse(isKeyboard, "\(criterion)")
            // Sans page d'usage, un critère ouvrirait tout ce qu'expose un fabricant,
            // interface clavier comprise, et ferait demander la surveillance de l'entrée.
            XCTAssertNotNil(criterion[kIOHIDDeviceUsagePageKey], "\(criterion)")
        }
    }

    func testVecInfinityIsRecognisedAsAPedal() {
        let vec = FootPedalController.DeviceDescription(
            vendorID: 0x05F3, productID: 0x00FF, usagePage: kHIDPage_Consumer,
            usage: kHIDUsage_Csmr_ProgrammableButtons, product: "VEC USB Footpedal")
        XCTAssertEqual(FootPedalController.kind(of: vec), .pedal)
    }

    func testAKeyboardFootSwitchIsSpottedButNeverTreatedAsAPedal() {
        let footSwitch = FootPedalController.DeviceDescription(
            vendorID: 0x0C45, productID: 0x7403, usagePage: kHIDPage_GenericDesktop,
            usage: kHIDUsage_GD_Keyboard, product: "FootSwitch")
        XCTAssertEqual(FootPedalController.kind(of: footSwitch), .keyboardPedal)

        let keyboard = FootPedalController.DeviceDescription(
            vendorID: 0x05AC, productID: 0x0342, usagePage: kHIDPage_GenericDesktop,
            usage: kHIDUsage_GD_Keyboard, product: "Apple Internal Keyboard / Trackpad")
        XCTAssertEqual(FootPedalController.kind(of: keyboard), .other)

        for device in FootPedalController.keyboardPedals() {
            XCTAssertEqual(FootPedalController.kind(of: device), .keyboardPedal)
        }
    }

    func testPedalPressesFollowTheMappingAndItsUpdatesWithoutRestart() {
        let received = ActionCollector()
        let controller = FootPedalController(mapping: .default) { action, pressed in
            if pressed { received.append(action) }
        }
        let button = UInt32(kHIDPage_Button)
        controller.handleButton(
            usagePage: button, usage: 1, pressed: true, deviceName: "VEC USB Footpedal")
        controller.updateMapping(.init(left: "pause", middle: "play", right: "forward"))
        controller.handleButton(usagePage: button, usage: 1, pressed: true, deviceName: nil)
        controller.handleButton(usagePage: button, usage: 1, pressed: false, deviceName: nil)
        // Une frappe de clavier n'est pas une pédale.
        controller.handleButton(
            usagePage: UInt32(kHIDPage_KeyboardOrKeypad), usage: 4, pressed: true, deviceName: nil)

        XCTAssertEqual(received.actions, [.rewind, .pause])
        XCTAssertEqual(controller.lastButton, 1)
        XCTAssertEqual(controller.connectedDeviceName, "VEC USB Footpedal")
        XCTAssertEqual(controller.currentMapping.left, "pause")
    }

    // MARK: - Frontière MCP

    func testReassignSegmentRejectsAnUnreadableSpeakerId() throws {
        let (server, recordingId) = try makeServer()
        let segmentId = try firstSegmentId(of: server, recordingId: recordingId)
        let before = try server.call(tool: "get_transcript", arguments: ["recording_id": recordingId])

        XCTAssertThrowsError(
            try server.call(
                tool: "reassign_segment",
                arguments: ["segment_id": segmentId, "speaker_id": "Marie"]))

        let after = try server.call(tool: "get_transcript", arguments: ["recording_id": recordingId])
        XCTAssertEqual(before, after)
    }

    func testReassignSegmentDetachesOnlyWhenTheSpeakerIsOmittedOrNull() throws {
        let (server, recordingId) = try makeServer()
        let segmentId = try firstSegmentId(of: server, recordingId: recordingId)

        let answer = try server.call(
            tool: "reassign_segment", arguments: ["segment_id": segmentId])
        XCTAssertTrue(answer.contains("detached"), answer)

        let explicitNull = try server.call(
            tool: "reassign_segment",
            arguments: ["segment_id": segmentId, "speaker_id": NSNull()])
        XCTAssertTrue(explicitNull.contains("detached"), explicitNull)
    }

    func testMergeSpeakersSaysWhenSpeakerIdsIsNotAList() throws {
        let (server, recordingId) = try makeServer()
        let ids = try speakerIds(of: server, recordingId: recordingId)

        var thrown: Error?
        XCTAssertThrowsError(
            try server.call(
                tool: "merge_speakers",
                arguments: ["speaker_ids": ids[0], "into_speaker_id": ids[1]])
        ) { thrown = $0 }

        // Avant correction, un `speaker_ids` qui n'est pas un tableau devenait une liste vide
        // et l'agent recevait « no speaker to merge », qui désigne le mauvais problème.
        let failure = try XCTUnwrap(thrown as? TranscriberError)
        XCTAssertTrue(server.protocolMessage(for: failure).contains("array"))
    }

    func testMergeSpeakersRejectsAnUnreadableIdentifierRatherThanMergingTheOthers() throws {
        let (server, recordingId) = try makeServer()
        let ids = try speakerIds(of: server, recordingId: recordingId)

        XCTAssertThrowsError(
            try server.call(
                tool: "merge_speakers",
                arguments: ["speaker_ids": [ids[0], "Paul"], "into_speaker_id": ids[1]]))

        // La fusion est irréversible : les identifiants lisibles ne doivent pas avoir été
        // absorbés au passage.
        XCTAssertEqual(try speakerIds(of: server, recordingId: recordingId).count, 2)
    }

    // MARK: - Contrôles avant écriture

    func testMergeSpeakersRefusesASpeakerOfAnotherRecording() throws {
        let (server, store, first, second) = try makeTwoRecordingServer()
        let firstSpeakers = try speakerIds(of: server, recordingId: first)
        let secondSpeakers = try speakerIds(of: server, recordingId: second)

        XCTAssertThrowsError(
            try server.call(
                tool: "merge_speakers",
                arguments: ["speaker_ids": [firstSpeakers[1]], "into_speaker_id": secondSpeakers[0]])
        ) { error in
            let message = (error as? TranscriberError).map(server.protocolMessage(for:))
            XCTAssertTrue(message?.contains("same recording") == true, "\(error)")
        }
        // Rien n'a bougé : les segments du premier fichier gardent leurs locuteurs.
        let document = try XCTUnwrap(try store.loadDocument(recordingId: first))
        XCTAssertEqual(document.speakers.count, 2)
        XCTAssertTrue(
            document.segments.allSatisfy { segment in
                document.speakers.contains { $0.id == segment.speakerId }
            })
    }

    func testMergeSpeakersRefusesAnUnknownSpeaker() throws {
        let (server, recordingId) = try makeServer()
        let ids = try speakerIds(of: server, recordingId: recordingId)
        XCTAssertThrowsError(
            try server.call(
                tool: "merge_speakers", arguments: ["speaker_ids": [999], "into_speaker_id": ids[0]]))
        XCTAssertThrowsError(
            try server.call(
                tool: "merge_speakers", arguments: ["speaker_ids": [ids[0]], "into_speaker_id": 999]))
        XCTAssertEqual(try speakerIds(of: server, recordingId: recordingId).count, 2)
    }

    func testReassignSegmentRefusesAnUnknownSegment() throws {
        let (server, recordingId) = try makeServer()
        let ids = try speakerIds(of: server, recordingId: recordingId)
        XCTAssertThrowsError(
            try server.call(
                tool: "reassign_segment", arguments: ["segment_id": 999, "speaker_id": ids[0]])
        ) { error in
            XCTAssertEqual(
                (error as? TranscriberError).map(server.protocolMessage(for:)),
                "Not found: segment 999")
        }
    }

    func testReassignSegmentRefusesASpeakerOfAnotherRecording() throws {
        let (server, store, first, second) = try makeTwoRecordingServer()
        let segmentId = try firstSegmentId(of: server, recordingId: second)
        let foreignSpeaker = try speakerIds(of: server, recordingId: first)[0]
        let before = try XCTUnwrap(try store.loadDocument(recordingId: second))

        XCTAssertThrowsError(
            try server.call(
                tool: "reassign_segment",
                arguments: ["segment_id": segmentId, "speaker_id": foreignSpeaker]))

        XCTAssertEqual(try store.loadDocument(recordingId: second)?.segments, before.segments)
    }

    func testRenameSpeakerTrimsTheNameAndRefusesABlankOne() throws {
        let (server, recordingId) = try makeServer()
        let id = try speakerIds(of: server, recordingId: recordingId)[0]

        XCTAssertThrowsError(
            try server.call(tool: "rename_speaker", arguments: ["speaker_id": id, "name": "   "]))
        _ = try server.call(
            tool: "rename_speaker", arguments: ["speaker_id": id, "name": "  Claire Martin \n"])
        let listed = try server.call(tool: "list_speakers", arguments: ["recording_id": recordingId])
        XCTAssertTrue(listed.contains("\"Claire Martin\""), listed)
        XCTAssertThrowsError(
            try server.call(tool: "rename_speaker", arguments: ["speaker_id": 999, "name": "Paul"]))
    }

    func testSetNotesCanAppendAndGivesBackThePreviousText() throws {
        let (server, recordingId) = try makeServer()
        _ = try server.call(
            tool: "set_notes", arguments: ["recording_id": recordingId, "notes": "Rappeler Marie"])
        let answer = try server.call(
            tool: "set_notes",
            arguments: ["recording_id": recordingId, "notes": "Envoyer le devis", "append": true])
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any])
        XCTAssertEqual(object["notes"] as? String, "Rappeler Marie\n\nEnvoyer le devis")
        XCTAssertEqual(object["previous_notes"] as? String, "Rappeler Marie")

        let replaced = try server.call(
            tool: "set_notes", arguments: ["recording_id": recordingId, "notes": "Tout neuf"])
        XCTAssertTrue(replaced.contains("\"previous_notes\":\"Rappeler Marie\\n\\nEnvoyer le devis\""), replaced)
    }

    func testListSpeakersOfAnUnknownRecordingIsAnError() throws {
        let (server, _) = try makeServer()
        XCTAssertThrowsError(try server.call(tool: "list_speakers", arguments: ["recording_id": 999]))
    }

    // MARK: - Erreurs conformes au protocole

    private func answer(_ server: MCPServer, _ message: String) throws -> [String: Any] {
        try XCTUnwrap(server.respond(toLine: message))
    }

    func testAToolFailureComesBackAsAResultMarkedAsAnError() throws {
        let (server, _) = try makeServer()
        let response = try answer(
            server,
            #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"get_transcript","arguments":{"recording_id":999}}}"#
        )
        XCTAssertNil(response["error"], "\(response)")
        XCTAssertEqual(response["id"] as? Int, 7)
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        XCTAssertEqual(result["isError"] as? Bool, true)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["text"] as? String, "Not found: recording 999")
    }

    func testUnknownMethodGetsTheStandardMethodNotFoundCode() throws {
        let (server, _) = try makeServer()
        let response = try answer(server, #"{"jsonrpc":"2.0","id":"a","method":"prompts/list"}"#)
        let error = try XCTUnwrap(response["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32601)
        XCTAssertEqual(response["id"] as? String, "a")
    }

    func testRequestWithoutMethodGetsAnInvalidRequestAnswer() throws {
        let (server, _) = try makeServer()
        let response = try answer(server, #"{"jsonrpc":"2.0","id":3}"#)
        let error = try XCTUnwrap(response["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32600)
        XCTAssertEqual(response["id"] as? Int, 3)
    }

    func testUnknownToolIsAnInvalidParamsError() throws {
        let (server, _) = try makeServer()
        let response = try answer(
            server,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"delete_everything"}}"#)
        let error = try XCTUnwrap(response["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32602)
    }

    func testNotificationsAndMalformedJsonAreHandledAsTheProtocolSays() throws {
        let (server, _) = try makeServer()
        XCTAssertNil(server.respond(toLine: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        XCTAssertNil(server.respond(toLine: #"{"jsonrpc":"2.0","method":"inconnue"}"#))
        let parse = try answer(server, "{pas du json")
        XCTAssertEqual((parse["error"] as? [String: Any])?["code"] as? Int, -32700)
        let array = try answer(server, "[1, 2]")
        XCTAssertEqual((array["error"] as? [String: Any])?["code"] as? Int, -32600)
    }

    // MARK: - Transcription lisible par un client MCP

    func testGetTranscriptLeavesTheWordsOutUnlessAsked() throws {
        let (server, _, first, _) = try makeTwoRecordingServer()
        let light = try transcriptObject(server, ["recording_id": first])
        let segments = try XCTUnwrap(light["segments"] as? [[String: Any]])
        XCTAssertNil(segments.first?["words"])
        XCTAssertNotNil(segments.first?["text"])

        let full = try transcriptObject(server, ["recording_id": first, "include_words": true])
        let words = try XCTUnwrap((full["segments"] as? [[String: Any]])?.first?["words"] as? [Any])
        XCTAssertEqual(words.count, 2)
    }

    func testGetTranscriptCanBeReadInSlices() throws {
        let (server, _, first, _) = try makeTwoRecordingServer()
        let page = try transcriptObject(server, ["recording_id": first, "offset": 0, "limit": 1])
        XCTAssertEqual((page["segments"] as? [Any])?.count, 1)
        XCTAssertEqual(page["segment_count"] as? Int, 3)
        XCTAssertEqual(page["next_offset"] as? Int, 1)

        let last = try transcriptObject(server, ["recording_id": first, "offset": 2, "limit": 5])
        XCTAssertEqual((last["segments"] as? [Any])?.count, 1)
        XCTAssertNil(last["next_offset"])
        XCTAssertThrowsError(
            try server.call(tool: "get_transcript", arguments: ["recording_id": first, "limit": 0]))

        // Une limite proche du plus grand entier débordait à l'addition et arrêtait le
        // serveur : le client perdait la session au lieu de recevoir la fin du document.
        let unbounded = try transcriptObject(
            server, ["recording_id": first, "offset": 1, "limit": Int64.max])
        XCTAssertEqual((unbounded["segments"] as? [Any])?.count, 2)
        XCTAssertNil(unbounded["next_offset"])
        let beyond = try transcriptObject(
            server, ["recording_id": first, "offset": Int64.max, "limit": Int64.max])
        XCTAssertEqual((beyond["segments"] as? [Any])?.count, 0)
        XCTAssertEqual(beyond["offset"] as? Int, 3)
    }

    // MARK: - Les notes se cherchent aussi

    func testSearchFindsTheNotesOfARecording() throws {
        let (server, recordingId) = try makeServer()
        _ = try server.call(
            tool: "set_notes",
            arguments: ["recording_id": recordingId, "notes": "Rappeler le jardinier mardi"])
        let found = try server.call(tool: "search", arguments: ["query": "jardinier"])
        let hits = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(found.utf8)) as? [[String: Any]])
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?["kind"] as? String, "note")
        XCTAssertEqual(hits.first?["recording_id"] as? Int, Int(recordingId))

        let segments = try server.call(tool: "search", arguments: ["query": "budget"])
        XCTAssertTrue(segments.contains("\"kind\":\"segment\""), segments)
        XCTAssertThrowsError(try server.call(tool: "search", arguments: ["query": " "]))
    }

    // MARK: - Ligne de commande

    func testCommandLineTestsRunAgainstADisposableWorkspace() throws {
        // Vérifié sans rien lancer : c'est le même résolveur qu'utilise le binaire.
        let (config, _) = try CommandLineConfiguration.resolve(
            arguments: ["list"], environment: try cliEnvironment([:]))
        let root = config.workspace.root.standardizedFileURL.path
        let temporary = URL(fileURLWithPath: NSTemporaryDirectory()).standardizedFileURL.path
        XCTAssertTrue(root.hasPrefix(temporary), root)
        XCTAssertNotEqual(root, Workspace.default().root.standardizedFileURL.path)
    }

    /// La ligne de commande gardait en dur un tour de parole minimal de 0,2 s, quand le
    /// traitement par défaut en retient 0,5 : à 0,2 s, la réunion IS1009a passe de 51 à 53 mots
    /// mal attribués. Elle lit maintenant les valeurs par défaut de la diarisation.
    func testCommandLineDiarizationDefaultsAreThoseOfTheProcessing() throws {
        let (config, _) = try CommandLineConfiguration.resolve(
            arguments: ["transcribe", "a.wav"], environment: try cliEnvironment([:]))
        XCTAssertEqual(config.minDurationOn, 0.5)
        XCTAssertEqual(config.processingOptions.diarization, DiarizationOptions.default)
    }

    /// Un modèle absent renvoyait l'utilisateur de la ligne de commande aux réglages de
    /// l'application. Le message donne maintenant la commande d'installation avec l'identifiant
    /// du modèle, et l'option `--allow-downloads` quand les téléchargements ne sont pas permis.
    func testAMissingModelTellsTheCommandLineUserHowToInstallIt() {
        let error = TranscriberError.modelNotInstalled(name: "Silero VAD", id: "silero-vad")

        let refused = CommandLineOutput.describe(error, downloadsAllowed: false)
        XCTAssertTrue(refused.contains("“Silero VAD”"), refused)
        XCTAssertTrue(refused.contains("`transcriber models install silero-vad`"), refused)
        XCTAssertTrue(refused.contains("--allow-downloads"), refused)
        XCTAssertFalse(
            refused.contains(error.localizedDescription), "renvoi aux réglages : \(refused)")

        let allowed = CommandLineOutput.describe(error, downloadsAllowed: true)
        XCTAssertTrue(allowed.contains("`transcriber models install silero-vad`"), allowed)
        XCTAssertFalse(allowed.contains("--allow-downloads"), allowed)
        XCTAssertFalse(
            allowed.contains(error.localizedDescription), "renvoi aux réglages : \(allowed)")

        let unavailable = CommandLineOutput.describe(
            TranscriberError.modelUnavailable("pyannote"), downloadsAllowed: false)
        XCTAssertTrue(unavailable.contains("--allow-downloads"), unavailable)
    }

    /// Pendant le téléchargement des modèles, la ligne restait sur « preparing 0 % » le temps
    /// de plusieurs centaines de Mo : `overall` ne mesure que le traitement. Elle suit
    /// maintenant l'avancement du téléchargement, et les étapes gardent le leur.
    func testTheCommandLineProgressFollowsTheModelDownload() {
        let download = PipelineProgress(
            step: .preparing, stepFraction: 0, activity: .downloadingModels,
            activityFraction: 0.42)
        let line = CommandLineOutput.progressLine(for: download)
        XCTAssertTrue(line.contains("downloading models"), line)
        XCTAssertTrue(line.hasSuffix(" 42 %"), line)

        let transcribing = PipelineProgress(step: .transcribing, stepFraction: 0.5)
        let other = CommandLineOutput.progressLine(for: transcribing)
        XCTAssertTrue(other.contains("transcribing"), other)
        XCTAssertTrue(
            other.hasSuffix(String(format: " %3.0f %%", transcribing.overall * 100)), other)
    }

    func testHelpSucceedsWhateverItsSpelling() throws {
        let reference = try runCLI(["help"])
        XCTAssertEqual(reference.status, 0)
        XCTAssertFalse(reference.output.isEmpty)

        for spelling in [["--help"], ["-h"], []] {
            let run = try runCLI(spelling)
            XCTAssertEqual(run.status, 0, spelling.joined())
            XCTAssertEqual(run.output, reference.output, spelling.joined())
        }
    }

    func testUnknownFirstOptionFailsWithADiagnostic() throws {
        let run = try runCLI(["--option-inexistante"])
        XCTAssertEqual(run.status, 1)
        XCTAssertTrue(run.errorOutput.contains("unknown option"), run.errorOutput)
    }

    func testAnUnknownCommandCreatesNoWorkspace() throws {
        let workspace = try makeTemporaryDirectory().appendingPathComponent("jamais-créé")
        let run = try runCLI(["transcrire", "--workspace", workspace.path])
        XCTAssertEqual(run.status, 1)
        XCTAssertTrue(run.errorOutput.contains("unknown command"), run.errorOutput)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.path))
    }

    // MARK: - Un espace de travail mal tapé n'est pas créé

    /// Une faute dans `--workspace` créait une bibliothèque vide à l'endroit mal tapé : `list`
    /// répondait par une liste vide, et un agent branché par `mcp` lisait une bibliothèque
    /// vide sans qu'aucune erreur ne le signale. Les commandes qui ne font pas entrer
    /// d'enregistrement refusent désormais un dossier absent, sans rien créer.
    func testReadingCommandsRefuseAWorkspaceThatDoesNotExist() throws {
        let missing = try makeTemporaryDirectory()
            .appendingPathComponent("Bibliotheque mal tapee", isDirectory: true)
        let commands: [[String]] = [
            ["list"], ["search", "budget"], ["export", "1"], ["speakers", "1"], ["folders"],
            ["tags"], ["notes", "1"], ["semantic", "search", "budget"], ["templates"], ["mcp"],
        ]
        for command in commands {
            let run = try runCLI(command + ["--workspace", missing.path])
            let name = command.joined(separator: " ")
            XCTAssertEqual(run.status, 1, name)
            XCTAssertTrue(run.errorOutput.contains("does not exist"), "\(name): \(run.errorOutput)")
            XCTAssertTrue(run.errorOutput.contains(missing.path), "\(name): \(run.errorOutput)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path), name)
        }

        // La variable d'environnement désigne l'espace aussi sûrement que l'option.
        let viaEnvironment = try runCLI(
            ["list"], environment: ["TRANSCRIBER_WORKSPACE": missing.path])
        XCTAssertEqual(viaEnvironment.status, 1)
        XCTAssertTrue(
            viaEnvironment.errorOutput.contains("does not exist"), viaEnvironment.errorOutput)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))

        // Un dossier qui existe, même vide, reste ouvert comme avant.
        try FileManager.default.createDirectory(at: missing, withIntermediateDirectories: true)
        let existing = try runCLI(["list", "--workspace", missing.path])
        XCTAssertEqual(existing.status, 0, existing.errorOutput)
    }

    /// Les commandes qui font entrer des enregistrements (et les outils qu'elles demandent)
    /// gardent le droit de créer leur bibliothèque ; l'espace par défaut, que personne n'a
    /// pu mal taper, se crée toujours.
    func testOnlyTheCommandsThatAddRecordingsMayCreateANamedWorkspace() throws {
        let missing = try makeTemporaryDirectory().appendingPathComponent("absent").path
        let file = try makeTemporaryDirectory().appendingPathComponent("fichier")
        try Data("x".utf8).write(to: file)
        func refusal(_ command: String, _ arguments: [String] = [], at path: String? = missing)
            -> String?
        {
            CommandLineWorkspaceCheck.refusal(
                command: command, arguments: arguments, workspacePath: path)
        }

        XCTAssertNil(refusal("transcribe", ["a.wav"]))
        XCTAssertNil(refusal("record", ["sortie.wav"]))
        XCTAssertNil(refusal("download", ["https://example.org/v"]))
        XCTAssertNil(refusal("downloader", ["install"]))
        XCTAssertNotNil(refusal("downloader", ["status"]))
        XCTAssertNotNil(refusal("notes", ["1"]))
        XCTAssertNotNil(refusal("recover"))
        XCTAssertNotNil(refusal("purge"))
        XCTAssertNil(refusal("list", at: nil), "l'espace par défaut se crée toujours")
        XCTAssertNil(refusal("list", at: file.deletingLastPathComponent().path))
        XCTAssertNotNil(refusal("list", at: file.path), "un fichier n'est pas un espace")
    }

    func testRejectsARecordingDurationThatIsNotAPositiveNumber() throws {
        let workspace = try makeTemporaryDirectory()
        for value in ["-1", "30s", "inf"] {
            let run = try runCLI(["list", "--workspace", workspace.path, "--seconds", value])
            XCTAssertEqual(run.status, 1, value)
            XCTAssertTrue(run.errorOutput.contains("--seconds"), run.errorOutput)
        }
        let control = try runCLI(["list", "--workspace", workspace.path, "--seconds", "30"])
        XCTAssertEqual(control.status, 0, control.errorOutput)
    }

    func testRejectsUnknownComputeUnits() throws {
        let workspace = try makeTemporaryDirectory()
        let run = try runCLI(["list", "--workspace", workspace.path, "--compute-units", "quantique"])
        XCTAssertEqual(run.status, 1)
        XCTAssertTrue(run.errorOutput.contains("compute units"), run.errorOutput)
    }

    func testRefusesToRecordWithoutATerminalAndWithoutADuration() throws {
        let workspace = try makeTemporaryDirectory()
        let destination = workspace.appendingPathComponent("sortie.wav")
        let run = try runCLI(["record", destination.path, "--workspace", workspace.path])
        XCTAssertEqual(run.status, 1)
        XCTAssertTrue(run.errorOutput.contains("--seconds"), run.errorOutput)
        // La capture ne doit même pas avoir démarré : sinon un fichier tronqué entre en
        // bibliothèque et le script croit avoir enregistré.
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testReimportingTheSameFileYieldsTheExistingRecordingAsADuplicate() async throws {
        let directory = try makeTemporaryDirectory()
        let file = directory.appendingPathComponent("extrait.wav")
        try Data(repeating: 0x42, count: 8192).write(to: file)

        let store = LibraryStore(database: try AppDatabase.inMemory())
        let existing = try store.insert(
            Recording(
                sourcePath: file.path, checksum: try AudioNormalizer.quickChecksum(of: file),
                title: "extrait", duration: 3))

        let result = await MediaImporter(store: store, workspace: Workspace(root: directory))
            .import([file])

        // C'est le contrat sur lequel repose `transcriber download` : un second appel sur la
        // même adresse doit rendre l'identifiant déjà en base, pas une liste vide.
        XCTAssertTrue(result.imported.isEmpty)
        XCTAssertEqual(result.duplicates.first?.id, existing.id)
        XCTAssertEqual(result.duplicates.first?.sourcePath, file.path)
    }

    /// Un lot mêlant un fichier déjà connu et un fichier neuf doit rendre les deux, chacun
    /// dans sa catégorie : c'est ce qui permet à l'application de dire « déjà en
    /// bibliothèque » au lieu de laisser croire à un import raté.
    func testImportSeparatesTheKnownFileFromTheNewOneInTheSameBatch() async throws {
        let directory = try makeTemporaryDirectory()
        let known = directory.appendingPathComponent("connu.wav")
        let fresh = directory.appendingPathComponent("nouveau.wav")
        try Data(repeating: 0x42, count: 8192).write(to: known)
        try Data(repeating: 0x37, count: 8192).write(to: fresh)

        let store = LibraryStore(database: try AppDatabase.inMemory())
        let existing = try store.insert(
            Recording(
                sourcePath: known.path, checksum: try AudioNormalizer.quickChecksum(of: known),
                title: "connu", duration: 3))

        let result = await MediaImporter(store: store, workspace: Workspace(root: directory))
            .import([known, fresh])

        XCTAssertEqual(result.duplicates.map(\.id), [existing.id])
        XCTAssertEqual(
            result.imported.count + result.rejected.count, 1,
            "le fichier neuf doit être traité indépendamment du doublon qui l'accompagne")
    }

    // MARK: - Réglages de la ligne de commande

    /// Environnement de test : un fichier de configuration vide, et seulement les variables
    /// données.
    private func isolatedEnvironment(_ values: [String: String] = [:], file: String = "{}")
        throws -> [String: String]
    {
        let url = try makeTemporaryDirectory().appendingPathComponent("config.json")
        try Data(file.utf8).write(to: url)
        return values.merging(["TRANSCRIBER_CONFIG": url.path]) { current, _ in current }
    }

    func testMalformedEnvironmentValuesStopTheCommand() throws {
        let cases = [
            ("TRANSCRIBER_THRESHOLD", "0,7"), ("TRANSCRIBER_THRESHOLD", "1.5"),
            ("TRANSCRIBER_SPEAKERS", "Marie, Paul"), ("TRANSCRIBER_SPEAKERS", "0"),
            ("TRANSCRIBER_VOICE_THRESHOLD", "2"), ("TRANSCRIBER_MODEL", "nimportequoi"),
            ("TRANSCRIBER_LANGUAGE", "français"),
        ]
        for (name, value) in cases {
            XCTAssertThrowsError(
                try CommandLineConfiguration.resolve(
                    arguments: [], environment: try isolatedEnvironment([name: value])),
                "\(name)=\(value)"
            ) { error in
                XCTAssertTrue(error.localizedDescription.contains(name), "\(error)")
            }
        }
    }

    func testWellFormedEnvironmentValuesAreApplied() throws {
        let (config, _) = try CommandLineConfiguration.resolve(
            arguments: [],
            environment: try isolatedEnvironment([
                "TRANSCRIBER_THRESHOLD": "0.7", "TRANSCRIBER_SPEAKERS": "3",
                "TRANSCRIBER_VOICE_THRESHOLD": "0.8", "TRANSCRIBER_MODEL": "parakeet-tdt-ctc-110m",
                "TRANSCRIBER_LANGUAGE": "pt-BR", "TRANSCRIBER_WORKSPACE": "",
            ]))
        XCTAssertEqual(config.clusteringThreshold, 0.7)
        XCTAssertEqual(config.speakers, 3)
        XCTAssertEqual(config.voiceThreshold, 0.8)
        XCTAssertEqual(config.asrModelId, "parakeet-tdt-ctc-110m")
        XCTAssertEqual(config.language, "pt-BR")
        // Une variable vide compte comme absente.
        XCTAssertNil(config.workspacePath)
    }

    func testConfigurationFileIsCheckedKeyByKey() throws {
        let refused = [
            #"{"clusteringTreshold": 0.5}"#, #"{"speakers": 0}"#, #"{"speakers": true}"#,
            #"{"speakers": 2.5}"#, #"{"clusteringThreshold": 1.2}"#, #"{"removeFillers": 1}"#,
            #"{"model": "nimportequoi"}"#, #"{"language": ""}"#, "{", "[]",
        ]
        for file in refused {
            XCTAssertThrowsError(
                try CommandLineConfiguration.resolve(
                    arguments: [], environment: try isolatedEnvironment(file: file)), file)
        }
        let (config, _) = try CommandLineConfiguration.resolve(
            arguments: [],
            environment: try isolatedEnvironment(
                file: #"""
                    {"speakers": 2, "clusteringThreshold": 0.55, "voiceThreshold": 1,
                     "removeFillers": true, "removeSilences": true, "identifySpeakers": false,
                     "allowDownloads": true, "language": "fr", "model": "parakeet-tdt-0.6b-v2",
                     "workspace": "/tmp/bibliotheque"}
                    """#))
        XCTAssertEqual(config.speakers, 2)
        XCTAssertEqual(config.clusteringThreshold, 0.55)
        XCTAssertEqual(config.voiceThreshold, 1)
        XCTAssertTrue(config.removeFillers)
        XCTAssertTrue(config.removeSilences)
        XCTAssertFalse(config.identifySpeakers)
        XCTAssertTrue(config.allowDownloads)
        XCTAssertEqual(config.language, "fr")
        XCTAssertEqual(config.asrModelId, "parakeet-tdt-0.6b-v2")
        XCTAssertEqual(config.workspacePath, "/tmp/bibliotheque")
    }

    func testAMissingExplicitConfigurationFileIsAnError() {
        XCTAssertThrowsError(
            try CommandLineConfiguration.resolve(
                arguments: [], environment: ["TRANSCRIBER_CONFIG": "/chemin/inexistant.json"]))
    }

    func testOptionsOverrideTheEnvironmentWhichOverridesTheFile() throws {
        let environment = try isolatedEnvironment(
            ["TRANSCRIBER_SPEAKERS": "3"], file: #"{"speakers": 2}"#)
        XCTAssertEqual(
            try CommandLineConfiguration.resolve(arguments: ["--speakers", "4"], environment: environment)
                .0.speakers, 4)
        XCTAssertEqual(
            try CommandLineConfiguration.resolve(arguments: [], environment: environment).0.speakers,
            3)
        XCTAssertEqual(
            try CommandLineConfiguration.resolve(
                arguments: [], environment: try isolatedEnvironment(file: #"{"speakers": 2}"#)
            ).0.speakers, 2)
    }

    func testAnUnknownModelIsRefusedRatherThanReplacedByTheDefault() throws {
        let environment = try isolatedEnvironment()
        for arguments in [["--model", "nimportequoi"], ["--with", "parakeet-v9"]] {
            XCTAssertThrowsError(
                try CommandLineConfiguration.resolve(arguments: arguments, environment: environment)
            ) { error in
                XCTAssertTrue(error.localizedDescription.contains("parakeet-tdt-0.6b-v3"), "\(error)")
            }
        }
        let (config, _) = try CommandLineConfiguration.resolve(
            arguments: ["--with", "parakeet-tdt-ctc-110m"], environment: environment)
        XCTAssertEqual(config.compareWith, "parakeet-tdt-ctc-110m")
    }

    func testRecordingSourcesRefuseATypo() throws {
        let environment = try isolatedEnvironment()
        XCTAssertThrowsError(
            try CommandLineConfiguration.resolve(arguments: ["--sources", "sytem"], environment: environment))
        let expected: [String: CaptureSources] = [
            "mic": .microphoneOnly, "micro": .microphoneOnly, "system": .systemOnly,
            "systeme": .systemOnly, "both": .both, "les-deux": .both,
        ]
        for (raw, sources) in expected {
            XCTAssertEqual(
                try CommandLineConfiguration.resolve(arguments: ["--sources", raw], environment: environment)
                    .0.recordSources, sources, raw)
        }
    }

    func testModelDownloadsStayOffUnlessAskedFor() throws {
        let environment = try isolatedEnvironment()
        XCTAssertFalse(
            try CommandLineConfiguration.resolve(arguments: ["a.wav"], environment: environment).0
                .allowDownloads)
        XCTAssertTrue(
            try CommandLineConfiguration.resolve(
                arguments: ["a.wav", "--allow-downloads"], environment: environment
            ).0.allowDownloads)
        XCTAssertFalse(
            try CommandLineConfiguration.resolve(arguments: ["--offline"], environment: environment)
                .0.allowDownloads)
    }

    func testInvalidEnvironmentStopsTheBinaryBeforeAnyWork() throws {
        let workspace = try makeTemporaryDirectory()
        let run = try runCLI(
            ["list", "--workspace", workspace.path],
            environment: ["TRANSCRIBER_THRESHOLD": "0,7"])
        XCTAssertEqual(run.status, 1)
        XCTAssertTrue(run.errorOutput.contains("TRANSCRIBER_THRESHOLD"), run.errorOutput)

        let file = workspace.appendingPathComponent("faux.json")
        try Data(#"{"clusteringTreshold": 0.5}"#.utf8).write(to: file)
        let typo = try runCLI(
            ["list", "--workspace", workspace.path], environment: ["TRANSCRIBER_CONFIG": file.path])
        XCTAssertEqual(typo.status, 1)
        XCTAssertTrue(typo.errorOutput.contains("unknown key"), typo.errorOutput)
    }

    // MARK: - Un fichier déjà transcrit garde ses corrections

    /// Enregistrement déjà transcrit, avec un locuteur nommé à la main, rangé dans l'espace
    /// de travail qu'utilisera la ligne de commande. Le fichier n'est pas de l'audio : tant
    /// que la commande le reconnaît comme un doublon, elle ne doit jamais le décoder.
    private func makeFinishedRecording(
        in workspace: URL, fileName: String = "entretien.wav", title: String = "Entretien",
        fill: UInt8 = 0x42
    ) throws -> (store: LibraryStore, id: Int64, file: URL) {
        try Workspace(root: workspace).prepare()
        let store = LibraryStore(
            database: try AppDatabase.open(at: Workspace(root: workspace).databaseURL))
        let file = workspace.appendingPathComponent(fileName)
        try Data(repeating: fill, count: 8192).write(to: file)
        var recording = Recording(
            sourcePath: file.path, checksum: try AudioNormalizer.quickChecksum(of: file),
            title: title, duration: 12, asrModel: "parakeet-tdt-0.6b-v3",
            diarizationModel: "pyannote-community-1", status: .done, stage: .completed)
        recording.language = "fr"
        recording.recordedAt = Date(timeIntervalSince1970: 1_788_134_400)
        let id = try XCTUnwrap(try store.insert(recording).id)
        try store.replaceTranscript(
            recordingId: id,
            speakers: [
                Speaker(
                    recordingId: id, engineLabel: "S1", displayName: "Claire Martin",
                    isNamed: true),
                Speaker(recordingId: id, engineLabel: "S2", displayName: "Speaker 2", colorIndex: 1),
            ],
            segments: [
                (Segment(recordingId: id, start: 0, end: 4, text: "Bonjour et bienvenue."), []),
                (Segment(recordingId: id, start: 4, end: 9, text: "Merci Claire."), []),
            ],
            labelForSegment: [0: "S1", 1: "S2"])
        return (store, id, file)
    }

    func testTranscribeKeepsAFinishedRecordingAndItsCorrectionsWithoutForce() throws {
        let workspace = try makeTemporaryDirectory()
        let (store, id, file) = try makeFinishedRecording(in: workspace)
        let before = try XCTUnwrap(try store.loadDocument(recordingId: id))

        let run = try runCLI(["transcribe", file.path, "--workspace", workspace.path, "--json"])

        XCTAssertEqual(run.status, 0, run.errorOutput)
        XCTAssertTrue(run.errorOutput.contains("already transcribed"), run.errorOutput)
        // Toujours un tableau, avec l'identifiant à passer aux commandes suivantes.
        let documents = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(run.output.utf8)) as? [[String: Any]])
        XCTAssertEqual(documents.count, 1)
        XCTAssertEqual(documents.first?["id"] as? Int, Int(id))
        XCTAssertTrue(run.output.contains("Claire Martin"), run.output)

        let after = try XCTUnwrap(try store.loadDocument(recordingId: id))
        XCTAssertEqual(after.speakers, before.speakers)
        XCTAssertEqual(after.segments, before.segments)
        XCTAssertEqual(after.recording.status, .done)
    }

    func testForcedTranscriptionWarnsAboutCorrectionsAndKeepsTheDocumentWhenItFails() throws {
        let workspace = try makeTemporaryDirectory()
        let (store, id, file) = try makeFinishedRecording(in: workspace)
        let before = try XCTUnwrap(try store.loadDocument(recordingId: id))

        // Le fichier n'est pas de l'audio : le retraitement échoue dès la normalisation.
        let run = try runCLI([
            "transcribe", file.path, "--workspace", workspace.path, "--force", "--model",
            "parakeet-tdt-ctc-110m",
        ])

        XCTAssertEqual(run.status, 1)
        XCTAssertTrue(run.errorOutput.contains("manual corrections"), run.errorOutput)
        XCTAssertTrue(run.errorOutput.contains("Claire Martin"), run.errorOutput)
        let after = try XCTUnwrap(try store.loadDocument(recordingId: id))
        // Un document complet ne passe ni pour raté ni pour l'œuvre d'un autre modèle.
        XCTAssertEqual(after.recording.status, .done)
        XCTAssertEqual(after.recording.asrModel, "parakeet-tdt-0.6b-v3")
        XCTAssertNil(after.recording.errorMessage)
        XCTAssertEqual(after.speakers, before.speakers)
    }

    func testAnUnfinishedRecordingKeepsItsTranscriptAndCorrectionsUntilForced() throws {
        let workspace = try makeTemporaryDirectory()
        let (store, id, file) = try makeFinishedRecording(in: workspace)
        // État que laisse un retraitement forcé tué en cours de route : le document d'avant
        // est intact, mais l'enregistrement est resté « en cours », sous le nom du nouveau
        // modèle. La relance du lot sur le dossier le retranscrivait sans un mot.
        try store.updateProcessingState(
            recordingId: id, status: .processing, stage: .normalized,
            asrModel: .some("parakeet-tdt-ctc-110m"))
        let before = try XCTUnwrap(try store.loadDocument(recordingId: id))

        let run = try runCLI(["transcribe", file.path, "--workspace", workspace.path, "--json"])

        XCTAssertEqual(run.status, 0, run.errorOutput)
        XCTAssertTrue(run.errorOutput.contains("did not finish"), run.errorOutput)
        XCTAssertTrue(run.errorOutput.contains("Claire Martin"), run.errorOutput)
        XCTAssertTrue(run.errorOutput.contains("--force"), run.errorOutput)
        XCTAssertTrue(run.output.contains("Claire Martin"), run.output)
        let after = try XCTUnwrap(try store.loadDocument(recordingId: id))
        XCTAssertEqual(after.speakers, before.speakers)
        XCTAssertEqual(after.segments, before.segments)
        XCTAssertEqual(after.recording.status, .processing)
    }

    func testCtrlCDuringAForcedTranscriptionGivesTheDocumentBackAsItWas() throws {
        let workspace = try makeTemporaryDirectory()
        let (store, id, file) = try makeFinishedRecording(in: workspace)
        // La source inscrite en base est un tube nommé : le traitement s'y bloque à
        // l'ouverture, une fois l'enregistrement passé « en cours » sous le nouveau modèle.
        // Le moment du signal ne dépend ainsi ni de la machine ni des modèles installés.
        let fifo = workspace.appendingPathComponent("source.wav")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        var recording = try XCTUnwrap(try store.recording(id: id))
        recording.sourcePath = fifo.path
        try store.update(recording)
        let before = try XCTUnwrap(try store.loadDocument(recordingId: id))

        let launched = try launchCLI([
            "transcribe", file.path, "--workspace", workspace.path, "--force", "--model",
            "parakeet-tdt-ctc-110m",
        ])
        defer { launched.stop(unblocking: fifo) }
        let deadline = Date().addingTimeInterval(30)
        while launched.process.isRunning, Date() < deadline,
            try store.recording(id: id)?.status != .processing
        {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertEqual(try store.recording(id: id)?.status, .processing, launched.errorOutput)

        kill(launched.process.processIdentifier, SIGINT)

        XCTAssertTrue(launched.waitForExit(timeout: 20), "Ctrl-C n'a pas arrêté la commande")
        // Le processus meurt du signal, comme sans gestionnaire : un shell qui attend la
        // commande dans une boucle sait ainsi qu'il doit s'arrêter lui aussi.
        XCTAssertEqual(launched.process.terminationReason, .uncaughtSignal)
        XCTAssertEqual(launched.process.terminationStatus, SIGINT)
        XCTAssertTrue(launched.errorOutput.contains("Interrupted"), launched.errorOutput)
        let after = try XCTUnwrap(try store.loadDocument(recordingId: id))
        XCTAssertEqual(after.recording.status, .done)
        XCTAssertEqual(after.recording.asrModel, "parakeet-tdt-0.6b-v3")
        XCTAssertEqual(after.speakers, before.speakers)
        XCTAssertEqual(after.segments, before.segments)

        // La relance ordinaire, celle du lot sur le dossier, garde le document. Sans l'état
        // rétabli, elle rouvrirait le tube et attendrait indéfiniment.
        guard after.recording.status == .done else { return }
        let rerun = try runCLI(["transcribe", file.path, "--workspace", workspace.path])
        XCTAssertEqual(rerun.status, 0, rerun.errorOutput)
        XCTAssertTrue(rerun.errorOutput.contains("already transcribed"), rerun.errorOutput)
        XCTAssertEqual(try store.loadDocument(recordingId: id)?.speakers, before.speakers)
    }

    // MARK: - Modèle qui ne connaît pas la langue imposée

    /// Le modèle léger, anglais seulement, rendait de l'anglais phonétique pour du français,
    /// sans erreur. La commande refuse avant tout import.
    func testTranscribeRefusesAModelThatDoesNotKnowTheLanguage() throws {
        let workspace = try makeTemporaryDirectory()
        let (_, _, file) = try makeFinishedRecording(in: workspace)

        let refused = try runCLI([
            "transcribe", file.path, "--workspace", workspace.path, "--force",
            "--model", "parakeet-tdt-ctc-110m", "--language", "fr",
        ])
        XCTAssertEqual(refused.status, 1)
        XCTAssertTrue(refused.errorOutput.contains("does not transcribe"), refused.errorOutput)
    }

    // MARK: - Copie de la commande loin de l'application

    /// Une copie posée seule plantait (code 133, « unable to find bundle named
    /// TranscriberCore_TranscriberCore »). Elle passe la main à la commande de l'application
    /// installée quand il y en a une, et sinon s'arrête avec un message.
    func testALoneCopyOfTheCommandNeverCrashes() throws {
        let binary = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("transcriber")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else {
            throw XCTSkip("binaire transcriber absent : lancer d'abord swift build")
        }
        let folder = try makeTemporaryDirectory()
        let copy = folder.appendingPathComponent("transcriber")
        try FileManager.default.copyItem(at: binary, to: copy)
        // L'espace doit exister : quand une application installée prend le relais, `list`
        // refuse un dossier absent (code 1), ce qui faisait échouer le test sur tout poste
        // où Transcriber est installé, sans rapport avec un plantage.
        let workspace = folder.appendingPathComponent("ws")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)

        let process = Process()
        process.executableURL = copy
        process.arguments = ["list", "--workspace", workspace.path]
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": NSTemporaryDirectory()]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        let errorOutput = String(
            decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)

        // Un plantage de l'accesseur de SwiftPM sort par un signal (code 133) : tout code
        // propre convient, selon qu'une application installée a pris le relais ou non.
        XCTAssertEqual(process.terminationReason, .exit, errorOutput)
        XCTAssertFalse(errorOutput.contains("unable to find bundle"), errorOutput)
        if process.terminationStatus != 0 {
            XCTAssertTrue(errorOutput.contains("resources were not found"), errorOutput)
        }
    }

    // MARK: - Sorties de transcribe

    func testTranscribeRefusesABinaryFormatWithoutAnOutputFile() throws {
        let workspace = try makeTemporaryDirectory()
        let (_, _, file) = try makeFinishedRecording(in: workspace)

        let refused = try runCLI([
            "transcribe", file.path, "--workspace", workspace.path, "--format", "docx",
        ])
        XCTAssertEqual(refused.status, 1)
        XCTAssertTrue(refused.errorOutput.contains("--output"), refused.errorOutput)
        XCTAssertTrue(refused.output.isEmpty)

        let destination = workspace.appendingPathComponent("livraison/word/entretien.docx")
        let written = try runCLI([
            "transcribe", file.path, "--workspace", workspace.path, "--format", "docx", "-o",
            destination.path,
        ])
        XCTAssertEqual(written.status, 0, written.errorOutput)
        XCTAssertEqual(try Data(contentsOf: destination).prefix(2), Data("PK".utf8))
    }

    func testTranscribeWritesSeveralFilesIntoAMissingFolderWithoutCollisions() throws {
        let workspace = try makeTemporaryDirectory()
        let first = try makeFinishedRecording(
            in: workspace, fileName: "a.wav", title: "Bilan", fill: 0x41)
        let second = try makeFinishedRecording(
            in: workspace, fileName: "b.wav", title: "Bilan", fill: 0x42)
        let folder = workspace.appendingPathComponent("sorties/nouveau")

        let run = try runCLI([
            "transcribe", first.file.path, second.file.path, "--workspace", workspace.path,
            "-o", folder.path, "--format", "txt",
        ])

        XCTAssertEqual(run.status, 0, run.errorOutput)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(),
            ["Bilan (2).txt", "Bilan.txt"])
    }

    // MARK: - Identifiants inconnus et requêtes vides

    func testCommandsSayWhenTheRecordingDoesNotExist() throws {
        let workspace = try makeTemporaryDirectory()
        for command in [
            ["speakers", "99"], ["chapters", "99"], ["enhance", "99"], ["semantic", "index", "99"],
            ["compare", "99", "--with", "parakeet-tdt-ctc-110m"],
        ] {
            let run = try runCLI(command + ["--workspace", workspace.path])
            XCTAssertEqual(run.status, 1, command.joined(separator: " "))
            XCTAssertTrue(run.errorOutput.contains("recording not found: 99"), run.errorOutput)
        }
    }

    func testSemanticSearchRefusesAMissingOrTooShortQuery() throws {
        let workspace = try makeTemporaryDirectory()
        let missing = try runCLI(["semantic", "search", "--workspace", workspace.path])
        XCTAssertEqual(missing.status, 1)
        XCTAssertTrue(missing.errorOutput.contains("specify a query"), missing.errorOutput)
        let short = try runCLI(["semantic", "search", "ab", "--workspace", workspace.path])
        XCTAssertEqual(short.status, 1)
        XCTAssertTrue(short.errorOutput.contains("3 characters"), short.errorOutput)
    }

    // MARK: - Recherche, dossiers, langue des exports

    func testSearchFindsTheNotesToo() throws {
        let workspace = try makeTemporaryDirectory()
        let (store, id, _) = try makeFinishedRecording(in: workspace)
        try store.updateNotes(recordingId: id, notes: "Rappeler le jardinier mardi")

        let run = try runCLI(["search", "jardinier", "--json", "--workspace", workspace.path])

        XCTAssertEqual(run.status, 0, run.errorOutput)
        let hits = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(run.output.utf8)) as? [[String: Any]])
        XCTAssertEqual(hits.map { $0["kind"] as? String }, ["note"])
        XCTAssertEqual(hits.first?["recordingId"] as? Int, Int(id))
    }

    func testFoldersHonourJson() throws {
        let workspace = try makeTemporaryDirectory()
        let empty = try runCLI(["folders", "--json", "--workspace", workspace.path])
        XCTAssertEqual(empty.status, 0, empty.errorOutput)
        XCTAssertEqual(
            (try JSONSerialization.jsonObject(with: Data(empty.output.utf8)) as? [Any])?.count, 0)

        let store = LibraryStore(
            database: try AppDatabase.open(at: Workspace(root: workspace).databaseURL))
        let parent = try store.createFolder(name: "Entretiens")
        _ = try store.createFolder(name: "2026", parentId: parent.id)
        let run = try runCLI(["folders", "--json", "--workspace", workspace.path])
        let tree = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(run.output.utf8)) as? [[String: Any]])
        XCTAssertEqual(tree.first?["name"] as? String, "Entretiens")
        let children = try XCTUnwrap(tree.first?["children"] as? [[String: Any]])
        XCTAssertEqual(children.first?["name"] as? String, "2026")
    }

    func testExportedHeaderStaysInEnglishLikeItsLabels() throws {
        let workspace = try makeTemporaryDirectory()
        let (_, id, _) = try makeFinishedRecording(in: workspace)
        let run = try runCLI([
            "export", String(id), "--format", "markdown", "--workspace", workspace.path,
        ])
        XCTAssertEqual(run.status, 0, run.errorOutput)
        XCTAssertTrue(run.output.contains("Language: French"), run.output)
        XCTAssertTrue(run.output.contains("Recorded on"), run.output)
    }

    // MARK: - Gabarits depuis la ligne de commande

    func testTemplatesOfTheWorkspaceAreListedAndUsableForExport() throws {
        let workspace = try makeTemporaryDirectory()
        let (_, id, _) = try makeFinishedRecording(in: workspace)
        let folder = try TemplateExporter.prepareTemplatesDirectory(in: Workspace(root: workspace))
        try Data("# {{title}}\n{{#speakers}}- {{name}}\n{{/speakers}}".utf8)
            .write(to: folder.appendingPathComponent("Fiche client.md"))

        let listed = try runCLI(["templates", "--json", "--workspace", workspace.path])
        XCTAssertEqual(listed.status, 0, listed.errorOutput)
        XCTAssertTrue(listed.output.contains("user.Fiche client.md"), listed.output)
        XCTAssertTrue(listed.output.contains("builtin.compteRendu"), listed.output)

        let exported = try runCLI([
            "export", String(id), "--template", "fiche client", "--workspace", workspace.path,
        ])
        XCTAssertEqual(exported.status, 0, exported.errorOutput)
        XCTAssertEqual(exported.output, "# Entretien\n- Claire Martin\n- Speaker 2\n\n")

        let unknown = try runCLI([
            "export", String(id), "--template", "inexistant", "--workspace", workspace.path,
        ])
        XCTAssertEqual(unknown.status, 1)
        XCTAssertTrue(unknown.errorOutput.contains("transcriber templates"), unknown.errorOutput)
    }

    // MARK: - Aide complète

    func testHelpDocumentsEveryCommandOptionTemplateAndKey() throws {
        let help = try runCLI(["help"]).output
        let commands = [
            "transcribe", "list", "search", "export", "templates", "speakers", "identify", "notes",
            "summarize", "digest", "chapters", "semantic", "compare", "enhance", "record",
            "recover", "download", "downloader", "models", "folders", "tags", "purge", "network",
            "mcp",
        ]
        for command in commands {
            XCTAssertTrue(help.contains("transcriber \(command)"), command)
        }
        let options = [
            "--workspace", "--model", "--language", "--speakers", "--threshold",
            "--voice-threshold", "--min-duration-on", "--min-duration-off", "--format", "--output",
            "--remove-fillers", "--skip-silence", "--no-language-repair", "--repair-fragment",
            "--repair-threshold", "--normalize", "--denoise", "--compute-units", "--template",
            "--with", "--older-than", "--sources", "--seconds", "--no-voice-library", "--apply",
            "--set", "--clear", "--candidates", "--force", "--allow-downloads", "--offline",
            "--json", "--quiet",
        ]
        for option in options { XCTAssertTrue(help.contains(option), option) }
        for template in TemplateExporter.builtins { XCTAssertTrue(help.contains(template.id)) }
        for key in CommandLineConfiguration.fileKeys { XCTAssertTrue(help.contains(key), key) }
        XCTAssertFalse(help.contains("Custom export template"))
    }

    // MARK: - Logique de transcribe dans le cœur

    func testOnlyFinishedRecordingsAreKeptAndOnlyOnRequestRetranscribed() {
        for status in [RecordingStatus.pending, .processing, .failed, .cancelled] {
            let recording = Recording(id: 1, sourcePath: "/tmp/a.wav", title: "A", status: status)
            let empty = TranscriptDocument(recording: recording)
            XCTAssertEqual(
                BatchTranscriptionDecision.decide(for: recording, existing: empty, force: false),
                .transcribe)
            XCTAssertEqual(
                BatchTranscriptionDecision.decide(for: recording, existing: nil, force: false),
                .transcribe)
        }
        let done = Recording(sourcePath: "/tmp/a.wav", title: "A", status: .done)
        XCTAssertEqual(
            BatchTranscriptionDecision.decide(for: done, existing: nil, force: false), .keepExisting)
        XCTAssertEqual(
            BatchTranscriptionDecision.decide(for: done, existing: nil, force: true), .retranscribe)
    }

    func testAnUnfinishedRecordingThatAlreadyHasATranscriptIsKeptUnlessForced() {
        // Un retraitement interrompu laisse le document d'avant en place : une correction de
        // texte n'y laisse aucune trace, c'est donc le document lui-même qui le protège.
        for status in [RecordingStatus.pending, .processing, .failed, .cancelled] {
            let recording = Recording(id: 1, sourcePath: "/tmp/a.wav", title: "A", status: status)
            let document = TranscriptDocument(
                recording: recording,
                segments: [Segment(id: 7, recordingId: 1, start: 0, end: 1, text: "Corrigé")])
            XCTAssertEqual(
                BatchTranscriptionDecision.decide(for: recording, existing: document, force: false),
                .keepUnfinished, "\(status)")
            XCTAssertEqual(
                BatchTranscriptionDecision.decide(for: recording, existing: document, force: true),
                .retranscribe, "\(status)")
        }
    }

    // MARK: - Arrêt d'une transcription par un signal

    /// Enregistrement terminé et corrigé, puis l'état qu'écrit un retraitement dès son
    /// départ : « en cours », sous le nom d'un autre modèle, avec la langue imposée.
    private func makeRetranscriptionInProgress() throws
        -> (store: LibraryStore, id: Int64, previous: TranscriptDocument)
    {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        var original = Recording(
            sourcePath: "/tmp/a.wav", title: "Entretien", asrModel: "parakeet-tdt-0.6b-v3",
            status: .done, stage: .completed)
        original.language = "fr"
        let id = try XCTUnwrap(try store.insert(original).id)
        try store.replaceTranscript(
            recordingId: id,
            speakers: [
                Speaker(recordingId: id, engineLabel: "S1", displayName: "Claire Martin", isNamed: true)
            ],
            segments: [(Segment(recordingId: id, start: 0, end: 1, text: "Bonjour"), [])],
            labelForSegment: [0: "S1"])
        let previous = try XCTUnwrap(try store.loadDocument(recordingId: id))
        try store.updateProcessingState(
            recordingId: id, status: .processing, stage: .transcribed, language: .some("en"),
            asrModel: .some("parakeet-tdt-ctc-110m"))
        return (store, id, previous)
    }

    func testAnInterruptedRetranscriptionGetsItsPreviousStateBackWhenTheDocumentIsIntact()
        throws
    {
        let (store, id, previous) = try makeRetranscriptionInProgress()
        let interruption = TranscriptionInterruptGuard(store: store, signals: [SIGUSR1])
        let received = InterruptionRecorder()
        interruption.arm { received.record($0, $1, $2) }
        defer { interruption.disarm() }
        interruption.begin(recordingId: id, title: "Entretien", previous: previous)

        kill(getpid(), SIGUSR1)

        let call = try XCTUnwrap(received.wait(timeout: 5))
        XCTAssertEqual(call.signal, SIGUSR1)
        XCTAssertEqual(call.outcome, .restored)
        XCTAssertEqual(call.title, "Entretien")
        let restored = try XCTUnwrap(try store.recording(id: id))
        XCTAssertEqual(restored.status, .done)
        XCTAssertEqual(restored.stage, .completed)
        XCTAssertEqual(restored.asrModel, "parakeet-tdt-0.6b-v3")
        XCTAssertEqual(restored.language, "fr")
        XCTAssertEqual(try store.loadDocument(recordingId: id)?.speakers, previous.speakers)
    }

    func testAnInterruptionAfterTheDocumentWasReplacedMarksTheRecordingCancelled() throws {
        let (store, id, previous) = try makeRetranscriptionInProgress()
        // Le nouveau document est déjà écrit : l'état d'avant mentirait sur son contenu.
        try store.replaceTranscript(
            recordingId: id, speakers: [],
            segments: [(Segment(recordingId: id, start: 0, end: 1, text: "Hello"), [])],
            labelForSegment: [:])
        let interruption = TranscriptionInterruptGuard(store: store, signals: [SIGUSR1])
        let received = InterruptionRecorder()
        interruption.arm { received.record($0, $1, $2) }
        defer { interruption.disarm() }
        interruption.begin(recordingId: id, title: "Entretien", previous: previous)

        kill(getpid(), SIGUSR1)

        // La relance ordinaire garderait ce document : le message doit renvoyer à `--force`.
        XCTAssertEqual(try XCTUnwrap(received.wait(timeout: 5)).outcome, .cancelledAfterWriting)
        // « En cours » ferait proposer une reprise par l'application à son lancement.
        XCTAssertEqual(try store.recording(id: id)?.status, .cancelled)
    }

    func testAnInterruptedFirstTranscriptionIsMarkedCancelledAndResumable() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let id = try XCTUnwrap(
            try store.insert(
                Recording(sourcePath: "/tmp/b.wav", title: "Réunion", status: .processing)
            ).id)
        let interruption = TranscriptionInterruptGuard(store: store, signals: [SIGUSR1])
        let received = InterruptionRecorder()
        interruption.arm { received.record($0, $1, $2) }
        defer { interruption.disarm() }
        interruption.begin(recordingId: id, title: "Réunion", previous: nil)

        kill(getpid(), SIGUSR1)

        XCTAssertEqual(try XCTUnwrap(received.wait(timeout: 5)).outcome, .cancelled)
        let recording = try XCTUnwrap(try store.recording(id: id))
        XCTAssertEqual(recording.status, .cancelled)
        // Sans document, la relance ordinaire reprend le traitement.
        XCTAssertEqual(
            BatchTranscriptionDecision.decide(
                for: recording, existing: try store.loadDocument(recordingId: id), force: false),
            .transcribe)
    }

    func testAnInterruptionBetweenTwoFilesTouchesNothing() throws {
        let (store, id, previous) = try makeRetranscriptionInProgress()
        let interruption = TranscriptionInterruptGuard(store: store, signals: [SIGUSR1])
        let received = InterruptionRecorder()
        interruption.arm { received.record($0, $1, $2) }
        defer { interruption.disarm() }
        interruption.begin(recordingId: id, title: "Entretien", previous: previous)
        interruption.end()

        kill(getpid(), SIGUSR1)

        let call = try XCTUnwrap(received.wait(timeout: 5))
        XCTAssertEqual(call.outcome, .untouched)
        XCTAssertNil(call.title)
        XCTAssertEqual(try store.recording(id: id)?.status, .processing)
    }

    func testSignalsIgnoredAtLaunchStayIgnored() async {
        // `nohup` ignore SIGHUP pour qu'un lot survive à la fermeture du terminal.
        let previous = signal(SIGUSR2, SIG_IGN)
        defer { signal(SIGUSR2, previous) }
        let waiter = CaptureStopWaiter(signals: [SIGUSR2])
        waiter.arm()
        defer { waiter.disarm() }

        kill(getpid(), SIGUSR2)

        let reason = await waiter.wait(seconds: 0.5)
        XCTAssertEqual(reason, .elapsed)
    }

    func testDisarmingGivesTheSignalsTheirDefaultActionBack() {
        let previous = signal(SIGUSR2, SIG_DFL)
        defer { signal(SIGUSR2, previous) }
        let waiter = CaptureStopWaiter(signals: [SIGUSR2])
        waiter.arm()
        waiter.disarm()
        // SIG_DFL vaut nil côté Swift : rangé dans un dictionnaire, il en disparaissait, et
        // le signal restait ignoré une fois la capture finie.
        let current: sig_t? = signal(SIGUSR2, SIG_DFL)
        XCTAssertNil(current)
    }

    func testManualCorrectionsListNamedAndSplitSpeakers() {
        let document = TranscriptDocument(
            recording: Recording(id: 1, sourcePath: "/tmp/a.wav", title: "A"),
            speakers: [
                Speaker(id: 1, recordingId: 1, engineLabel: "S1", displayName: "Claire", isNamed: true),
                Speaker(id: 2, recordingId: 1, engineLabel: "S2", displayName: "Speaker 2"),
                Speaker(id: 3, recordingId: 1, engineLabel: "S2-split-1790000000", displayName: "Speaker 3"),
            ])
        let corrections = ManualCorrections.detect(in: document)
        XCTAssertEqual(corrections.namedSpeakers, ["Claire"])
        XCTAssertEqual(corrections.splitSpeakers, 1)
        XCTAssertTrue(corrections.commandLineDescription.contains("Claire"))
        XCTAssertTrue(
            ManualCorrections.detect(
                in: TranscriptDocument(recording: document.recording, speakers: [document.speakers[1]])
            ).isEmpty)
    }

    func testFailedRetranscriptionRestoresTheStateOnlyWhenTheDocumentIsUnchanged() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        var recording = Recording(
            sourcePath: "/tmp/a.wav", title: "A", asrModel: "parakeet-tdt-0.6b-v3",
            status: .done, stage: .completed)
        recording.language = "fr"
        let original = try store.insert(recording)
        let id = try XCTUnwrap(original.id)
        try store.replaceTranscript(
            recordingId: id, speakers: [],
            segments: [(Segment(recordingId: id, start: 0, end: 1, text: "Bonjour"), [])],
            labelForSegment: [:])
        let previous = try XCTUnwrap(try store.loadDocument(recordingId: id))
        let segmentIds = previous.segments.compactMap(\.id)

        // État laissé par un traitement qui a échoué avant de remplacer le document, après
        // que l'étape de transcription a écrit la langue imposée par `--language en`.
        try store.updateProcessingState(
            recordingId: id, status: .failed, language: .some("en"),
            asrModel: .some("parakeet-tdt-ctc-110m"), errorMessage: .some("Cannot read audio"))
        XCTAssertTrue(
            try BatchTranscription.restoreAfterFailedRetranscription(
                previous.recording, segmentIds: segmentIds, store: store))
        let restored = try XCTUnwrap(try store.recording(id: id))
        XCTAssertEqual(restored.status, .done)
        XCTAssertEqual(restored.asrModel, "parakeet-tdt-0.6b-v3")
        XCTAssertEqual(restored.language, "fr")
        XCTAssertNil(restored.errorMessage)

        // Un document déjà remplacé n'est plus celui d'avant : l'état d'échec dit vrai.
        try store.replaceTranscript(
            recordingId: id, speakers: [],
            segments: [(Segment(recordingId: id, start: 0, end: 1, text: "Autre"), [])],
            labelForSegment: [:])
        try store.updateProcessingState(recordingId: id, status: .failed)
        XCTAssertFalse(
            try BatchTranscription.restoreAfterFailedRetranscription(
                previous.recording, segmentIds: segmentIds, store: store))
        XCTAssertEqual(try store.recording(id: id)?.status, .failed)
    }

    // MARK: - Captures de la ligne de commande

    func testCaptureStopsOnCtrlCInsteadOfDying() async {
        let waiter = CaptureStopWaiter(signals: [SIGINT])
        waiter.arm()
        defer { waiter.disarm() }
        let started = Date()
        Task.detached {
            try? await Task.sleep(nanoseconds: 200_000_000)
            kill(getpid(), SIGINT)
        }
        let reason = await waiter.wait(seconds: 10)
        XCTAssertEqual(reason, .signal(SIGINT))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testCaptureLastsTheRequestedDurationWithoutTheSystemLeeway() async {
        let waiter = CaptureStopWaiter(signals: [])
        let clock = ContinuousClock()
        let started = clock.now
        let reason = await waiter.wait(seconds: 1)
        let elapsed = started.duration(to: clock.now)
        XCTAssertEqual(reason, .elapsed)
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(995))
        // L'attente ordinaire laisse au système un dixième de marge : 1,06 s mesurée ici
        // pour une seconde demandée, onze minutes pour dix.
        XCTAssertLessThan(elapsed, .milliseconds(1030), "\(elapsed)")
    }

    func testAnAbsurdCaptureDurationWaitsForTheStopInsteadOfCrashing() async {
        let waiter = CaptureStopWaiter(signals: [SIGUSR2])
        waiter.arm()
        defer { waiter.disarm() }
        Task.detached {
            try? await Task.sleep(nanoseconds: 200_000_000)
            kill(getpid(), SIGUSR2)
        }
        // `--seconds 1e12` passe la validation (un nombre fini et positif) : la conversion
        // en nanosecondes piégeait en pleine capture, et le WAV restait sans en-tête.
        let reason = await waiter.wait(seconds: 1e12)
        XCTAssertEqual(reason, .signal(SIGUSR2))
    }

    func testACaptureEntersTheLibraryAsTheFileThatTranscribeRecognises() async throws {
        let directory = try makeTemporaryDirectory()
        let file = directory.appendingPathComponent("Recording 2026-10-02 09.00.00.wav")
        try writeTone(seconds: 1, to: file)
        let startedAt = Date(timeIntervalSince1970: 1_790_000_000)
        let store = LibraryStore(database: try AppDatabase.inMemory())

        let captured = try store.insert(
            Recording.capture(at: file, duration: 1, startedAt: startedAt, channelMode: .mixed))
        XCTAssertEqual(captured.recordedAt, startedAt)
        XCTAssertNotNil(captured.checksum)

        let result = await MediaImporter(store: store, workspace: Workspace(root: directory))
            .import([file])
        XCTAssertTrue(result.imported.isEmpty, "la capture serait entrée une seconde fois")
        XCTAssertEqual(result.duplicates.first?.id, captured.id)
    }

    func testAnInterruptedCaptureWrittenOutsideTheWorkspaceIsRecovered() throws {
        let workspace = Workspace(root: try makeTemporaryDirectory().appendingPathComponent("bib"))
        try workspace.prepare()
        let elsewhere = try makeTemporaryDirectory().appendingPathComponent("Entretien.wav")
        try writeTone(seconds: 2, to: elsewhere, leaveHeaderUnclosed: true)
        let startedAt = Date(timeIntervalSince1970: 1_790_000_000)
        // La session pose son propre marqueur à côté du fichier, la ligne de commande un
        // second dans Recordings, le seul dossier que parcourt la reprise.
        RecordingRecovery.beginSession(
            RecordingRecovery.Marker(
                audioPath: elsewhere.path, startedAt: startedAt, processIdentifier: 999_997,
                isChannelSeparated: false, hasMicrophone: true, hasSystemAudio: false))
        let sideMarker = RecordingRecovery.markerURL(forAudio: elsewhere)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sideMarker.path))
        let pointer = try XCTUnwrap(
            CaptureRecovery.beginPointer(
                to: elsewhere, in: workspace, sources: .microphoneOnly, startedAt: startedAt,
                processIdentifier: 999_997))
        let store = LibraryStore(database: try AppDatabase.inMemory())

        let restored = try CaptureRecovery.restoreAll(in: workspace, store: store)

        XCTAssertEqual(restored.count, 1)
        let recording = try XCTUnwrap(restored.first?.recording)
        XCTAssertEqual(recording.sourcePath, elsewhere.standardizedFileURL.path)
        XCTAssertEqual(recording.duration, 2, accuracy: 0.05)
        XCTAssertEqual(recording.recordedAt, startedAt)
        XCTAssertNotNil(recording.checksum)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pointer.path))
        // Rien ne reste dans le dossier de l'utilisateur, hors de l'espace de travail.
        XCTAssertFalse(FileManager.default.fileExists(atPath: sideMarker.path))
        XCTAssertTrue(try CaptureRecovery.restoreAll(in: workspace, store: store).isEmpty)

        // Une capture rangée dans Recordings a déjà son marqueur au bon endroit.
        XCTAssertNil(
            CaptureRecovery.beginPointer(
                to: workspace.recordingsDirectory.appendingPathComponent("x.wav"), in: workspace,
                sources: .both))
    }

    func testRecoverCommandAddsAnAbandonedCaptureOnce() throws {
        let root = try makeTemporaryDirectory()
        let workspace = Workspace(root: root)
        try workspace.prepare()
        let audio = workspace.recordingsDirectory.appendingPathComponent("Recording 2026-10-02.wav")
        try writeTone(seconds: 2, to: audio, leaveHeaderUnclosed: true)
        RecordingRecovery.beginSession(
            RecordingRecovery.Marker(
                audioPath: audio.path, startedAt: Date(timeIntervalSince1970: 1_790_000_000),
                processIdentifier: 999_996, isChannelSeparated: false, hasMicrophone: true,
                hasSystemAudio: false))

        let run = try runCLI(["recover", "--json", "--workspace", root.path])
        XCTAssertEqual(run.status, 0, run.errorOutput)
        let restored = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(run.output.utf8)) as? [[String: Any]])
        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored.first?["path"] as? String, audio.path)

        let again = try runCLI(["recover", "--workspace", root.path])
        XCTAssertEqual(again.status, 0, again.errorOutput)
        XCTAssertTrue(again.errorOutput.contains("No interrupted recording"), again.errorOutput)
    }

    // MARK: - --quiet

    func testQuietSilencesTheStandardErrorOnlyWhileItLasts() throws {
        let file = try makeTemporaryDirectory().appendingPathComponent("stderr.txt")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        let original = dup(STDERR_FILENO)
        dup2(handle.fileDescriptor, STDERR_FILENO)

        let silencer = StandardErrorSilencer()
        FileHandle.standardError.write(Data("avant\n".utf8))
        silencer.silence()
        FileHandle.standardError.write(Data("journal du moteur\n".utf8))
        fputs("journal C\n", stderr)
        silencer.restore()
        FileHandle.standardError.write(Data("après\n".utf8))

        dup2(original, STDERR_FILENO)
        close(original)
        try handle.close()
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "avant\naprès\n")
    }

    /// L'inventaire des sorties réseau est la seule surface où l'utilisateur peut vérifier
    /// la promesse « rien ne sort de la machine ». Affiché en anglais, il serait illisible
    /// pour huit langues sur neuf, et les chemins de réglages cités ne correspondraient à
    /// rien de ce qu'il voit à l'écran.
    ///
    /// Les clés viennent de l'inventaire lui-même : écrites ici à la main, elles avaient
    /// survécu à leur renommage dans le code, et le cas relisait des traductions que plus rien
    /// n'affichait. Un texte anglais qui cite un chemin de réglages (« Settings ▸ ») doit le
    /// citer en français avec « Réglages » ; le téléchargeur, jamais automatique, n'en cite pas.
    func testNetworkDisclosureReadsInTheInterfaceLanguage() throws {
        var unmerged: [String] = []
        for surface in NetworkDisclosure.all {
            for (key, english) in [
                (surface.destinationKey, surface.destination),
                (surface.triggerKey, surface.trigger), (surface.settingKey, surface.setting),
            ] {
                guard let french = try frenchTranslation(key) else {
                    unmerged.append(key)
                    continue
                }
                XCTAssertNotEqual(french, english, key)
                if english.contains("Settings ▸") {
                    XCTAssertTrue(
                        french.contains("Réglages"),
                        "le chemin cité doit porter les libellés que l'utilisateur voit : \(french)")
                }
            }
        }
        // Les clés d'un lot n'entrent dans les tables qu'à la fusion de ses fragments de
        // traduction : avant, il n'y a rien à vérifier pour elles, et le dire vaut mieux que
        // de les compter comme bonnes.
        if !unmerged.isEmpty {
            throw XCTSkip("traductions pas encore fusionnées : \(unmerged.joined(separator: ", "))")
        }
    }

    /// La sortie de la ligne de commande, elle, reste en anglais : c'est une surface pour
    /// programmes, elle ne doit pas changer avec la langue de l'utilisateur.
    func testNetworkCommandStaysInEnglish() throws {
        let workspace = try makeTemporaryDirectory().appendingPathComponent("jamais-créé")
        let run = try runCLI(["network", "--workspace", workspace.path])
        XCTAssertEqual(run.status, 0, run.errorOutput)
        // L'inventaire ne lit pas la bibliothèque : il ne crée ni n'ouvre d'espace de travail.
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.path))
        XCTAssertTrue(run.output.contains("huggingface.co"), run.output)
        XCTAssertTrue(run.output.contains("Settings ▸ Privacy"), run.output)
        XCTAssertFalse(run.output.contains("Réglages"), run.output)
    }

    // MARK: - Français des ressources du cœur

    func testFrenchSpeakerPrefixKeepsTheColonAttachedToTheName() throws {
        let prefix = try frenchString("export.speakerPrefix")
        let colon = try XCTUnwrap(prefix.firstIndex(of: ":"))
        let before = prefix[prefix.index(before: colon)]
        // Sans espace insécable, le deux-points peut se retrouver seul en début de ligne dans
        // un sous-titre SRT ou un marqueur Final Cut.
        XCTAssertEqual(before, "\u{00A0}")
        XCTAssertTrue(prefix.hasSuffix(": "), "l'espace qui suit doit rester sécable")
    }

    func testFrenchChannelLabelUsesTheWordOfTheChannelSetting() throws {
        let setting = try frenchString("channelMode.separatedSources")
        let label = try frenchString("channel.generic")
        XCTAssertTrue(setting.lowercased().contains("canal"), setting)
        XCTAssertTrue(label.lowercased().contains("canal"), label)
        XCTAssertFalse(label.lowercased().contains("voie"), label)
    }

    // MARK: - Utilitaires

    private func makeTemporaryDirectory() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("automation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Écrit un vrai WAV de capture (16 kHz mono, entiers sur 16 bits). Avec
    /// `leaveHeaderUnclosed`, l'en-tête est ramené à l'état que laisse un processus tué :
    /// RIFF annonce 4 088 octets et le chunk `data` une longueur nulle, l'audio restant
    /// entier sur le disque.
    private func writeTone(seconds: Double, to url: URL, leaveHeaderUnclosed: Bool = false)
        throws
    {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let format = try XCTUnwrap(
            AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false))
        let frames = AVAudioFrameCount(seconds * 16000)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for index in 0..<Int(frames) { samples[index] = 0.05 * sin(Float(index) / 40) }
        do {
            let file = try AVAudioFile(
                forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
                interleaved: false)
            try file.write(from: buffer)
        }
        guard leaveHeaderUnclosed else { return }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: 4)
        try handle.write(contentsOf: Data([0xF8, 0x0F, 0x00, 0x00]))
        try handle.seek(toOffset: 4092)
        try handle.write(contentsOf: Data([0, 0, 0, 0]))
        try handle.synchronize()
    }

    private func makeScript(in directory: URL, body: String, named name: String) throws
        -> PostProcessingScript
    {
        let url = directory.appendingPathComponent(name)
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return PostProcessingScript(name: name, path: url.path)
    }

    /// Document dont le JSON dépasse largement les 64 Kio du tampon d'un tube Unix.
    private func makeLargeDocument() -> TranscriptDocument {
        let recording = Recording(id: 1, sourcePath: "/tmp/a.wav", title: "Réunion", duration: 3600)
        var segments: [Segment] = []
        var words: [Int64: [Word]] = [:]
        for index in 0..<400 {
            let id = Int64(index + 1)
            let start = Double(index)
            segments.append(
                Segment(
                    id: id, recordingId: 1, start: start, end: start + 1,
                    text: "un tour de parole assez long pour peser dans le document exporté",
                    orderIndex: index))
            words[id] = (0..<12).map {
                Word(
                    id: Int64(index * 12 + $0), segmentId: id, start: start,
                    end: start + 1, text: "mot\($0)", orderIndex: $0)
            }
        }
        return TranscriptDocument(recording: recording, segments: segments, words: words)
    }

    private func makeServer() throws -> (MCPServer, Int64) {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let recording = try store.insert(
            Recording(sourcePath: "/tmp/a.wav", title: "Réunion", duration: 12))
        let id = try XCTUnwrap(recording.id)
        try store.replaceTranscript(
            recordingId: id,
            speakers: [
                Speaker(recordingId: id, engineLabel: "S1", displayName: "Marie", isNamed: true),
                Speaker(recordingId: id, engineLabel: "S2", displayName: "Paul", isNamed: true),
            ],
            segments: [
                (Segment(recordingId: id, start: 0, end: 2, text: "le budget"), []),
                (Segment(recordingId: id, start: 2, end: 4, text: "d'accord"), []),
            ],
            labelForSegment: [0: "S1", 1: "S2"])
        let workspace = Workspace(root: try makeTemporaryDirectory())
        return (MCPServer(store: store, workspace: workspace), id)
    }

    /// Deux enregistrements dont les identifiants de locuteurs se suivent : « Speaker 1 »
    /// vaut 1 dans le premier et 3 dans le second, la confusion que les contrôles écartent.
    private func makeTwoRecordingServer() throws -> (MCPServer, LibraryStore, Int64, Int64) {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        var ids: [Int64] = []
        for title in ["Entretien", "Réunion"] {
            let recording = try store.insert(
                Recording(sourcePath: "/tmp/\(title).wav", title: title, duration: 12))
            let id = try XCTUnwrap(recording.id)
            ids.append(id)
            try store.replaceTranscript(
                recordingId: id,
                speakers: [
                    Speaker(recordingId: id, engineLabel: "S1", displayName: "Speaker 1"),
                    Speaker(recordingId: id, engineLabel: "S2", displayName: "Speaker 2"),
                ],
                segments: [
                    (
                        Segment(recordingId: id, start: 0, end: 2, text: "le budget"),
                        [
                            Word(segmentId: 0, start: 0, end: 1, text: "le"),
                            Word(segmentId: 0, start: 1, end: 2, text: "budget"),
                        ]
                    ),
                    (Segment(recordingId: id, start: 2, end: 4, text: "d'accord"), []),
                    (Segment(recordingId: id, start: 4, end: 6, text: "on vote"), []),
                ],
                labelForSegment: [0: "S1", 1: "S2", 2: "S1"])
        }
        return (
            MCPServer(store: store, workspace: Workspace(root: try makeTemporaryDirectory())),
            store, ids[0], ids[1]
        )
    }

    private func transcriptObject(_ server: MCPServer, _ arguments: [String: Any]) throws
        -> [String: Any]
    {
        let text = try server.call(tool: "get_transcript", arguments: arguments)
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    private func speakerIds(of server: MCPServer, recordingId: Int64) throws -> [Int64] {
        let listed = try server.call(tool: "list_speakers", arguments: ["recording_id": recordingId])
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(listed.utf8)) as? [[String: Any]])
        return try object.map { Int64(try XCTUnwrap($0["id"] as? Int)) }
    }

    private func firstSegmentId(of server: MCPServer, recordingId: Int64) throws -> Int64 {
        let transcript = try server.call(
            tool: "get_transcript", arguments: ["recording_id": recordingId])
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(transcript.utf8)) as? [String: Any])
        let segments = try XCTUnwrap(object["segments"] as? [[String: Any]])
        return Int64(try XCTUnwrap(segments.first?["id"] as? Int))
    }

    private func frenchString(_ key: String) throws -> String {
        let url = try XCTUnwrap(CoreResources.bundle.url(forResource: "fr", withExtension: "lproj"))
        let bundle = try XCTUnwrap(Bundle(url: url))
        return bundle.localizedString(forKey: key, value: "", table: nil)
    }

    /// Traduction française d'une clé, nulle quand la table ne la contient pas encore.
    private func frenchTranslation(_ key: String) throws -> String? {
        let url = try XCTUnwrap(CoreResources.bundle.url(forResource: "fr", withExtension: "lproj"))
        let bundle = try XCTUnwrap(Bundle(url: url))
        let absent = "\u{1}absent"
        let value = bundle.localizedString(forKey: key, value: absent, table: nil)
        return value == absent ? nil : value
    }

    /// Lance le binaire `transcriber` construit à côté du paquet de tests. L'entrée standard
    /// est branchée sur /dev/null : c'est la situation d'un script ou d'une tâche planifiée.
    ///
    /// L'environnement est isolé : aucune variable TRANSCRIBER_* de la session ne passe, et
    /// le fichier de configuration est un objet vide, pour qu'un réglage personnel ne change
    /// pas le résultat d'un test.
    private func runCLI(_ arguments: [String], environment overrides: [String: String] = [:])
        throws -> (status: Int32, output: String, errorOutput: String)
    {
        let launched = try launchCLI(arguments, environment: overrides)
        launched.waitUntilExit()
        return (launched.process.terminationStatus, launched.output, launched.errorOutput)
    }

    /// Lance le binaire sans attendre sa fin, pour agir sur lui pendant qu'il travaille.
    private func launchCLI(_ arguments: [String], environment overrides: [String: String] = [:])
        throws -> LaunchedCLI
    {
        let binary = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("transcriber")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else {
            throw XCTSkip("binaire transcriber absent : lancer d'abord swift build")
        }
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        // Espace de travail et configuration jetables : une commande lancée sans `--workspace`
        // ouvrait la bibliothèque réelle de qui exécute les tests et y appliquait les
        // migrations de la branche en cours.
        process.environment = try cliEnvironment(overrides)
        let output = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = output
        process.standardError = errorPipe
        process.standardInput = try XCTUnwrap(FileHandle(forReadingAtPath: "/dev/null"))
        try process.run()
        return LaunchedCLI(process: process, output: output, errorOutput: errorPipe)
    }

    /// Environnement de la CLI lancée par un test.
    ///
    /// Aucune variable TRANSCRIBER_* de la session ne passe, et le fichier de configuration
    /// est un objet vide, pour qu'un réglage personnel ne change pas le résultat d'un test.
    /// L'espace de travail par défaut est jetable : une commande lancée sans `--workspace`
    /// ouvrirait sinon la bibliothèque réelle et y appliquerait les migrations en cours de
    /// développement, ce qui s'est déjà produit.
    private func cliEnvironment(_ overrides: [String: String]) throws -> [String: String] {
        let scratch = try makeTemporaryDirectory()
        let emptyConfiguration = scratch.appendingPathComponent("config.json")
        try Data("{}".utf8).write(to: emptyConfiguration)
        var environment = ProcessInfo.processInfo.environment.filter {
            !$0.key.hasPrefix("TRANSCRIBER_")
        }
        environment["TRANSCRIBER_CONFIG"] = emptyConfiguration.path
        environment["TRANSCRIBER_WORKSPACE"] =
            scratch.appendingPathComponent("workspace", isDirectory: true).path
        environment.merge(overrides) { _, new in new }
        return environment
    }
}

/// Binaire `transcriber` en cours d'exécution.
///
/// Les deux sorties sont lues en même temps, chacune sur son fil : une sortie d'erreur
/// pleine bloquerait sinon le programme pendant qu'on attend la fin de l'autre.
private final class LaunchedCLI: @unchecked Sendable {
    let process: Process
    private let outputBox = DataBox()
    private let errorBox = DataBox()
    private let readers = DispatchGroup()

    init(process: Process, output: Pipe, errorOutput: Pipe) {
        self.process = process
        for (pipe, box) in [(output, outputBox), (errorOutput, errorBox)] {
            readers.enter()
            DispatchQueue.global().async { [readers] in
                box.data = pipe.fileHandleForReading.readDataToEndOfFile()
                readers.leave()
            }
        }
    }

    var output: String { String(decoding: outputBox.data, as: UTF8.self) }
    var errorOutput: String { String(decoding: errorBox.data, as: UTF8.self) }

    func waitUntilExit() {
        readers.wait()
        process.waitUntilExit()
    }

    /// - Returns: faux quand le programme tourne encore au bout du délai.
    func waitForExit(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        guard !process.isRunning else { return false }
        waitUntilExit()
        return true
    }

    /// Arrête un programme resté bloqué, pour qu'un test en échec ne laisse rien derrière
    /// lui : le tube nommé reçoit un écrivain, ce qui débloque son lecteur, puis le
    /// processus est tué.
    func stop(unblocking fifo: URL) {
        guard process.isRunning else { return }
        let descriptor = open(fifo.path, O_WRONLY | O_NONBLOCK)
        if descriptor >= 0 { close(descriptor) }
        process.terminate()
        _ = waitForExit(timeout: 5)
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
}

/// Octets lus sur un autre fil.
private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = Data()
    var data: Data {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Appel reçu de la garde d'interruption, sur la file des signaux.
private final class InterruptionRecorder: @unchecked Sendable {
    struct Call {
        let signal: Int32
        let outcome: TranscriptionInterruptGuard.Outcome
        let title: String?
    }

    private let received = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var stored: Call?

    func record(_ signal: Int32, _ outcome: TranscriptionInterruptGuard.Outcome, _ title: String?) {
        lock.withLock { stored = Call(signal: signal, outcome: outcome, title: title) }
        received.signal()
    }

    func wait(timeout: TimeInterval) -> Call? {
        guard received.wait(timeout: .now() + timeout) == .success else { return nil }
        return lock.withLock { stored }
    }
}

/// Actions reçues de la pédale, lues après coup par le test.
private final class ActionCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [FootPedalController.Action] = []

    func append(_ action: FootPedalController.Action) { lock.withLock { stored.append(action) } }
    var actions: [FootPedalController.Action] { lock.withLock { stored } }
}
