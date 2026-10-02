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

    /// Texte anglais et clé de sa traduction.
    ///
    /// L'anglais était écrit deux fois, dans la table et dans l'appel de traduction, et les
    /// clés n'existaient que dans le code qui traduit : un test qui relisait les tables avec
    /// ses propres clés continuait de passer sur des clés que le code n'employait plus.
    struct Text: Sendable, Hashable {
        let key: String
        let english: String

        init(_ key: String, _ english: String) {
            self.key = key
            self.english = english
        }

        var localized: String {
            NSLocalizedString(key, bundle: .module, value: english, comment: "")
        }
    }

    public var id: String { key }
    /// Identifiant stable, utilisable par un programme.
    public let key: String
    /// Hôtes fixes, tels qu'on les écrit dans un pare-feu : ceux du code et ceux vers
    /// lesquels ils redirigent. Vide quand la destination dépend de ce que saisit
    /// l'utilisateur (l'adresse d'un média, l'éditeur d'un outil).
    ///
    /// Les descriptions n'y figurent plus : mêlées aux hôtes, elles s'affichaient en anglais
    /// dans les huit autres langues.
    public let hosts: [String]
    let destinationText: Text
    let triggerText: Text
    let settingText: Text

    /// Destination décrite en anglais, pour la ligne de commande et le serveur MCP.
    public var destination: String { destinationText.english }
    /// Ce qui déclenche la connexion, en anglais : cette phrase sert la ligne de commande
    /// et le serveur MCP, surfaces destinées à des programmes.
    public var trigger: String { triggerText.english }
    /// Réglage qui coupe cette sortie, en anglais, même destination.
    public var setting: String { settingText.english }

    /// Clés de traduction réellement employées, pour que les tests lisent les tables avec
    /// elles.
    var destinationKey: String { destinationText.key }
    var triggerKey: String { triggerText.key }
    var settingKey: String { settingText.key }

    /// Sortie décrite par un tiers : ses textes n'ont pas de traduction et s'affichent en
    /// anglais.
    public init(
        key: String, hosts: [String], destination: String, trigger: String, setting: String
    ) {
        self.init(
            key: key, hosts: hosts,
            destination: Text("network.destination.\(key)", destination),
            trigger: Text("network.trigger.\(key)", trigger),
            setting: Text("network.setting.\(key)", setting))
    }

    init(key: String, hosts: [String], destination: Text, trigger: Text, setting: Text) {
        self.key = key
        self.hosts = hosts
        self.destinationText = destination
        self.triggerText = trigger
        self.settingText = setting
    }

    /// Destination, dans la langue de l'interface.
    public var localizedDestination: String { destinationText.localized }

    /// Ce qui déclenche la connexion, dans la langue de l'interface.
    ///
    /// L'inventaire est la seule surface où l'utilisateur peut vérifier la promesse « rien
    /// ne sort de la machine » : la lui présenter en anglais la rendrait invérifiable pour
    /// huit langues sur neuf, et les chemins de réglages cités ne correspondraient à rien
    /// de ce qu'il voit à l'écran.
    public var localizedTrigger: String { triggerText.localized }

    /// Réglage qui coupe cette sortie, dans la langue de l'interface.
    public var localizedSetting: String { settingText.localized }

    /// Les sorties possibles, dans l'ordre où un utilisateur les rencontre.
    public static let all: [NetworkDisclosure] = [
        NetworkDisclosure(
            key: "models",
            // Les fichiers sont servis par des serveurs de fichiers vers lesquels
            // huggingface.co redirige ; leur nom varie selon la région.
            hosts: ["huggingface.co", "*.hf.co"],
            destination: Text(
                "network.destination.models", "huggingface.co and its download servers (*.hf.co)"),
            // Le téléchargement automatique vaut pour tout ce qui transcrit (traitement d'un
            // fichier, comparaison de modèles, texte en direct) : les moteurs passent tous par
            // le catalogue. La ligne de commande ne le fait que sur demande.
            trigger: Text(
                "network.trigger.models.v2",
                "You download a model: in Settings ▸ Models, when Transcriber offers the models it needs, or with “transcriber models install”. When Allow Model Downloads is on (or with --allow-downloads on the command line), a missing model is also downloaded as soon as a transcription needs it."
            ),
            setting: Text(
                "network.setting.models.v2",
                "Settings ▸ Privacy ▸ Allow Model Downloads turns off the downloads that a transcription starts on its own. A download you start yourself always stays possible."
            )),
        NetworkDisclosure(
            key: "downloader",
            // Mesuré : github.com redirige les fichiers d'une publication vers
            // release-assets.githubusercontent.com ; objects.githubusercontent.com reste
            // l'ancien serveur, encore servi selon les publications.
            hosts: [
                "github.com", "release-assets.githubusercontent.com",
                "objects.githubusercontent.com",
            ],
            destination: Text(
                "network.destination.downloader",
                "github.com and its download servers (release-assets.githubusercontent.com, objects.githubusercontent.com)"
            ),
            // Les boutons ne sont plus énumérés : quatre lancent ce téléchargement selon l'état
            // de l'outil (installer, rechercher une mise à jour, mettre à jour, installer un
            // exemplaire tenu à jour), et la table en taisait la moitié.
            trigger: Text(
                "network.trigger.downloader.v2",
                "You install or update yt-dlp from Transcriber (Settings ▸ Automation or the Import from a URL window), or with “transcriber downloader install”."
            ),
            setting: Text(
                "network.setting.downloader",
                "Never automatic: yt-dlp is downloaded only when you ask for it.")),
        NetworkDisclosure(
            key: "media",
            hosts: [],
            destination: Text(
                "network.destination.media", "The site of the address you paste, contacted by yt-dlp"),
            trigger: Text(
                "network.trigger.media.v2", "You import a media file by its web address."),
            setting: Text(
                "network.setting.download", "Settings ▸ Automation ▸ Allow Import from a URL")),
        NetworkDisclosure(
            key: "analysis",
            hosts: ["api.anthropic.com", "api.openai.com", "127.0.0.1:11434"],
            destination: Text(
                "network.destination.analysis",
                "api.anthropic.com, api.openai.com, a local Ollama server (127.0.0.1:11434), or the address you enter"
            ),
            // Texte et traductions préparés par le lot C4 (C4-core.json) : la déduction des
            // noms des locuteurs passe par le même service que le résumé.
            trigger: Text(
                "network.trigger.analysis.v2",
                "You run a summary, meeting notes, a question or Name from Context (speaker names) while the external analysis service is turned on."
            ),
            setting: Text("network.setting.analysis", "Settings ▸ Analysis ▸ External Service")),
        // L'application n'ouvre elle-même aucune connexion ici : elle lance un outil déjà
        // installé, qui parle à son éditeur avec l'abonnement de l'utilisateur. Le contenu
        // sort quand même de la machine, et le taire au motif que l'appel n'est pas écrit
        // dans notre code rendrait l'inventaire faux là où il compte.
        NetworkDisclosure(
            key: "subscription",
            hosts: [],
            destination: Text(
                "network.destination.subscription",
                "The company behind the tool you chose: Anthropic for Claude Code, OpenAI for Codex CLI"
            ),
            // Texte et traductions préparés par le lot C4 (C4-core.json).
            trigger: Text(
                "network.trigger.subscription.v3",
                "You run an analysis while Claude Code or Codex CLI is the chosen provider. The tool, installed on this Mac, sends the transcript to the company behind it, with the account signed in to it."
            ),
            setting: Text(
                "network.setting.subscription", "Settings ▸ Analysis ▸ External Service")),
        // Sparkle ne vit pas dans le cœur, mais la promesse porte sur l'application entière :
        // le flux des versions et l'archive de mise à jour sont deux sorties de plus.
        NetworkDisclosure(
            key: "updates",
            hosts: [
                "charlie404.github.io", "github.com", "release-assets.githubusercontent.com",
                "objects.githubusercontent.com",
            ],
            destination: Text(
                "network.destination.updates",
                "charlie404.github.io (list of versions), then github.com and its download servers (the update itself)"
            ),
            trigger: Text(
                "network.trigger.updates",
                "Transcriber looks for a new version when you choose Check for Updates, and regularly (once a day by default) if you accepted automatic checks when it asked. A new version is downloaded only when you choose to install it, or automatically if you allowed this in the update window. The request carries no identifier, only the versions of Transcriber and Sparkle."
            ),
            setting: Text("network.setting.updates", "Settings ▸ General ▸ Updates")),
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
