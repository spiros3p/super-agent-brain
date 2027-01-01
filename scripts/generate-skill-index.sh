#!/usr/bin/env bash
# Regenerate the local-skill rows of the two skill indexes from the
# frontmatter of every LOCAL skill under .agents/skills/ (a directory
# with SKILL.md carrying a frontmatter `description:`).
#
# Description normalization (.agents/SKILL_DIRECTORY.md, Description
# column): the frontmatter description (inline or folded `>` block)
# collapsed to a single line (whitespace runs -> one space), then its
# FIRST SENTENCE (up to the first ". " or end of text), trailing period
# stripped, `|` escaped as `\|` for markdown tables.
#
# Trigger extraction (.agents/SKILL_SOURCES.md §Trigger registry,
# Signal column; the Trigger-type column is curated and preserved for
# existing rows): from the same collapsed single-line description,
#   1. the clause after the earliest `Use|Invoke when|for|at|on`,
#      up to the end of that sentence; else
#   2. the trailing `when ...` clause of the first sentence; else
#   3. the first sentence itself.
# Same single-line / trailing-period / pipe-escape normalization.
# Inserted rows use `task` as the Trigger type, unless a misplaced
# 3-column row for that skill exists outside the Trigger registry
# (e.g. ideas-intake's row stranded in the provenance table): such a
# row is removed and its Trigger type carried into the registry row.
#
# Missing rows are inserted (SKILL_DIRECTORY.md: end of its table;
# Trigger registry: alphabetical position) and reported as drift by
# --check. Rows for skills with no local dir (remote/curated) and all
# other lines are untouched byte-for-byte. Idempotent: a second run
# yields no diff.
#
# Usage: generate-skill-index.sh [--root DIR] [--check|--write]
#   (default)  --write: rewrite both index files in place
#              --check: write nothing; print one
#              `drift: <skill>: <where>` line per drifting local row,
#              exit 1 if any drift, else exit 0 silently
#   --root DIR repo root (default: parent of this script's dir)
# Exit: 0 ok, 1 drift (--check only), 2 usage/io/malformed input
# (missing index files or tables, missing frontmatter description).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

python3 - "$ROOT" "$@" <<'PY'
import os
import re
import sys


def fail(msg):
    print("generate-skill-index: " + msg, file=sys.stderr)
    sys.exit(2)


default_root = sys.argv[1]
args = sys.argv[2:]
root = default_root
check = False
write = False
i = 0
while i < len(args):
    a = args[i]
    if a == "--check":
        check = True
    elif a == "--write":
        write = True
    elif a == "--root":
        i += 1
        if i >= len(args):
            fail("--root needs a directory argument")
        root = args[i]
    elif a.startswith("--root="):
        root = a[len("--root="):]
    elif a in ("-h", "--help"):
        print("usage: generate-skill-index.sh [--root DIR] [--check|--write]")
        sys.exit(0)
    else:
        fail("unknown arg %s" % a)
    i += 1
if check and write:
    fail("--check and --write are mutually exclusive")

SKILLS_DIR = os.path.join(root, ".agents", "skills")
DIRECTORY = os.path.join(root, ".agents", "SKILL_DIRECTORY.md")
SOURCES = os.path.join(root, ".agents", "SKILL_SOURCES.md")
if not os.path.isdir(SKILLS_DIR):
    fail("no such directory: %s" % SKILLS_DIR)


def collapse(text):
    return re.sub(r"\s+", " ", text).strip()


def first_sentence(text):
    idx = text.find(". ")
    sent = text[:idx] if idx != -1 else text
    sent = sent.strip()
    if sent.endswith("."):
        sent = sent[:-1].rstrip()
    return sent


def escape_cell(text):
    return text.replace("|", "\\|")


