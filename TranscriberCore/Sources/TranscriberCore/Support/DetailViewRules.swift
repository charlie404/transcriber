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

// MARK: - Comparaison de deux modèles

/// Modèles que la comparaison propose d'office pour un fichier.
///
/// Elle proposait la v3 contre le 110M, qui ne transcrit que l'anglais : sur un fichier
/// français, le second rendait des mots anglais et l'accord mesuré ne voulait rien dire. Seuls
/// des modèles qui couvrent la langue du fichier sont proposés ; l'utilisateur reste libre d'en
/// choisir un autre.
public enum ComparisonDefaults {

    public struct Pair: Sendable, Equatable {
        public let first: String
        /// nil quand aucun autre modèle ne couvre la langue : le second reste à choisir.
        public let second: String?
    }

    /// - Parameters:
    ///   - language: langue du fichier ; inconnue (nil, vide ou « auto »), seuls les modèles
    ///     qui ne se limitent pas à une langue sont proposés.
    ///   - current: modèle qui a produit la transcription, point de départ s'il couvre la
    ///     langue.
    public static func pair(
        language: String?, current: String?,
        among descriptors: [ModelDescriptor] = ModelCatalog.descriptors
    ) -> Pair {
        let transcription = descriptors.filter { $0.role == .transcription }
        let candidates = transcription.filter { covers($0, language: language) }
        let first =
            candidates.first { $0.id == current }?.id
            ?? candidates.first?.id
            ?? ModelCatalog.defaultTranscriptionModelId
        return Pair(first: first, second: candidates.first { $0.id != first }?.id)
    }

    /// Ce que la feuille dit du choix, dans l'ordre d'affichage.
    public enum Warning: Sendable, Equatable {
        /// Langue du fichier inconnue : aucun second modèle n'est proposé d'office, et un
        /// modèle limité à une langue ne vaut que si l'enregistrement est dans celle-là.
        case unknownLanguage
        /// Aucun modèle ne transcrit la langue du fichier.
        case noModel
        /// Le modèle A transcrit la langue et aucun autre : le second reste à choisir.
        case noOtherModel
        /// Ce modèle choisi ne transcrit pas la langue du fichier.
        case notCovered(String)
    }

    /// Avertissements pour une paire choisie.
    ///
    /// La feuille les calculait elle-même : « aucun autre modèle » apparaissait aussi quand le
    /// modèle A ne couvrait pas la langue, ce qui sous-entendait le contraire, et une langue
    /// inconnue laissait Comparer grisé sans un mot.
    public static func warnings(
        language: String?, left: String, right: String?,
        among descriptors: [ModelDescriptor] = ModelCatalog.descriptors
    ) -> [Warning] {
        guard baseCode(language) != nil else { return [.unknownLanguage] }
        let covering = descriptors
            .filter { $0.role == .transcription && covers($0, language: language) }
            .map(\.id)
        // Une seule phrase quand rien ne couvre la langue : dire « aucun autre », puis que
        // le modèle A ne la transcrit pas, se contredisait.
        guard !covering.isEmpty else { return [.noModel] }
        var warnings: [Warning] = []
        if covering == [left] { warnings.append(.noOtherModel) }
        var chosen = [left]
        if let right, right != left { chosen.append(right) }
        for id in chosen where !covering.contains(id) {
            warnings.append(.notCovered(id))
        }
        return warnings
    }

    /// Vrai si le modèle transcrit la langue ; sans langue connue, s'il ne se limite pas à une.
    public static func covers(_ descriptor: ModelDescriptor, language: String?) -> Bool {
        guard let coverage = descriptor.languages else { return true }
        guard let code = baseCode(language) else { return !coverage.isSingleLanguage }
        return coverage.supports(code)
    }

    /// « en-US » et « pt_BR » se comparent sur leur langue.
    private static func baseCode(_ language: String?) -> String? {
        guard let language, !language.isEmpty, language.lowercased() != "auto" else { return nil }
        return language.lowercased()
            .split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)
    }
}

// MARK: - Source de lecture

/// Ce que le lecteur sait ouvrir d'un enregistrement.
///
/// Un original dans un format que seul FFmpeg décode (MKV, WebM, OGG…) n'est pas confié au
/// lecteur : la copie de travail est sa seule source lisible. Supprimer l'audio en gardant le
/// texte y arrête donc la lecture et le clic sur les mots, original en place, et la
/// confirmation doit le dire dans le volet comme dans la bibliothèque.
public enum PlaybackSource {

    /// Vrai si le lecteur ouvre l'original tel quel, sans passer par la copie de travail.
    public static func readsOriginal(_ recording: Recording) -> Bool {
        !MediaFormats.requiresFFmpeg.contains(recording.sourceURL.pathExtension.lowercased())
    }

    /// Enregistrements que seule leur copie de travail rend lisibles.
    public static func needingWorkingCopy(_ recordings: [Recording]) -> [Int64] {
        recordings.filter { !readsOriginal($0) }.compactMap(\.id)
    }
}
