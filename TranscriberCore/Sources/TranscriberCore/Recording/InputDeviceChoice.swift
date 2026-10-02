import CoreAudio
import Foundation

/// Micro choisi par l'utilisateur, retrouvé dans la liste des entrées branchées.
///
/// L'interface gardait l'identifiant CoreAudio du périphérique et l'épinglait dès le premier
/// affichage de l'écran Enregistrer. Débranché, il restait sélectionné : la session suivante
/// le passait à CoreAudio, qui le refusait (« périphérique d'entrée refusé »), et l'écran
/// restait bloqué. Le choix se tient désormais par l'UID, stable d'un branchement à l'autre,
/// et se revalide contre la liste du moment : un micro absent est oublié au profit de
/// l'entrée par défaut du système.
public enum InputDeviceChoice {

    public struct Resolution: Sendable, Equatable {
        /// Identifiant à passer à la session, nil pour l'entrée par défaut du système.
        public let deviceID: AudioDeviceID?
        /// Choix à garder : nil quand on suit l'entrée par défaut.
        public let uid: String?
        /// Vrai quand le micro choisi n'est plus branché et vient d'être oublié.
        public let lostDevice: Bool
    }

    public static func resolve(selectedUID: String?, among devices: [AudioInputDevice])
        -> Resolution
    {
        guard let selectedUID else {
            return Resolution(deviceID: nil, uid: nil, lostDevice: false)
        }
        guard let device = devices.first(where: { $0.uid == selectedUID }) else {
            return Resolution(deviceID: nil, uid: nil, lostDevice: true)
        }
        return Resolution(deviceID: device.id, uid: device.uid, lostDevice: false)
    }
}
