#!/usr/bin/env python3
"""The words the Android app shows, read out of its Kotlin sources.

The app's own language is Chinese and its words are written where they are used. Another language is a catalogue
keyed by those words (android/app/src/main/assets/strings/<tag>.tsv). This script reads every string literal that
holds Chinese out of android/app/src/main/java and

  list                 prints the keys the catalogue needs, one per line, most used first
  missing <tag>        prints the keys the catalogue for <tag> does not have yet
  stale <tag>          prints the catalogue's keys that no source uses any more
  prune <tag>          drops those keys from the catalogue, and from the not-shown list what no source says any more
  set <tag> <file>     sets translations given as "<key><tab><text>" rows, to correct one or to take a key back from not-shown
  merge <tag> <file> [<list>]
                       adds numbered translations ("<number>|<text>"), numbered as `missing` printed them, or as the
                       saved <list> of an earlier `missing` has them; "<number>|#" says the key is not shown to anyone

A key is the literal with each interpolation written {0}, {1}, …; a chain of literals joined with + is one key.
A literal that is not shown to anyone as the app's own words (a pattern, a key read from a file, text handed to
Codex) is listed in android/app/src/test/resources/strings-not-shown.txt.
The unit test PocketStringsCoverageTest holds the catalogue to the same sources with its own reading of them.
"""
import io, os, re, sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "android", "app", "src", "main")
SOURCES = os.path.join(ROOT, "java")
CATALOGUES = os.path.join(ROOT, "assets", "strings")
NOT_SHOWN = os.path.join(ROOT, "..", "test", "resources", "strings-not-shown.txt")
# Longer than any phrase of the app's (PocketStrings.LongestPhrase): a script or a prompt, never translated when drawn.
LONGEST = 600
CJK = re.compile("[\u3400-\u9fff]")
TAB, NEWLINE, BACKSLASH = chr(9), chr(10), chr(92)


def literals(text):
    """Every string literal as (line, parts, start, end); a part is ('t', text) or ('e', expression)."""
    out, i, n, line = [], 0, len(text), 1
    while i < n:
        c = text[i]
        if c == NEWLINE:
            line += 1; i += 1
        elif text.startswith("//", i):
            j = text.find(NEWLINE, i); i = n if j < 0 else j
        elif text.startswith("/*", i):
            depth, i = 1, i + 2
            while i < n and depth:
                if text.startswith("/*", i): depth += 1; i += 2
                elif text.startswith("*/", i): depth -= 1; i += 2
                else:
                    if text[i] == NEWLINE: line += 1
                    i += 1
        elif c == "'":
            j = i + 1
            while j < n and text[j] != "'":
                j += 2 if text[j] == BACKSLASH else 1
            i = j + 1
        elif c == '"':
            start, first = i, line
            raw = text.startswith('"""', i)
            i += 3 if raw else 1
            parts, buf = [], []
            def flush():
                if buf: parts.append(("t", "".join(buf))); buf.clear()
            while i < n:
                ch = text[i]
                if raw and text.startswith('"""', i):
                    while text.startswith('""""', i): buf.append('"'); i += 1
                    i += 3; break
                if not raw and ch == '"':
                    i += 1; break
                if not raw and ch == BACKSLASH:
                    e = text[i + 1]
                    if e == "u": buf.append(chr(int(text[i + 2:i + 6], 16))); i += 6
                    else: buf.append({"n": NEWLINE, "t": TAB, "r": chr(13), "b": chr(8)}.get(e, e)); i += 2
                    continue
                if ch == "$" and i + 1 < n and text[i + 1] == "{":
                    depth, j = 1, i + 2
                    while j < n and depth:
                        if text[j] == '"':
                            inner = literals(text[j:])
                            j += inner[0][3] if inner else 1
                            continue
                        if text[j] == "{": depth += 1
                        elif text[j] == "}": depth -= 1
                        if text[j] == NEWLINE: line += 1
                        j += 1
                    flush(); parts.append(("e", text[i + 2:j - 1])); i = j
                    continue
                if ch == "$" and i + 1 < n and (text[i + 1].isalpha() or text[i + 1] == "_"):
                    j = i + 1
                    while j < n and (text[j].isalnum() or text[j] == "_"): j += 1
                    flush(); parts.append(("e", text[i + 1:j])); i = j
                    continue
                if ch == NEWLINE: line += 1
                buf.append(ch); i += 1
            flush()
            out.append((first, parts, start, i))
        else:
            i += 1
    return out


