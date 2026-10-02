#!/usr/bin/env python3
"""Image de partage et icônes web de Transcriber.

Tout part des masters de Design/AppIcon/svg (light.svg, small-16.svg, small-32.svg) et des
polices Inter de fonts/ : après une retouche de l'icône, relancer ce script régénère tous les
fichiers du dossier.

Prérequis : rsvg-convert, magick et fc-match (Homebrew : librsvg, imagemagick, fontconfig).

    python3 Design/Web/build.py
    python3 Design/Web/build.py --capture fr=capture-fr.png --capture en=capture-en.png
    python3 Design/Web/build.py --capture fr=essai.png --out /tmp/essai   (sans toucher aux fichiers publiés)
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from xml.sax.saxutils import escape

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
ICONS = ROOT / "Design/AppIcon/svg"
MASTER = ICONS / "light.svg"
# Rendus 16 et 32 px dessinés au pixel par le chantier icône : réduit à ces tailles, le
# master pose ses traits à cheval sur deux rangées et sort flou.
SMALL = {16: ICONS / "small-16.svg", 32: ICONS / "small-32.svg"}
FONTS = HERE / "fonts"
OUT = HERE

# Motif fontconfig -> fichier attendu. Le contrôle porte sur le fichier et non sur le nom de
# famille : un nom de famille se résout toujours en quelque chose.
FONT_FILES = {
    "Inter Display:weight=bold": "InterDisplay-Bold.ttf",
    "Inter Display:weight=semibold": "InterDisplay-SemiBold.ttf",
    "Inter:weight=regular": "Inter-Regular.ttf",
}

# Texte témoin en Inter Display Bold à 100 px et sa largeur mesurée avec Inter 4.1 : 566 px
# (Helvetica Bold, la police de repli de CoreText, en donne 526).
PROBE_TEXT, PROBE_WIDTH = "WWWMMM", 566

COPY = {
    "fr": {
        "output": "og-image.png",
        "headline": ("Transcrit l’audio et la vidéo,", "et reconnaît qui parle."),
        "promise": ("Sur votre Mac, sans compte.", "L’audio ne quitte pas la machine."),
        "requirements": "Mac avec puce Apple · macOS 14 ou ultérieur",
    },
    "en": {
        "output": "og-image-en.png",
        "headline": ("Transcribes audio and video,", "and recognizes speakers."),
        "promise": ("On your Mac, no account needed.", "Your audio never leaves the machine."),
        "requirements": "Mac with Apple silicon · macOS 14 or later",
    },
}

W, H = 1200, 630
LEFT = 88
# Emplacement de la capture d'écran, réservé dès maintenant : la fenêtre entre par la droite
# et déborde du cadre à droite et en bas. Sans capture, l'icône occupe cet emplacement.
CAPTURE_X, CAPTURE_Y, CAPTURE_WIDTH = 690, 140, 820
ICON_X, ICON_Y, ICON_SIZE = 792, 150, 300
# Bord droit que le texte ne doit pas franchir, mesuré et non estimé : une traduction plus
# longue doit échouer ici plutôt que passer sous l'icône ou sous la capture.
TEXT_LIMIT = {"icon": ICON_X - 40, "capture": CAPTURE_X - 40}


def die(message):
    sys.exit(f"build.py : {message}")


def run(*args, env=None):
    result = subprocess.run(args, env=env, capture_output=True, text=True)
    if result.returncode != 0:
        die(f"{' '.join(map(str, args))}\n{result.stderr.strip()}")
    return result.stdout


# Le master suit le gabarit d'Apple (corps de 824 centré dans 1024, posé par cette
# transformation) ou occupe tout le cadre ; le script accepte les deux.
GRID = re.compile(r'<g transform="translate\(\s*([\d.]+)[\s,]+([\d.]+)\s*\)\s*scale\(\s*([\d.]+)\s*\)">')


def master_error(what):
    die(f"{MASTER.relative_to(ROOT)} : {what} ; adapter build.py à la nouvelle structure du master")


def body_box(master):
    """Position et taille du corps de l'icône, en fraction du carré du master."""
    if 'viewBox="0 0 1024 1024"' not in master:
        master_error('viewBox="0 0 1024 1024" attendu')
    grids = GRID.findall(master)
    if not grids:
        return 0.0, 1.0
    if len(grids) > 1 or grids[0][0] != grids[0][1]:
        master_error(f"transformation du gabarit inattendue {grids}")
    offset, scale = float(grids[0][0]), float(grids[0][2])
    return offset / 1024, scale


