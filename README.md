# Transcriber

Application macOS de transcription audio et vidéo avec diarisation, **100 % locale**.

Aucune donnée ne quitte la machine : la transcription, l'identification des locuteurs et la
recherche s'exécutent sur le Neural Engine et le CPU du Mac. Le réseau ne sert qu'à quatre
choses, toutes demandées, et **Réglages ▸ Confidentialité** les liste avec leur adresse, ce
qui les déclenche et le réglage qui les coupe. La commande `transcriber network` imprime la
même liste.

---

## Démarrage rapide

```bash
# 1. Générer le projet Xcode
xcodegen generate

# 2. Compiler et lancer l'application
open Transcriber.xcodeproj        # puis ⌘R
# ou en ligne de commande :
xcodebuild -project Transcriber.xcodeproj -scheme Transcriber -configuration Debug build

# 3. Le cœur métier et la CLI, sans Xcode
cd TranscriberCore
swift build --disable-keychain --disable-netrc
swift test  --disable-keychain --disable-netrc
```

Au premier lancement, ouvrez **Réglages ▸ Modèles** et téléchargez :

| Modèle                | Rôle                             | Taille  |
| --------------------- | -------------------------------- | ------- |
| Pyannote community-1  | diarisation                      | ~20 Mo  |
| Parakeet TDT 0.6B v3  | transcription, 25 langues        | ~470 Mo |
| Parakeet TDT-CTC 110M | transcription légère             | ~220 Mo |
| Silero VAD            | détection de parole, optionnelle | ~3 Mo   |

## Fonctions

**Import et sources.** Glisser-déposer, dossier récursif, surveillance de dossier, import
depuis une adresse en ligne (via yt-dlp, que l'application sait installer et tenir à jour
elle-même), service Finder
« Transcrire avec Transcriber », actions Raccourcis. Formats audio et vidéo courants, y
compris les conteneurs qu'AVFoundation ne lit pas (MKV, WebM, AVI, WMV, FLV, OGG/Opus).

**Reprise d'un enregistrement perdu.** Un plantage, une coupure ou un ⌘Q pendant une capture
laissaient jusqu'ici un fichier ouvert, invisible de la bibliothèque : l'audio était pourtant
entier sur le disque, seul l'en-tête du fichier annonçait une longueur nulle. L'application
répare cet en-tête au lancement suivant et propose l'enregistrement retrouvé. Quitter pendant
une capture la referme désormais proprement, et le Mac ne s'endort plus au milieu d'un
traitement ou d'un enregistrement.

