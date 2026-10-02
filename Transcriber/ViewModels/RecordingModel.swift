import AVFoundation
import AppKit
import CoreAudio
import Foundation
import Observation
import SwiftUI
import TranscriberCore

/// Pilote l'enregistrement micro et audio système depuis l'interface (REC-01 à REC-08).
@MainActor
@Observable
final class RecordingModel {

    enum State: Equatable {
        case idle
        case preparing
        case recording(since: Date)
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var levels = CaptureLevels()
    private(set) var elapsed: Double = 0
    /// Transcription au fil de l'eau pendant l'enregistrement (REC-07), réduite à sa fin.
    private(set) var liveText: String = ""
    /// Vrai quand le début du texte en direct n'est plus affiché.
    private(set) var liveTextIsTruncated = false
    /// Raison pour laquelle le texte en direct s'est arrêté : modèle absent, téléchargements
    /// interdits. L'écran restait sinon sur « En attente de parole… » sans rien expliquer.
    private(set) var liveError: String?
    private(set) var isLiveTranscribing = false
    /// Anomalies relevées pendant l'enregistrement, les plus graves en tête. L'enregistrement
    /// continue, mais l'utilisateur est averti sur-le-champ.
    private(set) var alerts: [CaptureAlert] = []
    /// Après l'arrêt : pas un seul son du système reçu de tout l'enregistrement.
    private(set) var endedWithoutSystemSound = false
    /// La feuille de reprise suit un arrêt qui a échoué, et non une fermeture brutale : son
    /// texte doit le dire.
    var recoveryFollowsFailedStop = false

    /// Changer de source ou de micro après un échec vaut nouvel essai : l'écran ne doit pas
    /// garder affichée l'erreur d'une configuration qui n'est plus la sienne.
    var sources = CaptureSources.microphoneOnly {
        didSet { clearFailure() }
    }
    /// Micro choisi, par son UID ; nil pour suivre l'entrée par défaut du système.
    var selectedDeviceUID: String? {
        didSet {
            clearFailure()
            if selectedDeviceUID != nil { forgottenDeviceName = nil }
        }
    }
    /// Identifiant CoreAudio du micro choisi, retrouvé parmi les entrées branchées à
    /// l'instant ; nil pour l'entrée par défaut du système.
    ///
    /// Pour les captures lancées hors de cet écran (barre des menus, appel détecté), qui
    /// suivent le même choix sans avoir relu la liste des périphériques : un identifiant
    /// gardé tel quel désignerait encore un micro débranché.
    var selectedDeviceID: AudioDeviceID? {
        InputDeviceChoice.resolve(selectedUID: selectedDeviceUID, among: AudioDevices.inputs())
            .deviceID
    }
    private(set) var availableDevices: [AudioInputDevice] = []
    /// Nom du micro choisi qui a été débranché, pour dire pourquoi l'entrée a changé.
    private(set) var forgottenDeviceName: String?
    var liveTranscriptionEnabled = false
    private(set) var microphonePermission: CapturePermissions.Status = .undetermined
    private(set) var screenPermission: CapturePermissions.Status = .denied
    /// La demande d'enregistrement d'écran a été présentée pendant cette session. macOS
    /// n'applique l'accord qu'au lancement suivant : l'écran le dit au lieu de « refusé ».
    private(set) var screenAccessRequested = false

    private var session: RecordingSession?
    private var levelTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var liveTask: Task<Void, Never>?
    private var liveFeedTask: Task<Void, Never>?
    private var liveFeed: AsyncStream<[Float]>.Continuation?
    private var watchTask: Task<Void, Never>?
    private var listensForDevices = false
    /// Arrêt en cours : un second appel l'attend au lieu de rendre la main aussitôt.
    private var stopTask: Task<RecordingResult?, Never>?

    /// Reçoit l'enregistrement refermé, une fois, avant que `stop()` rende la main.
    ///
    /// L'import se faisait chez l'appelant de `stop()`. Un ⌘Q pendant la fermeture du fichier
    /// appelait `stop()` une seconde fois, qui rendait nil aussitôt : l'application quittait
    /// avant la fin de l'écriture, et le premier appelant n'avait pas toujours le temps
    /// d'importer. L'import fait partie de l'arrêt, que tous les appelants attendent.
    var onFinished: (@MainActor (RecordingResult) -> Void)?

    /// Prévenu quand le texte en direct cesse d'emprunter le moteur du pipeline.
    var onLiveTranscriptionEnded: (@MainActor () -> Void)?

    var isRecording: Bool {
        if case .recording = state { return true }
        return false
    }

