#!/bin/bash
#
# Compile l'application et remplace la copie de /Applications.
#
# L'exemplaire de /Applications est celui que l'utilisateur lance vraiment. Tant qu'il n'est
# pas remis à jour, une correction validée en développement reste invisible, et une capture
# d'écran envoyée pour signaler un défaut montre l'ancien code : on croit alors déboguer une
# version qu'on n'a pas modifiée.
#
# Usage : Scripts/install_app.sh [Debug|Release]   (Debug par défaut)

set -euo pipefail

CONFIGURATION="${1:-Debug}"
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DESTINATION="/Applications/Transcriber.app"

cd "$PROJECT_ROOT"

echo "▸ Compilation ($CONFIGURATION)"
xcodebuild -project Transcriber.xcodeproj -scheme Transcriber \
    -configuration "$CONFIGURATION" build >/tmp/transcriber-install-build.log 2>&1 || {
    echo "✗ La compilation a échoué :"
    grep -E 'error:' /tmp/transcriber-install-build.log | head -20
    exit 1
}

BUILD_DIR="$(xcodebuild -project Transcriber.xcodeproj -scheme Transcriber \
    -configuration "$CONFIGURATION" -showBuildSettings 2>/dev/null \
    | awk -F' = ' '/ BUILT_PRODUCTS_DIR/ {print $2; exit}')"
SOURCE="$BUILD_DIR/Transcriber.app"

[ -d "$SOURCE" ] || { echo "✗ Bundle introuvable : $SOURCE"; exit 1; }

# La destination n'est effacée qu'après cette vérification : une signature cassée laisserait
# une application que macOS refuse d'ouvrir, et l'ancienne serait déjà partie.
echo "▸ Vérification de la signature"
codesign --verify --strict "$SOURCE" || { echo "✗ Signature invalide, rien n'est remplacé"; exit 1; }

if pgrep -f "$DESTINATION/Contents/MacOS/Transcriber" >/dev/null; then
    echo "▸ Fermeture de l'application installée"
    osascript -e 'tell application "Transcriber" to quit' >/dev/null 2>&1 || true
    for _ in $(seq 1 20); do
        pgrep -f "$DESTINATION/Contents/MacOS/Transcriber" >/dev/null || break
        sleep 0.5
    done
    # Pas de fermeture forcée : une capture en cours perdrait son fichier. À l'utilisateur
    # de terminer ce qu'il fait, puis de relancer l'installation.
    if pgrep -f "$DESTINATION/Contents/MacOS/Transcriber" >/dev/null; then
        echo "✗ L'application refuse de quitter (enregistrement en cours ?). Rien n'est remplacé."
        exit 1
    fi
fi

echo "▸ Installation dans $DESTINATION"
# ditto plutôt que cp : il conserve les liens symboliques des frameworks et les attributs
# étendus, dont dépend la validité de la signature.
rm -rf "$DESTINATION"
ditto "$SOURCE" "$DESTINATION"

codesign --verify --strict "$DESTINATION"
echo "✓ Installée : $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
    "$DESTINATION/Contents/Info.plist") ($CONFIGURATION)"
