import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

_HOOK = (
    Path(__file__).resolve().parents[1] / "hooks" / "wiki_marker_inject.py"
)

if not _HOOK.exists():
    pytest.skip(
        "hooks/wiki_marker_inject.py is CC-only; not present in this harness",
        allow_module_level=True,
    )


def _run(cwd: Path, prompt: str = "hello", session_id: str = "", env=None):
    payload = {"cwd": str(cwd), "prompt": prompt}
    if session_id:
        payload["session_id"] = session_id
    return subprocess.run(
        [sys.executable, str(_HOOK)],
        input=json.dumps(payload), capture_output=True, text=True,
        encoding="utf-8", timeout=30, env=env,
    )


def _ctx(r):
    return json.loads(r.stdout)["hookSpecificOutput"]["additionalContext"]


def _make_wiki(path: Path):
    path.mkdir(parents=True, exist_ok=True)
    (path / ".llmwiki").write_text("version: 1\nschema: SCHEMA.md\n", encoding="utf-8")


def _write_state(cwd: Path, project: str, name: str):
    state_dir = cwd / "_projects" / "_state"
    state_dir.mkdir(parents=True, exist_ok=True)
    (state_dir / name).write_text(json.dumps({"project": project}), encoding="utf-8")


def test_emits_wiki_active_when_marker_present(tmp_path):
    (tmp_path / ".llmwiki").write_text("version: 1\nschema: SCHEMA.md\n", encoding="utf-8")
    r = _run(tmp_path)
    assert r.returncode == 0
    ctx = _ctx(r)
    assert "wiki-active" in ctx
    assert json.loads(r.stdout)["hookSpecificOutput"]["hookEventName"] == "UserPromptSubmit"


def test_empty_exit_when_dormant(tmp_path):
    r = _run(tmp_path)
    assert r.returncode == 0
    assert r.stdout.strip() == ""


def test_on_emits_wiki_on_leading_line_directive(tmp_path):
    _make_wiki(tmp_path)
    ctx = _ctx(_run(tmp_path, session_id="sid-a"))
    assert "[wiki:on]" in ctx
    assert "wiki-active" in ctx


def test_off_suppresses_injection_and_emits_off_notice(tmp_path):
    _make_wiki(tmp_path)
    ctx = _ctx(_run(tmp_path, prompt="please wiki:off now", session_id="sid-a"))
    assert "[wiki:off]" in ctx
    assert "wiki-active" not in ctx
    assert "active wiki:" not in ctx, "the discovery line is suppressed entirely while off"


def test_toggle_is_sticky_and_reversible(tmp_path):
    _make_wiki(tmp_path)
    _run(tmp_path, prompt="wiki:off", session_id="sid-a")
    ctx_still_off = _ctx(_run(tmp_path, prompt="hello", session_id="sid-a"))
    assert "[wiki:off]" in ctx_still_off
    ctx_back_on = _ctx(_run(tmp_path, prompt="wiki:on", session_id="sid-a"))
    assert "wiki-active" in ctx_back_on
    assert "[wiki:on]" in ctx_back_on


def test_new_session_starts_on_despite_other_session_off(tmp_path):
    _make_wiki(tmp_path)
    _run(tmp_path, prompt="wiki:off", session_id="sid-a")
    ctx = _ctx(_run(tmp_path, prompt="hello", session_id="sid-b"))
    assert "wiki-active" in ctx


def test_toggle_ignored_when_unresolved(tmp_path):
    r = _run(tmp_path, prompt="wiki:off", session_id="sid-a")
    assert r.returncode == 0
    assert r.stdout.strip() == ""


def test_pj_scope_injects_coexistence_guide(tmp_path, monkeypatch):
    proot = tmp_path / "roots"
    _make_wiki(proot / "myproj" / "wiki")
    _write_state(tmp_path, "myproj", name="sid-a.json")
    env = dict(os.environ, TASKFLOW_PROJECT_ROOTS=str(proot))
    r = _run(tmp_path, prompt="hello", session_id="sid-a", env=env)
    ctx = _ctx(r)
    assert "[wiki<->taskflow]" in ctx


def test_cwd_scope_has_no_coexistence_guide(tmp_path):
    _make_wiki(tmp_path)
    ctx = _ctx(_run(tmp_path, session_id="sid-a"))
    assert "[wiki<->taskflow]" not in ctx
    assert "wiki-active" in ctx


def test_marker_present_emits_file_tag_fea_and_slug_variants(tmp_path):
    _make_wiki(tmp_path)

    ctx_slug = _ctx(_run(tmp_path, prompt="answer this llm-wiki:file=mypage", session_id="sid-a"))
    assert "[llm-wiki:file]" in ctx_slug
    assert "FE-A path (wiki-query SKILL Step 3)" in ctx_slug
    assert "Target page name is `mypage` -> `wiki/derived/mypage.md`" in ctx_slug

    ctx_noslug = _ctx(_run(tmp_path, prompt="answer this llm-wiki:file", session_id="sid-b"))
    assert "[llm-wiki:file]" in ctx_noslug
    assert "FE-A path (wiki-query SKILL Step 3)" in ctx_noslug
    assert "No slug given: generate the page name from the answer content" in ctx_noslug


