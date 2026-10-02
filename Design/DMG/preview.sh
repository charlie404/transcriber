#!/bin/bash
# Aperçu de la fenêtre du DMG sans lancer de publication : rejoue la disposition de
# Scripts/release.sh (son AppleScript est extrait tel quel) sur une image jetable, ouvre
# l'image finale en lecture seule comme le ferait un utilisateur, capture la fenêtre et
# relit la place que le Finder a enregistrée pour chaque icône.
#
# Usage : Design/DMG/preview.sh [capture.png]
#
# Demande l'autorisation d'automatiser le Finder et celle d'enregistrer l'écran (pour
# screencapture) au terminal qui le lance. Ne touche à aucune préférence.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
# Pas « Transcriber » : release.sh refuse de travailler si /Volumes/Transcriber est monté.
volume="TranscriberPreview"
background="$here/background.tiff"
master="$root/Design/AppIcon/svg/light.svg"
work="$(mktemp -d "${TMPDIR:-/tmp}/transcriber-dmg-preview.XXXXXX")"
out="${1:-$work/preview.png}"

die() { printf 'preview.sh : %s\n' "$*" >&2; exit 1; }
cleanup() {
    osascript -e "tell application \"Finder\" to close container window of disk \"$volume\"" >/dev/null 2>&1 || true
    if [ -d "/Volumes/$volume" ]; then
        hdiutil detach "/Volumes/$volume" >/dev/null 2>&1 || hdiutil detach -force "/Volumes/$volume" >/dev/null 2>&1 || true
    fi
    # Les images disque pèsent 13 Mo par essai ; seule la capture, qui peut se trouver dans
    # ce dossier, est gardée.
    rm -rf "$work/stage" "$work/rw.dmg" "$work/final.dmg" "$work/icon.png" "$work/layout.applescript"
    rmdir "$work" 2>/dev/null || true
}
trap cleanup EXIT

[ -f "$background" ] || die "background.tiff absent : lancer d'abord build.sh"
command -v rsvg-convert >/dev/null || die "rsvg-convert introuvable (brew install librsvg)"
[ -e "/Volumes/$volume" ] && die "/Volumes/$volume est déjà monté"

# Un dossier coiffé de l'icône tient lieu d'application : copier une vraie application dans
# l'image ferait enregistrer un second exemplaire par LaunchServices.
mkdir -p "$work/stage/Transcriber" "$work/stage/.background"
rsvg-convert -w 1024 -h 1024 "$master" -o "$work/icon.png"
cp "$background" "$work/stage/.background/background.tiff"
ln -s /Applications "$work/stage/Applications"
osascript -l JavaScript -e "ObjC.import('AppKit');
\$.NSWorkspace.sharedWorkspace.setIconForFileOptions(
  \$.NSImage.alloc.initWithContentsOfFile('$work/icon.png'), '$work/stage/Transcriber', 0)" >/dev/null

awk '/^write_layout_script\(\)/ { f = 1; next } f && /^EOF$/ { exit } f && !/cat >/' \
    "$root/Scripts/release.sh" >"$work/layout.applescript"
[ -s "$work/layout.applescript" ] || die "AppleScript de disposition introuvable dans release.sh"
icon_size="$(awk -F= '/^DMG_ICON_SIZE=/ { print $2; exit }' "$root/Scripts/release.sh")"
read -r width height < <(sips -g pixelWidth -g pixelHeight "$background" |
    awk '/pixelWidth/ { w = $2 } /pixelHeight/ { h = $2 } END { print w, h }')

hdiutil create -volname "$volume" -srcfolder "$work/stage" -fs APFS -format UDRW -ov "$work/rw.dmg" >/dev/null 2>&1 ||
    die "création de l'image impossible"
hdiutil attach -readwrite -noverify -noautoopen "$work/rw.dmg" >/dev/null 2>&1 || die "montage impossible"
osascript "$work/layout.applescript" "$volume" Transcriber 1 "$width" "$height" \
    $((width / 4)) $((height / 2)) $((width * 3 / 4)) $((height / 2)) "$icon_size" >/dev/null
for _ in $(seq 1 15); do [ -f "/Volumes/$volume/.DS_Store" ] && break; sleep 1; done
sync
hdiutil detach "/Volumes/$volume" >/dev/null 2>&1 || die "éjection impossible"
hdiutil convert "$work/rw.dmg" -format ULFO -o "$work/final.dmg" >/dev/null 2>&1 || die "conversion impossible"

hdiutil attach -readonly -noverify -noautoopen "$work/final.dmg" >/dev/null 2>&1 || die "montage de l'image finale impossible"
osascript -e "tell application \"Finder\" to open disk \"$volume\"" -e 'delay 2' >/dev/null
read -r app_x app_y link_x link_y < <(osascript \
    -e "tell application \"Finder\" to set w to container window of disk \"$volume\"" \
    -e 'tell application "Finder" to set p to (position of item "Transcriber" of w) & (position of item "Applications" of w)' \
    -e 'set AppleScript'"'"'s text item delimiters to " "' -e 'return p as text')

# Identifiant CGWindowList de la fenêtre (screencapture -l ne connaît que celui-là) et sa
# largeur : tant que l'animation d'ouverture du Finder court, la fenêtre n'a pas encore la
# largeur demandée et la capture la montrerait déformée.
find_window() {
    swift - "$volume" 2>/dev/null <<'EOF'
import CoreGraphics
let name = CommandLine.arguments[1]
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
if let w = windows.first(where: {
    $0[kCGWindowOwnerName as String] as? String == "Finder" && $0[kCGWindowName as String] as? String == name
}), let bounds = w[kCGWindowBounds as String] as? [String: Any] {
    print(w[kCGWindowNumber as String]!, bounds["Width"]!)
}
EOF
}
window_id=""
window_width=""
for _ in $(seq 1 20); do
    read -r window_id window_width < <(find_window) || true
    if [ -n "$window_id" ] && [ "${window_width%.*}" = "$width" ]; then break; fi
    sleep 0.5
done
[ -n "$window_id" ] || die "fenêtre du Finder introuvable"
[ "${window_width%.*}" = "$width" ] || die "la fenêtre mesure $window_width points de large au lieu de $width"
sleep 0.5
screencapture -x -o -l "$window_id" "$out" || die "capture refusée (autorisation d'enregistrer l'écran ?)"

printf 'capture : %s\n' "$out"
printf 'application à (%s, %s), Applications à (%s, %s) ; attendu (%s, %s) et (%s, %s)\n' \
    "$app_x" "$app_y" "$link_x" "$link_y" $((width / 4)) $((height / 2)) $((width * 3 / 4)) $((height / 2))
if [ "$app_y" != $((height / 2)) ] || [ "$link_y" != $((height / 2)) ]; then
    printf 'les icônes ne sont pas sur l'"'"'axe de la flèche du fond : voir Design/DMG/README.md\n' >&2
    exit 2
fi
