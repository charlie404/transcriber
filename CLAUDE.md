# CLAUDE.md

Transcriber : application macOS de transcription audio et vidéo avec diarisation,
**100 % locale**. Le README documente les fonctions et les mesures ; ce fichier
documente ce qu'il faut savoir avant de toucher au code.

## Commandes

```bash
# Projet Xcode (à relancer après toute modification de project.yml)
xcodegen generate

# Application
xcodebuild -project Transcriber.xcodeproj -scheme Transcriber -configuration Debug build

# Cœur métier et CLI, sans Xcode
cd TranscriberCore
swift build --disable-keychain --disable-netrc
swift test  --disable-keychain --disable-netrc
swift test  --disable-keychain --disable-netrc --filter testRemovesFillers
```

`--disable-keychain --disable-netrc` n'est pas décoratif : sans ces options, SwiftPM
se bloque sur un accès au trousseau (`SecItemCopyMatching`) avant même d'ouvrir une
connexion réseau. Toujours les passer.

## Structure

```
Transcriber/            Application SwiftUI : Views/, ViewModels/, App/
TranscriberCore/        Cœur métier, testable, partagé avec la CLI et le serveur MCP
  Model/ Database/ Audio/ Engines/ Pipeline/ Recording/ Speakers/ Intelligence/
  Automation/ Export/ Support/
  Sources/transcriber-cli/   Binaire `transcriber` (analyse d'arguments à la main)
Vendor/FluidAudio/      Dépendance embarquée (transcription + diarisation CoreML)
Scripts/                Post-traitement du projet généré
```

Règle de placement : toute logique testable va dans `TranscriberCore`, l'application
ne garde que la présentation et l'état d'interface. Ce qui vit dans `Transcriber/`
n'est ni testé ni accessible à la CLI.

## Pièges qui cassent en silence

Chacun de ces points a déjà coûté du temps, et aucun ne produit d'erreur visible.

**Ne jamais éditer `Transcriber.xcodeproj` ni `project.pbxproj`.** Le projet est
généré, il est absent du dépôt, et toute modification est écrasée au prochain
`xcodegen generate`. Passer par `project.yml`.

**Localisation et projet généré.** XcodeGen ne déduit `knownRegions` que des dossiers
`.lproj` ; nos traductions d'application vivent dans des catalogues `.xcstrings`.
`Scripts/patch_known_regions.py` réinscrit les neuf langues, appelé automatiquement
par `options.postGenCommand`. Une langue ajoutée doit l'être aussi dans la liste
`REGIONS` de ce script, sinon Xcode ne produit que l'anglais.

**Signature.** Le projet est signé par certificat Apple Development, pas en ad hoc.
Une signature ad hoc change d'empreinte à chaque compilation, TCC révoque alors les
autorisations micro et enregistrement d'écran sans rien signaler : l'application
paraît autorisée et n'enregistre que du silence. Ne pas basculer `CODE_SIGN_IDENTITY`
en ad hoc pour « simplifier la compilation ». Même effet sans l'entitlement
`com.apple.security.device.audio-input` sous runtime durci.

**Identifiant de bundle figé** (`com.boldhouse.transcriber`) : il porte les
préférences, les autorisations TCC et le trousseau. En changer fait perdre à chaque
utilisateur ses réglages et ses autorisations.

**FluidAudio est embarqué volontairement.** Son `binaryTarget` pointe vers un
`path:` local (`Vendor/FluidAudio/Frameworks/NemoTextProcessing.xcframework`, dont
l'empreinte SHA-256 a été vérifiée contre le manifeste amont) parce que le
téléchargement SwiftPM échoue sur ce poste. Ce n'est pas un bug à corriger en
remettant `url:`. Ne pas modifier le reste de `Vendor/FluidAudio` : c'est un miroir
de l'amont en 0.15.6, et il possède son propre `CLAUDE.md`, qui ne s'applique qu'à lui.
Son `.gitignore` amont porte une règle `scripts/` qui, sur un disque insensible à la
casse, attrape aussi son dossier `Scripts/` : celui-ci est suivi de force, et un fichier
qu'on y ajouterait réclamerait `git add -f`.

**Swift 6, concurrence stricte `complete`.** Les types traversant les frontières
d'acteur doivent être `Sendable` ; l'application est `@MainActor`, le cœur ne l'est pas.

## Invariants du produit

**Rien ne sort de la machine.** Le réseau ne sert qu'au téléchargement explicite des
modèles et à un service d'analyse externe désactivé par défaut, qui doit toujours
prévenir avant d'envoyer quoi que ce soit. Aucune télémétrie, aucun compte, aucun
identifiant transmis. Une fonction nouvelle qui appellerait un service distant sans
consentement explicite est un défaut, pas une amélioration.

**Rien n'est écrit hors de l'espace de travail** (`Workspace`, par défaut
`~/Library/Application Support/com.boldhouse.transcriber/`).

**Reprise après coupure.** Chaque étape du pipeline écrit un point de reprise en base :
une étape nouvelle doit s'y conformer plutôt que recalculer depuis le début.

**Trois langues distinctes, à ne pas confondre :** l'interface suit la langue système
ou le réglage ; la transcription et la diarisation suivent la langue du fichier ; le
résumé, le compte rendu et les mots clés suivent la langue de la transcription, et une
réponse suit la langue de la question. Les traitements dépendant de la langue (retrait
des hésitations, recherche sémantique) se règlent sur la langue de transcription, jamais
sur celle de l'interface.

**La CLI et le serveur MCP restent en anglais** et ne sont pas traduits : ce sont des
surfaces destinées à des programmes.

## Conventions

Le code, les commentaires et la documentation sont en **français**, sauf ce qui est
exposé aux programmes (noms d'API, sorties CLI et MCP, chaînes anglaises).

Un commentaire explique **pourquoi**, pas quoi : les commentaires existants
documentent des contraintes système et des décisions, pas le déroulé du code. S'en tenir
à cette densité, ne pas paraphraser les lignes suivantes.

Traductions : `Transcriber/Localizable.xcstrings` et `Transcriber/InfoPlist.xcstrings`
pour l'application, `TranscriberCore/Sources/TranscriberCore/Resources/<langue>.lproj/
Localizable.strings` pour le cœur. Neuf langues : en, fr, es, de, it, pt-BR, nl, ja, zh-Hans.

Tests : XCTest, `TranscriberCore/Tests/TranscriberCoreTests/CoreTests.swift`, une
centaine de cas. Les noms décrivent un comportement observable
(`testKeepsTurnsWhenNoSpeechRecognized`). Une correction de bug arrive avec le test qui
échouait avant elle.

## Dépendances

| Dépendance | Version | Mode |
|---|---|---|
| FluidAudio | 0.15.6 | embarquée dans `Vendor/FluidAudio` (binaires compris) |
| GRDB.swift | 7.9+ | SwiftPM, dépôt distant |

FFmpeg est facultatif et externe : binaire système en développement, `ffmpeg` et
`ffprobe` dans `Contents/Resources/bin/` pour la distribution. AVFoundation couvre les
conteneurs courants, FFmpeg prend le relais pour MKV, WebM, AVI, WMV, FLV, OGG/Opus, WMA.
