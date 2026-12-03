# Publier Transcriber

Transcriber est distribué hors App Store : un DMG signé avec le certificat Developer ID de
l'équipe NOOBGANG (7WQ87W86NJ) et notarisé par Apple, puis des mises à jour Sparkle servies
depuis le dépôt public `charlie404/transcriber-releases`. `Scripts/release.sh` prépare tout
dans `build/release/<version>/`. L'envoi sur GitHub reste un geste manuel, décrit plus bas.

## Ce que fait le script

```bash
Scripts/release.sh [--dry-run] [--notes <fichier>] [version]
Scripts/release.sh --help     # toutes les options et variables d'environnement
```

Dans l'ordre, il :

1. vérifie, avant toute compilation, l'identité de signature, le profil de notarisation, la
   clé EdDSA de Sparkle, le flux publié (le numéro de build doit dépasser ceux qu'il contient),
   l'état du dépôt et, pour une publication, la présence de l'archive des sources de FFmpeg ;
2. lance `xcodegen generate`, puis `xcodebuild archive` en Release pour arm64, sans signature ;
   une publication s'arrête si XcodeGen modifie un fichier du dépôt, en pratique
   `Transcriber/Info.plist` committé sans avoir été régénéré après un changement de
   `project.yml` ;
3. contrôle le bundle : identifiant, versions, présence de la commande, de FFmpeg et de
   Sparkle, des textes de licence qui doivent les accompagner (LGPL pour FFmpeg, licence de
   Sparkle), et pour chaque Mach-O l'architecture, la version minimale de macOS et les
   bibliothèques liées (un FFmpeg copié depuis Homebrew dépend de `/opt/homebrew`) ;
4. signe chaque code de l'intérieur vers l'extérieur, avec runtime durci et horodatage
   sécurisé, et des entitlements explicites pour l'application et pour la commande ;
5. vérifie le résultat : `codesign --verify --deep --strict`, identité, équipe, horodatage et
   runtime de chaque Mach-O, entitlements effectifs (`audio-input` présent, `get-task-allow`
   absent) ; lance ensuite la commande et FFmpeg signés, refuse un FFmpeg compilé avec
   `--enable-gpl` ou `--enable-nonfree`, et vérifie que l'archive des sources porte la version
   embarquée et l'empreinte épinglée dans `Scripts/build_ffmpeg.sh` ;
6. notarise l'application, agrafe le ticket et interroge Gatekeeper ;
7. construit le DMG (lien Applications, fond, disposition de la fenêtre), le relit, le signe,
   le notarise et l'agrafe ;
8. complète le flux Sparkle en ligne avec `generate_appcast`, le DMG servant aussi d'archive de
   mise à jour, puis vérifie la signature EdDSA de la nouvelle entrée avec la clé publique de
   l'application ;
9. copie les sources de FFmpeg (archive, signature `.asc`, `build_ffmpeg.sh` et le README de
   `Vendor/FFmpeg`, qui porte la ligne de configuration), écrit les empreintes SHA-256 et un
   récapitulatif.

Il s'arrête à la première erreur. Une version dont la publication est terminée n'est refaite
qu'avec `--clean` ; un essai, lui, remplace simplement le précédent.

Avec `--dry-run`, le chemin est le même, signé avec le certificat de développement, sans
notarisation ni agrafage, dans `build/release/<version>-dry-run/`. Ce qui arrêterait une
publication sans rien casser de l'essai (commande, FFmpeg, Sparkle, licences ou sources de
FFmpeg absents, dépôt modifié) y devient un avertissement, répété en fin de sortie. C'est
l'essai à lancer tant que le certificat Developer ID n'existe pas, puis avant chaque
publication. Les essais complets, commande et Sparkle compris, ont pris de 2 min 38 s à
3 min 26 s sur le Mac de développement, compilation comprise.

| Fichier produit | Usage |
|---|---|
| `Transcriber-<version>.dmg` | téléchargement et mise à jour Sparkle, joint à la release GitHub |
| `appcast.xml` | flux Sparkle, publié sur GitHub Pages |
| `Transcriber.app` | l'application signée et agrafée, pour les essais |
| `Transcriber-<version>-dSYMs.zip` | symboles, à garder pour lire les rapports de plantage |
| `ffmpeg-<version>.tar.xz`, `.asc`, `build_ffmpeg.sh`, `FFmpeg-README.md` | sources de FFmpeg, jointes à la release GitHub (LGPL) |
| `SHA256SUMS`, `release-info.txt` | empreintes, commit, identité, soumissions de notarisation |
| `logs/` | journal de chaque étape |

