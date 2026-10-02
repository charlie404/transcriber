#!/bin/bash
#
# Compile ffmpeg et ffprobe pour les embarquer dans Transcriber.app (Contents/Resources/bin).
#
# Les binaires doivent rester redistribuables sous LGPL v2.1 ou ultérieure : ni --enable-gpl
# ni --enable-nonfree, aucune bibliothèque tierce, et une liaison statique qui ne laisse
# dépendre les exécutables que de /usr/lib (libSystem et la zlib du système). L'application
# appelle FFmpeg pour deux usages seulement : lire le son des conteneurs qu'AVFoundation refuse
# (FFmpegTool, MediaInspector, AudioNormalizer) et laisser yt-dlp extraire la piste audio d'un
# média en ligne (StreamImporter). Tout le reste est désactivé.
#
# Usage : Scripts/build_ffmpeg.sh
#
# Variables facultatives :
#   WORK_DIR      archive, sources et journaux    [build/ffmpeg, ignoré par git]
#   OUT_DIR       binaires produits               [Vendor/FFmpeg/bin]
#   JOBS          compilations en parallèle       [nombre de cœurs]
#   REQUIRE_GPG=1 échoue si la signature GPG ne peut pas être vérifiée

set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="${WORK_DIR:-$PROJECT_ROOT/build/ffmpeg}"
OUT_DIR="${OUT_DIR:-$PROJECT_ROOT/Vendor/FFmpeg/bin}"
# sysctl est dans /usr/sbin, que tous les chemins d'exécution ne contiennent pas.
JOBS="${JOBS:-$(/usr/sbin/sysctl -n hw.ncpu)}"
REQUIRE_GPG="${REQUIRE_GPG:-0}"

# Version épinglée : 9.0.2, publiée le 2026-09-18. C'est l'archive que propose
# https://ffmpeg.org/download.html, « latest stable FFmpeg release » de la branche la plus
# récente (9.0), et déjà sa deuxième version corrective. ffmpeg.org ne publie pas d'empreinte :
# celle-ci a été calculée sur l'archive après vérification de sa signature avec la clé de
# publication. Changer de version impose de refaire cette vérification, de remplacer
# l'empreinte et de revoir les listes de composants (configure refuse les noms disparus).
FFMPEG_VERSION="9.0.2"
FFMPEG_SHA256="8c3850283eb25fa026482078a04051e0be17347b09ef81a0849bec15a96e002e"
FFMPEG_ARCHIVE="ffmpeg-$FFMPEG_VERSION.tar.xz"
FFMPEG_URL="https://ffmpeg.org/releases/$FFMPEG_ARCHIVE"
# « FFmpeg release signing key <ffmpeg-devel@ffmpeg.org> », empreinte publiée dans la section
# « Release Verification » de https://ffmpeg.org/download.html. Les signatures post-quantiques
# (.pq.asc) publiées à côté demandent sq 1.4 ou ultérieur, GnuPG ne sait pas les lire.
FFMPEG_KEY_URL="https://ffmpeg.org/ffmpeg-devel.asc"
FFMPEG_KEY_FINGERPRINT="FCF986EA15E6E293A5644F10B4322F04D67658D8"

MACOS_MIN="14.0"

# --- Composants ------------------------------------------------------------------------------
#
# --disable-everything part de zéro, chaque composant est ensuite réactivé par son nom. Une
# liste explicite plutôt qu'un motif (pcm_* attraperait aussi les décodeurs AudioToolbox) :
# configure signale tout nom inconnu ou tout composant qu'il doit couper faute de dépendance,
# et ce script refuse alors de continuer.

