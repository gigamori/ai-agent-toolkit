import glob
import json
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


def test_wiki_file_narrowing_rule_lists_the_speaker_fields_as_unchangeable():
    _, body = _load_skill_md("wiki-file")
    flat = " ".join(body.split())
    start = flat.find("(1) You may DELETE")
    rule = flat[start:flat.find("(2) NEVER", start)]
    unmet = [field for field in ("`speaker`", "`speaker_check`")
             if field not in rule]
    assert start >= 0 and not unmet, (
        "rule (1) lists every surviving-entry field the LLM must not change, and "
        f"begin refuses a turns file whose speaker was edited; missing: {unmet}")


def test_wiki_file_narrowing_protects_the_cutoff_anchor():
    _, body = _load_skill_md("wiki-file")
    assert "NEVER delete anything from the LAST USER-ROLE entry onward" in body, (
        "/wiki-file's narrowing flow must forbid deleting the cutoff anchor, "
        "anchored on the last USER-ROLE entry rather than the file's last entry")
    assert "not code-enforced" in body or "NOT code-enforced" in body, (
        "the anchor rule must be marked as prompt-only, so a reader knows the "
        "driver will not catch this mistake")


_ASK_PATH = ("If your environment gives you a tool for asking the user multiple-choice "
             "questions, ask with that tool.")
_CANCEL_PHRASES = ("Anything else cancels:", "an answer that adds conditions",
                   "the question closed without an answer")


def _flat(text):
    return " ".join(text.split())


@pytest.mark.parametrize("skill_dir", [
    "wiki-ingest-docs", "wiki-file", "wiki-ingest-sessions",
])
def test_write_skills_ask_before_applying_when_explicit(skill_dir):
    _, body = _load_skill_md(skill_dir)
    assert _ASK_PATH in _flat(body), (
        f"{skill_dir}: must tell the orchestrator to ask with the host's question "
        f"tool, or the explicit branch would never ask")
    assert "write_mode" in body and "explicit" in body, (
        f"{skill_dir}: must branch on write_mode resolving to explicit")


@pytest.mark.parametrize("skill_dir", [
    "wiki-ingest-docs", "wiki-file", "wiki-ingest-sessions", "wiki-promote",
])
def test_approval_skills_cancel_on_anything_but_explicit_approval(skill_dir):
    _, body = _load_skill_md(skill_dir)
    flat = _flat(body)
    for phrase in _CANCEL_PHRASES:
        assert phrase in flat, (
            f"{skill_dir}: only an explicit approval may proceed; the judgement "
            f"must name {phrase!r} as a cancel")


@pytest.mark.parametrize("skill_dir", ["wiki-init", "wiki-promote"])
def test_question_skills_ask_through_the_host_question_tool(skill_dir):
    _, body = _load_skill_md(skill_dir)
    assert _ASK_PATH in _flat(body), (
        f"{skill_dir}: must ask with the host's question tool when there is one")


def test_skill_bodies_never_name_the_question_tool():
    paths = sorted(glob.glob(os.path.join(_SKILLS_DIR, "*", "SKILL.md")))
    assert paths, "no SKILL.md found, so the scan would be vacuous"
    offenders = []
    for path in paths:
        skill_dir = os.path.basename(os.path.dirname(path))
        _, body = _load_skill_md(skill_dir)
        if "AskUserQuestion" in body:
            offenders.append(skill_dir)
    assert not offenders, (
        "a skill body states the intent to ask, never the tool name; the name "
        "stays in allowed-tools only: " + ", ".join(offenders))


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


@pytest.mark.parametrize("skill_dir,loop_word,no_reask", [
    ("wiki-ingest-docs", "sweep", "do NOT ask the input-set question again"),
    ("wiki-ingest-sessions", "sweep", "do NOT ask again"),
])
def test_batch_skills_ask_once_at_the_batch_head(skill_dir, loop_word, no_reask):
    _, body = _load_skill_md(skill_dir)
    assert loop_word in body.lower(), (
        f"{skill_dir}: the batch-head confirmation must describe the run as a "
        f"whole")
    assert no_reask in body, (
        f"{skill_dir}: must forbid re-asking the batch-head question per item "
        f"after it was answered")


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


def test_session_confirmation_uses_the_plan_value_and_preserves_the_override():
    _, body = _load_skill_md("wiki-ingest-sessions")
    plan = _heading_section(body, r"^## Step 2 —", 2)
    loop = _heading_section(body, r"^## Step 3 —", 2)
    begin = _heading_section(body, r"^## Step 4 —", 2)
    unmet = _unmet(
        ("JSON includes filtered_out", '"filtered_out": <n>' in plan),
        ("JSON includes write_mode as a string", '"write_mode": <str>' in plan),
        ("Step 0 override wins", "Step 0's `write_mode=` override takes priority" in plan),
        ("otherwise use the returned field", "otherwise use `session-plan.write_mode`" in plan),
        ("no model-side config discovery", "Do not look up or parse the wiki config yourself" in plan),
        ("the value is explicitly read-time only", "read-time value, not a reservation" in plan),
        ("schema failures stop instead of guessing", "do not guess `explicit`" in plan),
        ("confirmation is connected to Step 2", "Use the confirmation value from Step 2" in loop),
        ("only implicit skips confirmation", "Only `implicit` skips" in loop),
        ("unknown values keep the confirmation", "including an unknown value" in loop),
        ("begin receives only the original override",
         "Pass only Step 0's original override to `begin`" in begin),
        ("the plan value never becomes an override", "do not copy `session-plan.write_mode` into `$WRITE_MODE`" in begin),
        ("begin still resolves and declares", "`begin` re-resolves and declares" in begin),
        ("begin flag wiring is unchanged", '--write_mode="$WRITE_MODE"' in begin),
    )
    assert not unmet, f"pre-begin confirmation must use code output without pinning begin's config; unmet: {unmet}"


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


