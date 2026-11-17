"""marks — the closed set of item marks and their format check (stdlib only).

A line of a wiki page may start with a mark that says what the line is:

    [不採用]                        an alternative that was not adopted
    [置換済み YYYY-MM-DD]           replaced on that date, no longer current
    [実施 YYYY-MM-DD]               an event in the subject on that date
    [確認 YYYY-MM-DD <target>]      a finding verified on that date against <target>

`TOKENS` is the one definition of the set; `READER_LINE` is the one-line
explanation the hook injects every turn (hooks/wiki_marker_inject.py takes it
from here, so the set and its explanation cannot drift apart).

I/O contract:
    check(text, *, today=None) -> list[Violation]
      text : the full text of one page (frontmatter and fenced code are skipped,
             inline code is ignored).
      today: the day a date is compared with for `future`; None means the later
             of the local date and the UTC date.
      out  : Violation(line, reason, blocking), ordered by line (1-based). `reason`
             starts with one of these words:
               blocking (a mark at the head of a line's content whose grammar
               cannot be read):  date | target | order
               report only (the mark is readable but misplaced or unknown):
               position | heading | table | unknown | future | placement
             `blocking` is true only for the first group. Callers reject a
             write on a blocking violation (apply-finish / ingest-apply, projection
             origins only) and report every violation through `lint`.

A "bracket of the four words" is `[` + one of the four words + (`]` or a space);
`[実施済み 2026-04-01]` is therefore not one (a word outside the set).
"""

from __future__ import annotations

import datetime
import re
from dataclasses import dataclass

TOKENS = (
    "[不採用]",
    "[置換済み YYYY-MM-DD]",
    "[実施 YYYY-MM-DD]",
    "[確認 YYYY-MM-DD <target>]",
)