def parse_description(path):
    try:
        lines = open(path, encoding="utf-8").read().splitlines()
    except OSError as exc:
        fail("cannot read %s (%s)" % (path, exc))
    if not lines or lines[0].strip() != "---":
        return None
    close = None
    for n in range(1, len(lines)):
        if lines[n].strip() == "---":
            close = n
            break
    if close is None:
        fail("%s: unterminated frontmatter" % path)
    for n in range(1, close):
        m = re.match(r"description[ \t]*:[ \t]*(.*)$", lines[n])
        if not m:
            continue
        rest = m.group(1).strip()
        if rest in (">", ">-", ">+", "|", "|-", "|+") or rest == "":
            parts = []
            j = n + 1
            while j < close and (lines[j].strip() == "" or lines[j][0] in " \t"):
                if lines[j].strip():
                    parts.append(lines[j].strip())
                j += 1
            return collapse(" ".join(parts))
        if len(rest) >= 2 and rest[0] == rest[-1] and rest[0] in "\"'":
            rest = rest[1:-1]
        return collapse(rest)
    return None


def trigger_signal(desc):
    m = re.search(r"\b(?:use|invoke)\s+(?:when|for|at|on)\s+", desc, re.I)
    if m:
        return first_sentence(desc[m.end():])
    first = first_sentence(desc)
    mw = re.search(r"\bwhen\s+", first, re.I)
    if mw:
        return first[mw.end():].strip()
    return first


# Local skills: every .agents/skills/*/ dir whose SKILL.md frontmatter
# carries a description. Skill key = directory name.
locals_map = {}
if os.path.isdir(SKILLS_DIR):
    for entry in sorted(os.listdir(SKILLS_DIR)):
        sdir = os.path.join(SKILLS_DIR, entry)
        skill_md = os.path.join(sdir, "SKILL.md")
        if not os.path.isdir(sdir) or not os.path.isfile(skill_md):
            continue
        desc = parse_description(skill_md)
        if desc is None or desc == "":
            fail("%s: frontmatter description missing" % skill_md)
        locals_map[entry] = {
            "description": escape_cell(first_sentence(desc)),
            "signal": escape_cell(trigger_signal(desc)),
        }


def parse_row(line):
    if not line.lstrip().startswith("|"):
        return None
    parts = []
    cur = ""
    j = 0
    while j < len(line):
        ch = line[j]
        if ch == "\\" and j + 1 < len(line) and line[j + 1] == "|":
            cur += "\\|"
            j += 2
            continue
        if ch == "|":
            parts.append(cur)
            cur = ""
        else:
            cur += ch
        j += 1
    parts.append(cur)
    if parts and parts[0].strip() == "":
        parts = parts[1:]
    if parts and parts[-1].strip() == "" and line.rstrip().endswith("|"):
        parts = parts[:-1]
    return [p.strip() for p in parts]


def render(cells):
    return "| " + " | ".join(cells) + " |"


def read_lines(path):
    if not os.path.isfile(path):
        fail("missing index file: %s" % path)
    try:
        text = open(path, encoding="utf-8").read()
    except OSError as exc:
        fail("cannot read %s (%s)" % (path, exc))
    return text, text.splitlines()


def join_lines(lines, original):
    out = "\n".join(lines)
    if original.endswith("\n"):
        out += "\n"
    return out


drifts = []

# --- .agents/SKILL_DIRECTORY.md: Description column for local rows. ---
dir_text, dir_lines = read_lines(DIRECTORY)
hdr = next((n for n, l in enumerate(dir_lines)
            if parse_row(l) == ["Origin", "Skill", "Description", "Locator"]), None)
if hdr is None:
    fail("%s: table header (Origin|Skill|Description|Locator) not found" % DIRECTORY)
seen_dir = set()
last_row = hdr + 1  # separator row; first data row (if any) overwrites this
for n in range(hdr + 2, len(dir_lines)):
    if not dir_lines[n].lstrip().startswith("|"):
        break
    last_row = n
    cells = parse_row(dir_lines[n])
    if cells is None or len(cells) != 4:
        continue
    skill = cells[1]
    if skill in locals_map:
        seen_dir.add(skill)
        want = locals_map[skill]["description"]
        if cells[2] != want:
            drifts.append("drift: %s: .agents/SKILL_DIRECTORY.md description differs" % skill)
            cells[2] = want
            dir_lines[n] = render(cells)
