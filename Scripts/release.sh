#!/bin/bash
#
# Publie Transcriber hors App Store : archive Release, signature Developer ID de l'intérieur
# vers l'extérieur, contrôles, notarisation et agrafage, DMG, flux Sparkle,
# empreintes SHA-256. La procédure complète, prérequis compris, est dans RELEASING.md.
#
# Tout ce que le script produit reste dans build/release/<version>/ (<version>-dry-run/ en
# essai). Il ne publie rien et ne pousse rien. Hors de ce dossier, seuls sont écrits
# Transcriber.xcodeproj et Transcriber/Info.plist, que `xcodegen generate` régénère depuis
# project.yml (une publication s'arrête si ce second fichier, suivi par git, en sort modifié),
# et les caches d'Xcode, de SwiftPM et de generate_appcast
# (~/Library/Caches/Sparkle_generate_appcast).
#
# La signature est faite à la main plutôt que par `xcodebuild -exportArchive` : FFmpeg est rangé
# dans Contents/Resources/bin, où la signature ne cherche pas de code imbriqué et le scelle
# comme une ressource ; il faut donc le signer à part, avant l'application. Le mode --dry-run
# parcourt ainsi exactement le même chemin, avec l'identité de développement.
#
# Usage : Scripts/release.sh [options] [version]   (Scripts/release.sh --help pour le détail)

set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# --- Réglages ------------------------------------------------------------------------------

APP_NAME="Transcriber"
# Figé : il porte les préférences, les autorisations TCC et le trousseau des utilisateurs.
BUNDLE_ID="com.noobgang.transcriber"
TEAM_ID="7WQ87W86NJ"
DEPLOYMENT_TARGET="14.0"
# Apple silicon seulement : sans ARCHS explicite, une archive Release compilerait aussi x86_64.
RELEASE_ARCHS="arm64"
FEED_URL="https://charlie404.github.io/transcriber-releases/appcast.xml"
RELEASES_URL="https://github.com/charlie404/transcriber-releases"

SIGN_IDENTITY_RELEASE="${TRANSCRIBER_SIGN_IDENTITY:-Developer ID Application: NOOBGANG (7WQ87W86NJ)}"
SIGN_IDENTITY_DEV="${TRANSCRIBER_DEV_IDENTITY:-Apple Development: Charlie Bitan (3GLT8CNTB5)}"
NOTARY_PROFILE="${TRANSCRIBER_NOTARY_PROFILE:-transcriber-notary}"
NOTARY_TIMEOUT="${TRANSCRIBER_NOTARY_TIMEOUT:-2h}"
SPARKLE_BIN="${TRANSCRIBER_SPARKLE_BIN:-$ROOT/Vendor/Sparkle/bin}"
SPARKLE_ACCOUNT="${TRANSCRIBER_SPARKLE_ACCOUNT:-ed25519}"
SPARKLE_KEY_FILE="${TRANSCRIBER_SPARKLE_KEY_FILE:-}"
FFMPEG_SOURCE="${TRANSCRIBER_FFMPEG_SOURCE:-}"

APP_ENTITLEMENTS="$ROOT/Transcriber/Transcriber.entitlements"
# Pas « transcriber » : sur un volume insensible à la casse, le réglage par défaut de macOS,
# Contents/MacOS/transcriber et Contents/MacOS/Transcriber désignent le même fichier, et la
# copie de la commande écraserait l'exécutable de l'application. La commande reste dans
# Contents/MacOS parce que c'est là que Bundle.main désigne l'application, donc ses
# ressources et FFmpeg ; depuis Contents/Helpers, Bundle.main ne serait que ce dossier.
CLI_NAME="${TRANSCRIBER_CLI_NAME:-transcriber-cli}"
CLI_ENTITLEMENTS="${TRANSCRIBER_CLI_ENTITLEMENTS:-$ROOT/Transcriber/TranscriberCLI.entitlements}"
CLI_IDENTIFIER="$BUNDLE_ID.cli"
FFMPEG_DIR_REL="Contents/Resources/bin"
# Version et empreinte de l'archive compilée y sont épinglées ; le script et la ligne de
# configuration (README) partent avec les sources de chaque publication.
FFMPEG_BUILD_SCRIPT="$ROOT/Scripts/build_ffmpeg.sh"
FFMPEG_README="$ROOT/Vendor/FFmpeg/README.md"
# Sans désignation explicite, l'archive suivie dans le dépôt pour la version que compile
# build_ffmpeg.sh. Le dépôt public distribue les binaires, il porte donc aussi leurs sources.
if [ -z "$FFMPEG_SOURCE" ]; then
    FFMPEG_PINNED_VERSION="$(sed -n -E 's/^FFMPEG_VERSION="([^"]+)"$/\1/p' "$FFMPEG_BUILD_SCRIPT" 2>/dev/null || true)"
    if [ -n "$FFMPEG_PINNED_VERSION" ] &&
        [ -f "$ROOT/Vendor/FFmpeg/source/ffmpeg-$FFMPEG_PINNED_VERSION.tar.xz" ]; then
        FFMPEG_SOURCE="$ROOT/Vendor/FFmpeg/source/ffmpeg-$FFMPEG_PINNED_VERSION.tar.xz"
    fi
fi
# Chemins que la compilation lit : un fichier modifié ou non suivi ici change l'application.
GIT_PATHS=(project.yml Transcriber TranscriberCore Vendor Scripts Design)

DMG_BACKGROUND="$ROOT/Design/DMG/background.tiff"
DMG_DEFAULT_WIDTH=660
DMG_DEFAULT_HEIGHT=400
DMG_ICON_SIZE=128

# --- État ----------------------------------------------------------------------------------

DRY_RUN=0
ARG_VERSION=""
ARG_BUILD=""
NOTES=""
PREV_APPCAST=""
DMG_LAYOUT=1
CLEAN=0
ALLOW_DIRTY=0
SOURCE_APP=""

IDENTITY=""
IDENTITY_NAME=""
VERSION=""
BUILD=""
OUT=""
LOGS=""
WORK=""
APP=""
ARCHIVE=""
DMG=""
APPCAST=""
MAIN_EXEC=""
HAS_CLI=0
HAS_SPARKLE=0
SPARKLE_OK=1
SIGNING_PUBLIC_KEY=""
APP_PUBLIC_KEY=""
YML_VALUE=""
BG_WIDTH=0
BG_HEIGHT=0
APPCAST_ORIGIN="non produit"
PREVIOUS_FEED=""
COMMIT="inconnu"
DIRTY="inconnu"
DESIGNATED=""
RW_MOUNT=""
CHECK_MOUNT=""
FFMPEG_EMBEDDED_VERSION=""
WARNINGS=()
NOTARY_IDS=()
FFMPEG_VERSIONS=()
RESOURCE_BINS=()
DYLIBS=()
FRAMEWORKS=()

# --- Outils --------------------------------------------------------------------------------

step() { printf '\n▸ %s\n' "$*"; }
info() { printf '  %s\n' "$*"; }
warn() {
    printf '  ! %s\n' "$*" >&2
    WARNINGS+=("$*")
}
die() {
    printf '\n✗ %s\n' "$*" >&2
    exit 1
}
# En essai, ce qui manque encore (avant l'intégration) est signalé ; en publication, il arrête tout.
fail_or_warn() {
    if [ "$DRY_RUN" -eq 1 ]; then warn "$*"; else die "$*"; fi
}

# Une commande qui échoue sans message dit au moins où. Les sous-shells se taisent, sinon la
# même erreur s'afficherait deux fois.
on_error() {
    if [ "${BASH_SUBSHELL:-0}" -eq 0 ]; then
        printf '\n✗ Échec inattendu, ligne %s : %s\n' "$1" "$2" >&2
    fi
}
trap 'on_error "$LINENO" "$BASH_COMMAND"' ERR

# Une image restée montée bloquerait l'essai suivant et garderait un volume « Transcriber »
# dans le Finder.
cleanup() {
    local mount
    for mount in "$RW_MOUNT" "$CHECK_MOUNT"; do
        if [ -n "$mount" ]; then hdiutil detach -force "$mount" >/dev/null 2>&1 || true; fi
    done
}
trap cleanup EXIT

plist_value() { /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null || true; }
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
rel_out() { printf '%s' "${1#"$OUT"/}"; }

# Vrai si $1 précède strictement $2 dans l'ordre des numéros de version.
version_lt() {
    [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | awk 'NR == 1')" = "$1" ]
}

is_macho() {
    case "$(file -b "$1" 2>/dev/null)" in
        Mach-O*) return 0 ;;
        *) return 1 ;;
    esac
}

# Clé publique EdDSA au format de SUPublicEDKey : 32 octets encodés en base64.
valid_ed_key() {
    [ -n "$1" ] && [ "$(printf '%s' "$1" | base64 -D 2>/dev/null | wc -c | tr -d ' ')" = 32 ]
}

