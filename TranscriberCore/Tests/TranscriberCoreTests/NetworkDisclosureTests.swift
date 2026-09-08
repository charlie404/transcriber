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

    func testEverySurfaceNamesItsHostsItsTriggerAndItsSetting() {
        for surface in NetworkDisclosure.all {
            XCTAssertFalse(surface.hosts.isEmpty, surface.key)
            XCTAssertFalse(surface.trigger.isEmpty, surface.key)
            XCTAssertFalse(surface.setting.isEmpty, surface.key)
        }
        XCTAssertEqual(
            Set(NetworkDisclosure.all.map(\.key)).count, NetworkDisclosure.all.count,
            "deux surfaces ne peuvent pas partager le même identifiant")
    }

    func testALocalAnalysisEndpointIsReportedAsStayingOnTheMachine() {
        XCTAssertFalse(NetworkDisclosure.leavesTheMachine(endpoint: "http://127.0.0.1:11434/api/chat"))
        XCTAssertFalse(NetworkDisclosure.leavesTheMachine(endpoint: "http://localhost:11434"))
        XCTAssertTrue(
            NetworkDisclosure.leavesTheMachine(endpoint: "https://api.openai.com/v1/chat/completions"),
            "banaliser l'avertissement le rendrait inutile là où il compte")
    }
}