def test_skill_md_references_file_marker_tag():
    skill_md = _HOOK.resolve().parents[1] / "skills" / "wiki-query" / "SKILL.md"
    assert "[llm-wiki:file]" in skill_md.read_text(encoding="utf-8"), (
        "the wiki-query skill and the hook share this tag literal; changing one "
        "without the other breaks the filing path"
    )


def test_injection_gives_the_search_command_for_the_resolved_root(tmp_path):
    _make_wiki(tmp_path)
    ctx = _ctx(_run(tmp_path, session_id="sid-a"))
    command = f'"{_HOOK.parents[1].as_posix()}/bin/llmwiki" search "{tmp_path.as_posix()}" --q'
    assert command in ctx, "the injection must carry the exact search command for the resolved root"
    for needle in ("relative", "Grep", "subagent", "read-grounding (implicit)"):
        assert needle in ctx, f"the injection must mention {needle!r}"


def test_off_plus_marker_reports_dropped(tmp_path):
    _make_wiki(tmp_path)
    ctx = _ctx(_run(tmp_path, prompt="wiki:off please file this llm-wiki:file", session_id="sid-a"))
    assert "[wiki:off]" in ctx
    assert "DROPPED because wiki is OFF" in ctx
    assert "Re-send `wiki:on`" in ctx


_INERT_CONFIG_VARIANTS = [
    ("scoped", "implicit"),
    ("manual", "implicit"),
    ("always", "implicit"),
    ("scoped", "explicit"),
]


def _schema_with(activation_scope: str, read_grounding: str) -> str:
    return (
        "---\nconfig:\n"
        f"  activation_scope: {activation_scope}\n"
        f"  read_grounding: {read_grounding}\n"
        "---\n"
    )


@pytest.mark.parametrize("scope", ["cwd", "pj"])
@pytest.mark.parametrize("prompt", ["hello", "answer this llm-wiki:file=page-x"])
def test_inert_config_keys_do_not_change_hook_output(tmp_path, scope, prompt):
    if scope == "pj":
        proot = tmp_path / "roots"
        wiki = proot / "myproj" / "wiki"
        _make_wiki(wiki)
        _write_state(tmp_path, "myproj", name="sid-a.json")
        env = dict(os.environ, TASKFLOW_PROJECT_ROOTS=str(proot))
    else:
        wiki = tmp_path
        _make_wiki(wiki)
        env = None

    def ctx_for(config, sent=prompt):
        (wiki / "SCHEMA.md").write_text(_schema_with(*config), encoding="utf-8")
        return _ctx(_run(tmp_path, prompt=sent, session_id="sid-a", env=env))

    baseline = ctx_for(_INERT_CONFIG_VARIANTS[0])
    assert f"(scope: {scope})" in baseline, "the fixture must resolve in the intended scope"
    for config in _INERT_CONFIG_VARIANTS[1:]:
        assert ctx_for(config) == baseline, (
            f"config {config!r} changed the hook output; the keys are documented "
            "INERT in README, USER_GUIDE and templates/SCHEMA.md; implementing "
            "either must update those and this test"
        )
    assert ctx_for(_INERT_CONFIG_VARIANTS[0], sent="wiki:off") != baseline, (
        "the comparison must be able to see a real difference: wiki:off changes the output"
    )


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


def _unmet(*checks):
    return [label for label, holds in checks if not holds]


def test_injection_explains_the_closed_mark_set_in_one_line(tmp_path):
    _make_wiki(tmp_path)
    ctx = _ctx(_run(tmp_path, session_id="sid-a"))
    off_ctx = _ctx(_run(tmp_path, prompt="wiki:off", session_id="sid-a"))
    lines = ctx.split("\n")
    on_index = next((i for i, line in enumerate(lines)
                     if line.startswith("[wiki:on]")), None)
    marks_index = lines.index(_READER_LINE) if _READER_LINE in lines else None
    parts = ctx.split("A subagent does not receive this context", 1)
    subagent_sentence = parts[1].split("\n", 1)[0] if len(parts) == 2 else ""
    unmet = _unmet(
        ("the explanation is carried as exactly one line",
         lines.count(_READER_LINE) == 1),
        ("the explanation comes before the display directive",
         marks_index is not None and on_index is not None
         and marks_index < on_index),
        ("the subagent sentence hands over the [wiki-marks] line",
         "[wiki-marks] line" in subagent_sentence),
        ("nothing is explained while the wiki is switched off",
         "[wiki-marks]" not in off_ctx),
    )
    assert not unmet, (
        "the injection must explain the closed mark set in one line that "
        f"continues the reading guidance; unmet: {unmet}")


def test_pj_split_guide_names_verified_findings_as_what_to_file(tmp_path):
    proot = tmp_path / "roots"
    _make_wiki(proot / "myproj" / "wiki")
    _write_state(tmp_path, "myproj", name="sid-a.json")
    env = dict(os.environ, TASKFLOW_PROJECT_ROOTS=str(proot))
    ctx = _ctx(_run(tmp_path, prompt="hello", session_id="sid-a", env=env))
    unmet = _unmet(
        ("the fixture resolves in the pj scope", "[wiki<->taskflow]" in ctx),
        ("the guide names verified findings", "verified findings" in ctx),
        ("the guide no longer names reusable findings",
         "reusable findings" not in ctx),
    )
    assert not unmet, (
        "the filing proposal must name the same class the distillation keeps, "
        f"or exploratory output gets proposed as a finding; unmet: {unmet}")
