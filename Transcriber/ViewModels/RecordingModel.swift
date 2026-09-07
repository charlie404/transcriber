import AVFoundation
import AppKit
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
    /// Transcription au fil de l'eau pendant l'enregistrement (REC-07).
    private(set) var liveText: String = ""
    private(set) var isLiveTranscribing = false
    /// Anomalie constatée pendant l'enregistrement : capture muette, source qui ne délivre
    /// rien. L'enregistrement continue, mais l'utilisateur est averti sur-le-champ.
    private(set) var warning: String?

    var sources = CaptureSources.microphoneOnly
    var selectedDeviceID: AudioDeviceID?
    var availableDevices: [AudioInputDevice] = []
    var liveTranscriptionEnabled = false
    private(set) var microphonePermission: CapturePermissions.Status = .undetermined
    private(set) var screenPermission: CapturePermissions.Status = .denied

    private var session: RecordingSession?
    private var levelTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var liveTask: Task<Void, Never>?
    private var silenceTask: Task<Void, Never>?
    private let liveBuffer = LiveTranscriptionBuffer()

    var isRecording: Bool {
        if case .recording = state { return true }
        return false
    }

    func refreshDevices() {
        availableDevices = AudioDevices.inputs()
        if selectedDeviceID == nil { selectedDeviceID = availableDevices.first(where: \.isDefault)?.id }
    }

    /// Relève l'état des autorisations pour l'afficher avant même d'appuyer sur Enregistrer.
    func refreshPermissions() {
        microphonePermission = CapturePermissions.microphone
        screenPermission = CapturePermissions.screenRecording
    }

    /// Ouvre le volet de Réglages Système correspondant à l'autorisation manquante.
    func openPrivacySettings(_ pane: PrivacyPane) {
        guard let url = URL(string: pane.settingsURL) else { return }
        NSWorkspace.shared.open(url)
    }

    enum PrivacyPane {
        case microphone
        case screenRecording

        var settingsURL: String {
            switch self {
            case .microphone:
                return "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
            case .screenRecording:
                return
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
            }
        }
    }

    // MARK: - Cycle de vie

    func start(workspace: Workspace, engine: ParakeetEngine?) async {
        guard case .idle = state else { return }
        state = .preparing
        liveText = ""
        warning = nil

        // Le nom par défaut est construit à un seul endroit, partagé avec la barre des
        // menus : horodatage figé et nom de fichier assaini.
        let destination = workspace.recordingsDirectory
            .appendingPathComponent(RecordingNaming.defaultFileName() + ".wav")

        let session = RecordingSession(
            destination: destination, sources: sources, deviceID: selectedDeviceID)
        self.session = session

        do {
            if liveTranscriptionEnabled, let engine {
                await startLiveTranscription(session: session, engine: engine)
            }
            try await session.start()
            state = .recording(since: Date())
            observeLevels(session)
            startTimer()
            watchForSilentCapture(session)
        } catch {
            state = .failed(error.localizedDescription)
            self.session = nil
            refreshPermissions()
        }
    }

    /// Arrête l'enregistrement et renvoie le fichier produit.
    func stop() async -> RecordingResult? {
        guard let session, isRecording else { return nil }
        levelTask?.cancel()
        timerTask?.cancel()
        liveTask?.cancel()
        silenceTask?.cancel()
        isLiveTranscribing = false
        defer {
            self.session = nil
            state = .idle
            levels = CaptureLevels()
            elapsed = 0
        }
        do {
            return try await session.stop()
        } catch {
            // `stop` leve desormais quand une ecriture a echoue en cours de route (disque
            // plein, volume debranche). Avaler l'erreur laissait croire a un enregistrement
            // reussi alors que le fichier est tronque.
            state = .failed(error.localizedDescription)
            warning = error.localizedDescription
            return nil
        }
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

    /// REC-01, REC-02 · Un accès refusé par macOS ne lève aucune erreur : le micro livre
    /// des échantillons nuls et la capture système n'en livre aucun. On regarde donc ce qui
    /// arrive vraiment plutôt que de découvrir un fichier muet après coup.
    private func watchForSilentCapture(_ session: RecordingSession) {
        silenceTask?.cancel()
        let watched = sources
        silenceTask = Task { [weak self] in
            // Un controle unique a cinq secondes ne voyait rien de ce qui arrive apres :
            // casque debranche, flux systeme qui meurt, disque plein. On releve donc en
            // continu tant que l'enregistrement dure.
            var previousMicrophoneFrames = -1
            var previousSystemFrames = -1
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                let report = await session.captureDiagnostics
                guard let self, self.isRecording else { return }
                var problems: [String] = []

                if watched.microphone, report.microphoneRecoveryFailed {
                    problems.append(
                        String(
                            localized:
                                "The microphone was lost and could not be resumed. Recording continues without it."
                        ))
                } else if watched.microphone, report.microphoneInterruptedAt != nil,
                    report.microphoneFrames == previousMicrophoneFrames
                {
                    problems.append(
                        String(
                            localized:
                                "The microphone stopped delivering samples after the device changed."
                        ))
                } else if watched.microphone, !report.microphoneCarriesSignal {
                    problems.append(
                        report.microphoneFrames == 0
                            ? String(
                                localized:
                                    "The microphone is not delivering any samples. Check the selected device."
                            )
                            : String(
                                localized:
                                    "The microphone is delivering only silence. Check its permission in System Settings ▸ Privacy & Security ▸ Microphone, and the selected device."
                            )
                    )
                }

                if watched.systemAudio, let failure = report.systemFailure {
                    problems.append(
                        String(
                            format: String(localized: "System audio capture stopped: %@"), failure))
                } else if watched.systemAudio, report.systemFrames == 0 {
                    problems.append(
                        String(
                            localized:
                                "No system audio is coming through. Check the screen recording permission, then quit and reopen the app."
                        ))
                } else if watched.systemAudio, report.systemFrames == previousSystemFrames {
                    problems.append(
                        String(localized: "System audio has stopped coming through."))
                }

                previousMicrophoneFrames = report.microphoneFrames
                previousSystemFrames = report.systemFrames
                self.warning = problems.isEmpty ? nil : problems.joined(separator: " · ")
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

    private func startLiveTranscription(session: RecordingSession, engine: ParakeetEngine) async {
        isLiveTranscribing = true
        let buffer = liveBuffer
        await session.onLiveSamples { samples in
            Task { await buffer.append(samples) }
        }
        liveTask = Task { [weak self] in
            // On transcrit par tranches : le texte apparaît pendant que l'on parle, sans
            // attendre la fin de l'enregistrement.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard let chunk = await buffer.takeChunk(minimumSeconds: 4) else { continue }
                guard let text = try? await engine.transcribe(samples: chunk) else { continue }
                guard let self, !text.isEmpty else { continue }
                self.liveText += self.liveText.isEmpty ? text : " " + text
            }
        }
    }
}

// MARK: - Nommage des enregistrements

/// Nom par défaut d'un enregistrement lancé sans titre.
///
/// La fenêtre d'enregistrement et la barre des menus doivent produire exactement le même
/// nom : la règle vit donc ici, à un seul endroit, plutôt qu'en double.
enum RecordingNaming {

    /// Horodatage volontairement figé, indépendant de la langue de l'interface.
    ///
    /// La date garde la forme ISO et l'heure utilise un point comme séparateur : les noms
    /// se classent ainsi chronologiquement par simple tri de texte, et aucun caractère
    /// interdit dans un nom de fichier n'apparaît (un style horaire localisé produirait des
    /// « : » ou des « / »). La locale POSIX et le calendrier grégorien empêchent toute
    /// réinterprétation par les réglages de l'utilisateur, y compris un calendrier non
    /// grégorien.
    static func timestamp(at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        return formatter.string(from: date)
    }

    /// Nom de fichier, sans extension, d'un enregistrement démarré à `date`.
    ///
    /// Le libellé est traduit dans les neuf langues de l'application et devient tel quel un
    /// composant de chemin : une traduction contenant « / » ou « : » suffirait à faire
    /// échouer le démarrage de la capture, sans autre explication pour l'utilisateur qu'un
    /// état d'échec. La valeur est donc assainie, et l'on retombe sur le seul horodatage,
    /// neutre dans toutes les langues, si la traduction ne laisse rien d'exploitable.
    static func defaultFileName(at date: Date = Date()) -> String {
        let stamp = timestamp(at: date)
        let cleaned = fileNameSafe(String(localized: "Recording \(stamp)"))
        return cleaned.isEmpty ? stamp : cleaned
    }

    /// Remplace les caractères qui n'ont pas leur place dans un nom de fichier.
    static func fileNameSafe(_ name: String) -> String {
        var forbidden = CharacterSet(charactersIn: "/:\\")
        forbidden.formUnion(.controlCharacters)
        forbidden.formUnion(.illegalCharacters)
        let replaced = String(
            name.unicodeScalars.map { forbidden.contains($0) ? "-" : Character($0) })
        // Un nom qui commence par un point produirait un fichier caché.
        return replaced
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .drop(while: { $0 == "." })
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Accumule les échantillons capturés en attendant d'en avoir assez pour une passe.
actor LiveTranscriptionBuffer {
    private var samples: [Float] = []

    func append(_ values: [Float]) {
        samples.append(contentsOf: values)
    }

    /// Rend le tampon accumulé s'il dépasse la durée minimale, en gardant un léger
    /// recouvrement pour ne pas couper un mot entre deux passes.
    func takeChunk(minimumSeconds: Double) -> [Float]? {
        let minimum = Int(minimumSeconds * RecordingSession.sampleRate)
        guard samples.count >= minimum else { return nil }
        let chunk = samples
        let overlap = Int(0.4 * RecordingSession.sampleRate)
        samples = Array(chunk.suffix(overlap))
        return chunk
    }
}
