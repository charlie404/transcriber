#!/bin/bash
#
# Lance Transcriber sur une bibliothèque de démonstration, avec des réglages isolés de ceux de
# l'auteur, sans rien écrire dans les préférences.
#
# Chaque réglage passe par le domaine des arguments de UserDefaults : il l'emporte sur les
# préférences à la lecture et n'est jamais enregistré. Les réglages qui exposeraient la
# configuration de l'auteur (moteur d'analyse externe, dossier surveillé, scripts, export de
# notes, lexique) reçoivent une valeur fixe ; tous les autres retombent sur leur valeur par
# défaut, celle qu'un nouvel utilisateur trouve au premier lancement.
#
# Ce que les arguments n'empêchent pas. Une modification faite dans les Réglages pendant la
# session est écrite dans les vraies préférences (AppSettings enregistre chaque changement),
# et toucher au moteur externe réécrit la clé d'API du trousseau : ne rien modifier dans les
# Réglages. AppKit enregistre aussi la taille et la position des fenêtres. Le script relève
# donc les préférences avant le lancement, les compare après la fermeture et donne la commande
# qui les remet en état si quelque chose a changé. Pour des visuels publics, un compte macOS
# dédié reste plus sûr que tout argument.
#
# Usage : Scripts/demo_launch.sh <espace de travail> [--theme system|light|dark]
#           [--langue system|en|fr|es|de|it|pt-BR|nl|ja|zh-Hans] [--app <Transcriber.app>]
#           [--accueil]
#
#   --accueil ouvre la fenêtre d'accueil du premier lancement ; sans cette option, elle est
#   tenue pour terminée. La terminer ou la fermer par « Configurer plus tard » écrit sa clé
#   dans les vraies préférences, que la comparaison de fin signale.
#
#   Le script attend que l'application soit quittée (⌘Q) pour faire la comparaison.
#   L'application par défaut est /Applications/Transcriber.app (ou TRANSCRIBER_APP) :
#   Scripts/install_app.sh la tient à jour.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUNDLE_ID="com.boldhouse.transcriber"
REAL_WORKSPACE="$HOME/Library/Application Support/$BUNDLE_ID"
SETTINGS_SOURCE="$ROOT/Transcriber/App/AppSettings.swift"

die() { echo "✗ $*" >&2; exit 1; }
usage() {
    echo "Usage : Scripts/demo_launch.sh <espace de travail> [--theme system|light|dark]" >&2
    echo "          [--langue system|en|fr|es|de|it|pt-BR|nl|ja|zh-Hans] [--app <Transcriber.app>] [--accueil]" >&2
    exit 2
}

WORKSPACE=""
THEME="system"
LANGUAGE="system"
APP="${TRANSCRIBER_APP:-/Applications/Transcriber.app}"
WELCOME_DONE="YES"
while [ $# -gt 0 ]; do
    case "$1" in
        --theme) [ $# -ge 2 ] || usage; THEME="$2"; shift 2 ;;
        --langue) [ $# -ge 2 ] || usage; LANGUAGE="$2"; shift 2 ;;
        --app) [ $# -ge 2 ] || usage; APP="$2"; shift 2 ;;
        --accueil) WELCOME_DONE="NO"; shift ;;
        -h|--help) usage ;;
        -*) usage ;;
        *) [ -z "$WORKSPACE" ] || usage; WORKSPACE="$1"; shift ;;
    esac
done
[ -n "$WORKSPACE" ] || usage

case "$THEME" in system|light|dark) ;; *) die "thème inconnu : $THEME (system, light ou dark)" ;; esac
# Région associée à chaque langue de l'interface : sans elle, les dates de la liste suivraient
# la région du Mac et une capture en anglais afficherait « 2 oct. 2026 ».
case "$LANGUAGE" in
    system) LOCALE="" ;;
    en) LOCALE="en_US" ;;
    fr) LOCALE="fr_FR" ;;
    es) LOCALE="es_ES" ;;
    de) LOCALE="de_DE" ;;
    it) LOCALE="it_IT" ;;
    pt-BR) LOCALE="pt_BR" ;;
    nl) LOCALE="nl_NL" ;;
    ja) LOCALE="ja_JP" ;;
    zh-Hans) LOCALE="zh_CN" ;;
    *) die "langue inconnue : $LANGUAGE" ;;
esac

absolute() { python3 -c 'import os, sys; print(os.path.realpath(os.path.expanduser(sys.argv[1])))' "$1"; }
WORKSPACE="$(absolute "$WORKSPACE")"

