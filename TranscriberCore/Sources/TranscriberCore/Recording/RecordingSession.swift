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
    public var systemFrames: Int = 0
    public var systemCarriesSignal: Bool = false
    /// Instant du dernier changement de périphérique ayant coupé le micro (casque débranché,
    /// bascule Bluetooth).
    public var microphoneInterruptedAt: Date?
    /// Vrai quand la reprise du micro a définitivement échoué : la session continue mais
    /// n'enregistre plus rien de ce côté.
    public var microphoneRecoveryFailed: Bool = false
    /// Message rendu par ScreenCaptureKit quand le flux système s'est arrêté de lui-même.
    public var systemFailure: String?
    public init() {}
}

public struct RecordingResult: Sendable, Hashable {
    public let url: URL
    public let duration: Double
    public let sources: CaptureSources
    /// Vrai quand micro et système occupent chacun leur canal : la diarisation peut alors
    /// traiter les deux voies séparément, sans que l'écho ne fusionne les locuteurs.
    public let isChannelSeparated: Bool
}

/// Enregistrement micro et audio système, écrit directement au format exploitable par les
/// moteurs (16 kHz). Quand les deux sources sont actives, chacune occupe un canal.
public actor RecordingSession {

    public enum State: Sendable, Equatable {
        case idle
        case recording(startedAt: Date)
        case stopped
    }

    public static let sampleRate: Double = 16000

    /// Reprise après un changement de périphérique : CoreAudio met quelques centaines de
    /// millisecondes à promouvoir la nouvelle entrée par défaut, la première tentative
    /// échoue donc souvent.
    private static let recoveryAttempts = 3
    private static let recoveryDelay: Duration = .milliseconds(300)

    private let destination: URL
    private let sources: CaptureSources
    private let deviceID: AudioDeviceID?

    private var engine: AVAudioEngine?
    private var systemCapture: SystemAudioCapture?
    private var writer: StereoWriter?
    private var startDate: Date?
    private var state: State = .idle
    private var levels = CaptureLevels()
    private var diagnostics = CaptureDiagnostics()
    private var configurationObserver: NSObjectProtocol?
    private var hardwareListener: AudioObjectPropertyListenerBlock?
    private let hardwareQueue = DispatchQueue(label: "com.boldhouse.transcriber.recording.devices")
    private var levelContinuations: [UUID: AsyncStream<CaptureLevels>.Continuation] = [:]
    /// Rappel alimenté en continu pour la transcription en direct (REC-07).
    private var liveSampleHandler: (@Sendable ([Float]) -> Void)?

    public init(destination: URL, sources: CaptureSources, deviceID: AudioDeviceID? = nil) {
        self.destination = destination
        self.sources = sources
        self.deviceID = deviceID
    }

    public var currentState: State { state }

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
    }

    // MARK: - Démarrage

    public func start() async throws {
        guard case .idle = state else { return }

        // Les autorisations avant tout le reste : refusées, elles ne provoquent aucune erreur
        // au démarrage de la capture, seulement un fichier silencieux qu'il faudrait ensuite
        // effacer à la main.
        if sources.microphone {
            let status = await CapturePermissions.requestMicrophone()
            guard status == .granted else {
                throw TranscriberError.invalidOperation(
                    CapturePermissions.microphoneRefusalMessage())
            }
        }
        if sources.systemAudio {
            guard CapturePermissions.requestScreenRecording() == .granted else {
                throw TranscriberError.invalidOperation(CapturePermissions.screenRefusalMessage())
            }
        }

        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        let writer = try StereoWriter(
            url: destination, sampleRate: Self.sampleRate, stereo: sources.isStereoSplit)
        self.writer = writer
        diagnostics = CaptureDiagnostics()

        do {
            if sources.microphone {
                try startMicrophone(writer: writer, deviceID: deviceID)
                startHardwareWatch()
            }
            if sources.systemAudio {
                let capture = SystemAudioCapture(sampleRate: Self.sampleRate)
                try await capture.start { [weak self] samples, level, time in
                    Task { await self?.handleSystem(samples: samples, level: level, at: time) }
                } onFailure: { [weak self] message in
                    Task { await self?.noteSystemFailure(message) }
                }
                systemCapture = capture
            }
        } catch {
            await abandonStart()
            throw error
        }

        startDate = Date()
        state = .recording(startedAt: Date())
    }

    /// Défait un démarrage interrompu à mi-chemin : sans cela, une source refusée laisserait
    /// l'autre en marche et un fichier d'en-tête vide sur le disque.
    private func abandonStart() async {
        stopMicrophone()
        stopHardwareWatch()
        await systemCapture?.stop()
        systemCapture = nil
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

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) {
            [weak self] buffer, when in
            guard let self else { return }
            guard let converted = Self.convert(buffer, using: converter, to: target) else { return }
            let samples = Self.floats(from: converted)
            guard !samples.isEmpty else { return }
            // L'horodatage du bloc voyage avec les échantillons : c'est la seule base de temps
            // commune avec la capture système, qui ne démarre pas au même instant.
            let time = Self.captureTime(of: when)
            Task { await self.handleMicrophone(samples: samples, at: time) }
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
            Task { await self?.recoverFromDeviceChange() }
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
        guard case .recording = state, sources.microphone, engine == nil else { return }
        await recoverFromDeviceChange()
    }

    private func recoverFromDeviceChange() async {
        guard case .recording = state, let writer else { return }
        stopMicrophone()
        noteMicrophoneInterruption()

        for attempt in 0..<Self.recoveryAttempts {
            if attempt > 0 { try? await Task.sleep(for: Self.recoveryDelay) }
            guard case .recording = state, self.writer === writer else { return }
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
    /// ScreenCaptureKit). Personne ne lisait cette panne : l'enregistrement continuait sans
    /// son et l'arriéré du micro grossissait en mémoire.
    func noteSystemFailure(_ message: String) {
        guard diagnostics.systemFailure == nil else { return }
        diagnostics.systemFailure = message
        levels.system = 0
        publishLevels()
        writer?.closeRight()
    }

    // MARK: - Flux

    private func handleMicrophone(samples: [Float], at time: Double? = nil) {
        writer?.appendLeft(samples, at: time)
        diagnostics.microphoneFrames += samples.count
        if !diagnostics.microphoneCarriesSignal, samples.contains(where: { $0 != 0 }) {
            diagnostics.microphoneCarriesSignal = true
        }
        levels.microphone = Self.level(of: samples)
        publishLevels()
        if !sources.systemAudio { liveSampleHandler?(samples) }
    }

    private func handleSystem(samples: [Float], level: Float, at time: Double? = nil) {
        writer?.appendRight(samples, at: time)
        diagnostics.systemFrames += samples.count
        if !diagnostics.systemCarriesSignal, samples.contains(where: { $0 != 0 }) {
            diagnostics.systemCarriesSignal = true
        }
        levels.system = level
        publishLevels()
        if !sources.microphone { liveSampleHandler?(samples) }
    }

    private func publishLevels() {
        for continuation in levelContinuations.values { continuation.yield(levels) }
    }

    // MARK: - Arrêt

    @discardableResult
    public func stop() async throws -> RecordingResult {
        guard case .recording = state else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "recording.notRecording", bundle: .module, value: "No recording in progress",
                    comment: ""))
        }
        stopMicrophone()
        stopHardwareWatch()
        await systemCapture?.stop()
        systemCapture = nil

        // La session est refermée avant que `finish()` ne puisse lever : une écriture fautive
        // ne doit pas laisser l'état à `.recording` avec des vumètres qui ne finissent jamais.
        let writer = self.writer
        self.writer = nil
        state = .stopped
        levels = CaptureLevels()
        for continuation in levelContinuations.values { continuation.finish() }
        levelContinuations.removeAll()

        let duration = try writer?.finish() ?? 0
        return RecordingResult(
            url: destination, duration: duration, sources: sources,
            isChannelSeparated: sources.isStereoSplit)
    }

    // MARK: - Utilitaires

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
    }

    /// Les tranches bornent l'écriture : vider un arriéré d'une heure en un seul tampon
    /// demanderait plusieurs centaines de mégaoctets d'un coup, au moment précis de l'arrêt.
    private static let chunk = 1 << 18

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
        try? FileManager.default.removeItem(at: url)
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
        self.file = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
            interleaved: false)
    }

    /// Ajoute un bloc micro. `time` est l'instant de capture sur l'horloge hôte ; sans lui,
    /// le bloc se range à la suite de la voie.
    func appendLeft(_ samples: [Float], at time: Double? = nil) {
        lock.lock()
        append(samples, to: &left, at: time)
        lock.unlock()
        drain()
    }

    /// Ajoute un bloc système, avec la même base de temps que la voie micro.
    func appendRight(_ samples: [Float], at time: Double? = nil) {
        lock.lock()
        append(samples, to: &right, at: time)
        lock.unlock()
        drain()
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

        let startFrame: Int
        if let time {
            if origin == nil { origin = time }
            startFrame = Int(((time - (origin ?? time)) * format.sampleRate).rounded())
        } else {
            startFrame = writtenFrames + channel.pending.count
        }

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
    private func drain(flushing: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        while writeFailure == nil {
            let available = writableCount(flushing: flushing, now: Date())
            guard available > 0 else { return }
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
                return
            }
            buffer.frameLength = AVAudioFrameCount(count)
            fill(buffer, count: count)
            do {
                try writeProbe?(count)
                try file?.write(from: buffer)
            } catch {
                // Compter des trames qui ne sont pas sur le disque donnerait une durée
                // mensongère : on s'arrête là et l'erreur remonte par `finish()`.
                writeFailure = error
                file = nil
                return
            }
            writtenFrames += count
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