_GUARD_SCRIPT = os.path.join("hooks", "wiki_read_guard.py")
_GUARD_TOOLS = {"Grep", "Bash", "PowerShell"}


def test_hooks_json_registers_the_read_guard_fail_open_for_grep_bash_and_powershell():
    with open(os.path.join(_PKG_ROOT, "hooks", "hooks.json"), encoding="utf-8") as f:
        hooks = json.load(f)["hooks"]
    registered = []
    for entry in hooks.get("PreToolUse", []):
        if not _GUARD_TOOLS <= set(entry.get("matcher", "").split("|")):
            continue
        for hook in entry.get("hooks", []):
            command = hook.get("command", "")
            if "hooks/wiki_read_guard.py" in command and command.rstrip().endswith("|| true"):
                registered.append(command)
    assert registered, (
        "a launcher failure must allow the tool call, not block every Bash: the guard "
        "needs a PreToolUse entry for Grep, Bash and PowerShell whose command ends in || true")
    assert os.path.isfile(os.path.join(_PKG_ROOT, _GUARD_SCRIPT)), (
        "the registered guard script must exist")
    assert "UserPromptSubmit" in hooks, "the prompt-injection hook must stay registered"


def _step_one_section(body):
    lines = body.replace("\r\n", "\n").split("\n")
    start = next(i for i, line in enumerate(lines) if line.startswith("## Step 1"))
    end = next(i for i in range(start + 1, len(lines)) if lines[i].startswith("## "))
    return "\n".join(lines[start:end])


def test_wiki_query_routes_lookups_through_search_only():
    frontmatter, body = _load_skill_md("wiki-query")
    description = next(line for line in frontmatter.splitlines()
                       if line.startswith("description:"))
    assert "search" in description, "the description must send lookups to the search verb"
    step = _step_one_section(body)
    assert "Grep" in step and ("blocked" in step or "denied" in step), (
        "Step 1 must say that a Grep on the wiki is refused")
    for phrase in ("FULL page set", "not used for ranking", "`index.md`"):
        assert phrase not in step, (
            f"Step 1 must not keep the enumerate-everything wording: {phrase!r}")


def _bash_blocks():
    blocks = []
    for path in sorted(glob.glob(os.path.join(_SKILLS_DIR, "*", "SKILL.md"))):
        skill = os.path.basename(os.path.dirname(path))
        with open(path, encoding="utf-8") as f:
            lines = f.read().replace("\r\n", "\n").split("\n")
        current = None
        for line in lines:
            if current is None:
                if line.strip() == "```bash":
                    current = []
            elif line.strip() == "```":
                blocks.append((skill, "\n".join(current)))
                current = None
            else:
                current.append(line)
    return blocks


def _guard_tree(base):
    ws = base / "ws"
    root = ws / "_llm-wiki"
    (root / "wiki").mkdir(parents=True)
    (root / ".llmwiki").write_text("version: 1\nschema: SCHEMA.md\n", encoding="utf-8")
    (root / ".llm-wiki-view.log").write_text("[wiki-view] serving 1 pages\n", encoding="utf-8")
    return ws, root


def test_plugin_skill_commands_are_not_denied_by_the_read_guard(tmp_path):
    import llmwiki.core.read_guard as read_guard

    ws, root = _guard_tree(tmp_path)
    plugin = _PKG_ROOT.replace("\\", "/")
    blocks = _bash_blocks()
    assert any("grep" in block for _, block in blocks), (
        "no skill block contains a search command, so the scan would be vacuous")
    for skill, block in blocks:
        text = (block
                .replace("${WIKI_ROOT}", root.as_posix())
                .replace("$WIKI_ROOT", root.as_posix())
                .replace("${CLAUDE_PLUGIN_ROOT}", plugin))
        variants = [text]
        if "--serve" in text:
            variants.append(text.replace("--serve", f'--serve --root "{root.as_posix()}"', 1))
        for command in variants:
            for cwd in (root, ws):
                denial = read_guard.check("Bash", {"command": command}, str(cwd))
                assert denial is None, (
                    f"{skill}: the plugin's own commands must pass the guard "
                    f"(cwd={cwd.name}): {command!r}")


def _skill_lines(skill, needle):
    _, body = _load_skill_md(skill)
    return [line.strip() for line in body.splitlines() if needle in line]


