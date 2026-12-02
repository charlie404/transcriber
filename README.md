# Transcriber

Transcriber transcrit l'audio et la vidéo sur le Mac et reconnaît qui parle (diarisation). La
transcription, la séparation des locuteurs et la recherche tournent sur le Neural Engine et le
processeur du Mac, sans compte ni télémétrie. La version 1.0 est gratuite, publiée par Noobgang
et distribuée hors App Store : un DMG signé Developer ID et notarisé par Apple, puis des mises à
jour Sparkle, depuis le dépôt public
[charlie404/transcriber-releases](https://github.com/charlie404/transcriber-releases).

Ce fichier dit ce que fait l'application, ce qu'il faut pour la compiler et la publier, et ce qui
a été mesuré. Le reste est ailleurs dans le dépôt :

| Fichier | Contenu |
|---|---|
| `CLAUDE.md` | pièges du code, conventions et invariants, à lire avant de modifier quoi que ce soit |
| `RELEASING.md` | publication d'une version : certificats, notarisation, flux Sparkle, sources de FFmpeg |
| `THIRD-PARTY-NOTICES.md` | composants tiers, versions, titulaires des droits et licences |
| `Site/README.md` | pages de téléchargement, servies par GitHub Pages depuis le dépôt public |
| `Vendor/FFmpeg/README.md`, `Vendor/Sparkle/README.md` | provenance et vérification des binaires embarqués |

## Configuration requise

Pour transcrire :

- un Mac à puce Apple. L'application n'est compilée que pour arm64 (`ARCHS: arm64` dans
  `project.yml`) : le moteur CoreML et le FFmpeg embarqué ne visent que ces puces, et les Mac
  Intel ne sont pas pris en charge ;
- macOS 14 ou ultérieur ;
- environ 505 Mo d'espace disque pour les deux modèles par défaut (transcription et
  diarisation), en plus de la bibliothèque.

Le résumé, le compte rendu, le titre et les mots-clés, la traduction et les questions sont
facultatifs et demandent l'un de ces moteurs :

- le modèle de langue de macOS, sur macOS 26 avec Apple Intelligence activé ;
- Ollama, sur le Mac ou sur le réseau ;
- une clé d'API Anthropic ou OpenAI ;
- Claude Code (`claude`) ou Codex CLI (`codex`), déjà installés et connectés au compte de
  l'utilisateur.

Sans aucun d'eux, la transcription, la diarisation, la recherche et l'export fonctionnent. Deux
fonctions ont leur propre exigence : le démarrage automatique de l'enregistrement au début d'un
appel demande macOS 14.2, et la recherche par le sens dépend des langues que couvre le moteur
linguistique du système : six sur macOS 27 (anglais, allemand, espagnol, français, italien,
portugais), relevé fait sur ce système.

## Installer l'application

Télécharger le DMG depuis https://github.com/charlie404/transcriber-releases/releases/latest,
l'ouvrir et glisser Transcriber sur le dossier Applications.

Au premier lancement, la fenêtre « Bienvenue dans Transcriber » vérifie la configuration du Mac,
liste les modèles requis avec leur taille et les télécharge depuis Hugging Face sur un clic, avec
progression, annulation et reprise d'un téléchargement interrompu. Quand une version antérieure a
laissé des modèles dans `~/Library/Application Support/FluidAudio/Models`, elle propose de les
vérifier et de les copier dans l'espace de travail, sans toucher à l'ancien dossier. Elle prépare
ensuite les modèles : à leur première utilisation, macOS les compile pour le Mac, ce qui prend
environ une demi-minute après l'installation, puis après chaque mise à jour de Transcriber ou de
macOS. La fenêtre se rouvre par Aide ▸ Bienvenue dans Transcriber.

Chaque modèle est figé sur un commit Hugging Face, et chaque fichier est vérifié (taille et
SHA-256) avant d'être rangé dans `Models/` de l'espace de travail (`ModelManifest.swift`). Les
tailles ci-dessous sont les sommes des octets du manifeste, en mégaoctets décimaux comme
l'application les affiche :

| Modèle | Rôle | Téléchargement |
|---|---|---|
| Parakeet TDT 0.6B v3 | transcription en 25 langues européennes, modèle par défaut | 483 Mo |
| Pyannote community-1 | diarisation | 22 Mo |
| Silero VAD | détection de parole, quand l'option qui écarte les silences est active | 1 Mo |
| Parakeet TDT-CTC 110M | transcription, anglais seulement | 227 Mo |
| Parakeet TDT 0.6B v2 | transcription, anglais seulement | 464 Mo |

Par la suite, Réglages ▸ Modèles télécharge et supprime ces modèles et reprend un téléchargement
interrompu. Quand « Autoriser le téléchargement des modèles » est actif (Réglages ▸
Confidentialité, actif par défaut), un modèle absent est aussi téléchargé dès qu'une transcription
en a besoin, et le téléchargement apparaît dans la file.

La commande `transcriber` s'installe par Transcriber ▸ Installer l'outil en ligne de commande…
(« Install Command Line Tool… » en anglais). L'application écrit `/usr/local/bin/transcriber`, un
script qui lance l'outil embarqué `Transcriber.app/Contents/MacOS/transcriber-cli` ; macOS demande
le mot de passe d'un administrateur quand le dossier l'exige, et Transcriber ne le voit jamais.
Réglages ▸ Automatisation montre l'état de la commande, la retire, et donne la commande du serveur
MCP et un fragment de configuration JSON prêts à copier.

Les mises à jour passent par Sparkle. Au deuxième lancement, Sparkle demande s'il peut chercher
une nouvelle version ; accepté, il le fait une fois par jour. Transcriber ▸ Rechercher les mises à
jour… cherche à la demande, et Réglages ▸ Général ▸ Mises à jour règle la vérification et le
téléchargement automatiques. Une mise à jour prête attend la fin d'un enregistrement en cours pour
relancer l'application. Une compilation Debug ne démarre pas Sparkle (`UpdaterController`) : la
copie Debug que pose `Scripts/install_app.sh` ne propose donc jamais la version publiée.

## Compiler depuis les sources

Le dépôt est développé avec Xcode 27.0 (SDK macOS 27) et XcodeGen 2.45.4. Le code emploie une API
de FoundationModels annotée macOS 27 (`LanguageModelError`, dans `LocalIntelligence.swift`) ; la
compilation avec un SDK plus ancien n'a pas été essayée.

