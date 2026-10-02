import AVFoundation
import CoreAudio
import Foundation
import ScreenCaptureKit

/// Sources capturées lors d'un enregistrement (REC-01, REC-02, REC-03).
public struct CaptureSources: Sendable, Hashable, Codable {
    public var microphone: Bool
    public var systemAudio: Bool

    public static let microphoneOnly = CaptureSources(microphone: true, systemAudio: false)
    public static let systemOnly = CaptureSources(microphone: false, systemAudio: true)
    public static let both = CaptureSources(microphone: true, systemAudio: true)

    public init(microphone: Bool, systemAudio: Bool) {
        self.microphone = microphone
        self.systemAudio = systemAudio
    }

    /// Deux sources distinctes justifient un fichier stéréo : micro à gauche, système à droite.
    public var isStereoSplit: Bool { microphone && systemAudio }
}

/// Étiquettes des voies d'un enregistrement à sources séparées.
public enum ChannelNaming {
    public static func label(forChannel channel: Int, of total: Int) -> String {
        guard total == 2 else {
            return String(
                format: NSLocalizedString(
                    "channel.generic", bundle: .module, value: "Channel %d", comment: ""),
                channel + 1)
        }
        return channel == 0
            ? NSLocalizedString(
                "channel.microphone", bundle: .module, value: "Microphone", comment: "")
            : NSLocalizedString("channel.system", bundle: .module, value: "System", comment: "")
    }
}

/// Niveaux instantanés pour les vumètres (REC-04).
public struct CaptureLevels: Sendable, Hashable {
    public var microphone: Float = 0
    public var system: Float = 0
    public init(microphone: Float = 0, system: Float = 0) {
        self.microphone = microphone
        self.system = system
    }
}

/// Ce que la capture a réellement reçu. macOS refuse un accès en livrant du silence plutôt
/// qu'une erreur : ces compteurs permettent de le dire à l'utilisateur au lieu de produire
/// un fichier muet sans rien signaler.
public struct CaptureDiagnostics: Sendable, Hashable {
    public var microphoneFrames: Int = 0
    public var microphoneCarriesSignal: Bool = false
    /// Trames nulles reçues du micro depuis son dernier échantillon non nul.
    public var microphoneSilentFrames: Int = 0
    public var systemFrames: Int = 0
    public var systemCarriesSignal: Bool = false
    /// Trames exactement nulles reçues du son du système depuis son dernier échantillon non
    /// nul. ScreenCaptureKit livre des zéros exacts, et non rien, dès que plus rien ne joue :
    /// compter les trames ne distingue donc pas un flux muet d'un flux qui porte du son.
    public var systemSilentFrames: Int = 0
    /// Instant du dernier changement de périphérique ayant coupé le micro (casque débranché,
    /// bascule Bluetooth).
    public var microphoneInterruptedAt: Date?
    /// Vrai quand la reprise du micro a définitivement échoué : la session continue mais
    /// n'enregistre plus rien de ce côté.
    public var microphoneRecoveryFailed: Bool = false
    /// Instant du dernier arrêt du flux système de lui-même, qu'il ait été relancé ou non.
    public var systemInterruptedAt: Date?
    /// Message rendu par ScreenCaptureKit quand le flux système s'est arrêté pour de bon :
    /// arrêté par l'utilisateur, ou relance impossible.
    public var systemFailure: String?
    /// Échec d'écriture sur le disque (disque plein, volume éjecté). À partir de là, plus rien
    /// n'est enregistré, même si les vumètres et le chronomètre continuent.
    public var writeFailure: String?
    /// Vrai quand l'échec d'écriture vient du manque de place. Le message de `writeFailure`
    /// ne le dit pas : sur un volume plein, `AVAudioFile` rend un code de position de fichier.
    public var diskFull: Bool = false
    /// Durée d'enregistrement que le volume peut encore recevoir, en secondes, au dernier
    /// relevé. Nil quand le volume ne publie pas sa place libre.
    public var remainingDiskSeconds: Double?
    public init() {}

    /// Durée du silence numérique en cours côté micro.
    public var microphoneSilence: TimeInterval {
        Double(microphoneSilentFrames) / RecordingSession.sampleRate
    }

    /// Durée du silence numérique en cours côté système.
    public var systemSilence: TimeInterval {
        Double(systemSilentFrames) / RecordingSession.sampleRate
    }
}

public struct RecordingResult: Sendable, Hashable {
    public let url: URL
    public let duration: Double
    /// Instant où la capture a commencé, pour dater l'enregistrement au moment où il a eu
    /// lieu et non à celui où il entre en bibliothèque.
    public let startedAt: Date?
    public let sources: CaptureSources
    /// Vrai quand micro et système occupent chacun leur canal : la diarisation peut alors
    /// traiter les deux voies séparément, sans que l'écho ne fusionne les locuteurs.
    public let isChannelSeparated: Bool
}

/// Ce que la session demande au système : autorisations, micro, son du système, disque.
///
/// Les tests remplacent chaque accès par un double : aucun d'eux ne doit ouvrir le micro,
/// capter le son du système ni présenter une demande d'autorisation.
struct CaptureEnvironment: Sendable {
    var requestMicrophone: @Sendable () async -> CapturePermissions.Status
    var requestScreenRecording: @Sendable () -> CapturePermissions.Status
    /// Faux dans les tests : le moteur d'entrée reste fermé et les blocs du micro viennent du
    /// test lui-même.
    var opensMicrophone: Bool
    var makeSystemSource: @Sendable () -> any SystemAudioSource
    /// Place utilisable, purgeable comprise : c'est elle qui dit si une capture tiendra.
    var availableCapacity: @Sendable (URL) -> Int64?
    /// Place réellement libre, relue quand une écriture échoue pour dire si le disque est
    /// plein : la place purgeable peut rester confortable à cet instant.
    var freeCapacity: @Sendable (URL) -> Int64?
    var writeProbe: (@Sendable (Int) throws -> Void)?
    /// Attente avant chaque relance du flux système, multipliée par le rang de la tentative.
    var systemRecoveryDelay: Duration
    /// Intervalle entre deux relevés de la place restante pendant la capture.
    var diskCheckInterval: TimeInterval