def square_icon(master):
    # iOS applique son propre masque à apple-touch-icon et noircit toute transparence : le
    # fond doit remplir le carré, sans marge de gabarit, sans découpe ni arête du corps.
    # Chaque retrait est compté : si le master change de structure, mieux vaut s'arrêter que
    # produire une icône à moitié transformée.
    svg = GRID.sub("<g>", master, count=1)
    svg, clips = re.subn(r' clip-path="url\(#[^)"]+\)"', "", svg)
    if clips != 1:
        master_error(f"une découpe du corps attendue, {clips} trouvées")
    svg, rims = re.subn(r'<(?:use|path)\b[^>]*stroke-opacity="\.3"[^>]*?(?:/>|>\s*</path>)', "", svg)
    if rims != 1:
        master_error(f"une arête intérieure (stroke-opacity .3) attendue, {rims} trouvées")
    return svg


def render(svg_path, size, out):
    run("rsvg-convert", "-w", str(size), "-h", str(size), str(svg_path), "-o", str(out))


# magick écrit par défaut des dates dans le PNG : les exclure garde des fichiers identiques
# d'une exécution à l'autre, donc un diff git vide quand rien n'a changé.
MAGICK_PNG = ["-strip", "-define", "png:exclude-chunks=date,time"]


def build_icons(tmp, master):
    for path in SMALL.values():
        if not path.is_file():
            die(f"{path.relative_to(ROOT)} absent : les favicons reprennent ce rendu dessiné au pixel")
    render(SMALL[16], 16, tmp / "favicon-16.png")
    render(SMALL[32], 32, OUT / "favicon-32.png")
    run("magick", str(tmp / "favicon-16.png"), str(OUT / "favicon-32.png"), str(OUT / "favicon.ico"))

    (tmp / "square.svg").write_text(square_icon(master))
    render(tmp / "square.svg", 180, tmp / "apple-touch-icon.png")
    run("magick", str(tmp / "apple-touch-icon.png"), "-alpha", "off", *MAGICK_PNG, str(OUT / "apple-touch-icon.png"))

    render(MASTER, 512, OUT / "icon-512.png")
    render(MASTER, 1024, OUT / "icon-1024.png")


def font_env(tmp):
    # Seules les polices de fonts/ sont visibles : un glyphe absent se voit (carré vide) au
    # lieu d'être pris en silence dans une police système, dont la licence ne couvre pas
    # l'intégration dans une image publiée. Sans PANGOCAIRO_BACKEND=fc, Pango passe par
    # CoreText sur macOS, ignore cette configuration et rend en Helvetica sans rien signaler.
    conf = tmp / "fonts.conf"
    conf.write_text(
        '<?xml version="1.0"?>\n<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">\n'
        f"<fontconfig><dir>{escape(str(FONTS))}</dir><cachedir>{escape(str(tmp / 'fc-cache'))}</cachedir></fontconfig>\n"
    )
    env = dict(os.environ, FONTCONFIG_FILE=str(conf), PANGOCAIRO_BACKEND="fc")
    for pattern, expected in FONT_FILES.items():
        resolved = run("fc-match", "-f", "%{file}", pattern, env=env).strip()
        if Path(resolved).resolve() != (FONTS / expected).resolve():
            die(f"« {pattern} » se résout en {resolved}, {expected} attendu")
    # fc-match ne prouve pas que rsvg-convert passe par fontconfig : si Pango retombait sur
    # CoreText, toute famille absente du système deviendrait Helvetica, sans message. Comparer
    # deux familles n'y suffit pas (les deux tomberaient sur Helvetica) ; la chasse d'un texte
    # témoin, elle, trahit la police réellement utilisée.
    probe = tmp / "probe"
    probe.with_suffix(".svg").write_text(
        f'<svg xmlns="http://www.w3.org/2000/svg" width="900" height="160"><text x="10" y="120" '
        f'font-family="Inter Display" font-weight="700" font-size="100">{PROBE_TEXT}</text></svg>')
    run("rsvg-convert", str(probe.with_suffix(".svg")), "-o", str(probe.with_suffix(".png")), env=env)
    width = int(run("magick", str(probe.with_suffix(".png")), "-format", "%@", "info:").split("x")[0])
    if abs(width - PROBE_WIDTH) > PROBE_WIDTH * 0.015:
        die(f"« {PROBE_TEXT} » mesure {width} px au lieu de {PROBE_WIDTH} : le rendu n'utilise pas "
            "InterDisplay-Bold.ttf (Pango hors de fontconfig ?). Après une mise à jour d'Inter, "
            "vérifier l'image puis reporter la nouvelle mesure dans PROBE_WIDTH.")
    return env


