import AVFoundation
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
                try startMicrophone(writer: writer)
            }
            if sources.systemAudio {
                let capture = SystemAudioCapture(sampleRate: Self.sampleRate)
                try await capture.start { [weak self] samples, level in
                    Task { await self?.handleSystem(samples: samples, level: level) }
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
        await systemCapture?.stop()
        systemCapture = nil
        writer = nil
        try? FileManager.default.removeItem(at: destination)
    }

    private func startMicrophone(writer: StereoWriter) throws {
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
            [weak self] buffer, _ in
            guard let self else { return }
            guard let converted = Self.convert(buffer, using: converter, to: target) else { return }
            let samples = Self.floats(from: converted)
            guard !samples.isEmpty else { return }
            Task { await self.handleMicrophone(samples: samples) }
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

    private func recoverFromDeviceChange() async {
        guard case .recording = state, let writer else { return }
        stopMicrophone()
        try? startMicrophone(writer: writer)
    }

    // MARK: - Flux

    private func handleMicrophone(samples: [Float]) {
        writer?.appendLeft(samples)
        diagnostics.microphoneFrames += samples.count
        if !diagnostics.microphoneCarriesSignal, samples.contains(where: { $0 != 0 }) {
            diagnostics.microphoneCarriesSignal = true
        }
        levels.microphone = Self.level(of: samples)
        publishLevels()
        if !sources.systemAudio { liveSampleHandler?(samples) }
    }

    private func handleSystem(samples: [Float], level: Float) {
        writer?.appendRight(samples)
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
        await systemCapture?.stop()
        systemCapture = nil

        let duration = try writer?.finish() ?? 0
        writer = nil
        state = .stopped
        for continuation in levelContinuations.values { continuation.finish() }
        levelContinuations.removeAll()

        return RecordingResult(
            url: destination, duration: duration, sources: sources,
            isChannelSeparated: sources.isStereoSplit)
    }

    // MARK: - Utilitaires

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
/// double. Les flux n'arrivant pas au même rythme, chaque canal est tamponné séparément et
/// les manques sont comblés par du silence : les deux voies restent alignées dans le temps.
final class StereoWriter: @unchecked Sendable {

    private var file: AVAudioFile?
    private let format: AVAudioFormat
    private let stereo: Bool
    private let lock = NSLock()
    private var left: [Float] = []
    private var right: [Float] = []
    private var writtenFrames: Int = 0

    init(url: URL, sampleRate: Double, stereo: Bool) throws {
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
        self.file = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
            interleaved: false)
    }

    func appendLeft(_ samples: [Float]) {
        lock.lock()
        left.append(contentsOf: samples)
        lock.unlock()
        drain()
    }

    func appendRight(_ samples: [Float]) {
        lock.lock()
        right.append(contentsOf: samples)
        lock.unlock()
        drain()
    }

    /// Écrit tout ce qui est disponible sur les deux canaux.
    private func drain(flushing: Bool = false) {
        lock.lock()
        let count: Int
        if stereo {
            count = flushing ? max(left.count, right.count) : min(left.count, right.count)
        } else {
            count = left.isEmpty ? right.count : left.count
        }
        guard count > 0 else {
            lock.unlock()
            return
        }
        var leftChunk = [Float](repeating: 0, count: count)
        var rightChunk = [Float](repeating: 0, count: count)
        let leftTake = min(count, left.count)
        if leftTake > 0 {
            leftChunk.replaceSubrange(0..<leftTake, with: left[0..<leftTake])
            left.removeFirst(leftTake)
        }
        let rightTake = min(count, right.count)
        if rightTake > 0 {
            rightChunk.replaceSubrange(0..<rightTake, with: right[0..<rightTake])
            right.removeFirst(rightTake)
        }
        lock.unlock()

        guard
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
        else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        if stereo {
            leftChunk.withUnsafeBufferPointer {
                buffer.floatChannelData?[0].update(from: $0.baseAddress!, count: count)
            }
            rightChunk.withUnsafeBufferPointer {
                buffer.floatChannelData?[1].update(from: $0.baseAddress!, count: count)
            }
        } else {
            let mono = leftTake > 0 ? leftChunk : rightChunk
            mono.withUnsafeBufferPointer {
                buffer.floatChannelData?[0].update(from: $0.baseAddress!, count: count)
            }
        }
        try? file?.write(from: buffer)
        writtenFrames += count
    }

    /// Vide les tampons restants, referme le fichier et renvoie la durée écrite.
    ///
    /// La fermeture est indispensable : `AVAudioFile` ne garantit l'écriture complète sur
    /// disque qu'une fois relâché, et l'appelant enchaîne aussitôt sur la transcription.
    func finish() throws -> Double {
        drain(flushing: true)
        file = nil
        return Double(writtenFrames) / format.sampleRate
    }
}