```bash
# Projet Xcode, à régénérer après toute modification de project.yml
xcodegen generate

# Application
xcodebuild -project Transcriber.xcodeproj -scheme Transcriber -configuration Debug build

# Compilation, puis remplacement de /Applications/Transcriber.app (Debug par défaut, ou Release)
Scripts/install_app.sh

# Cœur métier et ligne de commande, sans Xcode
cd TranscriberCore
swift build --disable-keychain --disable-netrc
swift test  --disable-keychain --disable-netrc
```

`Transcriber.xcodeproj` est généré depuis `project.yml` et n'est pas dans le dépôt : toute
modification du projet passe par `project.yml`. Sans `--disable-keychain --disable-netrc`, SwiftPM
se bloque sur un accès au trousseau avant d'ouvrir la moindre connexion.

`Config/Signing.xcconfig` signe l'application avec le certificat « Apple Development: Charlie
Bitan (3GLT8CNTB5) » de l'équipe 7WQ87W86NJ. Sur un autre Mac, créer
`Config/Signing.local.xcconfig`, ignoré par git, avec son propre certificat Apple Development et
son équipe, puis relancer `xcodegen generate` :

```
CODE_SIGN_IDENTITY = Apple Development
DEVELOPMENT_TEAM = <identifiant de l'équipe>
```

Jamais la signature ad hoc. TCC identifie l'application par sa signature, et une signature ad hoc,
qui change à chaque compilation, fait perdre en silence les autorisations micro et enregistrement
d'écran (`CLAUDE.md`, « Signature »).

Après toute modification de l'application, `Scripts/install_app.sh` remplace la copie de
`/Applications`, celle que l'on lance vraiment. Le script refuse d'installer si la signature est
invalide ou si l'application ne veut pas quitter.

| Script | Rôle |
|---|---|
| `Scripts/install_app.sh [Debug\|Release]` | compile et remplace `/Applications/Transcriber.app` |
| `Scripts/release.sh` | prépare une version signée et notarisée (section « Publier une version ») |
| `Scripts/build_ffmpeg.sh` | reconstruit `ffmpeg` et `ffprobe` depuis l'archive signée de FFmpeg |
| `Scripts/patch_known_regions.py` | réinscrit les neuf langues dans le projet généré, lancé par `xcodegen generate` |
| `Scripts/demo_library.sh` | fabrique la bibliothèque de démonstration des captures d'écran, dans un espace jetable |
| `Scripts/demo_launch.sh` | lance l'application sur cette bibliothèque, avec des réglages isolés de ceux de l'auteur |
| `Scripts/probe_ui.sh` | relève l'état de l'interface pendant qu'elle paraît figée |

## Fonctions

Ce que fait la version 1.0, d'après le code.

### Importer

Glisser-déposer, dossier entier, dossier surveillé, « Ouvrir avec » et dépôt sur l'icône du Dock
(dossiers compris), service Finder « Transcrire avec Transcriber », proposé sur l'audio et la
vidéo, et trois actions Raccourcis : Transcrire un fichier, Rechercher dans les transcriptions,
Exporter une transcription. Un dossier surveillé qui disparaît ou devient illisible est signalé
par une notification et dans Réglages ▸ Général.

Fichier ▸ Importer depuis une adresse… récupère un média par son adresse web avec yt-dlp.
L'application installe yt-dlp dans `Tools/` de l'espace de travail et sait le mettre à jour ; un
exemplaire installé par un gestionnaire de paquets n'est jamais remplacé, l'application affiche
la commande à lancer.

macOS lit MP3, WAV, M4A, AAC, FLAC, AIFF, CAF, MP4, MOV, M4V et MPEG-TS. Le FFmpeg embarqué lit
MKV, WebM, AVI, WMV, FLV, OGG/Opus et WMA.

### Enregistrer

Micro, au choix du périphérique ou « Entrée par défaut du système » (un micro débranché est
oublié), son du système par ScreenCaptureKit, ou les deux : le micro va sur la voie gauche, le
système sur la droite, et chaque voie est diarisée à part pour que l'écho ne fusionne pas deux
personnes. Le son du système demande l'autorisation Enregistrement de l'écran, expliquée avant la
demande et valable au lancement suivant ; « Enregistrer le micro seul » démarre sans elle.

Pendant la capture : vumètres, texte en direct dans la langue de transcription réglée (dernières
minutes seulement), reprise automatique si le périphérique change, et alertes réévaluées toutes
les cinq secondes : micro qui ne livre rien ou que du silence, son du système absent, disque
presque plein, ou plein avec « Arrêter maintenant ». Le mode discret enregistre depuis la barre
des menus ; son icône se masque dans Réglages ▸ Général mais reste affichée tant qu'une capture
lancée depuis elle tourne.

L'enregistrement des appels (Réglages ▸ Automatisation ▸ Enregistrement des appels, macOS 14.2)
démarre trois secondes après qu'une autre application a pris le micro, et s'arrête une dizaine de
secondes après qu'elle l'a rendu. Siri et la dictée sont ignorés. Le réglage rappelle que
l'enregistrement d'une conversation exige souvent le consentement des participants ; sans
autorisation d'enregistrement de l'écran, la capture se replie sur le micro seul. L'icône de la
barre des menus passe au rouge pendant un appel enregistré, et couper l'option pendant l'appel
n'arrête pas la capture en cours, qui s'arrête avec l'appel.

### Transcrire

Parakeet TDT 0.6B v3 transcrit 25 langues européennes, avec ponctuation, majuscules et horodatage
de chaque mot. Sa précision varie selon la langue ; mesurée sur le corpus FLEURS (15 énoncés lus
par langue, langue imposée), elle se range en trois paliers :

| Mots erronés | Langues |
|---|---|
| moins de 10 % | allemand, anglais, bulgare, espagnol, français, italien, néerlandais, polonais, portugais, russe, tchèque, ukrainien |
| de 10 à 15 % | croate, estonien, finnois, roumain, slovaque |
| au-delà de 15 % | danois, grec, hongrois, letton, lituanien, maltais, slovène, suédois |

