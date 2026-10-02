import Foundation

/// Anomalie d'une capture en cours, à signaler à l'utilisateur sur-le-champ.
public enum CaptureAlert: Sendable, Hashable {
    /// Plus rien ne s'écrit sur le disque, pour une autre raison que le manque de place
    /// (volume éjecté, droits) : le message du système dit laquelle.
    case writeFailed(String)
    /// Plus rien ne s'écrit sur le disque : il est plein.
    case diskFull
    /// Le volume ne peut plus recevoir que quelques minutes d'enregistrement.
    case diskAlmostFull(remainingSeconds: Double)
    case microphoneLost
    case microphoneStalledAfterDeviceChange
    case microphoneStalled
    case microphoneNoSamples
    case microphoneSilent
    case systemFailed(String)
    case systemNoSamples
    case systemStalled
    /// Pas un seul échantillon non nul côté système depuis le début.
    case systemSilentSinceStart

    /// Texte à afficher, dans la langue de l'interface.
    public var message: String {
        switch self {
        case .writeFailed(let detail):
            return String(
                format: NSLocalizedString(
                    "captureAlert.writeFailed", bundle: .module,
                    value:
                        "The recording can no longer be written to the disk (%@). What was captured until then is kept: stop the recording.",
                    comment: ""), detail)
        case .diskFull:
            return NSLocalizedString(
                "captureAlert.diskFull", bundle: .module,
                value:
                    "The disk is full, so the recording can no longer be written. What was captured until then is kept: stop the recording, then free up some space.",
                comment: "")
        case .diskAlmostFull(let remaining):
            return String(
                format: NSLocalizedString(
                    "captureAlert.diskAlmostFull", bundle: .module,
                    value: "The disk is almost full: about %@ of recording left.", comment: ""),
                Self.duration(remaining))
        case .microphoneLost:
            return NSLocalizedString(
                "captureAlert.microphoneLost", bundle: .module,
                value:
                    "The microphone was lost and could not be resumed. Recording continues without it.",
                comment: "")
        case .microphoneStalledAfterDeviceChange:
            return NSLocalizedString(
                "captureAlert.microphoneStalledAfterDeviceChange", bundle: .module,
                value: "The microphone stopped delivering samples after the device changed.",
                comment: "")
        case .microphoneStalled:
            return NSLocalizedString(
                "captureAlert.microphoneStalled", bundle: .module,
                value: "The microphone has stopped delivering samples.", comment: "")
        case .microphoneNoSamples:
            return NSLocalizedString(
                "captureAlert.microphoneNoSamples", bundle: .module,
                value: "The microphone is not delivering any samples. Check the selected device.",
                comment: "")
        case .microphoneSilent:
            return NSLocalizedString(
                "captureAlert.microphoneSilent", bundle: .module,
                value:
                    "The microphone is delivering only silence. Check its permission in System Settings ▸ Privacy & Security ▸ Microphone, and the selected device.",
                comment: "")
        case .systemFailed(let detail):
            return String(
                format: NSLocalizedString(
                    "captureAlert.systemFailed", bundle: .module,
                    value: "System audio capture stopped: %@", comment: ""), detail)
        case .systemNoSamples:
            return NSLocalizedString(
                "captureAlert.systemNoSamples", bundle: .module,
                value:
                    "No system audio is coming through. Check the screen recording permission, then quit and reopen the app.",
                comment: "")
        case .systemStalled:
            return NSLocalizedString(
                "captureAlert.systemStalled", bundle: .module,
                value: "System audio has stopped coming through.", comment: "")
        case .systemSilentSinceStart:
            return NSLocalizedString(
                "captureAlert.systemSilentSinceStart", bundle: .module,
                value:
                    "No system sound has been received since the recording started. If other participants are speaking, check Screen Recording in System Settings ▸ Privacy & Security.",
                comment: "")
        }
    }

