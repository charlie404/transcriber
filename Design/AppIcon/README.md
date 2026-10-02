# Icône de Transcriber

Concept « la conversion » : une onde qui se prolonge en lignes de texte. Fond en dégradé
bleu #4E96EE vers #14538F, motif blanc tracé en traits de 76 px sur une grille de 1024.

## Ce que compile l'application

`Transcriber/Resources/AppIcon.icon` est un document Icon Composer et la seule source de
l'icône de l'application. XcodeGen le range parmi les ressources sans réglage particulier
(`lastKnownFileType = wrapper.icon`), et `ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon` dans
`project.yml` le désigne par son nom. À la compilation, actool en tire :

- dans `Assets.car`, la pile de calques que macOS 26 et suivants rendent eux-mêmes, en
  apparence claire, sombre, teintée et transparente ;
- dans `Assets.car` et `AppIcon.icns`, des images aplaties de 32 à 1024 px (et un 16 px dans
  le `.icns`) que macOS 14 et 15 affichent.

Le dépôt n'a plus d'`AppIcon.appiconset`. À côté d'un `.icon` du même nom, Xcode 27 l'ignore
sans avertissement : `Assets.car` et `AppIcon.icns` sortent avec les mêmes rendus et la même
taille, avec ou sans lui, et l'option `--enable-icon-stack-fallback-generation=disabled`, citée sur les forums
d'Apple pour Xcode 26.0, ne change plus rien. Un catalogue que rien ne lit laisserait croire
qu'on peut retoucher l'icône de macOS 14 et 15 à part : ce n'est pas le cas.

## Contenu du dossier

```
svg/light.svg      master : le dessin complet au gabarit d'icône macOS d'Apple
svg/dark.svg       le même aux couleurs de l'apparence sombre (référence, non compilé)
svg/tinted.svg     le même en gris, référence de l'ancien dessin teinté (non compilé)
svg/small-32.svg   rendu 32 px redessiné sur la grille de pixels
svg/small-16.svg   rendu 16 px dessiné au pixel
png/               rendus des masters : light, dark, tinted en 1024, light en 32 et 16
render.sh          régénère png/ et les calques du document Icon Composer
outline.swift      convertit les traits de light.svg en contours pour ces calques
```

`light.svg` porte la géométrie du motif (chemins `#wave` et `#line`) : les calques du `.icon`
en sont tirés par `render.sh`, il n'y a pas de seconde copie à tenir à jour. Les noms de
`light.svg`, `small-16.svg` et `small-32.svg` sont lus ailleurs (`Design/Web/build.py` pour le
favicon et l'image de partage, `Design/DMG/preview.sh`) : les garder.

Pour la presse et le site, partir de `png/light-1024.png` ou des masters, jamais d'un rendu du
système ni de `AppIcon.icns`, qui s'arrête à 256 px.

### Le gabarit

Les trois masters 1024 suivent le modèle d'icône macOS d'Apple : un corps de 824 px centré
(marge de 100 px), aux coins continus de rayon 185,4. La forme est celle que SwiftUI trace
avec `RoundedRectangle(cornerRadius:style: .continuous)` ; le dessin est fait plein cadre de
0 à 1024 puis ramené au corps par la transformation du groupe.

L'ancien dessin était découpé par une superellipse, dont le coin s'écartait du gabarit de
22 px (relevé à y = 105). macOS 27 compare le contour d'une icône bitmap au gabarit et
enferme dans un cadre gris celle qui s'en écarte : c'est ce qui arrivait à 512 pt @2x et
1024 pt @2x. Aucun des masters ne porte d'ombre portée, le système ajoute la sienne.

### Les petites tailles

Réduit à 32 ou 16 px, `light.svg` pose ses traits à cheval sur deux rangées de pixels et
l'onde se réduit à quelques pixels gris. `small-32.svg` (traits de 2 px centrés sur les
rangées 11, 16 et 21, corps de 26 px, onde d'amplitude 3 px) et `small-16.svg` (un carré par
pixel, lignes sur les rangées 4, 7 et 10, corps de 14 px comme les icônes du système à cette
taille) sont dessinés à la main. Ils ne dérivent pas de `light.svg` : si le motif change de
forme, ils sont à reprendre.

Depuis le passage au `.icon`, ils ne sont plus compilés dans l'application : macOS 26 et
suivants tracent eux-mêmes le 16 px à partir des calques vectoriels, et actool produit les
petites tailles de macOS 14 et 15. Mesuré sur macOS 27, ce 16 px système garde lignes et
onde lisibles en 16 pt @2x, mais l'onde y est floue en 16 pt @1x (écran non Retina). Ils
servent au favicon et à l'ancien catalogue (plus bas).

## Le document Icon Composer

