import Foundation
import XCTest

@testable import TranscriberCore

/// Verrou de veille : ce que la machine subit pendant un travail long.
///
/// Le défaut que ces cas surveillent ne se voit pas depuis l'application : un jeton oublié
/// laisse le Mac éveillé sans rien afficher, et un jeton jamais posé laisse une file de
/// traitement s'interrompre à la veille sans message. Seul le compte des jetons vivants,
/// relevé de l'intérieur, distingue les deux.
final class PowerRegressionTests: XCTestCase {

    func testHoldsOneActivityPerHolderWhenSeveralOverlap() {
        let before = ActivityGuard.activeCount

        let recording = ActivityGuard.hold(.recording)
        let processing = ActivityGuard.hold(.processing)
        XCTAssertEqual(
            ActivityGuard.activeCount, before + 2,
            "un enregistrement et un traitement simultanés tiennent chacun leur verrou")

        recording.release()
        processing.release()
        XCTAssertEqual(ActivityGuard.activeCount, before)
    }

    func testKeepsMacAwakeUntilTheLastHolderReleases() {
        let before = ActivityGuard.activeCount

        let first = ActivityGuard.hold(.processing)
        let second = ActivityGuard.hold(.processing)
        first.release()
        XCTAssertEqual(
            ActivityGuard.activeCount, before + 1,
            "le second fichier de la file tient encore la machine éveillée")

        second.release()
        XCTAssertEqual(ActivityGuard.activeCount, before)
    }

    func testReleasingTwiceDoesNotUnbalanceTheCount() {
        let before = ActivityGuard.activeCount
        let token = ActivityGuard.hold(.recording)
        token.release()
        token.release()
        XCTAssertEqual(
            ActivityGuard.activeCount, before,
            "un second relâchement ne doit pas décompter le verrou d'un autre travail")
    }

    func testForgottenTokenIsReleasedWhenItGoesAway() {
        let before = ActivityGuard.activeCount
        do {
            let token = ActivityGuard.hold(.downloading)
            XCTAssertEqual(ActivityGuard.activeCount, before + 1)
            _ = token
        }
        XCTAssertEqual(
            ActivityGuard.activeCount, before,
            "un chemin de sortie oublié laisserait sinon le Mac incapable de dormir")
    }

    /// Mesure externe : le verrou doit être visible par le système, pas seulement par notre
    /// compteur. `pmset -g assertions` liste les assertions du processus courant sans
    /// privilège particulier. Le cas est ignoré là où l'outil n'existe pas.
    func testAssertionIsVisibleToTheSystemWhileHeld() throws {
        let pmset = URL(fileURLWithPath: "/usr/bin/pmset")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: pmset.path))

        let token = ActivityGuard.hold(.processing)
        defer { token.release() }

        let process = Process()
        process.executableURL = pmset
        process.arguments = ["-g", "assertions"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let report = String(decoding: data, as: UTF8.self)
        let pid = ProcessInfo.processInfo.processIdentifier
        let mentionsUs = report
            .split(separator: "\n")
            .contains { $0.contains("pid \(pid)") && $0.contains("PreventUserIdleSystemSleep") }
        XCTAssertTrue(
            mentionsUs,
            "le système doit voir l'assertion, sinon la machine s'endort malgré notre compteur")
    }
}