    /// Autorisation à vérifier quand l'anomalie peut en venir, pour proposer d'ouvrir le
    /// volet correspondant de Réglages Système.
    public var relatedPermission: CapturePermissions.Kind? {
        switch self {
        case .microphoneSilent: return .microphone
        case .systemNoSamples, .systemSilentSinceStart: return .screenRecording
        default: return nil
        }
    }

    /// Vrai quand continuer ne sert plus à rien : plus rien n'arrive sur le disque, et seul
    /// l'arrêt garde ce qui a été capté. L'interface met alors l'arrêt en avant.
    public var requiresStopping: Bool {
        switch self {
        case .writeFailed, .diskFull: return true
        default: return false
        }
    }

    private static func duration(_ seconds: Double) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute]
        formatter.unitsStyle = .short
        formatter.maximumUnitCount = 2
        return formatter.string(from: max(60, seconds)) ?? ""
    }
}

/// Guet d'une capture : ce qu'il faut signaler, relevé après relevé.
///
/// La fenêtre et la barre des menus avaient chacune leur guet. Celui de la barre des menus,
/// qui sert l'enregistrement automatique des appels, ne voyait ni un flux système tari ni un
/// micro muet, et aucun des deux ne lisait le silence du son du système ni l'échec
/// d'écriture. La règle vit donc ici, une seule fois, et se vérifie sans matériel.
public struct CaptureWatch: Sendable {

    /// Durée sans un seul échantillon non nul côté système avant de le signaler.
    ///
    /// ScreenCaptureKit livre des zéros exacts dès que rien ne joue : une réunion où personne
    /// d'autre n'a encore parlé en produit aussi. L'alerte attend donc une minute et se
    /// formule comme une vérification à faire, pas comme une panne.
    public static let systemSilenceDelay: TimeInterval = 60
    /// En dessous de cette durée d'enregistrement possible, le disque presque plein est
    /// signalé, avant que l'écriture n'échoue.
    public static let lowDiskSeconds: TimeInterval = 600

    public let sources: CaptureSources
    private var previous: CaptureDiagnostics?

    public init(sources: CaptureSources) {
        self.sources = sources
    }

    /// Anomalies du relevé, les plus graves en tête. À appeler à intervalle régulier : un
    /// compteur qui n'avance plus entre deux relevés trahit une source tarie.
    public mutating func review(_ report: CaptureDiagnostics) -> [CaptureAlert] {
        defer { previous = report }
        var alerts: [CaptureAlert] = []
        if let failure = report.writeFailure {
            alerts.append(report.diskFull ? .diskFull : .writeFailed(failure))
        } else if let remaining = report.remainingDiskSeconds, remaining < Self.lowDiskSeconds {
            alerts.append(.diskAlmostFull(remainingSeconds: remaining))
        }
        if sources.microphone, let alert = microphoneAlert(report) { alerts.append(alert) }
        if sources.systemAudio, let alert = systemAlert(report) { alerts.append(alert) }
        return alerts
    }

    private func microphoneAlert(_ report: CaptureDiagnostics) -> CaptureAlert? {
        if report.microphoneRecoveryFailed { return .microphoneLost }
        if report.microphoneFrames == 0 { return .microphoneNoSamples }
        if let previous, report.microphoneFrames == previous.microphoneFrames {
            return report.microphoneInterruptedAt != nil
                ? .microphoneStalledAfterDeviceChange : .microphoneStalled
        }
        // macOS refuse l'accès au micro en livrant des zéros exacts, jamais une erreur.
        if !report.microphoneCarriesSignal { return .microphoneSilent }
        return nil
    }

    private func systemAlert(_ report: CaptureDiagnostics) -> CaptureAlert? {
        if let failure = report.systemFailure { return .systemFailed(failure) }
        if report.systemFrames == 0 { return .systemNoSamples }
        if let previous, report.systemFrames == previous.systemFrames { return .systemStalled }
        if !report.systemCarriesSignal,
            Double(report.systemFrames) >= Self.systemSilenceDelay * RecordingSession.sampleRate
        {
            return .systemSilentSinceStart
        }
        return nil
    }
}
