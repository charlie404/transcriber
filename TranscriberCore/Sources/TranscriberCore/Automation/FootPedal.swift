import Foundation
import IOKit
import IOKit.hid

/// Pédale de transcription USB (EDI-05).
///
/// Les pédales de transcription se présentent comme des périphériques HID dont chaque
/// pédale est un bouton : on les écoute directement, sans pilote.
///
/// Aucun clavier n'est ouvert. Lire un clavier par IOHIDManager exige l'autorisation
/// « Surveillance de l'entrée », et le critère clavier d'origine ouvrait tous les claviers,
/// clavier intégré compris : activer l'option faisait demander cette autorisation, pédale
/// branchée ou non, sans qu'aucune pédale n'en tire parti, puisqu'une pédale qui se déclare
/// clavier envoie des frappes et non des boutons. Ces frappes atteignent déjà l'application
/// au premier plan, et un programme ordinaire ne peut pas les y soustraire : les lire aussi
/// ferait agir la pédale deux fois, dont une en tapant une lettre dans le texte. Une telle
/// pédale est donc seulement repérée, sans être ouverte, pour que les réglages expliquent
/// de lui faire envoyer les raccourcis de lecture.
public final class FootPedalController: @unchecked Sendable {

    public enum Action: Sendable, Hashable {
        /// Lecture si l'audio est arrêté, pause sinon : « Lecture/Pause » des réglages.
        case play
        /// Pause seulement : une seconde pression ne relance pas la lecture.
        case pause
        case rewind
        case forward
    }

    /// Correspondance entre le numéro de pédale et l'action, modifiable par l'utilisateur.
    public struct Mapping: Sendable, Hashable, Codable {
        public var left: String
        public var middle: String
        public var right: String

        public static let `default` = Mapping(left: "rewind", middle: "play", right: "forward")

        public init(left: String, middle: String, right: String) {
            self.left = left
            self.middle = middle
            self.right = right
        }

        func action(forButton index: Int) -> Action? {
            let raw: String
            switch index {
            case 1: raw = left
            case 2: raw = middle
            case 3: raw = right
            default: return nil
            }
            switch raw {
            case "play": return .play
            case "pause": return .pause
            case "rewind": return .rewind
            case "forward": return .forward
            default: return nil
            }
        }
    }

    /// Ce que l'écoute a trouvé, pour l'afficher dans les réglages.
    public enum Status: Sendable, Equatable {
        case stopped
        /// L'écoute est ouverte ; `device` nomme la pédale branchée, nil s'il n'y en a pas.
        case listening(device: String?)
        /// Seule une pédale qui se déclare clavier est branchée : elle tape des touches, que
        /// l'application reçoit comme celles du clavier.
        case keyboardPedal(device: String)
        /// L'ouverture a échoué ; `code` est le retour d'IOKit.
        case failed(code: Int32)
    }

    /// Description d'un périphérique HID, telle que la publie le registre d'IOKit.
    public struct DeviceDescription: Sendable, Hashable {
        public var vendorID: Int
        public var productID: Int
        public var usagePage: Int
        public var usage: Int
        public var product: String?

        public init(vendorID: Int, productID: Int, usagePage: Int, usage: Int, product: String?) {
            self.vendorID = vendorID
            self.productID = productID
            self.usagePage = usagePage
            self.usage = usage
            self.product = product
        }
    }

    public enum DeviceKind: Sendable, Equatable {
        /// Lue comme une pédale : chaque pédale est un bouton.
        case pedal
        /// Pédale qui se déclare clavier : repérée, jamais ouverte.
        case keyboardPedal
        case other
    }

