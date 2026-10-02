import Foundation
import XCTest

@testable import TranscriberCore

/// L'inventaire des sorties réseau doit rester vrai.
///
/// Une promesse de confidentialité vérifiée à la main se démode au premier appel réseau
/// ajouté, sans que rien ne le signale. Le cas ci-dessous relit les sources du cœur et
/// compare les adresses qu'on y écrit à celles que l'inventaire déclare : ajouter un appel
/// sans le déclarer fait échouer la construction, et non pas la confiance de l'utilisateur.
final class NetworkDisclosureTests: XCTestCase {

    /// Racine des sources du cœur, retrouvée depuis le fichier de test lui-même.
    private var coreSources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // TranscriberCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // TranscriberCore
            .appendingPathComponent("Sources/TranscriberCore", isDirectory: true)
    }

    func testEveryAddressWrittenInTheCoreIsDeclaredInTheDisclosure() throws {
        let declared = Set(NetworkDisclosure.all.flatMap(\.hosts))
        let enumerator = FileManager.default.enumerator(
            at: coreSources, includingPropertiesForKeys: nil)
        var undeclared: [String] = []

        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for (number, line) in text.components(separatedBy: .newlines).enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                // Les commentaires citent des adresses de documentation : ce ne sont pas
                // des connexions.
                guard !trimmed.hasPrefix("//"), !trimmed.hasPrefix("///") else { continue }
                for scheme in ["https://", "http://"] {
                    var search = trimmed[...]
                    while let start = search.range(of: scheme) {
                        let rest = search[start.upperBound...]
                        let host = String(
                            rest.prefix(while: { $0 != "/" && $0 != "\"" && $0 != " " }))
                        search = rest
                        guard !host.isEmpty else { continue }
                        // Les espaces de noms XML ne sont pas des connexions : ils nomment
                        // un format, ils ne sont jamais joints.
                        guard !host.contains("w3.org"), !host.contains("openxmlformats.org"),
                            !host.contains("purl.org"), !host.contains("apple.com/DTDs")
                        else { continue }
                        if !declared.contains(host) {
                            undeclared.append(
                                "\(url.lastPathComponent):\(number + 1) → \(host)")
                        }
                    }
                }
            }
        }

        XCTAssertTrue(
            undeclared.isEmpty,
            "adresse jointe sans être déclarée dans NetworkDisclosure : \(undeclared.joined(separator: ", "))")
    }

    func testEverySurfaceNamesItsDestinationItsTriggerAndItsSetting() {
        for surface in NetworkDisclosure.all {
            XCTAssertFalse(surface.destination.isEmpty, surface.key)
            XCTAssertFalse(surface.trigger.isEmpty, surface.key)
            XCTAssertFalse(surface.setting.isEmpty, surface.key)
            XCTAssertFalse(surface.localizedDestination.isEmpty, surface.key)
            XCTAssertFalse(surface.localizedTrigger.isEmpty, surface.key)
            XCTAssertFalse(surface.localizedSetting.isEmpty, surface.key)
        }
        // Seules deux destinations dépendent de l'utilisateur : le site d'un média et
        // l'éditeur d'un outil d'abonnement.
        XCTAssertEqual(
            Set(NetworkDisclosure.all.filter(\.hosts.isEmpty).map(\.key)), ["media", "subscription"])
        XCTAssertEqual(
            Set(NetworkDisclosure.all.map(\.key)).count, NetworkDisclosure.all.count,
            "deux surfaces ne peuvent pas partager le même identifiant")
    }

    /// Des descriptions se glissaient parmi les hôtes (« the address you paste ») et
    /// s'affichaient en anglais dans les huit autres langues. Les hôtes sont des noms à
    /// recopier dans un pare-feu ; les descriptions se traduisent à part.
    func testHostsAreHostNamesAndDescriptionsAreTranslatedApart() {
        for surface in NetworkDisclosure.all {
            for host in surface.hosts {
                XCTAssertFalse(host.contains(" "), "\(surface.key) : « \(host) » n'est pas un hôte")
                XCTAssertTrue(host.contains("."), "\(surface.key) : « \(host) » n'est pas un hôte")
            }
        }
        let keys = NetworkDisclosure.all.map(\.key)
        let destinations = NetworkDisclosure.all.map(\.localizedDestination)
        XCTAssertEqual(Set(destinations).count, keys.count, "chaque surface a sa propre description")
    }

    /// L'installation de yt-dlp est redirigée vers release-assets.githubusercontent.com,
    /// que l'inventaire taisait : un pare-feu réglé sur cette liste bloquait l'installation.
    func testDeclaresTheServerGitHubRedirectsReleaseFilesTo() throws {
        let downloader = try XCTUnwrap(NetworkDisclosure.all.first { $0.key == "downloader" })
        XCTAssertTrue(downloader.hosts.contains("release-assets.githubusercontent.com"))
        XCTAssertTrue(downloader.hosts.contains("github.com"))
    }

    /// Le réglage « Autoriser l'import depuis une adresse » ne coupe pas l'installation de
    /// yt-dlp : l'inventaire affirmait le contraire.
    func testTheYtDlpDownloadDoesNotClaimASettingThatDoesNotStopIt() throws {
        let downloader = try XCTUnwrap(NetworkDisclosure.all.first { $0.key == "downloader" })
        XCTAssertFalse(downloader.setting.contains("Allow Import from a URL"))
    }

    /// La table citait deux boutons, « Install yt-dlp » et « Check for Updates », et
    /// affirmait que seuls ceux-là lançaient le téléchargement. « Update yt-dlp », « Install a
    /// Copy Transcriber Keeps Updated » et la commande `transcriber downloader install` le
    /// lancent aussi : la table qui sert à vérifier la promesse en omettait trois.
    func testTheYtDlpDownloadNamesEveryWayToStartIt() throws {
        let downloader = try XCTUnwrap(NetworkDisclosure.all.first { $0.key == "downloader" })
        XCTAssertTrue(downloader.trigger.contains("transcriber downloader install"))
        XCTAssertTrue(downloader.trigger.contains("Settings ▸ Automation"))
        XCTAssertTrue(downloader.trigger.contains("Import from a URL"))
        for button in ["Install yt-dlp", "Check for Updates"] {
            XCTAssertFalse(
                downloader.trigger.contains(button),
                "une liste de boutons se démode au premier bouton ajouté : \(button)")
        }
        XCTAssertFalse(downloader.setting.contains("buttons"), downloader.setting)
    }

    /// Le téléchargement d'un modèle manquant pendant une transcription, permis par défaut,
    /// et celui de la ligne de commande n'apparaissaient nulle part.
    func testTheModelDownloadNamesEveryTrigger() throws {
        let models = try XCTUnwrap(NetworkDisclosure.all.first { $0.key == "models" })
        XCTAssertTrue(models.trigger.contains("transcriber models install"))
        XCTAssertTrue(models.trigger.contains("--allow-downloads"))
        XCTAssertTrue(models.trigger.contains("transcription"))
        XCTAssertTrue(models.hosts.contains("huggingface.co"))
        XCTAssertTrue(models.hosts.contains("*.hf.co"), "les fichiers sont servis par *.hf.co")
    }

    /// La ligne de commande affiche l'anglais de la table, l'interface la traduction de la
    /// clé : les deux doivent dire la même chose. Avant fusion des traductions, la table
    /// anglaise ne connaît pas encore les clés nouvelles et rend la valeur du code, ce qui
    /// passe ; après fusion, un écart entre le fragment et le code fait échouer ce cas.
    func testTheEnglishTableSaysWhatTheCommandLinePrints() throws {
        let url = try XCTUnwrap(CoreResources.bundle.url(forResource: "en", withExtension: "lproj"))
        let english = try XCTUnwrap(Bundle(url: url))
        var keys: [String] = []
        for surface in NetworkDisclosure.all {
            for text in [surface.destinationText, surface.triggerText, surface.settingText] {
                keys.append(text.key)
                XCTAssertEqual(
                    english.localizedString(forKey: text.key, value: text.english, table: nil),
                    text.english, text.key)
            }
        }
        XCTAssertEqual(Set(keys).count, keys.count, "deux textes ne partagent pas une clé")
    }

    /// Les mises à jour passent par Sparkle : son flux et ses archives sont des sorties de
    /// plus, coupées par un réglage précis.
    func testDeclaresTheUpdateFeedAndItsArchives() throws {
        let updates = try XCTUnwrap(NetworkDisclosure.all.first { $0.key == "updates" })
        XCTAssertTrue(updates.hosts.contains("charlie404.github.io"))
        XCTAssertTrue(updates.hosts.contains("github.com"))
        XCTAssertTrue(updates.hosts.contains("release-assets.githubusercontent.com"))
        XCTAssertEqual(updates.setting, "Settings ▸ General ▸ Updates")
    }

    /// « editor », faux ami en anglais, laissait croire que le texte restait dans un éditeur
    /// local : il part chez l'éditeur de l'outil, Anthropic ou OpenAI.
    func testTheSubscriptionDestinationNamesTheCompanies() throws {
        let subscription = try XCTUnwrap(NetworkDisclosure.all.first { $0.key == "subscription" })
        XCTAssertFalse(subscription.trigger.contains("editor"))
        XCTAssertTrue(subscription.destination.contains("Anthropic"))
        XCTAssertTrue(subscription.destination.contains("OpenAI"))
    }

    /// La déduction des noms des locuteurs passe par le même service externe que le résumé,
    /// mais la table ne citait que le résumé, le compte rendu et la question : l'utilisateur
    /// qui la consultait ne pouvait pas savoir que « Nommer par le contexte » envoyait aussi
    /// la transcription.
    func testTheExternalServiceNamesEveryFeatureThatSendsTheTranscript() throws {
        let analysis = try XCTUnwrap(NetworkDisclosure.all.first { $0.key == "analysis" })
        for feature in ["summary", "meeting notes", "question", "Name from Context"] {
            XCTAssertTrue(analysis.trigger.contains(feature), "\(feature) : \(analysis.trigger)")
        }
        // Les deux outils d'abonnement sont nommés, comme dans le choix du fournisseur.
        let subscription = try XCTUnwrap(NetworkDisclosure.all.first { $0.key == "subscription" })
        XCTAssertTrue(subscription.trigger.contains("Claude Code"), subscription.trigger)
        XCTAssertTrue(subscription.trigger.contains("Codex CLI"), subscription.trigger)
    }

    func testALocalAnalysisEndpointIsReportedAsStayingOnTheMachine() {
        XCTAssertFalse(NetworkDisclosure.leavesTheMachine(endpoint: "http://127.0.0.1:11434/api/chat"))
        XCTAssertFalse(NetworkDisclosure.leavesTheMachine(endpoint: "http://localhost:11434"))
        XCTAssertTrue(
            NetworkDisclosure.leavesTheMachine(endpoint: "https://api.openai.com/v1/chat/completions"),
            "banaliser l'avertissement le rendrait inutile là où il compte")
    }
}
