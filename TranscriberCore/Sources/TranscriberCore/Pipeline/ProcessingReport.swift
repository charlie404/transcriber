import Foundation

/// Anomalie survenue pendant un traitement qui a pourtant abouti.
///
/// Distincte d'une erreur : la transcription existe et reste juste. Distincte aussi de
/// `Recording.errorMessage`, qui dit que le traitement a échoué et ferait passer le fichier
/// pour un fichier en erreur dans toute la bibliothèque.
public struct ProcessingWarning: Sendable, Hashable {

    public enum Kind: String, Sendable, Hashable, CaseIterable {
        /// L'export automatique vers le dossier de notes n'a pas pu écrire.
        case noteExport
        /// « Ignorer les silences » n'a pas pu s'appliquer : le fichier a été transcrit en
        /// entier, ce qui ne change rien au texte mais laissait croire l'option inefficace.
        case silenceSkipping
        /// La mise à niveau du volume ou la réduction de bruit a échoué : l'audio d'origine a
        /// servi.
        case audioEnhancement
        /// Un script de fin de traitement a échoué. L'échec n'allait qu'au journal :
        /// l'utilisateur croyait faite une publication qui n'avait pas eu lieu.
        case postProcessingScript
    }

    public let kind: Kind
    /// Message traduit, prêt à afficher.
    public let message: String

    public init(kind: Kind, message: String) {
        self.kind = kind
        self.message = message
    }
}

/// Ce qu'un traitement rapporte à son appelant, en plus de ce qu'il écrit en base.
///
/// Les avertissements passaient par la progression, qu'une progression suivante écrase et
/// que la file ignore une fois le travail terminé. Sur une réplique de ce relais, l'alerte
/// d'un export impossible se perdait de 1 à 2 fois sur 100 quand la machine travaillait à
/// autre chose, et jusqu'aux trois quarts du temps au repos, chaque fois sans un mot. Rendus
/// par le traitement lui-même, ils ne peuvent plus arriver après la fin.
public struct ProcessingReport: Sendable, Hashable {
    public var warnings: [ProcessingWarning]
    /// Ni mot reconnu ni tour de parole : le fichier est muet, ou ne contient que de la
    /// musique ou du bruit. L'enregistrement passe alors à `RecordingStatus.noSpeech`.
    public var foundNoSpeech: Bool

    public init(warnings: [ProcessingWarning] = [], foundNoSpeech: Bool = false) {
        self.warnings = warnings
        self.foundNoSpeech = foundNoSpeech
    }
}
