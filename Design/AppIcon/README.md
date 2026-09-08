# Transcriber — icône macOS

Concept **1a — la conversion**, palette **Bleu**.
Fond #4E96EE → #14538F, motif blanc, traits 76 px, squircle Apple plein cadre.

## Contenu

```
export/
  svg/                     Masters vectoriels 1024 (source de vérité)
    light.svg              apparence claire, assemblage complet
    dark.svg               apparence sombre
    tinted.svg             apparence teintée
    layer1-background.svg  fond seul
    layer2-wave.svg        onde + ligne longue
    layer3-line.svg        ligne courte
  png-1024/                Les mêmes en PNG 1024, fond transparent pour les calques
  Transcriber.iconset/     Les 10 tailles pour iconutil
```

## Fabriquer le .icns

Les noms @2x ont été écrits avec un tiret (contrainte d'écriture). À renommer avant de lancer iconutil :

```sh
cd export/Transcriber.iconset
for f in *-2x.png; do mv "$f" "${f%-2x.png}@2x.png"; done
cd ..
iconutil -c icns Transcriber.iconset
```

Produit `Transcriber.icns`, à déposer dans le bundle et à déclarer dans Info.plist
(`CFBundleIconFile`).

## Icon Composer (macOS 26)

Nouveau document 1024 × 1024, puis trois calques du fond vers l'avant :

1. `layer1-background.png` — fond, verrouillé, aucun effet
2. `layer2-wave.png` — onde et ligne longue
3. `layer3-line.png` — ligne courte, opacité 60 %

Ne pas activer d'ombre portée : le système la produit lui-même hors du squircle.
Pour les apparences, `dark.png` et `tinted.png` servent de référence de calage —
Icon Composer les dérive normalement seul à partir des trois calques.

## Valeurs

| | Clair | Sombre | Teinté |
|---|---|---|---|
| Fond haut | #4E96EE | #2A5C99 | #33383E |
| Fond bas | #14538F | #0A2340 | #14171A |
| Motif | #FFFFFF | #E8F0FB | #FFFFFF |
| Ligne courte | 60 % | 60 % | 45 % |

Ombre interne : dy 18, flou 16, #04213F à 50 %. Arête intérieure : blanc 30 %, 5,6 px.
