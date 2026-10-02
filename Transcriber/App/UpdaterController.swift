import Combine
import Foundation
import Observation
import Sparkle
import SwiftUI

/// Mises à jour de l'application par Sparkle (D8-09).
///
/// Une 1.0 distribuée hors App Store sans canal de mise à jour reste chez chacun avec ses
/// défauts. Le contrôleur vit autant que l'application : Sparkle planifie ses vérifications
/// depuis lui, et le relâcher les arrêterait.
///
/// La vérification automatique n'est jamais activée d'office : `SUEnableAutomaticChecks` est
/// absent de l'Info.plist, et Sparkle pose lui-même la question au deuxième lancement. Les
/// deux réglages se lisent et s'écrivent directement sur l'updater, qui les garde dans les
/// préférences : les doubler par des préférences à nous ferait deux vérités.
@MainActor
@Observable
final class UpdaterController {

    static let shared = UpdaterController()

    /// Faux dans une compilation Debug : `Scripts/install_app.sh` en pose une dans
    /// `/Applications`, et Sparkle y comparerait la version de développement au flux public,
    /// jusqu'à proposer d'installer la version publiée par-dessus.
    let isActive: Bool

    private(set) var canCheckForUpdates = false
    private(set) var automaticallyChecksForUpdates = false
    private(set) var automaticallyDownloadsUpdates = false
    /// Faux tant que la vérification automatique est coupée : Sparkle n'autorise le
    /// téléchargement automatique qu'avec elle.
    private(set) var allowsAutomaticUpdates = false
    /// Une mise à jour est prête et attend la fin d'un enregistrement pour relancer.
    private(set) var relaunchWaitsForRecording = false

    /// Dit si une capture est en cours. Une relance pour installer passerait par
    /// `applicationShouldTerminate`, qui referme la capture : rien ne se perdrait, mais
    /// l'entretien s'arrêterait au milieu.
    @ObservationIgnored var isRecording: @MainActor () -> Bool = {
        IntentBridge.shared.model?.isRecordingAnywhere ?? false
    }

    @ObservationIgnored private let controller: SPUStandardUpdaterController
    @ObservationIgnored private let delegate: UpdaterDelegate
    @ObservationIgnored private var observations: Set<AnyCancellable> = []

    private init() {
        let delegate = UpdaterDelegate()
        self.delegate = delegate
        controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: delegate, userDriverDelegate: nil)
        #if DEBUG
        isActive = false
        #else
        isActive = true
        #endif
        delegate.owner = self
        if isActive { controller.startUpdater() }
        observeUpdater()
    }

    var lastUpdateCheckDate: Date? { controller.updater.lastUpdateCheckDate }

    func checkForUpdates() {
        AppLog.updates.notice("Check for updates requested")
        controller.checkForUpdates(nil)
    }

    /// Écrit seulement sur un geste de l'utilisateur : Sparkle garde la valeur et relance son
    /// calendrier peu après.
    func setAutomaticallyChecksForUpdates(_ value: Bool) {
        controller.updater.automaticallyChecksForUpdates = value
    }

    func setAutomaticallyDownloadsUpdates(_ value: Bool) {
        controller.updater.automaticallyDownloadsUpdates = value
    }

    /// Les propriétés de l'updater sont observables par KVO et changent sur le fil principal ;
    /// les recopier ici rend les menus et les réglages réactifs sans interroger Sparkle à
    /// chaque affichage.
    private func observeUpdater() {
        let updater = controller.updater
        func follow(_ path: KeyPath<SPUUpdater, Bool>, into apply: @escaping (UpdaterController, Bool) -> Void) {
            updater.publisher(for: path)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] value in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        apply(self, value)
                    }
                }
                .store(in: &observations)
        }
        follow(\.canCheckForUpdates) { $0.canCheckForUpdates = $1 }
        follow(\.automaticallyChecksForUpdates) { $0.automaticallyChecksForUpdates = $1 }
        follow(\.automaticallyDownloadsUpdates) { $0.automaticallyDownloadsUpdates = $1 }
        follow(\.allowsAutomaticUpdates) { $0.allowsAutomaticUpdates = $1 }
    }

    /// Diffère la relance jusqu'à la fin de la capture, vérifiée toutes les deux secondes.
    fileprivate func relaunchAfterRecording(_ install: @escaping () -> Void) {
        relaunchWaitsForRecording = true
        AppLog.updates.notice("Update relaunch postponed until the recording ends")
        Task { @MainActor [weak self] in
            while self?.isRecording() == true {
                try? await Task.sleep(for: .seconds(2))
            }
            self?.relaunchWaitsForRecording = false
            AppLog.updates.notice("Recording finished, installing the update")
            install()
        }
    }
}

/// Délégué de Sparkle, séparé du contrôleur : il doit exister avant lui.
@MainActor
private final class UpdaterDelegate: NSObject, SPUUpdaterDelegate {
    weak var owner: UpdaterController?

    func updater(
        _ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        guard let owner, owner.isRecording() else { return false }
        owner.relaunchAfterRecording(installHandler)
        return true
    }
}

/// Transcriber ▸ Rechercher les mises à jour…
struct CheckForUpdatesMenuItem: View {
    private var updater: UpdaterController { .shared }

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.canCheckForUpdates)
    }
}
