#!/usr/bin/env python3
"""Prüft, ob jeder Text aus dem Code übersetzt ist. / Checks that every string in the code is translated.

© 2026 nexus-void · MIT

Die Schlüssel schreibt der Compiler: erst App und Paket mit SWIFT_EMIT_LOC_STRINGS=YES bauen, dann
    scripts/check-translations.py <DerivedData-Ordner> [<DerivedData-Ordner> …]
"""
import json
import pathlib
import re
import sys

RESOURCES = pathlib.Path(__file__).resolve().parent.parent / "Sources/ReplicamCore/Resources"
ENTRY = re.compile(r'^"((?:[^"\\]|\\.)*)" = "((?:[^"\\]|\\.)*)";$', re.M)
PLACEHOLDER = re.compile(r"%(?:\d+\$)?(lld|@|d|u|hu|llu|lf)")


def code_keys(folders: list[str]) -> set[str]:
    keys: set[str] = set()
    for folder in folders:
        for file in pathlib.Path(folder).rglob("*.stringsdata"):
            data = json.loads(file.read_text(encoding="utf-8"))
            keys |= {entry["key"] for table in data.get("tables", {}).values() for entry in table}
    return keys


def escaped(key: str) -> str:
    return key.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def problems(keys: set[str], table: dict[str, str]) -> list[str]:
    wanted = {escaped(k) for k in keys}
    return ([f"fehlt / missing: {k}" for k in sorted(wanted - table.keys())]
            + [f"unbenutzt / unused: {k}" for k in sorted(table.keys() - wanted)]
            + [f"Platzhalter / placeholders: {k}" for k, v in sorted(table.items())
               if sorted(PLACEHOLDER.findall(k)) != sorted(PLACEHOLDER.findall(v))])


def main() -> int:
    keys = code_keys(sys.argv[1:])
    if not keys:
        print(__doc__, file=sys.stderr)
        return 2
    found = problems(keys, dict(ENTRY.findall((RESOURCES / "en.lproj/Localizable.strings").read_text(encoding="utf-8"))))
    print("\n".join(found) or f"{len(keys)} Texte vollständig / strings complete")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