def text(x, y, value, size, family, weight, fill, spacing, ident):
    return (f'<text id="{ident}" x="{x}" y="{y}" font-family="{family}" font-weight="{weight}" '
            f'font-size="{size}" letter-spacing="{spacing}" fill="{fill}">{escape(value)}</text>')


def texts(copy, with_capture):
    lockup_x = LEFT + 92 if with_capture else LEFT
    return [
        text(lockup_x, 196, "Transcriber", 76, "Inter Display", 700, "#FFFFFF", -1.5, "wordmark"),
        text(LEFT, 284, copy["headline"][0], 44, "Inter Display", 600, "#FFFFFF", -0.4, "headline-1"),
        text(LEFT, 340, copy["headline"][1], 44, "Inter Display", 600, "#FFFFFF", -0.4, "headline-2"),
        text(LEFT, 406, copy["promise"][0], 26, "Inter", 400, "#C3D4EC", 0, "promise-1"),
        text(LEFT, 442, copy["promise"][1], 26, "Inter", 400, "#C3D4EC", 0, "promise-2"),
        text(LEFT, 556, copy["requirements"], 20, "Inter", 400, "#8AA6CB", 0, "requirements"),
    ]


def icon_image(body, x, y, size):
    """Élément <image> qui pose le corps de l'icône sur le carré (x, y, size), quelle que
    soit la marge que le master garde autour de lui."""
    offset, scale = body
    box = size / scale
    return (f'<image href="icon.svg" x="{x - offset * box:.2f}" y="{y - offset * box:.2f}" '
            f'width="{box:.2f}" height="{box:.2f}"/>')


def og_svg(copy, capture_size, body):
    with_capture = capture_size is not None
    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}">',
        "<defs>",
        '<linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">'
        '<stop offset="0" stop-color="#173C69"/><stop offset="1" stop-color="#07182C"/></linearGradient>',
        '<radialGradient id="glow" cx="942" cy="300" r="360" gradientUnits="userSpaceOnUse">'
        '<stop offset="0" stop-color="#2778D9" stop-opacity=".55"/>'
        '<stop offset=".6" stop-color="#2778D9" stop-opacity=".12"/>'
        '<stop offset="1" stop-color="#2778D9" stop-opacity="0"/></radialGradient>',
        '<filter id="soft" x="-50%" y="-50%" width="200%" height="200%"><feGaussianBlur stdDeviation="26"/></filter>',
        "</defs>",
        f'<rect width="{W}" height="{H}" fill="url(#bg)"/>',
        f'<rect width="{W}" height="{H}" fill="url(#glow)"/>',
    ]
    if with_capture:
        cw, ch = CAPTURE_WIDTH, round(CAPTURE_WIDTH * capture_size[1] / capture_size[0])
        parts += [
            f'<rect x="{CAPTURE_X + 20}" y="{CAPTURE_Y + 40}" width="{cw - 40}" height="{ch - 40}" rx="24" '
            'fill="#020B17" opacity=".6" filter="url(#soft)"/>',
            f'<image href="capture.png" x="{CAPTURE_X}" y="{CAPTURE_Y}" width="{cw}" height="{ch}"/>',
            icon_image(body, LEFT, 132, 72),
        ]
    else:
        parts += [
            f'<rect x="{ICON_X + 20}" y="{ICON_Y + 46}" width="{ICON_SIZE - 40}" height="{ICON_SIZE - 40}" rx="70" '
            'fill="#020B17" opacity=".6" filter="url(#soft)"/>',
            icon_image(body, ICON_X, ICON_Y, ICON_SIZE),
        ]
    parts += texts(copy, with_capture)
    parts.append("</svg>")
    return "\n".join(parts)


