"""Prints the release text for a version: its news from lib/ui/whats_new.dart
(the same the app shows) and the list of downloads. Sonda's update window
shows the part before «Descargas directas».

    python3 tool/release_notes.py 1.21.0 > notas.md
"""
import re
import sys


def news(version: str, source: str) -> list[str]:
    start = source.find(f"'{version}': [")
    if start < 0:
        return []
    body = source[start + len(version) + 4:]
    items, current, i = [], [], 0
    while i < len(body):
        c = body[i]
        if c == "'":
            # A Dart string in single quotes ('' pieces next to each other
            # are one text).
            j, text = i + 1, []
            while body[j] != "'":
                if body[j] == "\\":
                    j += 1
                text.append(body[j])
                j += 1
            current.append("".join(text))
            i = j + 1
        elif c == ",":
            if current:
                items.append("".join(current))
            current = []
            i += 1
        elif c == "]":
            if current:
                items.append("".join(current))
            break
        else:
            i += 1
    return items


def main() -> None:
    version = sys.argv[1]
    with open("lib/ui/whats_new.dart", encoding="utf-8") as f:
        items = news(version, f.read())
    lines = []
    if items:
        lines.append("Novedades:")
        lines += ["- " + re.sub(r"\s+", " ", x).strip() for x in items]
        lines.append("")
    lines += [
        "Descargas directas:",
        "- Android: Sonda.apk (Sonda-32bits.apk solo para móviles muy antiguos, de 32 bits)",
        "- Windows: Sonda-Setup.exe (instalador) o Sonda-portable.zip",
        "- Linux: Sonda-Linux.AppImage (darle permiso de ejecución y abrirlo)",
    ]
    print("\n".join(lines))


if __name__ == "__main__":
    main()
