import AVFoundation
import CoreGraphics
import Foundation

/// Autorisations système nécessaires à la capture (REC-01, REC-02).
///
/// macOS ne signale pas un refus : le micro livre des échantillons parfaitement nuls et la
/// capture système ne livre rien du tout. Sans contrôle explicite, l'enregistrement se
/// déroule normalement et produit un fichier muet. On demande donc l'accès avant de créer
/// quoi que ce soit, et l'on refuse de démarrer tant qu'il n'est pas accordé.
public enum CapturePermissions {

    public enum Status: Sendable, Equatable {
        case granted
        /// L'utilisateur n'a pas encore répondu : une demande peut encore être présentée.
        case undetermined
        case denied
    }

    /// Autorisation que l'utilisateur règle lui-même dans Réglages Système.
    public enum Kind: Sendable, Hashable {
        case microphone
        case screenRecording

        /// Volet de Réglages Système où se règle cette autorisation.
        public var settingsURL: URL? {
            switch self {
            case .microphone:
                return URL(
                    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
            case .screenRecording:
                return URL(
                    string:
                        "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            }
        }
    }

    // MARK: - Microphone

    public static var microphone: Status {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .notDetermined: return .undetermined
        default: return .denied
        }
    }

    /// Présente la demande d'accès au micro si elle ne l'a jamais été, puis rend le verdict.
    @discardableResult
    public static func requestMicrophone() async -> Status {
        if case .granted = microphone { return .granted }
        return await AVCaptureDevice.requestAccess(for: .audio) ? .granted : .denied
    }

    // MARK: - Audio du système (enregistrement d'écran)

    public static var screenRecording: Status {
        CGPreflightScreenCaptureAccess() ? .granted : .denied
    }

    /// Ouvre la demande d'enregistrement d'écran. macOS n'applique l'autorisation qu'au
    /// lancement suivant : l'appelant doit inviter à relancer l'application.
    @discardableResult
    public static func requestScreenRecording() -> Status {
        if CGPreflightScreenCaptureAccess() { return .granted }
        CGRequestScreenCaptureAccess()
        return CGPreflightScreenCaptureAccess() ? .granted : .denied
    }

    // MARK: - Messages

    public static func microphoneRefusalMessage() -> String {
        NSLocalizedString(
            "permission.microphone.denied", bundle: .module,
            value:
                "Microphone access denied. Allow Transcriber in System Settings ▸ Privacy & Security ▸ Microphone.",
            comment: "")
    }

    public static func screenRefusalMessage() -> String {
        NSLocalizedString(
            "permission.screen.denied", bundle: .module,
            value:
                "System audio capture denied. Allow Transcriber in System Settings ▸ Privacy & Security ▸ Screen Recording, then relaunch the app.",
            comment: "")
    }
}
