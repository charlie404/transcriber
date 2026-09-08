import Foundation

/// Inventaire des sorties réseau que l'application peut ouvrir, et de ce qui les coupe.
///
/// La promesse du produit est que rien ne sort de la machine sans demande explicite. Elle
/// ne vaut que si l'utilisateur peut vérifier : jusqu'ici, l'onglet Confidentialité
/// affirmait une seule sortie possible alors que le code en ouvre quatre, ce qui rendait
/// la promesse fausse à la lettre tout en restant vraie dans l'esprit.
///
/// Cette table est la source unique de l'affichage, de l'aide et de la ligne de commande.
/// Un test la compare aux adresses réellement écrites dans le cœur, pour qu'elle ne puisse
/// pas se démoder en silence.
public struct NetworkDisclosure: Sendable, Hashable, Identifiable {

    public var id: String { key }
    /// Identifiant stable, utilisable par un programme.
    public let key: String
    /// Hôtes joignables, tels qu'ils apparaissent dans le code.
    public let hosts: [String]
    /// Ce qui déclenche la connexion, en anglais : cette phrase sert la ligne de commande
    /// et le serveur MCP, surfaces destinées à des programmes.
    public let trigger: String
    /// Réglage qui coupe cette sortie, en anglais, même destination.
    public let setting: String

    public init(key: String, hosts: [String], trigger: String, setting: String) {
        self.key = key
        self.hosts = hosts
        self.trigger = trigger
        self.setting = setting
    }

    /// Ce qui déclenche la connexion, dans la langue de l'interface.
    ///
    /// L'inventaire est la seule surface où l'utilisateur peut vérifier la promesse « rien
    /// ne sort de la machine » : la lui présenter en anglais la rendrait invérifiable pour
    /// huit langues sur neuf, et les chemins de réglages cités ne correspondraient à rien
    /// de ce qu'il voit à l'écran.
    public var localizedTrigger: String {
        switch key {
        case "models":
            return NSLocalizedString(
                "network.trigger.models", bundle: .module,
                value: "You start a model download in Settings ▸ Models.", comment: "")
        case "downloader":
            return NSLocalizedString(
                "network.trigger.downloader", bundle: .module,
                value: "You install or update the yt-dlp downloader from the app.", comment: "")
        case "media":
            return NSLocalizedString(
                "network.trigger.media", bundle: .module,
                value: "You import a media file by its address; yt-dlp contacts that site.",
                comment: "")
        case "subscription":
            return NSLocalizedString(
                "network.trigger.subscription", bundle: .module,
                value:
                    "You run an analysis with a subscription tool as the provider; that tool, installed on this Mac, sends the transcript to its editor.",
                comment: "")
        default:
            return NSLocalizedString(
                "network.trigger.analysis", bundle: .module,
                value:
                    "You run a summary, meeting notes or a question while the external analysis service is turned on.",
                comment: "")
        }
    }

    /// Réglage qui coupe cette sortie, dans la langue de l'interface.
    public var localizedSetting: String {
        switch key {
        case "models":
            return NSLocalizedString(
                "network.setting.models", bundle: .module,
                value: "Settings ▸ Privacy ▸ Allow Model Downloads", comment: "")
        case "downloader", "media":
            return NSLocalizedString(
                "network.setting.download", bundle: .module,
                value: "Settings ▸ Automation ▸ Allow Import from a URL", comment: "")
        case "subscription":
            return NSLocalizedString(
                "network.setting.subscription", bundle: .module,
                value: "Settings ▸ Analysis ▸ External Service", comment: "")
        default:
            return NSLocalizedString(
                "network.setting.analysis", bundle: .module,
                value: "Settings ▸ Analysis ▸ External Service", comment: "")
        }
    }

    /// Les cinq sorties possibles, dans l'ordre où un utilisateur les rencontre.
    public static let all: [NetworkDisclosure] = [
        NetworkDisclosure(
            key: "models",
            hosts: ["huggingface.co"],
            trigger: "You start a model download in Settings ▸ Models.",
            setting: "Settings ▸ Privacy ▸ Allow Model Downloads"),
        NetworkDisclosure(
            key: "downloader",
            hosts: ["github.com", "objects.githubusercontent.com"],
            trigger: "You install or update the yt-dlp downloader from the app.",
            setting: "Settings ▸ Automation ▸ Allow Import from a URL"),
        NetworkDisclosure(
            key: "media",
            hosts: ["the address you paste"],
            trigger: "You import a media file by its address; yt-dlp contacts that site.",
            setting: "Settings ▸ Automation ▸ Allow Import from a URL"),
        NetworkDisclosure(
            key: "analysis",
            hosts: ["api.anthropic.com", "api.openai.com", "127.0.0.1:11434", "the endpoint you enter"],
            trigger:
                "You run a summary, meeting notes or a question while the external analysis service is turned on.",
            setting: "Settings ▸ Analysis ▸ External Service"),
        // L'application n'ouvre elle-même aucune connexion ici : elle lance un outil déjà
        // installé, qui parle à son éditeur avec l'abonnement de l'utilisateur. Le contenu
        // sort quand même de la machine, et le taire au motif que l'appel n'est pas écrit
        // dans notre code rendrait l'inventaire faux là où il compte.
        NetworkDisclosure(
            key: "subscription",
            hosts: ["the editor of the tool you chose (Claude Code, Codex CLI)"],
            trigger:
                "You run an analysis while a subscription command line tool is the chosen provider; that tool sends the transcript to its editor.",
            setting: "Settings ▸ Analysis ▸ External Service"),
    ]

    /// Vrai quand la sortie quitte réellement la machine.
    ///
    /// Un service d'analyse pointé sur `127.0.0.1` (Ollama) ouvre une connexion, mais rien
    /// ne sort du Mac : le dire évite d'inquiéter à tort, et de banaliser l'avertissement
    /// qui compte, celui des services distants.
    public static func leavesTheMachine(endpoint: String) -> Bool {
        let host = URL(string: endpoint)?.host ?? endpoint
        let local: Set<String> = ["127.0.0.1", "localhost", "::1", "0.0.0.0"]
        return !local.contains(host)
    }
}