# Même garde que demo_library.sh : la démonstration ne s'ouvre jamais sur la bibliothèque réelle.
# La comparaison porte sur l'identité des dossiers (os.path.samefile), pas sur le texte des
# chemins : APFS ignore la casse, et « ~/library/application support/… » ou
# « /System/Volumes/Data/Users/… » désignent l'espace réel sans lui ressembler.
refuse_real_workspace() {
    python3 - "$@" <<'PY'
import os
import sys
import unicodedata

target, reals = sys.argv[1], [real for real in sys.argv[2:] if real]


def canonical(path):
    return unicodedata.normalize("NFC", os.path.realpath(os.path.expanduser(path))).casefold()


def ancestors(path):
    path = os.path.realpath(os.path.expanduser(path))
    while True:
        yield path
        parent = os.path.dirname(path)
        if parent == path:
            return
        path = parent


def same(first, second):
    try:
        return os.path.samefile(first, second)
    except OSError:
        # Un dossier qui n'existe pas n'a pas d'identité : on compare alors le texte, sans
        # tenir compte de la casse, ce qui refuse plutôt trop que pas assez.
        return canonical(first) == canonical(second)


for real in reals:
    if any(same(ancestor, real) for ancestor in ancestors(target)):
        print(f"c'est l'espace de travail réel ({real}), ou un dossier qu'il contient.")
        sys.exit(1)
    if any(same(ancestor, target) for ancestor in ancestors(real)):
        print(f"ce dossier contient l'espace de travail réel ({real}).")
        sys.exit(1)
PY
}

CONFIGURED="$(defaults read "$BUNDLE_ID" workspacePath 2>/dev/null || true)"
if ! REFUSAL="$(refuse_real_workspace "$WORKSPACE" "$REAL_WORKSPACE" "$CONFIGURED")"; then
    die "$REFUSAL"
fi
[ -f "$WORKSPACE/library.sqlite" ] || die "aucune bibliothèque dans $WORKSPACE. Lancez d'abord Scripts/demo_library.sh."
[ -x "$APP/Contents/MacOS/Transcriber" ] || die "application introuvable : $APP"

# Deux instances partageraient les mêmes préférences, et `open` se contenterait d'activer
# celle qui tourne, sans lui transmettre aucun argument.
if pgrep -x Transcriber >/dev/null; then
    die "Transcriber est déjà ouvert. Quittez-le avant de lancer la démonstration."
fi

hex() { printf '%s' "$1" | xxd -p | tr -d '\n'; }

COVERED=()
ARGS=()
override() {
    ARGS+=("-$1" "$2")
    COVERED+=("$1")
}

override workspacePath "$WORKSPACE"
override theme "$THEME"
# Une chaîne absente ne se passe pas en argument ; un dictionnaire vide, si : la lecture par
# `string(forKey:)` rend alors nil, l'état « aucun dossier surveillé ».
override watchedFolderPath '{}'
# Moteur externe désactivé, fournisseur Anthropic. Ni la configuration par défaut ni Ollama :
# avec Ollama, ouvrir l'onglet Analyse liste les modèles installés et, quand le modèle réglé
# n'y figure pas, en retient un autre. Cette affectation enregistre la configuration entière
# dans les vraies préférences et réécrit l'entrée de trousseau « externalIntelligence » avec
# la clé gardée en mémoire (SettingsView.listOllamaModels, AppSettings.externalIntelligence).
# Mesuré le 2 octobre 2026 : une séance lancée avec la configuration par défaut a désactivé
# le moteur de l'auteur dans ses préférences. Le fournisseur reste invisible tant que le moteur
# est désactivé. La configuration étant décodable, l'application lit la clé existante dans le
# trousseau : une écriture accidentelle la réécrirait telle quelle au lieu de l'effacer.
override externalIntelligence "<$(hex '{"isEnabled":false,"provider":"anthropic"}')>"
override postProcessingScripts "<$(hex '[]')>"
override noteExport "<$(hex '{"isEnabled":false,"format":"markdown","fileNameTemplate":"{{date}} {{title}}"}')>"
override lexicon '()'
# Écrit en toutes lettres plutôt que laissé au défaut : la démonstration n'enregistre rien.
override automaticCallRecording '<false/>'
override callRecordingConsentGiven '<false/>'
# Drapeau de la migration qui retire une seule fois le tour minimal resté à l'ancien défaut :
# posé ici, la migration ne s'applique pas aux préférences de l'auteur pendant la séance et
# n'écrit pas son drapeau.
override minDurationOnDefaultMigrated '<true/>'
# Accueil du premier lancement (ModelSetup.completedKey) : hors de AppSettings, donc absent de
# la vérification ci-dessous.
ARGS+=(-firstLaunchWelcomeCompleted "$WELCOME_DONE")

