import os
import re

import pytest

_PKG_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
_AGENTS_DIR = os.path.join(_PKG_ROOT, "agents")


def _load_agent_md(name):
    path = os.path.join(_AGENTS_DIR, name)
    with open(path, encoding="utf-8") as f:
        text = f.read()
    m = re.match(r"^---\r?\n(.*?)\r?\n---\r?\n(.*)$", text, re.DOTALL)
    assert m, f"{name}: missing frontmatter block"
    return m.group(1), m.group(2)


def _tools(frontmatter, name):
    for line in frontmatter.splitlines():
        if line.startswith("tools:"):
            return [t.strip() for t in line[len("tools:"):].split(",")]
    pytest.fail(f"{name}: no tools: line in frontmatter")


@pytest.mark.parametrize(
    "agent_md",
    ["wiki-ingest-apply.md", "wiki-lint.md", "wiki-ingest-extract.md"],
)
def test_frontmatter_tools_is_read_only(agent_md):
    frontmatter, _ = _load_agent_md(agent_md)
    tools = _tools(frontmatter, agent_md)
    assert "Bash" not in tools, f"{agent_md}: tools must not include Bash"
    assert tools == ["Read"], (
        f"{agent_md}: tools must be exactly ['Read'], got {tools}"
    )


@pytest.mark.parametrize("agent_md", ["wiki-ingest-apply.md", "wiki-lint.md"])
def test_body_has_no_bash_fence(agent_md):
    _, body = _load_agent_md(agent_md)
    assert "```bash" not in body, (
        f"{agent_md}: body must not contain a ```bash fence "
        "(verb execution belongs to the orchestrator command)"
    )


_REPLACED_FACETS = ("work performed", "outstanding items", "current state",
                    "objective", "intent changes")
_FLOOR_SURFACES = (
    ("templates", "SCHEMA.md"),
    ("agents", "wiki-ingest-extract.md"),
    ("agents", "wiki-lint.md"),
    ("llmwiki", "ingest", "transcript_floor.py"),
)
_CLOSED_MARK_WORDS = ("不採用", "置換済み", "実施", "確認")


def _read(*parts):
    with open(os.path.join(_PKG_ROOT, *parts), encoding="utf-8") as f:
        return f.read()


def _flat(text):
    return " ".join(text.split())


def _unmet(*checks):
    return [label for label, holds in checks if not holds]


def _section(body, heading_pattern):
    m = re.search(heading_pattern + r".*?(?=^## |\Z)", body,
                  re.DOTALL | re.MULTILINE)
    return _flat(m.group(0)) if m else ""


def _transcript_profile(template):
    m = re.match(r"^---\n(.*?)\n---\n", template, re.DOTALL)
    assert m, "templates/SCHEMA.md must open with a frontmatter block"
    lines = m.group(1).split("\n")
    start = next(i for i, line in enumerate(lines)
                 if line.startswith("  transcript:"))
    preserve = next(line for line in lines[start + 1:]
                    if line.lstrip().startswith("preserve:"))
    return lines[start], preserve


def test_transcript_distillation_is_plugin_owned_and_names_the_facets_it_replaces():
    entry, preserve = _transcript_profile(_read("templates", "SCHEMA.md"))
    _, body = _load_agent_md("wiki-ingest-extract.md")
    unmet = _unmet(
        *((f"the template preserve list drops `{facet}`", facet not in preserve)
          for facet in _REPLACED_FACETS),
        ("Stage1 says its rules replace the wiki entry",
         "These rules replace the wiki SCHEMA.md" in _flat(body)),
        *((f"Stage1 names `{facet}` in backticks", f"`{facet}`" in body)
          for facet in (*_REPLACED_FACETS, "artifacts", "corrections")),
        ("the template entry points at the Stage1 rules",
         "agents/wiki-ingest-extract.md" in entry),
    )
    assert not unmet, (
        "an older wiki SCHEMA.md still lists these facets, so Stage1 must name "
        f"each one as not applied; unmet: {unmet}")