def test_wiki_view_and_stop_commands_still_pass_the_guard_in_cwd_scope(tmp_path):
    import llmwiki.core.read_guard as read_guard

    _, root = _guard_tree(tmp_path)
    view = _skill_lines("wiki-view", 'grep "serving"')
    stop = _skill_lines("wiki-view-stop", "netstat -ano")
    assert len(view) == 1 and len(stop) == 1, (
        f"expected one viewer grep line and one stop line; found {view!r} and {stop!r}")
    for command in view + stop:
        assert read_guard.check("Bash", {"command": command}, str(root)) is None, (
            f"with the wiki root as the working directory this command must pass: {command!r}")


_NO_TARGET_WARNING = (
    "No save target named. All <N> sessions will be distilled without a focus: "
    "any approved decision or verified finding in them may be filed. "
    "Every turn of a processed session is recorded as filed whatever the focus, "
    "so running again later with another focus finds nothing new in that session "
    "unless you add --refile, which shows those turns to Stage1 again. "
    'To limit what is filed, run again with --focus "<subject or kind>"; '
    'to go ahead without a target, choose "Proceed without a target".'
)
_LEDGER_SENTENCE = (
    "Every turn of a processed session is recorded as filed whatever the focus, "
    "so running again later with another focus finds nothing new in that session "
    "unless you add --refile, which shows those turns to Stage1 again."
)


def _unmet(*checks):
    return [label for label, holds in checks if not holds]


def _paragraph_containing(body, needle):
    for paragraph in body.replace("\r\n", "\n").split("\n\n"):
        if needle in paragraph:
            return _flat(paragraph)
    return ""


def _heading_section(body, heading_pattern, level):
    hashes = "#" * level
    m = re.search(heading_pattern + rf".*?(?=^{hashes} |\Z)", body,
                  re.DOTALL | re.MULTILINE)
    return _flat(m.group(0)) if m else ""


@pytest.mark.parametrize("skill_dir", _WRITE_SKILLS)
def test_write_skills_close_an_empty_plan_without_stage2(skill_dir):
    _, body = _load_skill_md(skill_dir)
    flat = _flat(body)
    unmet = _unmet(
        ('states the empty plan as "clusters": []', '"clusters": []' in flat),
        ("says to pass no `--manifest`", "no `--manifest`" in flat),
        ("no longer dispatches one worker with `else one`", "else one" not in flat),
    )
    assert not unmet, (
        f"{skill_dir}: an empty plan must skip Stage2 and call apply-finish with "
        "no manifest; dispatching one worker anyway turns a valid result into a "
        f"reject; unmet: {unmet}")


def test_wiki_file_defaults_to_the_last_exchange_and_offers_the_whole_session():
    frontmatter, body = _load_skill_md("wiki-file")
    flat = _flat(body)
    begin_blocks = [block for skill, block in _bash_blocks()
                    if skill == "wiki-file" and "ingest begin" in block]
    description = next((line for line in frontmatter.splitlines()
                        if line.startswith("description:")), "")
    unmet = _unmet(
        ("shows a begin command", bool(begin_blocks)),
        ("passes --exchanges= to begin",
         any("--exchanges=" in block for block in begin_blocks)),
        ("states EXCHANGES=1", "EXCHANGES=1" in flat),
        ("states --last=<N>", "--last=<N>" in flat),
        ("states --whole-session", "--whole-session" in flat),
        ("empty-plan text points to a wider window",
         "in an earlier exchange, cancel and run /wiki-file --last=<N>" in flat),
        ("description names --whole-session", "--whole-session" in description),
        ("description names the default as last 1 exchange",
         "last 1 exchange" in description),
    )
    assert not unmet, (
        "a one-exchange window often holds the approval but not what was "
        f"approved, so an empty plan must point to a wider window; unmet: {unmet}")


def test_wiki_file_previews_a_whole_session_before_stage2_whatever_write_mode():
    _, body = _load_skill_md("wiki-file")
    heading = re.search(r"^## Step 3a.*$", body, re.MULTILINE)
    section = _heading_section(body, r"^## Step 3a", 2)
    plan_at = body.find("ingest plan-fanout")
    stage2_at = body.find("subagent_type: llm-wiki:wiki-ingest-apply")
    unmet = _unmet(
        ("has a Step 3a heading", heading is not None),
        ("the step names the preview", "preview" in section),
        ("the step offers Yes, write these pages",
         "Yes, write these pages" in section),
        ("the step says write_mode does not skip it",
         "does not skip this preview" in section),
        ("the step sits after plan-fanout and before the first Stage2 dispatch",
         heading is not None and 0 <= plan_at < heading.start() < stage2_at),
    )
    assert not unmet, (
        "a whole-session filing shows its proposed pages before Stage2 whatever "
        f"write_mode says; unmet: {unmet}")


def test_wiki_ingest_sessions_warns_before_locking_when_no_save_target_is_named():
    _, body = _load_skill_md("wiki-ingest-sessions")
    flat = _flat(body)
    lines = body.replace("\r\n", "\n").split("\n")
    begin_at = next((i for i, line in enumerate(lines)
                     if line.strip().startswith("uv run")
                     and "ingest begin" in line), len(lines))
    unmet = _unmet(
        ("carries the no-save-target warning", _NO_TARGET_WARNING in flat),
        ("offers --focus", "--focus" in flat),
        ("offers --no-focus", "--no-focus" in flat),
        ("offers Proceed without a target", "Proceed without a target" in flat),
        ("the warning comes before the first begin command takes the lock",
         _NO_TARGET_WARNING in _flat("\n".join(lines[:begin_at]))),
        ("the ledger sentence also accompanies the --focus branch",
         flat.count(_LEDGER_SENTENCE) >= 2),
    )
    assert not unmet, (
        "a focus narrows only what Stage1 records, while every turn of a "
        "processed session becomes filed, so the user must be told before "
        f"choosing; unmet: {unmet}")