    static let live = CaptureEnvironment(
        requestMicrophone: { await CapturePermissions.requestMicrophone() },
        requestScreenRecording: { CapturePermissions.requestScreenRecording() },
        opensMicrophone: true,
        makeSystemSource: { SystemAudioCapture(sampleRate: RecordingSession.sampleRate) },
        availableCapacity: { RecordingSession.availableCapacity(near: $0) },
        freeCapacity: { RecordingSession.freeCapacity(near: $0) },
        writeProbe: nil,
        systemRecoveryDelay: .seconds(1),
        diskCheckInterval: 10)
}

/// Enregistrement micro et audio système, écrit directement au format exploitable par les
/// moteurs (16 kHz). Quand les deux sources sont actives, chacune occupe un canal.
public actor RecordingSession {

    public enum State: Sendable, Equatable {
        case idle
        case recording(startedAt: Date)
        case stopped
    }

    /// Un bloc capturé, tel qu'il quitte sa source.
    private enum CaptureBlock: Sendable {
        case microphone(samples: [Float], time: Double?)
        case system(samples: [Float], level: Float, time: Double?)
    }

    public static let sampleRate: Double = 16000

    /// Reprise après un changement de périphérique : CoreAudio met quelques centaines de
    /// millisecondes à promouvoir la nouvelle entrée par défaut, la première tentative
    /// échoue donc souvent.
    private static let recoveryAttempts = 3
    private static let recoveryDelay: Duration = .milliseconds(300)
    /// Délai laissé au tap d'entrée pour livrer un bloc après un changement de configuration.
    /// Le tap sert un bloc toutes les 85 ms environ à 48 kHz : une demi-seconde tranche sans
    /// ambiguïté entre un moteur qui tourne et un périphérique réellement perdu.
    private static let deliveryGrace: Duration = .milliseconds(500)
    /// En dessous de cette durée d'enregistrement possible, le disque serait plein avant la
    /// fin de la première minute : la capture ne démarre pas.
    static let minimumFreeSeconds: Double = 60

    private let destination: URL
    private let sources: CaptureSources
    private let deviceID: AudioDeviceID?
    private let environment: CaptureEnvironment

    private var engine: AVAudioEngine?
    private var systemCapture: (any SystemAudioSource)?
    /// Rang du flux système en cours : un flux remplacé par une relance peut encore signaler
    /// sa fin, qui ne concerne alors plus la session.
    private var systemGeneration = 0
    private var systemRestart: Task<Void, Never>?
    /// Posé dès l'entrée dans `stop()`. Une reprise du micro ou une relance du flux système
    /// en attente reprend la main pendant les suspensions de l'arrêt : sans ce drapeau, elle
    /// rouvrait une source que plus personne n'aurait refermée.
    private var isStopping = false
    /// Posé pendant `start()`, qui se suspend devant les demandes d'autorisation : un second
    /// appel arrivé entre-temps aurait ouvert une seconde capture sur le même fichier et
    /// remplacé le verrou de veille de la première.
    private var isStarting = false
    private var lastDiskCheck = Date.distantPast
    private var writer: StereoWriter?
    /// Verrou de veille tenu pendant toute la session.
    private var activity: ActivityGuard.Token?
    private var startDate: Date?
    private var state: State = .idle
    private var levels = CaptureLevels()
    private var diagnostics = CaptureDiagnostics()
    private var configurationObserver: NSObjectProtocol?
    private var hardwareListener: AudioObjectPropertyListenerBlock?
    private let hardwareQueue = DispatchQueue(label: "com.boldhouse.transcriber.recording.devices")
    private var levelContinuations: [UUID: AsyncStream<CaptureLevels>.Continuation] = [:]
    /// File des blocs capturés, dans leur ordre d'arrivée.
    ///
    /// Les blocs se rangent maintenant à la suite les uns des autres : leur ordre porte donc
    /// tout le montage. Le tap d'entrée et ScreenCaptureKit livrent depuis leurs propres files,
    /// et confier chaque bloc à une tâche indépendante ne garantissait rien de l'ordre dans
    /// lequel l'acteur les reprenait. Un consommateur unique, alimenté par cette file, rend
    /// cette garantie.
    private var captureFeed: AsyncStream<CaptureBlock>.Continuation?
    private var captureDrain: Task<Void, Never>?
    /// Rappel alimenté en continu pour la transcription en direct (REC-07).
    private var liveSampleHandler: (@Sendable ([Float]) -> Void)?

    public init(destination: URL, sources: CaptureSources, deviceID: AudioDeviceID? = nil) {
        self.init(destination: destination, sources: sources, deviceID: deviceID, environment: .live)
    }

    init(
        destination: URL, sources: CaptureSources, deviceID: AudioDeviceID? = nil,
        environment: CaptureEnvironment
    ) {
        self.destination = destination
        self.sources = sources
        self.deviceID = deviceID
        self.environment = environment
    }

    public var currentState: State { state }

    /// Vrai tant que la capture tourne et que son arrêt n'a pas commencé.
    private var isCapturing: Bool {
        guard case .recording = state else { return false }
        return !isStopping
    }

    /// Bilan de ce qui a été capté depuis le début de la session.
    public var captureDiagnostics: CaptureDiagnostics { diagnostics }

    /// Flux des niveaux, consommé par les vumètres.
    public func levelStream() -> AsyncStream<CaptureLevels> {
        AsyncStream { continuation in
            let id = UUID()
            levelContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeLevelContinuation(id) }
            }
        }
    }

    private func removeLevelContinuation(_ id: UUID) { levelContinuations[id] = nil }

    public func onLiveSamples(_ handler: @escaping @Sendable ([Float]) -> Void) {
        liveSampleHandler = handler
        writer?.collectsMix = true
    }

    // MARK: - Démarrage

    public func start() async throws {
        guard case .idle = state, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }

        // Une capture système seule ne fait pas tourner l'entrée audio : rien n'empêche alors
        // le Mac de s'endormir au milieu d'une réunion. Le verrou est posé avant les
        // autorisations pour couvrir aussi l'attente de l'utilisateur devant la fenêtre TCC,
        // et relâché par `stop()` comme par `abandonStart()`.
        let activity = ActivityGuard.hold(.recording)
        self.activity = activity
        // Une autorisation refusée ou un fichier impossible à créer sort d'ici par une
        // levée, avant le `do` qui appelle `abandonStart()` : sans ce relâchement, un
        // démarrage manqué laisserait le Mac incapable de dormir jusqu'à la fermeture.
        var started = false
        defer {
            if !started {
                activity.release()
                self.activity = nil
            }
        }

        // Un fichier déjà présent ou un disque plein ne se règlent pas dans une fenêtre
        // d'autorisation : ces deux refus passent avant toute demande à l'utilisateur.
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw TranscriberError.invalidOperation(Self.fileExistsMessage(for: destination))
        }
        let available = environment.availableCapacity(destination)
        if let available,
            Double(available) < Self.minimumFreeSeconds * Self.bytesPerSecond(for: sources)
        {
            throw TranscriberError.invalidOperation(Self.diskFullMessage(available: available))
        }

        // Les autorisations avant tout le reste : refusées, elles ne provoquent aucune erreur
        // au démarrage de la capture, seulement un fichier silencieux qu'il faudrait ensuite
        // effacer à la main.
        if sources.microphone {
            let status = await environment.requestMicrophone()
            guard status == .granted else {
                throw TranscriberError.invalidOperation(
                    CapturePermissions.microphoneRefusalMessage())
            }
        }
        if sources.systemAudio {
            guard environment.requestScreenRecording() == .granted else {
                throw TranscriberError.invalidOperation(CapturePermissions.screenRefusalMessage())
            }
        }

        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        let writer = try StereoWriter(
            url: destination, sampleRate: Self.sampleRate, stereo: sources.isStereoSplit,
            writeProbe: environment.writeProbe)
        writer.collectsMix = liveSampleHandler != nil
        self.writer = writer
        diagnostics = CaptureDiagnostics()
        diagnostics.remainingDiskSeconds = available.map {
            Double($0) / Self.bytesPerSecond(for: sources)
        }
        lastDiskCheck = Date()

        startCaptureDrain()

        do {
            if sources.microphone, environment.opensMicrophone {
                try startMicrophone(writer: writer, deviceID: deviceID)
                startHardwareWatch()
            }
            if sources.systemAudio {
                systemCapture = try await startSystemAudio()
            }
        } catch {
            await abandonStart()
            throw error
        }

        startDate = Date()
        state = .recording(startedAt: Date())
        started = true
        // Marqueur de reprise : un plantage ou un ⌘Q laisse le fichier ouvert, sans ligne en
        // base et donc invisible. Le marqueur est ce qui permet de le retrouver au lancement
        // suivant ; il porte le PID pour ne pas réparer un fichier qu'un autre processus
        // écrit encore.
        RecordingRecovery.beginSession(
            RecordingRecovery.Marker(
                audioPath: destination.path, startedAt: Date(),
                processIdentifier: ProcessInfo.processInfo.processIdentifier,
                isChannelSeparated: sources.isStereoSplit, hasMicrophone: sources.microphone,
                hasSystemAudio: sources.systemAudio))
    }

    /// Démarre une source du son du système et la branche sur la file des blocs.
    private func startSystemAudio() async throws -> any SystemAudioSource {
        systemGeneration += 1
        let generation = systemGeneration
        let feed = captureFeed
        let source = environment.makeSystemSource()
        try await source.start { samples, level, time in
            feed?.yield(.system(samples: samples, level: level, time: time))
        } onFailure: { [weak self] error in
            Task { await self?.handleSystemStop(error, generation: generation) }
        }
        return source
    }

    /// Ouvre la file des blocs et son unique consommateur. Un seul lecteur suffit à garantir
    /// que les blocs sont écrits dans l'ordre où les sources les ont livrés.
    private func startCaptureDrain() {
        let (stream, feed) = AsyncStream<CaptureBlock>.makeStream(bufferingPolicy: .unbounded)
        captureFeed = feed
        captureDrain = Task { [weak self] in
            for await block in stream {
                guard let self else { return }
                switch block {
                case let .microphone(samples, time):
                    await self.handleMicrophone(samples: samples, at: time)
                case let .system(samples, level, time):
                    await self.handleSystem(samples: samples, level: level, at: time)
                }
            }
        }
    }

    /// Ferme la file et attend qu'elle soit vidée dans le fichier : la couper laisserait les
    /// derniers blocs dans la file, soit la fin de l'enregistrement.
    private func drainCaptureFeed() async {
        captureFeed?.finish()
        captureFeed = nil
        await captureDrain?.value
        captureDrain = nil
    }

    /// Défait un démarrage interrompu à mi-chemin : sans cela, une source refusée laisserait
    /// l'autre en marche et un fichier d'en-tête vide sur le disque.
    private func abandonStart() async {
        activity?.release()
        activity = nil
        RecordingRecovery.endSession(audio: destination)
        stopMicrophone()
        stopHardwareWatch()
        await systemCapture?.stop()
        systemCapture = nil
        await drainCaptureFeed()
        writer = nil
        try? FileManager.default.removeItem(at: destination)
    }

    private func startMicrophone(writer: StereoWriter, deviceID: AudioDeviceID?) throws {
        let engine = AVAudioEngine()
        if let deviceID {
            try AudioDevices.setInputDevice(deviceID, on: engine)
        }
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0 else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "recording.noAudioInput", bundle: .module, value: "No audio input available",
                    comment: ""))
        }
        guard
            let target = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: Self.sampleRate, channels: 1,
                interleaved: false),
            let converter = AVAudioConverter(from: inputFormat, to: target)
        else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "recording.microphoneConversionFailed", bundle: .module,
                    value: "Cannot convert the microphone input", comment: ""))
        }

        let feed = captureFeed
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) {
            buffer, when in
            guard let converted = Self.convert(buffer, using: converter, to: target) else { return }
            let samples = Self.floats(from: converted)
            guard !samples.isEmpty else { return }
            // L'horodatage du bloc voyage avec les échantillons : c'est la seule base de temps
            // commune avec la capture système, qui ne démarre pas au même instant.
            let time = Self.captureTime(of: when)
            feed?.yield(.microphone(samples: samples, time: time))
        }

        engine.prepare()
        try engine.start()
        self.engine = engine

        // REC-05 · Si l'utilisateur débranche un casque en cours d'enregistrement, le moteur
        // signale un changement de configuration : on le relance sans perdre la session.
        // Le jeton est conservé : un observateur ajouté par bloc ne se retire pas autrement.
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Task { await self?.handleConfigurationChange() }
        }
    }

    /// Arrête le moteur d'entrée et libère l'observateur qui lui est attaché.
    private func stopMicrophone() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
    }

    /// Surveille le matériel, et pas seulement le moteur : quand le redémarrage du moteur
    /// échoue, il n'existe plus rien à qui rattacher un observateur, et le rebranchement du
    /// casque passerait inaperçu jusqu'à la fin de la réunion.
    private func startHardwareWatch() {
        guard hardwareListener == nil else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { await self?.handleHardwareChange() }
        }
        hardwareListener = block
        for selector in Self.hardwareSelectors {
            var address = Self.hardwareAddress(selector)
            AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, hardwareQueue, block)
        }
    }

    private func stopHardwareWatch() {
        guard let hardwareListener else { return }
        for selector in Self.hardwareSelectors {
            var address = Self.hardwareAddress(selector)
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, hardwareQueue, hardwareListener)
        }
        self.hardwareListener = nil
    }

    private static let hardwareSelectors: [AudioObjectPropertySelector] = [
        kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
    ]

    private static func hardwareAddress(_ selector: AudioObjectPropertySelector)
        -> AudioObjectPropertyAddress
    {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
    }

    private func handleHardwareChange() async {
        // Un moteur en marche signale lui-même ses changements de configuration. Ici on ne
        // s'intéresse qu'au cas où il n'y a plus de moteur : sinon, brancher un casque
        // couperait le son au lieu de le rétablir.
        guard isCapturing, sources.microphone, environment.opensMicrophone, engine == nil
        else { return }
        await recoverFromDeviceChange()
    }

    /// Suite à donner à un changement de configuration du moteur d'entrée.
    enum ConfigurationChangeOutcome: Sendable, Equatable {
        /// Le tap livre toujours : le moteur ne faisait qu'annoncer son propre démarrage.
        case ignore
        /// Plus rien n'arrive : le périphérique a réellement changé.
        case recover
    }

    /// Un moteur qui démarre publie lui-même un changement de configuration, avant que le tap
    /// n'ait servi son premier bloc. Le prendre pour une coupure relançait le moteur, dont le
    /// démarrage publiait un nouveau changement : sept redémarrages par seconde, un tap
    /// démonté avant chaque premier bloc, et un enregistrement qui n'écrivait jamais rien
    /// pendant que le chronomètre tournait. On ne relance donc que si le tap s'est tu.
    static func configurationChangeOutcome(
        framesBefore: Int, framesAfter: Int, isRecording: Bool, sameEngine: Bool
    ) -> ConfigurationChangeOutcome {
        guard isRecording, sameEngine else { return .ignore }
        return framesAfter == framesBefore ? .recover : .ignore
    }

    private func handleConfigurationChange() async {
        guard isCapturing, sources.microphone else { return }
        let observed = engine
        let framesBefore = diagnostics.microphoneFrames
        try? await Task.sleep(for: Self.deliveryGrace)

        let outcome = Self.configurationChangeOutcome(
            framesBefore: framesBefore, framesAfter: diagnostics.microphoneFrames,
            isRecording: isCapturing, sameEngine: engine === observed)
        guard outcome == .recover else { return }
        await recoverFromDeviceChange()
    }

    private func recoverFromDeviceChange() async {
        guard isCapturing, let writer else { return }
        stopMicrophone()
        noteMicrophoneInterruption()

        for attempt in 0..<Self.recoveryAttempts {
            if attempt > 0 { try? await Task.sleep(for: Self.recoveryDelay) }
            guard isCapturing, self.writer === writer else { return }
            let target = Self.recoveryDeviceID(
                pinned: deviceID, available: AudioDevices.inputs().map(\.id),
                fallback: AudioDevices.defaultInputDeviceID())
            if (try? startMicrophone(writer: writer, deviceID: target)) != nil {
                diagnostics.microphoneRecoveryFailed = false
                return
            }
        }
        noteMicrophoneRecoveryFailure()
    }

    /// Périphérique à réessayer après un changement de configuration. Un débranchement est
    /// définitif : s'obstiner sur l'identifiant épinglé ferait échouer toutes les tentatives,
    /// CoreAudio refusant un périphérique qui a disparu.
    static func recoveryDeviceID(
        pinned: AudioDeviceID?, available: [AudioDeviceID], fallback: AudioDeviceID
    ) -> AudioDeviceID? {
        guard let pinned else { return nil }
        if available.contains(pinned) { return pinned }
        return fallback != 0 ? fallback : nil
    }

    /// Le micro vient d'être coupé. Le vumètre doit retomber : publié uniquement à l'arrivée
    /// d'échantillons, il resterait figé sur sa dernière valeur et laisserait croire que la
    /// capture continue.
    func noteMicrophoneInterruption() {
        diagnostics.microphoneInterruptedAt = Date()
        levels.microphone = 0
        publishLevels()
    }

    /// Toutes les tentatives de reprise ont échoué. La session continue d'écrire ce qui lui
    /// parvient encore, à charge pour l'appelant de prévenir : sans cela, l'utilisateur
    /// découvrirait l'amputation à la relecture.
    func noteMicrophoneRecoveryFailure() {
        diagnostics.microphoneRecoveryFailed = true
        levels.microphone = 0
        publishLevels()
        // Plus rien n'arrivera de ce côté : sans cette fermeture, la voie micro retiendrait
        // l'écriture de la voie système jusqu'à l'arrêt.
        writer?.closeLeft()
    }

    /// Le flux système s'est arrêté de lui-même (écran débranché, veille, erreur de
    /// ScreenCaptureKit).
    ///
    /// Il n'était jamais relancé, alors que le micro a ses reprises : la voix des participants
    /// distants manquait jusqu'à la fin de la réunion. La session relance donc le flux, avec un
    /// contenu partageable relu à neuf et l'écran principal du moment. Un arrêt demandé par
    /// l'utilisateur, lui, n'est pas contredit.
    func handleSystemStop(_ error: any Error, generation: Int) async {
        // Un flux déjà remplacé peut encore signaler sa fin : elle ne concerne plus la session.
        guard generation == systemGeneration else { return }
        let message = error.localizedDescription
        guard isCapturing, sources.systemAudio else {
            noteSystemFailure(message)
            return
        }
        diagnostics.systemInterruptedAt = Date()
        levels.system = 0
        publishLevels()
        // Pendant la relance, la voie système ne doit pas retenir l'écriture du micro. Elle se
        // rouvre au premier bloc du nouveau flux, qui se recale par son horodatage.
        writer?.closeRight()
        guard SystemAudioCapture.canRestart(after: error) else {
            noteSystemFailure(message)
            return
        }
        guard systemRestart == nil else { return }
        systemRestart = Task { await self.restartSystemAudio(lastMessage: message) }
    }

    private func restartSystemAudio(lastMessage: String) async {
        defer { systemRestart = nil }
        var message = lastMessage
        let failed = systemCapture
        systemCapture = nil
        await failed?.stop()
        for attempt in 1...Self.recoveryAttempts {
            try? await Task.sleep(for: environment.systemRecoveryDelay * attempt)
            guard isCapturing else { return }
            do {
                let source = try await startSystemAudio()
                // La session a pu s'arrêter pendant le démarrage du flux : il ne doit pas
                // lui survivre.
                guard isCapturing else {
                    await source.stop()
                    return
                }
                systemCapture = source
                return
            } catch {
                message = error.localizedDescription
            }
        }
        noteSystemFailure(message)
    }

    /// Le flux système est perdu pour de bon. Personne ne lisait cette panne : l'enregistrement
    /// continuait sans son et l'arriéré du micro grossissait en mémoire.
    func noteSystemFailure(_ message: String) {
        guard diagnostics.systemFailure == nil else { return }
        diagnostics.systemFailure = message
        levels.system = 0
        publishLevels()
        writer?.closeRight()
    }

    // MARK: - Flux

    func handleMicrophone(samples: [Float], at time: Double? = nil) {
        let written = writer?.appendLeft(samples, at: time) ?? []
        diagnostics.microphoneFrames += samples.count
        if let trailing = Self.trailingSilence(of: samples) {
            diagnostics.microphoneCarriesSignal = true
            diagnostics.microphoneSilentFrames = trailing
        } else {
            diagnostics.microphoneSilentFrames += samples.count
        }
        levels.microphone = Self.level(of: samples)
        publishLevels()
        afterWrite(written)
    }

    func handleSystem(samples: [Float], level: Float, at time: Double? = nil) {
        let written = writer?.appendRight(samples, at: time) ?? []
        diagnostics.systemFrames += samples.count
        if let trailing = Self.trailingSilence(of: samples) {
            diagnostics.systemCarriesSignal = true
            diagnostics.systemSilentFrames = trailing
        } else {
            diagnostics.systemSilentFrames += samples.count
        }
        levels.system = level
        publishLevels()
        afterWrite(written)
    }

    /// Ce qui suit l'écriture de chaque bloc.
    private func afterWrite(_ written: [Float]) {
        // Le direct reçoit ce qui vient d'être écrit, voies mélangées. Il ne recevait que la
        // source unique d'une capture simple : micro et système enregistrés ensemble, la
        // configuration des réunions, il restait sur « En attente de parole » de bout en bout.
        if !written.isEmpty { liveSampleHandler?(written) }
        // L'échec d'écriture ne remontait qu'à l'arrêt : chronomètre et vumètres tournaient
        // pendant que plus rien n'arrivait sur le disque.
        if diagnostics.writeFailure == nil, let failure = writer?.failure {
            diagnostics.writeFailure = failure.localizedDescription
            diagnostics.diskFull = isDiskFull(after: failure)
        }
        refreshRemainingDiskSpace()
    }

    /// Vrai quand un échec d'écriture vient du manque de place.
    ///
    /// L'erreur ne suffit pas à le dire : sur une image APFS remplie à ras bord, `AVAudioFile`
    /// lève « com.apple.coreaudio.avfaudio error -40 », un code de position de fichier, et le
    /// message affiché n'apprenait pas à l'utilisateur que son disque était plein. La place
    /// est donc relue à l'instant de l'échec : le volume plein annonçait encore 1,15 Mo, soit
    /// moins d'une minute d'enregistrement, seuil déjà retenu pour refuser un démarrage.
    func isDiskFull(after error: any Error) -> Bool {
        if Self.indicatesNoSpace(error) { return true }
        let readings = [
            environment.availableCapacity(destination), environment.freeCapacity(destination),
        ]
        guard let left = readings.compactMap({ $0 }).min() else { return false }
        return Double(left) < Self.minimumFreeSeconds * Self.bytesPerSecond(for: sources)
    }

    /// Erreur qui dit elle-même le manque de place, à quelque niveau qu'elle l'enveloppe.
    static func indicatesNoSpace(_ error: any Error) -> Bool {
        var current: NSError? = error as NSError
        while let error = current {
            if error.domain == NSPOSIXErrorDomain,
                error.code == Int(ENOSPC) || error.code == Int(EDQUOT)
            {
                return true
            }
            if error.domain == NSCocoaErrorDomain, error.code == NSFileWriteOutOfSpaceError {
                return true
            }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    private func refreshRemainingDiskSpace() {
        let now = Date()
        guard now.timeIntervalSince(lastDiskCheck) >= environment.diskCheckInterval else { return }
        lastDiskCheck = now
        diagnostics.remainingDiskSeconds = environment.availableCapacity(destination).map {
            Double($0) / Self.bytesPerSecond(for: sources)
        }
    }

    /// Trames nulles en fin de bloc, ou nil quand le bloc entier est nul.
    static func trailingSilence(of samples: [Float]) -> Int? {
        guard let last = samples.lastIndex(where: { $0 != 0 }) else { return nil }
        return samples.count - 1 - last
    }

    private func publishLevels() {
        for continuation in levelContinuations.values { continuation.yield(levels) }
    }

    // MARK: - Arrêt

    @discardableResult
    public func stop() async throws -> RecordingResult {
        guard isCapturing else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "recording.notRecording", bundle: .module, value: "No recording in progress",
                    comment: ""))
        }
        isStopping = true
        activity?.release()
        activity = nil
        stopMicrophone()
        stopHardwareWatch()
        // Une relance du flux système en cours se termine d'abord : elle verra l'arrêt et
        // refermera ce qu'elle aurait ouvert entre-temps.
        systemRestart?.cancel()
        await systemRestart?.value
        await systemCapture?.stop()
        systemCapture = nil
        await drainCaptureFeed()

        // La session est refermée avant que `finish()` ne puisse lever : une écriture fautive
        // ne doit pas laisser l'état à `.recording` avec des vumètres qui ne finissent jamais.
        let writer = self.writer
        self.writer = nil
        state = .stopped
        levels = CaptureLevels()
        for continuation in levelContinuations.values { continuation.finish() }
        levelContinuations.removeAll()

        let duration: Double
        do {
            duration = try writer?.finish() ?? 0
        } catch {
            // Le début est sur le disque. Le marqueur est rendu à la reprise dès maintenant :
            // posé par ce processus, il n'était proposé qu'au lancement suivant.
            RecordingRecovery.releaseSession(audio: destination)
            // La fenêtre et la barre des menus affichent ce message tel quel : celui
            // d'`AVAudioFile` ne dit pas que le disque est plein, ni que le début est gardé.
            // Un échec relevé pendant la capture garde le classement fait à cet instant ; seul
            // un échec de la dernière écriture se classe ici.
            let diskFull =
                diagnostics.writeFailure != nil ? diagnostics.diskFull : isDiskFull(after: error)
            if diskFull { throw TranscriberError.invalidOperation(Self.diskFilledUpMessage()) }
            throw error
        }
        // Le fichier est refermé et son en-tête juste : plus rien à reprendre au lancement.
        RecordingRecovery.endSession(audio: destination)
        return RecordingResult(
            url: destination, duration: duration, startedAt: startDate, sources: sources,
            isChannelSeparated: sources.isStereoSplit)
    }

    // MARK: - Utilitaires

    /// Octets écrits par seconde de capture : 16 kHz sur 16 bits, une voie par source.
    public static func bytesPerSecond(for sources: CaptureSources) -> Double {
        sampleRate * 2 * (sources.isStereoSplit ? 2 : 1)
    }

    /// Place disponible, en octets, sur le volume qui recevra `url`.
    ///
    /// La place « pour un usage important » compte ce que macOS sait libérer de lui-même
    /// (caches purgeables) : c'est elle qui dit si un enregistrement tiendra. Un volume qui ne
    /// la publie pas (disque réseau, certains disques externes) retombe sur la place libre
    /// brute.
    static func availableCapacity(near url: URL) -> Int64? {
        guard
            let values = try? existingAncestor(of: url)?.resourceValues(forKeys: [
                .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
            ])
        else { return nil }
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        return values.volumeAvailableCapacity.map(Int64.init)
    }

    /// Place réellement libre, en octets, sur le volume qui reçoit `url`, sans ce que macOS
    /// saurait purger : c'est elle qui manque quand une écriture échoue.
    static func freeCapacity(near url: URL) -> Int64? {
        guard
            let values = try? existingAncestor(of: url)?.resourceValues(forKeys: [
                .volumeAvailableCapacityKey
            ])
        else { return nil }
        return values.volumeAvailableCapacity.map(Int64.init)
    }

    /// Le fichier n'existe pas encore au démarrage : la place se lit sur le premier dossier
    /// existant.
    private static func existingAncestor(of url: URL) -> URL? {
        var candidate = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: candidate.path) {
            let parent = candidate.deletingLastPathComponent()
            guard parent.path != candidate.path else { return nil }
            candidate = parent
        }
        return candidate
    }

    static func fileExistsMessage(for url: URL) -> String {
        String(
            format: NSLocalizedString(
                "recording.fileExists", bundle: .module,
                value:
                    "A file named “%@” already exists. Transcriber does not overwrite it, so the recording was not started.",
                comment: ""), url.lastPathComponent)
    }

    static func diskFullMessage(available: Int64) -> String {
        String(
            format: NSLocalizedString(
                "recording.diskFull", bundle: .module,
                value:
                    "There is not enough free space on the disk to record (%@ left). Free up some space, then try again.",
                comment: ""),
            ByteCountFormatter.string(fromByteCount: available, countStyle: .file))
    }

    /// Erreur d'un arrêt après que le disque s'est rempli pendant la capture. Le début reste
    /// sur le disque avec son marqueur : la reprise le propose, avec le bouton « Add to
    /// Library » de sa feuille.
    static func diskFilledUpMessage() -> String {
        NSLocalizedString(
            "recording.diskFilledUp", bundle: .module,
            value:
                "The disk became full during the recording, so its end could not be saved. What was recorded until then is kept, and Transcriber will offer to add it to the library. Free up some space before recording again.",
            comment: "")
    }

    /// Instant de capture d'un bloc, ramené à l'horloge hôte, la seule que partagent le tap
    /// d'entrée et ScreenCaptureKit.
    static func captureTime(of time: AVAudioTime?) -> Double? {
        guard let time, time.isHostTimeValid else { return nil }
        return AVAudioTime.seconds(forHostTime: time.hostTime)
    }

    static func convert(
        _ buffer: AVAudioPCMBuffer, using converter: AVAudioConverter, to format: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 1024)
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            return nil
        }
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? output : nil
    }

    static func floats(from buffer: AVAudioPCMBuffer) -> [Float] {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    static func level(of samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for value in samples { sum += value * value }
        let rms = (sum / Float(samples.count)).squareRoot()
        // Échelle perceptive : -60 dB devient 0, 0 dB devient 1.
        let db = 20 * log10(max(rms, 0.000_001))
        return min(1, max(0, (db + 60) / 60))
    }
}

