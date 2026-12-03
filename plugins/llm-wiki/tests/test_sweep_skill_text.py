import shlex

import pytest

from llmwiki.ingest import sweep

from test_skill_command_surface import (
    _bash_blocks, _flat, _load_skill_md, _unmet,
)

SWEEP_SKILLS = ["wiki-ingest-docs", "wiki-ingest-sessions"]
VALUES = {
    "${CLAUDE_PLUGIN_ROOT}": "/plugin-root",
    "$WIKI_ROOT": "/wiki-root",
    "$WIKI_SCOPE": "scope-value",
    "$SID": "sid-0001",
    "$PJ": "pj-value",
    "$FOCUS": "retry and backoff",
    "$DOC_TYPE": "spec",
    "$EXTERNAL": "https://example.test/doc",
    "$WRITE_MODE": "implicit",
    "$APPLY_FANOUT_K": "5",
    "$SOURCE": "docs/*.md",
    "$ANSWER": "yes",
}
FLAGS = {
    "wiki-ingest-sessions": (sweep._SESSIONS_FLAGS_VALUE, sweep._SESSIONS_FLAGS_BARE),
    "wiki-ingest-docs": (sweep._DOCS_FLAGS_VALUE, sweep._DOCS_FLAGS_BARE),
}


def block_lines(skill_dir, verb, nth=0):
    found = [block for skill, block in _bash_blocks()
             if skill == skill_dir and f"ingest {verb}" in block]
    assert len(found) > nth, f"{skill_dir}: no command block {nth} runs `ingest {verb}`"
    return [line.strip().rstrip("\\").strip() for line in found[nth].splitlines()]


def substitute(text):
    for var in sorted(VALUES, key=len, reverse=True):
        text = text.replace(var, VALUES[var])
    return text


def sweep_argv(skill_dir, verb, keep):
    lines = block_lines(skill_dir, verb)
    head, rest = lines[:2], lines[2:]
    chosen = [line for line in rest
              if any(line.startswith(f"--{flag}") for flag in keep)]
    tokens = shlex.split(substitute(" ".join(head + chosen)))
    return tokens[tokens.index(verb) + 1:]


@pytest.mark.parametrize("selector,expected", [
    ("workspace", ""), ("pj", "pj-value"), ("scope", "scope-value"),
])
def test_sweep_start_selector_lines_reach_the_driver_as_one_flag_each(selector, expected):
    value, bare = FLAGS["wiki-ingest-sessions"]
    argv = sweep_argv("wiki-ingest-sessions", "sweep-start", [selector])
    pos, opts = sweep._parse("sweep-start", argv, value, bare)
    assert pos == ["/wiki-root"], (
        "the wiki root must be the only positional: a space-separated value would "
        f"land here and its flag arrive empty; argv {argv!r}")
    assert opts == {selector: expected, "sid": "sid-0001", "items": "sessions"}


@pytest.mark.parametrize("skill_dir", SWEEP_SKILLS)
def test_sweep_start_optional_lines_are_flags_the_driver_accepts(skill_dir):
    value, bare = FLAGS[skill_dir]
    optional = [line for line in block_lines(skill_dir, "sweep-start")[2:]
                if line.startswith("--")]
    assert optional, f"{skill_dir}: the sweep-start block lists no optional line"
    names = [line[2:].split("=", 1)[0] for line in optional]
    for name in names:
        assert name in value or name in bare, (
            f"{skill_dir}: --{name} is not a flag sweep-start accepts for this run")
    keep = [n for n in names if n not in ("pj", "scope")]
    pos, opts = sweep._parse(
        "sweep-start", sweep_argv(skill_dir, "sweep-start", keep), value, bare)
    assert pos == ["/wiki-root"] and set(keep) <= set(opts)


def test_documents_never_carry_kind_and_sessions_never_carry_the_docs_flags():
    docs = block_lines("wiki-ingest-docs", "sweep-start")
    sessions = block_lines("wiki-ingest-sessions", "sweep-start")
    assert not any("--kind" in line for line in docs + sessions)
    assert not any("--external" in line or "--source" in line for line in sessions)


@pytest.mark.parametrize("skill_dir", SWEEP_SKILLS)
def test_sweep_next_commands_parse_with_the_flags_the_driver_accepts(skill_dir):
    seen = []
    for skill, block in _bash_blocks():
        if skill != skill_dir or "ingest sweep-next" not in block:
            continue
        text = substitute(" ".join(l.strip().rstrip("\\") for l in block.splitlines()))
        tokens = shlex.split(text)
        argv = tokens[tokens.index("sweep-next") + 1:]
        pos, opts = sweep._parse("sweep-next", argv, sweep._NEXT_FLAGS_VALUE,
                                 sweep._NEXT_FLAGS_BARE)
        assert pos == ["/wiki-root"] and opts["sid"] == "sid-0001"
        seen.append(sorted(set(opts) - {"sid"}))
    assert sorted(seen) == [[], ["answer"], ["cancel"]], (
        f"{skill_dir}: expected one plain, one --answer and one --cancel command; "
        f"found {seen!r}")