**Enregistrement.** Micro avec choix du périphérique, audio système via ScreenCaptureKit,
et les deux à la fois : le micro va sur le canal gauche, le système sur le droit, et chaque
voie est diarisée séparément pour que l'écho ne fusionne pas deux personnes. Vumètres,
transcription affichée en direct, reprise automatique si le périphérique change, mode
discret en barre des menus, et démarrage automatique quand une autre application prend le
micro (signe qu'un appel commence).

**Langue.** Le modèle multilingue peut basculer dans une autre langue au milieu d'un
enregistrement et y rester : le texte qu'il vient de produire entretient l'erreur. La langue
choisie dans les réglages est transmise au moteur, et une passe de reprise repère les
passages ayant dérivé pour les re-transcrire séparément, hors du contexte fautif. Mesuré sur
un podcast français de 28 minutes à sept voix : **11,0 % du texte sortait en anglais, contre
1,8 % après**. Le surcoût est de 16 % de temps de traitement. Les passages réellement parlés
en anglais sont conservés : la reprise n'est retenue que si elle revient positivement dans la
langue du document sans en perdre le contenu, et la passe s'abstient entièrement si trop de
passages paraissent étrangers, signe que l'hypothèse de langue est fausse plutôt que le
texte.

**Diarisation.** Fusion et scission de locuteurs, réassignation d'un segment, scission d'un
segment au point de lecture, seuils exposés en langage clair, relance de la seule
diarisation, détection des chevauchements de parole et des passages inaudibles,
bibliothèque de voix qui reconnaît une personne d'un fichier à l'autre.

**Éditeur.** Lecture synchronisée au mot, clic pour se positionner, vitesse 0,5× à 3× à
hauteur corrigée, pédale USB, édition du texte sans casser les horodatages, rechercher et
remplacer avec expressions régulières, marque-pages et commentaires ancrés à un instant,
chapitres, mode relecture qui ne parcourt que les passages douteux, annulation complète.

**Recherche.** Plein texte instantané (FTS5), filtres par dossier, locuteur et langue, et
recherche par le sens : elle retrouve un passage dont vous ne vous rappelez plus les mots
exacts, sans quitter la machine.

**Analyse locale.** Résumé, compte rendu (décisions, actions, questions), titre et mots
clés, questions libres sur une transcription, traduction : tout passe par défaut par le modèle
de langue du système. Le résumé est persisté, se modifie dans l'application et suit le document
dans les exports Markdown et JSON. Le modèle reçoit une transcription horodatée : quand il situe un passage,
l'instant devient cliquable et la lecture s'y place. Il sait aussi proposer le nom des
locuteurs à partir de ce qui se dit (« bonjour Marie »), sous réserve que le nom figure
vraiment dans le texte, et les propositions se cochent avant d'être appliquées. Le modèle du système garde le droit
d'écarter un passage qu'il juge sensible : c'est alors dit comme tel, et non comme une panne du
moteur. Un service externe (Ollama, Claude, OpenAI) peut être branché, mais il
est désactivé par défaut et l'interface indique clairement quand les données sortiraient.
Une fois activé, c'est lui qui répond, y compris sur un Mac où le modèle du système fonctionne :
le réglage est un choix, pas un dépannage.

**Choisir son moteur d'analyse.** Quatre voies, dans Réglages ▸ Analyse. Le modèle de macOS, sur
l'appareil, sans réglage. Ollama sur la machine : les modèles déjà installés sont listés avec
leur taille, et un modèle nouveau se télécharge depuis l'application, avec sa progression ; c'est
Ollama qui le récupère, rien ne transite par l'application, et rien ne quitte le Mac. Une API par
clé (Anthropic, OpenAI), la clé vivant dans le trousseau. Enfin les lignes de commande `claude`
et `codex`, qui s'authentifient avec l'abonnement que vous payez déjà, sans clé d'API : le
contenu part alors chez l'éditeur de l'outil, ce que l'avertissement dit avant le premier appel.
Un bouton envoie une requête minuscule pour vérifier la configuration sans lancer une analyse
entière.

**Discussion suivie.** Un onglet dédié tient une conversation sur l'enregistrement, comme
n'importe quel chat : les tours précédents sont rappelés au modèle, donc « résume ça en une
phrase » ou « et lui, il en dit quoi ? » ont un sens. Les fils sont écrits en base, se retrouvent
des semaines plus tard, se renomment et se suppriment ; un enregistrement en porte autant qu'on
veut, le plus récemment servi en tête. Les instants cités y restent cliquables. Le fil rappelé au
modèle est plafonné et se prend sur le budget de transcription, la fenêtre du modèle étant
partagée entre la question et sa réponse.

**Bibliothèque.** Dossiers imbriqués renommables au double-clic, étiquettes transversales,
filtre d'état, notes libres par enregistrement, cherchables et versées dans les exports Markdown et JSON. La
date affichée est celle de la prise de son, lue dans le fichier ou donnée par la capture,
et non celle de l'import ; le tri se règle sur l'une ou l'autre. La sélection multiple (Maj ou Commande) déplace, étiquette, transcrit ou
supprime un lot d'un coup, à la souris comme à la touche ⌫ ou ⌦.

**Exports.** TXT, Markdown, JSON, SRT, VTT, CSV, TSV, RTTM, DOCX, PDF, Final Cut Pro XML,
marqueurs Premiere, gabarits personnalisables, export par lot. Un export automatique, éteint
par défaut, écrit chaque transcription terminée dans un dossier choisi, par exemple un coffre
de notes ; le nom du fichier suit un gabarit et le même fichier est réécrit plutôt que
dupliqué au renommage.

**Aide intégrée.** Une fenêtre d'aide (menu **Aide ▸ Aide Transcriber**, ⌘?, ou le bouton en bas
de la barre latérale) réunit quatorze articles répartis en trois chapitres : premiers pas, usage
quotidien, et pour aller plus loin. Recherche plein texte insensible aux accents, raccourcis
clavier, et une section de dépannage pour les autorisations micro et enregistrement d'écran, les
formats qui réclament FFmpeg et la reprise après interruption. L'aide est traduite dans les neuf
langues de l'interface et la suit.

## Langues