for skill in sorted(set(locals_map) - seen_dir):
    last_row += 1
    dir_lines.insert(last_row, render(
        ["local", skill, locals_map[skill]["description"],
         ".agents/skills/" + skill]))
    drifts.append("drift: %s: .agents/SKILL_DIRECTORY.md row missing" % skill)
new_dir_text = join_lines(dir_lines, dir_text)

# --- .agents/SKILL_SOURCES.md: Trigger registry Signal for local rows. ---
src_text, src_lines = read_lines(SOURCES)


def registry_span(lines):
    head = next((n for n, l in enumerate(lines)
                 if l.strip() == "## Trigger registry"), None)
    if head is None:
        fail("%s: '## Trigger registry' section not found" % SOURCES)
    end = len(lines)
    for n in range(head + 1, len(lines)):
        if lines[n].startswith("## "):
            end = n
            break
    return head, end


def registry_rows(lines):
    head, end = registry_span(lines)
    hdr_idx = next((n for n in range(head, end)
                    if parse_row(lines[n]) == ["Skill", "Trigger", "Signal"]), None)
    if hdr_idx is None:
        fail("%s: Trigger registry table header (Skill|Trigger|Signal) not found" % SOURCES)
    rows = []
    for n in range(hdr_idx + 2, end):
        if not lines[n].lstrip().startswith("|"):
            break
        rows.append(n)
    return head, end, rows


# Remove misplaced 3-column trigger rows outside the registry section
# (their Trigger type is carried into an inserted registry row).
head, end = registry_span(src_lines)
stray_types = {}
kept = []
for n, line in enumerate(src_lines):
    cells = parse_row(line)
    if (head <= n < end) or cells is None or len(cells) != 3 \
            or cells[0] not in locals_map \
            or all(set(c) <= set("-: ") for c in cells):
        kept.append(line)
        continue
    stray_types.setdefault(cells[0], cells[1])
    drifts.append("drift: %s: .agents/SKILL_SOURCES.md misplaced trigger row "
                  "outside Trigger registry" % cells[0])
src_lines = kept

_, _, rows = registry_rows(src_lines)
seen_src = set()
for n in rows:
    cells = parse_row(src_lines[n])
    if cells is None or len(cells) != 3:
        continue
    skill = cells[0]
    if skill in locals_map:
        seen_src.add(skill)
        want = locals_map[skill]["signal"]
        if cells[2] != want:
            drifts.append("drift: %s: .agents/SKILL_SOURCES.md trigger signal differs" % skill)
            cells[2] = want
            src_lines[n] = render(cells)

for skill in sorted(set(locals_map) - seen_src):
    _, _, rows = registry_rows(src_lines)
    names = []
    for n in rows:
        cells = parse_row(src_lines[n])
        names.append(cells[0] if cells else "")
    at = None
    for pos, name in enumerate(names):
        if name > skill:
            at = rows[pos]
            break
    new_row = render([skill, stray_types.get(skill, "task"),
                      locals_map[skill]["signal"]])
    if at is None:
        if rows:
            at = rows[-1] + 1
        else:
            _head, _end = registry_span(src_lines)
            _hdr = next(n for n in range(_head, _end)
                        if parse_row(src_lines[n]) == ["Skill", "Trigger", "Signal"])
            at = _hdr + 2
    src_lines.insert(at, new_row)
    drifts.append("drift: %s: .agents/SKILL_SOURCES.md trigger registry row missing" % skill)
new_src_text = join_lines(src_lines, src_text)

if check:
    for line in drifts:
        print(line)
    sys.exit(1 if drifts else 0)

for path, new_text, old_text in ((DIRECTORY, new_dir_text, dir_text),
                                 (SOURCES, new_src_text, src_text)):
    if new_text != old_text:
        try:
            with open(path, "w", encoding="utf-8") as fh:
                fh.write(new_text)
        except OSError as exc:
            fail("cannot write %s (%s)" % (path, exc))
PY
