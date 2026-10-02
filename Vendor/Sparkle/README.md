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
n'existe pas encore (RELEASING.md, « Clés EdDSA de Sparkle ») ; sans elle, `generate_appcast` ne signe rien. La 1.0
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

Deux réglages de sécurité restent absents de la 1.0, valeur par défaut de Sparkle. `SUVerifyUpdateBeforeExtraction`
(Sparkle 2.7.3 et suivants) vérifie la signature EdDSA de l'archive avant de l'extraire.
`SURequireSignedFeed` (2.9 et suivants, exige le précédent) fait aussi signer le flux et les
notes de version, ce que `generate_appcast` fait alors de lui-même. La documentation les
réserve à qui ne risque pas de perdre sa clé privée : avec le premier, changer de clé n'est
plus possible qu'en publiant une image disque signée Developer ID ; avec le second, un flux
mal signé n'est réaccepté qu'après 20 jours (`SUSignedFeedFailureExpirationInterval`), et
sans ses notes de version. La page « Publishing an update » rappelle qu'un réglage récent ne
s'adopte que si tous les utilisateurs ont un Sparkle qui le comprend : à la 1.0, tous auront
la version 2.10.0. Les activer est donc possible dans une version ultérieure, une fois la clé
privée sauvegardée hors du Mac (`generate_keys -x`) ; le DMG sert déjà d'archive de mise à jour,
ce que le premier réglage exige pour un changement de clé.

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

### Dans l'application

`Transcriber/App/UpdaterController.swift` garde un `SPUStandardUpdaterController` toute la vie
de l'application (`TranscriberApp` le crée au lancement) et ne démarre l'updater que dans une
compilation Release : `Scripts/install_app.sh` installe par défaut une compilation Debug dans
`/Applications`, où Sparkle comparerait la version de développement au flux public et
proposerait d'installer la version publiée par-dessus. Les essais de mise à jour se font donc
avec `Scripts/install_app.sh Release` ou avec le DMG de `Scripts/release.sh --dry-run`.

Le menu Transcriber porte « Rechercher les mises à jour… », et Réglages ▸ Général ▸ Mises à
jour lit et écrit `automaticallyChecksForUpdates` et `automaticallyDownloadsUpdates`
directement sur l'updater, seulement sur un geste de l'utilisateur. La page « Adding a
Settings UI » demande de ne pas doubler ces réglages par des préférences à soi : Sparkle les
garde lui-même.

Pour installer, Sparkle fait quitter l'application, ce qui passe par
`applicationShouldTerminate` : pendant un enregistrement, la capture serait refermée et
l'entretien coupé. Le délégué répond donc à
`updater(_:shouldPostponeRelaunchForUpdate:untilInvokingBlock:)` en différant la relance
jusqu'à la fin de la capture.

Sparkle affiche ses fenêtres avec ses propres traductions. Sur une sonde localisée dans les
neuf langues de Transcriber, Foundation retient pour Sparkle la langue de l'application dans
les neuf cas (`zh_CN.lproj` pour `zh-Hans`, `Base.lproj` pour l'anglais), y compris quand le
choix vient de `AppleLanguages`, la préférence qu'écrit le sélecteur de langue des réglages.

## Signature pour la distribution

Après `xcodebuild build`, le cadriciel embarqué porte l'identité du projet, mais `Autoupdate`,
`Updater.app`, `Installer.xpc` et `Downloader.xpc` restent ad hoc : « Code Sign on Copy »
re-signe le cadriciel, pas ses services ni ses outils internes (page « Sandboxing »). Apple ne
notarise que du code signé Developer ID, runtime durci et horodatage compris. C'est
`Scripts/release.sh` qui signe chaque exécutable de l'intérieur vers l'extérieur, dans l'ordre
que donne la documentation de Sparkle, `Downloader.xpc` gardant ses entitlements, sans
`--deep` ; RELEASING.md, « Pourquoi la signature est faite à la main », dit pourquoi le script
n'utilise pas l'export d'Xcode.

## Publier une version

La procédure complète, clés EdDSA, dépôt public, notarisation, image disque et flux compris,
est dans RELEASING.md, et `Scripts/release.sh` l'exécute. Ce qui suit garde ce que la
documentation de Sparkle et la lecture du code de `generate_appcast` au tag 2.10.0 apprennent
et que la procédure ne répète pas.

Les archives vont dans les releases du dépôt public, pas dans le site : GitHub y accepte des
fichiers de moins de 2 Gio, sans limite de taille totale ni de bande passante, alors qu'un site
Pages publié est limité à 1 Go, avec une bande passante indicative de 100 Go par mois. Le
fichier vide `.nojekyll` à la racine du site évite que Pages passe les fichiers par Jekyll,
qui convertirait les `.md` en `.html` et casserait les liens vers des notes de version en
Markdown.

Avec un tag par version, le flux ne doit garder que la dernière (`--maximum-versions 1`) : le
préfixe d'adresse s'applique à toutes les archives présentes dans le dossier, et une entrée
1.0 gardée à côté d'une 1.0.1 pointerait vers `…/releases/download/v1.0.1/Transcriber-1.0.dmg`,
qui n'existe pas (constaté sur des archives factices). `generate_appcast` refuse une archive
qui contient plus d'un bundle (« Too many bundles ») ; il déduit de l'application
`sparkle:minimumSystemVersion` et `sparkle:hardwareRequirements` à `arm64`, en n'examinant que
l'exécutable principal. Quand `SUPublicEDKey` ne correspond pas à la clé du trousseau, il
laisse l'entrée sans signature avec un simple avertissement : le script vérifie la signature
de l'entrée avant de rendre la main.

### Deltas

`Scripts/release.sh` n'en produit pas : il ne dépose que la nouvelle archive dans le dossier de
`generate_appcast`, et chaque mise à jour se télécharge en entier. Pour en produire un jour :
`generate_appcast` fabrique un delta depuis chacune des versions précédentes présentes dans
le dossier qu'on lui passe (cinq au plus, `--maximum-deltas`), nommé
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

Les notes passées à `Scripts/release.sh --notes` sont incorporées au flux par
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
(`Transcriber-$VERSION.en.md`), sans `Transcriber-$VERSION.md` ; la release GitHub (étape 5 de
RELEASING.md) prend alors la variante anglaise comme notes.

Les suffixes sont les codes de `Locale.isoLanguageCodes` que parcourt `generate_appcast` :
`pt` et `zh`, pas `pt-BR` ni `zh-Hans`. L'adresse des variantes est relative à `SUFeedURL`
(faute de `--release-notes-url-prefix`) : elles se copient donc dans le clone du dépôt public,
à côté de `appcast.xml`, d'où le `.nojekyll`. Avec `SURequireSignedFeed`, `generate_appcast` signe aussi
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

La promesse « rien ne sort de la machine » de `CLAUDE.md` compte cette sortie réseau, que
l'inventaire `Support/NetworkDisclosure.swift` déclare (entrée `updates`).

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
L'invariant « rien n'est écrit hors de l'espace de travail » de `CLAUDE.md` cite cette
exception.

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