Hors de ce dossier, le script n'écrit que `Transcriber.xcodeproj` et `Transcriber/Info.plist`,
que XcodeGen régénère depuis `project.yml`, et des caches : ceux d'Xcode, de SwiftPM et
`~/Library/Caches/Sparkle_generate_appcast`.

Le script attend la commande à `Contents/MacOS/transcriber-cli` et ses entitlements dans
`Transcriber/TranscriberCLI.entitlements` (variables `TRANSCRIBER_CLI_NAME` et
`TRANSCRIBER_CLI_ENTITLEMENTS`). Le nom `transcriber` est exclu : sur un volume insensible à
la casse, réglage par défaut de macOS, `Contents/MacOS/transcriber` et
`Contents/MacOS/Transcriber` sont le même fichier.

## Prérequis, une seule fois

### Certificat Developer ID Application

Apple réserve sa création au titulaire du compte (Account Holder) de l'équipe 7WQ87W86NJ ; les
certificats gérés dans le cloud, ouverts aussi aux administrateurs, font exception, et ce guide
ne s'en sert pas. Dans
Certificates, Identifiers & Profiles : Certificates, bouton +, Developer ID, puis Developer ID
Application. Il faut fournir une demande de signature de certificat (CSR), créée depuis
Trousseaux d'accès ; télécharger ensuite le `.cer` et l'ouvrir pour l'installer. Xcode sait
aussi le créer. Une équipe a droit à cinq certificats Developer ID Application.

La clé privée naît sur le Mac qui a produit la CSR et n'existe nulle part ailleurs : exporter
le certificat avec sa clé au format `.p12` depuis Trousseaux d'accès, et ranger cette copie
hors du Mac.

```bash
security find-identity -v -p codesigning
```

La liste doit contenir `"Developer ID Application: NOOBGANG (7WQ87W86NJ)"`. Un autre nom se
passe dans `TRANSCRIBER_SIGN_IDENTITY` ; si deux certificats portent ce nom, y passer
l'empreinte SHA-1 du bon. Au premier `codesign`, macOS demande l'accès à la clé privée :
« Toujours autoriser » évite la question à chaque fichier signé.

### Identifiants de notarisation

Apple précise que les clés d'API individuelles ne peuvent pas servir à `notarytool` : il faut
une clé d'équipe, que seul un compte Admin d'App Store Connect peut créer. Dans Users and
Access, onglet Integrations, App Store Connect API, Team Keys : Generate API Key, lui donner un
nom, choisir son rôle, Generate, puis télécharger le fichier `.p8`, dont Apple ne garde pas de
copie. Apple ne documente pas le rôle minimal pour `notarytool` ; un retour du forum
développeurs d'Apple (fil 133063, mars 2024) indique que Developer suffit.

Enregistrer ensuite la clé dans le trousseau, sous le nom de profil attendu par le script :

```bash
xcrun notarytool store-credentials transcriber-notary \
    --key <chemin du fichier AuthKey_*.p8> \
    --key-id <identifiant de la clé> \
    --issuer <Issuer ID de l'équipe>
```

`--issuer` est obligatoire pour une clé d'équipe, et `store-credentials` vérifie les
identifiants auprès d'Apple avant de les enregistrer. Apple demande de ne jamais ranger ces
clés dans un dépôt de code.

Autre voie documentée par Apple, un identifiant Apple et un mot de passe pour application,
demandé à l'invite :

```bash
xcrun notarytool store-credentials transcriber-notary \
    --apple-id <identifiant Apple> --team-id 7WQ87W86NJ
```

Un autre nom de profil se passe dans `TRANSCRIBER_NOTARY_PROFILE`. Le script interroge le
profil avant de compiler, pour ne pas découvrir un identifiant périmé après la signature.

### Clés EdDSA de Sparkle

Une fois, sur le Mac de publication :

```bash
Vendor/Sparkle/bin/generate_keys
```

