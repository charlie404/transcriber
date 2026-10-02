# Sparkle 2.10.0 embarqué

Cadriciel de mise à jour [Sparkle](https://sparkle-project.org) et trois de ses outils,
copiés sans modification depuis l'archive de distribution officielle de la version 2.10.0.
Le paquet SwiftPM de Sparkle n'est qu'une cible binaire téléchargée (`binaryTarget` avec
`url:` dans son `Package.swift`), et ce téléchargement se bloque sur ce poste comme pour
FluidAudio (voir `CLAUDE.md`) : le cadriciel est donc versionné ici. Rien ne se modifie à la
main dans ce dossier ; une nouvelle version de Sparkle le remplace en entier (dernière
section).

## Contenu

| Chemin | Rôle |
|---|---|
| `Sparkle.framework` | Le cadriciel, universel (arm64 et x86_64), version 2.10.0 (`CFBundleVersion` 2064), macOS 12.0 minimum. |
| `bin/generate_appcast` | Produit le flux, signe les archives et fabrique les deltas. |
| `bin/sign_update` | Signe ou vérifie un fichier à la main. |
| `bin/generate_keys` | Crée la paire de clés EdDSA et range la clé privée dans le trousseau de session. |
| `LICENSE` | Licence de Sparkle et des composants qu'il intègre. |

L'archive `Sparkle-2.10.0.tar.xz` ne contient pas de `Sparkle.xcframework`, seulement
`Sparkle.framework` : le script de fabrication des versions
(`Configurations/make-release-package.sh` au tag 2.10.0) réserve le xcframework au zip
destiné à SwiftPM. Pour une application uniquement macOS, il n'apporterait rien : sa seule
tranche, `macos-arm64_x86_64`, contient un cadriciel au même format. C'est aussi
`Sparkle.framework` que la documentation de Sparkle fait ajouter au projet pour une
intégration manuelle.

Restent dans l'archive, à reprendre au besoin depuis la même adresse : `Symbols/` (77 Mo de
dSYM, que la documentation conseille de conserver pour symboliser un rapport de plantage),
`bin/BinaryDelta` (création manuelle de deltas, que `generate_appcast` fait déjà),
`bin/old_dsa_scripts` (signatures DSA abandonnées), `Sparkle Test App.app`,
`SampleAppcast.xml`, `CHANGELOG` et `INSTALL`.

`LICENSE` reprend le texte de la licence MIT pour Sparkle, puis les licences de bsdiff 4.3 et
de `SUSignatureVerifier.m` (BSD à deux clauses), de sais-lite (texte MIT) et de
l'implémentation Ed25519 d'Orson Peters (zlib). Les deux textes MIT demandent que l'avis de
copyright et de permission figure dans « toutes les copies ou parties substantielles » du
logiciel, ce que le cadriciel compilé est ; les deux licences BSD exigent, pour une
redistribution binaire, de reproduire l'avis de copyright et l'exclusion de garantie dans la
documentation livrée avec le produit ; la licence zlib n'exige son avis que dans les sources et
juge une mention dans la documentation d'un produit appréciée, sans l'imposer. Le texte de
`LICENSE` doit donc figurer dans les mentions de tiers de Transcriber.

Les trois outils de `bin/`, qui ne partent pas dans l'application, embarquent en plus
swift-argument-parser 0.4.4 (version épinglée dans le `Package.resolved` de Sparkle au tag
2.10.0). Sa licence Apache 2.0 porte une « Runtime Library Exception » qui dispense de toute
mention pour un binaire compilé avec elle.

## Provenance et vérifications

