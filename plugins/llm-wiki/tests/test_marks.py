import ast
import datetime

import pytest

from llmwiki import cli

_TODAY = datetime.date(2026, 11, 17)

_READER_LINE = (
    "[wiki-marks] A line in a wiki page may start with a mark from a fixed set: "
    "[不採用] = an alternative that was not adopted, listed under the decision "
    "it lost to; [置換済み YYYY-MM-DD] = replaced on that date and no longer "
    "current; [実施 YYYY-MM-DD] = an event in the subject on that date (a measure "
    "carried out, a release, a decision taken \u2014 for a decision, the date it "
    "was decided, not that it is in effect); [確認 YYYY-MM-DD <target>] = a "
    "finding verified on that date against that target (a version or commit, or "
    "版不明 when the source names none). Never present a [不採用] or [置換済み] line "
    "as current, and give the date when you rely on a dated line."
)

_ACCEPTED = [
    "- [実施 2026-04-01] A 案を採る\n  - [不採用] B 案\n",
    "- [実施 2026-04-01] v2.3 をリリース\n",
    "- [確認 2026-11-17 llm-wiki 266fff3] search は 3 行まで表示する\n",
    "- [置換済み 2026-11-17] [実施 2026-04-01] 上限 10 秒\n",
    "- [置換済み 2026-11-17] 旧い記述\n",
    "1. [確認 2026-11-01 Claude Code 2.1.319] 確かめた内容\n",
    "1. [実施 2026-04-01] A 案を採る\n   - [不採用] B 案\n",
    "- 印の `[不採用]` は採用しなかった案を表す\n",
    "# Title\n\n```\n- [実施 2026/04/01] x\n```\n",
    "---\ntags: [実施 2026/04/01]\n---\n# Title\n",
    "- [ ] task\n",
    "- [x] done\n",
    "[link](https://example.com)\n",
    "[[page]]\n",
    "[^1]: footnote\n",
]

_BLOCKING = [
    ("- [実施 2026/04/01] x", "date"),
    ("- [実施 2026-02-30] x", "date"),
    ("- [実施] x", "date"),
    ("- [確認 2026-11-17] x", "target"),
    ("- [不採用 2026-11-17] x", "date"),
    ("- [実施 2026-04-01] [不採用] x", "order"),
    ("- [実施 2026-04-01] [置換済み 2026-05-01] x", "order"),
    ("- [確認] ボタンを押す", "date"),
]

_REPORT_ONLY = [
    ("- x は [不採用] とした", "position"),
    ("## [不採用] B 案", "heading"),
    ("## [実施 2026/04/01] x", "heading"),
    ("| [実施 2026-04-01] | x |", "table"),
    ("- [保留] x", "unknown"),
    ("- [実施済み 2026-04-01] x", "unknown"),
    ("- [決定 2026-11-12] x", "unknown"),
    ("- [実施 2026-11-19] x", "future"),
    ("- [不採用] x", "placement"),
]


def _page(body):
    return "# Title\n\n" + body + "\n"


@pytest.mark.parametrize("text", _ACCEPTED)
def test_mark_check_accepts_the_closed_set_at_the_head_of_a_line(text):
    import llmwiki.core.marks as marks

    found = marks.check(text, today=_TODAY)
    assert found == [], (
        f"a well-formed mark, or text that only looks like one, must pass: {text!r}")


@pytest.mark.parametrize("body,reason", _BLOCKING)
def test_mark_check_blocks_an_unreadable_mark_at_the_head_of_a_line(body, reason):
    import llmwiki.core.marks as marks

    found = marks.check(_page(body), today=_TODAY)
    why = ("a mark at the head of a line whose date, target or order cannot be "
           "read would be unreadable to the code that builds the chronology")
    assert len(found) == 1, f"{body!r} must give exactly one violation: {why}"
    violation = found[0]
    assert violation.line == 3, f"{body!r} sits on line 3: {why}"
    assert violation.reason.startswith(reason), (
        f"{body!r} must be reported as {reason!r}, got {violation.reason!r}: {why}")
    assert violation.blocking, f"{body!r} must block the write: {why}"


@pytest.mark.parametrize("body,reason", _REPORT_ONLY)
def test_mark_check_reports_a_readable_but_misplaced_or_unknown_mark_without_blocking(
        body, reason):
    import llmwiki.core.marks as marks

    found = marks.check(_page(body), today=_TODAY)
    why = ("a mark a reader can still read is reported by lint and must not "
           "roll back a whole ingest")
    assert len(found) == 1, f"{body!r} must give exactly one violation: {why}"
    violation = found[0]
    assert violation.line == 3, f"{body!r} sits on line 3: {why}"
    assert violation.reason.startswith(reason), (
        f"{body!r} must be reported as {reason!r}, got {violation.reason!r}: {why}")
    assert not violation.blocking, f"{body!r} must not block the write: {why}"


def _lint_wiki(tmp_path):
    root = tmp_path / "wiki-root"
    (root / "wiki" / "derived").mkdir(parents=True)
    (root / ".llmwiki").write_text("version: 1\nschema: SCHEMA.md\n",
                                   encoding="utf-8")
    (root / "SCHEMA.md").write_text("# SCHEMA\n", encoding="utf-8")
    (root / "index.md").write_text("# Index\n", encoding="utf-8")
    (root / "log.md").write_text("# Log\n", encoding="utf-8")
    pages = {
        "wiki/derived/good.md":
            "# Good\n\n- [実施 2026-04-01] A 案を採る\n  - [不採用] B 案\n",
        "wiki/bad.md": "# Bad\n\n- [実施 2026/04/01] x\n",
        "wiki/derived/orphan.md": "# Orphan\n\n- [不採用] 単独の案\n",
    }
    for rel, text in pages.items():
        (root / rel).write_text(text, encoding="utf-8")
    return root


def test_lint_reports_mark_format_and_placement_on_every_page(tmp_path, capsys):
    root = _lint_wiki(tmp_path)
    capsys.readouterr()
    rc = cli.main(["lint", str(root)])
    out = capsys.readouterr().out
    assert rc == 0, "lint reports findings and does not fail on them"
    lines = [line for line in out.splitlines() if line.startswith("mark-format:")]
    assert len(lines) == 1, "the lint output must carry exactly one mark-format line"
    findings = ast.literal_eval(lines[0][len("mark-format:"):].strip())
    assert [f[1] for f in findings if f[0].endswith("wiki/bad.md")] == [3], (
        "the unreadable date on line 3 of the document page must be reported")
    assert any(f[0].endswith("wiki/derived/orphan.md")
               and f[2].startswith("placement") for f in findings), (
        "a rejected-alternative mark with no decision above it must be reported "
        "as misplaced")
    assert not any(f[0].endswith("good.md") for f in findings), (
        "a page whose marks are well formed and well placed must not be reported")


def test_reader_line_is_the_text_the_hook_injects():
    import llmwiki.core.marks as marks

    assert marks.READER_LINE.startswith("[wiki-marks] "), (
        "the injected explanation is tagged so a reader can find it")
    assert "\n" not in marks.READER_LINE, (
        "the explanation is injected as exactly one line")
    assert marks.READER_LINE == _READER_LINE, (
        "the checker and the hook must share one explanation text")