# Démultiplexeurs : les conteneurs dont un utilisateur peut vouloir tirer le son.
DEMUXERS=(
    # Conteneurs vidéo : MKV, MKA, WebM ; MOV, MP4, M4A, 3GP ; AVI ; ASF, WMV, WMA ; FLV ;
    # Ogg et Opus ; MPEG-TS (TS, MTS, M2TS) ; MPEG-PS (MPG, VOB, MOD) ; MXF ; RealMedia ; DV.
    matroska mov avi asf flv ogg mpegts mpegps mxf rm dv
    # Fichiers audio courants, dont AC-3, DTS et TrueHD extraits d'un disque.
    wav w64 aiff caf au mp3 aac loas ac3 eac3 dts dtshd truehd mlp flac
    # Formats sans perte des collections musicales, et DSD.
    wv ape tta tak shorten mpc mpc8 dsf iff
    # Voix, téléphonie et dictaphones : AMR, ACT, DSS (Olympus), QCP, GSM, G.722, G.723.1,
    # G.729, iLBC, OMA (Sony), NIST SPHERE (corpus de parole).
    amr act dss qcp gsm g722 g723_1 g729 ilbc oma nistsphere
    # AC-3 ou DTS au format S/PDIF et Dolby E (SMPTE 337M) logés dans un WAV.
    spdif s337m
    # Vidéo brute MPEG-1/2, H.264, HEVC et MPEG-4 Part 2. Le démultiplexeur MPEG-PS fait
    # reconnaître le contenu de chaque flux vidéo par sondage, en essayant les démultiplexeurs
    # bruts compilés : sans ceux-là, la vidéo d'un VOB ou d'un MPG était prise pour du MP3, et
    # cette fausse piste audio, placée en tête, était celle que « -map 0:a:0 » décodait.
    mpegvideo h264 hevc m4v
)

# Décodeurs : tous les décodeurs audio natifs de FFmpeg 9.0.2, sauf les neuf que configure
# réserve aux compilations GPL (dépendance « lgpl_gpl ») : adpcm_circus, adpcm_ima_escape,
# adpcm_ima_hvqm2, adpcm_ima_hvqm4, adpcm_ima_magix, adpcm_ima_pda, adpcm_n64, adpcm_psxc et
# ahx. Aucun décodeur vidéo : l'application ne lit que le son, et yt-dlp recopie la vidéo sans
# la décoder.
DECODERS=(
    aac aac_fixed aac_latm ac3 ac3_fixed acelp_kelvin alac als amrnb amrwb apac ape aptx
    aptx_hd atrac1 atrac3 atrac3al atrac3p atrac3pal atrac9 binkaudio_dct binkaudio_rdft
    bmv_audio bonk comfortnoise cook dca dfpwm dolby_e dsd_lsbf dsd_lsbf_planar dsd_msbf
    dsd_msbf_planar dsicinaudio dss_sp dst dvaudio eac3 eightsvx_exp eightsvx_fib evrc
    fastaudio ffwavesynth flac ftr g723_1 g728 g729 gsm gsm_ms hca hcom iac ilbc imc
    interplay_acm mace3 mace6 metasound misc4 mlp mp1 mp1float mp2 mp2float mp3 mp3adu
    mp3adufloat mp3float mp3on4 mp3on4float mpc7 mpc8 msnsiren nellymoser on2avc opus osq
    paf_audio qcelp qdm2 qdmc qoa ra_144 ra_288 ralf rka s302m sbc shorten sipr siren smackaud
    speex tak truehd truespeech tta twinvq vmdaudio vorbis wavarc wavpack wmalossless wmapro
    wmav1 wmav2 wmavoice ws_snd1 xma1 xma2
    pcm_alaw pcm_bluray pcm_dvd pcm_f16le pcm_f24le pcm_f32be pcm_f32le pcm_f64be pcm_f64le
    pcm_lxf pcm_mulaw pcm_s16be pcm_s16be_planar pcm_s16le pcm_s16le_planar pcm_s24be
    pcm_s24daud pcm_s24le pcm_s24le_planar pcm_s32be pcm_s32le pcm_s32le_planar pcm_s64be
    pcm_s64le pcm_s8 pcm_s8_planar pcm_sga pcm_u16be pcm_u16le pcm_u24be pcm_u24le pcm_u32be
    pcm_u32le pcm_u8 pcm_vidc
    cbd2_dpcm derf_dpcm gremlin_dpcm interplay_dpcm roq_dpcm sdx2_dpcm sol_dpcm wady_dpcm
    xan_dpcm
    adpcm_4xm adpcm_adx adpcm_afc adpcm_agm adpcm_aica adpcm_argo adpcm_ct adpcm_dtk adpcm_ea
    adpcm_ea_maxis_xa adpcm_ea_r1 adpcm_ea_r2 adpcm_ea_r3 adpcm_ea_xas adpcm_g722 adpcm_g726
    adpcm_g726le adpcm_ima_acorn adpcm_ima_alp adpcm_ima_amv adpcm_ima_apc adpcm_ima_apm
    adpcm_ima_cunning adpcm_ima_dat4 adpcm_ima_dk3 adpcm_ima_dk4 adpcm_ima_ea_eacs
    adpcm_ima_ea_sead adpcm_ima_iss adpcm_ima_moflex adpcm_ima_mtf adpcm_ima_oki adpcm_ima_qt
    adpcm_ima_rad adpcm_ima_smjpeg adpcm_ima_ssi adpcm_ima_wav adpcm_ima_ws adpcm_ima_xbox
    adpcm_ms adpcm_mtaf adpcm_psx adpcm_sanyo adpcm_sbpro_2 adpcm_sbpro_3 adpcm_sbpro_4
    adpcm_swf adpcm_thp adpcm_thp_le adpcm_vima adpcm_xa adpcm_xmd adpcm_yamaha adpcm_zork
)