La version [2.10.0](https://github.com/sparkle-project/Sparkle/releases/tag/2.10.0),
« Golden Gate Bump », publiée le 13 septembre 2026, est la plus récente au 2 octobre 2026
d'après l'API GitHub (`repos/sparkle-project/Sparkle/releases`), préversions comprises.
Archive : `https://github.com/sparkle-project/Sparkle/releases/download/2.10.0/Sparkle-2.10.0.tar.xz`,
16 319 840 octets.

1. Empreinte. SHA-256 de l'archive :
   `c2bf58aa8387266ac179357b1415d6f2635f044da8be41042af32425dae6da0c`, identique au champ
   `digest` que l'API GitHub publie pour cet asset. Sparkle ne publie ni fichier
   d'empreintes ni signature GPG. L'égalité établit que le fichier reçu est celui que GitHub
   conserve, déposé le 13 septembre 2026 à 22:59:36 UTC par le compte `Sparkle-Bot` et non
   remplacé depuis (`updated_at` suit `created_at` d'une seconde). `xz -t` valide en plus
   les sommes de contrôle internes de l'archive.
2. Recoupement avec le zip SwiftPM de la même version. Son SHA-256,
   `17e28312b8e18ab7cdbbe09a6fb28cc55a5479ec6c371dbc07cdecd2a14fd959`, est celui qu'inscrit
   `Package.swift` au tag 2.10.0 (commit `eef1a539`, auteur `Sparkle-Bot`, non signé). Les
   trois outils de `bin/`, `LICENSE`, `CHANGELOG` et `INSTALL` y sont identiques octet pour
   octet à ceux du tar.xz. Le cadriciel du zip sort d'une compilation distincte
   (`xcodebuild archive` dans `make-xcframework.sh`) : sur 85 fichiers, 79 sont identiques à
   ceux du tar.xz, les six autres sont les cinq binaires Mach-O et le sceau `CodeResources`.
   Les outils se rattachent donc à une empreinte écrite dans l'historique git de Sparkle,
   les binaires du cadriciel seulement à l'empreinte du point 1.
3. Signature de code (`codesign -dv --verbose=4` sur le cadriciel, `Autoupdate`,
   `Updater.app`, `Installer.xpc`, `Downloader.xpc` et les outils). Tout est signé ad hoc
   (`Signature=adhoc`, `TeamIdentifier=not set`), runtime durci activé
   (`flags=0x10002(adhoc,runtime)`), sans horodatage. Il n'existe donc pas d'équipe de
   signature à contrôler, et c'est voulu : `Configurations/ConfigCommon.xcconfig` fixe
   `CODE_SIGN_IDENTITY = -` (ligne 119), et la page « Sandboxing » de la documentation
   indique que les distributions contiennent des services XPC et des outils signés ad hoc
   avec le runtime durci. `codesign --verify --deep --strict` réussit sur chaque élément
   (« valid on disk », « satisfies its Designated Requirement ») : le contenu n'a pas changé
   depuis la signature. Une signature ad hoc ne désigne cependant personne.
   `spctl -a -t exec` rejette `Updater.app` et les outils, `stapler validate` ne trouve aucun
   ticket : c'est le résultat attendu pour du code ad hoc non notarisé.
4. Fabrication. Le workflow `create-draft-release.yml` (GitHub Actions, image `macos-26`,
   Xcode 26.6) lance `make release` puis dépose les deux archives. L'`Info.plist` du
   cadriciel porte `DTXcode = 2660` et `DTXcodeBuild = 17F113`, cohérents avec ce Xcode.
   Aucune attestation de provenance GitHub n'existe pour cette empreinte
   (`gh attestation verify` et l'API `attestations` répondent 404).
5. Copie dans le dépôt. Copie par `ditto`, qui conserve liens symboliques et droits ;
   `diff -r` entre l'archive extraite et `Sparkle.framework/Versions/B` ne trouve aucune
   différence. Un aller-retour par git (commit puis clone) laisse le cadriciel valide, avec
   le même CDHash.

La confiance repose donc sur le compte GitHub du projet Sparkle et sur HTTPS, pas sur une
signature d'éditeur. Le cadriciel et ses exécutables internes reçoivent de toute façon la
signature Developer ID de Transcriber avant distribution (section « Signature pour la
distribution »).

Pour revérifier la copie :

```sh
cd Vendor/Sparkle
shasum -a 256 -c <<'EOF'
389a4e4e9a32f059775b13a06e25a591445ba229d2838d26dd3e7c0c45127cfe  LICENSE
59e48e8432433cf4358519027e67e2c66a7348e0fe415f75f67b3b2372c13844  bin/generate_appcast
c37679f98d9121981cf7b2d18592fdc8b44931bffa604acf10c9e11791b6222e  bin/generate_keys
43c249771bafc3aa581228abae00731a012d324691b8292860896635050be76b  bin/sign_update
EOF
codesign --verify --deep --strict Sparkle.framework
codesign -dvvv Sparkle.framework 2>&1 | grep '^CDHash='
```

La dernière ligne doit afficher `CDHash=c208226a64d7b0abf24e6f7b5ffa5c490a9a252a`. Le sceau
du cadriciel enregistre le CDHash de chacun de ses exécutables internes (`Autoupdate`
`e85173b8…`, `Updater.app` `c68dddaa…`, `Installer.xpc` `7613485d…`, `Downloader.xpc`
`aab5921b…`) : cette seule valeur couvre donc tout le cadriciel.

## Intégration avec XcodeGen

Sparkle ne concerne que la cible `Transcriber`. Ni le cœur ni la commande `transcriber` ne
s'en servent : embarquée dans le bundle, la commande est remplacée avec lui. Les réglages
ci-dessous ont été essayés sur un projet témoin généré par XcodeGen 2.45.4 et compilé avec
Xcode 27.0, avec les options de signature de `project.yml`.

### Dépendance

```yaml
targets:
  Transcriber:
    dependencies:
      - package: TranscriberCore
        product: TranscriberCore
      - framework: Vendor/Sparkle/Sparkle.framework
        embed: true
        codeSign: true
```

`embed` vaut déjà `true` par défaut pour une cible application, `codeSign` et
`removeHeaders` aussi (`Docs/ProjectSpec.md` de XcodeGen) ; les écrire rend l'intention
lisible. XcodeGen ajoute de lui-même `"Vendor/Sparkle"` à `FRAMEWORK_SEARCH_PATHS`, et
`LD_RUNPATH_SEARCH_PATHS` contient déjà `@executable_path/../Frameworks` : aucun réglage de
compilation à écrire. Dans le projet témoin, la phase « Embed Frameworks » copie le
cadriciel dans `Contents/Frameworks` avec `CodeSignOnCopy` et `RemoveHeadersOnCopy`, liens
symboliques conservés ; `import Sparkle` compile en Swift 6 avec la concurrence stricte
`complete`, et l'exécutable se lie à `@rpath/Sparkle.framework/Versions/B/Sparkle`.

Pas de `--deep` dans `OTHER_CODE_SIGN_FLAGS` : la documentation de Sparkle le déconseille,
ses exécutables internes n'ayant pas tous les mêmes besoins de signature.

### Info.plist

Dans `info.properties` de la cible :

```yaml
    info:
      properties:
        SUFeedURL: https://charlie404.github.io/transcriber-releases/appcast.xml
```

`SUPublicEDKey` s'ajoute à côté, avec la chaîne base64 qu'affiche `generate_keys`. Cette clé
n'existe pas encore (voir « Clés EdDSA ») ; sans elle, `generate_appcast` ne signe rien. La 1.0
doit déjà la porter : sans clé, Sparkle démarre quand même (flux en HTTPS, application signée),
mais ne vérifie les mises à jour que par la signature Apple et consigne que ce mode est
déprécié (`checkIfConfiguredProperly…` dans `SPUUpdater.m`) ; et `generate_appcast` ne
fabriquera jamais de delta depuis une version sans clé (`Appcast.swift`).

L'adresse du flux et celles des archives sont en HTTPS, ce qu'exige App Transport Security
(page « App Transport Security ») : aucune exception à déclarer.

`SUEnableAutomaticChecks` reste absent. D'après la page « Customizing Sparkle », sans cette
clé la recherche automatique est désactivée au départ et Sparkle demande à l'utilisateur, au
deuxième lancement, s'il l'autorise ; `YES` l'activerait et `NO` la couperait, l'un comme
l'autre sans poser la question. Depuis Sparkle 2.4, la même demande propose aussi le
téléchargement automatique, dont l'état initial suit `SUAutomaticallyUpdate` (`NO` par
défaut).

Aucune autre clé n'est nécessaire. `SUEnableInstallerLauncherService` et
`SUEnableDownloaderService` servent aux applications en bac à sable, et la documentation
demande de ne pas les toucher dans une application qui n'y est pas. `SUEnableSystemProfiling`
reste absent (`NO` par défaut) : activé, il ajouterait chaque semaine à l'adresse du flux le
modèle du Mac, la version de macOS, le processeur, la mémoire et la langue (page « System
Profiling »).

Sparkle compare `CFBundleVersion`, alimenté par `CURRENT_PROJECT_VERSION` : cette valeur doit
augmenter à chaque version publiée, `MARKETING_VERSION` restant le numéro affiché.

Deux réglages de sécurité restent à trancher avant la 1.0. `SUVerifyUpdateBeforeExtraction`
(Sparkle 2.7.3 et suivants) vérifie la signature EdDSA de l'archive avant de l'extraire.
`SURequireSignedFeed` (2.9 et suivants, exige le précédent) fait aussi signer le flux et les
notes de version, ce que `generate_appcast` fait alors de lui-même. La documentation les
réserve à qui ne risque pas de perdre sa clé privée : avec le premier, changer de clé n'est
plus possible qu'en publiant une image disque signée Developer ID ; avec le second, un flux
mal signé n'est réaccepté qu'après 20 jours (`SUSignedFeedFailureExpirationInterval`), et
sans ses notes de version. La page « Publishing an update » rappelle qu'un réglage récent ne
s'adopte que si tous les utilisateurs ont un Sparkle qui le comprend : à la 1.0, tous auront
la version 2.10.0.

### Services XPC et entitlements

L'application n'est pas en bac à sable (`com.apple.security.app-sandbox` à `false` dans
`Transcriber.entitlements`). `Installer.xpc` et `Downloader.xpc`, logés dans le cadriciel, ne
servent qu'en bac à sable et ne s'activent qu'avec les deux clés `SUEnable…Service`
ci-dessus : ils restent inertes. L'exception temporaire `mach-lookup` que décrit la
documentation ne vise elle aussi que le bac à sable : aucun entitlement à ajouter.

La documentation autorise à retirer ces deux services pour gagner de la place (408 Ko ici),
par une phase de script lancée seulement à l'archivage et suivie d'une re-signature du
cadriciel. Ils restent en place : `project.yml` active `ENABLE_USER_SCRIPT_SANDBOXING`, sous
lequel un script ne modifie le bundle qu'en déclarant chacune de ses sorties, et la
re-signature ajouterait une étape de plus à tenir juste pour ce gain.

### Code

Exemple SwiftUI de la page « Setting up Sparkle programmatically », annoté pour Swift 6 ; il
compile sans avertissement en concurrence stricte dans le projet témoin.

```swift
import SwiftUI
import Sparkle

@MainActor
final class CheckForUpdatesViewModel: ObservableObject {
    @Published var canCheckForUpdates = false

    init(updater: SPUUpdater) {
        updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
    }
}

struct CheckForUpdatesView: View {
    @ObservedObject private var model: CheckForUpdatesViewModel
    private let updater: SPUUpdater

    init(updater: SPUUpdater) {
        self.updater = updater
        self.model = CheckForUpdatesViewModel(updater: updater)
    }

    var body: some View {
        Button("Check for Updates…", action: updater.checkForUpdates)
            .disabled(!model.canCheckForUpdates)
    }
}
```

L'application garde un `SPUStandardUpdaterController(startingUpdater: true,
updaterDelegate: nil, userDriverDelegate: nil)` aussi longtemps qu'elle tourne, et place
`CheckForUpdatesView(updater: updaterController.updater)` dans
`CommandGroup(after: .appInfo)`. Les réglages de l'utilisateur passent par
`updater.automaticallyChecksForUpdates` et `updater.automaticallyDownloadsUpdates`, que
Sparkle conserve lui-même dans les préférences de l'application : la page « Adding a Settings
UI » demande de ne les écrire qu'en réponse à un geste de l'utilisateur, et de ne pas les
doubler par des préférences à soi.

En Debug, mieux vaut créer le contrôleur avec `startingUpdater: false`.
`Scripts/install_app.sh` installe par défaut une compilation Debug dans `/Applications` :
démarré, Sparkle y poserait sa question au deuxième lancement et comparerait la version de
développement au flux public, dont il pourrait proposer d'installer la version par-dessus.
Les essais de mise à jour se font alors avec `Scripts/install_app.sh Release`.

Pour installer, Sparkle fait quitter l'application, ce qui passe par
`applicationShouldTerminate` : pendant un enregistrement, `TranscriberApp` referme d'abord la
capture, puis quitte. Rien ne se perd, mais l'enregistrement s'arrête. Pour attendre la fin de
la capture avant la relance, `SPUUpdaterDelegate` déclare
`updater(_:shouldPostponeRelaunchForUpdate:untilInvokingBlock:)`. Son en-tête précise aussi,
pour `updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:)`, que depuis Sparkle 2.3
le bloc d'installation peut être rappelé si l'application annule la fermeture.

Sparkle affiche ses fenêtres avec ses propres traductions. Sur une sonde localisée dans les
neuf langues de Transcriber, Foundation retient pour Sparkle la langue de l'application dans
les neuf cas (`zh_CN.lproj` pour `zh-Hans`, `Base.lproj` pour l'anglais), y compris quand le
choix vient de `AppleLanguages`, la préférence qu'écrit le sélecteur de langue des réglages.

## Signature pour la distribution

Dans le projet témoin, après `xcodebuild build`, le cadriciel embarqué porte l'identité du
projet (équipe 7WQ87W86NJ), mais `Autoupdate`, `Updater.app`, `Installer.xpc` et
`Downloader.xpc` restent ad hoc. La page « Sandboxing » le décrit : « Code Sign on Copy »
re-signe le cadriciel, pas ses services ni ses outils internes. `codesign --verify --deep
--strict` accepte ce bundle, et `Scripts/install_app.sh` aussi : il sert au développement,
pas à la distribution. Apple ne notarise que du code signé avec un certificat
Developer ID, runtime durci activé et horodatage sécurisé ; tout autre certificat, « Apple
Distribution » compris, fait échouer la notarisation (« Resolving common notarization
issues »). Il faut donc un certificat « Developer ID Application » de l'équipe 7WQ87W86NJ dès
la 1.0.

Deux façons d'obtenir un bundle distribuable.

La première, que recommande Sparkle (« Distributing your App »), est d'archiver puis
d'exporter. L'export re-signe tout, exécutables de Sparkle compris : dans le projet témoin, un
export en méthode `debugging`, la seule possible sans certificat Developer ID, a signé les
quatre exécutables internes avec l'équipe, runtime durci conservé. Apple indique que Xcode
ajoute l'horodatage sécurisé à l'archivage et à l'export.

```sh
xcodebuild -project Transcriber.xcodeproj -scheme Transcriber -configuration Release \
    -archivePath build/Transcriber.xcarchive archive
