import CoreAudio
import Darwin
import Foundation

/// Ce que `CoreAudioInputActivity` demande au service audio.
///
/// Le protocole sert aux tests : brancher un casque ou redémarrer le service audio ne se
/// provoque pas, et c'est pourtant le suivi des périphériques qui corrige l'ancien moniteur,
/// attaché à l'entrée par défaut du moment de son activation.
protocol AudioHardwareAccess: AnyObject, Sendable {
    /// Faux quand le service audio ne publie pas l'usage des entrées par processus.
    var supportsProcessObjects: Bool { get }
    /// Périphériques qui ont au moins une voie d'entrée.
    func inputDevices() -> [AudioObjectID]
    func isRunningSomewhere(_ device: AudioObjectID) -> Bool
    /// Objets « processus » du service audio, ou nil s'il ne répond pas.
    func processObjects() -> [AudioObjectID]?
    func isRunningInput(_ process: AudioObjectID) -> Bool
    func pid(of process: AudioObjectID) -> pid_t?
    func bundleID(of process: AudioObjectID) -> String?
    func executablePath(of pid: pid_t) -> String?
    /// Pose un écouteur ; faux quand le service le refuse, par exemple pour un périphérique
    /// débranché entre la lecture de la liste et la pose.
    func addListener(
        _ selector: AudioObjectPropertySelector, on object: AudioObjectID,
        queue: DispatchQueue, block: @escaping AudioObjectPropertyListenerBlock
    ) -> Bool
    func removeListener(
        _ selector: AudioObjectPropertySelector, on object: AudioObjectID,
        queue: DispatchQueue, block: @escaping AudioObjectPropertyListenerBlock)
}

/// Usage des entrées audio publié par CoreAudio, processus par processus.
///
/// Les objets « processus » du HAL disent quel processus fait tourner une entrée : c'est ce
/// qui permet d'écarter Transcriber de sa propre détection. Ils couvrent toutes les entrées
/// d'un coup, y compris un casque branché après l'activation du mode automatique.
///
/// Toutes les méthodes sont appelées sur la file du moniteur, qui confine l'état des
/// écouteurs ; les blocs d'écoute eux-mêmes tournent sur une file à part, depuis laquelle
/// aucun écouteur n'est jamais retiré.
final class CoreAudioInputActivity: InputActivitySource, @unchecked Sendable {

    private let hardware: any AudioHardwareAccess
    private let listenerQueue = DispatchQueue(label: "com.boldhouse.transcriber.callmonitor.hal")
    private var observingQueue: DispatchQueue?
    private var onChange: (@Sendable () -> Void)?
    private var systemListener: AudioObjectPropertyListenerBlock?
    private var deviceListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]

    init(hardware: any AudioHardwareAccess = SystemAudioHardware()) {
        self.hardware = hardware
    }

    static var isSupported: Bool { SystemAudioHardware.isSupported }

    var isAvailable: Bool { hardware.supportsProcessObjects }

    func snapshot() -> InputActivity? {
        // Lire chaque processus coûte un aller-retour avec le service audio : mesuré sur un
        // Mac de développement, 45 processus lus avec deux propriétés chacun prenaient 14 ms.
        // Tant qu'aucun périphérique d'entrée ne tourne, aucun processus ne peut tenir une
        // entrée et la liste n'est pas lue.
        let running = hardware.inputDevices().contains { hardware.isRunningSomewhere($0) }
        guard running else { return InputActivity(processes: [], anyInputDeviceRunning: false) }
        guard let objects = hardware.processObjects() else { return nil }
        var processes = Set<AudioInputProcess>()
        for object in objects where hardware.isRunningInput(object) {
            guard let pid = hardware.pid(of: object) else { continue }
            processes.insert(
                AudioInputProcess(
                    pid: pid, bundleID: hardware.bundleID(of: object),
                    executablePath: hardware.executablePath(of: pid)))
        }
        return InputActivity(processes: processes, anyInputDeviceRunning: true)
    }

    func startObserving(on queue: DispatchQueue, onChange: @escaping @Sendable () -> Void) {
        stopObserving()
        observingQueue = queue
        self.onChange = onChange
        addListeners()
    }

    func stopObserving() {
        removeListeners()
        onChange = nil
        observingQueue = nil
    }

    deinit { stopObserving() }

    // MARK: - Écouteurs

    /// Liste des périphériques, entrée par défaut, liste des processus, redémarrage du
    /// service audio.
    static let systemSelectors: [AudioObjectPropertySelector] = [
        kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
        kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyServiceRestarted,
    ]

    private func addListeners() {
        guard let queue = observingQueue else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] count, addresses in
            let restarted = (0..<Int(count)).contains {
                addresses[$0].mSelector == kAudioHardwarePropertyServiceRestarted
            }
            guard let source = self else { return }
            queue.async { source.systemChanged(serviceRestarted: restarted) }
        }
        systemListener = block
        for selector in Self.systemSelectors {
            _ = hardware.addListener(
                selector, on: AudioObjectID(kAudioObjectSystemObject), queue: listenerQueue,
                block: block)
        }
        syncDeviceListeners()
    }

    private func removeListeners() {
        if let systemListener {
            for selector in Self.systemSelectors {
                hardware.removeListener(
                    selector, on: AudioObjectID(kAudioObjectSystemObject), queue: listenerQueue,
                    block: systemListener)
            }
        }
        systemListener = nil
        for device in Array(deviceListeners.keys) { removeDeviceListener(device) }
    }

    private func systemChanged(serviceRestarted: Bool) {
        guard onChange != nil else { return }
        if serviceRestarted {
            // Après un redémarrage du service audio, le HAL demande de reposer tous les
            // écouteurs : ceux des périphériques déjà connus ne recevraient plus rien.
            removeListeners()
            addListeners()
        } else {
            syncDeviceListeners()
        }
        onChange?()
    }

    /// Pose un écouteur sur chaque périphérique d'entrée, et sur eux seuls : un casque
    /// branché après l'activation était ignoré, l'ancien moniteur ne surveillant que l'entrée
    /// par défaut du moment où il avait été créé.
    private func syncDeviceListeners() {
        guard let queue = observingQueue else { return }
        let inputs = hardware.inputDevices()
        let current = Set(inputs)
        for device in Array(deviceListeners.keys) where !current.contains(device) {
            removeDeviceListener(device)
        }
        for device in inputs where deviceListeners[device] == nil {
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let source = self else { return }
                queue.async { source.onChange?() }
            }
            // Un écouteur refusé n'est pas retenu : le changement de liste suivant le reposera.
            if hardware.addListener(
                kAudioDevicePropertyDeviceIsRunningSomewhere, on: device, queue: listenerQueue,
                block: block)
            {
                deviceListeners[device] = block
            }
        }
    }

    private func removeDeviceListener(_ device: AudioObjectID) {
        guard let block = deviceListeners.removeValue(forKey: device) else { return }
        // Un périphérique débranché a déjà emporté son écouteur : l'échec est attendu.
        hardware.removeListener(
            kAudioDevicePropertyDeviceIsRunningSomewhere, on: device, queue: listenerQueue,
            block: block)
    }
}