L'interface existe en neuf langues : anglais, français, espagnol, allemand, italien,
portugais du Brésil, néerlandais, japonais et chinois simplifié. Elle suit la langue du
système ; **Réglages > Général > Interface Language** permet d'en imposer une autre, ce qui
relance l'application (macOS choisit la localisation du bundle une seule fois, au lancement).

Trois langues cohabitent dans l'application, et elles sont volontairement distinctes :

| Ce qui est en jeu                           | Langue employée                                          |
| ------------------------------------------- | -------------------------------------------------------- |
| Libellés, messages, réglages                | Langue de l'interface                                    |
| Transcription et diarisation                | Langue du fichier, détectée ou imposée dans les réglages |
| Résumé, compte rendu, titre et mots clés    | Langue de la transcription analysée                      |
| Réponse à une question posée sur un fichier | Langue de la question                                    |

Un entretien allemand donne donc un compte rendu allemand, même sur une interface
française. Les traitements qui dépendent de la langue suivent la même règle : la
suppression des hésitations s'appuie sur une liste par langue de transcription, couvrant
les vingt-cinq langues du moteur, et la recherche par le sens ne compare que des passages
encodés par le même modèle linguistique.

La ligne de commande et le serveur MCP restent en anglais et ne sont pas traduits : ce sont
des surfaces destinées à des programmes, qui ne doivent pas changer avec la langue de
l'utilisateur.

Les traductions vivent dans des catalogues de chaînes : `Transcriber/Localizable.xcstrings`
et `Transcriber/InfoPlist.xcstrings` pour l'application, `TranscriberCore/Sources/
TranscriberCore/Resources/<langue>.lproj/Localizable.strings` pour le cœur métier.

## Ligne de commande

Le même cœur alimente une CLI (`transcriber`), utilisable pour le traitement par lot et le
chaînage avec d'autres outils.

```bash
transcriber transcribe entretien.mp4 --language fr --format srt -o entretien.srt
transcriber transcribe ./rushes --speakers 3 --json | jq '.segments[0]'
transcriber record --sources both --seconds 600           # micro + système, deux voies
transcriber download https://…                           # via yt-dlp
transcriber downloader install                           # pose yt-dlp dans l'espace de travail
transcriber search "chalutier" --json
transcriber semantic index && transcriber semantic search "financement des tramways"
transcriber compare 12 --with parakeet-tdt-ctc-110m      # A/B entre deux modèles
transcriber summarize 12 && transcriber digest 12        # modèle local, résumé écrit en base
transcriber identify 12 --apply                          # noms des locuteurs lus dans le texte
transcriber notes 12 --set "Rappeler le témoin"          # notes libres, cherchables
transcriber network                                      # sorties réseau possibles
transcriber enhance 12 --normalize --denoise
transcriber chapters 12
transcriber export 12 --format docx -o entretien.docx
transcriber export 12 --template builtin.compteRendu
transcriber purge --older-than 90
transcriber transcribe long.mp3 --language fr --repair-fragment 6   # reprise de la dérive
transcriber transcribe long.mp3 --no-language-repair                # sans la reprise
transcriber mcp                                          # serveur MCP sur stdio
```

### Serveur MCP

`transcriber mcp` expose la bibliothèque à un agent local en JSON-RPC 2.0 sur l'entrée et la
sortie standard, avec onze outils : lister les enregistrements, lire une transcription,
chercher, lister et renommer les locuteurs, les fusionner, réassigner un segment, lister les
personnes, exporter, lire le résumé et écrire les notes. Aucune socket réseau n'est ouverte : seul un processus lancé par vous
peut dialoguer avec lui.

Ordre de résolution de la configuration : option de la ligne de commande, puis variable
d'environnement (`TRANSCRIBER_MODEL`, `TRANSCRIBER_LANGUAGE`, `TRANSCRIBER_THRESHOLD`…),
puis `~/.config/transcriber/config.json`, puis valeur par défaut.

## Mesures

Relevé sur un MacBook Pro Apple Silicon, binaire compilé en Release, dialogue français à deux
voix. Les cibles sont celles du cahier des charges.

| Mesure                                       | Cible                          | Relevé                                                               |
| -------------------------------------------- | ------------------------------ | -------------------------------------------------------------------- |
| 3 h 04 d'audio, pipeline complet             | 1 h en moins de 5 min          | **3 min 02** (≈ 60× le temps réel, soit 1 h en ~1 min)               |
| Pic mémoire sur 3 h 04                       | moins de 4 Go                  | **1,07 Go**                                                          |
| Recherche plein texte sur 5 000 segments     | moins de 100 ms                | **19 ms**                                                            |
| Diarisation d'un dialogue à deux voix        | DER < 15 %                     | 2 locuteurs, alternance exacte, aucune dérive sur 3 h                |
| Reprise après `kill -9`                      | base intacte, reprise proposée | base intègre, diarisation non recalculée (**62 s** au lieu de 182 s) |
| Dérive de langue, podcast français de 28 min | —                              | **11,0 % → 1,8 %** de texte hors langue                              |

333 tests couvrent le cœur : fusion mots/locuteurs, corrections de diarisation et leur
annulation, recherche plein texte et recherche par le sens sous filtres, exports (dont la
validité de l'archive DOCX vérifiée par `unzip`, l'échappement WebVTT et les fins de ligne
saisies à la main), chevauchements, passages inaudibles, écriture deux voies et sa base de
temps commune, extraction de canal, mise à niveau et débruitage, gabarits, serveur MCP,
appariement des voix, reprise de dérive de langue (découpage aux silences, refus des
reprises tronquées, garde sur les documents bilingues), verrou de téléchargement hors ligne,
et garde-temps des scripts de fin de traitement.

---

## Architecture

```
Transcriber/            Application SwiftUI (vues, modèles de vue, réglages, aide)
TranscriberCore/        Cœur métier, testable et réutilisable par la CLI
  Model/                Types persistés (Recording, Segment, Word, Speaker, Person…)
  Database/             GRDB : schéma, migrations, FTS5, dossiers, étiquettes, filtres
  Audio/                Inspection, normalisation, FFmpeg, VAD, niveau et débruitage
  Engines/              Protocoles moteurs + implémentations CoreML + catalogue + A/B
  Pipeline/             Orchestration, file d'attente, fusion, post-traitement, import
  Recording/            Capture micro et système, écriture deux voies, activité du micro
  Speakers/             Corrections de diarisation, bibliothèque de voix, rechercher-remplacer
  Intelligence/         Modèle local, service externe optionnel, recherche sémantique
  Automation/           Serveur MCP, scripts de fin de traitement, import en ligne
  Export/               TXT, MD, JSON, SRT, VTT, CSV, TSV, RTTM, DOCX, PDF, FCPXML, gabarits
