import CoreAudio
import Foundation

/// REC-06 · Détecte qu'une autre application s'est emparée du micro, signe qu'un appel
/// commence. Sert au mode automatique : l'enregistrement démarre sans intervention.
///
/// Aucune écoute du son n'a lieu ici : seul l'état d'usage du périphérique est observé.
public final class MicrophoneActivityMonitor: @unchecked Sendable {

    private var deviceID: AudioDeviceID
    private let handler: @Sendable (Bool) -> Void
    private var listenerBlock: AudioObjectPropertyListenerBlock?
    private let queue = DispatchQueue(label: "com.boldhouse.transcriber.micmonitor")
    public private(set) var isInUse = false

    public init(deviceID: AudioDeviceID? = nil, handler: @escaping @Sendable (Bool) -> Void) {
        self.deviceID = deviceID ?? AudioDevices.defaultInputDeviceID()
        self.handler = handler
    }

    public func start() {
        stop()
        var address = Self.address
        isInUse = Self.isDeviceRunning(deviceID)

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            let running = Self.isDeviceRunning(self.deviceID)
            guard running != self.isInUse else { return }
            self.isInUse = running
            self.handler(running)
        }
        listenerBlock = block
        AudioObjectAddPropertyListenerBlock(deviceID, &address, queue, block)
    }

    public func stop() {
        guard let listenerBlock else { return }
        var address = Self.address
        AudioObjectRemovePropertyListenerBlock(deviceID, &address, queue, listenerBlock)
        self.listenerBlock = nil
    }

    deinit { stop() }

    private static var address: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
    }

    static func isDeviceRunning(_ device: AudioDeviceID) -> Bool {
        var address = Self.address
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else {
            return false
        }
        return value != 0
    }
}
