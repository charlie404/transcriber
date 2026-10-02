import Foundation

// Règles du volet de détail qui ne dépendent d'aucune vue. Elles décident de ce que
// l'utilisateur voit et de ce qu'un geste touche : écrites ici, elles se testent, alors
// qu'une vue SwiftUI ne se teste pas.

// MARK: - Place de l'inspecteur

/// Où se range le panneau latéral du volet de détail, selon la largeur offerte.
///
/// L'inspecteur gardait sa place quelle que soit la largeur : à la taille d'ouverture de la
/// fenêtre, texte et inspecteur réclamaient plus que le volet n'en recevait, et le contenu
/// débordait des deux côtés, titre amputé à gauche, inspecteur coupé à droite. Le repli
/// automatique existait, mais mesurait la vue qui débordait, donc jamais assez étroite pour
/// le déclencher.
public enum InspectorLayout {

    public enum Placement: Sendable, Equatable {
        /// À côté du texte, qui garde au moins `textMinimumWidth`.
        case docked(width: Double)
        /// Par-dessus le texte : demandé par l'utilisateur alors que la place manque.
        case floating(width: Double)
        case hidden
    }

    /// Ce que l'utilisateur a demandé par le bouton de l'inspecteur.
    public struct Request: Sendable, Equatable {
        /// L'inspecteur doit être visible quand la place le permet.
        public var wantsInspector: Bool
        /// L'inspecteur doit passer par-dessus le texte tant que la place manque.
        public var floatingRequested: Bool

        public init(wantsInspector: Bool, floatingRequested: Bool = false) {
            self.wantsInspector = wantsInspector
            self.floatingRequested = floatingRequested
        }
    }

    /// En deçà, une ligne de transcription ne tient plus que quelques mots.
    public static let textMinimumWidth: Double = 300
    /// En deçà, les onglets de l'inspecteur ne tiennent plus sur une ligne.
    public static let minimumWidth: Double = 230
    public static let idealWidth: Double = 300
    public static let maximumWidth: Double = 420
    /// Filet qui sépare le texte de l'inspecteur.
    public static let dividerWidth: Double = 1

    /// Vrai si l'inspecteur tient à côté du texte sans le rogner.
    public static func hasRoomToDock(availableWidth: Double) -> Bool {
        availableWidth - textMinimumWidth - dividerWidth >= minimumWidth
    }

    public static func placement(
        availableWidth: Double, request: Request, preferredWidth: Double
    ) -> Placement {
        guard request.wantsInspector else { return .hidden }
        let preferred = clamped(preferredWidth)
        if hasRoomToDock(availableWidth: availableWidth) {
            return .docked(width: min(preferred, availableWidth - textMinimumWidth - dividerWidth))
        }
        guard request.floatingRequested else { return .hidden }
        // Une marge reste visible à gauche : sans elle, le panneau flottant recouvrirait tout
        // le texte et ressemblerait à un changement d'écran.
        return .floating(width: max(0, min(preferred, availableWidth - 40)))
    }

    /// Demande après un clic sur le bouton de l'inspecteur : il montre ce qui est caché et
    /// cache ce qui est montré, quelle que soit la largeur.
    public static func toggled(
        _ request: Request, availableWidth: Double, preferredWidth: Double
    ) -> Request {
        switch placement(
            availableWidth: availableWidth, request: request, preferredWidth: preferredWidth)
        {
        case .docked:
            return Request(wantsInspector: false)
        case .floating:
            return Request(wantsInspector: true, floatingRequested: false)
        case .hidden:
            return Request(
                wantsInspector: true,
                floatingRequested: !hasRoomToDock(availableWidth: availableWidth))
        }
    }

    /// Largeur ramenée dans les bornes de l'inspecteur, après un glissement du séparateur.
    public static func clamped(_ width: Double) -> Double {
        min(max(width, minimumWidth), maximumWidth)
    }
}

// MARK: - Sélection des passages

