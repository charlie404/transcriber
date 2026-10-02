#!/bin/bash
#
# Fabrique la bibliothèque de démonstration des captures d'écran, sans aucune donnée de
# l'auteur : scénarios fictifs de Design/Demo, voix de synthèse de macOS, transcription par
# la commande transcriber dans un espace de travail jetable.
#
# MISE EN GARDE SUR LES VOIX
# Les voix de synthèse de macOS (commande say) servent ici aux captures d'écran et aux essais
# internes, à rien d'autre. La licence de macOS (article 2.F « Voix ; Sous-titres en direct »,
# /Library/Documentation/License.lpdf) les réserve à un usage personnel et non commercial, et
# interdit de les enregistrer, de les publier ou de les redistribuer dans un but commercial ou
# de partage public. Ne jamais diffuser les fichiers audio produits, ni une vidéo qui en porte
# le son. Pour une vidéo de lancement, faire lire les mêmes scénarios par des personnes qui
# signent une autorisation d'usage, ou employer une synthèse dont la licence couvre l'usage
# commercial. Une capture publiée ne montre que le texte, mais elle ne relève pas clairement de
# l'usage personnel et non commercial que la licence permet : voir Design/Demo/README.md.
#
# Usage : Scripts/demo_library.sh <espace de travail>
#
#   Le dossier doit être neuf ou vide. Le script refuse l'espace de travail réel, celui par
#   défaut (~/Library/Application Support/com.boldhouse.transcriber) comme celui que
#   désignent les préférences de l'application. Pour des captures publiques, choisir un chemin
#   sans le nom du compte, par exemple « /Users/Shared/Transcriber Demo » : les Réglages
#   affichent le chemin de l'espace de travail en entier.
#
#   Ensuite : Scripts/demo_launch.sh <espace de travail>
#
# Variables facultatives :
#   TRANSCRIBER_BIN   commande transcriber à employer
#   TRANSCRIBER_APP   application dont prendre la commande embarquée
#                     (par défaut /Applications/Transcriber.app)
#   Sans l'une ni l'autre, le script prend la compilation la plus récente de Xcode
#   (DerivedData) ou de SwiftPM (TranscriberCore/.build). Il ne compile rien.
#
# Ce que la ligne de commande ne sait pas faire. Elle transcrit et écrit les notes ; son
# serveur MCP nomme et fusionne les locuteurs. Aucune des deux ne crée de dossier, ne pose
# d'étiquette ni ne rattache un locuteur à une fiche de la bibliothèque de voix. Ces trois
# opérations sont donc écrites directement dans la base, en reproduisant ce que fait le cœur
# (LibraryStore.createFolder, LibraryOrganisation.createTag et addTag,
# VoiceLibrary.linkToPerson). Elles évitent les colonnes indexées en plein texte : leurs
# déclencheurs appellent un tokeniseur que seule l'application enregistre.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEMO_DIR="$ROOT/Design/Demo"
REAL_WORKSPACE="$HOME/Library/Application Support/com.boldhouse.transcriber"

die() { echo "✗ $*" >&2; exit 1; }

