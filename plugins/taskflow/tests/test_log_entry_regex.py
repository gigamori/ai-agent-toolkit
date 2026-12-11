#!/usr/bin/env python3
# /// script
# requires-python = ">=3.10"
# dependencies = ["pyyaml"]
# ///
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "scripts"))
import generate_kanban as gk  # noqa: E402

PASS = 0
FAIL = 0


def ok(msg: str) -> None:
    global PASS
    PASS += 1
    print(f"  PASS: {msg}")


def bad(msg: str) -> None:
    global FAIL
    FAIL += 1
    print(f"  FAIL: {msg}")


def check(cond: bool, msg: str) -> None:
    ok(msg) if cond else bad(msg)


CASES = [
    ("offset-aware timestamp (+HH:MM)",
     "- 2026-07-14T01:17:28+09:00 [s:bf72387a1c3d]: 起票",
     ("2026-07-14T01:17:28+09:00", "bf72387a1c3d")),
    ("offset-aware timestamp, negative offset",
     "- 2026-07-14T01:17:28-05:00 [s:bf72387a1c3d]: note",
     ("2026-07-14T01:17:28-05:00", "bf72387a1c3d")),
    ("offset-aware timestamp, Z (UTC)",
     "- 2026-07-14T01:17:28Z [s:bf72387a1c3d]: note",
     ("2026-07-14T01:17:28Z", "bf72387a1c3d")),
    ("12-char tail tag",
     "- 2026-08-25T10:30:00+09:00 [s:0058a66e62c5]: tail-12 tag",
     ("2026-08-25T10:30:00+09:00", "0058a66e62c5")),
]

REJECTED = [
    ("timestamp without offset",
     "- 2026-07-13T22:52:03 [s:2053faf1a0b2]: note"),
    ("bare date without time",
     "- 2026-07-13 [s:abcd1234ef56]: note"),
    ("8-char tag",
     "- 2026-07-13T22:52:03+09:00 [s:2053faf1]: note"),
    ("6-char tag",
     "- 2026-07-13T22:52:03+09:00 [s:2053fa]: note"),
    ("13-char tag",
     "- 2026-07-13T22:52:03+09:00 [s:2053faf1a0b2c]: note"),
    ("upper-case hex tag",
     "- 2026-07-13T22:52:03+09:00 [s:2053FAF1A0B2]: note"),
    ("transition line without a tag",
     "- 2026-07-13: started → 1_in_progress"),
]


def test_formats_match() -> None:
    for label, line, expected in CASES:
        m = gk.LOG_ENTRY_RE.search(line)
        check(m is not None, f"{label}: matches")
        if m is not None and expected is not None:
            check(m.group(1) == expected[0], f"{label}: timestamp group == {expected[0]!r}")
            check(m.group(2) == expected[1], f"{label}: sid group == {expected[1]!r}")


def test_formats_rejected() -> None:
    for label, line in REJECTED:
        check(gk.LOG_ENTRY_RE.search(line) is None, f"{label}: does not match")


def test_extract_sessions_mixed_log() -> None:
    content = (
        "<!-- @log:begin -->\n"
        "- 2026-07-13T13:45:45 [s:907c0329]: 8-char tag, no offset\n"
        "- 2026-07-13: started → 1_in_progress\n"
        "- 2026-07-13T22:52:03+09:00 [s:2053faf1]: 8-char tag\n"
        "- 2026-07-14T01:17:28+09:00 [s:bf72387a1c3d]: current format\n"
        "- 2026-07-14T02:00:00Z [s:0058a66e62c5]: current format, UTC\n"
        "<!-- @log:end -->\n"
    )
    refs = gk.extract_sessions(content)
    sids = [r.short_id for r in refs]
    check(sids == ["bf72387a1c3d", "0058a66e62c5"],
          f"extract_sessions returns only current-format entries, got {sids}")


def main() -> int:
    test_formats_match()
    test_formats_rejected()
    test_extract_sessions_mixed_log()

    print()
    if FAIL == 0:
        print(f"All {PASS} checks passed.")
        return 0
    print(f"{FAIL} failed, {PASS} passed.")
    return 1


if __name__ == "__main__":
    sys.exit(main())