Sur une parole spontanée, les taux sont plus élevés. En grec, le modèle n'écrit jamais le sigma
final. Les modèles 110M et 0.6B v2 ne traitent que l'anglais : toute autre langue en sort sous
forme de mots anglais.

Le modèle multilingue peut basculer dans une autre langue au milieu d'un enregistrement et y
rester, le texte qu'il vient de produire entretenant l'erreur. La langue choisie dans les réglages
est transmise au moteur, et une passe de reprise repère les passages qui ont dérivé pour les
retranscrire séparément, hors du contexte fautif. Mesuré sur un podcast français de 28 minutes à
sept voix : 11,0 % du texte sortait en anglais, contre 1,8 % après, pour un surcoût de 16 % du
temps de traitement. Les passages réellement parlés en anglais sont conservés : la reprise n'est
retenue que si elle revient dans la langue du document sans perdre de contenu, et la passe
s'abstient si trop de passages paraissent étrangers, signe que l'hypothèse de langue est fausse.

Options de traitement : retrait des hésitations (des hésitations d'un mot, propres à la langue de
transcription), lexique personnel (qui ne remplace jamais un mot que le correcteur de macOS
connaît), mise à l'écart des silences avant transcription, mise à niveau du volume et réduction
du bruit. Le modèle par défaut et les unités de calcul s'appliquent au fichier suivant sans
relancer l'application, y compris au milieu d'un lot.

### Locuteurs

Fusion et scission de locuteurs, réattribution d'un segment, scission d'un segment au point de
lecture, seuils expliqués en langage courant, détection des paroles qui se chevauchent et des
passages inaudibles. « Relancer la diarisation seule » passe par la file, avec avancement et
annulation : les locuteurs sont recalculés à partir du texte actuel, les noms suivent les
locuteurs qui parlent aux mêmes moments, et les fusions, scissions, réattributions et relectures
sont remplacées.

La bibliothèque de voix reconnaît une personne d'un fichier à l'autre. « C'est une personne
connue… » mémorise une voix ; un locuteur sans empreinte vocale se rattache à une personne sans
reconnaissance future. « Nommer par le contexte » demande au modèle de langue les noms cités dans
la conversation (« bonjour Marie ») : un nom n'est proposé que s'il figure dans le texte, et les
propositions se cochent avant d'être appliquées.

### Relire et corriger

Lecture synchronisée au mot : un clic sur un mot place la lecture, ⌘-clic et ⇧-clic sélectionnent
des passages, Tab et Retour éditent au clavier. Vitesse de 0,5× à 3× sans changer la hauteur de la
voix, ⌥⌘← et ⌥⌘→ pour reculer ou avancer de trois secondes (⌘← et ⌘→ restent aux champs de
texte), pédale USB sans autorisation à accorder. La saisie d'un segment est enregistrée dès qu'on
le quitte ; Échap l'abandonne.

Rechercher et remplacer avec expressions régulières, marque-pages (⇧⌘B) et commentaires ancrés à
un instant, chapitres tirés des pauses, mode relecture qui ne parcourt que les passages douteux
(Marquer comme relu, Remettre à relire ; un passage corrigé ou réattribué sort de la liste).
Annuler (⌘Z) et Rétablir (⇧⌘Z) couvrent les corrections du texte et des locuteurs, les repères,
les chapitres, le remplacement global et la relecture.

### Retraiter sans perdre les corrections

Retraiter, relancer la diarisation, appliquer une autre piste audio ou « Transcrire à nouveau… »
depuis la bibliothèque demandent confirmation dès que la transcription porte des corrections, y
compris quand un retraitement précédent a échoué ou a été annulé. La version remplacée est
gardée : Plus ▸ Restaurer la version précédente… la ramène, et la version en place est mise de
côté à son tour, si bien qu'une restauration se défait de la même façon. Les trois versions les
plus récentes sont gardées, plus la dernière qui portait des corrections. Pendant le traitement
d'un fichier, sa transcription passe en lecture seule (repères et chapitres restent permis).

Dans la bibliothèque, « Transcrire » ne traite que les fichiers non terminés et « Transcrire à
nouveau… » refait ceux qui le sont ; sur une sélection mixte, les deux sont réunis sous un menu
« Transcrire ».

### Chercher

Recherche plein texte (SQLite FTS5) lancée à la frappe, à partir de deux caractères, dans les
transcriptions, les notes et les titres, avec des filtres par dossier (sous-dossiers compris),
étiquette, locuteur, langue, date et passages douteux. La recherche par le sens retrouve un
passage dont on a oublié les mots exacts ; elle passe par le moteur linguistique de macOS
(`NLEmbedding`), indexe chaque enregistrement à la fin de son traitement, attend la touche Retour
pour une requête modifiée, et dit pourquoi un résultat est vide (rien d'indexé, langue non
couverte, aucun passage assez proche).

### Analyser

L'onglet Analyse de l'inspecteur produit un résumé, un compte rendu (décisions, actions,
questions), un titre et des mots-clés, une traduction à copier ou enregistrer, et répond à une
question libre. L'onglet Discussion tient une conversation suivie sur l'enregistrement : les tours
précédents sont rappelés au modèle, les fils sont écrits en base, se renomment et se suppriment
après confirmation. Les instants cités dans une réponse se cliquent et la lecture s'y place. Le
résumé se modifie et suit le document dans les exports Markdown et JSON ; le compte rendu est
gardé avec l'enregistrement.

Chaque panneau dit quel moteur répond et si le contenu quitte le Mac, signale une réponse coupée
ou une transcription lue en partie, et porte un bouton Arrêter. Le modèle de macOS prévient pour
les langues qu'il ne revendique pas, qu'il s'agisse de la langue du fichier ou de la langue cible
d'une traduction. Il peut aussi refuser un passage qu'il juge sensible : c'est dit comme tel, et
non comme une panne du moteur.

Réglages ▸ Analyse choisit le moteur. Ollama liste ses modèles installés avec leur taille et en
télécharge un nouveau à la demande, avec progression ; c'est Ollama qui va le chercher.
Anthropic et OpenAI s'utilisent avec une clé d'API rangée dans le trousseau, une par fournisseur.
Claude Code et Codex CLI sont lancés en sous-processus avec le compte qui y est connecté, et
envoient la transcription à leur éditeur. Activer un service qui fait sortir les transcriptions
demande une confirmation qui nomme la destination. Un service activé répond à toutes les analyses,
y compris sur un Mac où le modèle de macOS fonctionne. « Tester le service » envoie une question
d'une ligne, sans transcription, pour vérifier la configuration.