usage() {
    cat <<'EOF'
Usage : Scripts/release.sh [options] [version]

  version               version publiée (CFBundleShortVersionString). Par défaut celle de
                        project.yml ; une autre valeur n'est acceptée qu'avec --dry-run ou
                        --allow-dirty, pour que le dépôt décrive ce qui est publié.
  --build <n>           numéro de build (CFBundleVersion), même règle. Par défaut project.yml.
  --notes <fichier>     notes de version (.md, .html ou .txt), intégrées au flux Sparkle.
  --appcast <fichier>   flux à compléter. Par défaut, celui qui est en ligne.
  --no-dmg-layout       ne pas faire disposer la fenêtre du DMG par le Finder.
  --clean               refaire une version dont la publication est déjà terminée.
  --allow-dirty         accepter un dépôt modifié ou une version absente de project.yml.
  --dry-run             signer avec l'identité de développement, sans notarisation ni
                        agrafage ; sortie dans build/release/<version>-dry-run/.
  --app <chemin>        avec --dry-run seulement : partir d'une application déjà compilée.
  -h, --help            afficher cette aide.

Variables d'environnement (valeur par défaut entre parenthèses) :
  TRANSCRIBER_SIGN_IDENTITY     identité de publication
                                (Developer ID Application: NOOBGANG (7WQ87W86NJ))
  TRANSCRIBER_DEV_IDENTITY      identité du mode --dry-run
                                (Apple Development: Charlie Bitan (3GLT8CNTB5))
  TRANSCRIBER_NOTARY_PROFILE    profil de notarytool store-credentials (transcriber-notary)
  TRANSCRIBER_NOTARY_TIMEOUT    attente maximale d'un verdict de notarisation (2h)
  TRANSCRIBER_SPARKLE_BIN       outils Sparkle (Vendor/Sparkle/bin)
  TRANSCRIBER_SPARKLE_ACCOUNT   compte du trousseau qui garde la clé EdDSA (ed25519)
  TRANSCRIBER_SPARKLE_KEY_FILE  fichier de clé EdDSA, à la place du trousseau
  TRANSCRIBER_FFMPEG_SOURCE     archive des sources de FFmpeg (et sa signature .asc voisine),
                                exigée pour une publication, copiée avec build_ffmpeg.sh et
                                le README de Vendor/FFmpeg
                                (Vendor/FFmpeg/source/ffmpeg-<version>.tar.xz)
  TRANSCRIBER_CLI_NAME          nom de la commande dans Contents/MacOS (transcriber-cli)
  TRANSCRIBER_CLI_ENTITLEMENTS  entitlements de la commande
                                (Transcriber/TranscriberCLI.entitlements)
EOF
}

# --- Arguments et versions -----------------------------------------------------------------

need_value() {
    if [ -z "$2" ]; then die "l'option $1 attend une valeur"; fi
}

parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --dry-run) DRY_RUN=1 ;;
            --build) need_value "$1" "${2-}"; ARG_BUILD="$2"; shift ;;
            --notes) need_value "$1" "${2-}"; NOTES="$2"; shift ;;
            --appcast) need_value "$1" "${2-}"; PREV_APPCAST="$2"; shift ;;
            --app) need_value "$1" "${2-}"; SOURCE_APP="$2"; shift ;;
            --no-dmg-layout) DMG_LAYOUT=0 ;;
            --clean) CLEAN=1 ;;
            --allow-dirty) ALLOW_DIRTY=1 ;;
            -h | --help) usage; exit 0 ;;
            -*) die "option inconnue : $1 (voir --help)" ;;
            *)
                if [ -n "$ARG_VERSION" ]; then die "une seule version attendue, reçu aussi : $1"; fi
                ARG_VERSION="$1"
                ;;
        esac
        shift
    done

    if [ -n "$SOURCE_APP" ]; then
        # Une publication part toujours de l'archive : une application quelconque pourrait être
        # une compilation Debug, ou venir d'un autre état du dépôt.
        if [ "$DRY_RUN" -eq 0 ]; then die "--app n'est accepté qu'avec --dry-run"; fi
        SOURCE_APP="${SOURCE_APP%/}"
        case "$SOURCE_APP" in
            *.app) ;;
            *) die "--app attend le chemin d'un bundle .app : $SOURCE_APP" ;;
        esac
        if [ ! -d "$SOURCE_APP" ]; then die "application introuvable : $SOURCE_APP"; fi
        SOURCE_APP="$(cd "$SOURCE_APP" && pwd)"
    fi
    if [ -n "$NOTES" ]; then
        if [ ! -f "$NOTES" ]; then die "notes introuvables : $NOTES"; fi
        case "$NOTES" in
            *.md | *.html | *.txt) ;;
            *) die "notes en .md, .html ou .txt attendues (formats lus par generate_appcast) : $NOTES" ;;
        esac
        NOTES="$(cd "$(dirname "$NOTES")" && pwd)/$(basename "$NOTES")"
    fi
    if [ -n "$PREV_APPCAST" ]; then
        if [ ! -f "$PREV_APPCAST" ]; then die "flux introuvable : $PREV_APPCAST"; fi
        PREV_APPCAST="$(cd "$(dirname "$PREV_APPCAST")" && pwd)/$(basename "$PREV_APPCAST")"
    fi
}

# Valeur d'une clé de project.yml, rendue dans YML_VALUE (une fonction appelée dans $(...)
# ne pourrait pas arrêter le script proprement). Deux valeurs différentes rendraient la
# version ambiguë.
yml_value() {
    local values count
    values="$(sed -n -E "s/^[[:space:]]+$1:[[:space:]]*\"?([^\"#[:space:]]+)\"?[[:space:]]*(#.*)?$/\1/p" \
        "$ROOT/project.yml" | sort -u)"
    if [ -z "$values" ]; then die "$1 absent de project.yml"; fi
    count="$(printf '%s\n' "$values" | wc -l | tr -d ' ')"
    if [ "$count" != 1 ]; then die "$1 a plusieurs valeurs dans project.yml : $(printf '%s ' "$values")"; fi
    YML_VALUE="$values"
}

resolve_versions() {
    local expected_version expected_build origin version_re='^[0-9]+\.[0-9]+(\.[0-9]+)?$' build_re='^[0-9]+$'
    if [ -n "$SOURCE_APP" ]; then
        expected_version="$(plist_value "$SOURCE_APP/Contents/Info.plist" CFBundleShortVersionString)"
        expected_build="$(plist_value "$SOURCE_APP/Contents/Info.plist" CFBundleVersion)"
        origin="l'application fournie"
    else
        yml_value MARKETING_VERSION
        expected_version="$YML_VALUE"
        yml_value CURRENT_PROJECT_VERSION
        expected_build="$YML_VALUE"
        origin="project.yml"
    fi
    VERSION="${ARG_VERSION:-$expected_version}"
    BUILD="${ARG_BUILD:-$expected_build}"
    if ! [[ "$VERSION" =~ $version_re ]]; then die "version mal formée : $VERSION (attendu : 1.2 ou 1.2.3)"; fi
    # Sparkle compare CFBundleVersion pour savoir si une mise à jour est plus récente.
    if ! [[ "$BUILD" =~ $build_re ]]; then die "numéro de build mal formé : $BUILD (entier attendu)"; fi

    if [ "$VERSION" != "$expected_version" ] || [ "$BUILD" != "$expected_build" ]; then
        if [ -n "$SOURCE_APP" ]; then
            die "l'application fournie porte $expected_version ($expected_build), pas $VERSION ($BUILD)"
        fi
        if [ "$DRY_RUN" -eq 1 ] || [ "$ALLOW_DIRTY" -eq 1 ]; then
            warn "$origin indique $expected_version ($expected_build), la compilation portera $VERSION ($BUILD)"
        else
            die "$origin indique $expected_version ($expected_build), pas $VERSION ($BUILD) : mettez project.yml à jour et commitez, ou passez --allow-dirty"
        fi
    fi
}

prepare_output() {
    local suffix=""
    if [ "$DRY_RUN" -eq 1 ]; then suffix="-dry-run"; fi
    OUT="$ROOT/build/release/$VERSION$suffix"
    if [ -e "$OUT" ]; then
        # Une publication terminée n'est refaite que sur demande : ses fichiers ont peut-être déjà
        # été envoyés, et une nouvelle signature changerait leurs empreintes. Un essai, qui ne
        # se publie jamais, est simplement remplacé.
        if [ "$DRY_RUN" -eq 0 ] && [ -f "$OUT/release-info.txt" ] && [ "$CLEAN" -eq 0 ]; then
            die "${OUT#"$ROOT"/} contient déjà une publication terminée : --clean pour la refaire"
        fi
        case "$OUT" in
            "$ROOT"/build/release/?*) rm -rf "$OUT" ;;
            *) die "refus d'effacer $OUT" ;;
        esac
    fi
    LOGS="$OUT/logs"
    WORK="$OUT/work"
    mkdir -p "$LOGS" "$WORK/entitlements"
    APP="$OUT/$APP_NAME.app"
    ARCHIVE="$WORK/$APP_NAME.xcarchive"
    DMG="$OUT/$APP_NAME-$VERSION.dmg"
    APPCAST="$OUT/appcast.xml"
}

# --- Vérifications préalables --------------------------------------------------------------

# Nom de l'identité tel que codesign l'affiche (Authority=), qu'elle soit donnée par son nom
# ou par son empreinte SHA-1.
resolve_identity() {
    local list matches count hash_re='^[0-9A-Fa-f]{40}$'
    list="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    if [[ "$IDENTITY" =~ $hash_re ]]; then
        matches="$(grep -i -- "$IDENTITY" <<<"$list" || true)"
    else
        matches="$(grep -F -- "\"$IDENTITY\"" <<<"$list" || true)"
    fi
    if [ -z "$matches" ]; then
        die "identité de signature absente du trousseau : $IDENTITY (voir RELEASING.md, « Prérequis »)"
    fi
    count="$(printf '%s\n' "$matches" | wc -l | tr -d ' ')"
    if [ "$count" != 1 ]; then
        die "plusieurs certificats répondent à « $IDENTITY » : passez l'empreinte SHA-1 du bon dans TRANSCRIBER_SIGN_IDENTITY"
    fi
    IDENTITY_NAME="$(sed -E 's/^[^"]*"(.*)"[^"]*$/\1/' <<<"$matches")"
}

# Copie des entitlements en XML ASCII sans commentaires : Apple exige ce format, et le fichier
# source porte des commentaires accentués que codesign recopierait tels quels dans la signature.
prepare_entitlements() {
    local src="$1" dst="$2" name="${1#"$ROOT"/}"
    if [ ! -f "$src" ]; then die "entitlements introuvables : $name"; fi
    if ! plutil -lint -s "$src" >/dev/null; then die "entitlements mal formés : $name"; fi
    plutil -convert xml1 -o "$dst" "$src"
    if LC_ALL=C grep -q '[^ -~[:space:]]' "$dst"; then die "entitlements non ASCII après conversion : $name"; fi
    if grep -qF "\$(" "$dst"; then
        die "variables Xcode non résolues dans $name : la signature manuelle les copierait telles quelles"
    fi
    if [ "$(plist_value "$dst" com.apple.security.device.audio-input)" != true ]; then
        die "$name ne déclare pas com.apple.security.device.audio-input : sous runtime durci, le micro n'enregistrerait que du silence"
    fi
    if [ "$(plist_value "$dst" com.apple.security.get-task-allow)" = true ]; then
        die "$name déclare com.apple.security.get-task-allow, que la notarisation refuse"
    fi
}