xcodebuild -exportArchive -archivePath build/Transcriber.xcarchive \
    -exportPath build/export -exportOptionsPlist ExportOptions.plist
```

Le fichier `ExportOptions.plist`, à créer, porte `method` = `developer-id`, `signingStyle` =
`manual`, `signingCertificate` = `Developer ID Application` et `teamID` = `7WQ87W86NJ` (clés
et valeurs listées par `xcodebuild -help`).

La seconde est de signer à la main, de l'intérieur vers l'extérieur, avec les commandes de la
page « Sandboxing » complétées de `--timestamp` : sans cette option, `man codesign` prévient
qu'un comportement par défaut propre au système s'applique, qui peut horodater certaines
signatures et pas d'autres.

```sh
# Nom partiel accepté tant qu'il ne désigne qu'un certificat du trousseau (man codesign).
ID="Developer ID Application"
# Même recherche du produit que Scripts/install_app.sh : il vit dans DerivedData.
APP="$(xcodebuild -project Transcriber.xcodeproj -scheme Transcriber -configuration Release \
    -showBuildSettings 2>/dev/null | awk -F' = ' '/ BUILT_PRODUCTS_DIR/ {print $2; exit}')/Transcriber.app"
F="$APP/Contents/Frameworks/Sparkle.framework"
codesign -f -s "$ID" -o runtime --timestamp "$F/Versions/B/XPCServices/Installer.xpc"
codesign -f -s "$ID" -o runtime --timestamp --preserve-metadata=entitlements "$F/Versions/B/XPCServices/Downloader.xpc"
codesign -f -s "$ID" -o runtime --timestamp "$F/Versions/B/Autoupdate"
codesign -f -s "$ID" -o runtime --timestamp "$F/Versions/B/Updater.app"
codesign -f -s "$ID" -o runtime --timestamp "$F"
# Les autres exécutables embarqués (ffmpeg, ffprobe, commande transcriber) se signent ici.
# L'application vient en dernier : son sceau enregistre l'identité de chaque code imbriqué.
codesign -f -s "$ID" -o runtime --timestamp --entitlements Transcriber/Transcriber.entitlements "$APP"
codesign -vvv --deep --strict "$APP"
```

Cette suite a été rejouée sur le projet témoin avec l'identité « Apple Development » à la
place de Developer ID : chaque exécutable porte ensuite l'équipe, le runtime durci et un
horodatage, et la vérification finale passe. Apple indique que `--strict` aligne la
vérification sur ce qu'exige la notarisation.

## Publier une version

Ce qui suit applique la documentation de Sparkle (« Documentation », « Publishing an
update », « Delta Updates ») à l'hébergement retenu : le flux sur GitHub Pages, les archives
sur les releases GitHub de `charlie404/transcriber-releases`. Les comportements de
`generate_appcast` décrits ici ont été lus dans son code source au tag 2.10.0 et rejoués sur
des archives factices.

### Clés EdDSA (une fois)

```sh
Vendor/Sparkle/bin/generate_keys
```

L'outil crée une paire de clés, range la clé privée dans le trousseau de session (élément
« Private key for signing Sparkle updates ») et affiche la clé publique à recopier dans
`SUPublicEDKey`. Une seule clé suffit, quel que soit le nombre d'applications. Si le
trousseau contient déjà une clé Sparkle sous le compte par défaut (`ed25519`), créée par
exemple pour une autre application, l'outil l'affiche au lieu d'en créer une. Pour une clé
propre à Noobgang, ajouter `--account noobgang` ici et à chaque appel de `generate_appcast`
et de `sign_update` : l'aide de l'outil recommande un compte par organisation.
`generate_keys -p` réaffiche la clé publique.

La clé privée se sauvegarde hors du dépôt et hors de ce Mac : `generate_keys -x fichier`
l'exporte, `generate_keys -f fichier` la réimporte sur une autre machine, et le fichier
exporté vaut la clé elle-même. Perdue, elle ne se remplace que par rotation : Sparkle accepte
qu'une mise à jour change le certificat de signature ou la clé EdDSA, jamais les deux à la
fois (« Rotating signing keys »).

### Hébergement (une fois)

Le dépôt public `charlie404/transcriber-releases` sert le flux depuis sa branche `main` :
Settings ▸ Pages, « Build and deployment », source « Deploy from a branch », branche `main`,
dossier `/(root)`. C'est ce qui donne l'adresse de `SUFeedURL`. À la racine, un fichier vide
`.nojekyll` : servi depuis une branche, Pages passe sinon les fichiers par Jekyll, qui
convertit les `.md` en `.html` (documentation GitHub, « Creating a GitHub Pages site ») et
casserait les liens vers des notes de version en Markdown.

Les archives ne vont pas dans ce dépôt mais dans ses releases : GitHub y accepte des fichiers
de moins de 2 Gio, sans limite de taille totale ni de bande passante, alors qu'un site Pages
publié est limité à 1 Go, avec une bande passante indicative de 100 Go par mois.

Un dossier local, conservé d'une version à l'autre et jamais versionné, garde les archives
déjà publiées : `generate_appcast` en a besoin pour fabriquer les deltas.

### À chaque version

```sh
VERSION=1.0.1                    # MARKETING_VERSION
BUILD=2                          # CURRENT_PROJECT_VERSION, toujours croissant
UPDATES=~/Releases/Transcriber   # dossier local des archives publiées
PAGES=~/dev/transcriber-releases # clone du dépôt servi par Pages
```

1. Monter `MARKETING_VERSION` et `CURRENT_PROJECT_VERSION` dans `project.yml`, puis
   `xcodegen generate`.
2. Produire l'application signée Developer ID (section précédente) ; l'export la dépose dans
   `build/export/`.
3. Construire l'image disque, APFS compressée en lzfse comme le conseille la documentation,
   avec l'application seule et un lien vers `/Applications`. Tout se passe dans `build/`, que
   `.gitignore` exclut : l'image ne peut pas finir dans un commit.

   ```sh
   rm -rf build/dmg && mkdir -p build/dmg
   ditto build/export/Transcriber.app build/dmg/Transcriber.app
   ln -s /Applications build/dmg/Applications
   hdiutil create -ov -volname Transcriber -srcfolder build/dmg -fs APFS -format ULFO "build/Transcriber-$VERSION.dmg"
   ```

   `generate_appcast` refuse une archive qui contient plus d'un bundle (« Too many
   bundles ») : rien d'autre que l'application et le lien. Le nom de fichier, sans espace,
   est repris tel quel dans l'adresse du flux et doit rester celui de l'asset publié.
4. Signer l'image, la notariser, agrafer le ticket :

   ```sh
   codesign -s "Developer ID Application" --timestamp "build/Transcriber-$VERSION.dmg"
   xcrun notarytool submit "build/Transcriber-$VERSION.dmg" --keychain-profile transcriber-notary --wait
   xcrun stapler staple "build/Transcriber-$VERSION.dmg"
   ```

   Le profil `transcriber-notary` se crée une fois avec
   `xcrun notarytool store-credentials transcriber-notary`, qui demande les valeurs absentes de
   la ligne de commande : identifiant Apple, équipe 7WQ87W86NJ, mot de passe d'application
   (`xcrun notarytool store-credentials --help`). L'ordre compte :
   `stapler` attache le ticket à l'image elle-même, et la signature EdDSA porte sur les
   octets de l'archive. Agrafer après `generate_appcast` rendrait fausse la signature
   inscrite dans le flux.
5. Déposer l'image dans `$UPDATES` (`mv "build/Transcriber-$VERSION.dmg" "$UPDATES/"`) avec ses
   notes de version, `Transcriber-$VERSION.md` (même nom de base que l'archive ; pour des notes
   traduites, voir « Notes de version »), puis :

   ```sh
   Vendor/Sparkle/bin/generate_appcast \
       --download-url-prefix "https://github.com/charlie404/transcriber-releases/releases/download/v$VERSION/" \
       --maximum-versions 1 \
       --embed-release-notes \
       --link https://github.com/charlie404/transcriber-releases/releases \
       -o "$PAGES/appcast.xml" \
       "$UPDATES"
   ```

   `--maximum-versions 1` est nécessaire avec un tag par version. Le préfixe s'applique à
   toutes les archives présentes dans le dossier, et `generate_appcast` réécrit l'adresse de
   chaque entrée qu'il garde et dont il trouve l'archive. Avec la valeur par défaut (trois
   versions gardées), l'entrée 1.0 pointerait vers
   `…/releases/download/v1.0.1/Transcriber-1.0.dmg`, qui n'existe pas puisque la 1.0 est
   publiée sous son propre tag ; l'essai sur archives factices l'a montré. Avec une seule
   version gardée, le flux ne contient que la dernière, dont l'archive et les deltas sont
   publiés sous le tag courant. Les archives qui servent de source à un delta restent dans
   `$UPDATES`, les autres partent dans `$UPDATES/old_updates/`. Si une future version relève
   `LSMinimumSystemVersion`, le flux gardera la dernière version de chaque palier : relire
   alors l'adresse de l'entrée ancienne, qui aura pris le préfixe du nouveau tag.

   `generate_appcast` signe l'archive et les deltas avec la clé du trousseau, et déduit de
   l'application `sparkle:minimumSystemVersion` (de `LSMinimumSystemVersion`) et
   `sparkle:hardwareRequirements` à `arm64` : il n'examine que l'exécutable principal, sans
   tranche Intel, et Sparkle.framework, universel, n'y change rien (constaté sur une image
   témoin qui l'embarque).
6. Vérifier la signature avant toute publication :

   ```sh
   SIG=$(xmllint --xpath 'string(//item[1]/enclosure/@*[local-name()="edSignature"])' "$PAGES/appcast.xml")
   Vendor/Sparkle/bin/sign_update --verify "$UPDATES/Transcriber-$VERSION.dmg" "$SIG"
   ```

   Une signature vide veut dire que `generate_appcast` n'a pas signé : quand `SUPublicEDKey`
   ne correspond pas à la clé du trousseau, il se contente d'un avertissement et laisse
   l'entrée sans signature.
7. Publier les fichiers, puis le flux, dans cet ordre, pour que le flux ne désigne jamais un
   fichier absent :

   ```sh
   gh release create "v$VERSION" "$UPDATES/Transcriber-$VERSION.dmg" "$UPDATES"/Transcriber"$BUILD"-*.delta \
       --repo charlie404/transcriber-releases --title "Transcriber $VERSION" \
       --notes-file "$UPDATES/Transcriber-$VERSION.md"
   grep -o 'url="[^"]*"' "$PAGES/appcast.xml" | cut -d'"' -f2 | while read -r u; do
       curl -sfIL -o /dev/null "$u" && echo "ok      $u" || echo "ABSENT  $u"
   done
   git -C "$PAGES" add appcast.xml
   git -C "$PAGES" commit -m "Transcriber $VERSION"
   git -C "$PAGES" push
   ```

   Sans delta, retirer le motif `*.delta` de la première commande, sans quoi elle échoue (zsh
   refuse un motif sans correspondance, bash le transmet tel quel à `gh`). C'est le cas de la
   1.0, d'un delta écarté parce qu'il dépassait les 7/8 de l'archive, et de tout delta depuis
   une version publiée sans `SUPublicEDKey` (section « Deltas »).

### Deltas

`generate_appcast` fabrique un delta depuis chacune des versions précédentes présentes dans
`$UPDATES` (cinq au plus, `--maximum-deltas`), nommé
`Transcriber<build>-<build précédent>.delta`, et l'écrit à côté des archives. Son adresse
dans le flux se construit à partir de celle de l'archive, donc sous le même tag. L'outil
choisit le format seul (le format 4, que comprend Sparkle 2.7 et suivants), écarte un delta
qui dépasse les 7/8 de l'archive complète, et n'en fait aucun depuis une version sans
`SUPublicEDKey`. Côté client, un delta qui ne s'applique pas fait retomber Sparkle sur
l'archive complète.

Les deltas refusent les attributs étendus porteurs de signature : seuls les binaires Mach-O
et les bundles qui en contiennent doivent être signés, ce qui est le cas de `ffmpeg`, de
`ffprobe` et de la commande `transcriber`. Un script signé individuellement porterait sa
signature dans un attribut étendu. L'exécutable de Sparkle doit garder les droits `0755`.

### Notes de version

Un fichier `Transcriber-$VERSION.md` posé à côté de l'archive est incorporé au flux par
`--embed-release-notes`, dans `<description sparkle:format="markdown">` ; le Markdown demande
Sparkle 2.9 et macOS 12, acquis ici. Ces notes-là sont dans une seule langue.

Des notes traduites ne se combinent pas avec ce fichier incorporé. `generate_appcast` relie
chaque variante (`Transcriber-$VERSION.fr.md`, `.de.md`…) par
`<sparkle:releaseNotesLink xml:lang="…">`, et chez l'utilisateur un lien passe avant la
description incorporée (`SUUpdateAlert.m` n'affiche la description qu'en l'absence de lien).
Or Sparkle ne départage les liens par langue que s'il y en a plusieurs (`bestNodeInNodes` dans
`SUAppcast.m`) : un seul `Transcriber-$VERSION.fr.md` serait montré à tous les utilisateurs,
quelle que soit leur langue. Entre plusieurs liens, il prend celui qui correspond à la langue de
l'application (`+[NSBundle preferredLocalizationsFromArray:]`), sinon l'anglais s'il figure dans
la liste, sinon le premier de la liste. Mesuré sur une application témoin localisée dans les
neuf langues de Transcriber, région de développement `en` : avec les neuf variantes, chacun
reçoit la sienne (`zh` pour zh-Hans, `pt` pour pt-BR) et un système en russe reçoit l'anglais ;
avec seulement `de` et `fr`, un utilisateur anglais, japonais ou chinois reçoit l'allemand. Des
notes traduites se publient donc toutes en variantes, anglais compris
(`Transcriber-$VERSION.en.md`), sans `Transcriber-$VERSION.md` ; à l'étape 7, `--notes-file`
prend alors la variante anglaise.

Les suffixes sont les codes de `Locale.isoLanguageCodes` que parcourt `generate_appcast` :
`pt` et `zh`, pas `pt-BR` ni `zh-Hans`. L'adresse des variantes est relative à `SUFeedURL`
(faute de `--release-notes-url-prefix`) : elles se copient donc dans `$PAGES`, à côté de
`appcast.xml`, d'où le `.nojekyll`. Avec `SURequireSignedFeed`, `generate_appcast` signe aussi
ces fichiers et peut y ajouter un avertissement : les copier après son passage.

### Tester

La documentation part d'une version plus ancienne de l'application : installer la version
précédente, la lancer deux fois (la question d'autorisation vient au deuxième lancement),
puis « Rechercher les mises à jour… ». `defaults delete com.boldhouse.transcriber
SULastCheckTime` déclenche la vérification automatique au lancement suivant. Sparkle
consigne son déroulement dans Console.app. Un delta ne se teste qu'entre deux vraies versions
publiées : Sparkle l'écarte si l'application installée ne correspond pas à sa somme de
contrôle.

## Ce que Sparkle envoie et écrit

La promesse « rien ne sort de la machine » de `CLAUDE.md` doit compter cette sortie réseau,
et l'inventaire `Support/NetworkDisclosure.swift` la déclarer.

Réseau : une requête GET vers `charlie404.github.io` pour lire le flux (et les notes de
version quand elles sont reliées plutôt qu'incorporées), une fois par jour par défaut (`SUScheduledCheckInterval`, 86 400 secondes) si l'utilisateur a accepté la
vérification automatique, ou quand il la demande ; puis, pour une mise à jour acceptée, le
téléchargement depuis `github.com`, qui redirige vers `release-assets.githubusercontent.com`.
L'en-tête `User-Agent` vaut `Transcriber/<CFBundleShortVersionString> Sparkle/2.10.0`
(`SPUUserAgent+Private.m` et `SUHost.m`). Aucun profil système ne part tant que
`SUEnableSystemProfiling` est absent. GitHub voit l'adresse IP, comme tout serveur.

Disque : Sparkle télécharge et prépare les mises à jour dans
`~/Library/Caches/com.boldhouse.transcriber/org.sparkle-project.Sparkle/`
(`SPULocalCacheDirectory.m`, éléments supprimés au bout de dix jours), hors de l'espace de
travail, et range son état (`SUEnableAutomaticChecks`, `SULastCheckTime`,
`SUHasLaunchedBefore`, `SUUpdateGroupIdentifier`…) dans les préférences de l'application.
L'invariant « rien n'est écrit hors de l'espace de travail » doit mentionner cette exception.

## Mettre à jour Sparkle

1. Relever la dernière version stable (`gh api repos/sparkle-project/Sparkle/releases/latest`)
   et lire son `CHANGELOG`, en particulier la version minimale de macOS.
2. Télécharger `Sparkle-<version>.tar.xz`, comparer son SHA-256 au `digest` de l'API, puis
   l'extraire.
3. Refaire les contrôles de « Provenance et vérifications » : signature, recoupement avec le
   zip SwiftPM et son `Package.swift`.
4. Remplacer `Sparkle.framework`, les trois outils et `LICENSE` par `ditto`, mettre à jour ce
   fichier (version, empreintes, CDHash), régénérer le projet et vérifier qu'une mise à jour
   s'installe depuis la version précédente.