/// Écrit deux flux asynchrones dans un fichier, chacun sur son canal quand la capture est
/// double. Chaque bloc est placé à la trame que son horodatage désigne, et non dans l'ordre
/// d'arrivée : les deux sources ne démarrent pas au même instant, et un appariement par
/// comptage décalerait une voie par rapport à l'autre pour toute la durée de l'enregistrement.
/// Les manques sont comblés par du silence, en tête comme en queue.
final class StereoWriter: @unchecked Sendable {

    /// Une voie du fichier.
    private struct Channel {
        /// Échantillons pas encore écrits. Le premier correspond toujours à la trame
        /// `writtenFrames` : c'est ce qui permet de placer un bloc à sa trame absolue.
        var pending: [Float] = []
        /// Source arrêtée : la voie est comblée par du silence au lieu de retenir l'autre.
        var closed = false
        var lastArrival = Date()
        /// Vrai dès le premier bloc reçu : c'est celui-là que l'horodatage place, les
        /// suivants se contentent de le suivre.
        var started = false
    }

    /// Les tranches bornent l'écriture : vider un arriéré d'une heure en un seul tampon
    /// demanderait plusieurs centaines de mégaoctets d'un coup, au moment précis de l'arrêt.
    private static let chunk = 1 << 18

    /// Écart au-delà duquel l'horodatage reprend la main sur le fil des échantillons.
    ///
    /// L'horodatage d'un bloc du tap d'entrée n'est pas exact à l'échantillon : mesuré sur un
    /// enregistrement, il avance de 100 ms pour des blocs qui portent 85 ms d'audio, puis
    /// rattrape d'un coup ; l'écart avec le fil des échantillons oscille ainsi de ±64 ms sans
    /// qu'aucune trame ne manque. La tolérance doit donc rester bien au-dessus de cette gigue
    /// et bien en dessous d'une vraie coupure, qui coûte au moins le délai de reprise.
    private static let resyncTolerance: TimeInterval = 0.25