write_ed25519_helper() {
    cat >"$WORK/ed25519.swift" <<'EOF'
// Outil interne de release.sh : dérive la clé publique d'une graine EdDSA et vérifie une
// signature Sparkle avec CryptoKit, pour prouver que l'application acceptera l'archive.
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}
switch arguments.count > 1 ? arguments[1] : "" {
case "public":
    guard arguments.count == 3,
          let text = try? String(contentsOfFile: arguments[2], encoding: .utf8),
          let seed = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          seed.count == 32,
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    else { fail("clé illisible : graine EdDSA de 32 octets encodée en base64 attendue") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "verify":
    guard arguments.count == 5,
          let data = FileManager.default.contents(atPath: arguments[2]),
          let signature = Data(base64Encoded: arguments[3]),
          let raw = Data(base64Encoded: arguments[4]),
          let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
    else { fail("arguments invalides") }
    exit(key.isValidSignature(signature, for: data) ? 0 : 1)
default:
    fail("usage : public <fichier de clé> | verify <fichier> <signature> <clé publique>")
}
EOF
}

ed25519() { xcrun swift "$WORK/ed25519.swift" "$@"; }

sparkle_preflight() {
    if [ ! -x "$SPARKLE_BIN/generate_appcast" ]; then
        fail_or_warn "generate_appcast introuvable dans ${SPARKLE_BIN#"$ROOT"/} : flux Sparkle impossible"
        SPARKLE_OK=0
        return 0
    fi
    write_ed25519_helper
    # La clé publique de la clé qui signera est comparée plus loin à SUPublicEDKey : quand elles
    # diffèrent, generate_appcast écrit l'entrée sans signature et se termine sans erreur, sur un
    # simple avertissement ; quand SUPublicEDKey manque, il ne dit rien.
    if [ -n "$SPARKLE_KEY_FILE" ]; then
        if [ ! -f "$SPARKLE_KEY_FILE" ]; then die "clé EdDSA introuvable : $SPARKLE_KEY_FILE"; fi
        SIGNING_PUBLIC_KEY="$(ed25519 public "$SPARKLE_KEY_FILE" 2>"$LOGS/ed25519.log")" ||
            die "clé EdDSA illisible : $SPARKLE_KEY_FILE ($(cat "$LOGS/ed25519.log"))"
    else
        info "lecture de la clé EdDSA dans le trousseau (compte $SPARKLE_ACCOUNT ; macOS peut demander l'accès)"
        SIGNING_PUBLIC_KEY="$("$SPARKLE_BIN/generate_keys" --account "$SPARKLE_ACCOUNT" -p \
            2>"$LOGS/generate_keys.log" | awk 'NF { last = $0 } END { print last }')" || SIGNING_PUBLIC_KEY=""
        SIGNING_PUBLIC_KEY="$(printf '%s' "$SIGNING_PUBLIC_KEY" | tr -d '[:space:]')"
    fi
    if ! valid_ed_key "$SIGNING_PUBLIC_KEY"; then
        fail_or_warn "aucune clé EdDSA utilisable (compte $SPARKLE_ACCOUNT ou TRANSCRIBER_SPARKLE_KEY_FILE) : voir RELEASING.md"
        SPARKLE_OK=0
    fi
}

git_state() {
    local changes
    if ! git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        fail_or_warn "pas de dépôt git : impossible de rattacher la publication à un commit"
        return 0
    fi
    COMMIT="$(git -C "$ROOT" rev-parse HEAD)"
    # Les fichiers non suivis comptent : XcodeGen compile tout ce que contient Transcriber/.
    changes="$(git -C "$ROOT" status --porcelain --untracked-files=normal -- "${GIT_PATHS[@]}")"
    if [ -z "$changes" ]; then
        DIRTY="non"
        return 0
    fi
    DIRTY="oui"
    printf '%s\n' "$changes" >"$LOGS/git-status.txt"
    if [ "$DRY_RUN" -eq 1 ] || [ "$ALLOW_DIRTY" -eq 1 ]; then
        warn "dépôt modifié : la compilation ne correspond à aucun commit (détail : logs/git-status.txt)"
    else
        die "dépôt modifié, la publication ne correspondrait à aucun commit (--allow-dirty pour passer outre) :
$changes"
    fi
}

preflight() {
    local tool
    step "Vérifications préalables"
    for tool in codesign ditto hdiutil plutil xmllint shasum spctl file otool lipo osascript \
        security git curl sips xattr; do
        if ! command -v "$tool" >/dev/null 2>&1; then die "outil introuvable : $tool"; fi
    done
    if [ -z "$SOURCE_APP" ]; then
        for tool in xcodegen xcodebuild; do
            if ! command -v "$tool" >/dev/null 2>&1; then die "outil introuvable : $tool"; fi
        done
    fi
    if [ "$DRY_RUN" -eq 0 ]; then
        for tool in notarytool stapler; do
            if ! xcrun --find "$tool" >/dev/null 2>&1; then die "xcrun $tool introuvable (Xcode requis)"; fi
        done
    fi

    if [ "$DRY_RUN" -eq 1 ]; then IDENTITY="$SIGN_IDENTITY_DEV"; else IDENTITY="$SIGN_IDENTITY_RELEASE"; fi
    resolve_identity
    # La notarisation n'accepte que Developer ID : un certificat Apple Distribution ou de
    # développement serait refusé après l'envoi, au bout de plusieurs minutes. Le nom d'un
    # certificat Developer ID se termine par l'équipe ; celui d'un certificat de développement
    # par un identifiant personnel, d'où le contrôle de l'équipe dans la signature elle-même.
    if [ "$DRY_RUN" -eq 0 ]; then
        case "$IDENTITY_NAME" in
            "Developer ID Application:"*"($TEAM_ID)") ;;
            *) die "une publication se signe avec le certificat Developer ID Application de l'équipe $TEAM_ID, pas « $IDENTITY_NAME »" ;;
        esac
    fi
    info "identité : $IDENTITY_NAME"

    prepare_entitlements "$APP_ENTITLEMENTS" "$WORK/entitlements/app.plist"
    if [ "$(plist_value "$WORK/entitlements/app.plist" com.apple.security.cs.disable-library-validation)" = true ]; then
        warn "l'application désactive la validation des bibliothèques sans héberger de greffons, ce qu'Apple déconseille ; FFmpeg tourne dans son propre processus et n'en a pas besoin"
    fi

    if [ "$DRY_RUN" -eq 0 ]; then
        info "profil de notarisation : $NOTARY_PROFILE"
        if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>"$LOGS/notary-profile.log"; then
            die "profil notarytool « $NOTARY_PROFILE » inutilisable (voir RELEASING.md) : $(tail -n 3 "$LOGS/notary-profile.log")"
        fi
    fi

    # Vérifié dès maintenant pour ne pas découvrir le conflit après dix minutes de compilation.
    if [ "$DMG_LAYOUT" -eq 1 ] && [ -e "/Volumes/$APP_NAME" ]; then
        die "/Volumes/$APP_NAME est déjà monté : éjectez-le, le Finder confondrait les deux volumes"
    fi

    sparkle_preflight
    if [ "$SPARKLE_OK" -eq 1 ]; then previous_appcast; fi
    git_state
    # LGPL : une publication embarque FFmpeg, donc ses sources partent avec elle. Exigé dès
    # maintenant pour ne pas le découvrir après les notarisations.
    if [ -n "$FFMPEG_SOURCE" ]; then
        if [ ! -f "$FFMPEG_SOURCE" ]; then die "sources de FFmpeg introuvables : $FFMPEG_SOURCE"; fi
    elif [ "$DRY_RUN" -eq 0 ]; then
        die "TRANSCRIBER_FFMPEG_SOURCE doit désigner l'archive des sources de FFmpeg, que la LGPL demande de publier avec le binaire (RELEASING.md, « Sources de FFmpeg »)"
    fi
}

# --- Compilation ---------------------------------------------------------------------------

build_archive() {
    local others
    step "Projet Xcode"
    if ! (cd "$ROOT" && xcodegen generate) >"$LOGS/xcodegen.log" 2>&1; then
        tail -n 20 "$LOGS/xcodegen.log" >&2
        die "xcodegen a échoué"
    fi
    # XcodeGen réécrit Transcriber/Info.plist, suivi par git, depuis project.yml : s'il change
    # ici, le commit publié portait un Info.plist périmé et le dépôt sortirait modifié.
    if [ "$DIRTY" = non ] &&
        [ -n "$(git -C "$ROOT" status --porcelain --untracked-files=normal -- "${GIT_PATHS[@]}")" ]; then
        fail_or_warn "xcodegen a modifié des fichiers du dépôt (Transcriber/Info.plist régénéré depuis project.yml ?) : committez-les, puis relancez"
    fi

    step "Archive Release $VERSION ($BUILD), $RELEASE_ARCHS"
    info "journal : logs/xcodebuild-archive.log (plusieurs minutes)"
    # Archive sans signature : chaque code embarqué est signé plus loin, de l'intérieur vers
    # l'extérieur, avec l'identité et les entitlements de la publication. Signer ici ne
    # donnerait que la signature de développement du projet, aussitôt remplacée.
    if ! xcodebuild archive \
        -project "$ROOT/Transcriber.xcodeproj" -scheme "$APP_NAME" -configuration Release \
        -destination 'generic/platform=macOS' \
        -archivePath "$ARCHIVE" -derivedDataPath "$WORK/DerivedData" \
        ARCHS="$RELEASE_ARCHS" ONLY_ACTIVE_ARCH=NO \
        MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" \
        CODE_SIGNING_ALLOWED=NO \
        >"$LOGS/xcodebuild-archive.log" 2>&1; then
        grep -E 'error:|ARCHIVE FAILED|BUILD FAILED' "$LOGS/xcodebuild-archive.log" | tail -n 20 >&2 || true
        die "l'archive a échoué (voir logs/xcodebuild-archive.log)"
    fi
    if [ ! -d "$ARCHIVE/Products/Applications/$APP_NAME.app" ]; then
        die "application absente de l'archive : $ARCHIVE/Products/Applications/$APP_NAME.app"
    fi
    # Apple : une dépendance sans SKIP_INSTALL=YES se dépose à part dans l'archive, qui
    # devient une « Generic Xcode Archive ».
    others="$(find "$ARCHIVE/Products" -mindepth 1 -maxdepth 1 ! -name Applications -print)"
    if [ -n "$others" ]; then
        warn "l'archive contient d'autres produits que l'application (SKIP_INSTALL manquant sur une cible ?) : $others"
    fi
    ditto "$ARCHIVE/Products/Applications/$APP_NAME.app" "$APP"
    check_resolved_packages
}

