import Foundation

/// Décisions du mode « Démarrer au début d'un appel », tenues hors de l'interface pour se
/// vérifier sans micro ni appel réel.
///
/// Deux défauts venaient de l'application. Une capture lancée à la main depuis la barre des
/// menus s'arrêtait dès qu'une autre application avait tenu le micro puis l'avait rendu : la
/// fin d'appel arrêtait toute capture de la barre des menus, pas seulement celle qu'elle avait
/// démarrée. Et pendant la préparation d'une capture lancée depuis la fenêtre (micro ouvert,
/// ScreenCaptureKit encore en attente), le moniteur voyait le micro s'allumer et démarrait une
/// seconde capture, qui écrasait la première.
public enum CallRecordingPolicy {

    /// Suite à donner à un signal du moniteur d'appel.
    public enum Decision: Sendable, Equatable {
        /// Rien à faire.
        case ignore
        /// Démarrer une capture de barre des menus, marquée comme lancée par l'appel.
        case start
        /// Arrêter la capture que l'appel avait lancée.
        case stop
    }

    /// - Parameters:
    ///   - callActive: le moniteur signale un appel qui commence (`true`) ou qui finit.
    ///   - isRecordingAnywhere: une capture tourne ou se prépare, quelle que soit la surface.
    ///   - captureStartedByCall: la capture de barre des menus en cours a été lancée par un
    ///     appel, et non à la main.
    ///   - isEnabled: l'option « Démarrer au début d'un appel » est active. Coupée, elle ne
    ///     démarre plus rien, mais la capture qu'un appel a lancée s'arrête toujours avec lui.
    public static func decision(
        callActive: Bool, isRecordingAnywhere: Bool, captureStartedByCall: Bool,
        isEnabled: Bool = true
    ) -> Decision {
        if callActive {
            // Une capture déjà en route, ou qui se prépare, enregistre l'appel : en démarrer
            // une seconde produirait deux fichiers rivaux sur le même micro.
            return isEnabled && !isRecordingAnywhere ? .start : .ignore
        }
        // Seule la capture que l'appel a démarrée s'arrête avec lui : une capture lancée à la
        // main appartient à l'utilisateur, qui l'arrête lui-même.
        return isRecordingAnywhere && captureStartedByCall ? .stop : .ignore
    }

    /// Le moniteur d'appel doit-il rester branché ?
    ///
    /// Couper l'option pendant une capture lancée par un appel débranchait le moniteur : plus
    /// rien n'arrêtait cette capture à la fin de l'appel, alors que le menu l'annonçait
    /// toujours. Il reste branché jusqu'à ce qu'elle s'arrête.
    public static func keepsMonitoring(isEnabled: Bool, captureStartedByCall: Bool) -> Bool {
        isEnabled || captureStartedByCall
    }

    /// Sources d'un appel enregistré automatiquement.
    ///
    /// Sans l'autorisation d'enregistrement d'écran, la capture micro et système refusait de
    /// démarrer et l'appel n'était pas enregistré du tout, pas même la voix de l'utilisateur.
    /// Le micro seul vaut mieux que rien : l'appelant le signale.
    public static func sources(screenRecording: CapturePermissions.Status) -> CaptureSources {
        screenRecording == .granted ? .both : .microphoneOnly
    }
}