L'outil range la clé privée dans le trousseau de session et affiche la clé publique, à reporter
dans `project.yml` comme valeur de `SUPublicEDKey` (propriétés Info.plist de l'application).
Relancé, il réaffiche la clé existante sans en créer d'autre ; `generate_keys -p` n'affiche que
la clé publique.

Sauvegarde : `Vendor/Sparkle/bin/generate_keys -x <fichier>` exporte la clé privée ; garder ce
fichier hors du Mac et hors de tout dépôt, et le réimporter sur un autre Mac avec
`generate_keys -f <fichier>`. Perdue, la clé ne se remplace, d'après la documentation de
Sparkle, que par une mise à jour signée Developer ID qui ne change que l'un des deux à la fois :
la clé EdDSA ou le certificat. C'est l'une des raisons pour lesquelles le DMG sert aussi
d'archive de mise à jour : si `SUVerifyUpdateBeforeExtraction` est un jour activé, la même
documentation ne permet ce changement de clé qu'avec une image disque signée Developer ID.

`generate_keys` range la clé sous le compte `ed25519` et conseille un compte par organisation :
si ce Mac garde déjà la clé d'une autre organisation, créer celle-ci avec `--account noobgang`
et exporter `TRANSCRIBER_SPARKLE_ACCOUNT=noobgang` avant de lancer le script.

Le script compare la clé du trousseau à `SUPublicEDKey` avant de signer quoi que ce soit.
Quand elles diffèrent, `generate_appcast` écrit l'entrée du flux sans signature et se termine
avec le code 0, sur un simple avertissement ; quand `SUPublicEDKey` manque, il ne dit rien
(essayé avec Sparkle 2.10.0). Dans les deux cas, l'application refuserait la mise à jour.

### Dépôt public et GitHub Pages

```bash
gh repo create charlie404/transcriber-releases --public --add-readme \
    --description "Téléchargements et mises à jour de Transcriber"
gh api --method POST repos/charlie404/transcriber-releases/pages \
    -f 'source[branch]=main' -f 'source[path]=/'
gh repo clone charlie404/transcriber-releases <dossier du clone>
touch <dossier du clone>/.nojekyll
printf '\nThis software uses code of [FFmpeg](https://ffmpeg.org) licensed under the [LGPLv2.1](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html) and its source can be downloaded [here](https://github.com/charlie404/transcriber-releases/releases/latest).\n' \
    >> <dossier du clone>/README.md
git -C <dossier du clone> add .nojekyll README.md
git -C <dossier du clone> commit -m "Serve files without Jekyll, credit FFmpeg"
git -C <dossier du clone> push
```

La deuxième commande active GitHub Pages sur la branche `main`, à la racine. Dans l'interface,
c'est Settings, Pages, Build and deployment, Source « Deploy from a branch », `main` et
`/ (root)`, Save. Le fichier vide `.nojekyll` désactive le passage par Jekyll (documentation de
GitHub Pages) : les fichiers sont servis tels quels. Le flux sera servi à
`https://charlie404.github.io/transcriber-releases/appcast.xml`, l'adresse inscrite dans
`SUFeedURL`. Les issues restent ouvertes : les signalements arrivent par
`https://github.com/charlie404/transcriber-releases/issues/new`. Le clone local sert à publier
le flux.

Les pages de téléchargement viennent de `Site/` : les copier à la racine du clone, sans
écraser son `README.md` ni `appcast.xml`, comme le décrit `Site/README.md`, puis les pousser.
Elles portent déjà la mention de FFmpeg et le lien vers la dernière release.

Le README du dépôt reçoit la phrase que ffmpeg.org/legal.html demande sur chaque page d'où l'on
télécharge l'application ; le lien mène à la dernière release, qui porte les sources de FFmpeg
de la version qu'elle distribue. Chaque release reprend cette phrase dans ses notes (étape 5).

### Sources de FFmpeg

La LGPL (articles 0 et 4 de `Vendor/FFmpeg/COPYING.LGPLv2.1`) et ffmpeg.org/legal.html demandent
de publier, au même endroit que le binaire, les sources exactes dont il est issu et ce qui sert à
le compiler. Le script exige donc, pour une publication, l'archive de la version embarquée,
suivie dans le dépôt sous `Vendor/FFmpeg/source/` avec sa signature `.asc` (ou désignée par
`TRANSCRIBER_FFMPEG_SOURCE`), et vérifie son nom et son empreinte contre
`FFMPEG_VERSION` et `FFMPEG_SHA256` de `Scripts/build_ffmpeg.sh`. Il la copie dans le dossier de
sortie avec sa signature `.asc` si elle est posée à côté, `build_ffmpeg.sh` et le README de
`Vendor/FFmpeg`, qui porte la ligne de configuration.

Le dépôt public distribue `ffmpeg` et `ffprobe` dans `Vendor/FFmpeg/bin`, donc leurs sources y
sont suivies aussi, telles que publiées par ffmpeg.org. Après une montée de version de FFmpeg,
remplacer l'archive et sa signature dans `Vendor/FFmpeg/source/` par celles de la nouvelle
version, que `Scripts/build_ffmpeg.sh` laisse dans `build/ffmpeg/`.

Ces fichiers se joignent à chaque release, même quand FFmpeg n'a pas changé : chaque DMG encore
téléchargeable garde ainsi ses sources à côté de lui.

### Fond du DMG (facultatif)

Si `Design/DMG/background.tiff` existe, le script le pose en fond de la fenêtre du DMG. Pour
un rendu net sur écran Retina, assembler les deux résolutions :

```bash
tiffutil -cathidpicheck background.png background@2x.png -out Design/DMG/background.tiff
```

La fenêtre prend la taille du fond en points (660 × 400 sans fond). L'application est placée
au quart de la largeur, le lien Applications aux trois quarts, à mi-hauteur : le dessin doit
prévoir ces emplacements. Monter le DMG produit pour vérifier le rendu.

### Autorisations demandées au premier passage

La disposition de la fenêtre du DMG est confiée au Finder par AppleScript : au premier
passage, macOS demande si le terminal peut piloter le Finder. Sans cette autorisation, ou dans
une session sans interface, relancer avec `--no-dmg-layout` : le DMG garde alors la
présentation par défaut du Finder. `codesign`, `generate_keys` et `generate_appcast` demandent
chacun l'accès à leur clé dans le trousseau.

## Publier une version

Exemple pour la version 1.1. Pour la 1.0, la procédure est la même : aucun flux n'est encore
en ligne, et le script en crée un.

1. Dans `project.yml`, passer `MARKETING_VERSION` à `1.1` et augmenter
   `CURRENT_PROJECT_VERSION`. Sparkle compare ce numéro de build, et le script refuse un numéro
   qui ne dépasse pas ceux du flux en ligne. Si les dépendances ont changé, mettre aussi à jour
   `TranscriberCore/Package.resolved` après les tests : le script refuse une version de GRDB
   différente de celle que ce fichier fixe. Committer.

2. Écrire les notes de version en Markdown dans `ReleaseNotes/Transcriber-<version>.md`
   (celles de la 1.0 y sont). Elles sont intégrées au flux ; Sparkle affiche le Markdown depuis
   sa version 2.9, sur macOS 12 et suivants. Elles sont en anglais : intégrées au flux, Sparkle
   n'en montre qu'une langue (`Vendor/Sparkle/README.md`, « Notes de version »).

3. Essai complet, sources de FFmpeg désignées (section « Sources de FFmpeg ») :

   ```bash
   export TRANSCRIBER_FFMPEG_SOURCE="$PWD/build/ffmpeg/ffmpeg-9.0.2.tar.xz"
   Scripts/release.sh --dry-run --notes <notes de la 1.1>
   ```

4. Publication, dans le même terminal. La version passée en argument sert de confirmation : le
   script s'arrête si `project.yml` dit autre chose, si le dépôt est modifié, ou si le
   certificat, le profil de notarisation, la clé EdDSA ou l'archive des sources de FFmpeg
   manquent.

   ```bash
   Scripts/release.sh --notes <notes de la 1.1> 1.1
   ```

   Apple indique que la plupart des notarisations aboutissent en moins de 5 minutes ; il y en a
   deux, l'application puis le DMG.

5. Envoyer le DMG et les sources de FFmpeg sur une release nommée exactement `v1.1` :
   l'adresse du flux pointe vers `releases/download/v1.1/Transcriber-1.1.dmg`, et le fichier
   envoyé doit être celui dont le flux porte la taille et la signature.

   ```bash
   cd build/release/1.1
   cp <notes de la 1.1> notes-github.md
   printf '\nThis software uses code of [FFmpeg](https://ffmpeg.org) licensed under the [LGPLv2.1](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html) and its source can be downloaded [here](https://github.com/charlie404/transcriber-releases/releases/download/v1.1/ffmpeg-9.0.2.tar.xz).\n' \
       >> notes-github.md
   gh release create v1.1 Transcriber-1.1.dmg \
       ffmpeg-9.0.2.tar.xz ffmpeg-9.0.2.tar.xz.asc build_ffmpeg.sh FFmpeg-README.md \
       --repo charlie404/transcriber-releases --title "Transcriber 1.1" \
       --notes-file notes-github.md
   ```

   `gh` crée l'étiquette `v1.1` dans `transcriber-releases` si elle n'existe pas. La page de la
   release est celle d'où l'on télécharge le DMG : ffmpeg.org/legal.html demande d'y écrire la
   phrase ajoutée aux notes, avec le lien vers les sources, et d'héberger ces sources sur le même
   serveur que le binaire, d'où les quatre fichiers joints au DMG (détail dans
   `Vendor/FFmpeg/README.md`). Les notes du flux Sparkle restent celles de l'étape 2. La fin du
   script liste les fichiers à envoyer ; `ffmpeg-9.0.2.tar.xz.asc` n'y figure que si la
   signature était posée à côté de l'archive.

