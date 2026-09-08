import Foundation

/// Moteur qui répond aux demandes d'analyse, et raison quand aucun ne le peut.
///
/// Le choix vit ici, en un seul endroit, plutôt qu'en quatre branches recopiées dans la
/// couche d'interface : le résumé, le compte rendu, la question et la déduction des noms
/// doivent tous répondre à la même règle, sans quoi le réglage vaudrait pour l'un et pas
/// pour l'autre.
public enum AnalysisEngine: Sendable, Equatable {
    /// Le modèle de langue de macOS, sur l'appareil.
    case systemModel
    /// Le service choisi par l'utilisateur : Ollama, une API, ou une ligne de commande.
    case externalService
    /// Personne ne peut répondre, avec le motif à afficher.
    case none(String)

    /// Le service externe activé l'emporte sur le modèle du système.
    ///
    /// L'ancien branchement n'essayait le service externe que si le modèle du système était
    /// absent : sur un Mac où Apple Intelligence fonctionne, activer le service, choisir
    /// Ollama et nommer un modèle ne changeait rien, et rien ne le disait. C'est le défaut
    /// type du réglage qui n'atteint pas le code qui l'utilise : l'interface promet un choix,
    /// le code applique un repli. Activer le service est une décision explicite, elle
    /// commande donc, et le modèle du système reprend la main dès qu'on la décoche.
    public static func choice(
        externalIsEnabled: Bool, systemAvailability: LocalIntelligence.Availability
    ) -> AnalysisEngine {
        if externalIsEnabled { return .externalService }
        if systemAvailability.isAvailable { return .systemModel }
        return .none(systemAvailability.explanation)
    }

    /// Vrai quand une analyse peut être lancée, ce qui commande l'état des boutons.
    public var canRun: Bool {
        switch self {
        case .systemModel, .externalService: return true
        case .none: return false
        }
    }

    /// Motif à afficher quand aucun moteur ne peut répondre.
    public var unavailabilityReason: String? {
        if case .none(let reason) = self { return reason }
        return nil
    }
}