READER_LINE = (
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

_TARGET_MAX = 80

_REPLACED = "置換済み"
_REJECTED = "不採用"
_DONE = "実施"
_VERIFIED = "確認"

_OPEN_RE = re.compile(r"\[(不採用|置換済み|実施|確認)(?=[\] ])")
_MID_RE = re.compile(r"(?<!\[)\[(?:不採用|置換済み|実施|確認)(?=[\] ])")
_DATE_RE = re.compile(r" (\d{4}-\d{2}-\d{2})(?!\d)")
_LEAD_RE = re.compile(r"^(?P<indent>[ \t]*)(?:(?:[-*+]|\d+\.)[ \t]+)?")
_LIST_RE = re.compile(r"^[ \t]*(?:[-*+]|\d+\.)[ \t]+")
_HEADING_RE = re.compile(r"^ {0,3}#{1,6}(?:[ \t]|$)")
_FENCE_OPEN_RE = re.compile(r"^[ \t]*(`{3,}|~{3,})(.*)$")
_CODE_SPAN_RE = re.compile(r"(?<!`)(`+)(?!`)(.+?)(?<!`)\1(?!`)")
_BRACKET_RE = re.compile(r"\[([^\[\]]*)\]")
_CJK_RE = re.compile(
    "[\u3005\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\uff66-\uff9f]")
_ANY_DATE_RE = re.compile(r"\d{4}[-/]\d{1,2}[-/]\d{1,2}")


@dataclass(frozen=True)
class Violation:
    line: int
    reason: str
    blocking: bool


def _today() -> datetime.date:
    return max(datetime.date.today(),
               datetime.datetime.now(datetime.timezone.utc).date())


def _body_start(lines: "list[str]") -> int:
    if lines and lines[0].strip() == "---":
        for j in range(1, len(lines)):
            if lines[j].strip() == "---":
                return j + 1
    return 0


def _mask_code_spans(line: str) -> str:
    return _CODE_SPAN_RE.sub(lambda m: "\x00" * len(m.group(0)), line)


def _indent_width(indent: str) -> int:
    return len(indent.expandtabs(4))


def _parse_head(content: str):
    """Parse the chain of marks at the head of `content`.

    Returns (words, dates, problem, end): the mark words in order, the valid
    dated marks as (word, date), the first grammar problem as (reason, detail) or
    None, and the index just past the chain.
    """
    words: "list[str]" = []
    dated: "list[tuple[str, datetime.date]]" = []
    problem = None
    pos = 0
    while True:
        m = _OPEN_RE.match(content, pos)
        if m is None:
            break
        word = m.group(1)
        close = content.find("]", m.end())
        inner = content[m.end():close] if close != -1 else content[m.end():]
        found = None
        parsed_date = None
        if word == _REJECTED:
            if close == -1 or inner != "":
                found = ("date", "[不採用] takes no date and no text")
        elif close == -1:
            found = ("date", f"[{word} is missing its closing bracket")
        else:
            dm = _DATE_RE.match(inner)
            if dm is None:
                found = ("date", f"[{word}] needs ' YYYY-MM-DD' after the word"
                         if inner == "" else
                         f"[{word}] date must be YYYY-MM-DD")
            else:
                try:
                    parsed_date = datetime.date.fromisoformat(dm.group(1))
                except ValueError:
                    found = ("date", f"{dm.group(1)} is not a calendar date")
                rest = inner[dm.end():]
                if found is None:
                    if word == _VERIFIED:
                        if rest == "":
                            found = ("target", "[確認 …] needs a target after the date")
                        elif not rest.startswith(" "):
                            found = ("date", f"[{word}] date must be YYYY-MM-DD")
                        else:
                            target = rest[1:]
                            if (not target.strip() or len(target) > _TARGET_MAX
                                    or "[" in target):
                                found = ("target",
                                         "[確認 …] target must be 1-80 characters "
                                         "without brackets and not blank")
                    elif rest != "":
                        found = ("date", f"[{word}] takes only a date")
        if found is None:
            if word == _REPLACED:
                if words:
                    found = ("order", "[置換済み …] must come first")
            elif any(w != _REPLACED for w in words):
                found = ("order", f"[{word}] after another [不採用]/[実施]/[確認] mark")
        if found is not None and problem is None:
            problem = found
        words.append(word)
        if found is None and parsed_date is not None:
            dated.append((word, parsed_date))
        end = (close if close != -1 else len(content) - 1) + 1
        pos = end
        if content[pos:pos + 1] == " " and _OPEN_RE.match(content, pos + 1):
            pos += 1
            continue
        break
    return words, dated, problem, pos


def check(text: str, *, today: "datetime.date | None" = None) -> "list[Violation]":
    if today is None:
        today = _today()
    lines = re.split(r"\r\n|\n|\r", text.lstrip("\ufeff"))
    start = _body_start(lines)
    found: "list[Violation]" = []
    fence = None
    stack: "list[tuple[int, bool]]" = []
    for j in range(start, len(lines)):
        number = j + 1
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
        if not raw.strip():
            continue
        line = _mask_code_spans(raw)

        if _HEADING_RE.match(line):
            stack.clear()
            if _MID_RE.search(line):
                found.append(Violation(
                    number, "heading: a mark does not belong in a heading line",
                    False))
            continue
        if line.lstrip().startswith("|"):
            stack.clear()
            if _MID_RE.search(line):
                found.append(Violation(
                    number, "table: a mark does not belong in a table row", False))
            continue

        lead = _LEAD_RE.match(line)
        indent = _indent_width(lead.group("indent"))
        is_item = _LIST_RE.match(line) is not None
        content = line[lead.end():]

        words, dated, problem, end = _parse_head(content)
        if problem is not None:
            found.append(Violation(number, f"{problem[0]}: {problem[1]}", True))
        elif words:
            for word, day in dated:
                if day > today:
                    found.append(Violation(
                        number,
                        f"future: [{word} {day.isoformat()}] is after "
                        f"{today.isoformat()}", False))
        else:
            um = _BRACKET_RE.match(content)
            if (um and not content.startswith("[^")
                    and content[um.end():um.end() + 1] not in ("(", "[", ":")):
                inner = um.group(1)
                if (inner not in ("", " ", "x", "X") and not inner.isdigit()
                        and (_CJK_RE.match(inner) or _ANY_DATE_RE.search(inner))):
                    found.append(Violation(
                        number,
                        f"unknown: [{inner}] is not in the closed set of marks",
                        False))

        tail = content[end:] if words else content
        if _MID_RE.search(tail):
            found.append(Violation(
                number,
                "position: a mark belongs at the head of the line's content",
                False))

        if is_item:
            while stack and stack[-1][0] >= indent:
                stack.pop()
        elif indent == 0:
            stack.clear()
        if problem is None and _REJECTED in words:
            parent_done = next(
                (done for ind, done in reversed(stack) if ind < indent), False)
            if not parent_done:
                found.append(Violation(
                    number, "placement: [不採用] not under a [実施] line", False))
        if is_item:
            stack.append((indent, _DONE in words))
    found.sort(key=lambda v: v.line)
    return found
