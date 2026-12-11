#!/usr/bin/env python3
# /// script
# requires-python = ">=3.10"
# dependencies = ["pyyaml"]
# ///
from __future__ import annotations

import json
import re
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "hooks"))
sys.path.insert(0, str(HERE.parent / "scripts"))
import log_region  # noqa: E402
import note_links as nl  # noqa: E402
import session_progress_capture as spc  # noqa: E402
import audit_progress as ap  # noqa: E402
import generate_kanban as gk  # noqa: E402
import migrate_sid_tags as mig  # noqa: E402

PASS = 0
FAIL = 0

SID = "aaaaaaaaaaaa"
TS = "2026-12-11T19:00:00+09:00"
NOTE = "appended by the writer"
B = "<!-- @log:begin -->"
E = "<!-- @log:end -->"
HEAD = "---\npriority: MID\ncreated: 2026-12-11\nupdated: 2026-12-11\n---\n\n# fixture\n\n"
FIRST = f"- 2026-12-11T10:00:00+09:00 [s:{SID}]: first entry\n"
SECOND = f"- 2026-12-11T10:05:00+09:00 [s:{SID}]: second entry\n"
ENTRY = re.compile(
    r"-\s+(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:Z|[+-]\d{2}:\d{2}))\s+\[s:([0-9a-f]{12})\]:\s*(.+)"
)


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


def write(d: Path, name: str, text: str) -> Path:
    p = d / name
    p.write_text(text, encoding="utf-8", newline="")
    return p


def entries_in_file(text: str) -> int:
    return sum(1 for line in text.splitlines() if ENTRY.search(line))


def entries_read(text: str) -> int:
    return len(ENTRY.findall(log_region.log_text(text)))


QUOTED_PROSE = HEAD + f"The writer inserts before `{E}` in the file.\n\n{B}\n{FIRST}{E}\n"
QUOTED_ENTRY = (
    HEAD + f"{B}\n"
    + f"- 2026-12-11T10:00:00+09:00 [s:{SID}]: said {E} inline\n"
    + SECOND + f"{E}\n"
)
PLAIN = HEAD + f"{B}\n{FIRST}{E}\n"
TWO_PAIRS = HEAD + f"{B}\n{E}\n\n{B}\n{FIRST}{E}\n"


def test_shared_cases() -> None:
    print("--- cases shared with the TypeScript re-implementation ---")
    cases = json.loads((HERE / "fixtures" / "log-region-cases.json").read_text(encoding="utf-8"))
    for c in cases:
        check(log_region.bodies(c["text"]) == c["bodies"], f"{c['name']}: bodies")
        check((log_region.sole_region(c["text"]) is not None) == c["sole"],
              f"{c['name']}: sole region is {c['sole']}")


def test_append_quoted_prose(d: Path) -> None:
    print("--- append: prose quotes the end marker before the block ---")
    p = write(d, "p.md", QUOTED_PROSE)
    rc = spc.append_auto_binding(str(p), SID, TS, note=NOTE)
    out = p.read_text(encoding="utf-8")
    check(rc is True, "returns True")
    check(f"inserts before `{E}` in the file." in out, "the quoting sentence is intact")
    check(entries_in_file(out) == 2 and entries_read(out) == 2,
          f"both entries are inside the block (file {entries_in_file(out)}, read {entries_read(out)})")
    check(out.endswith(f"[s:{SID}]: {NOTE}\n{E}\n"), "the new line sits right before the real end marker")
    check(spc.append_auto_binding(str(p), SID, TS, note=NOTE) is True and out == p.read_text(encoding="utf-8"),
          "re-applying the same note is a no-op")


def test_append_quoted_entry(d: Path) -> None:
    print("--- append: a log entry quotes the end marker ---")
    p = write(d, "l.md", QUOTED_ENTRY)
    rc = spc.append_auto_binding(str(p), SID, TS, note=NOTE)
    out = p.read_text(encoding="utf-8")
    check(rc is True, "returns True")
    check(f"said {E} inline\n" in out, "the quoting entry is intact on one line")
    check(entries_in_file(out) == 3 and entries_read(out) == 3,
          f"all entries are inside the block (file {entries_in_file(out)}, read {entries_read(out)})")
    check(out.endswith(f"[s:{SID}]: {NOTE}\n{E}\n"), "the new line sits right before the real end marker")


def test_append_plain(d: Path) -> None:
    print("--- append: no quoting is unchanged ---")
    p = write(d, "c.md", PLAIN)
    rc = spc.append_auto_binding(str(p), SID, TS, note=NOTE)
    out = p.read_text(encoding="utf-8")
    check(rc is True, "returns True")
    check(out == PLAIN[:-len(E) - 1] + f"- {TS} [s:{SID}]: {NOTE}\n{E}\n",
          "the new line is the only change, placed before the end marker")


def test_append_two_pairs(d: Path) -> None:
    print("--- append: two real blocks is ambiguous ---")
    p = write(d, "two.md", TWO_PAIRS)
    rc = spc.append_auto_binding(str(p), SID, TS, note=NOTE)
    check(rc is False, "returns False")
    check(p.read_text(encoding="utf-8") == TWO_PAIRS, "the file is not touched")
    already = TWO_PAIRS.replace(FIRST, f"- 2026-12-11T10:00:00+09:00 [s:{SID}]: {NOTE}\n")
    p2 = write(d, "two-done.md", already)
    check(spc.append_auto_binding(str(p2), SID, TS, note=NOTE) is True,
          "a note already recorded in either block is still reported as present")