@pytest.mark.parametrize("skill_dir", SWEEP_SKILLS)
def test_sweep_skills_run_no_per_item_verb(skill_dir):
    forbidden = ("ingest begin", "ingest plan-fanout", "ingest apply-finish",
                 "ingest finish", "ingest enumerate", "ingest session-plan",
                 "ingest project-batch")
    offenders = [block.splitlines()[0] for skill, block in _bash_blocks()
                 if skill == skill_dir and any(w in block for w in forbidden)]
    assert not offenders, (
        f"the loop is the code's: {skill_dir} must not run a per-item verb; "
        f"found {offenders!r}")


@pytest.mark.parametrize("skill_dir", SWEEP_SKILLS)
def test_sweep_skills_state_the_execution_discipline_the_code_relies_on(skill_dir):
    _, body = _load_skill_md(skill_dir)
    flat = _flat(body)
    unmet = _unmet(
        ("never delegate", "**NEVER delegate" in flat),
        ("never script", "**NEVER script" in flat),
        ("never parse stdout with tools",
         "**NEVER parse driver stdout with tools.**" in flat),
        ("never change an action", "**NEVER change an action.**" in flat),
        ("runs the dispatch in the foreground", "`run_in_background` false" in flat),
        ("names the capture hook as the saver of replies",
         "capture hook saves it" in flat),
        ("the last prompt line is kept", "the last line of the prompt kept" in flat),
        ("lose your place -> --pending", "`--pending`" in flat),
        ("never hand-clear a transaction",
         "**NEVER hand-clear a stuck transaction.**" in flat),
        ("the question is asked once, by the code",
         "do NOT ask it again yourself" in flat
         and "ask nothing the code did not hold" in flat),
        ("only implicit skips the questions", "only `implicit` skips" in flat),
        ("ends a sweep that cannot be answered", "`--cancel`" in flat),
        ("follows the residue rule on a stopped action",
         "Transaction-residue rule \u2014 stop and report" in flat),
    )
    assert not unmet, f"{skill_dir}: unmet: {unmet}"


def test_the_sweep_skills_have_no_write_tool_because_a_hook_saves_replies():
    for skill_dir in SWEEP_SKILLS:
        frontmatter, _ = _load_skill_md(skill_dir)
        tools = next(line for line in frontmatter.splitlines()
                     if line.startswith("allowed-tools:"))
        assert "Write" not in tools, (
            f"{skill_dir}: stage replies are saved by the capture hook")
        assert "Agent" in tools
    frontmatter, _ = _load_skill_md("wiki-file")
    assert "Write" in next(line for line in frontmatter.splitlines()
                           if line.startswith("allowed-tools:")), (
        "/wiki-file still saves its manifests itself")


def test_the_sessions_skill_forwards_refile_and_says_a_refile_needs_an_interactive_session():
    frontmatter, body = _load_skill_md("wiki-ingest-sessions")
    description = next(line for line in frontmatter.splitlines()
                       if line.startswith("description:"))
    flat = _flat(body)
    unmet = _unmet(
        ("description usage lists [--refile]", "[--refile]" in description),
        ("the sweep-start block has a --refile line",
         "--refile" in block_lines("wiki-ingest-sessions", "sweep-start")),
        ("--refile is written only when the user passed it",
         "Write `--refile` and `--no-focus` only when the user passed them" in flat),
        ("a refile run needs an interactive session",
         "a `--refile` run always needs one" in flat),
        ("--refile is a bare flag the driver accepts",
         "refile" in sweep._SESSIONS_FLAGS_BARE),
    )
    assert not unmet, f"unmet: {unmet}"


def test_the_docs_skill_names_the_no_question_tool_flag_and_never_asks_in_the_chat():
    _, body = _load_skill_md("wiki-ingest-docs")
    flat = _flat(body)
    lines = block_lines("wiki-ingest-docs", "sweep-start")
    unmet = _unmet(
        ("the block has the --no-question-tool line", "--no-question-tool" in lines),
        ("the flag is written when there is no question tool",
         "Write `--no-question-tool` when your environment gives you no tool" in flat),
        ("a transaction may be open so it never asks in the chat",
         "do NOT ask in the chat" in flat),
        ("the glob token is passed double-quoted", '--source="$SOURCE"' in lines),
        ("every command runs from the same working directory",
         "run every command of this skill from the same directory" in flat),
        ("the driver decides single file or glob", "do not infer it" in flat),
    )
    assert not unmet, f"unmet: {unmet}"