    /// Familles écoutées, dans le format attendu par IOHIDManager.
    ///
    /// La VEC Infinity, la pédale de transcription la plus répandue (USB 05F3:00FF), se
    /// déclare dans la page Consumer avec l'usage Programmable Buttons et range ses trois
    /// pédales dans la page Button (rapport publié dans le suivi de Karabiner-Elements,
    /// issue 3403) : elle n'était jamais ouverte. Son identifiant est retenu en plus, borné à
    /// la page Consumer pour ne jamais attraper une interface clavier. Manettes et joysticks
    /// restent pour les pédales qui se déclarent ainsi.
    static let matchingCriteria: [[String: Int]] = [
        [
            kIOHIDDeviceUsagePageKey: kHIDPage_Consumer,
            kIOHIDDeviceUsageKey: kHIDUsage_Csmr_ProgrammableButtons,
        ],
        [
            kIOHIDVendorIDKey: 0x05F3, kIOHIDProductIDKey: 0x00FF,
            kIOHIDDeviceUsagePageKey: kHIDPage_Consumer,
        ],
        [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_GamePad],
        [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Joystick],
    ]

    /// Mots qui désignent une pédale dans le nom d'un périphérique.
    private static let pedalWords = ["foot", "pedal", "pédale"]

    static func kind(of device: DeviceDescription) -> DeviceKind {
        let values: [String: Int] = [
            kIOHIDVendorIDKey: device.vendorID, kIOHIDProductIDKey: device.productID,
            kIOHIDDeviceUsagePageKey: device.usagePage, kIOHIDDeviceUsageKey: device.usage,
        ]
        if matchingCriteria.contains(where: { criterion in
            criterion.allSatisfy { values[$0.key] == $0.value }
        }) {
            return .pedal
        }
        let isKeyboard =
            device.usagePage == kHIDPage_GenericDesktop
            && (device.usage == kHIDUsage_GD_Keyboard || device.usage == kHIDUsage_GD_Keypad)
        let name = (device.product ?? "").lowercased()
        if isKeyboard, pedalWords.contains(where: name.contains) { return .keyboardPedal }
        return .other
    }

    // MARK: - État

    private let lock = NSLock()
    private var manager: IOHIDManager?
    private let handler: @Sendable (Action, Bool) -> Void
    private var mapping: Mapping
    private var currentStatus: Status = .stopped
    private var deviceName: String?
    private var lastButtonPressed: Int?

    /// Appelé sur le fil principal quand une pédale est branchée ou retirée.
    public var statusHandler: (@Sendable (Status) -> Void)? {
        get { lock.withLock { storedStatusHandler } }
        set { lock.withLock { storedStatusHandler = newValue } }
    }
    private var storedStatusHandler: (@Sendable (Status) -> Void)?

    public init(mapping: Mapping = .default, handler: @escaping @Sendable (Action, Bool) -> Void) {
        self.mapping = mapping
        self.handler = handler
    }

    public var status: Status { lock.withLock { currentStatus } }
    public var connectedDeviceName: String? { lock.withLock { deviceName } }
    /// Dernière pédale enfoncée (1 à gauche, 2 au milieu, 3 à droite), pour vérifier dans
    /// les réglages que la pédale répond.
    public var lastButton: Int? { lock.withLock { lastButtonPressed } }
    public var currentMapping: Mapping { lock.withLock { mapping } }

    /// Applique une nouvelle correspondance dès la pression suivante, sans relancer
    /// l'écoute.
    public func updateMapping(_ mapping: Mapping) {
        lock.withLock { self.mapping = mapping }
    }

    // MARK: - Écoute

