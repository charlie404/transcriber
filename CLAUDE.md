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

# Compilation + remplacement de la copie de /Applications (Debug par défaut)
Scripts/install_app.sh

# Cœur métier et CLI, sans Xcode
cd TranscriberCore
swift build --disable-keychain --disable-netrc
swift test  --disable-keychain --disable-netrc
swift test  --disable-keychain --disable-netrc --filter testRemovesFillers

# Publication : essai complet signé avec le certificat de développement, sans notarisation
# (procédure entière et prérequis dans RELEASING.md)
Scripts/release.sh --dry-run
```

`--disable-keychain --disable-netrc` n'est pas décoratif : sans ces options, SwiftPM
se bloque sur un accès au trousseau (`SecItemCopyMatching`) avant même d'ouvrir une
connexion réseau. Toujours les passer.

## Structure

```
Transcriber/            Application SwiftUI : Views/, ViewModels/, App/, Help/
TranscriberCore/        Cœur métier, testable, partagé avec la CLI et le serveur MCP
  Model/ Database/ Audio/ Engines/ Pipeline/ Recording/ Speakers/ Intelligence/
  Automation/ Export/ Support/
  Sources/transcriber-cli/   Binaire `transcriber-cli`, installé comme commande `transcriber`
                             (analyse d'arguments à la main)
Vendor/FluidAudio/      Dépendance embarquée (transcription + diarisation CoreML)
Vendor/FFmpeg/          ffmpeg et ffprobe LGPL, copiés dans Contents/Resources/bin, et leurs sources
Config/                 Identité de signature (Signing.xcconfig, surcharge locale ignorée)
Vendor/Sparkle/         Cadriciel de mise à jour et ses outils de publication
Scripts/                Post-traitement du projet généré, installation, publication, FFmpeg
Design/                 Icône, fond du DMG, images du site, bibliothèque de démonstration
Site/                   Pages de téléchargement servies par le dépôt public des versions
```

Règle de placement : toute logique testable va dans `TranscriberCore`, l'application
ne garde que la présentation et l'état d'interface. Ce qui vit dans `Transcriber/`
n'est ni testé ni accessible à la CLI.

## Pièges qui cassent en silence

Chacun de ces points a déjà coûté du temps, et aucun ne produit d'erreur visible.

**Réinstaller après toute modification de l'application.** `Scripts/install_app.sh`
compile puis remplace `/Applications/Transcriber.app`, la copie que l'utilisateur lance
vraiment. Sans cela, deux exemplaires cohabitent : une correction validée en développement
reste invisible, une capture d'écran envoyée pour signaler un défaut montre l'ancien code, et
l'on débogue une version qu'on n'a pas modifiée. Le script refuse d'installer si la signature
est invalide ou si l'application ne veut pas quitter, plutôt que d'écraser une copie qui
marche ou d'interrompre une capture en cours.

**Ne jamais éditer `Transcriber.xcodeproj` ni `project.pbxproj`.** Le projet est
généré, il est absent du dépôt, et toute modification est écrasée au prochain
`xcodegen generate`. Passer par `project.yml`.

**Localisation et projet généré.** XcodeGen ne déduit `knownRegions` que des dossiers
`.lproj` ; nos traductions d'application vivent dans des catalogues `.xcstrings`.
`Scripts/patch_known_regions.py` réinscrit les neuf langues, appelé automatiquement
par `options.postGenCommand`. Une langue ajoutée doit l'être aussi dans la liste
`REGIONS` de ce script, sinon Xcode ne produit que l'anglais.

**Signature.** Le projet est signé par certificat Apple Development, pas en ad hoc. L'identité vit
dans `Config/Signing.xcconfig`, qu'un autre Mac surcharge dans `Config/Signing.local.xcconfig`
(ignoré par git) ; elle ne doit pas revenir dans les réglages de `project.yml`, qui
l'emporteraient sur la surcharge.
Une signature ad hoc change d'empreinte à chaque compilation, TCC révoque alors les
autorisations micro et enregistrement d'écran sans rien signaler : l'application
paraît autorisée et n'enregistre que du silence. Ne pas basculer `CODE_SIGN_IDENTITY`
en ad hoc pour « simplifier la compilation ». Même effet sans l'entitlement
`com.apple.security.device.audio-input` sous runtime durci.

**Identifiant de bundle figé** (`com.noobgang.transcriber`) : il porte les
préférences, les autorisations TCC et le trousseau. En changer fait perdre à chaque
utilisateur ses réglages et ses autorisations. Il a été renommé une seule fois, depuis
`com.boldhouse.transcriber`, le 13 octobre 2026, avant toute publication. Une version de
développement antérieure range donc ses données sous l'ancien nom.

**FluidAudio est embarqué volontairement.** Son `binaryTarget` pointe vers un
`path:` local (`Vendor/FluidAudio/Frameworks/NemoTextProcessing.xcframework`, dont
l'empreinte SHA-256 a été vérifiée contre le manifeste amont) parce que le
téléchargement SwiftPM échoue sur ce poste. Ce n'est pas un bug à corriger en
remettant `url:`. Ne pas modifier le reste de `Vendor/FluidAudio` : c'est un miroir
de l'amont en 0.15.6, et il possède son propre `CLAUDE.md`, qui ne s'applique qu'à lui.
Son `.gitignore` amont porte une règle `scripts/` qui, sur un disque insensible à la
casse, attrape aussi son dossier `Scripts/` : celui-ci est suivi de force, et un fichier
qu'on y ajouterait réclamerait `git add -f`.

**Marge de la barre latérale : c'est l'alignement du cadre racine qui la tient.** Un
`.frame(minWidth:)` sans alignement **centre** son enfant dès que celui-ci dépasse la place
offerte. Une fenêtre plus étroite que ce cadre décale donc tout le contenu de la moitié du
dépassement, et ce décalage mange le retrait de tête de la barre latérale : la pilule de
sélection et le bandeau du bas viennent coller au bord gauche. Rien n'est comprimé ni tronqué,
tout est translaté, et la colonne garde sa largeur déclarée dans les cas fautifs comme dans les
autres. D'où le piège : chercher la cause du côté des largeurs de colonne ne mène à rien.
`alignment: .leading` sur le cadre de `TranscriberApp` envoie le débordement du côté du volet
de détail, qui sait se replier.

Corollaire à retenir : **relever le `minWidth` aggrave le défaut** au lieu de le corriger, car
il gonfle le contenu et augmente le dépassement dès que la fenêtre passe dessous (mosaïque,
Stage Manager, écran plus petit, fenêtre déjà ouverte quand le plancher change).

Le défaut est graduel, jamais binaire : la marge perd la moitié du dépassement. Une demi-marge
ressemble à s'y méprendre à une marge correcte sur une capture d'écran. Il faut donc la
**mesurer**, pas la juger : décoder la capture, relever l'abscisse du bord de la fenêtre et
celle où commence la pilule de sélection, et balayer plusieurs largeurs de fenêtre. Une série
de mesures fait apparaître la rampe ; l'œil, lui, valide des demi-marges.

**Deux `.fileImporter` sur la même vue s'annulent.** SwiftUI n'en retient qu'un, le dernier
appliqué : le bouton d'import de fichiers basculait son booléen et rien ne s'ouvrait, sans erreur
ni journal, tandis que l'import de dossier fonctionnait. Le défaut est propre au type de
présentation, pas à l'empilement en général : mesuré sur une application témoin de vingt lignes,
deux `.sheet` empilés répondent tous les deux, deux `.fileImporter` non. D'où un seul importateur
dans `RootView`, dont `allowedContentTypes` suit `AppModel.importTarget`. Un import nouveau se
branche sur cet état, il n'ajoute pas un second modificateur.

Corollaire de méthode : ce genre de panne ne laisse aucune trace, seule l'interrogation de
l'application par l'API d'accessibilité la constate. Cliquer le bouton puis compter les feuilles
de la fenêtre (`count of sheets of window 1`) distingue « rien ne s'ouvre » de « le panneau
s'ouvre mal », et une capture du panneau montre quel filtre s'applique vraiment : en mode
fichiers les médias sont sélectionnables, en mode dossier ils sont grisés.

**`.onDrag` sur une rangée de liste avale le clic posé sur le texte.** Le geste de glisser
prend pour cible le contenu dessiné : les clics tombant sur un glyphe ne parviennent jamais à la
sélection de la liste, ceux qui tombent sur l'icône ou sur le vide à droite du texte passent.
Cliquer sur le titre, ou sur la ligne « durée · format · date · langue », ne sélectionnait donc
rien, sans surbrillance, sans erreur et sans trace. Le piège tient à la forme de la zone morte :
elle épouse le texte, si bien que le défaut paraît intermittent et qu'on le croit lié au moment
du lancement plutôt qu'à l'endroit du clic. `.draggable` n'est pas l'issue, il avale les clics
tenus avec Maj ou Commande ; `.itemProvider` l'est, car il laisse la liste garder la souris et
ne lui fournit que la charge à glisser.

Corollaire de mesure : juger sur quelques clics ne montre rien, puisqu'un clic au milieu d'une
rangée tombe souvent dans le vide qui suit un titre court. Ce qui montre le défaut est un
**balayage** : cliquer sur toute la largeur d'une rangée par pas de 20 points, en remettant la
sélection ailleurs entre deux essais, et relever pour chaque abscisse si la rangée s'est
sélectionnée. La carte obtenue, prise puis morte puis prise, se lit d'un coup d'œil et se
compare entre deux versions du code. Deux précautions : relever la géométrie de la rangée à
chaque itération, car la colonne de la liste change de largeur selon qu'un enregistrement est
sélectionné ou non, et poster de vrais événements souris (`CGEvent`), car le `click at` de
System Events n'envoie qu'une action d'accessibilité, que les listes SwiftUI n'implémentent pas.

**Le moteur d'entrée signale un changement de configuration à son propre démarrage.**
`AVAudioEngineConfigurationChange` n'annonce pas que le casque a été débranché : le moteur en
publie un environ 150 ms après `start()`, avant que le tap n'ait livré son premier bloc. Le
traiter comme une coupure le relançait, et ce redémarrage publiait à son tour un changement :
sept relances par seconde, un tap démonté avant chaque premier bloc, un fichier réduit à son
en-tête de 4 096 octets, et un chronomètre qui tournait comme si tout allait bien. Une reprise
ne se déclenche donc que si le tap s'est réellement tu, constaté une demi-seconde plus tard.
Corollaire de méthode : rien dans l'application ne montre ce cycle, puisque chaque itération
recrée l'objet qui aurait pu en témoigner. Ce que l'OS publie sur le périphérique
(`kAudioDevicePropertyDeviceIsRunningSomewhere`), échantillonné depuis un autre processus
pendant l'enregistrement, le rend visible d'un coup : marche/arrêt toutes les deux secondes.

**L'horodatage d'un bloc capturé n'est pas exact à l'échantillon.** Mesuré sur un
enregistrement micro : l'horodatage du tap avance de 100 ms pour des blocs qui portent 85 ms
d'audio, puis rattrape d'un coup ; l'écart avec le fil des échantillons oscille de ±64 ms sans
qu'aucune trame ne manque. Replacer chaque bloc à la trame que son horodatage désigne comblait
donc du silence ou rognait des échantillons à presque chaque bloc, soit 30 000 trames abîmées
en 14 secondes : un grésillement continu. L'horodatage sert à poser le début d'une voie, ce qui
aligne micro et système puisqu'ils ne démarrent pas ensemble, et à rattraper une vraie coupure
au-delà de 250 ms ; entre les deux, les échantillons se suivent. Corollaire : l'ordre porte
désormais le montage, les blocs passent donc par une file à consommateur unique et non par une
tâche indépendante par bloc, qui ne garantit aucun ordre d'arrivée.

Corollaire de mesure : ce défaut ne s'apprécie ni à l'oreille ni en cherchant les zéros isolés
du fichier, qu'un signal réel produit naturellement en nombre. Ce qui le montre est le compte
des trames comblées et rognées, relevé dans l'écrivain pendant un enregistrement réel : il passe
de 30 000 à 0. Deux relevés identiques à la trame près, entre deux exécutions différentes,
disent au passage que la cause est arithmétique et non concurrente.

**Un pointeur pris dans `withUnsafeBufferPointer` ne survit pas à la fermeture.** La capture
d'audio système lisait la description du flux ainsi, hors de la portée du tableau : le format
devenait aléatoire, `AVAudioPCMBuffer` levait une exception Objective-C sur un format non-PCM,
et l'application tombait dès le premier bloc, sur la file de ScreenCaptureKit. Même famille de
piège juste à côté : `CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer` fait pointer la
liste sur la mémoire du `CMBlockBuffer` au lieu de la recopier ; le tampon rendu désigne de la
mémoire libérée dès que ce bloc est relâché. `CMSampleBufferCopyPCMDataIntoAudioBufferList`
copie, lui.

**Démonter une vue AppKit coûte plus cher que reconstruire du SwiftUI.** Dans le volet
de détail, l'intuition « moins de vues construites, donc plus rapide » est fausse et mène à
des corrections qui aggravent le défaut : mesuré sur un changement de sélection, supprimer une
passe de construction en la remplaçant par un état intermédiaire (`ProgressView`, état « pas de
transcription », `.id()` sur la vue) fait passer le gel du fil principal de 0,66 s à 1,0-1,7 s,
alors même que le nombre de vues de segment et de mot construites est divisé par deux. La
raison est dans le profil : chaque sous-arbre remonté passe par `addSubview` →
`viewDidMoveToSuperview` → `_setDefaultKeyViewLoop`, qui remet en page tout le sous-arbre
AppKit ; un `NSSplitViewController` (ce qu'est `.inspector`) s'y recrée entièrement. La règle
est donc : **garder les conteneurs montés et laisser SwiftUI réconcilier**. C'est pourquoi
`.inspector` reste attaché même sans transcription, et pourquoi `DocumentModel` lit son premier
instantané de façon synchrone plutôt que de laisser l'éditeur passer par son état vide.

Corollaire qui n'est pas une contradiction : un indicateur d'attente reste possible, à condition
de le **superposer** au sous-arbre monté au lieu de le mettre à sa place, et de rendre la main
une image avant de construire (`Task.sleep` d'une milliseconde dans le `.task`, sinon le voile et
le document partent dans la même transaction et rien n'est dessiné avant le travail). Mesuré sur
une transcription de 34 minutes, le gel le plus long passe de 242-279 ms à 121-130 ms, le travail
étant coupé en deux tranches séparées par une image ; sur un enregistrement de treize secondes,
166-191 ms contre 168-180 ms, soit aucun coût. Ce qui aggrave le défaut est le remplacement, pas
l'indicateur.

Même racine pendant la lecture : chaque publication de `currentTime` déclenche une passe de
contraintes de toute la fenêtre, soit 80 à 120 ms, quelle que soit la longueur de la
transcription. C'est pourquoi l'horloge est échantillonnée dix fois par seconde et non trente,
et pourquoi `SegmentView` et le fond de la chronologie sont `Equatable` : sans cela la lecture
consommait un cœur en continu. Le coût par battement, lui, n'a pas été résolu ; le remonter à
trente hertz sature de nouveau le fil principal.

Corollaire de mesure : juger à l'œil ne marche pas, et compter les constructions de vues non
plus. Ce qui compte est la durée pendant laquelle le fil principal ne répond plus. Elle se
mesure de l'extérieur, en interrogeant l'application par l'API d'accessibilité (ces requêtes
sont servies par son fil principal) après un clic synthétisé. Deux pièges de méthode : les
coordonnées d'une fenêtre changent entre deux essais, il faut retrouver les rangées par leur
libellé ; et `ps -o time` compte tous les fils, donc aussi le travail de la base, ce qui n'est
pas ce que l'utilisateur subit.

**Un réglage n'a de valeur que s'il atteint le code qui l'utilise.** Trois cas mesurés dans
ce dépôt, tous muets. Le curseur « ressemblance minimale » était lu par le volet de détail et
par la bibliothèque de voix de l'application, mais `TranscriptionPipeline` reconstruisait son
service avec la valeur par défaut : déplacer le curseur ne changeait rien à l'endroit où il
compte, l'identification automatique en fin de traitement. La case « notifier en fin de
traitement », cochée par défaut, ne notifiait jamais, l'autorisation n'étant demandée que par
le `.onChange` de la bascule, qui ne se déclenche pas sur une valeur déjà active. Le menu
« exporter la sélection » exportait tous les enregistrements visibles. Aucun de ces défauts
ne produit d'erreur : l'interface promet, le code fait autre chose, et l'utilisateur conclut
que la fonction est inefficace. D'où la règle : après avoir ajouté ou modifié un réglage,
suivre sa valeur jusqu'au point d'usage réel, et écrire le test qui l'y observe (par exemple
`testConfiguredThresholdReachesTheAutomaticNaming`).

Règle symétrique : un réglage ne s'écrit que sur un geste de l'utilisateur, jamais à
l'affichage d'un écran. Deux cas mesurés. Ouvrir Réglages ▸ Analyse retenait un autre modèle
Ollama que celui réglé quand ce dernier manquait, et l'enregistrement de la configuration
entière désactivait le service de l'auteur. Et SwiftUI rappelle au lancement le setter d'un
`Binding` (`MenuBarExtra(isInserted:)`) avec la valeur déjà en place : l'assigner écrivait le
réglage dans les préférences à chaque lancement. Un setter n'écrit donc que si la valeur
change, et `Scripts/demo_launch.sh` signale toute préférence écrite pendant une séance.

**La fenêtre du modèle de langue est partagée entre l'invite et la réponse.** Mesuré sur le
modèle de macOS avec la même transcription allongée : une invite de 4 800 caractères rend un
compte rendu complet de 5 400 caractères ; à 6 800, la réponse tombe à 32 caractères, tronquée
faute de place ; à 8 800, l'appel échoue par dépassement. Un budget unique de transcription est
donc faux : il doit décroître quand la réponse attendue s'allonge, d'où `LocalIntelligence.Budget`
(compte rendu 4 000, résumé 6 500, question 5 500, titre 6 000). Le défaut est trompeur : une
réponse tronquée s'affiche comme une réponse courte, et rien ne dit qu'il en manquait la moitié.

**Le garde-fou du modèle juge l'invite autant que le contenu.** Sur un entretien français
consacré à la sécurité informatique des voitures, le compte rendu était refusé quatre fois sur
quatre, en moins d'une seconde, par « Detected content likely to be unsafe », alors que le résumé
du même fichier aboutissait : c'est l'invite qui fait basculer le verdict, d'où l'apparence d'une
panne visant une seule fonction. Le contenu n'est pas produit ici, il vient d'un fichier de
l'utilisateur et ne sort pas de sa machine : `LocalIntelligence` demande donc
`SystemLanguageModel(useCase:guardrails:)` avec `permissiveContentTransformations`, réglage prévu
pour la transformation d'un contenu fourni, et les quatre mêmes appels passent. Le refus reste
possible, il a son erreur à lui (`TranscriberError.contentRefused`, traduite) : le message brut du
système, en anglais et sans sujet, s'affichait sous « Échec du moteur » et faisait chercher le
défaut du côté du fichier.

Corollaire de mesure : le délai avant l'échec dit quelle étape a refusé. Une demi-seconde, c'est
l'invite qui a été écartée avant toute génération ; une vingtaine de secondes, c'est la réponse.
Les deux se corrigent différemment, et rien dans l'application ne les distingue. Ce qui les montre
est une sonde de cinquante lignes compilée à côté du projet, qui rejoue l'invite exacte hors de
l'interface et fait varier un facteur à la fois.

**Une consigne que le modèle ne sait pas suivre fait dérailler toute la réponse.** Elle n'est pas
ignorée : le modèle se rabat sur ce qu'il a sous les yeux, la transcription, et la recopie. Mesuré
sur la question libre, même transcription et même question française : « answer in the language of
the question » a rendu, quarante secondes plus tard, cinq mille caractères recopiés, quand « Write
your answer in French » a rendu la réponse attendue en neuf secondes. Même famille pour le compte
rendu : une invite qui posait quatre marqueurs sans dire ce qu'on voulait y lire faisait recopier
la transcription sous les marqueurs, jusqu'au dépassement de fenêtre. D'où deux règles. L'appelant
calcule la valeur attendue et la nomme (`answerLanguage` déduit la langue de la question, et
retombe sur celle du fichier plutôt que sur l'anglais du modèle) ; et l'invite décrit le contenu de
chaque section, pas seulement sa charpente, en interdisant la citation.

Le renforcement de l'invite ne suffit pas : la recopie tombe de deux fois sur quatre à une fois sur
quatre, jamais à zéro. Le tirage changeant à chaque appel, `respondWithoutQuoting` mesure la
réponse (`quotesTheTranscript` : moitié de lignes reprises telles quelles) et rejoue une fois. Ce
qui distingue les deux cas est net et se mesure : cent à six cents caractères pour une réponse,
cinq mille pour une recopie.

**Un repli n'est pas un choix.** Le service externe d'analyse n'était essayé que si le modèle
du système manquait. Sur un Mac où Apple Intelligence fonctionne, activer le service, choisir
Ollama et nommer un modèle ne changeait donc rien, sans un mot pour le dire : l'interface
promettait un choix, le code appliquait une hiérarchie. `AnalysisEngine.choice` tranche
désormais en un seul endroit, pour les quatre fonctions à la fois, et un service activé
l'emporte. Le motif est le même que celui du curseur de ressemblance et de la case de
notification : ce n'est pas le réglage qui manque, c'est le chemin entre lui et le code.

Corollaire de vérification : constater que l'analyse « marche » ne prouve rien, puisque les deux
moteurs répondent. Ce qui prouve le routage est extérieur à l'application, `ollama ps` montrant
le modèle chargé en mémoire pendant l'analyse.

**Un abonnement grand public ne donne pas d'API, mais sa ligne de commande la remplace.** Les
abonnements Claude et ChatGPT couvrent les applications, pas l'accès programmatique, qui se paie
à la clé. En revanche `claude` et `codex` s'authentifient avec l'abonnement lui-même : les lancer
en sous-processus donne une analyse payée par ce que l'utilisateur paie déjà, sans rien
contourner. Deux pièges mesurés. L'environnement transmis décide de tout : avec le seul `PATH`
de `ProcessRunner`, l'outil répond « Not logged in » alors que la même commande répond dans un
terminal ; il lui faut `HOME`, `USER`, `LOGNAME` et `TMPDIR` pour retrouver ses identifiants. Et
l'application n'hérite pas du `PATH` d'un terminal : lancée depuis le Finder elle ne voit pas
Homebrew, d'où la résolution de la commande par une liste de dossiers, et le chemin trouvé
affiché dans les réglages avant qu'on en ait besoin.

**Les modèles de langue ne se rangent pas dans l'espace de travail.** `ModelCatalog` télécharge
les modèles de transcription et de diarisation, dont l'application maîtrise le format ; un modèle
de langue se compte en gigaoctets et appartient à un démon déjà installé. `OllamaCatalog`
interroge donc `/api/tags` et déclenche `/api/pull` sur l'adresse configurée : l'application ne
joint jamais le registre elle-même, c'est Ollama qui va chercher le modèle. La lecture du flux de
téléchargement ligne à ligne est ce qui permet d'afficher une progression plutôt qu'un sablier de
plusieurs minutes.

Piège d'interface rencontré au passage : dans un formulaire, un `TextField` dont le libellé tient
sur deux lignes voit sa zone de saisie écrasée à droite, jusqu'à devenir invisible et
inutilisable. Le libellé reste court, l'exemple passe en filigrane (`prompt:`).

**Une date à la milliseconde ne classe pas des évènements rapprochés.** Les fils de discussion
étaient triés sur la date de leur dernier message. GRDB écrit les dates à la milliseconde : deux
fils touchés dans la même milliseconde se départagent alors par leur identifiant, donc par leur
date de création, et le fil qu'on vient de servir passe derrière celui qu'on a délaissé. Le test
échouait là où l'usage réel, plus lent, n'aurait rien montré avant longtemps. `conversations`
ordonne donc sur `MAX(chatMessage.id)`, strictement croissant par construction. Règle générale :
pour classer par récence, préférer une clé qui ne peut pas produire d'égalité à celle d'une
horloge tronquée.

**Une recherche sans critère n'est pas une recherche.** Sans jeton indexable, la recherche
filtrée retombe sur un parcours de `segment` : utile quand un filtre restreint le corpus
(« tous les passages incertains »), faux quand aucun critère n'est posé, où elle déversait la
bibliothèque entière sous un champ resté vide. Un champ vide, une lettre seule et la ponctuation
produisent le même néant : les trois se taisent désormais. Ce déversement en masquait un second,
que sa disparition a révélé : la frappe ne déclenchait aucune recherche, seule la validation le
faisait, et la liste pleine de résultats faux tenait lieu de preuve que le moteur répondait. La
recherche plein texte part donc à la frappe ; celle par le sens, qui calcule un vecteur et relit
tout l'index, attend la validation et le dit, plutôt que d'annoncer « aucun résultat » avant
d'avoir cherché.

Piège de mise en page rencontré au passage : `ContentUnavailableView` s'en tient à sa hauteur
idéale. Le `VStack` racine se repliait alors sur son contenu et le volet de détail centrait le
tout : la barre de contrôles descendait au milieu de la page dès que la liste se vidait, alors
qu'elle tenait le haut quand une `List` remplissait l'espace. Le défaut ne se voyait donc que
dans le mode où la liste était vide, ce qui faisait chercher la cause du côté de ce mode. D'où
le cadre `maxHeight: .infinity` sur l'état vide, et la règle : comparer le même écran dans son
état sain et dans son état fautif désigne la cause, une seule capture ne montre que le symptôme.

**Remplacer le sous-arbre d'un volet fait retomber la colonne voisine sur son `minWidth`.**
Un `HSplitView` logé dans la colonne de détail d'un `NavigationSplitView` rejoue la répartition
de son diviseur dès que le sous-arbre de l'un de ses volets est **remplacé**, et la colonne de
gauche atterrit alors sur son plancher. Mesuré sur la bibliothèque : 520 points au lancement,
240 dès le premier clic sur un enregistrement, moins d'une demi-seconde après ; sur la vue des
personnes, 400 puis 220. Rien ne la rétablit, ni la désélection, ni le masquage de l'inspecteur,
ni un glissement du diviseur, que la sélection suivante défait à son tour. D'où la règle : le
volet garde un socle monté et l'état sélectionné se **superpose** (`opacity` sur le socle,
`.overlay` pour le contenu), au lieu de trois branches d'un `ViewBuilder` qui se remplacent.

Corollaire de méthode : les trois causes qui viennent à l'esprit en lisant le code sont fausses.
Le `ViewThatFits` du filtre, qui passe du contrôle segmenté au menu, est la **conséquence** la
plus visible et non la cause ; l'inspecteur n'y est pour rien ; et envelopper la branche dans une
sous-vue ne corrige rien, car ce qui compte est que le sous-arbre soit remplacé, pas l'endroit où
le `if` est écrit. Ce qui a tranché est une application témoin de cent lignes et une ablation à
un facteur : retirer le `ViewThatFits`, puis l'inspecteur, laisse le défaut ; retirer le
`NavigationSplitView`, ou cesser de remplacer le sous-arbre, le supprime. Les deux conditions
sont nécessaires ensemble, et le témoin ne vaut que s'il porte la même imbrication : sans le
`NavigationSplitView` autour, il ne reproduit rien.

**Un onglet de plus peut tronquer la barre, et ça ne se voit pas dans sa propre langue.** Le
sixième panneau de l'inspecteur faisait déborder le contrôle segmenté : « Discussion » sortait du
cadre en français, et l'allemand aurait débordé bien avant. Les libellés sont donc devenus des
icônes, le nom restant porté par l'infobulle et par l'accessibilité. À retenir avant d'ajouter un
onglet : la largeur disponible se juge dans la langue la plus longue des neuf, jamais dans celle
où l'on développe.

**L'historique d'une conversation se prend sur la transcription, il ne s'y ajoute pas.** La
fenêtre est partagée entre invite et réponse : `Budget.history` (2 000 caractères) est retranché
de `Budget.answer` avant de condenser la transcription. Sans cette soustraction, un échange qui
s'allonge produirait d'abord une réponse tronquée, puis un appel refusé pour dépassement, sans
qu'aucun réglage n'ait changé et sans que rien ne le signale. Les tours rappelés sont les plus
récents, pris entiers : c'est le tour précédent qui donne son sens à « et lui ? », et une réponse
coupée au milieu d'une phrase se lit comme une affirmation que personne n'a faite.

**La commande embarquée ne s'appelle pas `transcriber`.** Le volume de démarrage de macOS
est insensible à la casse : `Contents/MacOS/transcriber` et `Contents/MacOS/Transcriber`, exécutable
de l'interface, sont le même fichier. La commande vit donc sous `Contents/MacOS/transcriber-cli`
(`CoreResources.commandLineExecutableName`), et la relance d'une copie isolée vise toujours ce nom :
déduite du nom de la copie, une copie nommée `transcriber` relançait l'interface. La commande
installée dans `/usr/local/bin` est un script de deux lignes qui fait `exec` vers ce binaire. Un
lien symbolique répond aussi (essayé avec `transcriber network`), mais lancé par un lien, un
exécutable voit `Bundle.main` dans le dossier du lien (mesuré pendant la préparation de la
distribution) : le script ne dépend pas de la façon dont chaque accès aux ressources résout ce
chemin.

**Un test sans espace de travail explicite ouvre la bibliothèque de l'utilisateur.** La CLI lit
`~/.config/transcriber/config.json` puis l'espace par défaut : des tests qui la lançaient sans
rien fixer ont appliqué des migrations en cours d'écriture à la vraie `library.sqlite` du poste de
développement. Tout test qui lance la CLI passe par `cliEnvironment` (`AutomationRegressionTests`),
qui retire les variables `TRANSCRIBER_*` héritées, pointe `TRANSCRIBER_CONFIG` sur un fichier vide
et `TRANSCRIBER_WORKSPACE` sur un dossier temporaire. Même règle pour un essai à la main : toujours
`--workspace` vers un dossier jetable.

**Un identifiant de migration est définitif.** GRDB tient une migration pour appliquée d'après son
seul nom. Les migrations de la version 1.0 (`rel-c1-manualEdits`, `rel-c2-jobQueue`…) gardent
donc leurs préfixes de chantier : des bibliothèques les portent déjà, et une migration renommée y
serait rejouée, échouerait sur une colonne existante et bloquerait toutes les suivantes. Une
migration nouvelle prend un nom nouveau, jamais celui d'une migration modifiée.

**Le moniteur d'appel se voyait lui-même.** `kAudioDevicePropertyDeviceIsRunningSomewhere` compte
tous les processus, Transcriber compris : une fois la capture automatique lancée, la propriété
restait vraie et l'enregistrement ne s'arrêtait jamais, et n'importe quel processus qui ouvrait le
micro (dictée, page web) en démarrait un. Les objets « processus » du HAL
(`kAudioHardwarePropertyProcessObjectList`, puis `kAudioProcessPropertyIsRunningInput`, son PID et
son identifiant de bundle) disent qui tient une entrée : `CoreAudioInputActivity` écarte ainsi ses
propres processus et les services d'Apple qui ne sont pas des appels. Lire chaque processus coûte
un aller-retour avec le service audio (45 processus, deux propriétés chacun : 14 ms) : la liste
n'est lue que quand un périphérique d'entrée tourne.

**FFmpeg et Sparkle sont embarqués comme FluidAudio, pour la même raison.** Le paquet SwiftPM de
Sparkle n'est qu'un `binaryTarget` téléchargé, et ce téléchargement se bloque sur ce poste :
`Vendor/Sparkle` en garde une copie intacte de la 2.10.0. FFmpeg vient de `Scripts/build_ffmpeg.sh`
(LGPL, décodage seul) ; publier ses sources avec chaque version est une condition de sa licence
(RELEASING.md). Dans le bundle, `Contents/Resources/bin` ne fait pas partie des dossiers où
`codesign` cherche du code imbriqué : FFmpeg y serait scellé comme une simple ressource, d'où sa
signature à part dans `Scripts/release.sh`. Sparkle, signé par la même équipe, se charge sous
runtime durci sans `disable-library-validation`, que l'application ne demande plus.

**Un `.inspector` imbriqué sous l'en-tête du volet de détail le faisait déborder.** Sa vue
scindée AppKit imposait une largeur minimale que le volet n'avait pas à la taille par défaut de
la fenêtre, et posait sur la forme d'onde une bande floue de la hauteur d'une barre d'outils.
Le volet range désormais l'inspecteur lui-même (`InspectorLayout`, testé) : à côté du texte
quand les deux tiennent, replié sinon, flottant par-dessus sur demande, toujours monté.

**Un raccourci de menu avec ⌘ passe avant le champ de texte qui a le focus.** ⌘← et ⌘→
reculaient et avançaient la lecture au lieu de déplacer le curseur en début et fin de ligne
pendant une correction. Les raccourcis de lecture sont sur ⌥⌘← et ⌥⌘→, qu'aucun champ de texte
n'utilise (`StandardKeyBinding.dict`). Avant d'ajouter un raccourci, le chercher dans ce fichier.

**Les menus visent le volet au premier plan et ne lisent que des états de transition.** Les
commandes de document passent par `focusedSceneValue` (`DetailController`) : lues sur la
sélection de la bibliothèque, ⌘R dans la fenêtre d'un enregistrement retraitait celui
sélectionné ailleurs. Et le corps d'un `Commands` est réévalué à chaque changement de ce qu'il
lit : lire l'avancement d'un travail le réévaluait deux fois par seconde pendant un traitement,
relecture du dossier des gabarits comprise. Les menus lisent un drapeau mis à jour aux seules
transitions.

**La confirmation avant de remplacer une transcription se décide sur le registre des
corrections, jamais sur le statut.** Un retraitement en échec ou annulé garde la transcription
corrigée avec le statut `failed` ou `cancelled`, et le clic suivant la remplaçait sans question.
`ReprocessRules` décide pour le volet comme pour la bibliothèque ; une base qui ne répond pas
fait demander, plutôt que retraiter un fichier dont on ne sait rien.

**Une entrée d'annulation refusée puis réinscrite tombe dans la pile opposée.** `NSUndoManager`
inscrit pendant un undo dans la pile de rétablissement : refuser un ⌘Z pendant un traitement en
réinscrivant le jeton faisait sauter la correction au ⌘Z suivant. `DocumentModel.keepInHistory`
inscrit un rebond qu'il rejoue au tour suivant, ce qui remet l'entrée dans sa pile d'origine.

**Une opération longue qui commence par sauvegarder la base doit geler toutes les écritures
jusqu'à sa fin.** Le déplacement de l'espace de travail copie la base hors du fil principal :
une correction, une capture, un import, une analyse terminée ou un passage de la conservation
pendant la copie partait dans l'ancien dossier, mis à la corbeille à la fin, sans un message.
Les fenêtres sont voilées et désactivées, et chaque écrivain refuse ou s'arrête au niveau
d'`AppModel`. Le voile ne couvre pas la barre des menus : Édition ▸ Annuler y reste actif, d'où
les gardes dans le modèle et non dans les vues. Corollaire de méthode : un `onChange` SwiftUI
s'exécute à la mise à jour suivante de la vue, donc après qu'une fonction `async` a lancé son
travail ; `withObservationTracking` prévient avant l'affectation, dans la même pile d'appels
(`WorkspaceMoveWatch`).

**Une capture dure jusqu'à la fermeture de son fichier, pas jusqu'au clic sur Arrêter.** Un
état « fermeture du fichier » qui ne comptait pas comme capture en cours laissait une relance
de Sparkle ou un ⌘Q couper l'écriture, et une seconde capture démarrer sur le même micro
(`isRecordingAnywhere`, `isMenuBarCaptureActive`). Un second `stop()` attend le premier, et
l'import de l'enregistrement fait partie de l'arrêt (`RecordingModel.onFinished`) : laissé à
l'appelant, il pouvait ne jamais se faire si l'application quittait entre les deux. Même
famille à la fermeture : une tâche détachée lancée pendant `willTerminate` n'a pas le temps de
finir, donc ce qui doit être écrit en quittant l'est sur le fil principal, et une seule fois
par fichier (deux réécritures concurrentes d'une note renommée en laissent deux exemplaires).

**Un changement de modèle passe par `JobQueue.replacePipeline`, et attend la fin du texte en
direct.** Le fichier en cours garde ses moteurs, libérés à sa fin ; la file n'est plus
reconstruite. Le texte en direct emprunte le moteur de transcription du pipeline : le libérer
pendant une capture rechargeait les modèles en pleine prise de son, et pouvait arrêter le
direct.

**Ce qui démarre seul au lancement ne se déclare qu'après quelques secondes.** Un appel en
cours (`MicrophoneActivityMonitor.startDelay`, 3 s) ou un dossier surveillé (trois relevés de
taille à une seconde, puis l'import) ne sont pas encore visibles quand la fenêtre apparaît :
une garde lue à ce moment, comme celle qui empêche l'accueil de s'ouvrir par-dessus une
capture, ne les voit pas (`WelcomeLaunchDelay`).

**Swift 6, concurrence stricte `complete`.** Les types traversant les frontières
d'acteur doivent être `Sendable` ; l'application est `@MainActor`, le cœur ne l'est pas.

## Invariants du produit

**Rien ne sort de la machine.** Le réseau ne sert qu'à cinq choses, toutes demandées :
le téléchargement explicite des modèles, celui du téléchargeur yt-dlp, celui du média que
l'utilisateur désigne par son adresse, un service d'analyse externe désactivé par
défaut, qui doit toujours prévenir avant d'envoyer quoi que ce soit, et la recherche de mises à
jour de Sparkle, faite seulement à la demande ou si l'utilisateur l'a acceptée. Cette liste vit dans
`Support/NetworkDisclosure.swift`, elle alimente les réglages, l'aide et `transcriber
network`, et `NetworkDisclosureTests` recense les adresses écrites dans le cœur pour
qu'elle ne puisse pas se démoder en silence : un appel réseau nouveau doit y être déclaré,
sinon la suite de tests échoue. Aucune télémétrie,
aucun compte, aucun identifiant transmis. Une fonction nouvelle qui appellerait un service distant sans
consentement explicite est un défaut, pas une amélioration.

**Rien n'est écrit hors de l'espace de travail** (`Workspace`, par défaut
`~/Library/Application Support/com.noobgang.transcriber/`), sauf ce que le système ou un geste
de l'utilisateur place ailleurs : les préférences, les caches que macOS tient pour CoreML et
Sparkle sous `~/Library/Caches/`, la commande `transcriber` posée dans `/usr/local/bin` quand on
l'installe, et les fichiers exportés là où l'utilisateur les envoie. Un fichier nouveau qui
n'entre dans aucun de ces cas va dans l'espace de travail.

**Un outil externe se met à jour, il ne se fige pas.** yt-dlp n'est pas embarqué : les sites
qu'il interroge changent leur distribution des flux, et une version de quelques mois se fait
refuser par un « HTTP Error 403 » qui accuse le réseau. L'application en pose donc un exemplaire
dans `Tools/` de l'espace de travail et sait le remplacer, sans jamais toucher celui qu'un
gestionnaire de paquets a installé : pour celui-là elle affiche la commande et s'arrête là. Deux
règles en découlent. L'âge du binaire se montre **avant** l'échec, pas dans le message d'erreur qui
le suit ; et l'exemplaire retenu est le plus récent de ceux trouvés, sans quoi installer une version
neuve laisserait un ancien exemplaire continuer d'échouer.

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

Tests : XCTest, dans `TranscriberCore/Tests/TranscriberCoreTests/`, 931 cas au 2 octobre
2026. `CoreTests.swift` porte la couverture d'origine ; les non-régressions vivent dans un
fichier par domaine, ce qui évite qu'une correction de plus retombe dans un fichier de deux
mille lignes : `AudioRegressionTests`, `AutomationRegressionTests` (CLI et serveur MCP),
`ExportRegressionTests`, `LibraryRegressionTests`, `PipelineRegressionTests`,
`SearchRegressionTests`, `SemanticSearchRegressionTests`, `SpeakerRegressionTests`,
`LanguageRegressionTests`, `ModelsWorkspaceRegressionTests`, `StreamImportRegressionTests`,
`PowerRegressionTests`, `RecoveryRegressionTests`, `IntelligenceRegressionTests`,
`NetworkDisclosureTests`, et pour les règles que l'application tire du cœur
`InterfaceRegressionTests` (volet de détail), `LibraryInterfaceRegressionTests`
(bibliothèque), `AppShellRegressionTests` (coquille, file, appels) et
`DistributionRegressionTests` (accueil, commande installée, signalement). L'application n'a pas
de cible de tests : une logique testable de l'interface va dans le cœur avec son test. Les noms décrivent un comportement observable
(`testKeepsTurnsWhenNoSpeechRecognized`). Une correction de bug arrive avec le test qui
échouait avant elle.

## Dépendances

| Dépendance | Version | Mode |
|---|---|---|
| FluidAudio | 0.15.6 | embarquée dans `Vendor/FluidAudio` (binaires compris) |
| GRDB.swift | 7.9+ | SwiftPM, dépôt distant |
| Sparkle | 2.10.0 | embarquée dans `Vendor/Sparkle` (cadriciel et outils) |
| FFmpeg | 9.0.2 | `ffmpeg` et `ffprobe` LGPL dans `Vendor/FFmpeg/bin`, copiés dans `Contents/Resources/bin/` |

AVFoundation couvre les conteneurs courants, FFmpeg prend le relais pour MKV, WebM, AVI, WMV,
FLV, OGG/Opus, WMA. Le code cherche d'abord la copie du bundle, puis `/opt/homebrew/bin`,
`/usr/local/bin` et `/opt/local/bin`. Les licences de tout ce qui est embarqué sont listées dans
`THIRD-PARTY-NOTICES.md` et copiées dans `Contents/Resources/Licenses`.