/// Le service audio réel. Sans état : tout est relu auprès du HAL à chaque appel.
final class SystemAudioHardware: AudioHardwareAccess, Sendable {

    /// Le SDK n'annote pas la disponibilité de ces propriétés. L'API voisine de capture par
    /// processus (`AudioHardwareCreateProcessTap`) est annoncée pour macOS 14.2 : la même
    /// borne est retenue, les versions antérieures n'ayant pas pu être vérifiées. Le HAL est
    /// aussi interrogé directement : sur un système qui ne connaît pas la propriété, sa
    /// lecture échouerait en silence, ferait croire qu'aucun processus n'utilise le micro, et
    /// le mode automatique paraîtrait actif sans jamais rien voir.
    static var isSupported: Bool {
        guard #available(macOS 14.2, *) else { return false }
        var address = address(kAudioHardwarePropertyProcessObjectList)
        return AudioObjectHasProperty(AudioObjectID(kAudioObjectSystemObject), &address)
    }

    var supportsProcessObjects: Bool { Self.isSupported }

    func inputDevices() -> [AudioObjectID] {
        (Self.objectList(kAudioHardwarePropertyDevices) ?? []).filter {
            AudioDevices.inputChannelCount(of: $0) > 0
        }
    }

    func isRunningSomewhere(_ device: AudioObjectID) -> Bool {
        Self.uint32(device, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
    }

    func processObjects() -> [AudioObjectID]? {
        Self.objectList(kAudioHardwarePropertyProcessObjectList)
    }

    func isRunningInput(_ process: AudioObjectID) -> Bool {
        Self.uint32(process, kAudioProcessPropertyIsRunningInput) == 1
    }

    func pid(of process: AudioObjectID) -> pid_t? {
        var address = Self.address(kAudioProcessPropertyPID)
        var value: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr,
            value > 0
        else { return nil }
        return value
    }

    func bundleID(of process: AudioObjectID) -> String? {
        var address = Self.address(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr,
            let value
        else { return nil }
        // La propriété rend une chaîne que l'appelant doit libérer.
        let text = value.takeRetainedValue() as String
        return text.isEmpty ? nil : text
    }

    func executablePath(of pid: pid_t) -> String? {
        Self.executablePath(of: pid)
    }

    func addListener(
        _ selector: AudioObjectPropertySelector, on object: AudioObjectID,
        queue: DispatchQueue, block: @escaping AudioObjectPropertyListenerBlock
    ) -> Bool {
        var address = Self.address(selector)
        return AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr
    }

    func removeListener(
        _ selector: AudioObjectPropertySelector, on object: AudioObjectID,
        queue: DispatchQueue, block: @escaping AudioObjectPropertyListenerBlock
    ) {
        var address = Self.address(selector)
        AudioObjectRemovePropertyListenerBlock(object, &address, queue, block)
    }

    static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    // MARK: - Lectures

    private static func address(_ selector: AudioObjectPropertySelector)
        -> AudioObjectPropertyAddress
    {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
    }

    private static func objectList(_ selector: AudioObjectPropertySelector) -> [AudioObjectID]? {
        var address = address(selector)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else {
            return nil
        }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else {
            return nil
        }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector)
        -> UInt32?
    {
        var address = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }
}