### Exporter

TXT, Markdown, JSON, SRT, VTT, CSV, TSV, RTTM, DOCX, PDF, Final Cut Pro XML et marqueurs
Premiere ; les options sans effet sur le format choisi sont grisées. Trois gabarits sont
intégrés (compte rendu, citations, verbatim), et chaque fichier texte du dossier `Templates/` de
l'espace de travail en ajoute un : le nom du fichier donne celui du gabarit, son extension celle
de l'export. La feuille d'export liste les variables disponibles, et les gabarits sont aussi
proposés par Fichier ▸ Exporter la sélection.

L'export par lot ne remplace pas un fichier homonyme sans demander. L'export automatique, désactivé
par défaut, écrit chaque transcription terminée dans un dossier choisi, par exemple un coffre de
notes, sous un nom tiré d'un gabarit ; renommer l'enregistrement réécrit le même fichier.

### Bibliothèque

Dossiers imbriqués, renommés au double-clic : « Déplacer vers » propose les sous-dossiers, un
dossier se glisse sur un autre ou sur « Bibliothèque », et « Placer au premier niveau » le remonte.
Supprimer un dossier garde son contenu par défaut et s'annule par Édition ▸ Annuler. Les
étiquettes sont transversales : le menu Étiquette coche celles qui sont posées et en retire une
d'un fichier ou d'un lot, et la suppression d'une étiquette s'annule de la même façon. Déposer ou importer des
fichiers dans la vue d'un dossier ou d'une étiquette les y range.

Chaque enregistrement porte des notes libres, cherchables et reprises dans les exports Markdown et
JSON. La date affichée est celle de la prise de son, lue dans le fichier ou donnée par la capture,
et le tri se règle sur elle ou sur la date d'import. La sélection multiple (Maj ou Commande)
déplace, étiquette, transcrit ou supprime un lot. Dans la file, une ligne montre la progression du
téléchargement d'un modèle et le temps restant, et le menu contextuel d'une ligne en échec copie
son message d'erreur.

### Reprise après interruption

Chaque étape du pipeline écrit un point de reprise en base. Au lancement, toute la file
interrompue est proposée ; quitter pendant un traitement demande confirmation, et changer la
langue de l'interface, qui relance l'application, interrompt aussi les transcriptions, ce que
l'alerte annonce.

Après un plantage, une coupure ou un ⌘Q pendant une capture, l'audio est entier sur le disque mais
l'en-tête du fichier annonce une longueur nulle. L'application répare cet en-tête au lancement
suivant et propose chaque enregistrement retrouvé. Quitter pendant une capture la referme
proprement, et le Mac ne s'endort pas au milieu d'un traitement ou d'un enregistrement. Une
bibliothèque illisible au lancement ouvre un écran qui donne la cause et les issues.

### Aide intégrée

La fenêtre d'aide (Aide ▸ Aide Transcriber, ⌘?, ou le bouton en bas de la barre latérale) est
rangée en trois chapitres, Premiers pas, Au quotidien et Pour aller plus loin, avec une recherche
insensible aux accents, les raccourcis clavier et une section de dépannage (autorisations micro et
enregistrement d'écran, formats lus par FFmpeg, reprise après interruption). Elle est traduite
dans les neuf langues de l'interface.

## Langues

L'interface existe en neuf langues : anglais, français, espagnol, allemand, italien, portugais du
Brésil, néerlandais, japonais et chinois simplifié. Elle suit la langue du système ; Réglages ▸
Général ▸ Langue de l'interface en impose une autre et relance l'application, macOS ne choisissant
la localisation d'un bundle qu'au lancement.

Trois langues cohabitent, volontairement distinctes :

| Ce qui est en jeu | Langue employée |
|---|---|
| Libellés, messages, réglages | langue de l'interface |
| Transcription et diarisation | langue du fichier, détectée ou imposée dans les réglages |
| Résumé, compte rendu, titre et mots-clés | langue de la transcription analysée |
| Réponse à une question posée sur un fichier | langue de la question |

Un entretien allemand donne donc un compte rendu allemand, même sur une interface française. Les
traitements qui dépendent de la langue suivent la langue de transcription : le retrait des
hésitations s'appuie sur une liste par langue (les 25 langues du modèle multilingue, plus le
japonais et le chinois), et la recherche par le sens ne compare que des passages encodés par le
même modèle linguistique.

La ligne de commande et le serveur MCP restent en anglais : ce sont des surfaces destinées à des
programmes, qui ne doivent pas changer avec la langue de l'utilisateur.

Les traductions vivent dans `Transcriber/Localizable.xcstrings` et
`Transcriber/InfoPlist.xcstrings` pour l'application, et dans
`TranscriberCore/Sources/TranscriberCore/Resources/<langue>.lproj/Localizable.strings` pour le
cœur.

## Ligne de commande

Le cœur qui sert l'application alimente aussi une ligne de commande, pour le traitement par lot et
le chaînage avec d'autres outils. Dans l'application, l'exécutable s'appelle `transcriber-cli`
(`Contents/MacOS/transcriber-cli`) : sur un volume insensible à la casse, `transcriber` serait le
même fichier que l'exécutable `Transcriber` de l'interface. La commande installée par le menu
s'appelle `transcriber`, et `swift build` produit `TranscriberCore/.build/debug/transcriber`.

Sortie de `transcriber --help` :

