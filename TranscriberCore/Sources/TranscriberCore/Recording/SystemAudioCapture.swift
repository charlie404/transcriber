import AVFoundation
import Foundation
import ScreenCaptureKit

/// Capture de l'audio système via ScreenCaptureKit (REC-02).
///
/// L'audio de l'application elle-même est exclu : sans cela, la relecture d'une transcription
/// serait réinjectée dans l'enregistrement en cours.
final class SystemAudioCapture: NSObject, @unchecked Sendable {

    private let sampleRate: Double
    private var stream: SCStream?
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var handler: (@Sendable ([Float], Float, Double?) -> Void)?
    private let queue = DispatchQueue(label: "com.boldhouse.transcriber.systemaudio")
    /// Appelé si le flux s'interrompt de lui-même. Stocker la panne dans une propriété que
    /// personne ne relisait la laissait muette : l'enregistrement continuait sans son.
    private var onFailure: (@Sendable (String) -> Void)?

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        super.init()
    }

    func start(
        handler: @escaping @Sendable ([Float], Float, Double?) -> Void,
        onFailure: @escaping @Sendable (String) -> Void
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
        guard let display = content.displays.first else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "recording.noDisplayForCapture", bundle: .module,
                    value: "No display available for audio capture", comment: ""))
        }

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
        onFailure?(error.localizedDescription)
    }
}

extension SystemAudioCapture: SCStreamOutput {

    func stream(
        _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType
    ) {
        guard type == .audio, let handler, let targetFormat else { return }
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
            let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
            let sourceFormat = AVAudioFormat(streamDescription: [asbd].withUnsafeBufferPointer { $0.baseAddress! })
        else { return }

        guard
            let buffer = try? AVAudioPCMBuffer.fromSampleBuffer(
                sampleBuffer, format: sourceFormat)
        else { return }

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
    static func fromSampleBuffer(_ sampleBuffer: CMSampleBuffer, format: AVAudioFormat) throws
        -> AVAudioPCMBuffer?
    {
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)

        var blockBuffer: CMBlockBuffer?
        let list = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: buffer.mutableAudioBufferList,
            bufferListSize: MemoryLayout<AudioBufferList>.size * list.count,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer)
        guard status == noErr else { return nil }
        return buffer
    }
}