    private var file: AVAudioFile?
    private let format: AVAudioFormat
    private let stereo: Bool
    /// Délai au-delà duquel une voie silencieuse cesse de retenir l'autre.
    private let silenceTolerance: TimeInterval
    /// Point d'injection réservé aux tests : un échec d'écriture (disque plein, volume
    /// débranché) ne se provoque pas autrement, et c'est le seul chemin qui perd des
    /// échantillons.
    private let writeProbe: (@Sendable (Int) throws -> Void)?
    private let lock = NSLock()
    private var left = Channel()
    private var right = Channel()
    /// Instant de capture du tout premier bloc, origine commune aux deux voies. La voie
    /// arrivée en retard est comblée par du silence en tête, ce qui ne perd rien : prendre
    /// le plus tardif des deux démarrages jetterait le début de l'autre.
    private var origin: Double?
    private var writtenFrames: Int = 0
    private var writeFailure: Error?
    private var mixEnabled = false

    init(
        url: URL, sampleRate: Double, stereo: Bool, silenceTolerance: TimeInterval = 3,
        writeProbe: (@Sendable (Int) throws -> Void)? = nil
    ) throws {
        let channels: AVAudioChannelCount = stereo ? 2 : 1
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: Int(channels),
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        guard
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: channels,
                interleaved: false)
        else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "recording.invalidRecordingFormat", bundle: .module,
                    value: "Invalid recording format", comment: ""))
        }
        self.format = format
        self.stereo = stereo
        self.silenceTolerance = silenceTolerance
        self.writeProbe = writeProbe

        // L'écrivain supprimait tout fichier présent avant d'écrire : deux captures visant le
        // même nom effaçaient la première sans un mot. Le nom est donc réservé par `O_EXCL`,
        // qui échoue si le fichier existe sans laisser d'intervalle entre le test et la
        // création ; `AVAudioFile` remplace ensuite ce fichier vide, qui est le nôtre.
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        if descriptor < 0, errno == EEXIST {
            throw TranscriberError.invalidOperation(RecordingSession.fileExistsMessage(for: url))
        }
        if descriptor >= 0 { close(descriptor) }
        do {
            self.file = try AVAudioFile(
                forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
                interleaved: false)
        } catch {
            // Le fichier réservé est vide : le laisser bloquerait ce nom sans rien contenir.
            if descriptor >= 0 { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    /// Vrai quand le texte en direct attend ce qui s'écrit : chaque ajout rend alors le
    /// mélange mono des trames qu'il vient de poser sur le disque.
    var collectsMix: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return mixEnabled
        }
        set {
            lock.lock()
            mixEnabled = newValue
            lock.unlock()
        }
    }

    /// Échec d'écriture, dès qu'il s'est produit.
    var failure: (any Error)? {
        lock.lock()
        defer { lock.unlock() }
        return writeFailure
    }

    /// Ajoute un bloc micro. `time` est l'instant de capture sur l'horloge hôte ; sans lui,
    /// le bloc se range à la suite de la voie. Rend le mélange des trames écrites quand
    /// `collectsMix` est vrai.
    @discardableResult
    func appendLeft(_ samples: [Float], at time: Double? = nil) -> [Float] {
        lock.lock()
        append(samples, to: &left, at: time)
        lock.unlock()
        return drain()
    }

    /// Ajoute un bloc système, avec la même base de temps que la voie micro.
    @discardableResult
    func appendRight(_ samples: [Float], at time: Double? = nil) -> [Float] {
        lock.lock()
        append(samples, to: &right, at: time)
        lock.unlock()
        return drain()
    }

    /// Déclare la voie micro terminée : sa source ne livrera plus rien.
    func closeLeft() {
        lock.lock()
        left.closed = true
        lock.unlock()
        drain()
    }

    /// Déclare la voie système terminée. Sans cela, le canal droit muet retiendrait
    /// l'écriture du micro et son arriéré grossirait de 64 ko par seconde jusqu'à l'arrêt.
    func closeRight() {
        lock.lock()
        right.closed = true
        lock.unlock()
        drain()
    }

    /// Arriéré pas encore écrit, toutes voies confondues.
    var bufferedFrames: Int {
        lock.lock()
        defer { lock.unlock() }
        return max(left.pending.count, right.pending.count)
    }

    private func append(_ samples: [Float], to channel: inout Channel, at time: Double?) {
        guard writeFailure == nil, !samples.isEmpty else { return }
        channel.lastArrival = Date()
        // Une voie qui se remet à livrer n'est plus muette.
        channel.closed = false

        // Trame où le bloc se rangerait s'il suivait simplement le précédent.
        let contiguous = writtenFrames + channel.pending.count
        let startFrame: Int
        if let time {
            if origin == nil { origin = time }
            let placed = Int(((time - (origin ?? time)) * format.sampleRate).rounded())
            // Le rééchantillonnage ne rend jamais exactement le nombre de trames que
            // l'horodatage désigne : replacer chaque bloc à la trame calculée décalait la voie
            // d'un échantillon à chaque bloc, comblé par un zéro ou rogné d'autant, soit une
            // rupture toutes les 85 ms et un grésillement continu à la relecture.
            // L'horodatage pose donc le début de la voie et rattrape une vraie coupure ; entre
            // les deux, les échantillons se suivent.
            let tolerance = Int(Self.resyncTolerance * format.sampleRate)
            startFrame =
                (!channel.started || abs(placed - contiguous) > tolerance) ? placed : contiguous
        } else {
            startFrame = contiguous
        }
        channel.started = true

        var index = startFrame - writtenFrames
        var source = samples[...]
        if index < 0 {
            // Bloc en retard sur ce qui est déjà écrit : seule sa fin est encore plaçable.
            guard -index < samples.count else { return }
            source = samples[(-index)...]
            index = 0
        }
        if index > channel.pending.count {
            channel.pending.append(
                contentsOf: repeatElement(0, count: index - channel.pending.count))
        }
        let overlap = min(channel.pending.count - index, source.count)
        if overlap > 0 {
            channel.pending.replaceSubrange(
                index..<(index + overlap), with: source.prefix(overlap))
        }
        if source.count > overlap {
            channel.pending.append(contentsOf: source.dropFirst(overlap))
        }
    }

    /// Écrit, par tranches, tout ce qui est alignable sur les deux voies.
    ///
    /// Le verrou couvre l'écriture : les deux voies sont alimentées depuis le même acteur,
    /// la section critique n'est donc jamais disputée, et `writtenFrames` doit rester
    /// solidaire des tampons pour que la trame absolue d'un bloc garde son sens.
    @discardableResult
    private func drain(flushing: Bool = false) -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        var mixed: [Float] = []
        while writeFailure == nil {
            let available = writableCount(flushing: flushing, now: Date())
            guard available > 0 else { return mixed }
            let count = min(available, Self.chunk)
            // Le tampon est alloué avant que les échantillons ne soient consommés : un échec
            // d'allocation emportait tout l'arriéré.
            guard
                let buffer = AVAudioPCMBuffer(
                    pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
            else {
                writeFailure = TranscriberError.invalidOperation(
                    NSLocalizedString(
                        "recording.invalidRecordingFormat", bundle: .module,
                        value: "Invalid recording format", comment: ""))
                return mixed
            }
            buffer.frameLength = AVAudioFrameCount(count)
            fill(buffer, count: count)
            do {
                try writeProbe?(count)
                try file?.write(from: buffer)
            } catch {
                // Compter des trames qui ne sont pas sur le disque donnerait une durée
                // mensongère : on s'arrête là, l'erreur est lisible par `failureDescription`
                // pendant la capture et remonte par `finish()` à l'arrêt.
                writeFailure = error
                file = nil
                return mixed
            }
            writtenFrames += count
            if mixEnabled { appendMix(of: buffer, count: count, to: &mixed) }
        }
        return mixed
    }

    /// Mélange mono des trames d'un tampon. Les deux voies sont moyennées, comme à la lecture
    /// d'un fichier à deux voies, ce qui garde le mélange dans l'intervalle permis.
    private func appendMix(of buffer: AVAudioPCMBuffer, count: Int, to mixed: inout [Float]) {
        guard let channels = buffer.floatChannelData else { return }
        if stereo {
            let left = channels[0]
            let right = channels[1]
            mixed.reserveCapacity(mixed.count + count)
            for index in 0..<count { mixed.append((left[index] + right[index]) * 0.5) }
        } else {
            mixed.append(contentsOf: UnsafeBufferPointer(start: channels[0], count: count))
        }
    }

    private func writableCount(flushing: Bool, now: Date) -> Int {
        guard stereo, !flushing else { return max(left.pending.count, right.pending.count) }
        let leftIdle = isIdle(left, now: now)
        let rightIdle = isIdle(right, now: now)
        guard leftIdle != rightIdle else {
            return leftIdle
                ? max(left.pending.count, right.pending.count)
                : min(left.pending.count, right.pending.count)
        }
        // Une voie muette est comblée par du silence : la retenir bloquerait l'écriture de
        // l'autre, dont l'arriéré grossirait alors sans borne.
        return leftIdle ? right.pending.count : left.pending.count
    }

    private func isIdle(_ channel: Channel, now: Date) -> Bool {
        channel.closed || now.timeIntervalSince(channel.lastArrival) > silenceTolerance
    }

    private func fill(_ buffer: AVAudioPCMBuffer, count: Int) {
        if stereo {
            copy(&left, into: buffer.floatChannelData?[0], count: count)
            copy(&right, into: buffer.floatChannelData?[1], count: count)
        } else if left.pending.isEmpty {
            copy(&right, into: buffer.floatChannelData?[0], count: count)
        } else {
            copy(&left, into: buffer.floatChannelData?[0], count: count)
        }
    }

    private func copy(
        _ channel: inout Channel, into destination: UnsafeMutablePointer<Float>?, count: Int
    ) {
        guard let destination else { return }
        destination.update(repeating: 0, count: count)
        let take = min(count, channel.pending.count)
        guard take > 0 else { return }
        channel.pending.withUnsafeBufferPointer {
            destination.update(from: $0.baseAddress!, count: take)
        }
        channel.pending.removeFirst(take)
    }

    /// Vide les tampons restants, referme le fichier et renvoie la durée écrite.
    ///
    /// La fermeture est indispensable : `AVAudioFile` ne garantit l'écriture complète sur
    /// disque qu'une fois relâché, et l'appelant enchaîne aussitôt sur la transcription.
    func finish() throws -> Double {
        drain(flushing: true)
        lock.lock()
        file = nil
        let failure = writeFailure
        let frames = writtenFrames
        lock.unlock()
        if let failure { throw failure }
        return Double(frames) / format.sampleRate
    }
}