```
USAGE
  transcriber transcribe <file|folder>...      Transcribe new or interrupted files
  transcriber list                             List the library
  transcriber search <query>                   Full-text search in transcripts and notes
  transcriber export <id>                      Export a transcript
  transcriber templates                        List the export templates
  transcriber speakers <id>                    Per-speaker statistics
  transcriber identify <id> [--apply]          Speaker names read from the transcript
  transcriber notes <id> [--set <text>|--clear]  Free-form notes attached to a recording
  transcriber summarize <id>                   Summary from the local model
  transcriber digest <id>                      Decisions, actions and questions
  transcriber chapters <id>                    Split into chapters
  transcriber semantic index [id]              Index transcripts for search by meaning
  transcriber semantic search <query>          Search by meaning
  transcriber compare <id> --with <model>      Compare two models on the same audio
  transcriber enhance <id>                     Level the loudness, reduce the noise
  transcriber record [output]                  Record microphone and/or system audio
  transcriber recover                          Add interrupted recordings to the library
  transcriber download <address>               Fetch the audio of an address (yt-dlp)
  transcriber downloader [install|remove]      Install or remove the yt-dlp binary
  transcriber models [install|remove] [id]     Manage models
  transcriber folders                          Folder tree of the library
  transcriber tags                             Tags and their use
  transcriber purge --older-than <days>        Delete old audio files, keep transcripts
  transcriber network                          List every connection the app can open
  transcriber mcp                              MCP server on standard input/output
```

L'aide complète liste aussi les options de transcription (`--model`, `--language`, `--speakers`,
`--threshold`, `--remove-fillers`, `--skip-silence`, `--normalize`, `--denoise`, `--force`,
`--allow-downloads`…), de sortie (`--format`, `--output`, `--template`, `--json`, `--quiet`) et
les autres (`--workspace`, `--sources`, `--seconds`…). Exemples :

```bash
transcriber transcribe entretien.mp4 --language fr --format srt -o entretien.srt
transcriber transcribe ./rushes --speakers 3 --json | jq '.[0].segments[0]'   # --json rend toujours un tableau
transcriber transcribe long.mp3 --language fr --repair-fragment 6   # reprise de la dérive de langue
transcriber transcribe long.mp3 --no-language-repair                # sans la reprise
transcriber record --sources both --seconds 600     # micro et système, deux voies
transcriber downloader install                      # pose yt-dlp dans l'espace de travail
transcriber search "chalutier" --json
transcriber semantic index && transcriber semantic search "financement des tramways"
transcriber compare 12 --with parakeet-tdt-ctc-110m # comparaison de deux modèles
transcriber summarize 12 && transcriber digest 12   # modèle de langue local
transcriber identify 12 --apply                     # noms des locuteurs lus dans le texte
transcriber notes 12 --set "Rappeler le témoin"
transcriber enhance 12 --normalize --denoise
transcriber export 12 --format docx -o entretien.docx
transcriber export 12 --template builtin.compteRendu
transcriber purge --older-than 90
transcriber network                                 # connexions que l'application peut ouvrir
```

La commande ne télécharge jamais un modèle d'elle-même : `--allow-downloads` l'autorise, et
`transcriber models install` le fait à la demande. Une valeur se résout dans cet ordre : option de
la ligne de commande, variable d'environnement (`TRANSCRIBER_WORKSPACE`, `TRANSCRIBER_MODEL`,
`TRANSCRIBER_LANGUAGE`, `TRANSCRIBER_SPEAKERS`, `TRANSCRIBER_THRESHOLD`,
`TRANSCRIBER_VOICE_THRESHOLD`, `TRANSCRIBER_CONFIG`), fichier `~/.config/transcriber/config.json`
ou celui que désigne `TRANSCRIBER_CONFIG`, puis valeur par défaut. Sans `--workspace` ni
`TRANSCRIBER_WORKSPACE`, la commande ouvre la bibliothèque réelle de l'utilisateur : pour un essai,
toujours la pointer sur un dossier jetable.

### Serveur MCP

`transcriber mcp` expose la bibliothèque à un agent local en JSON-RPC 2.0 sur l'entrée et la
sortie standard, avec onze outils : `list_recordings`, `get_transcript`, `search`, `get_summary`,
`set_notes`, `list_speakers`, `rename_speaker`, `merge_speakers`, `reassign_segment`,
`list_people` et `export_transcript`. Aucune socket réseau n'est ouverte : seul un processus lancé
par l'utilisateur peut dialoguer avec lui.

Configuration d'un client MCP, avec le chemin complet de la commande (une application lancée par
le Finder ne voit pas `/usr/local/bin` dans son `PATH`) et les arguments en tableau :

```json
{
  "mcpServers": {
    "transcriber": {
      "command": "/usr/local/bin/transcriber",
      "args": ["mcp"]
    }
  }
}
```

Ce fragment ouvre l'espace de travail par défaut. Réglages ▸ Automatisation donne le même, avec
`"--workspace"` et le chemin de l'espace de travail en cours ajoutés aux arguments, et le chemin du
binaire embarqué tant que la commande n'est pas installée.

## Confidentialité et réseau

Aucun compte, aucune télémétrie, aucun identifiant transmis. Une fois les modèles téléchargés, le
traitement fonctionne en mode avion. Le réseau ne sert qu'à cinq choses, toutes demandées : les
modèles, yt-dlp, le média désigné par son adresse, le service d'analyse externe et la recherche de
mises à jour. L'inventaire `Support/NetworkDisclosure.swift` les décrit en six lignes, le service
externe en occupant deux selon qu'il passe par une API ou par un outil en ligne de commande.
Réglages ▸ Confidentialité affiche cet inventaire, `transcriber network` l'imprime, et
`NetworkDisclosureTests` le compare aux adresses écrites dans le cœur : un appel réseau non déclaré
fait échouer la suite de tests.

| Sortie | Destination | Quand | Ce qui la coupe |
|---|---|---|---|
| `models` | huggingface.co et ses serveurs de fichiers (`*.hf.co`) | téléchargement d'un modèle depuis l'accueil, Réglages ▸ Modèles ou `transcriber models install` ; ou dès qu'une transcription manque d'un modèle, si le téléchargement automatique est permis | Réglages ▸ Confidentialité ▸ Autoriser le téléchargement des modèles, pour les téléchargements automatiques |
| `downloader` | github.com, release-assets.githubusercontent.com, objects.githubusercontent.com | installation ou mise à jour de yt-dlp, demandée dans l'application ou par `transcriber downloader install` | jamais automatique |
| `media` | le site de l'adresse collée, contacté par yt-dlp | import d'un média par son adresse | Réglages ▸ Automatisation ▸ Autoriser l'import depuis une adresse |
| `analysis` | api.anthropic.com, api.openai.com, un serveur Ollama local (127.0.0.1:11434) ou l'adresse saisie | résumé, compte rendu, question, titre, traduction ou nommage par le contexte avec le service externe activé | Réglages ▸ Analyse ▸ Service externe |
| `subscription` | l'éditeur de l'outil : Anthropic pour Claude Code, OpenAI pour Codex CLI | toute analyse quand l'un de ces outils est le fournisseur choisi | Réglages ▸ Analyse ▸ Service externe |
| `updates` | charlie404.github.io (liste des versions), puis github.com et ses serveurs de téléchargement | Rechercher les mises à jour, et une fois par jour si la vérification automatique a été acceptée ; la requête ne porte que les versions de Transcriber et de Sparkle | Réglages ▸ Général ▸ Mises à jour |