# Les autres réglages reçoivent une valeur d'un type que l'application ne lit pas (`as? Bool`,
# `as? Double`, `string(forKey:)` et `data(forKey:)` rendent nil sur un dictionnaire) : elle
# applique sa propre valeur par défaut, sans que ce script ait à la recopier.
for key in defaultLanguage defaultASRModel clusteringThreshold minDurationOn minDurationOff \
    similarityThreshold identifySpeakers removeFillers removeSilences notifyOnCompletion \
    autoStartProcessing showConfidence showTimecodes allowModelDownloads normalizeLoudness \
    reduceNoise computeUnits pedalEnabled pedalMapping purgeAudioAfterDays allowStreamImport \
    diarizeByChannel repairLanguageDrift showMenuBarExtra; do
    override "$key" '{}'
done

# Un réglage ajouté à AppSettings sans être couvert ici garderait la valeur de l'auteur.
if [ -f "$SETTINGS_SOURCE" ]; then
    KNOWN=$(sed -n '/private enum Keys/,/^    }/p' "$SETTINGS_SOURCE" |
        sed -n 's/.*static let [A-Za-z]* = "\([A-Za-z]*\)".*/\1/p')
    for key in $KNOWN; do
        case " ${COVERED[*]} " in
            *" $key "*) ;;
            *) echo "  Attention : le réglage « $key » n'est pas isolé, il garde la valeur des préférences." ;;
        esac
    done
fi

if [ "$LANGUAGE" = "system" ]; then
    # Les langues du Mac, passées explicitement : un choix de langue fait dans l'application
    # est enregistré dans son propre domaine et l'emporterait sinon.
    ARGS+=(-AppleLanguages "$(defaults read -g AppleLanguages 2>/dev/null || echo '(en)')" -AppLanguageOverride "")
else
    ARGS+=(-AppleLanguages "($LANGUAGE)" -AppLanguageOverride "$LANGUAGE" -AppleLocale "$LOCALE")
fi
# Pas de fenêtres restaurées depuis la dernière session de l'auteur.
ARGS+=(-ApplePersistenceIgnoreState YES)
# Dernier dossier parcouru par un panneau d'ouverture, gardé par AppKit dans les préférences de
# l'application : vide, le panneau d'import ne s'ouvre pas sur un dossier de l'auteur.
ARGS+=(-NSOSPLastRootDirectory '<>')
# Ni vérification de mise à jour ni demande d'autorisation de Sparkle pendant une séance de
# captures. Sans effet tant que le code ne démarre pas Sparkle.
ARGS+=(-SUEnableAutomaticChecks '<false/>')

SNAPSHOT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/transcriber-demo-prefs.XXXXXX")"
chmod 700 "$SNAPSHOT_DIR"
BEFORE="$SNAPSHOT_DIR/avant.plist"
AFTER="$SNAPSHOT_DIR/apres.plist"
defaults export "$BUNDLE_ID" "$BEFORE" 2>/dev/null || printf '{}' | plutil -convert binary1 -o "$BEFORE" -

echo "▸ Transcriber sur $WORKSPACE (thème $THEME, langue $LANGUAGE)"
echo "  Ne rien modifier dans les Réglages : tout changement serait écrit dans les vraies préférences."
echo "  Quittez l'application (⌘Q) pour terminer."
open -W -a "$APP" --args "${ARGS[@]}"

defaults export "$BUNDLE_ID" "$AFTER" 2>/dev/null || printf '{}' | plutil -convert binary1 -o "$AFTER" -
if python3 - "$BEFORE" "$AFTER" "$BUNDLE_ID" <<'PY'
import plistlib
import shlex
import sys

with open(sys.argv[1], "rb") as handle:
    before = plistlib.load(handle)
with open(sys.argv[2], "rb") as handle:
    after = plistlib.load(handle)
changed = sorted(key for key in before.keys() | after.keys() if before.get(key) != after.get(key))
if not changed:
    print("✓ Préférences inchangées.")
    sys.exit(0)
# La disposition des fenêtres est écrite par AppKit, quoi qu'on passe en argument.
layout = ("NSWindow Frame", "NSSplitView", "NSTableView", "NSToolbar", "NSNavPanel", "NSOutlineView")
print("Préférences modifiées pendant la séance :")
for key in changed:
    kind = "disposition des fenêtres" if key.startswith(layout) else "réglage"
    print(f"  {key[:90]} ({kind})")
# `defaults import` fusionne sans retirer : une clé apparue pendant la séance resterait. Elle
# se supprime à part, avant la réimportation des valeurs d'avant.
print("  Pour revenir à l'état d'avant la séance :")
for key in sorted(after.keys() - before.keys()):
    print(f"  defaults delete {sys.argv[3]} {shlex.quote(key)}")
if any(key in before for key in changed):
    print(f"  defaults import {sys.argv[3]} {shlex.quote(sys.argv[1])}")
sys.exit(1)
PY
then
    rm -rf "${SNAPSHOT_DIR:?}"
fi