def test_wiki_query_trigger_two_confirms_content_it_has_to_produce():
    _, body = _load_skill_md("wiki-query")
    first = _heading_section(body, r"^### Trigger \(1\)", 3)
    second = _heading_section(body, r"^### Trigger \(2\)", 3)
    unmet = _unmet(
        ("keeps the first trigger section", bool(first)),
        ("keeps the second trigger section", bool(second)),
        ("the second trigger says write only after explicit approval",
         "write only after explicit approval" in second),
        *((f"the second trigger cancels on {phrase!r}", phrase in second)
          for phrase in _CANCEL_PHRASES),
        ("the first trigger stays WITHOUT any confirmation",
         "WITHOUT any confirmation" in first),
    )
    assert not unmet, (
        "a filing whose content had to be produced is shown before it is "
        f"written, and the marker trigger stays confirmation-free; unmet: {unmet}")


def test_schema_names_both_confirmations_that_write_mode_does_not_switch():
    with open(os.path.join(_PKG_ROOT, "templates", "SCHEMA.md"),
              encoding="utf-8") as f:
        template = f.read()
    start = template.find("6. `write_mode` controls")
    paragraph = _flat(template[start:].split("\n\n", 1)[0]) if start >= 0 else ""
    unmet = _unmet(
        ("keeps the write_mode confirmation item", start >= 0),
        *((f"the item says {needle!r}", needle in paragraph)
          for needle in ("Two confirmations do not depend on",
                         "/wiki-file --whole-session",
                         "always asks for approval before any page is written",
                         "Trigger (2)")),
    )
    assert not unmet, (
        "write_mode alone does not decide every confirmation, and the schema "
        f"must name the two it does not switch; unmet: {unmet}")


_REREAD_SENTENCE = ("Before returning, reread each proposed line as a reader who has "
                    "not seen this conversation.")
_ALL_SKILLS = sorted(os.path.basename(os.path.dirname(p)) for p in
                     glob.glob(os.path.join(_SKILLS_DIR, "*", "SKILL.md")))
_ABOLISHED_MARK_WORDS = ("[不採用]", "[置換済み", "[実施", "[確認",
                         "mark_format", "mark-format", "wiki-marks",
                         "mark at the head", "future-dated marks")


def _stage1_section(skill_dir):
    _, body = _load_skill_md(skill_dir)
    m = re.search(r"^## Step \d+ \u2014 Stage1 EXTRACT.*?(?=^## |\Z)", body,
                  re.DOTALL | re.MULTILINE)
    assert m, f"{skill_dir}: no Stage1 step heading"
    return _flat(body[:m.start()]), _flat(m.group(0))


@pytest.mark.parametrize("skill_dir,has_reread", [
    ("wiki-file", True), ("wiki-ingest-sessions", True), ("wiki-ingest-docs", False),
])
def test_write_skills_pass_the_catalog_to_stage1_without_inviting_an_empty_proposal(
        skill_dir, has_reread):
    frontmatter, body = _load_skill_md(skill_dir)
    whole = _flat(frontmatter + "\n" + body)
    before, stage1 = _stage1_section(skill_dir)
    unmet = _unmet(
        ("the begin output list names catalog_path before the Stage1 step",
         "`catalog_path`" in before),
        ("the Stage1 instruction passes catalog_path", "`catalog_path`" in stage1),
        ("no empty-proposal permission is restated",
         "empty proposal" not in _flat(body)),
        ("the Stage1 instruction carries the reread sentence exactly when the "
         "source is a conversation", (_REREAD_SENTENCE in stage1) == has_reread),
        ("the agent's own review sentence is not copied into the skill",
         "Before you return: read each line" not in _flat(body)),
        ("the progress-of-work sentence is gone, frontmatter included",
         "never the progress of the work" not in whole),
        ("the final-state wording is gone, frontmatter included",
         "distilled to its final state" not in whole),
    )
    assert not unmet, (
        "Stage1 reads the existing pages from catalog_path, the review sentence "
        "lives once in the agent and once, reshaped, in the conversation skills, "
        f"and an empty proposal is allowed only by the agent; unmet: {unmet}")


_CARRIED_SENTENCE = (
    "If stderr has `CARRIED history <page> <n> of <m>` lines, add them to the "
    "report: the update left out <n> of that page's <m> dated lines and the "
    "engine put them back under `## Earlier dated lines`. When <n> equals <m>, "
    "say that the update kept none of that page's dated lines."
)
_ADDS_BACK_CLAUSE = (
    "adds back, at the end of the page under `## Earlier dated lines`, any line "
    "starting with a date that an existing page has and its replacement lacks"
)


def _success_bullet(body):
    m = re.search(r"^- \*\*Success\*\* \(exit 0\).*?(?=^- \*\*REJECT\*\*)", body,
                  re.DOTALL | re.MULTILINE)
    return _flat(m.group(0)) if m else ""


