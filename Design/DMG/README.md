# Fond de la fenêtre du DMG

`Scripts/release.sh` copie `background.tiff` dans l'image disque (dossier caché
`.background`) et demande au Finder de l'afficher derrière les deux icônes : l'application au
quart de la largeur, le lien Applications aux trois quarts, toutes deux à mi-hauteur, en
128 points. Sans ce fichier, le DMG sort avec le fond par défaut du Finder.

## Fichiers

| Fichier | Rôle |
|---|---|
| `background.svg` | Source, en points (660 × 400) : dégradé, lumière, grain, flèche |
| `build.sh` | Rend la source en 1x et 2x, assemble le TIFF, contrôle le résultat |
| `background.png` | Rendu 660 × 400 px à 72 ppp |
| `background@2x.png` | Rendu 1320 × 800 px à 144 ppp |
| `background.tiff` | Les deux rendus dans un seul fichier HiDPI : le seul que lit `release.sh` |
| `preview.sh` | Aperçu dans le Finder, sans publication (voir plus bas) |

## Régénérer

```sh
brew install librsvg imagemagick   # rsvg-convert et magick ; sips et tiffutil viennent avec macOS
Design/DMG/build.sh
```

Le script refuse de terminer si le TIFF n'a pas ses deux résolutions (72 et 144 ppp), si
`release.sh` y lirait une autre taille que celle du SVG, ou si le contraste sous les
étiquettes du Finder passe sous 4:1.

La taille de la fenêtre suit celle du SVG : `release.sh` la lit dans le TIFF et place les
icônes en conséquence. Changer `width` et `height` dans `background.svg` déplace donc les
icônes ; la flèche, elle, est dessinée en dur sur l'axe y = 200.

## Contraintes mesurées

Le Finder affiche le fond tel quel, dans les deux apparences, et dessine les noms des icônes
par-dessus sans l'adapter. Sur macOS 27, en apparence sombre, ces noms sont noirs, y compris
sur un fond bleu nuit où ils deviennent illisibles (essai fait avec `preview.sh`). Un système
plus ancien peut les dessiner en blanc. Le fond garde donc un ton moyen (luminance proche de
0,19) sous les étiquettes, où noir et blanc dépassent tous deux 4:1, et `build.sh` le mesure
au pixel le plus défavorable.

`tiffutil -cathidpicheck` ne marque la seconde image à 144 ppp que si son fichier s'appelle
`<nom>@2x.png`. Sous un autre nom, elle reste à 72 ppp et le Finder la prend pour une image de
1320 points de large.

Le bas du fond peut être caché : `release.sh` donne à la fenêtre 660 × 400 points cadre
compris, barre de titre (32 points sur macOS 27) incluse, et la barre du chemin du Finder,
réglage propre à chaque utilisateur, en retire 28 de plus. Rien d'utile n'est donc dessiné
sous y = 300.

## Aperçu sans publication

```sh
Design/DMG/preview.sh [capture.png]
```

Le script rejoue l'AppleScript de disposition de `release.sh`, extrait tel quel, sur une image
jetable nommée TranscriberPreview, l'ouvre en lecture seule comme un utilisateur, capture la
fenêtre et relit la position que le Finder a enregistrée pour chaque icône. Un dossier coiffé
de l'icône tient lieu d'application, pour que LaunchServices n'enregistre pas un second
exemplaire de Transcriber. Le terminal doit être autorisé à piloter le Finder et à enregistrer
l'écran. Le script sort en code 2 si les icônes ne sont pas sur l'axe de la flèche.

## Défaut connu de release.sh (2 octobre 2026)

Sur un Mac où le Finder montre les fichiers cachés (`AppleShowAllFiles`), les dossiers
`.background` et `.fseventsd` de l'image s'affichent pendant la disposition, chevauchent les
icônes, et le Finder repousse celles-ci à y = 245. Ces positions sont enregistrées dans le
`.DS_Store` de l'image : tous les utilisateurs verraient alors les icônes 45 points sous la
flèche. Relevé dans le `.DS_Store` d'une image produite par la disposition de `release.sh` :
`Transcriber (165, 245)`, `Applications (495, 245)`.

Correction vérifiée avec `preview.sh` (positions relues : 200 et 200) : dans
`write_layout_script`, juste avant `set position of item appItem…`, écarter tous les éléments
hors de la fenêtre.

```applescript
set position of every item of container window to {windowWidth + 200, 100}
```

Sur le Mac d'un utilisateur ordinaire, les fichiers cachés ne s'affichent pas et cette ligne
ne change rien.
