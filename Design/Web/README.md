# Image de partage et icônes du site

Tous les fichiers de ce dossier sortent de `build.py`, à partir des masters de
`Design/AppIcon/svg` et des polices de `fonts/`. Aucun ne vient d'un rendu système ni
d'`AppIcon.icns`.

## Fichiers

| Fichier | Taille | Source et usage |
|---|---|---|
| `favicon.ico` | 16 et 32 px | `small-16.svg` et `small-32.svg`, rendus dessinés au pixel ; onglet du navigateur |
| `favicon-32.png` | 32 × 32 | `small-32.svg` ; navigateurs qui préfèrent un PNG |
| `apple-touch-icon.png` | 180 × 180 | `light.svg` sans marge, sans découpe ni arête : carré plein et opaque, iOS pose son propre masque et noircit toute transparence |
| `icon-512.png`, `icon-1024.png` | 512, 1024 | `light.svg` tel quel : corps de 824/1024 et marge transparente du gabarit d'Apple, aligné sur les autres icônes Mac ; site, presse |
| `og-image.png` | 1200 × 630 | Image de partage en français (Open Graph, cartes sociales) |
| `og-image-en.png` | 1200 × 630 | La même en anglais |
| `fonts/` | | Inter 4.1 : `InterDisplay-Bold.ttf` (nom), `InterDisplay-SemiBold.ttf` (accroche), `Inter-Regular.ttf` (texte), et sa licence `LICENSE.txt` |

## Régénérer

```sh
brew install librsvg imagemagick fontconfig   # rsvg-convert, magick, fc-match
python3 Design/Web/build.py
```

À relancer après toute retouche de l'icône. Le script lit la structure du master : il accepte
une icône plein cadre comme une icône posée dans le gabarit d'Apple (transformation
`translate(100 100) scale(0.8046875)`), et s'arrête avec un message s'il ne retrouve pas ce
qu'il retire pour l'icône iOS (découpe et arête du corps). Deux exécutions sur les mêmes
sources donnent des fichiers identiques à l'octet, donc un diff git vide.

Les textes de l'image de partage vivent dans `COPY`, au début de `build.py`. Chaque ligne est
mesurée après rendu : une traduction qui déborderait sous l'icône ou sous la capture arrête le
script au lieu de passer inaperçue.

## Police

Inter 4.1, de The Inter Project Authors (github.com/rsms/inter, publiée en novembre 2024),
sous licence SIL Open Font License 1.1 : l'intégration dans une image publiée et la
redistribution des fichiers sont permises, à condition de joindre la licence, ce que fait
`fonts/LICENSE.txt`. Les trois fichiers viennent du dossier `extras/ttf` de l'archive
`Inter-4.1.zip` de la page de publication (SHA-256 de l'archive :
`9883fdd4a49d4fb66bd8177ba6625ef9a64aa45899767dde3d36aa425756b11e`).

Les polices système d'Apple sont écartées : la licence de macOS (section 2E « Polices »)
n'autorise que leur usage pour afficher et imprimer pendant l'exécution du système, et renvoie
pour toute intégration aux conditions de chaque police.

`build.py` ne laisse voir à `rsvg-convert` que les polices de `fonts/` (configuration
fontconfig dédiée, et `PANGOCAIRO_BACKEND=fc` : sans cette variable, Pango passe par CoreText
sur macOS et rend en Helvetica sans rien dire). Il le vérifie de deux façons : `fc-match` doit
désigner chaque fichier attendu, et un texte témoin doit avoir la chasse d'Inter Display
(566 px pour « WWWMMM » à 100 px, contre 526 en Helvetica).

## Image de partage et future capture

Le côté droit de l'image est réservé à une capture de l'application. En attendant qu'elle
soit finalisée, l'icône occupe cet emplacement. Quand les captures existent :

```sh
python3 Design/Web/build.py --capture fr=capture-fr.png --capture en=capture-en.png
# essai sans toucher aux fichiers publiés :
python3 Design/Web/build.py --capture fr=capture-fr.png --out /tmp/essai-og
```

La capture attendue est une fenêtre seule, prise par `screencapture -o -l <identifiant>` (sans
l'ombre, que le script ajoute), en 2x. Elle est posée à x = 690, y = 140, sur 820 px de large,
et déborde du cadre à droite et en bas : seuls ses 510 px de gauche restent visibles, soit
environ 60 % de sa largeur, à cadrer en conséquence (barre latérale et début de la
transcription). L'icône passe alors à gauche du nom.

## Balises du site

```html
<link rel="icon" href="/favicon.ico" sizes="16x16 32x32">
<link rel="icon" href="/favicon-32.png" type="image/png" sizes="32x32">
<link rel="apple-touch-icon" href="/apple-touch-icon.png">
```

`og:image` et `twitter:image` prennent l'adresse absolue du fichier publié, avec
`og:image:width` 1200, `og:image:height` 630, `og:image:alt` et
`twitter:card` à `summary_large_image`. La page anglaise désigne `og-image-en.png`.