Vendor/FluidAudio/      Dépendance embarquée (voir plus bas)
```

### Pipeline

```
Fichier (audio ou vidéo)
  → démultiplexage et normalisation      AVFoundation, repli FFmpeg
  → détection de parole (optionnelle)    Silero VAD, silences écartés puis horodatages replacés
  → diarisation                          segmentation + embeddings + PLDA + VBx
  → transcription                        Parakeet TDT, horodatage au mot
  → fusion et post-traitement            attribution mot→locuteur, lexique, nettoyage
  → persistance                          SQLite WAL + FTS5
  → rendu                                éditeur, timeline, exports, recherche
```

Chaque étape écrit un point de reprise en base : tuer l'application en plein traitement puis
la relancer propose de reprendre là où le travail s'était arrêté, sans rien recalculer.

### Moteurs

Les moteurs sont derrière deux protocoles Swift (`TranscriptionEngine`, `DiarizationEngine`)
pour pouvoir changer d'implémentation sans toucher au reste de l'application.

- **Transcription** : Parakeet TDT 0.6B v3 (NVIDIA, CC-BY-4.0) en CoreML. Ponctuation,
  majuscules et horodatage au mot fournis nativement, et pas d'hallucination sur les silences,
  contrairement aux décodeurs génératifs.
- **Diarisation** : réimplémentation CoreML du pipeline pyannote community-1 (segmentation,
  décodage powerset, embeddings, transformation PLDA, agrégation VBx).

Les deux passent par [FluidAudio](https://github.com/FluidInference/FluidAudio).

---

## Dépendances

| Dépendance | Version | Mode                                   |
| ---------- | ------- | -------------------------------------- |
| FluidAudio | 0.15.6  | **embarquée** dans `Vendor/FluidAudio` |
| GRDB.swift | 7.9+    | SwiftPM, dépôt distant                 |

FluidAudio est embarqué parce que son manifeste référence un artefact binaire distant
(`NemoTextProcessing.xcframework`) que SwiftPM ne parvient pas à télécharger sur ce poste :
il se bloque sur un accès au trousseau (`SecItemCopyMatching`) avant même d'ouvrir une
connexion. L'artefact a donc été téléchargé à part, **son empreinte SHA-256 vérifiée contre
celle déclarée dans le manifeste amont** (`76d0ee9a…52d85f`), puis placé dans
`Vendor/FluidAudio/Frameworks/`, et le `binaryTarget` bascule de `url:` vers `path:`.

Pour revenir à la dépendance distante quand l'environnement le permet, remettre dans
`TranscriberCore/Package.swift` :

```swift
.package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.15.6"),
```

et restaurer le `binaryTarget` d'origine dans le manifeste de FluidAudio.

### Rien d'autre

DOCX est écrit directement en OpenXML (l'archive ZIP est produite en une centaine de lignes),
le PDF est composé avec CoreText, la recherche sémantique utilise le moteur linguistique du
système, et l'analyse passe par le modèle de langue de macOS. Aucune de ces fonctions
n'ajoute de dépendance ni n'ouvre de connexion. Les moteurs d'analyse facultatifs (Ollama, une
API par clé, `claude` ou `codex`) ne sont pas des dépendances : l'application les utilise s'ils
sont là et que vous les avez choisis, et ne les installe jamais.

### FFmpeg

AVFoundation couvre MP3, WAV, M4A, AAC, FLAC, AIFF, CAF, MP4, MOV, M4V et MPEG-TS. Les autres
conteneurs (MKV, WebM, AVI, WMV, FLV, OGG/Opus, WMA) passent par FFmpeg. En développement, le
binaire du système est utilisé s'il existe ; pour la distribution, déposer `ffmpeg` et
`ffprobe` dans le bundle (`Contents/Resources/bin/`) et les signer avec l'application.

---

## Confidentialité

- Le traitement fonctionne en mode avion, une fois les modèles téléchargés.
- Le service d'analyse externe, quelle que soit sa forme, reste désactivé par défaut ; activé, il
  annonce avant tout appel si le contenu quitte la machine, et `transcriber network` en fait
  l'inventaire.
- Aucun compte, aucune télémétrie, aucun identifiant persistant transmis.
- Les fichiers sources ne sont jamais copiés hors de l'espace de travail
  (`~/Library/Application Support/com.boldhouse.transcriber/` par défaut).
- L'audio normalisé d'un fichier est supprimable en conservant sa transcription.
- La bibliothèque de voix se purge intégralement en une action.

L'identifiant de bundle `com.boldhouse.transcriber` est figé : il porte les préférences, les
autorisations TCC et le trousseau. En changer après distribution ferait perdre à chaque
utilisateur ses réglages et ses autorisations.

---

## Autorisations système

Le micro et le son du système passent par TCC, qui identifie l'application par sa signature.

- **Micro.** L'accès est demandé au premier enregistrement. Sous runtime durci, il exige en
  plus l'entitlement `com.apple.security.device.audio-input` : sans lui, la capture démarre
  sans la moindre erreur et n'enregistre que du silence.
- **Son du système.** ScreenCaptureKit réclame l'autorisation d'enregistrement de l'écran,
  qui ne prend effet qu'au lancement suivant.
- **Signature.** Une signature ad hoc change d'empreinte à chaque compilation, et TCC révoque
  alors l'autorisation sans rien signaler : l'application paraît autorisée et n'entend rien.
  Le projet est donc signé avec un certificat Apple Development, dont le critère
  d'identification (identifiant de bundle et certificat) reste stable d'une compilation à
  l'autre. Si les autorisations semblent malgré tout ignorées, repartir de zéro :

```bash
tccutil reset Microphone com.boldhouse.transcriber
tccutil reset ScreenCapture com.boldhouse.transcriber
```

L'écran d'enregistrement affiche l'état de ces autorisations et prévient au bout de cinq
secondes si une source ne délivre rien ou seulement du silence.

---

## Distribution

L'application est prévue pour une distribution hors App Store : runtime durci, sans bac à
sable (pour lire les fichiers déposés où qu'ils soient et lancer FFmpeg). Avant diffusion :

```bash
codesign --force --options runtime --sign "Developer ID Application: …" Transcriber.app
xcrun notarytool submit Transcriber.zip --keychain-profile "…" --wait
xcrun stapler staple Transcriber.app
```

## Licences

Le code de ce dépôt appartient à son auteur. Les modèles et bibliothèques tiers gardent leur
licence : Parakeet TDT (CC-BY-4.0), pyannote community-1, FluidAudio (Apache 2.0), GRDB (MIT),
FFmpeg (LGPL/GPL selon la compilation retenue).