def operand_end(text, i):
    """Where the operand of a + that starts at [i] ends: at the next +, comma or closing bracket at its own depth."""
    depth, n = 0, len(text)
    while i < n:
        c = text[i]
        if c in "([{": depth += 1
        elif c in ")]}":
            if depth == 0: return i
            depth -= 1
        elif depth == 0 and (c in "+,;" or c == NEWLINE or text.startswith(" else", i) or text.startswith(" to ", i) or text.startswith("->", i)):
            return i
        elif c == '"':
            inner = literals(text[i:])
            i += inner[0][3] if inner else 1
            continue
        i += 1
    return n


def keys_of(text):
    """The keys of one source: chains of literals joined with + are one key each."""
    found = literals(text)
    by_start = {start: (line, parts, end) for line, parts, start, end in found}
    used, out = set(), []
    for line, parts, start, end in found:
        if start in used: continue
        chain, i = list(parts), end
        while True:
            m = re.match(r"\s*\+\s*", text[i:])
            # A + at the end of a line carries on; one at the start of the next line does too.
            if not m or text[i:i + m.end()].count(NEWLINE) > 1: break
            j = i + m.end()
            if j in by_start:
                _, more, e = by_start[j]; used.add(j); chain += more; i = e
            else:
                e = operand_end(text, j)
                if e <= j: break
                chain.append(("e", text[j:e].strip())); i = e
        # ... and what stands before the first literal: `name + "…"`.
        before = re.search(r"([\w.)\]]+)\s*\+\s*$", text[max(0, start - 80):start])
        if before and not before.group(1).endswith(('"',)): chain.insert(0, ("e", before.group(1)))
        merged = []
        for kind, value in chain:
            if kind == "t" and merged and merged[-1][0] == "t": merged[-1] = ("t", merged[-1][1] + value)
            else: merged.append((kind, value))
        if not any(kind == "t" and CJK.search(value) for kind, value in merged): continue
        key, index = [], 0
        for kind, value in merged:
            if kind == "t": key.append(value.replace("{", "{{").replace("}", "}}") if False else value)
            else: key.append("{%d}" % index); index += 1
        out.append((line, "".join(key)))
    # A literal written inside another's interpolation ("${if (on) "已开启" else "已关闭"}") is a phrase of its own.
    for line, parts, _, _ in found:
        for kind, value in parts:
            if kind == "e" and '"' in value: out += [(line, key) for _, key in keys_of(value)]
    return out


def all_keys():
    counts, where = {}, {}
    for folder, _, files in os.walk(SOURCES):
        for name in sorted(files):
            if not name.endswith(".kt"): continue
            path = os.path.join(folder, name)
            text = io.open(path, encoding="utf-8").read()
            for line, key in keys_of(text):
                if len(key) > LONGEST: continue
                counts[key] = counts.get(key, 0) + 1
                where.setdefault(key, "%s:%d" % (name, line))
    return counts, where


def escape(value): return value.replace(BACKSLASH, BACKSLASH * 2).replace(NEWLINE, BACKSLASH + "n").replace(TAB, BACKSLASH + "t")
def unescape(value):
    out, i = [], 0
    while i < len(value):
        if value[i] == BACKSLASH and i + 1 < len(value):
            out.append({"n": NEWLINE, "t": TAB}.get(value[i + 1], value[i + 1])); i += 2
        else: out.append(value[i]); i += 1
    return "".join(out)


def catalogue(tag):
    path, entries = os.path.join(CATALOGUES, tag + ".tsv"), {}
    if os.path.exists(path):
        for row in io.open(path, encoding="utf-8").read().split(NEWLINE):
            if not row or row.startswith("#") or TAB not in row: continue
            key, value = row.split(TAB, 1)
            entries[unescape(key)] = unescape(value)
    return entries


def not_shown():
    if not os.path.exists(NOT_SHOWN): return set()
    return {unescape(row) for row in io.open(NOT_SHOWN, encoding="utf-8").read().split(NEWLINE) if row and not row.startswith("#")}


def write_not_shown(hidden):
    os.makedirs(os.path.dirname(NOT_SHOWN), exist_ok=True)
    io.open(NOT_SHOWN, "w", encoding="utf-8", newline=NEWLINE).write(
        "# Chinese in the sources that no one is shown as the app's own words: a pattern, a key read from a file, text" + NEWLINE +
        "# handed to Codex as part of a message. Kept by scripts/android-strings.py; read by PocketStringsCoverageTest." + NEWLINE +
        NEWLINE.join(escape(key) for key in sorted(hidden)) + NEWLINE)


