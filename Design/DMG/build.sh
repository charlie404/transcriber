#!/bin/bash
# Fond de la fenêtre du DMG : rend background.svg en 1x et 2x, assemble le TIFF HiDPI que
# Scripts/release.sh copie dans l'image, puis vérifie ce que le Finder lira de ce fichier.
#
# Prérequis : rsvg-convert et magick (Homebrew : librsvg, imagemagick) ; sips et tiffutil
# sont fournis par macOS.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$here"

die() { printf 'build.sh : %s\n' "$*" >&2; exit 1; }

for tool in rsvg-convert magick sips tiffutil; do
    command -v "$tool" >/dev/null || die "$tool introuvable"
done

# La taille du SVG fait foi : release.sh dimensionne la fenêtre sur celle du TIFF et en déduit
# la place des icônes (quart et trois quarts de la largeur, mi-hauteur).
width="$(sed -n 's/.*<svg[^>]* width="\([0-9]*\)".*/\1/p' background.svg | head -1)"
height="$(sed -n 's/.*<svg[^>]* height="\([0-9]*\)".*/\1/p' background.svg | head -1)"
[ -n "$width" ] && [ -n "$height" ] || die "largeur ou hauteur absente de background.svg"
icon_size="$(awk -F= '/^DMG_ICON_SIZE=/ { print $2; exit }' "$root/Scripts/release.sh")"
[ -n "$icon_size" ] || die "DMG_ICON_SIZE introuvable dans Scripts/release.sh"

rsvg-convert -w "$width" -h "$height" background.svg -o background.png
rsvg-convert -w $((width * 2)) -h $((height * 2)) background.svg -o background@2x.png
sips -s dpiWidth 72 -s dpiHeight 72 background.png >/dev/null
sips -s dpiWidth 144 -s dpiHeight 144 background@2x.png >/dev/null

# tiffutil ne marque la seconde image à 144 ppp que si son fichier s'appelle <nom>@2x.png ;
# sous un autre nom elle reste à 72 ppp et le Finder la prend pour une image de 1320 points.
tiffutil -cathidpicheck background.png background@2x.png -out background.tiff >/dev/null

resolutions="$(tiffutil -info background.tiff | awk '/Resolution:/ { print $2 $3 }' | tr '\n' ' ')"
[ "$resolutions" = "72,72 144,144 " ] || die "TIFF mal formé, résolutions lues : $resolutions"
read -r tiff_w tiff_h < <(sips -g pixelWidth -g pixelHeight background.tiff |
    awk '/pixelWidth/ { w = $2 } /pixelHeight/ { h = $2 } END { print w, h }')
[ "$tiff_w" = "$width" ] && [ "$tiff_h" = "$height" ] ||
    die "release.sh lirait ${tiff_w} × ${tiff_h} points au lieu de ${width} × ${height}"

# Contraste sous les étiquettes, mesuré sur le rendu 2x, au pixel le plus défavorable : le
# plus sombre pour un texte noir, le plus clair pour un texte blanc. Le Finder de macOS 27
# les dessine en noir sur un fond d'image, même en apparence sombre ; rien ne garantit
# qu'un autre système fasse de même, d'où l'exigence posée sur les deux couleurs.
min_ratio=4.0
# Bande relevée sur une capture du Finder de macOS 27 (preview.sh, texte en 13 points) : les
# glyphes des noms occupent y = 278 à 290 sous des icônes centrées en y = 200.
label_top=$((height / 2 + icon_size / 2 + 12))
label_height=16
label_half_width=75
status=0
for center in $((width / 4)) $((width * 3 / 4)); do
    read -r lmin lmax < <(magick background@2x.png \
        -crop "$((label_half_width * 4))x$((label_height * 2))+$(((center - label_half_width) * 2))+$((label_top * 2))" \
        +repage -colorspace RGB -fx "0.2126*r+0.7152*g+0.0722*b" \
        -format "%[fx:minima] %[fx:maxima]\n" info:)
    if ! python3 - "$center" "$lmin" "$lmax" "$min_ratio" <<'EOF'; then status=1; fi
import sys
center, lmin, lmax, floor = sys.argv[1], *map(float, sys.argv[2:])
black, white = (lmin + 0.05) / 0.05, 1.05 / (lmax + 0.05)
print(f"étiquette x = {center} : texte noir {black:.2f}:1, texte blanc {white:.2f}:1")
sys.exit(0 if min(black, white) >= floor else 1)
EOF
done
[ "$status" -eq 0 ] || die "contraste des étiquettes sous $min_ratio:1 pour l'une des deux couleurs"

printf 'background.tiff : %s × %s points, 1x et 2x\n' "$width" "$height"
