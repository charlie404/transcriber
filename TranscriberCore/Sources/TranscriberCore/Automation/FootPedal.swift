import Foundation
import IOKit.hid

/// Pédale de transcription USB (EDI-05).
///
/// Les pédales de dictée se présentent comme des périphériques HID génériques : chaque
/// pédale envoie un simple appui de bouton. On les écoute directement, sans pilote.
public final class FootPedalController: @unchecked Sendable {

    public enum Action: Sendable, Hashable {
        case play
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

    private var manager: IOHIDManager?
    private let handler: @Sendable (Action, Bool) -> Void
    private var mapping: Mapping

    public private(set) var connectedDeviceName: String?

    public init(mapping: Mapping = .default, handler: @escaping @Sendable (Action, Bool) -> Void) {
        self.mapping = mapping
        self.handler = handler
    }

    public func updateMapping(_ mapping: Mapping) {
        self.mapping = mapping
    }

    /// Ouvre l'écoute. Sans pédale branchée, la fonction ne fait rien et ne gêne personne.
    public func start() {
        stop()
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))

        // Les pédales se déclarent en clavier, en pavé de jeu ou en périphérique générique
        // selon les modèles : on écoute les trois familles.
        let criteria: [[String: Any]] = [
            [
                kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
                kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard,
            ],
            [
                kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
                kIOHIDDeviceUsageKey: kHIDUsage_GD_GamePad,
            ],
            [
                kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
                kIOHIDDeviceUsageKey: kHIDUsage_GD_Joystick,
            ],
        ]
        IOHIDManagerSetDeviceMatchingMultiple(manager, criteria as CFArray)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputValueCallback(
            manager,
            { context, _, _, value in
                guard let context else { return }
                let controller = Unmanaged<FootPedalController>.fromOpaque(context)
                    .takeUnretainedValue()
                controller.handle(value: value)
            }, context)

        IOHIDManagerScheduleWithRunLoop(
            manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager
    }

    public func stop() {
        guard let manager else { return }
        IOHIDManagerUnscheduleFromRunLoop(
            manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = nil
        connectedDeviceName = nil
    }

    deinit { stop() }

    private func handle(value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        guard IOHIDElementGetUsagePage(element) == UInt32(kHIDPage_Button) else { return }
        let button = Int(IOHIDElementGetUsage(element))
        guard let action = mapping.action(forButton: button) else { return }
        let pressed = IOHIDValueGetIntegerValue(value) != 0

        if let device = IOHIDElementGetDevice(element) as IOHIDDevice? {
            connectedDeviceName =
                IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String
        }
        handler(action, pressed)
    }
}