def _prewrite_clause(body):
    m = re.search(r"verifies F2 \(.*?performs the central join", _flat(body))
    return m.group(0) if m else ""


@pytest.mark.parametrize("skill_dir", _WRITE_SKILLS)
def test_write_skills_list_no_retired_gate_among_the_reject_gates(skill_dir):
    _, body = _load_skill_md(skill_dir)
    gates = _paragraph_containing(body, "Gates: `budget`")
    unmet = _unmet(
        ("the REJECT gate list exists", bool(gates)),
        ("it does not name history_dropped", "history_dropped" not in gates),
        ("it does not name mark_format", "mark_format" not in gates),
        ("it gives no re-run advice left over from the removed gate",
         "the same command can be run again" not in gates
         and "do not retry automatically" not in gates),
        ("it still lists the budget gate", "`budget`" in gates),
        ("it still lists the path gates", "`cross_namespace`" in gates),
    )
    assert not unmet, (
        "a page that drops a dated line is no longer rejected, so the skill must "
        f"not list a gate that no longer exists; unmet: {unmet}")


@pytest.mark.parametrize("skill_dir", _WRITE_SKILLS)
def test_write_skills_say_apply_finish_adds_back_dropped_dated_lines_before_any_write(
        skill_dir):
    _, body = _load_skill_md(skill_dir)
    clause = _prewrite_clause(body)
    unmet = _unmet(
        ("the clause describing what apply-finish does before any write exists",
         bool(clause)),
        ("it says the engine adds the dropped dated lines back under the fixed "
         "heading at the end of the page", _ADDS_BACK_CLAUSE in clause),
        ("it says this happens before any write", "before any write" in clause),
        ("it does not limit the carry to a projection origin",
         "projection origin" not in clause),
    )
    assert not unmet, (
        "apply-finish puts back a dated line that an updated page lacks, for "
        f"every origin, before it writes; unmet: {unmet}")


@pytest.mark.parametrize("skill_dir", _WRITE_SKILLS)
def test_write_skills_report_carried_history_lines_in_the_success_report(skill_dir):
    _, body = _load_skill_md(skill_dir)
    success = _success_bullet(body)
    unmet = _unmet(
        ("the apply-finish success item exists", bool(success)),
        ("the success item tells the orchestrator how to report CARRIED history "
         "lines", _CARRIED_SENTENCE in success),
        ("the success item keeps its stdout shape",
         '"committed":true' in success),
    )
    assert not unmet, (
        "the engine reports the dated lines it put back on stderr only, so each "
        "write skill must carry them into its report and say what n equal to m "
        f"means; unmet: {unmet}")


def test_wiki_ingest_sessions_excepts_carried_history_lines_from_the_one_status_line_rule():
    _, body = _load_skill_md("wiki-ingest-sessions")
    m = re.search(r"^- \*\*Per-sid narration is one status line \(E4\)\..*?(?=^- \*\*)",
                  body, re.DOTALL | re.MULTILINE)
    rule = _flat(m.group(0)) if m else ""
    exception = "the `CARRIED history` lines of Step 8"
    unmet = _unmet(
        ("the one-status-line rule exists", bool(rule)),
        ("the rule names the CARRIED history lines of Step 8 as an exception",
         exception in rule),
        ("the exception comes before the instruction to keep one status line",
         0 <= rule.find(exception) < rule.find("keep each sid's progress")),
    )
    assert not unmet, (
        "Step 8 asks for one CARRIED history line per page in the report, so the "
        "one-status-line rule must except them or an orchestrator that obeys the "
        f"rule drops them; unmet: {unmet}")


@pytest.mark.parametrize("skill_dir", _ALL_SKILLS)
def test_no_skill_names_an_item_mark_or_the_mark_format_check(skill_dir):
    path = os.path.join(_SKILLS_DIR, skill_dir, "SKILL.md")
    with open(path, encoding="utf-8") as f:
        text = _flat(f.read())
    present = [word for word in _ABOLISHED_MARK_WORDS if word in text]
    assert not present, (
        f"{skill_dir}: item marks, the mark_format gate and the page-head mark "
        f"check no longer exist, so the skill must not name them; found: {present}")


def test_wiki_query_reads_dated_lines_and_files_a_produced_page_in_the_article_form():
    _, body = _load_skill_md("wiki-query")
    step_two = _heading_section(body, r"^## Step 2", 2)
    second = _heading_section(body, r"^### Trigger \(2\)", 3)
    unmet = _unmet(
        ("Step 2 exists", bool(step_two)),
        ("Trigger (2) exists", bool(second)),
        ("Step 2 explains a line that starts with a date",
         "starts with a date" in step_two),
        ("Step 2 says to show the date when relying on a dated statement",
         "show its date" in step_two),
        ("Step 2 keeps a not-adopted alternative out of the decisions",
         "not adopted" in step_two),
        ("Trigger (2) shows the page as a present-tense statement with its date",
         "present tense with the date it rests on" in second),
        ("Trigger (2) writes an event as a line that starts with its date",
         "starts with its date" in second),
        ("Trigger (2) says an alternative was not adopted",
         "not adopted" in second),
    )
    assert not unmet, (
        "a reader of a dated line must know what the date means, and a page "
        f"produced for filing takes the form the Stage1 section writes; unmet: {unmet}")