def check_text_fit(tmp, env, copy, with_capture, lang):
    limit = TEXT_LIMIT["capture" if with_capture else "icon"]
    for element in texts(copy, with_capture):
        probe = tmp / "fit"
        probe.with_suffix(".svg").write_text(
            f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}">{element}</svg>')
        run("rsvg-convert", str(probe.with_suffix(".svg")), "-o", str(probe.with_suffix(".png")), env=env)
        geometry = run("magick", str(probe.with_suffix(".png")), "-format", "%@", "info:")
        width, rest = geometry.split("x", 1)
        x = int(rest.split("+")[1])
        if x + int(width) > limit:
            ident = element.split('id="', 1)[1].split('"', 1)[0]
            die(f"{lang} : « {ident} » finit à x = {x + int(width)}, au-delà de {limit}")


def build_og(tmp, env, captures, body):
    for lang, copy in COPY.items():
        capture_size = None
        if lang in captures:
            shutil.copyfile(captures[lang], tmp / "capture.png")
            w, h = run("magick", "identify", "-format", "%w %h", str(tmp / "capture.png")).split()
            capture_size = (int(w), int(h))
        check_text_fit(tmp, env, copy, capture_size is not None, lang)
        svg = tmp / f"og-{lang}.svg"
        svg.write_text(og_svg(copy, capture_size, body))
        # librsvg ne charge une image liée que depuis le dossier du SVG : icon.svg et
        # capture.png sont copiés à côté.
        run("rsvg-convert", "-w", str(W), "-h", str(H), str(svg), "-o", str(tmp / "og.png"), env=env)
        # Image entièrement opaque : le canal alpha ne fait que grossir le fichier, et certains
        # réseaux traitent mal un PNG transparent.
        run("magick", str(tmp / "og.png"), "-alpha", "off", *MAGICK_PNG, str(OUT / copy["output"]))


def verify():
    expected = {
        "favicon-32.png": "32x32", "apple-touch-icon.png": "180x180", "icon-512.png": "512x512",
        "icon-1024.png": "1024x1024", "og-image.png": "1200x630", "og-image-en.png": "1200x630",
    }
    for name, size in expected.items():
        got = run("magick", "identify", "-format", "%wx%h", str(OUT / name))
        if got != size:
            die(f"{name} : {got} au lieu de {size}")
    frames = run("magick", "identify", "-format", "%wx%h ", str(OUT / "favicon.ico")).split()
    if sorted(frames) != ["16x16", "32x32"]:
        die(f"favicon.ico : tailles {frames}, 16x16 et 32x32 attendues")
    for name in ("apple-touch-icon.png", *(c["output"] for c in COPY.values())):
        channels = run("magick", "identify", "-format", "%[channels]", str(OUT / name))
        if channels.split()[0] != "srgb":
            die(f"{name} porte encore un canal alpha ({channels})")


def main():
    parser = argparse.ArgumentParser(description="Image de partage et icônes web de Transcriber")
    parser.add_argument("--capture", action="append", default=[], metavar="LANGUE=CHEMIN",
                        help="capture de fenêtre à placer dans l'image de partage de cette langue")
    parser.add_argument("--out", type=Path, default=HERE, metavar="DOSSIER",
                        help="dossier de sortie, Design/Web par défaut")
    args = parser.parse_args()
    global OUT
    OUT = args.out.resolve()
    OUT.mkdir(parents=True, exist_ok=True)

    captures = {}
    for item in args.capture:
        lang, _, path = item.partition("=")
        if lang not in COPY or not path or not Path(path).is_file():
            die(f"--capture {item} : langue parmi {', '.join(COPY)} et fichier existant attendus")
        captures[lang] = Path(path).resolve()

    for tool in ("rsvg-convert", "magick", "fc-match"):
        if shutil.which(tool) is None:
            die(f"{tool} introuvable")
    if not MASTER.is_file():
        die(f"{MASTER.relative_to(ROOT)} introuvable")

    with tempfile.TemporaryDirectory(prefix="transcriber-web-") as name:
        tmp = Path(name)
        master = MASTER.read_text()
        shutil.copyfile(MASTER, tmp / "icon.svg")
        build_icons(tmp, master)
        env = font_env(tmp)
        build_og(tmp, env, captures, body_box(master))
    verify()
    print(f"{OUT} : favicon.ico, favicon-32.png, apple-touch-icon.png, icon-512.png, icon-1024.png, "
          + ", ".join(c["output"] for c in COPY.values()))


if __name__ == "__main__":
    main()