# Analyseurs : ils découpent un flux brut (ADTS, MPEG-TS, MPEG-PS…) et en lisent les paramètres
# sans décoder. Les analyseurs vidéo donnent les dimensions de l'image : sans elles, recopier
# une piste vidéo de MPEG-TS vers MP4 échoue (« dimensions not set »), ce que fait yt-dlp quand
# il répare un flux HLS (-map 0 -c copy -f mp4). mpeg4video est de plus exigé par m4v.
PARSERS=(
    aac aac_latm ac3 adx amr cook dca dolby_e dvaudio flac ftr g723_1 g729 gsm misc4 mlp
    mpegaudio opus sbc sipr tak vorbis xma
    h264 hevc mpegvideo mpeg4video vc1
)

# Encodeurs : pcm_s16le pour le WAV 16 kHz de l'application ; aac pour yt-dlp, qui réencode en
# AAC toute piste qui n'en est pas déjà (Opus, Vorbis, MP3…) avant de la ranger en M4A
# (« -acodec aac -q:a 2.05 » avec la qualité par défaut).
ENCODERS=(pcm_s16le aac)

# Multiplexeurs : wav pour l'application ; ipod (choisi d'après l'extension .m4a), mp4 et mov
# pour yt-dlp, qui écrit le M4A et répare un MP4 par « -f mp4 » ; matroska et webm pour ses
# réparations sans réencodage d'un téléchargement DASH en WebM, réécrit dans son conteneur.
MUXERS=(wav mov mp4 ipod matroska webm)

# Filtres : aresample convertit fréquence, format d'échantillon et nombre de voies (-ar, -ac) ;
# aformat impose à la sortie le format attendu par l'encodeur ; anull et atrim sont posés par
# ffmpeg sur toute piste audio filtrée. Les tampons d'entrée et de sortie (abuffer,
# abuffersink) sont toujours compilés.
FILTERS=(aresample aformat anull atrim)

# Filtres de flux : aac_adtstoasc range de l'AAC ADTS dans un MP4 (yt-dlp le demande, et le
# multiplexeur MOV l'insère de lui-même) ; setts, dont yt-dlp teste la présence dans
# « ffmpeg -bsfs » et qu'il emploie pour recaler des horodatages sans réencoder ;
# extract_extradata, qui tire d'un flux H.264 ou HEVC en MPEG-TS la configuration qu'un MP4
# doit porter. vp9_superframe et pgs_frame_merge arrivent d'office avec MOV et Matroska.
BSFS=(aac_adtstoasc setts extract_extradata)

# Protocoles : file pour les chemins (yt-dlp les préfixe de « file: »), pipe pour l'entrée et la
# sortie standard. Aucun protocole réseau : FFmpeg ne lit que des fichiers déjà sur le disque,
# c'est yt-dlp qui télécharge.
PROTOCOLS=(file pipe)