# Le projet généré n'a pas de Package.resolved suivi par git et Xcode résout donc les paquets
# à neuf : sans cette comparaison, une version de GRDB plus récente que celle des tests
# (TranscriberCore/Package.resolved) entrerait dans la publication. Les versions retenues se
# lisent dans le journal d'xcodebuild, à la section « Resolved source packages ».
check_resolved_packages() {
    local pinned="$ROOT/TranscriberCore/Package.resolved" resolved count i location want got
    resolved="$(awk '/^Resolved source packages:/ { inside = 1; next } inside && NF == 0 { inside = 0 } inside' \
        "$LOGS/xcodebuild-archive.log")"
    if [ -z "$resolved" ] || [ ! -f "$pinned" ]; then
        warn "versions des paquets non vérifiées (résolution absente du journal d'xcodebuild)"
        return 0
    fi
    printf '%s\n' "$resolved" >"$LOGS/resolved-packages.txt"
    count="$(plutil -extract pins raw -o - "$pinned" 2>/dev/null || echo 0)"
    i=0
    while [ "$i" -lt "$count" ]; do
        location="$(plutil -extract "pins.$i.location" raw -o - "$pinned")"
        want="$(plutil -extract "pins.$i.state.version" raw -o - "$pinned" 2>/dev/null || true)"
        got="$(awk -v url="$location" '$2 == url && $3 == "@" { print $4 }' <<<"$resolved")"
        if [ -z "$want" ] || [ -z "$got" ]; then
            warn "version de $location non vérifiée (voir logs/resolved-packages.txt)"
        elif [ "$got" != "$want" ]; then
            fail_or_warn "$location est compilé en $got, TranscriberCore/Package.resolved fixe $want : mettez ce fichier à jour après les tests"
        else
            info "paquet $location : $got, comme TranscriberCore/Package.resolved"
        fi
        i=$((i + 1))
    done
}

import_app() {
    step "Application fournie (--app)"
    info "$SOURCE_APP"
    ditto "$SOURCE_APP" "$APP"
}

# --- Contenu du bundle ---------------------------------------------------------------------

