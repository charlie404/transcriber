#!/bin/sh
# Régénère tout ce qui dérive des masters de Design/AppIcon/svg.
#
#   Design/AppIcon/render.sh                  calques du .icon et PNG de png/
#   Design/AppIcon/render.sh --appiconset D   en plus, les 10 rendus d'un AppIcon.appiconset
#                                             dans le dossier D (voir README, « Ancien catalogue »)
#
# Outils : rsvg-convert (brew install librsvg) et Xcode (swift). Les PNG sont tracés par
# rsvg-convert à leur taille finale plutôt que réduits depuis 1024 : une réduction pose les
# traits à cheval sur deux pixels.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
svg="$here/svg"
png="$here/png"
icon="$repo/Transcriber/Resources/AppIcon.icon"

command -v rsvg-convert >/dev/null || { echo "rsvg-convert manque : brew install librsvg" >&2; exit 1; }

# 1. Calques du document Icon Composer, tirés de light.svg (géométrie du motif).
# Seulement si le document existe : après un retour à l'ancien catalogue (README), recréer
# AppIcon.icon/Assets sans icon.json laisserait à XcodeGen un document incomplet, et actool
# ferait échouer la compilation (« Missing required icon.json file »).
if [ -f "$icon/icon.json" ]; then
    mkdir -p "$icon/Assets"
    xcrun swift "$here/outline.swift" "$svg/light.svg" "$icon/Assets"
else
    echo "pas de $icon/icon.json : calques du .icon non régénérés" >&2
fi

# 2. Rendus de référence : presse, site, favicon.
mkdir -p "$png"
for name in light dark tinted; do
    rsvg-convert -w 1024 -h 1024 "$svg/$name.svg" -o "$png/$name-1024.png"
done
rsvg-convert -w 32 -h 32 "$svg/small-32.svg" -o "$png/light-32.png"
rsvg-convert -w 16 -h 16 "$svg/small-16.svg" -o "$png/light-16.png"

# 3. Facultatif : catalogue d'icône bitmap, pour une compilation qui se passerait du .icon.
if [ "${1:-}" = "--appiconset" ]; then
    out=${2:?dossier de destination attendu}
    mkdir -p "$out"
    # nom du fichier, taille en pixels, master
    while read -r file px master; do
        rsvg-convert -w "$px" -h "$px" "$svg/$master" -o "$out/$file"
    done <<EOF
icon_16x16.png 16 small-16.svg
icon_16x16@2x.png 32 small-32.svg
icon_32x32.png 32 small-32.svg
icon_32x32@2x.png 64 light.svg
icon_128x128.png 128 light.svg
icon_128x128@2x.png 256 light.svg
icon_256x256.png 256 light.svg
icon_256x256@2x.png 512 light.svg
icon_512x512.png 512 light.svg
icon_512x512@2x.png 1024 light.svg
EOF
    cat > "$out/Contents.json" <<'EOF'
{
  "images" : [
    { "idiom" : "mac", "scale" : "1x", "size" : "16x16", "filename" : "icon_16x16.png" },
    { "idiom" : "mac", "scale" : "2x", "size" : "16x16", "filename" : "icon_16x16@2x.png" },
    { "idiom" : "mac", "scale" : "1x", "size" : "32x32", "filename" : "icon_32x32.png" },
    { "idiom" : "mac", "scale" : "2x", "size" : "32x32", "filename" : "icon_32x32@2x.png" },
    { "idiom" : "mac", "scale" : "1x", "size" : "128x128", "filename" : "icon_128x128.png" },
    { "idiom" : "mac", "scale" : "2x", "size" : "128x128", "filename" : "icon_128x128@2x.png" },
    { "idiom" : "mac", "scale" : "1x", "size" : "256x256", "filename" : "icon_256x256.png" },
    { "idiom" : "mac", "scale" : "2x", "size" : "256x256", "filename" : "icon_256x256@2x.png" },
    { "idiom" : "mac", "scale" : "1x", "size" : "512x512", "filename" : "icon_512x512.png" },
    { "idiom" : "mac", "scale" : "2x", "size" : "512x512", "filename" : "icon_512x512@2x.png" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
EOF
    echo "catalogue écrit dans $out"
fi