Un service d'analyse pointé sur `127.0.0.1` ouvre une connexion sans que rien ne sorte du Mac, et
l'application le distingue d'un service distant. Les panneaux d'analyse nomment le moteur qui
répond, et en orange la destination des analyses quand elles sortent du Mac.

Tout est écrit dans l'espace de travail, par défaut
`~/Library/Application Support/com.noobgang.transcriber/` (base `library.sqlite`, dossiers
`Media/`, `Recordings/`, `Models/`, `Exports/`, `Tools/`, `Templates/`), sauf ce que le système ou
un geste de l'utilisateur place ailleurs : les préférences, les caches de CoreML et de Sparkle sous
`~/Library/Caches/`, la commande `/usr/local/bin/transcriber` quand on l'installe, et les fichiers
exportés là où l'utilisateur les envoie.

Effacer :

- « Supprimer l'audio, garder le texte » demande confirmation, retire les copies de travail et
  garde la transcription, les notes et les analyses. L'original d'un fichier importé n'est jamais
  touché ; celui d'un fichier enregistré ou téléchargé par Transcriber n'est effacé que sur choix
  explicite. Un format que seul FFmpeg lit ne se relit plus jusqu'au prochain traitement.
- La suppression définitive d'un enregistrement laisse sur le disque l'original d'un fichier
  importé et efface celui d'un fichier enregistré ou téléchargé par Transcriber.
- Réglages ▸ Confidentialité ▸ Conservation supprime les audios au-delà de 30, 90 ou 180 jours ou
  d'un an, au lancement puis une fois par jour. Seules les copies de travail partent, jamais les
  originaux importés ni les enregistrements faits avec Transcriber ; « Appliquer maintenant » se
  confirme.
- La bibliothèque de voix s'efface entièrement en une action, depuis la vue des personnes.

L'identifiant de bundle `com.noobgang.transcriber` est figé : il porte les préférences, les
autorisations TCC et le trousseau, et en changer ferait perdre à chaque utilisateur ses réglages
et ses autorisations.

## Autorisations système

L'application tourne sous runtime durci, sans bac à sable : elle lit les fichiers déposés où
qu'ils soient et lance FFmpeg, yt-dlp et les scripts de fin de traitement
(`Transcriber/Transcriber.entitlements`). Le micro et le son du système passent par TCC, qui
identifie l'application par sa signature.

- Micro. L'accès est demandé au premier enregistrement. Sous runtime durci, il exige en plus
  l'entitlement `com.apple.security.device.audio-input`, pour l'application comme pour la commande
  (`Transcriber/TranscriberCLI.entitlements`, puisque `transcriber record` capte le micro) : sans
  lui, la capture démarre sans erreur et n'enregistre que du silence.
- Son du système. ScreenCaptureKit réclame l'autorisation d'enregistrement de l'écran, qui ne
  prend effet qu'au lancement suivant.
- Signature. Une signature ad hoc change d'empreinte à chaque compilation, et TCC révoque alors
  l'autorisation sans rien signaler. Le passage de la signature de développement à la signature
  Developer ID fait aussi redemander ces autorisations une fois (`RELEASING.md`, « Autorisations
  TCC après le passage à la version Developer ID »).

Si l'application paraît autorisée mais n'enregistre que du silence, repartir de zéro :

```bash
tccutil reset Microphone com.noobgang.transcriber
tccutil reset ScreenCapture com.noobgang.transcriber
```

## Mesures

Relevé sur un MacBook Pro à puce Apple, binaire compilé en Release, dialogue français à deux voix,
sauf la dernière ligne.

| Mesure | Relevé |
|---|---|
| 3 h 04 d'audio, pipeline complet | 3 min 02 (≈ 60× le temps réel, soit 1 h en ~1 min) |
| Pic mémoire sur 3 h 04 | 1,07 Go |
| Recherche plein texte sur 5 000 segments | 19 ms |
| Diarisation d'un dialogue à deux voix | 2 locuteurs, alternance exacte, aucune dérive sur 3 h |
| Reprise après `kill -9` | base intègre, diarisation non recalculée (62 s au lieu de 182 s) |
| Dérive de langue, podcast français de 28 min à sept voix | 11,0 % → 1,8 % de texte hors langue |

## Architecture

```
Transcriber/            Application SwiftUI : App/, Views/, ViewModels/, Help/, Resources/
TranscriberCore/        Cœur métier, testable, partagé avec la ligne de commande et le serveur MCP
  Model/                Types persistés (Recording, Segment, Word, Speaker, Person…)
  Database/             GRDB : schéma, migrations, FTS5, dossiers, étiquettes, discussions, versions précédentes
  Audio/                Inspection, normalisation, FFmpeg, mise à l'écart des silences, niveau et débruitage
  Engines/              Protocoles des moteurs, implémentations CoreML, catalogue et manifeste des modèles
  Pipeline/             Orchestration, file, fusion, post-traitement, reprise de langue, import, dossier surveillé
  Recording/            Capture micro et système, écriture deux voies, surveillance, détection des appels
  Speakers/             Corrections de diarisation, bibliothèque de voix, rechercher-remplacer
  Intelligence/         Modèle de macOS, services externes et outils en ligne de commande, recherche par le sens
  Automation/           Serveur MCP, commande installée, yt-dlp, pédale, scripts de fin de traitement
  Export/               TXT, MD, JSON, SRT, VTT, CSV, TSV, RTTM, DOCX, PDF, FCPXML, gabarits
  Support/              Espace de travail, inventaire réseau, signalement, ressources, erreurs
  Sources/transcriber-cli/   Exécutable de la ligne de commande
Vendor/FluidAudio/      Transcription et diarisation CoreML, embarqué
Vendor/Sparkle/         Cadriciel de mise à jour et ses outils, embarqué
Vendor/FFmpeg/          ffmpeg et ffprobe compilés en LGPL, embarqués
Design/                 Icône, fond du DMG, scénarios de démonstration, images du site
Scripts/                Installation, publication, FFmpeg, post-traitement du projet généré
Site/                   Pages de téléchargement, publiées dans le dépôt public
```