6. Vérifier que le DMG se télécharge :

   ```bash
   curl -sIL https://github.com/charlie404/transcriber-releases/releases/download/v1.1/Transcriber-1.1.dmg | grep '^HTTP'
   ```

   La dernière ligne doit porter le code 200. Télécharger aussi le DMG depuis la page de la
   release et l'essayer : un fichier téléchargé porte l'attribut de quarantaine qui déclenche
   Gatekeeper, celui produit sur place ne le porte pas.

7. Publier le flux, après l'étape 5 et jamais avant : publié trop tôt, il proposerait une mise
   à jour dont le téléchargement échoue. Le terminal est toujours dans `build/release/1.1`.

   ```bash
   cp appcast.xml <dossier du clone>/appcast.xml
   git -C <dossier du clone> add appcast.xml
   git -C <dossier du clone> commit -m "Transcriber 1.1"
   git -C <dossier du clone> push
   curl -s https://charlie404.github.io/transcriber-releases/appcast.xml | grep '<sparkle:version>'
   ```

   La dernière commande doit montrer le nouveau numéro de build, une fois GitHub Pages
   redéployé.

8. Étiqueter le commit publié, dans le dépôt du code :

   ```bash
   git tag -a v1.1 -m "Transcriber 1.1"
   git push origin v1.1
   ```

