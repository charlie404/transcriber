import Foundation

extension CaptureAlert {
    /// Nature de l'anomalie, sans la mesure du moment.
    ///
    /// Le temps restant d'un disque presque plein change à chaque relevé : distinguée par sa
    /// valeur, la même alerte s'annonçait de nouveau toutes les cinq secondes. Le détail d'un
    /// échec (message du système) reste dans la nature : une autre cause est une autre
    /// anomalie.
    public var noticeKind: String {
        switch self {
        case .diskAlmostFull: return "diskAlmostFull"
        default: return String(describing: self)
        }
    }
}

/// Notifications d'une capture que personne ne regarde : la barre des menus n'a ni fenêtre ni
/// vumètre, et le mode discret laisse souvent son menu fermé.
public struct CaptureNotices: Sendable {
    private var announced: Set<String> = []

    public init() {}

    /// Anomalies du relevé à annoncer maintenant, chacune une seule fois par nature.
    ///
    /// Une capture lancée par un appel n'a personne devant le menu : toute anomalie
    /// s'annonce. Une capture lancée à la main n'annonce que ce qui impose l'arrêt (disque
    /// plein, écriture impossible), seul cas où continuer perd l'enregistrement : sans cela,
    /// elle affichait son chronomètre sans plus rien écrire.
    public mutating func newNotices(in alerts: [CaptureAlert], startedByCall: Bool)
        -> [CaptureAlert]
    {
        alerts.filter { alert in
            (startedByCall || alert.requiresStopping) && announced.insert(alert.noticeKind).inserted
        }
    }
}