if [ $# -ne 1 ] || [ -z "$1" ]; then
    echo "Usage : Scripts/demo_library.sh <espace de travail>" >&2
    exit 2
fi

for tool in say afconvert python3; do
    command -v "$tool" >/dev/null || die "outil introuvable : $tool"
done

# Chemin absolu, liens résolus : /tmp et /private/tmp, ou un lien symbolique vers l'espace
# réel, doivent être reconnus comme le même dossier.
absolute() { python3 -c 'import os, sys; print(os.path.realpath(os.path.expanduser(sys.argv[1])))' "$1"; }

WORKSPACE="$(absolute "$1")"

# L'espace réel est refusé, qu'on le désigne lui-même, un dossier qu'il contient ou un dossier
# qui le contient. Celui des préférences compte aussi : l'auteur a pu déplacer le sien.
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
        # Un dossier qui n'existe pas encore n'a pas d'identité : on compare alors le texte,
        # sans tenir compte de la casse, ce qui refuse plutôt trop que pas assez.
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

CONFIGURED="$(defaults read com.boldhouse.transcriber workspacePath 2>/dev/null || true)"
if ! REFUSAL="$(refuse_real_workspace "$WORKSPACE" "$REAL_WORKSPACE" "$CONFIGURED")"; then
    die "$REFUSAL Choisissez un dossier jetable."
fi

if [ -e "$WORKSPACE" ]; then
    [ -d "$WORKSPACE" ] || die "$WORKSPACE existe et n'est pas un dossier."
    # Un dossier déjà rempli serait une bibliothèque à moitié refaite : les fichiers déjà
    # importés seraient pris pour des doublons et gardés tels quels.
    [ -z "$(ls -A "$WORKSPACE")" ] || die "$WORKSPACE n'est pas vide. Supprimez-le ou choisissez un autre dossier."
fi

find_cli() {
    if [ -n "${TRANSCRIBER_BIN:-}" ]; then
        [ -x "$TRANSCRIBER_BIN" ] || die "TRANSCRIBER_BIN n'est pas exécutable : $TRANSCRIBER_BIN"
        echo "$TRANSCRIBER_BIN"
        return
    fi
    # La commande embarquée est compilée avec l'application : la base qu'elle écrit a le schéma
    # exact que l'application lira ensuite.
    local app="${TRANSCRIBER_APP:-/Applications/Transcriber.app}"
    if [ -x "$app/Contents/MacOS/transcriber-cli" ]; then
        echo "$app/Contents/MacOS/transcriber-cli"
        return
    fi
    # À défaut, la compilation la plus récente, de Xcode (DerivedData) ou de SwiftPM : chercher
    # dans .build seul retenait une compilation vieille de trois semaines alors que Xcode venait
    # d'en produire une.
    local best="" best_time=0 candidate stamp
    for candidate in "$HOME"/Library/Developer/Xcode/DerivedData/Transcriber-*/Build/Products/*/transcriber-cli \
        "$ROOT"/TranscriberCore/.build/*/release/transcriber \
        "$ROOT"/TranscriberCore/.build/*/debug/transcriber; do
        [ -x "$candidate" ] || continue
        stamp=$(stat -f %m "$candidate")
        if [ "$stamp" -gt "$best_time" ]; then
            best="$candidate"
            best_time=$stamp
        fi
    done
    [ -n "$best" ] || die "commande transcriber introuvable. Compilez-la (cd TranscriberCore && swift build --disable-keychain --disable-netrc) ou indiquez-la par TRANSCRIBER_BIN."
    echo "$best"
}

CLI="$(find_cli)"
echo "▸ Commande : $CLI (compilée le $(stat -f '%Sm' -t '%d/%m/%Y %H:%M' "$CLI"))"
# Une commande plus ancienne que le cœur écrit une base que l'application migrera, et ses
# corrections récentes manquent : à savoir avant de juger une capture.
CORE_CHANGE=$(git -C "$ROOT" log -1 --format=%ct -- TranscriberCore 2>/dev/null || true)
CORE_CHANGE=${CORE_CHANGE:-0}
if [ "$CORE_CHANGE" -gt "$(stat -f %m "$CLI")" ]; then
    echo "  Attention : elle est plus ancienne que le dernier changement de TranscriberCore."
fi

exec python3 - "$WORKSPACE" "$CLI" "$DEMO_DIR" <<'PY'
import concurrent.futures
import datetime
import json
import os
import random
import re
import shutil
import sqlite3
import struct
import subprocess
import sys
import tempfile
import time
import unicodedata
import wave

WORKSPACE, CLI, DEMO_DIR = sys.argv[1:4]
MEDIA_DIR = os.path.join(WORKSPACE, "Demo")
DATABASE = os.path.join(WORKSPACE, "library.sqlite")
SAMPLE_RATE = 22050
STARTED = time.monotonic()
# Modèles dont la transcription a besoin. Le script ne télécharge rien : il s'arrête et dit
# quelle commande lancer.
REQUIRED_MODELS = ["parakeet-tdt-0.6b-v3", "pyannote-community-1"]
# Nombre de couleurs de SpeakerPalette (Transcriber/Views/SpeakerPalette.swift).
TAG_PALETTE_SIZE = 10


class Failure(Exception):
    pass


def step(message):
    print(f"▸ [{time.monotonic() - STARTED:6.1f} s] {message}", flush=True)


def note(message):
    print(f"  {message}", flush=True)


# Fichiers intermédiaires dans l'espace de travail lui-même : le script n'écrit rien ailleurs,
# et ce qu'un arrêt brutal y laisserait part avec la bibliothèque jetable.
os.makedirs(WORKSPACE, exist_ok=True)
WORK = tempfile.mkdtemp(prefix=".fabrication-", dir=WORKSPACE)
# Configuration vide : sans elle, la commande lirait ~/.config/transcriber/config.json et les
# variables TRANSCRIBER_* du poste (modèle, seuils, retrait des hésitations), et la
# démonstration changerait d'une machine à l'autre.
CONFIG = os.path.join(WORK, "config.json")
with open(CONFIG, "w") as handle:
    handle.write("{}")
ENV = {key: value for key, value in os.environ.items() if not key.startswith("TRANSCRIBER_")}
ENV["TRANSCRIBER_CONFIG"] = CONFIG


def run_cli(*arguments):
    result = subprocess.run(
        [CLI, *arguments, "--workspace", WORKSPACE], env=ENV, capture_output=True, text=True)
    if result.returncode != 0:
        detail = "\n".join(result.stderr.strip().splitlines()[-5:])
        raise Failure(f"transcriber {' '.join(arguments[:2])} a échoué :\n{detail}")
    return result.stdout


# MARK: Lecture des scénarios

def parse_cast(path):
    cast = {}
    with open(path, encoding="utf-8") as handle:
        for raw in handle:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            fields = [field.strip() for field in line.split("|")]
            if len(fields) != 5:
                raise Failure(f"{path} : ligne mal formée : {line}")
            ident, name, locale, voices, role = fields
            candidates = []
            for voice in (voice.strip() for voice in voices.split(",")):
                # « Jacques@150 » : la voix Jacques, lue à 150 mots par minute.
                match = re.fullmatch(r"(.+?)(?:@(\d+))?", voice)
                if voice and match:
                    candidates.append((match.group(1).strip(), match.group(2) and int(match.group(2))))
            cast[ident] = {"id": ident, "name": name, "locale": locale, "role": role,
                           "candidates": candidates}
    return cast


def parse_scenario(path, cast):
    name = os.path.basename(path)
    header, notes, lines = {}, [], []
    in_notes = in_dialogue = False
    with open(path, encoding="utf-8") as handle:
        for raw in handle:
            line = raw.rstrip("\n")
            if in_dialogue:
                if not line.strip() or line.startswith("#"):
                    continue
                # Une ligne en retrait prolonge la réplique précédente.
                if line[0] in " \t" and lines:
                    lines[-1]["text"] += " " + line.strip()
                    continue
                who, separator, text = line.partition(":")
                if not separator or not text.strip():
                    raise Failure(f"{name} : réplique sans « personne: texte » : {line}")
                lines.append({"person": who.strip(), "text": text.strip()})
                continue
            if line.strip() == "---":
                in_dialogue = True
                continue
            if in_notes and (line.startswith("  ") or not line.strip()):
                notes.append(line[2:])
                continue
            in_notes = False
            if not line.strip() or line.startswith("#"):
                continue
            key, separator, value = line.partition(":")
            if not separator:
                raise Failure(f"{name} : ligne d'en-tête sans « clé: valeur » : {line}")
            key, value = key.strip(), value.strip()
            if key == "notes":
                in_notes = True
                if value:
                    notes.append(value)
            else:
                header[key] = value

    for key in ("titre", "langue", "personnes", "dossier", "étiquettes", "date"):
        if not header.get(key):
            raise Failure(f"{name} : clé « {key} » manquante")
    # La bibliothèque prend le nom du fichier pour titre : il doit pouvoir en être un.
    title = header["titre"]
    if any(character in title for character in "/:"):
        raise Failure(f"{name} : le titre ne peut contenir ni « / » ni « : » : {title}")
    date = re.fullmatch(r"J-(\d+)\s+(\d{1,2}):(\d{2})", header["date"])
    if not date:
        raise Failure(f"{name} : date attendue sous la forme « J-16 10:30 » : {header['date']}")
    people = [ident.strip() for ident in header["personnes"].split(",") if ident.strip()]
    for ident in people:
        if ident not in cast:
            raise Failure(f"{name} : personne absente de distribution.txt : {ident}")
    for line in lines:
        if line["person"] not in people:
            raise Failure(f"{name} : « {line['person']} » parle sans figurer dans « personnes »")
    silent = [ident for ident in people if not any(line["person"] == ident for line in lines)]
    if silent or not lines:
        raise Failure(f"{name} : personne sans réplique : {', '.join(silent) or 'aucune réplique'}")
    while notes and not notes[-1].strip():
        notes.pop()
    return {
        "source": name, "title": title, "language": header["langue"], "people": people,
        "folder": header["dossier"],
        "tags": [tag.strip() for tag in header["étiquettes"].split(",") if tag.strip()],
        "days": int(date.group(1)), "hour": int(date.group(2)), "minute": int(date.group(3)),
        "notes": "\n".join(notes).strip(), "lines": lines,
    }


# MARK: Voix

def installed_voices():
    listing = subprocess.run(["say", "-v", "?"], capture_output=True, text=True, check=True).stdout
    voices = []
    for line in listing.splitlines():
        match = re.match(r"^(.+?)\s+([a-z]{2,3}_[A-Za-z0-9]{2,4})\s+#", line)
        if match:
            full = match.group(1).strip()
            voices.append({"name": full, "locale": match.group(2), "base": full.split(" (")[0]})
    return voices


def quality(voice):
    if "(Premium)" in voice["name"]:
        return 0
    if "(Enhanced)" in voice["name"]:
        return 1
    return 2


def assign_voices(cast, used, voices):
    chosen, taken = {}, set()
    for ident, person in cast.items():
        if ident not in used:
            continue
        language = person["locale"].split("_")[0]
        for base, rate in person["candidates"]:
            if base in taken:
                continue
            matches = [voice for voice in voices
                       if voice["base"] == base and voice["locale"].split("_")[0] == language]
            if matches:
                matches.sort(key=lambda voice: (voice["locale"] != person["locale"], quality(voice)))
                chosen[ident] = dict(matches[0], rate=rate)
                taken.add(base)
                break
        else:
            names = ", ".join(base for base, _ in person["candidates"])
            raise Failure(
                f"aucune voix libre pour {person['name']} parmi {names}. "
                "Installez-en une (Réglages Système > Accessibilité > Contenu énoncé) ou "
                "complétez la liste dans distribution.txt.")
    return chosen


def synthesize(job):
    voice, text, output = job
    text_file = output + ".txt"
    with open(text_file, "w", encoding="utf-8") as handle:
        handle.write(text)
    rate = ["-r", str(voice["rate"])] if voice["rate"] else []
    subprocess.run(
        ["say", "-v", voice["name"], *rate, "--file-format=WAVE",
         f"--data-format=LEI16@{SAMPLE_RATE}", "-o", output, "-f", text_file],
        check=True, capture_output=True)
    return output


def assemble(index, scenario, line_files):
    """Met les répliques bout à bout et note où commence et finit chacune."""
    # Des silences tirés d'un générateur fixe : deux exécutions produisent le même fichier, à
    # l'échantillon près, donc les mêmes transcriptions.
    rng = random.Random(scenario["source"])
    frames = bytearray()
    timeline = []

    def silence(seconds):
        frames.extend(b"\x00\x00" * int(seconds * SAMPLE_RATE))

    def now():
        return len(frames) / 2 / SAMPLE_RATE

    silence(0.8)
    for line, path in zip(scenario["lines"], line_files):
        with wave.open(path, "rb") as clip:
            if (clip.getframerate(), clip.getnchannels(), clip.getsampwidth()) != (SAMPLE_RATE, 1, 2):
                raise Failure(f"format inattendu pour {path}")
            data = clip.readframes(clip.getnframes())
        start = now()
        frames.extend(data)
        timeline.append({"person": line["person"], "start": start, "end": now()})
        silence(rng.uniform(0.4, 0.9))
    silence(0.6)

    combined = os.path.join(WORK, f"{index:02d}.wav")
    with wave.open(combined, "wb") as output:
        output.setnchannels(1)
        output.setsampwidth(2)
        output.setframerate(SAMPLE_RATE)
        output.writeframes(bytes(frames))
    # AAC dans un .m4a, comme une application de dictaphone : la liste affiche le format.
    target = os.path.join(MEDIA_DIR, scenario["title"] + ".m4a")
    subprocess.run(
        ["afconvert", "-f", "m4af", "-d", "aac", "-b", "64000", combined, target],
        check=True, capture_output=True)
    # Date de prise de son reculée pour étaler la bibliothèque sur quelques semaines, à
    # partir du jour où le script tourne.
    day = datetime.date.today() - datetime.timedelta(days=scenario["days"])
    recorded = datetime.datetime(
        day.year, day.month, day.day, scenario["hour"], scenario["minute"]).astimezone()
    set_container_date(target, recorded)
    os.utime(target, (recorded.timestamp(), recorded.timestamp()))
    return target, timeline, now()


def set_container_date(path, when):
    """Réécrit la date de création des atomes mvhd, tkhd et mdhd d'un fichier MPEG-4.

    L'import lit d'abord la date écrite dans le conteneur, celle qu'un dictaphone y pose, et
    ne prend la date du fichier qu'à défaut. afconvert y inscrit l'heure de l'encodage : sans
    cette réécriture, les cinq enregistrements dateraient tous de la minute du script.
    """
    epoch = datetime.datetime(1904, 1, 1, tzinfo=datetime.timezone.utc)
    seconds = int((when - epoch).total_seconds())
    with open(path, "rb") as handle:
        data = bytearray(handle.read())
    found = []

    def walk(start, end):
        offset = start
        while offset + 8 <= end:
            size, kind = struct.unpack(">I4s", data[offset:offset + 8])
            header = 8
            if size == 1:
                size = struct.unpack(">Q", data[offset + 8:offset + 16])[0]
                header = 16
            elif size == 0:
                size = end - offset
            if size < header:
                raise Failure(f"conteneur illisible : {path}")
            if kind in (b"moov", b"trak", b"mdia"):
                walk(offset + header, offset + size)
            elif kind in (b"mvhd", b"tkhd", b"mdhd"):
                body = offset + header
                # Après la version et les drapeaux : création puis modification, sur 64 bits
                # en version 1, sur 32 bits en version 0.
                layout = ">QQ" if data[body] == 1 else ">II"
                struct.pack_into(layout, data, body + 4, seconds, seconds)
                found.append(kind)
            offset += size

    walk(0, len(data))
    if b"mvhd" not in found:
        raise Failure(f"atome mvhd introuvable dans {path}")
    with open(path, "wb") as handle:
        handle.write(data)


# MARK: Base de données

def utc_now():
    # Format des dates écrites par GRDB : UTC, à la milliseconde.
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d %H:%M:%S.%f")[:-3]


def read_database():
    return sqlite3.connect(f"file:{DATABASE}?mode=ro", uri=True, timeout=10)


def write_database():
    connection = sqlite3.connect(DATABASE, timeout=10)
    connection.execute("PRAGMA foreign_keys = ON")
    return connection


def has_table(connection, name):
    return connection.execute(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", (name,)).fetchone() is not None


def speakers_of(recording_id):
    with read_database() as connection:
        rows = connection.execute(
            "SELECT s.id, s.displayName, p.name FROM speaker s "
            "LEFT JOIN person p ON p.id = s.personId WHERE s.recordingId = ?",
            (recording_id,)).fetchall()
    return {row[0]: {"display": row[1], "person": row[2]} for row in rows}


def link_to_people(recording_id, links, cast):
    """Rattache des locuteurs à des fiches et y dépose leur voix (VoiceLibrary.linkToPerson)."""
    connection = write_database()
    with connection:
        edits = has_table(connection, "manualEdit")
        for speaker_id, ident in links:
            person = cast[ident]
            row = connection.execute("SELECT id FROM person WHERE name = ?", (person["name"],)).fetchone()
            if row:
                person_id = row[0]
            else:
                person_id = connection.execute(
                    "INSERT INTO person (name, notes, createdAt) VALUES (?, ?, ?)",
                    (person["name"], person["role"], utc_now())).lastrowid
            connection.execute(
                "UPDATE speaker SET personId = ?, displayName = ?, isNamed = 1 WHERE id = ?",
                (person_id, person["name"], speaker_id))
            # C'est cette empreinte qui fera reconnaître la personne dans les fichiers suivants.
            connection.execute(
                "INSERT INTO voiceEmbedding (personId, vector, sourceRecordingId, duration, createdAt) "
                "SELECT ?, embedding, recordingId, speakingTime, ? FROM speaker "
                "WHERE id = ? AND length(embedding) > 0",
                (person_id, utc_now(), speaker_id))
            if edits:
                connection.execute(
                    "INSERT INTO manualEdit (recordingId, kind, createdAt) VALUES (?, 'personLink', ?)",
                    (recording_id, utc_now()))
    connection.close()


def organise(recording_id, folder, tags):
    connection = write_database()
    with connection:
        row = connection.execute(
            "SELECT id FROM folder WHERE name = ? AND parentId IS NULL", (folder,)).fetchone()
        folder_id = row[0] if row else connection.execute(
            "INSERT INTO folder (name, parentId, createdAt) VALUES (?, NULL, ?)",
            (folder, utc_now())).lastrowid
        connection.execute("UPDATE recording SET folderId = ? WHERE id = ?", (folder_id, recording_id))
        for tag in tags:
            # Même règle que l'application pour une étiquette nouvelle (Tag.nextColorIndex) :
            # la première couleur libre des dix de SpeakerPalette, puis la moins employée.
            uses = [0] * TAG_PALETTE_SIZE
            for (index,) in connection.execute("SELECT colorIndex FROM tag"):
                uses[index % TAG_PALETTE_SIZE] += 1
            color = uses.index(min(uses))
            connection.execute(
                "INSERT OR IGNORE INTO tag (name, colorIndex) VALUES (?, ?)", (tag, color))
            tag_id = connection.execute("SELECT id FROM tag WHERE name = ?", (tag,)).fetchone()[0]
            connection.execute(
                "INSERT OR IGNORE INTO recordingTag (recordingId, tagId) VALUES (?, ?)",
                (recording_id, tag_id))
    connection.close()


# MARK: Serveur MCP

class MCPSession:
    """Session JSON-RPC avec `transcriber mcp`, pour les outils que la ligne de commande n'a pas."""

    def __init__(self):
        self.process = subprocess.Popen(
            [CLI, "mcp", "--workspace", WORKSPACE], env=ENV, text=True,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        self.counter = 0
        self.request("initialize", {"protocolVersion": "2024-11-05", "capabilities": {},
                                    "clientInfo": {"name": "demo_library", "version": "1"}})

    def request(self, method, params):
        self.counter += 1
        self.process.stdin.write(json.dumps(
            {"jsonrpc": "2.0", "id": self.counter, "method": method, "params": params}) + "\n")
        self.process.stdin.flush()
        line = self.process.stdout.readline()
        if not line:
            raise Failure(f"le serveur MCP s'est arrêté pendant « {method} »")
        response = json.loads(line)
        if "error" in response:
            raise Failure(f"MCP {method} : {response['error'].get('message')}")
        return response["result"]

    def tool(self, name, arguments):
        result = self.request("tools/call", {"name": name, "arguments": arguments})
        text = result["content"][0]["text"]
        if result.get("isError"):
            raise Failure(f"MCP {name} : {text}")
        return text

    def close(self):
        self.process.stdin.close()
        self.process.wait(timeout=30)


# MARK: Attribution des locuteurs

def attribute(segments, timeline):
    """Croise les tours détectés avec le minutage connu des répliques.

    Le script sait qui parle à quel instant puisqu'il a monté le fichier : chaque locuteur
    détecté revient à la personne dont il recouvre le plus de parole. Rien ne dépend du
    texte reconnu, donc rien de la langue ni des erreurs de transcription.
    """
    overlap = {}
    for segment in segments:
        speaker = segment.get("speakerId")
        if speaker is None:
            continue
        for line in timeline:
            shared = min(segment["end"], line["end"]) - max(segment["start"], line["start"])
            if shared > 0:
                per_person = overlap.setdefault(speaker, {})
                per_person[line["person"]] = per_person.get(line["person"], 0.0) + shared
    owner = {speaker: max(per_person, key=per_person.get) for speaker, per_person in overlap.items()}
    total = sum(sum(per_person.values()) for per_person in overlap.values())
    agreeing = sum(overlap[speaker][person] for speaker, person in owner.items())
    return overlap, owner, (agreeing / total if total else 0.0)


def recording_id_for(path):
    # Foundation rend le chemin décomposé (« é » en « e » suivi de l'accent) : la comparaison
    # se fait après normalisation, sinon un titre accentué n'est jamais retrouvé.
    def canonical(value):
        return unicodedata.normalize("NFC", os.path.realpath(value))

    target = canonical(path)
    for entry in json.loads(run_cli("list", "--json")):
        if canonical(entry["path"]) == target:
            return entry["id"]
    raise Failure(f"enregistrement introuvable après import : {path}")


def transcribe(path, scenario, retry):
    arguments = ["transcribe", path, "--offline", "--json", "--quiet"]
    # Au second essai seulement, on impose ce qui a manqué : la langue détectée ou le nombre
    # de voix. Le premier passe sans aide, comme un fichier importé par un utilisateur.
    if retry:
        arguments += ["--force", "--language", scenario["language"],
                      "--speakers", str(len(scenario["people"]))]
    documents = json.loads(run_cli(*arguments))
    # Une compilation ancienne de la commande rend un objet seul pour un seul fichier, une
    # récente toujours un tableau.
    if isinstance(documents, dict):
        documents = [documents]
    if not documents:
        raise Failure(f"aucune transcription rendue pour {scenario['title']}")
    return documents[0]


def main():
    cast = parse_cast(os.path.join(DEMO_DIR, "distribution.txt"))
    scenario_dir = os.path.join(DEMO_DIR, "scenarios")
    files = sorted(name for name in os.listdir(scenario_dir) if name.endswith(".txt"))
    scenarios = [parse_scenario(os.path.join(scenario_dir, name), cast) for name in files]
    if not scenarios:
        raise Failure(f"aucun scénario dans {scenario_dir}")

    states = {entry["id"]: entry["installed"] for entry in json.loads(run_cli("models", "--json"))}
    missing = [model for model in REQUIRED_MODELS if not states.get(model)]
    if missing:
        raise Failure("modèles absents : " + ", ".join(missing)
                      + ". Installez-les avec `transcriber models install <id>`.")

    step(f"Voix ({len(scenarios)} scénarios)")
    used = {ident for scenario in scenarios for ident in scenario["people"]}
    voices = assign_voices(cast, used, installed_voices())
    for ident in cast:
        if ident in voices:
            voice = voices[ident]
            rate = f", {voice['rate']} mots/min" if voice["rate"] else ""
            note(f"{cast[ident]['name']:<16} {voice['name']} ({voice['locale']}{rate})")

    step("Synthèse des répliques")
    os.makedirs(MEDIA_DIR, exist_ok=True)
    jobs, per_scenario = [], []
    for index, scenario in enumerate(scenarios, 1):
        outputs = []
        for number, line in enumerate(scenario["lines"], 1):
            output = os.path.join(WORK, f"{index:02d}-{number:03d}.wav")
            jobs.append((voices[line["person"]], line["text"], output))
            outputs.append(output)
        per_scenario.append(outputs)
    with concurrent.futures.ThreadPoolExecutor(max_workers=max(2, (os.cpu_count() or 4) // 2)) as pool:
        list(pool.map(synthesize, jobs))
    note(f"{len(jobs)} répliques")

    step("Montage des fichiers audio")
    media = []
    for index, (scenario, outputs) in enumerate(zip(scenarios, per_scenario), 1):
        path, timeline, duration = assemble(index, scenario, outputs)
        media.append((path, timeline))
        note(f"{os.path.basename(path)}  {int(duration // 60)} min {int(duration % 60):02d} s")

    manifest = {"voices": {cast[ident]["name"]: {"voice": voices[ident]["name"], "rate": voices[ident]["rate"]}
                           for ident in voices},
                "recordings": []}
    # Dans l'ordre des fichiers : une voix doit être mémorisée avant le fichier où elle revient.
    for scenario, (path, timeline) in zip(scenarios, media):
        step(f"Transcription : {scenario['title']}")
        started = time.monotonic()
        document = transcribe(path, scenario, retry=False)
        overlap, owner, agreement = attribute(document.get("segments", []), timeline)
        found = set(owner.values())
        language_ok = document.get("language") == scenario["language"]
        if found != set(scenario["people"]) or not language_ok:
            reasons = []
            if not language_ok:
                reasons.append(f"langue détectée « {document.get('language')} »")
            if found != set(scenario["people"]):
                reasons.append(f"{len(overlap)} voix détectées pour {len(scenario['people'])} personnes")
            note("second essai, " + " et ".join(reasons))
            document = transcribe(path, scenario, retry=True)
            overlap, owner, agreement = attribute(document.get("segments", []), timeline)
            found = set(owner.values())
        note(f"{len(document.get('segments', []))} segments en {time.monotonic() - started:.1f} s, "
             f"langue {document.get('language')}, tours attribués à la bonne personne : {agreement:.0%}")
        unmatched = [cast[ident]["name"] for ident in scenario["people"] if ident not in found]
        if unmatched:
            note("Attention : aucune voix détectée pour " + ", ".join(unmatched))

        recording_id = recording_id_for(path)
        by_person = {}
        for speaker, ident in owner.items():
            by_person.setdefault(ident, []).append(speaker)

        session = MCPSession()
        survivors = {}
        for ident, speakers in by_person.items():
            survivor = max(speakers, key=lambda speaker: overlap[speaker][ident])
            survivors[ident] = survivor
            absorbed = [speaker for speaker in speakers if speaker != survivor]
            if absorbed:
                session.tool("merge_speakers", {"into_speaker_id": survivor, "speaker_ids": absorbed})
                note(f"{len(absorbed) + 1} voix détectées pour {cast[ident]['name']}, fusionnées")
        current = speakers_of(recording_id)
        to_link, recognized = [], []
        for ident, speaker in survivors.items():
            name = cast[ident]["name"]
            proposed = current.get(speaker, {}).get("person")
            if proposed == name:
                recognized.append(name)
                continue
            if proposed:
                note(f"la bibliothèque de voix proposait {proposed} pour {name} : corrigé")
            session.tool("rename_speaker", {"speaker_id": speaker, "name": name})
            to_link.append((speaker, ident))
        session.close()
        if recognized:
            note("reconnus par la bibliothèque de voix : " + ", ".join(recognized))
        link_to_people(recording_id, to_link, cast)
        organise(recording_id, scenario["folder"], scenario["tags"])
        if scenario["notes"]:
            run_cli("notes", str(recording_id), "--set", scenario["notes"])
        manifest["recordings"].append({
            "id": recording_id, "title": scenario["title"], "file": path,
            "language": document.get("language"), "agreement": round(agreement, 3),
            "recognized": recognized, "timeline": timeline,
        })

    with open(os.path.join(MEDIA_DIR, "manifeste.json"), "w", encoding="utf-8") as handle:
        json.dump(manifest, handle, ensure_ascii=False, indent=2)

    step("Bibliothèque obtenue")
    print(run_cli("list"), end="")
    print("\nDossiers")
    print(run_cli("folders"), end="")
    print("\nÉtiquettes")
    print(run_cli("tags"), end="")
    session = MCPSession()
    people = json.loads(session.tool("list_people", {}))
    session.close()
    print("\nBibliothèque de voix")
    for person in people:
        print(f"  {person['name']:<16} {person['recordings']} enregistrement(s)")
    for entry in manifest["recordings"]:
        print(f"\n{entry['id']} · {entry['title']}")
        for line in run_cli("speakers", str(entry["id"])).splitlines():
            print(f"  {line}")
        excerpt = run_cli("export", str(entry["id"]), "--format", "txt").splitlines()
        for line in [line for line in excerpt if line.strip()][:3]:
            print(f"    {line}")
    print(f"\n✓ Terminé en {time.monotonic() - STARTED:.0f} s. Bibliothèque : {WORKSPACE}")
    print("  Les voix de synthèse ne servent qu'aux captures d'écran et aux essais internes :")
    print("  ne publiez ni ces fichiers audio, ni une vidéo qui en porte le son.")


try:
    main()
except Failure as failure:
    print(f"✗ {failure}", file=sys.stderr)
    sys.exit(1)
finally:
    shutil.rmtree(WORK, ignore_errors=True)
PY