def test_wiki_query_filing_execution_tells_what_to_do_after_exists_and_page_frontmatter():
    _, body = _load_skill_md("wiki-query")
    section = _heading_section(body, r"^### Filing execution", 3)
    unmet = _unmet(
        ("the section exists", bool(section)),
        ("names the exists refusal", "`exists` \u2192 a page with that name is already" in section),
        ("says nothing was written", "and nothing was written" in section),
        ("offers saving under another page name the user gives",
         "under another page name they give" in section),
        ("offers /wiki-file --last=<N>", "`/wiki-file --last=<N>`" in section),
        ("says a filing directive is met by the attempt just made",
         "is met by the attempt you just made" in section),
        ("forbids an unprompted second file call",
         "Do not run `file` again on your own." in section),
        ("names the page_frontmatter refusal", "`page_frontmatter` \u2192" in section),
        ("forbids changing the answer to get past it",
         "do not change the answer to get past it" in section),
    )
    assert not unmet, (
        "after a refusal the model's next move is the user's choice, and the skill is where "
        f"it learns that; unmet: {unmet}")


def test_wiki_file_step_five_shows_new_or_overwrite_from_the_exists_value():
    _, body = _load_skill_md("wiki-file")
    flat = _flat(body)
    step_five = _heading_section(body, r"^## Step 5", 2)
    unmet = _unmet(
        ("Step 5 exists", bool(step_five)),
        ("Step 5 names the preview entry", "`preview`" in step_five),
        ("Step 5 names the exists value", "`exists`" in step_five),
        ("Step 5 says a page overwrites an existing page",
         "overwrites an existing page" in step_five),
        ("Step 5 no longer asks for a NEW page or an UPDATE",
         "NEW page or an UPDATE" not in flat),
        ("the preview note no longer says only Step 3a uses it",
         "Only Step 3a uses it" not in flat),
        ("the preview note says Step 3a and Step 5 use it",
         "Step 3a and Step 5 use it" in flat),
    )
    assert not unmet, (
        "the page list Step 5 shows must take new-or-overwrite from the code's exists value, "
        f"not from the model's reading of the manifests; unmet: {unmet}")


@pytest.mark.parametrize("skill_dir,note", [
    ("wiki-ingest-docs", "(Step 3a uses `preview`)"),
    ("wiki-ingest-sessions",
     "(`preview` serves `/wiki-file` and `/wiki-ingest-docs`; ignore it here)"),
])
def test_ingest_skills_say_which_commands_use_preview(skill_dir, note):
    _, body = _load_skill_md(skill_dir)
    flat = _flat(body)
    assert "serves only `/wiki-file --whole-session`" not in flat
    assert "serves only `/wiki-file`" not in flat, (
        "a document ingest now shows preview at Step 3a, so no note may name /wiki-file alone")
    assert note in flat, (
        f"{skill_dir}: the preview note must name every command that shows it")


@pytest.mark.parametrize("skill_dir", ["wiki-file", "wiki-ingest-sessions"])
def test_refile_skills_accept_the_flag_and_pass_it_to_begin(skill_dir):
    frontmatter, body = _load_skill_md(skill_dir)
    description = next((line for line in frontmatter.splitlines()
                        if line.startswith("description:")), "")
    begin_blocks = [block for skill, block in _bash_blocks()
                    if skill == skill_dir and "ingest begin" in block]
    unmet = _unmet(
        ("description usage lists [--refile]", "[--refile]" in description),
        ("shows a begin command", bool(begin_blocks)),
        ("every begin command has a --refile line",
         all(any(line.strip().rstrip("\\").strip() == "--refile" for line in block.splitlines())
             for block in begin_blocks)),
        ("says --refile is written only when the user passed it",
         "only when the user passed it" in _flat(body)),
        ("tells the report to carry refiled", "`refiled`" in _flat(body)),
        ("tells the report to carry reused_raw", "`reused_raw`" in _flat(body)),
    )
    assert not unmet, (
        f"{skill_dir}: --refile must be accepted and forwarded to begin as a bare "
        f"flag, and its two stdout keys reported; unmet: {unmet}")


def test_refile_flag_in_the_skills_is_a_flag_the_driver_accepts_bare():
    assert "refile" in drv._BEGIN_OPTS
    assert "refile" in drv._BEGIN_BARE_OPTS


def test_wiki_file_says_where_a_refile_shows_filed_turns_again():
    _, body = _load_skill_md("wiki-file")
    flat = _flat(body)
    section_3a = _heading_section(body, r"^## Step 3a", 2)
    section_5 = _heading_section(body, r"^## Step 5", 2)
    unmet = _unmet(
        ("the whole-session range names --refile",
         "with `--refile`, every turn of this session is in range" in flat),
        ("the preview's empty answer says --refile offers the turns again",
         "does not offer them again (`--refile` does)" in section_3a),
        ("the confirmation's empty answer says --refile offers the turns again",
         "does not offer them again (`--refile` does)" in section_5),
        ("the implicit report points to --refile --last=<N>",
         "only with --refile --last=<N> covering both" in section_5),
        ("under --refile a dedup no-op means no turn was shown again",
         "under `--refile` only when no turn of this session was shown again" in flat),
        ("the earlier-exchange sentence is kept",
         "in an earlier exchange, cancel and run /wiki-file --last=<N>" in flat),
    )
    assert not unmet, (
        "the skill must not say a filed turn is never offered again once "
        f"--refile can offer it; unmet: {unmet}")


