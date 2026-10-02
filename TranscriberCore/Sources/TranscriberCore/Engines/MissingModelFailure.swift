import Foundation

extension ModelCatalog {

    /// Vrai si un message d'échec de traitement dit qu'un modèle du catalogue manque.
    ///
    /// Sans accord de téléchargement, un modèle absent fait échouer le traitement avant
    /// l'extraction. Le message nomme le remède, mais la ligne en échec doit aussi proposer
    /// d'ouvrir les réglages ; or l'état du travail ne garde que le texte de l'erreur. Le
    /// reconnaître ici évite de relire l'état des modèles sur le disque à chaque battement de
    /// l'interface. Un message écrit dans une autre langue d'interface n'est pas reconnu : la
    /// ligne garde alors son texte, qui dit déjà où télécharger le modèle.
    public static func isMissingModelFailure(_ message: String?) -> Bool {
        guard let message, !message.isEmpty else { return false }
        return descriptors.contains { descriptor in
            TranscriberError.modelNotInstalled(name: descriptor.name, id: descriptor.id)
                .localizedDescription == message
        }
    }
}
