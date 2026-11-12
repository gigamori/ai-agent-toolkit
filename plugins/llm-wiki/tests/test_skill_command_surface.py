import glob
import os
import re
import shlex

import pytest

from llmwiki.ingest import ingest_driver as drv
from llmwiki.write import transaction

_PKG_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
_SKILLS_DIR = os.path.join(_PKG_ROOT, "skills")

_SP_VERB = "session-plan"
_SP_ROOT = "/wiki-root"
_SP_SID = "sid-0001"
_SP_PJ = "pj-value"
_SP_SCOPE = "scope-value"
_SP_VALUES = {
    "${CLAUDE_PLUGIN_ROOT}": "/plugin-root",
    "$WIKI_ROOT": _SP_ROOT,
    "$WIKI_SCOPE": _SP_SCOPE,
    "$SID": _SP_SID,
    "$PJ": _SP_PJ,
}
_SP_SELECTOR_LINES = 3


def _load_skill_md(skill_dir):
    path = os.path.join(_SKILLS_DIR, skill_dir, "SKILL.md")
    assert os.path.isfile(path), f"{skill_dir}: SKILL.md missing at {path}"
    with open(path, encoding="utf-8") as f:
        text = f.read()
    m = re.match(r"^---\r?\n(.*?)\r?\n---\r?\n(.*)$", text, re.DOTALL)
    assert m, f"{skill_dir}: missing frontmatter block"
    return m.group(1), m.group(2)


def _name(frontmatter, skill_dir):
    for line in frontmatter.splitlines():
        if line.startswith("name:"):
            return line[len("name:"):].strip()
    pytest.fail(f"{skill_dir}: no name: line in frontmatter")


@pytest.mark.parametrize("skill_dir", [
    "wiki-ingest-docs", "wiki-file", "wiki-ingest-sessions",
])
def test_skill_dir_name_matches_frontmatter_name(skill_dir):
    frontmatter, _ = _load_skill_md(skill_dir)
    assert _name(frontmatter, skill_dir) == skill_dir


def test_old_wiki_ingest_skill_is_gone_no_alias():
    assert not os.path.exists(os.path.join(_SKILLS_DIR, "wiki-ingest")), (
        "skills/wiki-ingest/ must not exist: it was renamed to wiki-ingest-docs "
        "with no alias left behind"
    )


def test_ingest_docs_never_passes_kind():
    _, body = _load_skill_md("wiki-ingest-docs")
    for line in body.splitlines():
        stripped = line.strip()
        if stripped.startswith(("uv run", "  --kind", "${KIND")) and "--kind" in stripped:
            pytest.fail(
                f"/wiki-ingest-docs must not pass --kind, which would disarm the "
                f"fail-closed .jsonl gate; found: {stripped!r}")
    assert "${KIND:+--kind=" not in body, (
        "/wiki-ingest-docs must not pass --kind even conditionally")


def test_wiki_file_fixes_kind_and_cutoff():
    _, body = _load_skill_md("wiki-file")
    assert "--kind=fe_b_prime" in body, (
        "/wiki-file must pin --kind=fe_b_prime")
    assert "--cutoff=last-user" in body, (
        "/wiki-file must pin --cutoff=last-user: the invocation turn is an "
        "instruction, not payload")


def test_wiki_file_sources_the_running_session_id():
    _, body = _load_skill_md("wiki-file")
    assert "${CLAUDE_SESSION_ID}" in body, (
        "/wiki-file must capture the running session id via the skill-template "
        "substitution rather than asking the user for it")


def test_wiki_file_has_no_glob_dispatch():
    _, body = _load_skill_md("wiki-file")
    assert "ingest enumerate" not in body, (
        "/wiki-file must not call the enumerate verb (single sid, no glob)")


def test_wiki_file_narrowing_channel_is_drop_only():
    _, body = _load_skill_md("wiki-file")
    assert "project-batch" in body, (
        "/wiki-file's narrowing flow must extract turns with the code-owned "
        "project-batch verb")
    assert "DELETE whole entries" in body, (
        "/wiki-file must state the drop-only rule for the narrowing channel")


def test_wiki_file_narrowing_protects_the_cutoff_anchor():
    _, body = _load_skill_md("wiki-file")
    assert "NEVER delete anything from the LAST USER-ROLE entry onward" in body, (
        "/wiki-file's narrowing flow must forbid deleting the cutoff anchor, "
        "anchored on the last USER-ROLE entry rather than the file's last entry")
    assert "not code-enforced" in body or "NOT code-enforced" in body, (
        "the anchor rule must be marked as prompt-only, so a reader knows the "
        "driver will not catch this mistake")


@pytest.mark.parametrize("skill_dir", [
    "wiki-ingest-docs", "wiki-file", "wiki-ingest-sessions",
])
def test_write_skills_ask_before_applying_when_explicit(skill_dir):
    _, body = _load_skill_md(skill_dir)
    assert "AskUserQuestion" in body, (
        f"{skill_dir}: declares AskUserQuestion in allowed-tools but never tells "
        f"the orchestrator to USE it, so the explicit branch would do nothing")
    assert "write_mode" in body and "explicit" in body, (
        f"{skill_dir}: must branch on write_mode resolving to explicit")


