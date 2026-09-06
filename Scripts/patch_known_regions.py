#!/usr/bin/env python3
"""Inscrit la liste des langues traduites dans le projet généré.

XcodeGen ne déduit `knownRegions` que des dossiers `.lproj` présents dans les
sources, et n'expose aucune option pour la fixer. Or nos traductions vivent dans
des catalogues de chaînes (`.xcstrings`), sans `.lproj` sur le disque : sans cette
liste, Xcode ne produit que `en` et laisse les huit autres langues de côté.

Lancé automatiquement par `xcodegen generate` (options.postGenCommand).
"""

import re
import sys
from pathlib import Path

REGIONS = ["en", "Base", "fr", "es", "de", "it", "pt-BR", "nl", "ja", "zh-Hans"]

PBXPROJ = Path(__file__).resolve().parent.parent / "Transcriber.xcodeproj" / "project.pbxproj"


def quoted(region: str) -> str:
    return f'"{region}"' if not re.fullmatch(r"[A-Za-z0-9_]+", region) else region


def main() -> int:
    if not PBXPROJ.exists():
        print(f"patch_known_regions: {PBXPROJ} introuvable", file=sys.stderr)
        return 1

    source = PBXPROJ.read_text(encoding="utf-8")
    block = re.search(r"(?m)^(\t+)knownRegions = \(\n.*?^\1\);\n", source, re.S)
    if block is None:
        print("patch_known_regions: bloc knownRegions absent du projet", file=sys.stderr)
        return 1

    indent = block.group(1)
    lines = "".join(f"{indent}\t{quoted(region)},\n" for region in REGIONS)
    patched = f"{indent}knownRegions = (\n{lines}{indent});\n"

    updated = source[: block.start()] + patched + source[block.end():]
    if updated != source:
        PBXPROJ.write_text(updated, encoding="utf-8")
    print(f"patch_known_regions: {len(REGIONS)} langues déclarées")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