    /// Ouvre l'écoute. Sans pédale branchée, la fonction ne fait rien et ne gêne personne.
    @discardableResult
    public func start() -> Status {
        stop()
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatchingMultiple(manager, Self.matchingCriteria as CFArray)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputValueCallback(
            manager,
            { context, _, _, value in
                guard let context else { return }
                Unmanaged<FootPedalController>.fromOpaque(context).takeUnretainedValue()
                    .handle(value: value)
            }, context)
        IOHIDManagerRegisterDeviceMatchingCallback(
            manager,
            { context, _, _, _ in
                guard let context else { return }
                Unmanaged<FootPedalController>.fromOpaque(context).takeUnretainedValue()
                    .refreshDevices()
            }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(
            manager,
            { context, _, _, _ in
                guard let context else { return }
                Unmanaged<FootPedalController>.fromOpaque(context).takeUnretainedValue()
                    .refreshDevices()
            }, context)

        IOHIDManagerScheduleWithRunLoop(
            manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        // Le retour était ignoré : une ouverture refusée laissait l'option cochée et la
        // pédale muette, sans rien pour le dire.
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else {
            IOHIDManagerUnscheduleFromRunLoop(
                manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            lock.withLock { currentStatus = .failed(code: result) }
            return .failed(code: result)
        }
        lock.withLock { self.manager = manager }
        return refreshDevices()
    }

    public func stop() {
        let manager: IOHIDManager? = lock.withLock {
            let current = self.manager
            self.manager = nil
            deviceName = nil
            currentStatus = .stopped
            return current
        }
        guard let manager else { return }
        IOHIDManagerUnscheduleFromRunLoop(
            manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    deinit { stop() }

    /// Recalcule l'état après un branchement ou un retrait.
    @discardableResult
    private func refreshDevices() -> Status {
        let manager = lock.withLock { self.manager }
        guard let manager else { return status }
        let devices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
        let name = devices.compactMap {
            IOHIDDeviceGetProperty($0, kIOHIDProductKey as CFString) as? String
        }.sorted().first
        let status: Status
        if devices.isEmpty, let keyboard = Self.keyboardPedals().first {
            status = .keyboardPedal(device: keyboard.product ?? "")
        } else {
            status = .listening(device: devices.isEmpty ? nil : (name ?? ""))
        }
        let handler = lock.withLock {
            deviceName = devices.isEmpty ? nil : name
            currentStatus = status
            return storedStatusHandler
        }
        handler?(status)
        return status
    }

    /// Pédales qui se déclarent clavier, lues dans le registre d'IOKit sans ouvrir le
    /// périphérique : aucune autorisation n'est demandée pour les repérer.
    public static func keyboardPedals() -> [DeviceDescription] {
        var iterator: io_iterator_t = 0
        guard
            IOServiceGetMatchingServices(
                kIOMainPortDefault, IOServiceMatching(kIOHIDDeviceKey), &iterator)
                == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }

        func number(_ service: io_object_t, _ key: String) -> Int {
            (IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber)?.intValue ?? 0
        }
        var result: [DeviceDescription] = []
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }
            let product =
                IORegistryEntryCreateCFProperty(
                    service, kIOHIDProductKey as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            let device = DeviceDescription(
                vendorID: number(service, kIOHIDVendorIDKey),
                productID: number(service, kIOHIDProductIDKey),
                usagePage: number(service, kIOHIDPrimaryUsagePageKey),
                usage: number(service, kIOHIDPrimaryUsageKey),
                product: product)
            if kind(of: device) == .keyboardPedal { result.append(device) }
        }
        return result
    }

    private func handle(value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let device = IOHIDElementGetDevice(element)
        handleButton(
            usagePage: IOHIDElementGetUsagePage(element),
            usage: IOHIDElementGetUsage(element),
            pressed: IOHIDValueGetIntegerValue(value) != 0,
            deviceName: IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String)
    }

    /// Traduit un bouton en action avec la correspondance du moment.
    func handleButton(usagePage: UInt32, usage: UInt32, pressed: Bool, deviceName: String?) {
        guard usagePage == UInt32(kHIDPage_Button) else { return }
        let button = Int(usage)
        let action: Action? = lock.withLock {
            if let deviceName { self.deviceName = deviceName }
            if pressed { lastButtonPressed = button }
            return mapping.action(forButton: button)
        }
        guard let action else { return }
        handler(action, pressed)
    }
}
