"""history — the dated lines of a wiki page that an update must keep (stdlib only).

A bullet line that starts with a date records something that happened in the
subject on that date:

    - 2026-04-01: A was merged

An update rewrites a page's present-tense statements and adds new dated lines, but
keeps every dated line the page already has. `apply-finish` and `ingest-apply` call
`first_violation` before they write, and reject the write when a dated line of an
existing page is missing from the text that would replace it.

I/O contract:
    dated_lines(text) -> list[str]
      text : the full text of one page (frontmatter and fenced code are skipped).
      out  : each line that starts with `- YYYY-MM-DD` (bullet `-`, `*` or `+`,
             optional indent; any character but a digit may follow the date),
             in page order, with surrounding whitespace removed
             and every run of whitespace collapsed to one space.
    dropped(old, new) -> list[tuple[int, str]]
      out  : (1-based line number in `old`, normalized line) for each dated line of
             `old` that `new` does not hold. Repeats count: a line that appears
             twice in `old` needs two copies in `new`.
    first_violation(wiki_root, pages) -> str | None
      pages: iterable of (rel_path, new_text), one per page about to be written.
             Only an existing `.md` file under `<wiki_root>/wiki/` is compared; any
             other target is the write gate's to judge and is never read here. Each
             pair is compared with the file on disk on its own.
      out  : None, or `<rel_path>:<line> dated line dropped: <line>` for the first
             dropped line, followed by ` (+N more)` when there are others.
"""

from __future__ import annotations

import re
from collections import Counter
from pathlib import Path

_DATED_RE = re.compile(r"^[ \t]*[-*+][ \t]+\d{4}-\d{2}-\d{2}(?!\d)")
_FENCE_OPEN_RE = re.compile(r"^[ \t]*(`{3,}|~{3,})(.*)$")
_SHOWN = 80


def _body_start(lines: "list[str]") -> int:
    if lines and lines[0].strip() == "---":
        for j in range(1, len(lines)):
            if lines[j].strip() == "---":
                return j + 1
    return 0


def _scan(text: str) -> "list[tuple[int, str]]":
    lines = re.split(r"\r\n|\n|\r", text.lstrip("\ufeff"))
    found: "list[tuple[int, str]]" = []
    fence = None
    for j in range(_body_start(lines), len(lines)):
        raw = lines[j]
        if fence is not None:
            closer = _FENCE_OPEN_RE.match(raw)
            if (closer and closer.group(1)[0] == fence[0]
                    and len(closer.group(1)) >= fence[1]
                    and closer.group(2).strip() == ""):
                fence = None
            continue
        opener = _FENCE_OPEN_RE.match(raw)
        if opener and not (opener.group(1)[0] == "`" and "`" in opener.group(2)):
            fence = (opener.group(1)[0], len(opener.group(1)))
            continue
        if _DATED_RE.match(raw):
            found.append((j + 1, " ".join(raw.split())))
    return found


def dated_lines(text: str) -> "list[str]":
    return [line for _, line in _scan(text)]


def dropped(old: str, new: str) -> "list[tuple[int, str]]":
    remaining = Counter(dated_lines(new))
    lost: "list[tuple[int, str]]" = []
    for number, line in _scan(old):
        if remaining[line] > 0:
            remaining[line] -= 1
        else:
            lost.append((number, line))
    return lost


def _existing_page(wiki_root: "str | Path", rel_path: str) -> "str | None":
    root = Path(wiki_root)
    try:
        path = (root / rel_path).resolve()
        if (not path.is_relative_to((root / "wiki").resolve())
                or path.suffix != ".md" or not path.is_file()):
            return None
        return path.read_text(encoding="utf-8", errors="replace")
    except (OSError, ValueError):
        return None


def first_violation(wiki_root: "str | Path", pages) -> "str | None":
    lost: "list[tuple[str, int, str]]" = []
    for rel_path, text in pages:
        if not (isinstance(rel_path, str) and isinstance(text, str)):
            continue
        rel_path = rel_path.replace("\\", "/")
        old = _existing_page(wiki_root, rel_path)
        if old is not None:
            lost.extend((rel_path, number, line) for number, line in dropped(old, text))
    if not lost:
        return None
    rel_path, number, line = lost[0]
    more = f" (+{len(lost) - 1} more)" if len(lost) > 1 else ""
    return f"{rel_path}:{number} dated line dropped: {line[:_SHOWN]}{more}"
