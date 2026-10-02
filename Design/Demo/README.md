# Bibliothèque de démonstration

Ce dossier décrit une bibliothèque fictive qui sert à refaire, à chaque version, les captures
d'écran de Transcriber sans aucune donnée de l'auteur. `Scripts/demo_library.sh` la fabrique
dans un espace de travail jetable, `Scripts/demo_launch.sh` ouvre l'application dessus avec
des réglages isolés.

## Voix de synthèse : captures et essais internes seulement

Les fichiers audio sont produits par la commande `say` de macOS. La licence de macOS
(article 2.F « Voix ; Sous-titres en direct ») réserve ces voix à un usage personnel et non
commercial, et interdit de les enregistrer, publier ou redistribuer dans un but commercial ou
de partage public. Ni ces fichiers, ni une vidéo qui en porte le son ne doivent être diffusés.
Une vidéo de lancement demande d'autres voix : des personnes qui signent une autorisation
d'usage, ou une synthèse dont la licence couvre l'usage commercial. Les scénarios restent
valables pour l'une comme pour l'autre.

Une capture d'écran ne montre que le texte transcrit, pas la voix. La licence ne permet
pourtant que l'usage personnel et non commercial des voix, et des visuels publiés pour lancer
l'application n'en relèvent pas clairement. Les mêmes scénarios lus par des personnes qui ont
signé une autorisation écartent ce doute.

## Fabriquer et ouvrir

```sh
Scripts/demo_library.sh "/Users/Shared/Transcriber Demo"
Scripts/demo_launch.sh "/Users/Shared/Transcriber Demo" --theme light --langue fr
```

Le premier script refuse l'espace de travail réel et tout dossier non vide. Un chemin sous
`/Users/Shared` évite que le nom du compte apparaisse dans Réglages > Confidentialité, qui
affiche le chemin de l'espace de travail en entier. Mesuré sur un M1 Max sous macOS 27 :
de 49 à 70 s du début à la fin selon la compilation de la commande, dont 22 à 29 s de
synthèse vocale.

Le second script attend que l'application soit quittée, puis compare les préférences à
celles d'avant la séance et donne la commande qui les remet en état si elles ont bougé.
`--theme` accepte `system`, `light` et `dark` ; `--langue` accepte `system` et les neuf
langues de l'interface.

## Contenu

`distribution.txt` nomme les dix personnes et la voix de chacune, avec les raisons des choix
(voix mal transcrites, voix que la diarisation confond). `scenarios/` contient un fichier par
enregistrement, traités dans l'ordre des noms : la voix de Claire et de Julien doit être
mémorisée par l'épisode 12 avant que l'épisode 13 la reconnaisse.

| Fichier | Langue | Personnes | Durée | Dossier | Étiquettes |
|---|---|---|---|---|---|
| Rue commune 12, la rue devant l'école | fr | Claire, Julien, Marc | 3 min 20 | Rue commune | Urbanisme, Podcast |
| Rue commune 13, des jardins au pied des immeubles | fr | Claire, Julien | 2 min 15 | Rue commune | Jardinage, Podcast |
| Weekly product sync, offline mode | en | Hannah, Oliver, Priya, Marcus | 3 min 05 | Équipe produit | Réunion |
| Ruta por los Picos de Europa | es | Lucía, Andrea | 1 min 10 | Perso | Voyage |
| Mémo, repas de quartier | fr | Hélène | 0 min 39 | Perso | Mémo |

## Format d'un scénario

```
# Commentaire libre
titre: Rue commune 12, la rue devant l'école
langue: fr
personnes: claire, julien, marc
dossier: Rue commune
étiquettes: Urbanisme, Podcast
date: J-16 10:30
notes:
  Lignes en retrait de deux espaces,
  reprises telles quelles dans les notes.
---
claire: Une réplique par ligne, précédée de l'identifiant de la personne.
julien: Une ligne en retrait prolonge la réplique précédente.
```

Le titre devient le nom du fichier audio, donc le titre affiché : il ne contient ni `/` ni
`:`. `date: J-16 10:30` place la prise de son seize jours avant le jour où le script tourne,
à 10 h 30 : la bibliothèque paraît tenue depuis quelques semaines, quelle que soit la date.
`langue` sert de contrôle : le premier essai laisse l'application détecter la langue et
compter les voix, et le script ne les impose qu'au second essai si l'un des deux a manqué.

## Ce que fait le script

Il synthétise chaque réplique avec la voix de sa personne, monte les répliques avec des
silences de 0,4 à 0,9 s tirés d'un générateur fixe (deux exécutions produisent les mêmes
fichiers), puis transcrit chaque fichier avec la commande `transcriber`. Comme il connaît le
minutage de chaque réplique, il attribue chaque locuteur détecté à la personne dont il
recouvre le plus de parole, fusionne les locuteurs en double et corrige un nom que la
bibliothèque de voix aurait mal proposé. Il affiche pour chaque fichier la part de parole
attribuée à la bonne personne et les voix reconnues sans aide.

La ligne de commande transcrit et écrit les notes, son serveur MCP nomme et fusionne les
locuteurs. Trois opérations n'ont pas de commande : créer un dossier, poser une étiquette,
rattacher un locuteur à une fiche de la bibliothèque de voix. Le script les écrit directement
dans la base, comme le fait le cœur, sans toucher aux colonnes indexées en plein texte.

## Limites connues

- Une modification faite dans les Réglages pendant la séance est écrite dans les vraies
  préférences. Ne rien y modifier ; pour des visuels publics, un compte macOS dédié reste le
  plus sûr.
- AppKit enregistre la taille et la position des fenêtres, quels que soient les arguments.
- Réglages > Automatisation affiche le yt-dlp installé sur le Mac, avec son chemin.
- Les dossiers et étiquettes sont en français : pour des captures dans une autre langue,
  adapter les en-têtes des scénarios.
- Les erreurs de transcription sont réelles : Parakeet sur des voix de synthèse, sans
  retouche. Une autre compilation de la commande peut produire d'autres erreurs.
