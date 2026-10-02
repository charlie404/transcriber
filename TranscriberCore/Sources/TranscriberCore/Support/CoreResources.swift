import CoreServices
import Foundation

/// Point d'accès au bundle de ressources du cœur métier, et à l'application qui l'embarque.
///
/// Les tests s'en servent pour construire leurs attentes avec la même table que le code.
/// Sans cela, une assertion écrite en anglais échoue sur une machine réglée en français :
/// la suite ne testerait plus la mise en forme mais la langue de qui l'exécute.
public enum CoreResources {
    static let bundle = Bundle.module

    /// Nom du bundle que SwiftPM produit pour les ressources de la cible.
    static let resourceBundleName = "TranscriberCore_TranscriberCore.bundle"

    /// Classe témoin : `Bundle(for:)` désigne le binaire qui contient le cœur, comme le fait
    /// l'accesseur généré par SwiftPM.
    private final class ResourceBundleFinder {}

    // MARK: - Emplacement de l'exécutable

    /// Exécutable en cours, liens symboliques résolus.
    ///
    /// La commande `transcriber` s'installe d'ordinaire par un lien vers le binaire embarqué
    /// dans l'application : c'est la cible du lien qui dit où sont les ressources, pas le
    /// dossier où l'utilisateur a posé le lien.
    static var resolvedExecutableURL: URL? {
        let path = Bundle.main.executablePath ?? CommandLine.arguments.first
        return path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
    }

    /// Application qui contient l'exécutable, quand il vit dans un sous-dossier de
    /// `X.app/Contents` (`MacOS`, `Helpers`…).
    static func enclosingApplication(ofExecutable executable: URL) -> URL? {
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
        guard contents.lastPathComponent == "Contents" else { return nil }
        let application = contents.deletingLastPathComponent()
        return application.pathExtension == "app" ? application : nil
    }

    /// Application installée, retrouvée par Launch Services d'après son identifiant.
    ///
    /// Sert à une copie de la commande posée seule hors de l'application : elle emprunte
    /// alors à l'application installée ses ressources et ses outils embarqués.
    static func installedApplicationURL() -> URL? {
        guard
            let urls = LSCopyApplicationURLsForBundleIdentifier(
                Workspace.bundleIdentifier as CFString, nil)?.takeRetainedValue() as? [URL]
        else { return nil }
        // Launch Services connaît aussi les copies de développement : celle d'un dossier
        // Applications est l'application installée.
        return urls.first { $0.deletingLastPathComponent().lastPathComponent == "Applications" }
            ?? urls.first
    }

    /// Applications où chercher un outil embarqué, de la plus proche à la plus lointaine :
    /// celle du processus, celle qui contient l'exécutable, puis l'application installée.
    ///
    /// Chaque candidate n'est calculée qu'au besoin : l'application trouve FFmpeg dans son
    /// propre bundle sans jamais interroger Launch Services.
    static func candidateApplications(
        executable: @escaping @Sendable () -> URL? = { resolvedExecutableURL },
        installedApplication: @escaping @Sendable () -> URL? = installedApplicationURL
    ) -> [@Sendable () -> URL?] {
        [
            { Bundle.main.bundleURL },
            { executable().flatMap(enclosingApplication(ofExecutable:)) },
            installedApplication,
        ]
    }

    // MARK: - Bundle de ressources

    /// Dossiers où l'accesseur généré par SwiftPM cherche le bundle de ressources. Il arrête
    /// le programme quand aucun ne le contient.
    static func moduleSearchDirectories(mainBundle: Bundle = .main) -> [URL] {
        [
            mainBundle.resourceURL,
            Bundle(for: ResourceBundleFinder.self).resourceURL,
            mainBundle.bundleURL,
        ].compactMap { $0 }
    }

    /// Bundle de ressources que l'accesseur de SwiftPM trouvera pour un exécutable donné, sans
    /// jamais arrêter le programme.
    ///
    /// L'accesseur cherche dans les ressources du bundle principal, puis à sa racine : pour un
    /// exécutable rangé dans une application (`X.app/Contents/MacOS`), c'est
    /// `Contents/Resources` de l'application, jamais le dossier de l'exécutable ; pour un outil
    /// seul, compilé par SwiftPM, c'est le dossier de l'exécutable. Sert à vérifier qu'un
    /// binaire vers lequel la commande passe la main trouvera bien ses ressources.
    static func resourceBundleURL(forExecutable executable: URL) -> URL? {
        let directories: [URL]
        if let application = enclosingApplication(ofExecutable: executable) {
            directories = [application.appendingPathComponent("Contents/Resources"), application]
        } else {
            directories = [executable.deletingLastPathComponent()]
        }
        return directories
            .map { $0.appendingPathComponent(resourceBundleName, isDirectory: true) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Vrai quand `Bundle.module` trouvera ses ressources.
    ///
    /// L'accesseur généré par SwiftPM arrête le programme s'il ne trouve pas son bundle : une
    /// copie de la commande posée seule, loin de l'application, plantait ainsi sur toute
    /// commande qui affiche un texte traduit. Ce test le dit avant le premier accès.
    public static var moduleResourcesReachable: Bool {
        moduleSearchDirectories().contains { directory in
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent(resourceBundleName).path)
        }
    }

    /// Nom de la commande embarquée dans `Contents/MacOS`. Ce n'est pas `transcriber` : sur un
    /// volume insensible à la casse, ce serait le même fichier que l'exécutable `Transcriber`
    /// de l'interface.
    public static let commandLineExecutableName = "transcriber-cli"

    /// Binaire de la ligne de commande à relancer quand celui-ci ne trouve pas ses ressources.
    ///
    /// Nul quand les ressources sont accessibles, ou quand aucune application installée
    /// n'embarque la commande. La ligne de commande l'appelle avant tout autre travail et
    /// passe la main au binaire désigné : la commande fonctionne alors où qu'on l'ait copiée,
    /// pourvu que l'application soit installée.
    public static func commandLineRelaunchTarget() -> URL? {
        guard !moduleResourcesReachable, let current = resolvedExecutableURL else { return nil }
        return relaunchTarget(forExecutable: current, installedApplication: installedApplicationURL)
    }

    static func relaunchTarget(forExecutable current: URL, installedApplication: () -> URL?)
        -> URL?
    {
        guard let application = installedApplication() else { return nil }
        // Toujours la commande embarquée sous son nom réel, quel que soit le nom de la copie :
        // une copie nommée transcriber désignerait sinon l'exécutable de l'interface.
        let embedded = application.appendingPathComponent("Contents/MacOS")
            .appendingPathComponent(commandLineExecutableName)
        // Se relancer soi-même bouclerait sans fin, et passer la main à un binaire qui ne
        // trouverait pas davantage ses ressources ne ferait que déplacer le plantage.
        guard embedded.resolvingSymlinksInPath().path != current.resolvingSymlinksInPath().path,
            FileManager.default.isExecutableFile(atPath: embedded.path),
            resourceBundleURL(forExecutable: embedded) != nil
        else { return nil }
        return embedded
    }
}