```
Transcriber/Resources/AppIcon.icon/
  icon.json          fond, calques, apparences, effets de verre
  Assets/wave.svg    onde, ligne haute et ligne du milieu (produit par render.sh)
  Assets/line.svg    ligne courte (produit par render.sh)
```

Réglages, et ce qui les a décidés (rendus de `ictool`, générations 26 et 27) :

- Fond : dégradé vertical #4E96EE vers #14538F, et #2A5C99 vers #0A2340 en apparence sombre.
- Calques `wave` et `line`, verre activé, motif blanc et #E8F0FB en apparence sombre ; `line`
  à 60 % d'opacité. En teinté, la ligne courte reste à 60 % : aux 45 % de l'ancien dessin
  teinté, elle disparaissait presque en teinté sombre.
- Groupe : ombre neutre à 50 %, reflets (`specular`) activés, translucidité désactivée. À 50 %
  de translucidité, le motif devenait laiteux et perdait son contraste sur le bleu.
- Teinté et transparent sont laissés au système : le document ne leur donne ni fond ni
  couleur propres.
- Les calques sont des contours pleins, pas des traits. Avec les traits d'origine, une bande
  claire traversait l'onde à hauteur de la ligne du milieu (génération 26, donc aussi dans les
  images de macOS 14 et 15), et une couleur de calque propre à l'apparence sombre remplissait
  l'espace entre l'onde et la droite qui joint ses deux bouts : Icon Composer traite le chemin
  ouvert comme une surface fermée par cette droite. Un contour plein n'a pas d'intérieur
  implicite, et les deux défauts disparaissent.

Le document a été écrit sans l'application Icon Composer, puis contrôlé avec `ictool`, son
outil en ligne de commande, et compilé par actool. Pour régler le verre dans l'application
(livrée avec Xcode 26 et suivants), garder les calques en contours si l'on en remplace un.

## Modifier l'icône

1. Retoucher `svg/light.svg`. Si les couleurs changent, reporter les valeurs dans `dark.svg`,
   `tinted.svg` et dans les dégradés de `icon.json` : les couleurs du fond vivent à ces deux
   endroits.
2. Lancer `Design/AppIcon/render.sh`. Il lui faut `rsvg-convert` (`brew install librsvg`) et
   Xcode (pour `swift`).
3. Reprendre `small-32.svg` et `small-16.svg` si la forme du motif a changé, puis relancer
   `python3 Design/Web/build.py` pour le site.
4. Contrôler le document sans ouvrir Icon Composer, une image par apparence :

   ```sh
   ictool="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
   for r in Default Dark TintedLight TintedDark ClearLight ClearDark; do
       "$ictool" Transcriber/Resources/AppIcon.icon --export-image --output-file "/tmp/icone-$r.png" \
           --platform macOS --rendition "$r" --width 1024 --height 1024 --scale 1 --design-generation 26
   done
   ```

   `--design-generation 26` donne le rendu de macOS 26 ; les images de repli de macOS 14 et
   15 lui ressemblent (la bande claire des traits y apparaissait aussi, pas en génération 27).
   `27` donne le rendu de macOS 27.
5. Compiler, puis vérifier l'icône que le système attribue à l'application copiée, à 512 pt
   @2x et 1024 pt @2x (`NSWorkspace.shared.icon(forFile:)`), là où un défaut de forme se voit.

## Ancien catalogue bitmap

Pour revenir à une icône sans apparences (par exemple si un défaut des images de repli
apparaissait sous macOS 14 ou 15) :

```sh
Design/AppIcon/render.sh --appiconset Transcriber/Resources/Assets.xcassets/AppIcon.appiconset
```

puis supprimer `Transcriber/Resources/AppIcon.icon` et relancer `xcodegen generate`. Ce
catalogue reprend `small-16.svg`, `small-32.svg` et `light.svg` ; sous macOS 27 il n'est plus
encadré (vérifié à 512 pt @2x et 1024 pt @2x), et le système y affiche bien le 16 px dessiné
au pixel, net en 16 pt @1x. Il perd les apparences sombre, teintée et transparente.

## Valeurs

| | Clair | Sombre | Teinté (référence) |
|---|---|---|---|
| Fond haut | #4E96EE | #2A5C99 | #33383E |
| Fond bas | #14538F | #0A2340 | #14171A |
| Motif | #FFFFFF | #E8F0FB | #FFFFFF |
| Ligne courte | 60 % | 60 % | 45 % |

Dans les masters SVG seulement (dans le `.icon`, le système produit ces effets) : ombre du
motif dy 18, flou 16, #04213F à 50 % ; arête intérieure blanche à 30 %, 5,6 px ; voile clair
du haut, blanc de 26 % à 0 entre le haut et la mi-hauteur, opacité 55 %.
