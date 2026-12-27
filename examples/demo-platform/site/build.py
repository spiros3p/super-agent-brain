#!/usr/bin/env python3
"""Tiny stdlib-only markdown -> HTML builder for the demo site fixture.

Reads *.md next to this file, renders headings (#, ##) and paragraphs to
HTML in dist/, title taken from the first '# ' line. Offline, no deps.
"""
from html import escape
from pathlib import Path

HERE = Path(__file__).resolve().parent
OUT = HERE / "dist"


def render(md):
    title = None
    body = []
    for line in md.splitlines():
        stripped = line.strip()
        if stripped.startswith("## "):
            body.append("<h2>%s</h2>" % escape(stripped[3:].strip()))
        elif stripped.startswith("# "):
            text = stripped[2:].strip()
            if title is None:
                title = text
            body.append("<h1>%s</h1>" % escape(text))
        elif stripped:
            body.append("<p>%s</p>" % escape(stripped))
    return title, body


def main():
    OUT.mkdir(exist_ok=True)
    for md_path in sorted(HERE.glob("*.md")):
        title, body = render(md_path.read_text(encoding="utf-8"))
        title = title or md_path.stem
        html = "\n".join(
            [
                "<!DOCTYPE html>",
                "<html><head><meta charset=utf-8><title>%s</title></head><body>"
                % escape(title),
                *body,
                "</body></html>",
                "",
            ]
        )
        (OUT / (md_path.stem + ".html")).write_text(html, encoding="utf-8")
        print("built dist/%s.html" % md_path.stem)


if __name__ == "__main__":
    main()
