import Foundation

/// Point d'accès au bundle de ressources du cœur métier.
///
/// Les tests s'en servent pour construire leurs attentes avec la même table que le code.
/// Sans cela, une assertion écrite en anglais échoue sur une machine réglée en français :
/// la suite ne testerait plus la mise en forme mais la langue de qui l'exécute.
enum CoreResources {
    static let bundle = Bundle.module
}