@pytest.mark.parametrize("skill_dir", [
    "wiki-ingest-docs", "wiki-file", "wiki-ingest-sessions",
])
def test_write_skills_handle_the_unanswerable_confirmation(skill_dir):
    _, body = _load_skill_md(skill_dir)
    assert "non-interactive" in body.lower(), (
        f"{skill_dir}: must state what happens when the confirmation cannot be "
        f"answered (print mode / automation)")
    assert "write_mode=implicit" in body, (
        f"{skill_dir}: must name the deliberate implicit override as the "
        f"non-interactive escape hatch")


@pytest.mark.parametrize("skill_dir,loop_word", [
    ("wiki-ingest-docs", "sweep"),
    ("wiki-ingest-sessions", "sweep"),
])
def test_batch_skills_ask_once_at_the_batch_head(skill_dir, loop_word):
    _, body = _load_skill_md(skill_dir)
    assert loop_word in body.lower(), (
        f"{skill_dir}: the batch-head confirmation must describe the run as a "
        f"whole")
    assert "do NOT ask again" in body, (
        f"{skill_dir}: must forbid re-asking per item after the batch-head "
        f"confirmation")


def test_wiki_ingest_docs_passes_enumerate_files_to_begin_verbatim():
    _, body = _load_skill_md("wiki-ingest-docs")
    assert '"$WIKI_ROOT/$rel_path"' not in body, (
        "enumerate returns paths that begin accepts from the same working "
        "directory, so the docs loop must not prefix the wiki root onto them"
    )
    assert "`base`" in body, (
        "the docs loop must show the user the base directory enumerate resolved "
        "the pattern against"
    )


def test_wiki_view_passes_sid():
    _, body = _load_skill_md("wiki-view")
    serve = [line for line in body.splitlines()
             if "uv run" in line and "llmwiki-view view --serve" in line]
    assert len(serve) == 1, f"expected one viewer start line; found {serve!r}"
    assert '--sid "${CLAUDE_SESSION_ID}"' in serve[0], (
        "/wiki-view must pass the running session's id so the pj scope reads "
        "this session's own state file, not the newest one"
    )


def _session_plan_lines():
    _, body = _load_skill_md("wiki-ingest-sessions")
    return [line.strip() for line in body.splitlines()
            if line.strip().startswith("uv run")
            and f"ingest {_SP_VERB}" in line]


def _session_plan_parse(line):
    for var in sorted(_SP_VALUES, key=len, reverse=True):
        line = line.replace(var, _SP_VALUES[var])
    tokens = shlex.split(line)
    return drv._parse_opts(tokens[tokens.index(_SP_VERB) + 1:])


def test_session_plan_line_count():
    lines = _session_plan_lines()
    assert len(lines) == _SP_SELECTOR_LINES, (
        f"expected one session-plan line per selector (--workspace, --pj, "
        f"--scope); found {lines!r}")


@pytest.mark.parametrize("selector,expected", [
    ("workspace", ""),
    ("pj", _SP_PJ),
    ("scope", _SP_SCOPE),
])
def test_session_plan_flag_values(selector, expected):
    matches = [line for line in _session_plan_lines() if f"--{selector}" in line]
    assert len(matches) == 1, (
        f"expected exactly one session-plan line passing --{selector}; "
        f"found {matches!r}")
    pos, opts = _session_plan_parse(matches[0])
    assert pos == [_SP_ROOT], (
        f"the wiki root must be the only positional: the driver reads only "
        f"--key=value, so a space-separated value lands here and its flag "
        f"arrives empty; line: {matches[0]!r}")
    assert opts.get(selector) == expected, (
        f"--{selector} must reach the driver as {expected!r}; got "
        f"{opts.get(selector)!r} from {matches[0]!r}")
    assert opts.get("sid") == _SP_SID, (
        f"--sid must reach the driver as {_SP_SID!r}; got {opts.get('sid')!r} "
        f"from {matches[0]!r}")


_WRITE_SKILLS = ["wiki-ingest-docs", "wiki-ingest-sessions", "wiki-file"]
_RESIDUE_HEADING = "## Transaction-residue rule \u2014 stop and report"
_DISCIPLINE_TAG = "\u27e6INGEST-DISCIPLINE\u27e7"
_LLMWIKI_DIR = os.path.join(_PKG_ROOT, "llmwiki")
_DRIVER_SOURCES = ["ingest/ingest_driver.py", "ingest/apply_finish.py"]


def _residue_section(skill_dir):
    _, body = _load_skill_md(skill_dir)
    lines = body.replace("\r\n", "\n").split("\n")
    if _RESIDUE_HEADING not in lines:
        return None, lines
    start = lines.index(_RESIDUE_HEADING)
    end = len(lines)
    fenced = False
    for i in range(start + 1, len(lines)):
        line = lines[i]
        if line.startswith("```"):
            fenced = not fenced
            continue
        if fenced:
            continue
        if re.match(r"#{1,6} ", line) or _DISCIPLINE_TAG in line:
            end = i
            break
    return lines[start + 1:end], lines[:start] + lines[end:]