def test_wiki_ingest_sessions_confirms_a_refile_once_before_any_lock():
    _, body = _load_skill_md("wiki-ingest-sessions")
    flat = _flat(body)
    lines = body.replace("\r\n", "\n").split("\n")
    begin_at = next((i for i, line in enumerate(lines)
                     if line.strip().startswith("uv run")
                     and "ingest begin" in line), len(lines))
    before_begin = _flat("\n".join(lines[:begin_at]))
    unmet = _unmet(
        ("offers Yes, show them again", "`Yes, show them again`" in before_begin),
        ("asks whatever write_mode, --focus and --no-focus say",
         "whatever `write_mode` is and whether `--focus`, `--no-focus` or neither was given"
         in before_begin),
        ("shows the session count and the projected turn count",
         "the number of sessions (`len(sids)`)" in before_begin
         and "`turns_total`" in before_begin),
        ("a non-interactive run stops with nothing written",
         "`--refile` needs an interactive session" in before_begin),
        ("serves as the batch-head confirmation under explicit",
         "this question is also the batch-head confirmation" in before_begin),
        ("the summary carries a refiled turns line",
         "`refiled turns: <refiled_turns>`" in flat),
        ("counts refiled turns in the loop", "`refiled_turns`" in flat),
    )
    assert not unmet, (
        "a refile shows Stage1 every owned turn of the scope again, so the user is "
        f"asked once before anything is locked; unmet: {unmet}")


def test_wiki_ingest_docs_shows_the_proposed_pages_at_step_3a_before_stage2():
    _, body = _load_skill_md("wiki-ingest-docs")
    heading = re.search(r"^## Step 3a.*$", body, re.MULTILINE)
    section = _heading_section(body, r"^## Step 3a", 2)
    plan_at = body.find("ingest plan-fanout")
    stage2_at = body.find("subagent_type: llm-wiki:wiki-ingest-apply")
    unmet = _unmet(
        ("has a Step 3a heading", heading is not None),
        ("the step names the preview", "`preview`" in section),
        ("the step offers Yes, write these pages",
         "`Yes, write these pages`" in section),
        ("the step offers No, cancel for a single file", "`No, cancel`" in section),
        ("the step offers Skip this file", "`Skip this file`" in section),
        ("the step offers Stop the sweep", "`Stop the sweep`" in section),
        ("the step is not asked when this file's declaration says implicit",
         "`write_mode = implicit`" in section),
        ("the step is not asked after the head answer to write without showing",
         "`Yes, write without showing pages`" in section),
        ("the step never asks in the chat", "do NOT ask in the chat" in section),
        ("the step lists what cancels before it asks",
         0 <= section.find("Anything else cancels:") < section.find("Ask one question")),
        ("the step takes new-or-overwrite from the exists value",
         "`exists`" in section and "overwrites an existing page" in section),
        ("the step sits after plan-fanout and before the first Stage2 dispatch",
         heading is not None and 0 <= plan_at < heading.start() < stage2_at),
    )
    assert not unmet, (
        "a document ingest shows the pages Stage1 proposes before Stage2 runs, and the "
        f"case that skips the question is decided on the spot; unmet: {unmet}")


def test_wiki_ingest_docs_reads_write_mode_before_enumerate_and_the_first_begin():
    _, body = _load_skill_md("wiki-ingest-docs")
    step_zero = _flat(body[body.find("## Step 0 "):body.find("### Step 0a")])
    mode = _heading_section(body, r"^### Get `write_mode` before the first `begin`", 3)
    declare = 'uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki declare "$WIKI_ROOT"'
    declare_at = body.find(declare)
    unmet = _unmet(
        ("the declare line appears once", body.count(declare) == 1),
        ("it comes after the root is resolved and before the first begin",
         0 <= body.find("resolve-root") < declare_at < body.find("ingest begin")),
        ("a write_mode= in the arguments is used first",
         "If `$ARGUMENTS` carries `write_mode=...`" in mode),
        ("only implicit skips the questions", "Only `implicit` skips" in mode),
        ("an asking run with no question tool stops before enumerate and begin",
         "stop now, before `enumerate` and before `begin`" in mode),
        ("a value read here is not passed to begin as an override",
         "a value read here is not an override" in mode),
        ("Step 0 states the order of a run", "Order of a run:" in step_zero),
    )
    assert not unmet, (
        "whether the run asks is needed before enumerate and the first begin, and begin "
        f"must still resolve and declare it itself; unmet: {unmet}")


