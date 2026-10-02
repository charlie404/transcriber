import AVFoundation
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Source du son du système vue par la session d'enregistrement.
///
/// Le protocole existe pour les tests : ScreenCaptureKit ne se pilote ni sans autorisation
/// ni sans écran, et la relance d'un flux interrompu doit pourtant se vérifier.
protocol SystemAudioSource: AnyObject, Sendable {
    /// Démarre le flux. `handler` reçoit les échantillons à 16 kHz mono, leur niveau et leur
    /// instant de capture sur l'horloge hôte ; `onFailure` est appelé si le flux s'arrête de
    /// lui-même.
    func start(
        handler: @escaping @Sendable ([Float], Float, Double?) -> Void,
        onFailure: @escaping @Sendable (any Error) -> Void
    ) async throws
    func stop() async
}

/// Capture de l'audio système via ScreenCaptureKit (REC-02).
///
/// L'audio de l'application elle-même est exclu : sans cela, la relecture d'une transcription
/// serait réinjectée dans l'enregistrement en cours.
final class SystemAudioCapture: NSObject, SystemAudioSource, @unchecked Sendable {

    private let sampleRate: Double
    private var stream: SCStream?
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var handler: (@Sendable ([Float], Float, Double?) -> Void)?
    private let queue = DispatchQueue(label: "com.boldhouse.transcriber.systemaudio")
    /// Appelé si le flux s'interrompt de lui-même. Stocker la panne dans une propriété que
    /// personne ne relisait la laissait muette : l'enregistrement continuait sans son.
    private var onFailure: (@Sendable (any Error) -> Void)?

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        super.init()
    }

    /// Faux quand relancer le flux contredirait l'utilisateur ou ne pourrait pas aboutir :
    /// capture arrêtée depuis le menu de partage d'écran, autorisation refusée, droits absents.
    static func canRestart(after error: any Error) -> Bool {
        let error = error as NSError
        guard error.domain == SCStreamErrorDomain else { return true }
        let definitive: [SCStreamError.Code] = [.userStopped, .userDeclined, .missingEntitlements]
        return !definitive.map(\.rawValue).contains(error.code)
    }

    /// Écran auquel attacher le flux : l'écran principal du moment, à défaut le premier.
    ///
    /// Le filtre de ScreenCaptureKit vise un écran, même quand seul le son est capté : s'il
    /// disparaît, le flux peut s'arrêter. Le premier de la liste pouvait être un écran
    /// externe ; l'écran principal porte la barre des menus, et macOS en désigne un autre
    /// quand on le débranche, ce que la relance retrouve.
    static func preferredDisplayIndex(
        among displays: [CGDirectDisplayID], main: CGDirectDisplayID
    ) -> Int? {
        displays.firstIndex(of: main) ?? (displays.isEmpty ? nil : 0)
    }

    func start(
        handler: @escaping @Sendable ([Float], Float, Double?) -> Void,
        onFailure: @escaping @Sendable (any Error) -> Void
    ) async throws {
        self.handler = handler
        self.onFailure = onFailure

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: false)
        } catch {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "recording.systemAudioDenied", bundle: .module,
                    value:
                        "System audio capture denied. Allow screen recording in System Settings ▸ Privacy & Security.",
                    comment: ""))
        }
        guard
            let index = Self.preferredDisplayIndex(
                among: content.displays.map(\.displayID), main: CGMainDisplayID())
        else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "recording.noDisplayForCapture", bundle: .module,
                    value: "No display available for audio capture", comment: ""))
        }
        let display = content.displays[index]

        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        // ScreenCaptureKit ne sert son audio que dans son format natif. Lui réclamer
        // directement 16 kHz mono fait démarrer le flux sans qu'aucun échantillon n'arrive :
        // on capte en 48 kHz stéréo et l'on convertit à la volée à la réception.
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        // La vidéo n'est pas exploitée : on la réduit au minimum permis.
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        configuration.queueDepth = 6

        guard
            let target = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1,
                interleaved: false)
        else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "recording.invalidCaptureFormat", bundle: .module,
                    value: "Invalid capture format", comment: ""))
        }
        targetFormat = target

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async {
        try? await stream?.stopCapture()
        stream = nil
        handler = nil
        onFailure = nil
    }
}

extension SystemAudioCapture: SCStreamDelegate {

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onFailure?(error)
    }
}

extension SystemAudioCapture {

    /// Tampon audio d'un bloc ScreenCaptureKit, dans le format que le bloc annonce lui-même.
    ///
    /// La description du flux appartient au tampon d'échantillons et vit le temps de l'appel :
    /// on la passe telle quelle. La recopier dans un tableau local puis en garder l'adresse
    /// hors de la portée de ce tableau rendait le format aléatoire, et `AVAudioPCMBuffer`
    /// levait alors une exception ObjC sur un format devenu non-PCM : l'application tombait
    /// dès le premier bloc d'audio système.
    static func audioBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
            let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description),
            let format = AVAudioFormat(streamDescription: asbd)
        else { return nil }
        return AVAudioPCMBuffer.fromSampleBuffer(sampleBuffer, format: format)
    }
}

extension SystemAudioCapture: SCStreamOutput {

    func stream(
        _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType
    ) {
        guard type == .audio, let handler, let targetFormat else { return }
        guard let buffer = Self.audioBuffer(from: sampleBuffer) else { return }
        let sourceFormat = buffer.format

        let samples: [Float]
        if sourceFormat.sampleRate == targetFormat.sampleRate, sourceFormat.channelCount == 1 {
            samples = RecordingSession.floats(from: buffer)
        } else {
            if converter == nil || converter?.inputFormat != sourceFormat {
                converter = AVAudioConverter(from: sourceFormat, to: targetFormat)
            }
            guard let converter,
                let converted = RecordingSession.convert(buffer, using: converter, to: targetFormat)
            else { return }
            samples = RecordingSession.floats(from: converted)
        }
        guard !samples.isEmpty else { return }
        // ScreenCaptureKit horodate ses tampons sur l'horloge hôte, celle-là même que porte
        // l'`AVAudioTime` du tap d'entrée : c'est ce qui permet d'aligner les deux voies.
        let presentation = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let time = presentation.isValid ? presentation.seconds : nil
        handler(samples, RecordingSession.level(of: samples), time)
    }
}

extension AVAudioPCMBuffer {

    /// Recopie les échantillons d'un `CMSampleBuffer` dans un tampon audio exploitable.
    ///
    /// La copie est indispensable : `CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer`
    /// se contente de faire pointer la liste sur la mémoire du `CMBlockBuffer`, laquelle est
    /// libérée dès la sortie de la fonction. Le tampon rendu désignait alors de la mémoire
    /// morte.
    static func fromSampleBuffer(_ sampleBuffer: CMSampleBuffer, format: AVAudioFormat)
        -> AVAudioPCMBuffer?
    {
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)

        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        guard status == noErr else { return nil }
        return buffer
    }
}