    /// Anomalie qui rend la suite inutile : plus rien n'arrive sur le disque.
    var mustStop: Bool { alerts.contains(where: \.requiresStopping) }

    private func clearFailure() {
        if case .failed = state { state = .idle }
    }

    // MARK: - Périphériques

    /// Relit les entrées et revalide le micro choisi contre elles.
    ///
    /// L'identifiant d'un micro débranché restait sélectionné et faisait échouer
    /// l'enregistrement suivant ; il est maintenant oublié au profit de l'entrée par défaut,
    /// et son nom reste affiché le temps de le dire.
    func refreshDevices() {
        let previous = availableDevices
        availableDevices = AudioDevices.inputs()
        let resolution = InputDeviceChoice.resolve(
            selectedUID: selectedDeviceUID, among: availableDevices)
        if resolution.lostDevice {
            forgottenDeviceName =
                previous.first(where: { $0.uid == selectedDeviceUID })?.name ?? selectedDeviceUID
            selectedDeviceUID = nil
        }
        listenForDeviceChanges()
    }

    /// La liste suit les branchements sans attendre un clic sur « Actualiser ».
    ///
    /// Le modèle vit autant que l'application (constante d'`AppModel`) : l'écoute n'a pas à
    /// être retirée.
    private func listenForDeviceChanges() {
        guard !listensForDevices else { return }
        listensForDevices = true
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice] {
            var address = AudioObjectPropertyAddress(
                mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main
            ) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refreshDevices() }
            }
        }
    }

    // MARK: - Autorisations

    /// Relève l'état des autorisations pour l'afficher avant même d'appuyer sur Enregistrer.
    func refreshPermissions() {
        microphonePermission = CapturePermissions.microphone
        screenPermission = CapturePermissions.screenRecording
    }

    /// Présente la demande d'enregistrement d'écran, après l'explication de l'écran.
    ///
    /// Le bouton ouvrait Réglages Système sur une liste où Transcriber n'apparaît qu'après une
    /// première demande. La demande vient donc du bouton ; l'accord ne vaut qu'après relance.
    func requestScreenRecordingAccess() {
        screenAccessRequested = true
        CapturePermissions.requestScreenRecording()
        refreshPermissions()
    }

    /// Ouvre le volet de Réglages Système correspondant à l'autorisation manquante.
    func openPrivacySettings(_ kind: CapturePermissions.Kind) {
        guard let url = kind.settingsURL else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Cycle de vie

    /// Démarre une capture. Un échec précédent ne bloque rien : l'écran restait sinon inerte
    /// jusqu'à la relance de l'application, bouton actif et ancien message affiché.
    ///
    /// - Parameter workspaceMoveInProgress: vrai pendant un déplacement de l'espace de
    ///   travail. La capture est alors refusée, en plus du voile qui couvre l'écran : le
    ///   fichier s'écrirait dans l'ancien dossier, qui part à la Corbeille à la fin de la
    ///   copie, sans y avoir été recopié.
    func start(
        workspace: Workspace, engine: (any TranscriptionEngine)?, language: String?,
        workspaceMoveInProgress: Bool
    ) async {
        switch state {
        case .idle, .failed: break
        case .preparing, .recording: return
        }
        guard !workspaceMoveInProgress else {
            state = .failed(AppModel.workspaceMoveInProgressMessage)
            return
        }
        state = .preparing
        liveText = ""
        liveTextIsTruncated = false
        liveError = nil
        alerts = []
        endedWithoutSystemSound = false
        recoveryFollowsFailedStop = false

        refreshDevices()
        let deviceID =
            sources.microphone
            ? InputDeviceChoice.resolve(selectedUID: selectedDeviceUID, among: availableDevices)
                .deviceID
            : nil

        // Horodatage à la seconde et suffixe en cas de collision : deux captures lancées dans
        // la même minute recevaient le même nom, et la seconde effaçait la première.
        let destination = RecordingFileNaming.newRecordingURL(
            in: workspace.recordingsDirectory, title: { String(localized: "Recording \($0)") })

        let session = RecordingSession(
            destination: destination, sources: sources, deviceID: deviceID)
        self.session = session

        do {
            if liveTranscriptionEnabled, let engine {
                await startLiveTranscription(session: session, engine: engine, language: language)
            }
            try await session.start()
            state = .recording(since: Date())
            observeLevels(session)
            startTimer()
            watch(session, sources: sources)
        } catch {
            stopLiveTranscription()
            state = .failed(error.localizedDescription)
            self.session = nil
            refreshPermissions()
        }
    }

    /// Arrête l'enregistrement et renvoie le fichier produit, nil si l'arrêt a échoué.
    func stop() async -> RecordingResult? {
        if let stopTask {
            // Le premier appelant reçoit le résultat ; celui-ci attend seulement la fin de
            // l'écriture et de l'import.
            _ = await stopTask.value
            return nil
        }
        guard let session, isRecording else { return nil }
        levelTask?.cancel()
        timerTask?.cancel()
        watchTask?.cancel()
        stopLiveTranscription()
        endedWithoutSystemSound = alerts.contains(.systemSilentSinceStart)
        alerts = []
        self.session = nil
        levels = CaptureLevels()
        elapsed = 0
        let task = Task { @MainActor [weak self] () -> RecordingResult? in
            do {
                let result = try await session.stop()
                self?.state = .idle
                self?.onFinished?(result)
                return result
            } catch {
                // `stop` lève quand une écriture a échoué en cours de route (disque plein,
                // volume débranché). Avaler l'erreur laissait croire à un enregistrement réussi
                // alors que le fichier est tronqué.
                self?.state = .failed(error.localizedDescription)
                return nil
            }
        }
        stopTask = task
        let result = await task.value
        stopTask = nil
        return result
    }

    private func observeLevels(_ session: RecordingSession) {
        levelTask?.cancel()
        levelTask = Task { [weak self] in
            for await value in await session.levelStream() {
                guard let self else { return }
                self.levels = value
            }
        }
    }

    /// REC-01, REC-02 · Guet de la capture, partagé avec la barre des menus par le cœur.
    ///
    /// Un accès refusé ne lève aucune erreur : le micro livre des zéros, un flux système tari
    /// ne livre plus rien, un disque plein n'écrit plus. On regarde donc ce qui arrive vraiment,
    /// en continu, plutôt que de découvrir un fichier muet ou tronqué après coup.
    private func watch(_ session: RecordingSession, sources: CaptureSources) {
        watchTask?.cancel()
        watchTask = Task { [weak self] in
            var watch = CaptureWatch(sources: sources)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { return }
                let report = await session.captureDiagnostics
                guard let self, self.isRecording else { return }
                self.alerts = watch.review(report)
            }
        }
    }

    private func startTimer() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, case .recording(let since) = self.state else { return }
                self.elapsed = Date().timeIntervalSince(since)
            }
        }
    }

    // MARK: - REC-07 · Transcription en direct

    /// Tranches de quatre secondes qui se recouvrent, recousues par le cœur.
    ///
    /// Les blocs passent par un flux à consommateur unique : une tâche par bloc ne garantit
    /// aucun ordre d'arrivée, et le texte en direct sortirait d'un audio remonté dans le
    /// désordre. La langue est celle des réglages de transcription : sans elle, une tranche de
    /// quatre secondes partait volontiers dans une autre langue.
    private func startLiveTranscription(
        session: RecordingSession, engine: any TranscriptionEngine, language: String?
    ) async {
        isLiveTranscribing = true
        let buffer = LiveAudioBuffer()
        let (stream, feed) = AsyncStream<[Float]>.makeStream()
        liveFeed = feed
        await session.onLiveSamples { samples in feed.yield(samples) }
        liveFeedTask = Task.detached {
            for await samples in stream { await buffer.append(samples) }
        }
        liveTask = Task { [weak self] in
            var transcript = LiveTranscript()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled else { return }
                guard let chunk = await buffer.takeChunk(minimumSeconds: 4) else { continue }
                do {
                    let output = try await engine.transcribeExcerpt(
                        samples: chunk.samples, language: language)
                    guard !Task.isCancelled else { return }
                    transcript.append(output, for: chunk)
                    guard let self else { return }
                    let window = LiveTextWindow.tail(of: transcript.text)
                    self.liveText = window.text
                    self.liveTextIsTruncated = window.isTruncated
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    // Un moteur qui échoue une fois échouera encore (modèle absent,
                    // téléchargements interdits) : on le dit et on s'arrête, l'enregistrement,
                    // lui, continue.
                    self.liveError = error.localizedDescription
                    self.stopLiveTranscription()
                    return
                }
            }
        }
    }

    private func stopLiveTranscription() {
        liveTask?.cancel()
        liveTask = nil
        liveFeed?.finish()
        liveFeed = nil
        liveFeedTask?.cancel()
        liveFeedTask = nil
        guard isLiveTranscribing else { return }
        isLiveTranscribing = false
        onLiveTranscriptionEnded?()
    }
}