def test_append_inline_only(d: Path) -> None:
    print("--- append: markers only quoted inline -> a block is generated ---")
    text = HEAD + f"The block is written between `{B}` and `{E}`.\n"
    p = write(d, "inline.md", text)
    rc = spc.append_auto_binding(str(p), SID, TS, note=NOTE)
    out = p.read_text(encoding="utf-8")
    check(rc is True, "returns True")
    check(out.startswith(text), "the quoting sentence is intact and first")
    check(entries_read(out) == 1, f"the entry is readable from the generated block ({entries_read(out)})")
    check(len(log_region.regions(out)) == 1, "exactly one block exists")


def test_append_begin_only_with_quoted_end(d: Path) -> None:
    print("--- append: begin line, end only quoted -> end marker repaired ---")
    text = HEAD + f"Quoting `{E}` here.\n\n{B}\n{FIRST}"
    p = write(d, "repair.md", text)
    rc = spc.append_auto_binding(str(p), SID, TS, note=NOTE)
    out = p.read_text(encoding="utf-8")
    check(rc is True, "returns True")
    check(f"Quoting `{E}` here." in out, "the quoting sentence is intact")
    check(len(log_region.regions(out)) == 1 and entries_read(out) == 2,
          f"one repaired block holds both entries ({entries_read(out)})")


def test_append_lone_end(d: Path) -> None:
    print("--- append: an end line without a begin line is not guessed ---")
    text = HEAD + f"{FIRST}{E}\n"
    p = write(d, "lone-end.md", text)
    check(spc.append_auto_binding(str(p), SID, TS, note=NOTE) is False, "returns False")
    check(p.read_text(encoding="utf-8") == text, "the file is not touched")


def test_read_helpers(d: Path) -> None:
    print("--- spc readers see only the real block ---")
    p = write(d, "read.md", QUOTED_ENTRY)
    check(spc.count_sid_lines(str(p), SID) == 2, "count_sid_lines counts both entries")
    check(spc.log_block_has_note(str(p), SID, "second entry"), "log_block_has_note finds an entry after the quote")
    p2 = write(d, "read-p.md", QUOTED_PROSE)
    check(spc.log_block_has_sid(str(p2), SID), "log_block_has_sid sees the entry of the real block")
    check(spc._NEXT_STEPS_SECTION_RE.search(
        "## Next Steps\n- a\n" + f"{B} quoted at line start\n- b\n{B}\n- log\n{E}\n").group(1)
        == f"\n- a\n{B} quoted at line start\n- b\n",
        "Next Steps ends at the begin marker line, not at a line that only starts with it")


def test_note_links(d: Path) -> None:
    print("--- note_links anchors on the real end marker ---")
    notes = d / "project-notes" / "specs"
    notes.mkdir(parents=True)
    (notes / "foo.md").write_text("# foo\n", encoding="utf-8")
    rel = "project-notes/specs/foo.md"
    p = write(d, "n.md", QUOTED_PROSE)
    check(nl.append_note_link(str(p), rel) is True, "link appended")
    out = p.read_text(encoding="utf-8")
    check(out.index(nl.NOTES_BEGIN) > out.rindex(E), "the @notes block follows the real end marker")
    check(f"inserts before `{E}` in the file." in out, "the quoting sentence is intact")
    p2 = write(d, "n2.md", TWO_PAIRS)
    check(nl.append_note_link(str(p2), rel) is False, "two blocks: no link is written")
    check(p2.read_text(encoding="utf-8") == TWO_PAIRS, "two blocks: the file is not touched")


def test_kanban_and_audit() -> None:
    print("--- generate_kanban / audit_progress readers ---")
    for name, text, n in (("prose quote", QUOTED_PROSE, 1), ("entry quote", QUOTED_ENTRY, 2),
                          ("plain", PLAIN, 1), ("two blocks", TWO_PAIRS, 1)):
        refs = gk.extract_sessions(text)
        check(len(refs) == n, f"extract_sessions {name}: {len(refs)} of {n}")
    refs = gk.extract_sessions(TWO_PAIRS.replace(f"{B}\n{E}\n", f"{B}\n{SECOND}{E}\n"))
    check([r.summary for r in refs] == ["second entry", "first entry"], "two blocks are read as a union, in file order")
    fallback = HEAD + f"Quoting `{E}`.\n{B}\n{FIRST}\n{nl.NOTES_BEGIN}\n- x\n{nl.NOTES_END}\n"
    check(len(gk.extract_sessions(fallback)) == 1, "a missing end marker still falls back to the begin..notes span")
    check(ap.extract_last_session_id(QUOTED_ENTRY) == SID, "audit: last session id read across the quote")
    check(ap.extract_last_session_id(HEAD) is None, "audit: no block, no id")


def test_migrate_spans() -> None:
    print("--- migrate_sid_tags spans ---")
    spans = mig.log_region_spans(QUOTED_PROSE)
    check(len(spans) == 1 and QUOTED_PROSE[spans[0][0]:spans[0][1]].startswith(B)
          and QUOTED_PROSE[spans[0][0]:spans[0][1]].endswith(E), "one span, begin line through end marker")
    check(len(mig.log_region_spans(TWO_PAIRS)) == 2, "two blocks give two spans")
    check(mig.log_region_spans(HEAD) == [], "no block gives no span")


def main() -> int:
    test_shared_cases()
    with tempfile.TemporaryDirectory() as t:
        d = Path(t)
        test_append_quoted_prose(d)
        test_append_quoted_entry(d)
        test_append_plain(d)
        test_append_two_pairs(d)
        test_append_inline_only(d)
        test_append_begin_only_with_quoted_end(d)
        test_append_lone_end(d)
        test_read_helpers(d)
        test_note_links(d)
    test_kanban_and_audit()
    test_migrate_spans()

    print()
    if FAIL == 0:
        print(f"All {PASS} checks passed.")
        return 0
    print(f"{FAIL} failed, {PASS} passed.")
    return 1


if __name__ == "__main__":
    sys.exit(main())