# --- Outils ----------------------------------------------------------------------------------

step() { echo "▸ $*"; }
fail() { echo "✗ $*" >&2; exit 1; }
join_by_comma() { local IFS=,; echo "$*"; }

# Les sorties de commandes sont d'abord capturées, puis filtrées : avec pipefail, un grep -q ou
# un awk qui s'arrête au premier résultat ferme le tube, le programme en amont reçoit SIGPIPE et
# la vérification échouerait, ou réussirait, pour une raison étrangère à ce qu'elle teste.

for tool in curl shasum tar xcrun lipo otool codesign strip; do
    command -v "$tool" >/dev/null || fail "outil introuvable : $tool"
done
xcrun --sdk macosx --show-sdk-path >/dev/null 2>&1 || fail "SDK macOS introuvable (Xcode ou Command Line Tools)"

# gpgv vient en général de Homebrew : il est cherché avant que le chemin d'exécution soit
# réduit aux outils du système pour la compilation.
GPGV="$(command -v gpgv || true)"
GPG="$(command -v gpg || true)"

mkdir -p "$WORK_DIR" "$OUT_DIR"
cd "$WORK_DIR"

# Le fichier n'apparaît sous son nom qu'une fois complet : un téléchargement interrompu ne doit
# pas être repris pour bon au lancement suivant.
download() {
    local url="$1" destination="$2"
    rm -f "$destination.part"
    if curl --fail --location --silent --show-error --proto '=https' --tlsv1.2 \
        --retry 3 --output "$destination.part" "$url"; then
        mv "$destination.part" "$destination"
    else
        rm -f "$destination.part"
        return 1
    fi
}

sha256_of() { shasum -a 256 "$1" | awk '{print $1}'; }

# --- Archive ---------------------------------------------------------------------------------

if [ -f "$FFMPEG_ARCHIVE" ] && [ "$(sha256_of "$FFMPEG_ARCHIVE")" != "$FFMPEG_SHA256" ]; then
    step "Archive en cache altérée, nouveau téléchargement"
    rm -f "$FFMPEG_ARCHIVE"
fi
if [ ! -f "$FFMPEG_ARCHIVE" ]; then
    step "Téléchargement de $FFMPEG_URL"
    download "$FFMPEG_URL" "$FFMPEG_ARCHIVE" || fail "téléchargement impossible : $FFMPEG_URL"
fi

step "Vérification de l'empreinte SHA-256"
ACTUAL_SHA256="$(sha256_of "$FFMPEG_ARCHIVE")"
if [ "$ACTUAL_SHA256" != "$FFMPEG_SHA256" ]; then
    rm -f "$FFMPEG_ARCHIVE"
    fail "empreinte inattendue : $ACTUAL_SHA256 (attendue : $FFMPEG_SHA256)"
fi

# La signature prouve que l'empreinte épinglée correspond bien à une publication de FFmpeg. Elle
# est vérifiée avec gpgv et un trousseau temporaire : le trousseau de l'utilisateur n'est ni lu
# ni modifié, et aucun agent GnuPG n'est lancé.
verify_signature() {
    [ -n "$GPGV" ] && [ -n "$GPG" ] || return 2
    [ -f "$FFMPEG_ARCHIVE.asc" ] || download "$FFMPEG_URL.asc" "$FFMPEG_ARCHIVE.asc" || return 2
    [ -f ffmpeg-devel.asc ] || download "$FFMPEG_KEY_URL" ffmpeg-devel.asc || return 2

    local gnupg_home
    gnupg_home="$(mktemp -d "${TMPDIR:-/tmp}/ffmpeg-gpg.XXXXXX")"
    chmod 700 "$gnupg_home"
    local key_listing key_fingerprint
    key_listing="$(GNUPGHOME="$gnupg_home" "$GPG" --batch --quiet --show-keys --with-colons \
        ffmpeg-devel.asc 2>/dev/null || true)"
    key_fingerprint="$(awk -F: '/^fpr:/ && !found {print $10; found=1}' <<<"$key_listing")"
    if [ "$key_fingerprint" != "$FFMPEG_KEY_FINGERPRINT" ]; then
        rm -rf "$gnupg_home"
        fail "la clé téléchargée n'est pas la clé de publication de FFmpeg ($key_fingerprint)"
    fi
    GNUPGHOME="$gnupg_home" "$GPG" --batch --quiet --yes --dearmor \
        --output "$gnupg_home/ffmpeg.gpg" ffmpeg-devel.asc
    local status
    status="$("$GPGV" --keyring "$gnupg_home/ffmpeg.gpg" --status-fd 1 \
        "$FFMPEG_ARCHIVE.asc" "$FFMPEG_ARCHIVE" 2>/dev/null || true)"
    rm -rf "$gnupg_home"
    # VALIDSIG se termine par l'empreinte de la clé principale qui a signé.
    grep -q "^\[GNUPG:\] VALIDSIG .* $FFMPEG_KEY_FINGERPRINT\$" <<<"$status" \
        || fail "signature GPG invalide pour $FFMPEG_ARCHIVE"
}