/// Gestes de sélection des passages de l'éditeur : ⌘-clic et ⇧-clic.
///
/// Seul le menu contextuel remplissait la sélection : déplacer dix passages vers un autre
/// locuteur demandait dix clics droits, et ⌘-clic ne faisait rien.
public enum SegmentSelection {

    /// ⌘-clic : ajoute le passage, ou le retire s'il y est déjà.
    public static func toggled(_ selection: Set<Int64>, _ id: Int64) -> Set<Int64> {
        var result = selection
        if result.contains(id) { result.remove(id) } else { result.insert(id) }
        return result
    }

    /// ⇧-clic : ajoute tous les passages du repère jusqu'au passage cliqué, dans l'ordre du
    /// document. Sans repère, ou si le repère a disparu, seul le passage cliqué est ajouté.
    public static func extended(
        _ selection: Set<Int64>, anchor: Int64?, through target: Int64, order: [Int64]
    ) -> Set<Int64> {
        guard let anchor, let from = order.firstIndex(of: anchor),
            let to = order.firstIndex(of: target)
        else { return selection.union([target]) }
        return selection.union(order[min(from, to)...max(from, to)])
    }
}

// MARK: - Fils de discussion

public enum ConversationRules {

    /// Question restée sans réponse en fin de fil, après un échec ou un arrêt du modèle : elle
    /// se repose telle quelle plutôt que d'être réécrite, ce qui la doublerait dans
    /// l'historique rappelé au modèle.
    public static func unansweredQuestion(in messages: [ChatMessage]) -> ChatMessage? {
        guard let last = messages.last, last.role == .user else { return nil }
        return last
    }

    /// Tours qui précèdent un message, pour l'historique d'une question reposée.
    public static func history(before message: ChatMessage, in messages: [ChatMessage])
        -> [ChatMessage]
    {
        guard let index = messages.firstIndex(where: { $0.id == message.id }) else {
            return messages
        }
        return Array(messages[..<index])
    }
}

// MARK: - Corrections avant un retraitement

extension ManualEdit {

    /// Ordre d'affichage : du travail le plus long à refaire au plus court.
    public static let displayOrder: [Kind] = [
        .text, .speakerName, .personLink, .speakerMerge, .speakerSplit, .reassignment,
        .segmentSplit, .segmentMerge, .review,
    ]

    /// Corrections à citer avant un retraitement, dans un ordre stable, sans les genres
    /// absents.
    public static func summary(of counts: [Kind: Int]) -> [(kind: Kind, count: Int)] {
        displayOrder.compactMap { kind in
            guard let count = counts[kind], count > 0 else { return nil }
            return (kind, count)
        }
    }
}

// MARK: - Retraitement

/// Ce que dit le bouton de traitement, et quand il demande confirmation.
///
/// La confirmation dépendait du statut : seul un fichier « terminé » ou « sans parole » la
/// demandait. Or un retraitement qui échoue ou qu'on annule laisse la transcription corrigée
/// en place avec le statut « échec » ou « annulé », et la reprise après coupure remet « en
/// attente » un fichier interrompu en plein retraitement : le bouton disait alors
/// « Transcrire », et le clic suivant remplaçait les corrections sans prévenir.
public enum ReprocessRules {

    /// Vrai si traiter le fichier remplacera une transcription : le geste s'appelle alors
    /// « Retraiter ». Des segments en place suffisent, quel que soit le statut.
    public static func replacesTranscript(status: RecordingStatus?, hasSegments: Bool) -> Bool {
        hasSegments || status == .done || status == .noSpeech
    }

    /// Corrections à citer avant de remplacer la transcription, vide s'il n'y en a aucune.
    ///
    /// Le registre seul en décide : il n'est vidé que lorsqu'une transcription nouvelle est
    /// écrite, jamais par un traitement qui échoue ou qu'on annule.
    public static func editsToConfirm(recordingId: Int64, in store: LibraryStore) throws
        -> [(kind: ManualEdit.Kind, count: Int)]
    {
        ManualEdit.summary(of: try store.manualEditCounts(recordingId: recordingId))
    }
}