9. Depuis une version précédente installée, vérifier que la mise à jour est proposée. D'après
   la documentation de Sparkle, il ne demande la permission de vérifier qu'au deuxième
   lancement, puis vérifie toutes les 24 heures ; `defaults delete com.noobgang.transcriber
   SULastCheckTime` provoque la vérification au lancement suivant.

## Autorisations TCC après le passage à la version Developer ID

TCC identifie l'application par sa signature (README, « Autorisations système »), c'est-à-dire
par son exigence désignée. Celle de la version de développement, relevée sur
`/Applications/Transcriber.app` :

```
identifier "com.noobgang.transcriber" and anchor apple generic and certificate leaf[subject.CN] = "Apple Development: Charlie Bitan (3GLT8CNTB5)" and certificate 1[field.1.2.840.113635.100.6.2.1] /* exists */
```

Celle d'une application signée Developer ID nomme l'équipe (`certificate leaf[subject.OU]`)
et les marqueurs du certificat Developer ID, et non plus le certificat de développement
(relevé sur des applications Developer ID installées sur le Mac de développement ; le script
inscrit celle de Transcriber dans `release-info.txt`). L'exigence change, donc les
autorisations micro et enregistrement d'écran accordées à la version de développement ne valent
plus : elles sont redemandées une fois, au premier lancement de la version publiée, sur le Mac
de développement et sur celui de quiconque a installé une version de développement. Un nouvel
utilisateur n'est pas concerné.

Si l'application paraît autorisée mais n'enregistre que du silence, défaut déjà rencontré
quand la signature change (CLAUDE.md, « Signature »), repartir de zéro :

```bash
tccutil reset Microphone com.noobgang.transcriber
tccutil reset ScreenCapture com.noobgang.transcriber
```

L'exigence Developer ID nomme l'équipe et l'identifiant, pas le certificat lui-même : un
certificat Developer ID renouvelé la satisfait encore, et les autorisations restent. En revanche,
réinstaller une version de développement avec `Scripts/install_app.sh`, au même emplacement,
rebascule l'exigence : les autorisations sont redemandées à chaque alternance.

## Pourquoi la signature est faite à la main