step "Vérification de la signature GPG"
signature_status=0
verify_signature || signature_status=$?
if [ "$signature_status" -eq 0 ]; then
    echo "  signature valide, clé $FFMPEG_KEY_FINGERPRINT"
elif [ "$REQUIRE_GPG" = "1" ]; then
    fail "signature non vérifiable (gpg absent ou téléchargement impossible) et REQUIRE_GPG=1"
else
    echo "  ! signature non vérifiée (gpg absent ou téléchargement impossible) ;"
    echo "    l'empreinte SHA-256 épinglée a été contrôlée"
fi

# --- Configuration ---------------------------------------------------------------------------

# Sources toujours réextraites : un arbre déjà compilé garderait des objets d'une configuration
# précédente. La compilation se fait dans l'arbre des sources, ce qui laisse des chemins
# relatifs dans les messages d'assertion (__FILE__) : le binaire ne dépend pas du dossier de
# travail.
SOURCE_DIR="$WORK_DIR/ffmpeg-$FFMPEG_VERSION"
step "Extraction des sources"
rm -rf "$SOURCE_DIR"
tar -xJf "$FFMPEG_ARCHIVE"
cd "$SOURCE_DIR"

# Environnement réduit : seuls les outils de Xcode et du système servent, pour que Homebrew ou
# MacPorts n'influent ni sur la détection ni sur le résultat. ZERO_AR_DATE retire les dates des
# archives statiques intermédiaires.
export PATH="/usr/bin:/bin:/usr/sbin:/sbin"
export LC_ALL=C
export MACOSX_DEPLOYMENT_TARGET="$MACOS_MIN"
export ZERO_AR_DATE=1
unset CFLAGS CPPFLAGS LDFLAGS CC CXX PKG_CONFIG_PATH