def write(tag, entries):
    os.makedirs(CATALOGUES, exist_ok=True)
    rows = ["# Chinese as written in the sources, a tab, and how it reads in this language. See scripts/android-strings.py."]
    rows += [escape(key) + TAB + escape(entries[key]) for key in sorted(entries)]
    io.open(os.path.join(CATALOGUES, tag + ".tsv"), "w", encoding="utf-8", newline=NEWLINE).write(NEWLINE.join(rows) + NEWLINE)


def missing(tag):
    counts, _ = all_keys()
    have, skip = catalogue(tag), not_shown()
    return [key for key in sorted(counts, key=lambda k: (-counts[k], k)) if key not in have and key not in skip]


def main(argv):
    out = io.TextIOWrapper(sys.stdout.buffer, encoding="utf-8", newline=NEWLINE)
    command = argv[1] if len(argv) > 1 else "list"
    if command == "list":
        counts, where = all_keys()
        for key in sorted(counts, key=lambda k: (-counts[k], k)): out.write("%d%s%s%s%s%s" % (counts[key], TAB, where[key], TAB, escape(key), NEWLINE))
        out.write("# %d keys, %d uses%s" % (len(counts), sum(counts.values()), NEWLINE))
    elif command == "missing":
        for number, key in enumerate(missing(argv[2]), 1): out.write("%d|%s%s" % (number, escape(key), NEWLINE))
    elif command == "stale":
        counts, _ = all_keys()
        for key in sorted(catalogue(argv[2])):
            if key not in counts: out.write(escape(key) + NEWLINE)
    elif command == "prune":
        counts, _ = all_keys()
        entries, hidden = catalogue(argv[2]), not_shown()
        gone = [key for key in entries if key not in counts]
        for key in gone: del entries[key]
        write(argv[2], entries)
        write_not_shown({key for key in hidden if key in counts})
        out.write("%d dropped, %d in all, %d not shown%s" % (len(gone), len(entries), len({key for key in hidden if key in counts}), NEWLINE))
    elif command == "set":
        entries, hidden = catalogue(argv[2]), not_shown()
        for row in io.open(argv[3], encoding="utf-8").read().split(NEWLINE):
            row = row.rstrip(chr(13))
            if not row or row.startswith("#") or TAB not in row: continue
            key, value = (unescape(part) for part in row.split(TAB, 1))
            entries[key] = value; hidden.discard(key)
        write(argv[2], entries)
        write_not_shown(hidden)
        out.write("%d in all, %d not shown, %d still missing%s" % (len(entries), len(hidden), len(missing(argv[2])), NEWLINE))
    elif command == "merge":
        if len(argv) > 4:
            keys = {}
            for row in io.open(argv[4], encoding="utf-8").read().split(NEWLINE):
                if row.strip(): number, key = row.split("|", 1); keys[int(number)] = unescape(key)
        else: keys = dict(enumerate(missing(argv[2]), 1))
        entries, hidden, added = catalogue(argv[2]), not_shown(), 0
        for row in io.open(argv[3], encoding="utf-8").read().split(NEWLINE):
            row = row.rstrip(chr(13))
            if not row.strip() or row.startswith("#"): continue
            number, value = row.split("|", 1)
            key = keys[int(number)]
            if value.strip() == "#": hidden.add(key); entries.pop(key, None); continue
            value = unescape(value)
            holes = sorted(set(re.findall(r"\{\d+\}", key)))
            if sorted(set(re.findall(r"\{\d+\}", value))) != holes: sys.exit("line %s: %s does not carry %s" % (number, value, holes))
            if CJK.search(value): sys.exit("line %s still holds Chinese: %s" % (number, value))
            # The space around a fragment is the fragment's own; a full-width mark that ends one carries its space with it.
            lead = key[:len(key) - len(key.lstrip(" " + NEWLINE))]
            tail = key[len(key.rstrip(" " + NEWLINE)):]
            value = lead + value.strip(" " + NEWLINE) + tail
            if not tail and key[-1:] in "：，；、" and value[-1:] in ":,;": value += " "
            entries[key] = value; hidden.discard(key); added += 1
        write(argv[2], entries)
        write_not_shown(hidden)
        out.write("%d added, %d in all, %d not shown, %d still missing%s" % (added, len(entries), len(hidden), len(missing(argv[2])), NEWLINE))
    out.flush()


if __name__ == "__main__": main(sys.argv)