def _section_text(section_lines):
    return "\n".join(section_lines).rstrip("\n")


def _source_text(rel):
    with open(os.path.join(_LLMWIKI_DIR, *rel.split("/")), encoding="utf-8") as f:
        return f.read()


@pytest.mark.parametrize("skill_dir", _WRITE_SKILLS)
def test_write_skills_share_one_transaction_residue_rule(skill_dir):
    section, _ = _residue_section(skill_dir)
    assert section is not None, (
        f"{skill_dir}: missing the section headed {_RESIDUE_HEADING!r}"
    )
    reference, _ = _residue_section("wiki-ingest-docs")
    assert reference is not None, "wiki-ingest-docs: missing the shared rule section"
    assert _section_text(section) == _section_text(reference), (
        f"{skill_dir}: the shared rule body must be byte-identical across the "
        f"three write skills so there is exactly one rule"
    )


def test_abort_is_named_only_inside_the_shared_rule():
    offenders = []
    for skill_dir in _WRITE_SKILLS:
        _, outside = _residue_section(skill_dir)
        for line in outside:
            if "ingest abort" in line or "`abort`" in line:
                offenders.append(f"{skill_dir}: {line.strip()!r}")
    assert not offenders, (
        "abort is the operator's recovery step and may be named only inside the "
        "shared rule; found outside it: " + "; ".join(offenders)
    )


@pytest.mark.parametrize("signal,source_files,needle", [
    (f"{transaction.LOCK_NAME} already held",
     ["write/transaction.py"], " already held"),
    ("stale-journal:", _DRIVER_SOURCES, "stale-journal:"),
    (f"no {drv.SIDECAR_NAME} sidecar", _DRIVER_SOURCES,
     f"no {drv.SIDECAR_NAME} sidecar"),
    ("REFUSED no-journal", _DRIVER_SOURCES, "REFUSED no-journal"),
    ("lock ownership mismatch", _DRIVER_SOURCES, "lock ownership mismatch"),
])
def test_shared_rule_quotes_the_driver_residue_signals(signal, source_files, needle):
    for skill_dir in _WRITE_SKILLS:
        section, _ = _residue_section(skill_dir)
        assert section is not None, (
            f"{skill_dir}: missing the section headed {_RESIDUE_HEADING!r}"
        )
        assert signal in _section_text(section), (
            f"{skill_dir}: the rule must quote {signal!r}, the text the driver "
            f"prints, so the orchestrator can match it"
        )
    assert any(needle in _source_text(rel) for rel in source_files), (
        f"the rule must quote what the driver actually prints so the "
        f"orchestrator can match it; {needle!r} is in none of {source_files!r}"
    )


_INERT_KEYS = ("activation_scope", "read_grounding")
_INERT_FILES = [
    "README.md", "README_ja.md", "USER_GUIDE.md", "USER_GUIDE_ja.md",
    "GET_STARTED.md", "GET_STARTED_ja.md", os.path.join("templates", "SCHEMA.md"),
]
_INERT_GLOBS = [
    os.path.join("skills", "*", "SKILL.md"),
    os.path.join("agents", "*.md"),
    os.path.join("docs", "*.md"),
]


def _inert_files():
    found = list(_INERT_FILES)
    for pattern in _INERT_GLOBS:
        found.extend(
            os.path.relpath(p, _PKG_ROOT)
            for p in sorted(glob.glob(os.path.join(_PKG_ROOT, pattern)))
        )
    return found


def _inert_units(rel, text):
    lines = text.replace("\r\n", "\n").split("\n")
    units = []
    paragraph = []
    fenced = False
    in_front = rel == os.path.join("templates", "SCHEMA.md") and lines[0] == "---"
    for line in lines[1:] if in_front else lines:
        if in_front:
            if line == "---":
                in_front = False
            else:
                units.append(line)
            continue
        if line.lstrip().startswith("```"):
            fenced = not fenced
            continue
        if fenced:
            continue
        if line.startswith("|"):
            if paragraph:
                units.append("\n".join(paragraph))
                paragraph = []
            units.append(line)
        elif line.strip():
            paragraph.append(line)
        elif paragraph:
            units.append("\n".join(paragraph))
            paragraph = []
    if paragraph:
        units.append("\n".join(paragraph))
    return units


def test_inert_config_keys_are_marked_inert_wherever_documented():
    offenders = []
    mentions = 0
    for rel in _inert_files():
        with open(os.path.join(_PKG_ROOT, rel), encoding="utf-8") as f:
            text = f.read()
        for unit in _inert_units(rel, text):
            if any(key in unit for key in _INERT_KEYS):
                mentions += 1
                if "INERT" not in unit:
                    offenders.append(f"{rel}: {unit.strip()[:70]!r}")
    assert mentions > 0, "no documented unit names either key, so the scan is vacuous"
    assert not offenders, (
        f"{len(offenders)} unit(s) name activation_scope or read_grounding "
        "without marking it INERT: " + "; ".join(offenders)
    )