CONFIGURE_FLAGS=(
    # Licence : ni --enable-gpl, ni --enable-version3, ni --enable-nonfree. La LGPL v2.1 ou
    # ultérieure s'applique.
    --disable-autodetect        # rien n'est lié parce qu'il se trouve installé sur la machine
    --disable-everything        # puis chaque composant est réactivé par son nom
    --disable-network           # FFmpeg ne lit que des fichiers locaux
    --disable-doc
    --disable-ffplay
    --disable-avdevice          # ni capture ni restitution sur un périphérique
    --disable-swscale           # aucune image n'est convertie
    --disable-checkasm          # banc d'essai de l'assembleur, sous GPL, inutile ici
    --disable-faan              # transformées DCT flottantes de la vidéo, inutiles ici
    # Sans informations de débogage : strip les retirerait de toute façon, mais l'éditeur de
    # liens inscrit les chemins absolus des objets dans sa table de débogage et en tient compte
    # pour calculer l'UUID du binaire. Avec -g, deux compilations dans deux dossiers différents
    # donnaient des exécutables différant par leur seul UUID.
    --disable-debug
    --enable-static
    --disable-shared
    --enable-pthreads           # exigé par ffmpeg, et coupé par --disable-autodetect
    --enable-zlib               # pistes Matroska compressées, en-têtes MOV « cmov »
    --arch=aarch64
    --target-os=darwin
    --cc=clang
    "--extra-cflags=-arch arm64 -mmacosx-version-min=$MACOS_MIN"
    # configure ajoute toujours CoreFoundation, CoreMedia et CoreVideo à libavutil, mais sans
    # VideoToolbox aucun de leurs symboles n'est appelé : -dead_strip_dylibs retire ces
    # chargements inutiles, et les binaires ne dépendent plus que de libSystem et de la zlib.
    "--extra-ldflags=-arch arm64 -mmacosx-version-min=$MACOS_MIN -Wl,-dead_strip -Wl,-dead_strip_dylibs"
    "--enable-demuxer=$(join_by_comma "${DEMUXERS[@]}")"
    "--enable-decoder=$(join_by_comma "${DECODERS[@]}")"
    "--enable-parser=$(join_by_comma "${PARSERS[@]}")"
    "--enable-encoder=$(join_by_comma "${ENCODERS[@]}")"
    "--enable-muxer=$(join_by_comma "${MUXERS[@]}")"
    "--enable-filter=$(join_by_comma "${FILTERS[@]}")"
    "--enable-bsf=$(join_by_comma "${BSFS[@]}")"
    "--enable-protocol=$(join_by_comma "${PROTOCOLS[@]}")"
)
# Depuis un Mac Intel, la compilation vise arm64 sans pouvoir exécuter ce qu'elle produit.
HOST_ARCH="$(uname -m)"
if [ "$HOST_ARCH" != "arm64" ]; then
    CONFIGURE_FLAGS+=(--enable-cross-compile)
fi

step "Configuration (journal : $WORK_DIR/configure.log)"
./configure "${CONFIGURE_FLAGS[@]}" >"$WORK_DIR/configure.log" 2>&1 || {
    tail -30 "$WORK_DIR/configure.log"
    fail "échec de configure"
}

# configure avertit quand un nom ne correspond à rien ou qu'un composant demandé est coupé faute
# de dépendance : dans les deux cas le binaire ne ferait pas ce que les listes promettent. Seul
# l'avertissement sur pkg-config est attendu, l'environnement réduit ne le contenant pas.
UNEXPECTED_WARNINGS="$(grep '^WARNING' "$WORK_DIR/configure.log" | grep -v 'pkg-config not found' || true)"
[ -z "$UNEXPECTED_WARNINGS" ] || { echo "$UNEXPECTED_WARNINGS"; fail "avertissements de configure"; }
grep -q '^License: LGPL version 2.1 or later$' "$WORK_DIR/configure.log" \
    || fail "la licence annoncée par configure n'est pas la LGPL v2.1 ou ultérieure"
for flag in CONFIG_GPL CONFIG_NONFREE CONFIG_VERSION3; do
    grep -q "^#define $flag 0\$" config.h || fail "$flag n'est pas nul dans config.h"
done

# --- Compilation -----------------------------------------------------------------------------

step "Compilation sur $JOBS cœurs (journal : $WORK_DIR/make.log)"
make -j"$JOBS" ffmpeg_g ffprobe_g >"$WORK_DIR/make.log" 2>&1 || {
    grep -E 'error|Error' "$WORK_DIR/make.log" | head -20 || true
    fail "échec de la compilation"
}

# LICENSE.md impose de créditer l'IJG dans la documentation d'un exécutable qui contient le code
# repris de libjpeg (jfdctfst.c, jfdctint_template.c, jrevdct.c). L'analyseur mpeg4video fait
# compiler jrevdct.c dans libavcodec.a sans que rien ne l'appelle : l'éditeur de liens l'écarte.
# La vérification porte sur les symboles des exécutables avant réduction, donc sur ce qui sera
# livré, et échoue si un changement de composants venait à les y faire entrer.
for program in ffmpeg_g ffprobe_g; do
    linked_symbols="$(nm "$program")"
    ijg_symbols="$(grep -E '_ff_(j_rev_dct|jref_idct|fdct_ifast|jpeg_fdct_islow|fdct248_islow)' \
        <<<"$linked_symbols" || true)"
    [ -z "$ijg_symbols" ] || fail "$program contient du code libjpeg, l'IJG devrait être crédité : $ijg_symbols"