def test_floor_surfaces_no_longer_demote_to_outstanding_items():
    demotion = re.compile(r'"intent changes"\s+or\s+"outstanding items"')
    texts = {"/".join(parts): _read(*parts) for parts in _FLOOR_SURFACES}
    unmet = _unmet(
        *((f"{name} no longer demotes to outstanding items",
           not demotion.search(text)) for name, text in texts.items()),
        *((f"{name} names the rejected-alternative mark", "[不採用]" in text)
          for name, text in texts.items()),
        ("the lint agent sends the reader to the raw transcript",
         "check the approval in the raw transcript"
         in _flat(texts["agents/wiki-lint.md"])),
    )
    assert not unmet, (
        "a distilled page does not quote the approval, so lint must send the "
        "reader to the raw transcript rather than tell them to drop the "
        f"decision; unmet: {unmet}")


def test_stage1_contract_sets_no_page_quota_and_carries_preview_fields():
    _, body = _load_agent_md("wiki-ingest-extract.md")
    m = re.search(r"^- `touched`.*?(?=^- `)", body, re.DOTALL | re.MULTILINE)
    touched = m.group(0) if m else ""
    blocks = re.findall(r"```json\n(.*?)\n```", body, re.DOTALL)
    unmet = _unmet(
        ("the output contract describes the touched field", m is not None),
        ("touched sets no tilde count target", not re.search(r"~\s*\d", touched)),
        ("touched sets no numeric count range",
         not re.search(r"\d+\s*[\u2013-]\s*\d+", touched)),
        ("an empty proposal is stated as a valid answer",
         '"touched": []' in body),
        ("the output example carries title and summary",
         any('"title"' in b and '"summary"' in b for b in blocks)),
    )
    assert not unmet, (
        "a page-count target is read as a quota and pads a short input, and the "
        f"preview needs a title and summary per page; unmet: {unmet}")


def test_template_schema_and_both_stage_agents_carry_exactly_the_closed_mark_set():
    import llmwiki.core.marks as marks

    template = _read("templates", "SCHEMA.md")
    section = re.search(r"^## 6\. Item marks \(closed set\)\n(.*?)(?=^## |\Z)",
                        template, re.DOTALL | re.MULTILINE)
    assert section, "the template must carry the closed mark set section"
    fence = re.search(r"```[^\n]*\n(.*?)\n```", section.group(1), re.DOTALL)
    assert fence, "the mark set section must show the set in a fence"
    assert fence.group(1).split("\n") == list(marks.TOKENS), (
        "the template and the checker must spell the same four marks")
    for name in ("wiki-ingest-extract.md", "wiki-ingest-apply.md"):
        _, body = _load_agent_md(name)
        absent = [w for w in _CLOSED_MARK_WORDS if w not in body]
        assert not absent, f"{name} must name every mark in the set; missing {absent}"
    assert all(token in marks.READER_LINE for token in marks.TOKENS), (
        "the reader line must explain every mark in the set")


def test_both_stage_agents_keep_existing_marks_and_never_mark_a_superseded_decision_rejected():
    _, extract = _load_agent_md("wiki-ingest-extract.md")
    _, apply = _load_agent_md("wiki-ingest-apply.md")
    distillation = _section(extract, r"^## Transcript distillation")
    authoring = _section(apply, r"^## Step 1")
    unmet = _unmet(
        ("Stage1 has a distillation section", bool(distillation)),
        ("Stage1 says Never mark a stale line",
         "Never mark a stale line" in distillation),
        ("Stage1 says to copy marked lines unchanged on op: update",
         "op: update" in distillation and "unchanged" in distillation),
        ("Stage1 limits the rejected mark to what was never adopted",
         "never adopted" in distillation),
        ("Stage2 says Never mark a stale line",
         "Never mark a stale line" in authoring),
        ("Stage2 says to keep marked lines unchanged on op: update",
         "op: update" in authoring and "unchanged" in authoring),
    )
    assert not unmet, (
        "a decision replaced by a newer one is not a rejected alternative; "
        "marking it so is the misreading the marks exist to prevent; "
        f"unmet: {unmet}")