def test_wiki_ingest_docs_asks_a_glob_run_its_head_question_and_counts_no_skip_as_a_failure():
    _, body = _load_skill_md("wiki-ingest-docs")
    flat = _flat(body)
    loop = _heading_section(body, r"^### Step 0b", 3)
    unmet = _unmet(
        ("the head question offers to show each file's pages",
         "`Yes, show each file's pages before writing`" in loop),
        ("the head question offers to write without showing pages",
         "`Yes, write without showing pages`" in loop),
        ("the head question offers No, cancel", "`No, cancel`" in loop),
        ("the head question belongs to a glob run only",
         "belongs to a glob / directory run only" in loop),
        ("a single-file run asks only at Step 3a", "its one question is Step 3a" in loop),
        ("the head answer is kept for the whole loop under a name",
         "`show_pages`" in loop),
        ("the input-set question is not asked again per file",
         "do NOT ask the input-set question again" in loop),
        ("the chat is no longer a way to ask the head question",
         "ask in the chat: print the question" not in flat),
        ("a skip or a stop at Step 3a is no failure",
         "A file the user skips or stops at Step 3a is not a failure" in loop),
        ("the summary gets a second line for skipped and stopped files",
         "`skipped by you: <n> / stopped at: <file> / not started: <u>`" in loop),
    )
    assert not unmet, (
        "the head question is about the input set and how output is shown, and a file "
        f"the user skips is not counted as failed; unmet: {unmet}")


def test_wiki_reads_is_user_only_and_reads_the_running_session():
    frontmatter, body = _load_skill_md("wiki-reads")
    assert _name(frontmatter, "wiki-reads") == "wiki-reads"
    assert "disable-model-invocation: true" in frontmatter, (
        "/wiki-reads is a user-only command: the model must not start it on its own")
    assert "allowed-tools: Bash(uv run *)" in frontmatter, (
        "/wiki-reads needs the shell for the verb and nothing else")
    assert "${CLAUDE_SESSION_ID}" in body, (
        "/wiki-reads must take the running session id from the skill-template substitution")
    assert "bin/llmwiki reads \"$WIKI_ROOT\" --sid" in body, (
        "/wiki-reads must run the code-owned reads verb on the resolved wiki root")


@pytest.mark.parametrize("skill_dir", _WRITE_SKILLS)
def test_write_skills_pass_the_wiki_root_to_the_stage2_worker(skill_dir):
    _, body = _load_skill_md(skill_dir)
    passed = _paragraph_containing(body, "Pass each")
    unmet = _unmet(
        ("the paragraph that hands the worker its input exists", bool(passed)),
        ("it hands over the wiki root", "`$WIKI_ROOT`" in passed),
        ("it limits the worker to the pages of its own cluster",
         "only the pages of its own cluster" in passed),
    )
    assert not unmet, (
        "the worker reads the existing page at the wiki root, which it can only do "
        f"when it is told where the wiki root is; unmet: {unmet}")


_CC_BRACE_WITH_QUOTE = re.compile(r"\{[^}]*['\"]")


def _cc_mask_quoted_braces(command):
    out = []
    single = double = backtick = False
    word_start = True
    i = 0
    while i < len(command):
        ch = command[i]
        nxt = command[i + 1] if i + 1 < len(command) else ""
        if backtick:
            if ch == "\\" and nxt in "`\\$" and nxt:
                out += [ch, nxt]
                i += 2
                continue
            if ch == "`":
                backtick = False
            out.append(" " if ch == "{" else ch)
        elif single:
            if ch == "'":
                single = False
            out.append(" " if ch == "{" else ch)
        elif double:
            if ch == "\\" and nxt in '"\\`' and nxt:
                out += [ch, nxt]
                i += 2
                continue
            if ch == "`":
                backtick = True
                out.append(ch)
            else:
                if ch == '"':
                    double = False
                out.append(" " if ch == "{" else ch)
        elif ch == "\\" and nxt:
            out += [ch, nxt]
            word_start = word_start and nxt == "\n"
            i += 2
            continue
        elif ch == "#" and word_start:
            while i < len(command) and command[i] != "\n":
                out.append(command[i])
                i += 1
            word_start = True
            continue
        elif ch == "`":
            backtick = True
            word_start = False
            out.append(ch)
        else:
            if ch == "'":
                single = True
            elif ch == '"':
                double = True
            word_start = ch in " \t\n;|&()<>"
            out.append(ch)
        i += 1
    return "".join(out)


def test_cc_mask_keeps_unquoted_braces_and_blanks_quoted_ones():
    assert _CC_BRACE_WITH_QUOTE.search(_cc_mask_quoted_braces('x || { echo "stop"; }')), (
        "a group whose body holds a quote must be caught")
    assert _CC_BRACE_WITH_QUOTE.search(_cc_mask_quoted_braces('cmd ${T:+--title="$T"}')), (
        "an unquoted conditional expansion holding a quote must be caught")
    assert not _CC_BRACE_WITH_QUOTE.search(_cc_mask_quoted_braces('cmd --sid "${SID}" "$X"')), (
        "a brace inside double quotes must not be caught")
    assert not _CC_BRACE_WITH_QUOTE.search(_cc_mask_quoted_braces('cmd ${ROOT}/bin "$X"')), (
        "an unquoted brace closed before any quote must not be caught")


def test_skill_commands_pass_claude_codes_brace_with_quote_check():
    blocks = _bash_blocks()
    flagged = [(skill, block.split("\n")[0]) for skill, block in blocks
               if _CC_BRACE_WITH_QUOTE.search(_cc_mask_quoted_braces(block))]
    assert blocks and not flagged, (
        "no command block may put a quote between an unquoted { and its }, "
        f"or Claude Code refuses to run it; flagged: {flagged}")