Apple propose `xcodebuild -exportArchive` et un `ExportOptions.plist` (méthode
`developer-id`). Le script ne s'en sert pas, et il n'y a donc pas de
`Scripts/ExportOptions.plist`. Le manuel de `codesign` ne cherche le code imbriqué que dans une
liste de dossiers (`Contents/MacOS`, `Frameworks`, `PlugIns`, `XPCServices`, `Helpers`…) dont
`Contents/Resources` ne fait pas partie, et la note technique TN2206 précise que du code rangé
ailleurs est scellé comme une simple ressource. FFmpeg, dans `Contents/Resources/bin`, doit
donc être signé à part, avant l'application. La signature manuelle le fait explicitement, garde
visibles les entitlements de l'application et de la commande, et permet au mode `--dry-run` de
suivre exactement le même chemin avec le certificat de développement.

L'ordre suit la documentation de Sparkle pour une signature hors d'Xcode : `Installer.xpc`,
`Downloader.xpc` en gardant ses entitlements, `Autoupdate`, `Updater.app`, puis le framework,
sans `--deep`. L'archive est compilée avec `CODE_SIGNING_ALLOWED=NO` : `project.yml` garde sa
signature Apple Development pour le développement, dont dépend la stabilité des autorisations
TCC.

Le fichier d'entitlements de l'application porte des commentaires accentués, alors qu'Apple
exige des entitlements en XML ASCII. Le script signe avec une copie réécrite par
`plutil -convert xml1`, sans commentaires, et vérifie qu'elle ne contient plus que de l'ASCII.

## En cas d'échec

- Notarisation refusée : `logs/notary-app-log.json` ou `logs/notary-dmg-log.json` liste les
  problèmes. Apple documente les messages courants, comme « The signature does not include a
  secure timestamp » ou « The executable requests the com.apple.security.get-task-allow
  entitlement » ; le script contrôle ces points avant l'envoi. Apple conseille de lire ce
  journal même après une acceptation : le script le télécharge et signale ses remarques.
- Attente trop longue : `TRANSCRIBER_NOTARY_TIMEOUT` (2h par défaut) borne l'attente, et
  `xcrun notarytool info <soumission> --keychain-profile transcriber-notary` donne l'état
  d'une soumission. Apple demande de ne pas dépasser 75 notarisations par jour. La toute
  première soumission de l'équipe, le 3 décembre 2026, est restée « In Progress » 3 h 40
  avant d'être acceptée sans remarque : le délai dépassé, le script s'arrête en donnant
  l'identifiant de la soumission, qui continue chez Apple. Ne pas en renvoyer d'autres
  pendant ce temps ; une fois la soumission acceptée, relancer le script, qui recompile et
  soumet de nouveau.
- Disposition du DMG impossible : autoriser le terminal à piloter le Finder (Réglages Système,
  Confidentialité et sécurité, Automatisation), ou relancer avec `--no-dmg-layout`.
- « /Volumes/Transcriber est déjà monté » : éjecter ce volume, le Finder confondrait les deux.
- Flux en ligne illisible (réseau, GitHub Pages indisponible) : passer le flux publié avec
  `--appcast <dossier du clone>/appcast.xml`, après un `git pull` du clone.
- Version de paquet différente : Xcode a résolu une autre version de GRDB que
  `TranscriberCore/Package.resolved`. Mettre ce fichier à jour dans `TranscriberCore`
  (`swift package update --disable-keychain --disable-netrc`, puis les tests), committer,
  relancer.
- Sources de FFmpeg refusées : l'archive doit s'appeler `ffmpeg-<version embarquée>.tar.xz` et
  porter l'empreinte `FFMPEG_SHA256` de `Scripts/build_ffmpeg.sh` ; la reprendre comme l'indique
  la section « Sources de FFmpeg ». Si c'est la version embarquée qui diffère de
  `FFMPEG_VERSION`, les binaires de `Vendor/FFmpeg/bin` ne viennent pas de ce script : les
  reconstruire.
- « xcodegen a modifié des fichiers du dépôt » : `project.yml` a changé sans que
  `Transcriber/Info.plist`, régénéré à partir de lui, soit committé. Committer le fichier
  régénéré, puis relancer.
- Version déjà terminée : `--clean` la refait, avec de nouvelles signatures et donc de
  nouvelles empreintes. Si les fichiers ont déjà été publiés, publier plutôt un nouveau numéro
  de build.

## Ce que le script ne fait pas

Il n'envoie rien sur GitHub, ne publie pas le flux et ne pose pas d'étiquette git. Il ne
produit pas de mise à jour delta : `generate_appcast` les calcule à partir des archives
précédentes présentes dans son dossier, où le script ne dépose que la nouvelle. Chaque mise à
jour se télécharge donc en entier.