done

# strip complet plutôt que le « strip -x » du Makefile pour Darwin : les symboles globaux des
# bibliothèques liées statiquement ne servent à rien dans un exécutable livré.
step "Copie et réduction des binaires dans $OUT_DIR"
for program in ffmpeg ffprobe; do
    rm -f "$OUT_DIR/$program"
    cp "${program}_g" "$OUT_DIR/$program"
    strip "$OUT_DIR/$program"
    # Sur arm64, un exécutable sans signature valide est tué dès son lancement. strip refait
    # d'ordinaire la signature ad hoc de l'éditeur de liens ; à défaut, elle est reposée ici.
    # La signature Developer ID est apposée plus tard, avec celle de l'application.
    codesign --verify "$OUT_DIR/$program" 2>/dev/null \
        || codesign --force --sign - "$OUT_DIR/$program"
done

# --- Vérifications ---------------------------------------------------------------------------

step "Vérifications"
for program in ffmpeg ffprobe; do
    binary="$OUT_DIR/$program"
    [ "$(lipo -archs "$binary")" = "arm64" ] || fail "$program : architecture $(lipo -archs "$binary")"
    # Seules les bibliothèques du système sont admises, rien de Homebrew ni de /usr/local.
    libraries="$(otool -L "$binary")"
    foreign="$(tail -n +2 <<<"$libraries" | awk '{print $1}' \
        | grep -v -E '^/usr/lib/|^/System/Library/' || true)"
    [ -z "$foreign" ] || fail "$program dépend de bibliothèques hors système : $foreign"
    load_commands="$(otool -l "$binary")"
    minos="$(awk '/LC_BUILD_VERSION/ {f=1} f && $1 == "minos" && !done {print $2; done=1}' \
        <<<"$load_commands")"
    [ "$minos" = "$MACOS_MIN" ] || fail "$program : macOS minimum $minos au lieu de $MACOS_MIN"
done

if [ "$HOST_ARCH" = "arm64" ]; then
    license_text="$("$OUT_DIR/ffmpeg" -hide_banner -L)"
    grep -q 'GNU Lesser General Public' <<<"$license_text" || fail "ffmpeg -L n'annonce pas la LGPL"
    grep -q 'version 2.1 of the License' <<<"$license_text" \
        || fail "ffmpeg -L n'annonce pas la version 2.1"
    build_configuration="$("$OUT_DIR/ffmpeg" -hide_banner -buildconf)"
    if grep -q -E 'enable-(gpl|nonfree|version3)' <<<"$build_configuration"; then
        fail "la configuration embarquée contient une option de licence interdite"
    fi
    "$OUT_DIR/ffprobe" -hide_banner -version >/dev/null || fail "ffprobe ne démarre pas"
else
    echo "  ! hôte $HOST_ARCH : les binaires arm64 ne sont pas exécutés ici"
fi

echo
echo "✓ FFmpeg $FFMPEG_VERSION, LGPL v2.1 ou ultérieure, arm64, macOS $MACOS_MIN minimum"
for program in ffmpeg ffprobe; do
    printf '  %-8s %8s octets  sha256 %s\n' "$program" \
        "$(stat -f %z "$OUT_DIR/$program")" "$(sha256_of "$OUT_DIR/$program")"
done
# La LGPL impose de proposer ces sources depuis l'endroit où l'on distribue les binaires.
echo "  Sources correspondantes à publier avec chaque version de l'application :"
echo "    $WORK_DIR/$FFMPEG_ARCHIVE"
[ ! -f "$WORK_DIR/$FFMPEG_ARCHIVE.asc" ] || echo "    $WORK_DIR/$FFMPEG_ARCHIVE.asc"
echo "    $PROJECT_ROOT/Scripts/build_ffmpeg.sh"