Règle de placement : toute logique testable va dans `TranscriberCore`, l'application ne garde que
la présentation et l'état d'interface.

### Pipeline

```
Fichier (audio ou vidéo)
  → démultiplexage et normalisation      AVFoundation, repli FFmpeg
  → détection de parole (facultative)    Silero VAD, silences écartés puis horodatages replacés
  → diarisation                          segmentation, empreintes, PLDA, VBx
  → transcription                        Parakeet TDT, horodatage au mot
  → fusion et post-traitement            attribution mot→locuteur, lexique, hésitations
  → persistance                          SQLite en mode WAL, FTS5
  → rendu                                éditeur, chronologie, exports, recherche
```

Chaque étape écrit un point de reprise en base : tuer l'application en plein traitement puis la
relancer propose de reprendre là où le travail s'était arrêté.

### Moteurs

Les moteurs sont derrière deux protocoles Swift, `TranscriptionEngine` et `DiarizationEngine`, pour
changer d'implémentation sans toucher au reste. La transcription utilise Parakeet TDT (NVIDIA) en
CoreML : ponctuation, majuscules et horodatage au mot sont natifs, et le décodeur n'hallucine
presque pas sur les silences, contrairement aux décodeurs génératifs. La diarisation réimplémente
en CoreML le pipeline pyannote community-1 : segmentation, décodage powerset, empreintes vocales,
transformation PLDA et agrégation VBx. Les deux passent par
[FluidAudio](https://github.com/FluidInference/FluidAudio).

## Tests

```bash
cd TranscriberCore
swift test --disable-keychain --disable-netrc
swift test --disable-keychain --disable-netrc --filter testRemovesFillers   # cas dont le nom correspond
```

La suite XCTest vit dans `TranscriberCore/Tests/TranscriberCoreTests/`. `CoreTests.swift` porte la
couverture d'origine : fusion des mots et des locuteurs, post-traitement du texte, base, opérations
sur les locuteurs, exports, bibliothèque de voix, chevauchements et passages inaudibles, mise à
niveau et débruitage, recherche, organisation, serveur MCP, écriture deux voies, extraction de
canal, reprise de dérive de langue. Les non-régressions vivent dans un fichier par domaine :

| Fichier | Domaine |
|---|---|
| `AudioRegressionTests` | alignement des deux voies, pannes de capture, fichiers multicanaux, réduction de bruit |
| `AutomationRegressionTests` | verrou de téléchargement, scripts de fin de traitement, frontière MCP, ligne de commande |
| `AppShellRegressionTests` | enregistrement automatique des appels, reprise des préférences, couleur des étiquettes |
| `DistributionRegressionTests` | commande installée, configuration MCP, modèles du premier lancement, signalement et journal de diagnostic |
| `ExportRegressionTests` | collisions de noms, échappement des formats, sous-titres, PDF, marqueurs Premiere, gabarits, export automatique et par lot |
| `IntelligenceRegressionTests` | analyse : choix du moteur, langue de la réponse, recopie de la transcription, instants cités, clés d'API, Ollama, budgets de la fenêtre, noms des locuteurs |
| `InterfaceRegressionTests` | décisions du volet de détail : inspecteur, sélection, corrections avant retraitement |
| `LanguageRegressionTests` | détection et consigne de langue, lexique, hésitations |
| `LibraryRegressionTests` | cibles d'une action, résumé et notes, suppression de l'audio et des enregistrements, conservation, dossiers, étiquettes, bibliothèque illisible |
| `LibraryInterfaceRegressionTests` | progression affichée, confirmations, écrans vides de la bibliothèque, de la recherche et de l'enregistrement |
| `ModelsWorkspaceRegressionTests` | import, dossier surveillé, catalogue et installation des modèles, déplacement de l'espace de travail |
| `NetworkDisclosureTests` | inventaire réseau comparé aux adresses du code |
| `PipelineRegressionTests` | points de reprise, traitement en flux, file et ses annonces, moteurs, dossier surveillé |
| `PowerRegressionTests` | verrou de veille pendant un travail long |
| `RecoveryRegressionTests` | reprise d'un enregistrement que l'application n'a pas refermé |
| `SearchRegressionTests` | recherche plein texte : japonais et chinois, filtres, titres ; piste audio choisie |
| `SemanticSearchRegressionTests` | recherche par le sens : classement, seuil, index, motifs d'un résultat vide |
| `SpeakerRegressionTests` | corrections des locuteurs, annulation et rétablissement, relecture, copie restaurable avant retraitement |
| `StreamImportRegressionTests` | import par adresse : échecs, messages du téléchargeur, âge de yt-dlp |

Un test qui lance la ligne de commande passe par `cliEnvironment` (`AutomationRegressionTests`),
qui la pointe sur un espace de travail temporaire : sans lui, la suite ouvrirait la bibliothèque
réelle du poste.

## Dépendances

| Dépendance | Version | Mode |
|---|---|---|
| FluidAudio | 0.15.6 | embarquée dans `Vendor/FluidAudio` |
| GRDB.swift | 7.9 ou ultérieure (7.11.1 dans `Package.resolved`) | SwiftPM, dépôt distant |
| Sparkle | 2.10.0 | embarquée dans `Vendor/Sparkle` |
| FFmpeg (`ffmpeg`, `ffprobe`) | 9.0.2, LGPL | compilé par `Scripts/build_ffmpeg.sh`, embarqué depuis `Vendor/FFmpeg/bin` |

### FluidAudio

Le manifeste de FluidAudio référence un artefact binaire distant,
`NemoTextProcessing.xcframework`, que SwiftPM ne parvient pas à télécharger sur le poste de
développement : il se bloque sur un accès au trousseau (`SecItemCopyMatching`) avant d'ouvrir une
connexion. L'artefact a été téléchargé à part, son empreinte SHA-256 vérifiée contre celle du
manifeste amont (`76d0ee9a…52d85f`), puis placé dans `Vendor/FluidAudio/Frameworks/` ; le
`binaryTarget` pointe vers ce `path:` au lieu de l'`url:` d'origine. Le reste de
`Vendor/FluidAudio` est un miroir de l'amont en 0.15.6, à ne pas modifier.

### Sparkle

Le paquet SwiftPM de Sparkle n'est lui aussi qu'un `binaryTarget` téléchargé, bloqué de la même
façon : `Vendor/Sparkle` garde le cadriciel et les outils `generate_appcast`, `sign_update` et
`generate_keys` de l'archive officielle 2.10.0, sans modification. Le flux est lu à
`https://charlie404.github.io/transcriber-releases/appcast.xml` (`SUFeedURL`). La clé publique
EdDSA est inscrite dans `project.yml` (`SUPublicEDKey`) ; la clé privée correspondante vit dans le
trousseau du Mac de publication (`RELEASING.md`, « Clés EdDSA de Sparkle »).

### FFmpeg

AVFoundation couvre les formats courants ; MKV, WebM, AVI, WMV, FLV, OGG/Opus, WMA et l'import par
adresse passent par FFmpeg. `ffmpeg` et `ffprobe` 9.0.2 sont compilés depuis l'archive signée de
ffmpeg.org par `Scripts/build_ffmpeg.sh`, pour arm64 et macOS 14 : décodage audio seul, sans réseau
ni composant GPL ou non libre, liés statiquement aux bibliothèques de FFmpeg et ne dépendant que de
`libSystem` et `libz` de macOS. `project.yml` les copie dans `Contents/Resources/bin`.
`FFmpegTool` les cherche dans l'application, puis dans `/opt/homebrew/bin`, `/usr/local/bin` et
`/opt/local/bin`.

La LGPL impose de publier, au même endroit que chaque DMG, les sources exactes de ces binaires et
ce qui sert à les compiler : chaque release porte l'archive `ffmpeg-9.0.2.tar.xz` et sa signature
`.asc`, `build_ffmpeg.sh` et le README de `Vendor/FFmpeg` (ligne de configuration), et
`Scripts/release.sh` refuse une publication sans l'archive. La page d'où l'on télécharge porte la
phrase que demande ffmpeg.org/legal.html, avec le lien vers ces sources. Le détail de la compilation, des composants retenus et des
obligations est dans `Vendor/FFmpeg/README.md`.

### Ce qui n'est pas une dépendance

DOCX est écrit directement en OpenXML, le PDF est composé avec CoreText, la recherche par le sens
utilise le moteur linguistique du système, et l'analyse locale le modèle de langue de macOS. Les
moteurs d'analyse facultatifs (Ollama, une API par clé, `claude` ou `codex`) ne sont pas des
dépendances : l'application les utilise s'ils sont là et choisis, et ne les installe jamais.
yt-dlp n'est pas livré : l'application le télécharge à la demande, vérifie son empreinte SHA-256
contre la liste publiée avec la version, et le range dans l'espace de travail.

## Publier une version

`Scripts/release.sh` prépare une version dans `build/release/<version>/` : vérification des
prérequis (identité Developer ID, profil de notarisation, clé EdDSA, numéro de build supérieur à
ceux du flux en ligne, sources de FFmpeg), archive Release arm64, signature de chaque code de
l'intérieur vers l'extérieur avec runtime durci, horodatage et entitlements explicites,
vérification des entitlements effectifs (`audio-input` présent, `get-task-allow` absent),
notarisation et agrafage de l'application puis du DMG, et ajout de la version au flux Sparkle.

```bash
Scripts/release.sh --help        # options et variables d'environnement
Scripts/release.sh --dry-run     # essai complet, signé avec le certificat de développement
```

L'essai `--dry-run` suit le même chemin sans notarisation ni agrafage, dans
`build/release/<version>-dry-run/`, et transforme en avertissements ce qui arrêterait une
publication. C'est l'essai à lancer avant chaque publication, et tant que le certificat Developer
ID n'existe pas. L'envoi du DMG et des sources de FFmpeg sur GitHub, la publication du flux et
l'étiquette git restent des gestes manuels : `RELEASING.md` donne la procédure complète et les
prérequis à poser une seule fois. Les pages de `Site/` se publient à part (`Site/README.md`).

## Signaler un problème

Aide ▸ Signaler un problème… ouvre dans le navigateur un nouveau signalement sur
https://github.com/charlie404/transcriber-releases/issues/new, prérempli avec les versions de
Transcriber et de macOS. Rien ne part de l'application : le signalement s'envoie depuis GitHub, ce
qui demande un compte, et il est public. Aide ▸ Exporter un journal de diagnostic… écrit un fichier
texte à joindre : versions, réglages utiles au diagnostic, messages de l'application des
dernières 24 heures, dernier rapport de plantage des 30 derniers jours. Il ne contient aucune
transcription, et les chemins du dossier personnel y commencent par `~`.

## Licences

Le code de Transcriber est publié sous licence MIT (`LICENSE`), © 2026 Noobgang. Ce qui vit dans
`Vendor/` garde la licence de son projet d'origine. L'icône de l'application (`Design/AppIcon`) et
le nom « Transcriber » qui l'accompagne désignent la version publiée par Noobgang et ne sont pas
couverts par la licence MIT. Une version modifiée et redistribuée prend un autre nom et une autre
icône.

Les composants tiers gardent leur licence : FluidAudio (Apache 2.0), GRDB.swift (MIT), Sparkle
(MIT, avec des parties sous BSD-2-Clause et zlib), FFmpeg (LGPL 2.1 ou ultérieure). Les modèles,
téléchargés à la demande et non livrés avec l'application, sont sous CC BY 4.0 pour Parakeet
(NVIDIA) et pour pyannote speaker-diarization-community-1, dans le périmètre que fixe le
`NOTICE.md` de la conversion CoreML, et sous MIT pour Silero VAD. `THIRD-PARTY-NOTICES.md` donne
la liste complète, avec les composants intégrés à FluidAudio, les titulaires des droits et les
citations demandées. Dans l'application, Aide ▸ Mentions et licences affiche les textes intégraux,
livrés dans `Contents/Resources/Licenses`.