# Architecture, version minimale de macOS et bibliothèques liées de chaque Mach-O : un FFmpeg
# copié depuis Homebrew dépend de /opt/homebrew et plante chez tous les utilisateurs.
check_macho() {
    local path="$1" rel="$2" archs minos lib
    archs="$(lipo -archs "$path" 2>/dev/null || true)"
    case " $archs " in
        *" arm64 "*) ;;
        *) die "$rel ne contient pas de code arm64 (architectures : ${archs:-inconnues})" ;;
    esac
    minos="$(otool -l -arch arm64 "$path" | awk '
        $1 == "cmd" { inside = ($2 == "LC_BUILD_VERSION" || $2 == "LC_VERSION_MIN_MACOSX") }
        inside && !found && ($1 == "minos" || $1 == "version") { value = $2; found = 1 }
        END { print value }')"
    if [ -z "$minos" ]; then
        warn "$rel : version minimale de macOS illisible"
    elif version_lt "$DEPLOYMENT_TARGET" "$minos"; then
        die "$rel exige macOS $minos, au-delà de la cible $DEPLOYMENT_TARGET"
    fi
    while IFS= read -r lib; do
        case "$lib" in
            /usr/lib/* | /System/Library/* | @rpath/* | @executable_path/* | @loader_path/*) ;;
            *) die "$rel dépend de $lib, absent des Mac des utilisateurs (FFmpeg de Homebrew ?)" ;;
        esac
    done < <(otool -L -arch arm64 "$path" | awk 'NR > 1 { print $1 }')
}

# Code imbriqué admis dans un framework : le binaire du framework, plus les assistants que
# la documentation de Sparkle demande de signer un par un.
check_framework_member() {
    local framework="$1" member="$2" rel="$3"
    case "$framework" in
        Sparkle.framework)
            case "$member" in
                Versions/*/Sparkle | Versions/*/Autoupdate | Versions/*/Updater.app/Contents/MacOS/* | \
                    Versions/*/XPCServices/*.xpc/Contents/MacOS/*) return 0 ;;
            esac
            ;;
        *)
            case "$member" in
                "Versions/"*"/${framework%.framework}") return 0 ;;
            esac
            ;;
    esac
    die "code imprévu dans $framework : $rel (à signer explicitement dans ce script)"
}

inventory_code() {
    local path rel framework candidate
    RESOURCE_BINS=()
    DYLIBS=()
    FRAMEWORKS=()
    while IFS= read -r -d '' path; do
        if ! is_macho "$path"; then continue; fi
        rel="${path#"$APP"/}"
        check_macho "$path" "$rel"
        case "$rel" in
            "Contents/MacOS/$MAIN_EXEC" | "Contents/MacOS/$CLI_NAME") ;;
            Contents/Resources/*) RESOURCE_BINS+=("$path") ;;
            Contents/Frameworks/*.framework/*)
                framework="${rel#Contents/Frameworks/}"
                framework="${framework%%/*}"
                check_framework_member "$framework" "${rel#Contents/Frameworks/"$framework"/}" "$rel"
                ;;
            Contents/Frameworks/*.dylib) DYLIBS+=("$path") ;;
            *) die "code imprévu dans le bundle : $rel (à signer explicitement dans ce script)" ;;
        esac
    done < <(find "$APP" -type f -print0)
    for candidate in "$APP"/Contents/Frameworks/*.framework; do
        if [ -d "$candidate" ]; then FRAMEWORKS+=("$candidate"); fi
    done
    info "code à signer : ${#RESOURCE_BINS[@]} exécutable(s) dans Resources, ${#FRAMEWORKS[@]} framework(s), ${#DYLIBS[@]} bibliothèque(s), commande : $([ "$HAS_CLI" -eq 1 ] && echo oui || echo non)"
}

inspect_bundle() {
    local info_plist="$APP/Contents/Info.plist" value item
    local required=("Contents/MacOS/$CLI_NAME" "$FFMPEG_DIR_REL/ffmpeg" "$FFMPEG_DIR_REL/ffprobe"
        "Contents/Frameworks/Sparkle.framework")
    step "Contenu du bundle"
    if [ ! -f "$info_plist" ]; then die "Info.plist introuvable dans $APP_NAME.app"; fi
    # Des attributs étendus feraient refuser la signature (« detritus not allowed »).
    xattr -cr "$APP" 2>/dev/null || true

    value="$(plist_value "$info_plist" CFBundleIdentifier)"
    if [ "$value" != "$BUNDLE_ID" ]; then die "identifiant de bundle « $value », $BUNDLE_ID attendu"; fi
    value="$(plist_value "$info_plist" CFBundleShortVersionString)"
    if [ "$value" != "$VERSION" ]; then die "CFBundleShortVersionString vaut « $value », $VERSION attendu"; fi
    value="$(plist_value "$info_plist" CFBundleVersion)"
    if [ "$value" != "$BUILD" ]; then die "CFBundleVersion vaut « $value », $BUILD attendu"; fi
    value="$(plist_value "$info_plist" LSMinimumSystemVersion)"
    if [ "$value" != "$DEPLOYMENT_TARGET" ]; then warn "LSMinimumSystemVersion vaut « $value », $DEPLOYMENT_TARGET attendu"; fi
    value="$(plist_value "$info_plist" NSHumanReadableCopyright)"
    case "$value" in
        *Noobgang*) ;;
        *) warn "NSHumanReadableCopyright ne nomme pas Noobgang : « $value »" ;;
    esac

    MAIN_EXEC="$(plist_value "$info_plist" CFBundleExecutable)"
    if [ ! -f "$APP/Contents/MacOS/$MAIN_EXEC" ]; then die "exécutable principal introuvable : Contents/MacOS/$MAIN_EXEC"; fi
    if [ "$(lower "$CLI_NAME")" = "$(lower "$MAIN_EXEC")" ]; then
        die "la commande ($CLI_NAME) et l'application ($MAIN_EXEC) portent le même nom à la casse près : sur un volume insensible à la casse, l'une écrase l'autre"
    fi
    # Si la copie de la commande a malgré tout écrasé l'application, l'exécutable principal ne
    # lie plus SwiftUI.
    if ! grep -q '/SwiftUI.framework/' <<<"$(otool -L "$APP/Contents/MacOS/$MAIN_EXEC")"; then
        die "l'exécutable principal ne lie pas SwiftUI : a-t-il été remplacé par la commande ?"
    fi

    for item in "${required[@]}"; do
        if [ ! -e "$APP/$item" ]; then fail_or_warn "absent du bundle : $item"; fi
    done
    # Les licences voyagent avec les binaires : la LGPL v2.1 (article 1, que l'article 4 applique
    # à la forme exécutable) pour FFmpeg, les avis MIT et BSD de son fichier LICENSE pour Sparkle.
    # Recherche dans les fichiers texte seulement, quel que soit leur emplacement sous Resources.
    if [ -f "$APP/$FFMPEG_DIR_REL/ffmpeg" ] &&
        ! grep -rIqs 'GNU LESSER GENERAL PUBLIC LICENSE' "$APP/Contents/Resources"; then
        fail_or_warn "texte de la LGPL absent de Contents/Resources : FFmpeg ne se redistribue pas sans lui"
    fi
    if [ -d "$APP/Contents/Frameworks/Sparkle.framework" ] &&
        ! grep -rIqs 'Andy Matuschak' "$APP/Contents/Resources"; then
        fail_or_warn "licence de Sparkle absente de Contents/Resources : ses avis MIT et BSD doivent accompagner le binaire"
    fi
    if [ -f "$APP/Contents/MacOS/$CLI_NAME" ]; then HAS_CLI=1; fi
    if [ "$HAS_CLI" -eq 1 ]; then
        prepare_entitlements "$CLI_ENTITLEMENTS" "$WORK/entitlements/cli.plist"
    fi

    if [ -d "$APP/Contents/Frameworks/Sparkle.framework" ]; then
        HAS_SPARKLE=1
        value="$(plist_value "$info_plist" SUFeedURL)"
        if [ "$value" != "$FEED_URL" ]; then fail_or_warn "SUFeedURL vaut « $value », $FEED_URL attendu"; fi
        APP_PUBLIC_KEY="$(plist_value "$info_plist" SUPublicEDKey)"
        if ! valid_ed_key "$APP_PUBLIC_KEY"; then
            fail_or_warn "SUPublicEDKey absente ou invalide dans Info.plist : Sparkle refuserait toute mise à jour"
            SPARKLE_OK=0
        elif [ "$SPARKLE_OK" -eq 1 ] && [ "$SIGNING_PUBLIC_KEY" != "$APP_PUBLIC_KEY" ]; then
            # Vérifié avant la signature et la notarisation, qui prennent de longues minutes.
            fail_or_warn "la clé EdDSA qui signerait ($SIGNING_PUBLIC_KEY) n'est pas SUPublicEDKey ($APP_PUBLIC_KEY) : generate_appcast laisserait l'archive sans signature et l'application refuserait la mise à jour"
            SPARKLE_OK=0
        fi
        info "Sparkle $(plist_value "$APP/Contents/Frameworks/Sparkle.framework/Resources/Info.plist" CFBundleShortVersionString)"
    else
        SPARKLE_OK=0
    fi
    inventory_code
}

# --- Signature -----------------------------------------------------------------------------

# Runtime durci et horodatage sécurisé sur chaque code : la notarisation exige les deux, et
# sans --timestamp explicite codesign n'horodate pas toujours.
sign() {
    local target="$1"
    shift
    if ! codesign --force --sign "$IDENTITY" --options runtime --timestamp "$@" "$target" \
        >>"$LOGS/codesign.log" 2>&1; then
        tail -n 15 "$LOGS/codesign.log" >&2
        die "signature impossible : $(rel_app "$target")"
    fi
    info "signé : $(rel_app "$target")"
}

rel_app() {
    if [ "$1" = "$APP" ]; then printf '%s.app' "$APP_NAME"; else printf '%s' "${1#"$APP"/}"; fi
}

# Ordre et options de la documentation de Sparkle (« Code Signing », guide Sandboxing) : les
# services XPC, Autoupdate et Updater.app d'abord, le framework ensuite. Downloader.xpc garde
# ses entitlements. Pas de --deep, qui appliquerait les mêmes options à tout.
sign_sparkle() {
    local framework="$1" version_dir
    version_dir="$framework/Versions/$(readlink "$framework/Versions/Current")"
    if [ -d "$version_dir/XPCServices/Installer.xpc" ]; then sign "$version_dir/XPCServices/Installer.xpc"; fi
    if [ -d "$version_dir/XPCServices/Downloader.xpc" ]; then
        sign "$version_dir/XPCServices/Downloader.xpc" --preserve-metadata=entitlements
    fi
    if [ -f "$version_dir/Autoupdate" ]; then sign "$version_dir/Autoupdate"; fi
    if [ -d "$version_dir/Updater.app" ]; then sign "$version_dir/Updater.app"; fi
    sign "$framework"
}

sign_bundle() {
    local path
    step "Signature, de l'intérieur vers l'extérieur"
    # FFmpeg et tout Mach-O rangé dans Resources : la signature de l'application les scelle comme
    # des ressources sans les signer. Le préfixe donne à ffmpeg l'identifiant
    # com.noobgang.transcriber.ffmpeg au lieu de « ffmpeg ».
    for path in ${RESOURCE_BINS[@]+"${RESOURCE_BINS[@]}"}; do sign "$path" --prefix "$BUNDLE_ID."; done
    for path in ${FRAMEWORKS[@]+"${FRAMEWORKS[@]}"}; do
        if [ "$(basename "$path")" = Sparkle.framework ]; then sign_sparkle "$path"; else sign "$path"; fi
    done
    for path in ${DYLIBS[@]+"${DYLIBS[@]}"}; do sign "$path"; done
    if [ "$HAS_CLI" -eq 1 ]; then
        sign "$APP/Contents/MacOS/$CLI_NAME" --identifier "$CLI_IDENTIFIER" \
            --entitlements "$WORK/entitlements/cli.plist"
    fi
    sign "$APP" --entitlements "$WORK/entitlements/app.plist"
}

# --- Contrôles -----------------------------------------------------------------------------

# Identité, équipe, horodatage et (pour du code) runtime durci, lus dans la signature même.
audit_signature() {
    local path="$1" rel="$2" kind="$3" details authority
    details="$(codesign -dvv "$path" 2>&1)" || die "signature illisible : $rel"
    authority="$(awk 'index($0, "Authority=") == 1 && !seen { print substr($0, 11); seen = 1 }' <<<"$details")"
    if [ "$authority" != "$IDENTITY_NAME" ]; then die "$rel est signé par « ${authority:-personne} », pas par « $IDENTITY_NAME »"; fi
    if ! grep -q "^TeamIdentifier=$TEAM_ID\$" <<<"$details"; then die "$rel : équipe différente de $TEAM_ID"; fi
    if ! grep -q '^Timestamp=' <<<"$details"; then die "$rel : signature sans horodatage sécurisé"; fi
    if [ "$kind" = code ] && ! grep -Eq 'flags=0x[0-9a-f]+\([^)]*runtime' <<<"$details"; then
        die "$rel : runtime durci absent"
    fi
}

check_effective_entitlements() {
    local path="$1" label="$2" effective="$WORK/effective-entitlements.plist"
    codesign -d --entitlements - --xml "$path" >"$effective" 2>/dev/null || die "entitlements illisibles : $label"
    if [ "$(plist_value "$effective" com.apple.security.device.audio-input)" != true ]; then
        die "$label : com.apple.security.device.audio-input absent de la signature, le micro n'enregistrerait que du silence"
    fi
    if [ "$(plist_value "$effective" com.apple.security.get-task-allow)" = true ]; then
        die "$label : com.apple.security.get-task-allow présent, la notarisation le refuserait"
    fi
    info "$label : audio-input présent, get-task-allow absent"
}

verify_bundle() {
    local path count=0
    step "Contrôle des signatures"
    if ! codesign --verify --deep --strict --verbose=2 "$APP" >"$LOGS/codesign-verify.log" 2>&1; then
        tail -n 20 "$LOGS/codesign-verify.log" >&2
        die "codesign --verify --deep --strict échoue"
    fi
    info "codesign --verify --deep --strict : valide"
    while IFS= read -r -d '' path; do
        if ! is_macho "$path"; then continue; fi
        # --deep ne revérifie pas en tant que code ce qui est scellé comme ressource (FFmpeg).
        if ! codesign --verify --strict "$path" >>"$LOGS/codesign-verify.log" 2>&1; then
            die "signature invalide : ${path#"$APP"/}"
        fi
        audit_signature "$path" "${path#"$APP"/}" code
        count=$((count + 1))
    done < <(find "$APP" -type f -print0)
    info "$count Mach-O : identité, équipe $TEAM_ID, horodatage et runtime durci vérifiés"
    check_effective_entitlements "$APP" "application"
    if [ "$HAS_CLI" -eq 1 ]; then check_effective_entitlements "$APP/Contents/MacOS/$CLI_NAME" "commande"; fi
    DESIGNATED="$(codesign -d -r- "$APP" 2>&1 | awk 'index($0, "designated => ") == 1 { print substr($0, 15) }')"
    info "exigence désignée : $DESIGNATED"
}

smoke_test() {
    local tool binary output configuration
    step "Essai des exécutables signés"
    if [ "$HAS_CLI" -eq 0 ] && [ ! -d "$APP/$FFMPEG_DIR_REL" ]; then info "ni commande ni FFmpeg à essayer"; fi
    if [ "$HAS_CLI" -eq 1 ]; then
        # L'aide est servie avant toute ouverture de l'espace de travail : l'essai n'écrit rien.
        if ! "$APP/Contents/MacOS/$CLI_NAME" --help >"$LOGS/cli-help.log" 2>&1; then
            die "la commande signée ne démarre pas (voir logs/cli-help.log)"
        fi
        info "commande : démarre sous runtime durci"
    fi
    for tool in ffmpeg ffprobe; do
        binary="$APP/$FFMPEG_DIR_REL/$tool"
        if [ ! -f "$binary" ]; then continue; fi
        output="$("$binary" -version 2>&1)" || die "$tool signé ne démarre pas : $(printf '%s\n' "$output" | tail -n 3)"
        printf '%s\n' "$output" >"$LOGS/$tool-version.log"
        configuration="$(awk 'index($0, "configuration:") == 1' <<<"$output")"
        if [ -z "$configuration" ]; then die "$tool n'affiche pas sa configuration de compilation : licence invérifiable"; fi
        # FFmpeg (ffmpeg.org/legal.html) : une version LGPL se compile sans --enable-gpl ni
        # --enable-nonfree.
        case "$configuration" in
            *--enable-gpl* | *--enable-nonfree*)
                die "$tool est compilé avec --enable-gpl ou --enable-nonfree : la 1.0 embarque une version LGPL"
                ;;
        esac
        FFMPEG_VERSIONS+=("$(awk 'NR == 1' <<<"$output")")
        # « ffmpeg version 9.0.2 Copyright… » : la version désigne l'archive des sources à joindre.
        if [ "$tool" = ffmpeg ]; then FFMPEG_EMBEDDED_VERSION="$(awk 'NR == 1 { print $3 }' <<<"$output")"; fi
        info "$tool : $(awk 'NR == 1' <<<"$output"), sans --enable-gpl ni --enable-nonfree"
    done
}

# LGPL v2.1 (articles 0 et 4) et ffmpeg.org/legal.html : les binaires de FFmpeg se publient au
# même endroit que les sources exactes dont ils sont issus. Scripts/build_ffmpeg.sh épingle la
# version et l'empreinte de l'archive compilée ; une archive qui s'en écarte publierait d'autres
# sources que celles du binaire.
check_ffmpeg_sources() {
    local name sum pinned_version pinned_sum
    if [ ! -f "$APP/$FFMPEG_DIR_REL/ffmpeg" ]; then return 0; fi
    step "Sources de FFmpeg"
    if [ -z "$FFMPEG_SOURCE" ]; then
        warn "sources de FFmpeg non désignées (TRANSCRIBER_FFMPEG_SOURCE) : une publication les exige"
        return 0
    fi
    name="$(basename "$FFMPEG_SOURCE")"
    if [ "$name" != "ffmpeg-$FFMPEG_EMBEDDED_VERSION.tar.xz" ]; then
        fail_or_warn "$name ne correspond pas au FFmpeg embarqué (version ${FFMPEG_EMBEDDED_VERSION:-illisible}) : ffmpeg-$FFMPEG_EMBEDDED_VERSION.tar.xz attendu"
    fi
    pinned_version="$(sed -n -E 's/^FFMPEG_VERSION="([^"]+)"$/\1/p' "$FFMPEG_BUILD_SCRIPT" 2>/dev/null || true)"
    pinned_sum="$(sed -n -E 's/^FFMPEG_SHA256="([0-9a-f]{64})"$/\1/p' "$FFMPEG_BUILD_SCRIPT" 2>/dev/null || true)"
    if [ -z "$pinned_version" ] || [ -z "$pinned_sum" ]; then
        fail_or_warn "version ou empreinte de FFmpeg introuvable dans Scripts/build_ffmpeg.sh : sources invérifiables"
    else
        if [ "$pinned_version" != "$FFMPEG_EMBEDDED_VERSION" ]; then
            fail_or_warn "le FFmpeg embarqué (${FFMPEG_EMBEDDED_VERSION:-illisible}) n'est pas celui que compile Scripts/build_ffmpeg.sh ($pinned_version)"
        fi
        sum="$(shasum -a 256 "$FFMPEG_SOURCE" | awk '{ print $1 }')"
        if [ "$sum" != "$pinned_sum" ]; then
            fail_or_warn "$name n'a pas l'empreinte épinglée dans Scripts/build_ffmpeg.sh ($sum au lieu de $pinned_sum)"
        else
            info "$name : empreinte épinglée dans Scripts/build_ffmpeg.sh"
        fi
    fi
    if [ ! -f "$FFMPEG_README" ]; then
        fail_or_warn "Vendor/FFmpeg/README.md introuvable : la ligne de configuration ne partirait pas avec les sources"
    fi
    if [ ! -f "$FFMPEG_SOURCE.asc" ]; then warn "$name.asc absente à côté de l'archive : la signature de ffmpeg.org ne sera pas jointe"; fi
}

# --- Notarisation --------------------------------------------------------------------------

notarize() {
    local file="$1" label="$2" result="$LOGS/notary-$2.json" log="$LOGS/notary-$2-log.json" id status
    info "envoi de $(rel_out "$file") au service de notarisation, attente du verdict"
    xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait \
        --timeout "$NOTARY_TIMEOUT" --output-format json >"$result" 2>"$LOGS/notary-$label.err" || true
    id="$(plutil -extract id raw -o - "$result" 2>/dev/null || true)"
    status="$(plutil -extract status raw -o - "$result" 2>/dev/null || true)"
    # Délai dépassé : notarytool laisse la sortie standard vide et écrit son JSON, identifiant
    # compris, sur la sortie d'erreur. Ce n'est pas un refus, la soumission continue chez Apple.
    if [ -z "$id" ] && [ -z "$status" ]; then
        id="$(plutil -extract id raw -o - "$LOGS/notary-$label.err" 2>/dev/null || true)"
        if [ -n "$id" ] && grep -q 'Timeout' "$LOGS/notary-$label.err"; then
            die "pas de verdict après $NOTARY_TIMEOUT pour $(rel_out "$file") : la soumission $id continue chez Apple (xcrun notarytool info $id --keychain-profile $NOTARY_PROFILE) ; relancer le script une fois qu'elle est acceptée"
        fi
    fi
    # Apple demande de lire le journal même après une acceptation : il peut porter des
    # avertissements à corriger avant la version suivante.
    if [ -n "$id" ]; then
        xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" "$log" >/dev/null 2>&1 ||
            warn "journal de notarisation indisponible pour $id"
        NOTARY_IDS+=("$label : $id")
    fi
    if [ "$status" != Accepted ]; then
        cat "$LOGS/notary-$label.err" >&2
        if [ -f "$log" ]; then grep -E '"(message|path|severity)"' "$log" >&2 || true; fi
        die "notarisation de $(rel_out "$file") refusée : statut « ${status:-aucun} », soumission ${id:-inconnue} (logs/$(basename "$log"))"
    fi
    if [ -f "$log" ] && grep -q '"severity"' "$log"; then
        warn "le journal de notarisation de $(rel_out "$file") signale des problèmes : logs/$(basename "$log")"
    fi
    info "accepté (soumission $id)"
}

staple() {
    if ! xcrun stapler staple "$1" >>"$LOGS/stapler.log" 2>&1 || ! xcrun stapler validate "$1" >>"$LOGS/stapler.log" 2>&1; then
        tail -n 10 "$LOGS/stapler.log" >&2
        die "agrafage impossible : $(rel_out "$1")"
    fi
    info "ticket agrafé : $(rel_out "$1")"
}

notarize_app() {
    step "Notarisation de l'application"
    if [ "$DRY_RUN" -eq 1 ]; then
        info "sautée (--dry-run)"
        return 0
    fi
    # Le service n'accepte pas un .app nu : il reçoit un zip, et le ticket s'agrafe ensuite sur
    # l'application elle-même, qui partira dans le DMG.
    ditto -c -k --keepParent "$APP" "$WORK/$APP_NAME-notarization.zip"
    notarize "$WORK/$APP_NAME-notarization.zip" app
    staple "$APP"
}

# Gatekeeper : seul juge de ce que verra l'utilisateur. En essai, le refus est attendu, un
# certificat de développement n'étant pas reconnu.
assess() {
    local target="$1" label="$2" output
    shift 2
    output="$(spctl --assess -vv "$@" "$target" 2>&1 || true)"
    printf '%s\n' "$output" >"$LOGS/spctl-$label.log"
    output="${output//"$OUT"\//}"
    if [ "$DRY_RUN" -eq 1 ]; then
        info "Gatekeeper ($label, refus attendu en essai) : $(printf '%s' "$output" | tr '\n' ' ')"
        return 0
    fi
    case "$output" in
        *"accepted"*"source=Notarized Developer ID"*) info "Gatekeeper ($label) : accepté, Notarized Developer ID" ;;
        *) die "Gatekeeper refuse $(rel_out "$target") : $output" ;;
    esac
}

# --- Image disque --------------------------------------------------------------------------

# Taille du fond en points, rendue dans BG_WIDTH et BG_HEIGHT : la fenêtre du Finder se mesure
# en points, un fond Retina en pixels.
background_points() {
    local properties width height dpi
    properties="$(sips -g pixelWidth -g pixelHeight -g dpiWidth "$1" 2>/dev/null || true)"
    width="$(awk '$1 == "pixelWidth:" { print $2 }' <<<"$properties")"
    height="$(awk '$1 == "pixelHeight:" { print $2 }' <<<"$properties")"
    dpi="$(awk '$1 == "dpiWidth:" { printf "%d", $2 }' <<<"$properties")"
    if [ -z "$width" ] || [ -z "$height" ]; then die "dimensions illisibles : ${1#"$ROOT"/}"; fi
    if [ -z "$dpi" ] || [ "$dpi" -le 0 ]; then dpi=72; fi
    BG_WIDTH=$((width * 72 / dpi))
    BG_HEIGHT=$((height * 72 / dpi))
}

write_layout_script() {
    cat >"$1" <<'EOF'
-- Disposition de la fenêtre du DMG : le Finder seul sait écrire le .DS_Store qui la retient.
on run argv
	set volumeName to item 1 of argv
	set appItem to item 2 of argv
	set useBackground to (item 3 of argv) is "1"
	set windowWidth to (item 4 of argv) as integer
	set windowHeight to (item 5 of argv) as integer
	set appX to (item 6 of argv) as integer
	set appY to (item 7 of argv) as integer
	set linkX to (item 8 of argv) as integer
	set linkY to (item 9 of argv) as integer
	set iconSize to (item 10 of argv) as integer
	tell application "Finder"
		with timeout of 120 seconds
			tell disk volumeName
				open
				tell container window
					set current view to icon view
					set toolbar visible to false
					set statusbar visible to false
					set bounds to {200, 120, 200 + windowWidth, 120 + windowHeight}
				end tell
				set viewOptions to the icon view options of container window
				tell viewOptions
					set arrangement to not arranged
					set icon size to iconSize
					set text size to 13
					set label position to bottom
					set shows item info to false
					set shows icon preview to true
				end tell
				if useBackground then
					set background picture of viewOptions to file ".background:background.tiff"
				end if
				-- Un Finder qui affiche les fichiers cachés (AppleShowAllFiles) montre .background et
				-- décale la grille : on écarte d'abord tout hors de la fenêtre, puis on place les
				-- deux icônes utiles.
				set position of every item of container window to {windowWidth + 200, 100}
				set position of item appItem of container window to {appX, appY}
				set position of item "Applications" of container window to {linkX, linkY}
				close
				open
				update without registering applications
				delay 2
				close
			end tell
		end timeout
	end tell
end run
EOF
}

detach() {
    local _
    for _ in 1 2 3 4 5; do
        if hdiutil detach "$1" >>"$LOGS/hdiutil.log" 2>&1; then return 0; fi
        sleep 2
    done
    hdiutil detach -force "$1" >>"$LOGS/hdiutil.log" 2>&1 || die "impossible d'éjecter $1"
}

layout_dmg() {
    local image="$1" use_background="$2" width="$3" height="$4" script="$WORK/dmg-layout.applescript" waited=0
    write_layout_script "$script"
    if [ -e "/Volumes/$APP_NAME" ]; then
        die "/Volumes/$APP_NAME est déjà monté : éjectez-le, le Finder confondrait les deux volumes"
    fi
    hdiutil attach -readwrite -noverify -noautoopen "$image" >>"$LOGS/hdiutil.log" 2>&1 ||
        die "montage de l'image impossible (voir logs/hdiutil.log)"
    RW_MOUNT="/Volumes/$APP_NAME"
    if [ ! -d "$RW_MOUNT" ]; then die "volume introuvable après montage : $RW_MOUNT"; fi
    info "disposition par le Finder (macOS demande l'autorisation d'automatisation au premier essai)"
    if ! osascript "$script" "$APP_NAME" "$APP_NAME.app" "$use_background" "$width" "$height" \
        $((width / 4)) $((height / 2)) $((width * 3 / 4)) $((height / 2)) "$DMG_ICON_SIZE" \
        >"$LOGS/dmg-layout.log" 2>&1; then
        cat "$LOGS/dmg-layout.log" >&2
        die "le Finder n'a pas disposé la fenêtre : autorisez l'automatisation du Finder (Réglages Système, Confidentialité et sécurité, Automatisation) ou relancez avec --no-dmg-layout"
    fi
    # Le Finder écrit .DS_Store après coup ; démonter avant ferait perdre la disposition.
    while [ ! -f "$RW_MOUNT/.DS_Store" ] && [ "$waited" -lt 15 ]; do
        sleep 1
        waited=$((waited + 1))
    done
    if [ ! -f "$RW_MOUNT/.DS_Store" ]; then die "le Finder n'a pas enregistré la disposition (.DS_Store absent)"; fi
    sync
    detach "$RW_MOUNT"
    RW_MOUNT=""
}

# L'image finale est relue telle qu'un utilisateur la recevra : lien Applications, signature
# de l'application, ticket agrafé, disposition.
check_dmg_content() {
    CHECK_MOUNT="$WORK/dmg-check"
    mkdir -p "$CHECK_MOUNT"
    hdiutil attach -readonly -nobrowse -noautoopen -noverify -mountpoint "$CHECK_MOUNT" "$DMG" \
        >>"$LOGS/hdiutil.log" 2>&1 || die "relecture de l'image impossible"
    if [ ! -L "$CHECK_MOUNT/Applications" ] || [ "$(readlink "$CHECK_MOUNT/Applications")" != /Applications ]; then
        die "lien Applications absent de l'image"
    fi
    if ! codesign --verify --deep --strict "$CHECK_MOUNT/$APP_NAME.app" >>"$LOGS/codesign-verify.log" 2>&1; then
        die "l'application copiée dans l'image ne passe plus la vérification de signature"
    fi
    if [ "$DMG_LAYOUT" -eq 1 ] && [ ! -f "$CHECK_MOUNT/.DS_Store" ]; then die "disposition absente de l'image"; fi
    if [ "$DRY_RUN" -eq 0 ] && ! xcrun stapler validate "$CHECK_MOUNT/$APP_NAME.app" >>"$LOGS/stapler.log" 2>&1; then
        die "l'application de l'image n'a pas de ticket agrafé"
    fi
    detach "$CHECK_MOUNT"
    CHECK_MOUNT=""
    info "image relue : application signée, lien Applications$([ "$DMG_LAYOUT" -eq 1 ] && echo ", disposition")"
}

build_dmg() {
    local stage="$WORK/dmg" image="$WORK/$APP_NAME-rw.dmg" width="$DMG_DEFAULT_WIDTH" height="$DMG_DEFAULT_HEIGHT" use_background=0
    step "Image disque"
    mkdir -p "$stage"
    ditto "$APP" "$stage/$APP_NAME.app"
    # Le lien invite à copier l'application hors de l'image plutôt qu'à la lancer depuis elle.
    ln -s /Applications "$stage/Applications"
    if [ -f "$DMG_BACKGROUND" ]; then
        if [ "$DMG_LAYOUT" -eq 1 ]; then
            mkdir "$stage/.background"
            cp "$DMG_BACKGROUND" "$stage/.background/background.tiff"
            background_points "$DMG_BACKGROUND"
            width="$BG_WIDTH"
            height="$BG_HEIGHT"
            use_background=1
            info "fond : ${DMG_BACKGROUND#"$ROOT"/} ($width × $height points)"
        else
            warn "fond du DMG ignoré : seule la disposition du Finder l'applique"
        fi
    fi
    # APFS et compression lzfse (ULFO) : recommandés par Sparkle pour la vitesse d'ouverture ;
    # Apple déconseille par ailleurs les images très compressées à la notarisation.
    hdiutil create -volname "$APP_NAME" -srcfolder "$stage" -fs APFS -format UDRW -ov "$image" \
        >>"$LOGS/hdiutil.log" 2>&1 || die "création de l'image impossible (voir logs/hdiutil.log)"
    if [ "$DMG_LAYOUT" -eq 1 ]; then layout_dmg "$image" "$use_background" "$width" "$height"; fi
    hdiutil convert "$image" -format ULFO -o "$DMG" >>"$LOGS/hdiutil.log" 2>&1 || die "conversion de l'image impossible"
    hdiutil verify "$DMG" >>"$LOGS/hdiutil.log" 2>&1 || die "image corrompue (hdiutil verify)"
    check_dmg_content

    step "Signature de l'image"
    # TN2206 : une image disque se signe avec l'identité Developer ID Application. Sans
    # identifiant explicite, codesign tire du nom de fichier un « Transcriber-1 » tronqué.
    codesign --force --sign "$IDENTITY" --timestamp --identifier "$BUNDLE_ID.dmg" "$DMG" \
        >>"$LOGS/codesign.log" 2>&1 || die "signature de l'image impossible"
    codesign --verify --strict --verbose=2 "$DMG" >>"$LOGS/codesign-verify.log" 2>&1 || die "signature de l'image invalide"
    audit_signature "$DMG" "$(rel_out "$DMG")" image
    info "signée : $(rel_out "$DMG")"
}

notarize_dmg() {
    step "Notarisation de l'image"
    if [ "$DRY_RUN" -eq 1 ]; then
        info "sautée (--dry-run)"
        return 0
    fi
    notarize "$DMG" dmg
    staple "$DMG"
}

# --- Sparkle -------------------------------------------------------------------------------

# Versions déjà publiées dans un flux (CFBundleVersion), une par ligne. Les anciens flux
# portaient sparkle:version en attribut de l'enclosure.
appcast_versions() {
    local feed="$1" count index value
    count="$(xmllint --xpath 'count(//*[local-name()="item"])' "$feed")"
    index=1
    while [ "$index" -le "$count" ]; do
        value="$(xmllint --xpath "string((//*[local-name()='item'])[$index]/*[local-name()='version'])" "$feed")"
        if [ -z "$value" ]; then
            value="$(xmllint --xpath "string((//*[local-name()='item'])[$index]/*[local-name()='enclosure']/@*[local-name()='version'])" "$feed")"
        fi
        if [ -n "$value" ]; then printf '%s\n' "$value"; fi
        index=$((index + 1))
    done
}

# generate_appcast complète le flux qu'il trouve dans son dossier : partir du flux publié garde
# l'historique des versions au lieu de le remplacer par la seule nouvelle entrée. Lu avant la
# compilation : un numéro de build déjà publié doit arrêter le script avant les notarisations,
# pas après.
previous_appcast() {
    local feed="$WORK/appcast-previous.xml" code published
    if [ -n "$PREV_APPCAST" ]; then
        cp "$PREV_APPCAST" "$feed"
        APPCAST_ORIGIN="complété depuis $PREV_APPCAST"
    else
        code="$(curl -sS -L --max-time 30 -o "$feed" -w '%{http_code}' "$FEED_URL" \
            2>"$LOGS/appcast-fetch.log" || true)"
        case "$code" in
            200) APPCAST_ORIGIN="complété depuis $FEED_URL" ;;
            404)
                rm -f "$feed"
                APPCAST_ORIGIN="nouveau (aucun flux en ligne)"
                ;;
            *)
                rm -f "$feed"
                fail_or_warn "flux en ligne illisible (HTTP ${code:-sans réponse}) : passez --appcast <fichier>"
                APPCAST_ORIGIN="nouveau (flux en ligne illisible)"
                ;;
        esac
    fi
    info "flux Sparkle : $APPCAST_ORIGIN"
    if [ ! -f "$feed" ]; then return 0; fi
    if ! xmllint --noout "$feed" 2>"$LOGS/appcast-lint.log"; then die "flux existant mal formé : $(cat "$LOGS/appcast-lint.log")"; fi
    # Un numéro de build qui ne dépasse pas les versions publiées ne serait jamais proposé.
    while IFS= read -r published; do
        if ! version_lt "$published" "$BUILD"; then
            die "le flux contient déjà la version $published, qui n'est pas inférieure à $BUILD : augmentez CURRENT_PROJECT_VERSION"
        fi
    done < <(appcast_versions "$feed")
    PREVIOUS_FEED="$feed"
}

# L'archive de mise à jour est le DMG lui-même, signé, notarisé et agrafé : la documentation de
# Sparkle permet de réutiliser l'archive du téléchargement, et c'est la seule forme qui laisse
# changer de clé EdDSA si SUVerifyUpdateBeforeExtraction est un jour activé.
sparkle_feed() {
    local input="$WORK/appcast" feed="$WORK/appcast/appcast.xml" archive args item url length signature short expected_url
    step "Flux Sparkle"
    if [ "$SPARKLE_OK" -eq 0 ]; then
        warn "flux Sparkle non produit (raisons signalées plus haut)"
        return 0
    fi
    mkdir -p "$input"
    archive="$input/$(basename "$DMG")"
    # Copie par clonage APFS quand c'est possible : l'image pèse des dizaines de mégaoctets.
    cp -c "$DMG" "$archive" 2>/dev/null || cp "$DMG" "$archive"
    if [ -n "$NOTES" ]; then cp "$NOTES" "$input/$APP_NAME-$VERSION.${NOTES##*.}"; fi
    if [ -n "$PREVIOUS_FEED" ]; then cp "$PREVIOUS_FEED" "$feed"; fi

    expected_url="$RELEASES_URL/releases/download/v$VERSION/$(basename "$DMG")"
    args=(--download-url-prefix "$RELEASES_URL/releases/download/v$VERSION/" --link "$RELEASES_URL/releases/latest")
    if [ -n "$SPARKLE_KEY_FILE" ]; then args+=(--ed-key-file "$SPARKLE_KEY_FILE"); else args+=(--account "$SPARKLE_ACCOUNT"); fi
    if [ -n "$NOTES" ]; then args+=(--embed-release-notes); fi
    if ! "$SPARKLE_BIN/generate_appcast" "${args[@]}" "$input" >"$LOGS/generate_appcast.log" 2>&1; then
        tail -n 20 "$LOGS/generate_appcast.log" >&2
        die "generate_appcast a échoué"
    fi
    if [ ! -f "$feed" ]; then die "generate_appcast n'a pas écrit appcast.xml (voir logs/generate_appcast.log)"; fi

    # Relecture de l'entrée produite, jusqu'à la vérification de sa signature par la clé
    # publique de l'application : c'est ce que fera Sparkle chez l'utilisateur.
    item="//*[local-name()='item'][*[local-name()='version']='$BUILD']"
    url="$(xmllint --xpath "string($item/*[local-name()='enclosure']/@url)" "$feed")"
    length="$(xmllint --xpath "string($item/*[local-name()='enclosure']/@length)" "$feed")"
    signature="$(xmllint --xpath "string($item/*[local-name()='enclosure']/@*[local-name()='edSignature'])" "$feed")"
    short="$(xmllint --xpath "string($item/*[local-name()='shortVersionString'])" "$feed")"
    if [ "$url" != "$expected_url" ]; then die "adresse de téléchargement inattendue dans le flux : « $url »"; fi
    if [ "$length" != "$(stat -f %z "$DMG")" ]; then die "taille annoncée dans le flux ($length) différente de l'image"; fi
    if [ "$short" != "$VERSION" ]; then die "le flux annonce la version « $short », pas $VERSION"; fi
    if [ -z "$signature" ]; then die "l'image n'est pas signée dans le flux (voir logs/generate_appcast.log)"; fi
    if ! ed25519 verify "$DMG" "$signature" "$APP_PUBLIC_KEY"; then
        die "la signature EdDSA du flux ne correspond pas à SUPublicEDKey : l'application refuserait la mise à jour"
    fi
    cp "$feed" "$APPCAST"
    info "flux : $(rel_out "$APPCAST"), entrée $VERSION ($BUILD) signée et vérifiée avec SUPublicEDKey"
}

# --- Fin -----------------------------------------------------------------------------------

symbols_archive() {
    local symbols="$OUT/$APP_NAME-$VERSION-dSYMs.zip"
    if [ -z "$SOURCE_APP" ] && [ -d "$ARCHIVE/dSYMs" ] && [ -n "$(ls -A "$ARCHIVE/dSYMs")" ]; then
        # Sans les symboles de cette compilation précise, un rapport de plantage reste illisible.
        ditto -c -k --keepParent "$ARCHIVE/dSYMs" "$symbols"
        info "symboles : $(rel_out "$symbols")"
    else
        warn "pas de symboles de débogage à conserver"
    fi
}

finish() {
    local files=() uploads=() file mode="publication" source_copy=""
    step "Empreintes et récapitulatif"
    if [ -n "$FFMPEG_SOURCE" ] && [ -f "$APP/$FFMPEG_DIR_REL/ffmpeg" ]; then
        source_copy="$OUT/$(basename "$FFMPEG_SOURCE")"
        cp "$FFMPEG_SOURCE" "$source_copy"
        # La signature publiée par ffmpeg.org voyage avec l'archive quand elle est à côté.
        if [ -f "$FFMPEG_SOURCE.asc" ]; then cp "$FFMPEG_SOURCE.asc" "$source_copy.asc"; fi
        # Le script de compilation et la ligne de configuration font partie des sources au sens
        # de la LGPL (« the scripts used to control compilation ») ; noms distincts, parce que
        # les fichiers d'une release GitHub partagent un seul dossier.
        if [ -f "$FFMPEG_BUILD_SCRIPT" ]; then cp "$FFMPEG_BUILD_SCRIPT" "$OUT/build_ffmpeg.sh"; fi
        if [ -f "$FFMPEG_README" ]; then cp "$FFMPEG_README" "$OUT/FFmpeg-README.md"; fi
    fi
    for file in "$DMG" "$APPCAST" "$OUT/$APP_NAME-$VERSION-dSYMs.zip" \
        ${source_copy:+"$source_copy" "$source_copy.asc" "$OUT/build_ffmpeg.sh" "$OUT/FFmpeg-README.md"}; do
        if [ -f "$file" ]; then files+=("$(rel_out "$file")"); fi
    done
    # Ce qui part sur la release GitHub : l'image et, au même endroit, les sources de FFmpeg.
    for file in "$DMG" ${source_copy:+"$source_copy" "$source_copy.asc" "$OUT/build_ffmpeg.sh" "$OUT/FFmpeg-README.md"}; do
        if [ -f "$file" ]; then uploads+=("$(rel_out "$file")"); fi
    done
    (cd "$OUT" && shasum -a 256 "${files[@]}") >"$OUT/SHA256SUMS"
    if [ "$DRY_RUN" -eq 1 ]; then mode="essai (--dry-run) : signé avec l'identité de développement, non notarisé, à ne pas publier"; fi

    {
        printf '%s %s (%s)\n' "$APP_NAME" "$VERSION" "$BUILD"
        printf 'Mode : %s\n' "$mode"
        printf 'Date : %s\n' "$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
        printf 'Commit : %s (dépôt modifié : %s)\n' "$COMMIT" "$DIRTY"
        printf 'Identité : %s\n' "$IDENTITY_NAME"
        printf 'Exigence désignée : %s\n' "$DESIGNATED"
        if [ "$HAS_SPARKLE" -eq 1 ]; then
            printf 'Sparkle : %s\n' "$(plist_value "$APP/Contents/Frameworks/Sparkle.framework/Resources/Info.plist" CFBundleShortVersionString)"
        fi
        for file in ${FFMPEG_VERSIONS[@]+"${FFMPEG_VERSIONS[@]}"}; do printf 'FFmpeg : %s\n' "$file"; done
        for file in ${NOTARY_IDS[@]+"${NOTARY_IDS[@]}"}; do printf 'Notarisation : %s\n' "$file"; done
        printf 'Flux Sparkle : %s\n' "$APPCAST_ORIGIN"
        printf '\nSHA-256 :\n'
        cat "$OUT/SHA256SUMS"
    } >"$OUT/release-info.txt"

    # Les produits intermédiaires (DerivedData, image en lecture-écriture) pèsent des centaines
    # de mégaoctets ; les journaux restent.
    rm -rf "$WORK"

    printf '\n'
    cat "$OUT/release-info.txt"
    if [ "${#WARNINGS[@]}" -gt 0 ]; then
        printf '\nAvertissements :\n'
        for file in "${WARNINGS[@]}"; do printf '  ! %s\n' "$file"; done
    fi
    printf '\n'
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '✓ Essai terminé dans %s. Rien de ceci ne doit être publié.\n' "${OUT#"$ROOT"/}"
    else
        printf '✓ Publication prête dans %s.\n' "${OUT#"$ROOT"/}"
        printf '  1. Release GitHub v%s : %s\n' "$VERSION" "${uploads[*]}"
        printf '  2. Ensuite seulement, GitHub Pages : %s.\n' "$(rel_out "$APPCAST")"
        printf '  Commandes exactes : RELEASING.md, « Publier une version ».\n'
    fi
}

main() {
    parse_args "$@"
    resolve_versions
    prepare_output
    printf '%s %s (%s)%s\n' "$APP_NAME" "$VERSION" "$BUILD" "$([ "$DRY_RUN" -eq 1 ] && echo ', essai')"
    printf 'Sortie : %s\n' "${OUT#"$ROOT"/}"
    preflight
    if [ -n "$SOURCE_APP" ]; then import_app; else build_archive; fi
    inspect_bundle
    sign_bundle
    verify_bundle
    smoke_test
    check_ffmpeg_sources
    notarize_app
    assess "$APP" app --type execute
    build_dmg
    notarize_dmg
    assess "$DMG" dmg --type open --context context:primary-signature
    sparkle_feed
    symbols_archive
    finish
}

main "$@"
