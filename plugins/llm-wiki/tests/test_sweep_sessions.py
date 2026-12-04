import re
from pathlib import Path

import pytest

from llmwiki.ingest import ingest_driver as drv
from llmwiki.ingest.ledger import LEDGER_NAME

from sweep_support import (
    SID, install_session_fakes, item_of, make_wiki, nxt, play, residue,
    stage1_reply, stage2_reply, start_sessions, sweep_dirs,
)

SIDS = ["sid-aaa", "sid-bbb"]
WARNING_N2 = (
    "No save target named. All 2 sessions will be distilled without a focus: "
    "any approved decision or verified finding in them may be filed. "
    "Every turn of a processed session is recorded as filed whatever the focus, "
    "so running again later with another focus finds nothing new in that session "
    "unless you add --refile, which shows those turns to Stage1 again. "
    'To limit what is filed, run again with --focus "<subject or kind>"; '
    'to go ahead without a target, choose "Proceed without a target".'
)
LEDGER_SENTENCE = (
    "Every turn of a processed session is recorded as filed whatever the focus, "
    "so running again later with another focus finds nothing new in that session "
    "unless you add --refile, which shows those turns to Stage1 again."
)


def s1(entry):
    return stage1_reply(item_of(entry), tier="wiki/derived")


def s2(entry):
    return stage2_reply(re.findall(r"^- (\S+)$", entry["prompt"], re.M))


@pytest.fixture
def implicit(tmp_path, monkeypatch):
    root = make_wiki(tmp_path)
    monkeypatch.chdir(tmp_path)
    calls = install_session_fakes(
        monkeypatch, SIDS, ledger_skipped={"sid-aaa": 3, "sid-bbb": 4})
    return root, calls


def run(capsys, root, *flags, answers=None, stage1=s1, stage2=s2):
    rc, action, _ = start_sessions(capsys, root, *flags)
    return play(capsys, root, rc, action, stage1=stage1, stage2=stage2,
                answers=answers)


def test_sessions_sweep_reports_the_counters_and_the_path_b_lines(implicit, capsys):
    root, calls = implicit
    rc, action = run(capsys, root, "--no-focus")
    assert rc == 0 and action["action"] == "done"
    report = action["report"]
    assert "2 total / 2 succeeded / 0 failed / 0 dedup-skipped" in report
    assert "resolved sessions: 2 (scope: pj)" in report
    assert "ledger-skipped turns: 7" in report
    assert "focus: none" in report
    assert not any(line.startswith("refiled turns:") for line in report)
    assert (root / "wiki" / "derived" / "sid-aaa.md").is_file()
    assert (root / "wiki" / "derived" / "sid-bbb.md").is_file()
    assert residue(root) == [] and sweep_dirs() == []


def test_summary_lines_come_in_the_order_the_skill_always_promised(implicit, capsys):
    root, calls = implicit
    rc, action = run(capsys, root, "--focus=retry and backoff")
    report = action["report"]
    tail = report[report.index("2 total / 2 succeeded / 0 failed / 0 dedup-skipped"):]
    assert tail[:4] == [
        "2 total / 2 succeeded / 0 failed / 0 dedup-skipped",
        "resolved sessions: 2 (scope: pj)",
        "ledger-skipped turns: 7",
        "focus: retry and backoff"]


def test_stage1_prompt_for_a_session_pins_the_transcript_derived_tier_and_the_reread_sentence(implicit, capsys):
    root, calls = implicit
    rc, action, _ = start_sessions(capsys, root, "--focus=retry and backoff")
    entry = action["dispatch"][0]
    prompt = entry["prompt"]
    assert "doc_type: transcript" in prompt and "skip classification" in prompt
    assert "under wiki/derived/" in prompt
    assert "retry and backoff" in prompt
    assert "Before returning, reread each proposed line as a reader who has not seen this conversation." in prompt
    assert "empty proposal" not in prompt
    assert prompt.splitlines()[-1].startswith("llmwiki-capture: ")
    assert "catalog_path: " in prompt and "raw_rel_path: " in prompt


def test_selectors_reach_session_plan_unchanged(implicit, capsys):
    root, calls = implicit
    start_sessions(capsys, root, "--pj=alpha", "--scope=pj", "--no-focus")
    plan = calls["plan"][0]
    assert plan["pj"] == "alpha" and plan["scope"] == "pj"
    assert plan["workspace"] is False and plan["sid"] == SID
    assert calls["batch"] == [SIDS]


def test_sweep_start_narrows_both_session_scans_to_the_planned_sids(implicit, capsys):
    root, calls = implicit
    start_sessions(capsys, root, "--pj=alpha", "--no-focus")
    assert calls["plan"][0]["_narrow_scan"] is True
    assert calls["batch_narrow"] == [True]


def test_workspace_selector_is_a_bare_flag(implicit, capsys):
    root, calls = implicit
    start_sessions(capsys, root, "--workspace", "--no-focus")
    assert calls["plan"][0]["workspace"] is True


def test_dedup_sid_counts_as_skipped_and_still_adds_its_ledger_skips(tmp_path, monkeypatch, capsys):
    root = make_wiki(tmp_path)
    monkeypatch.chdir(tmp_path)
    install_session_fakes(monkeypatch, SIDS, same_markdown=True,
                          ledger_skipped={"sid-bbb": 6})
    rc, action = run(capsys, root, "--no-focus")
    report = action["report"]
    assert "2 total / 1 succeeded / 0 failed / 1 dedup-skipped" in report
    assert "ledger-skipped turns: 6" in report
    assert residue(root) == []


def test_refile_counts_refiled_turns_and_the_summary_gets_its_own_line(tmp_path, monkeypatch, capsys):
    root = make_wiki(tmp_path)
    monkeypatch.chdir(tmp_path)
    install_session_fakes(monkeypatch, SIDS, refiled={"sid-aaa": 2, "sid-bbb": 5})
    answers = []
    rc, action = run(capsys, root, "--no-focus", "--refile",
                     answers=lambda ask: answers.append(ask) or "yes")
    assert "refiled turns: 7" in action["report"]
    assert len(answers) == 1
    q = answers[0]["question"]
    assert "Sessions: 2" in q and "Projected turns: 5" in q
    assert [o["label"] for o in answers[0]["options"]] == [
        "Yes, show them again", "No, cancel"]
    assert answers[0]["no_tool"] == "chat"


@pytest.mark.parametrize("write_mode,flags,expected_ids", [
    ("explicit", [], ["target"]),
    ("explicit", ["--focus=x"], ["head"]),
    ("explicit", ["--no-focus"], ["head"]),
    ("explicit", ["--no-focus", "--refile"], ["refile"]),
    ("explicit", ["--refile"], ["target", "refile"]),
    ("implicit", [], ["target"]),
    ("implicit", ["--no-focus"], []),
    ("implicit", ["--focus=x"], []),
    ("implicit", ["--no-focus", "--refile"], ["refile"]),
])
def test_question_sequence_follows_write_mode_focus_and_refile(
        tmp_path, monkeypatch, capsys, write_mode, flags, expected_ids):
    root = make_wiki(tmp_path, write_mode=write_mode)
    monkeypatch.chdir(tmp_path)
    install_session_fakes(monkeypatch, SIDS, write_mode=write_mode)
    asked = []

    def answers(ask):
        asked.append(ask)
        return next(o["answer"] for o in ask["options"]
                    if o["answer"] not in ("cancel",))

    rc, action = run(capsys, root, *flags, answers=answers)
    kinds = []
    for ask in asked:
        q = ask["question"]
        if q.startswith("No save target named."):
            kinds.append("target")
        elif q.startswith("A refile shows Stage1"):
            kinds.append("refile")
        else:
            kinds.append("head")
    assert kinds == expected_ids
    assert action["action"] == "done"
    assert "2 total / 2 succeeded / 0 failed / 0 dedup-skipped" in action["report"]


def test_no_target_warning_is_the_one_the_skill_always_carried(tmp_path, monkeypatch, capsys):
    root = make_wiki(tmp_path, write_mode="implicit")
    monkeypatch.chdir(tmp_path)
    install_session_fakes(monkeypatch, SIDS)
    rc, action, _ = start_sessions(capsys, root)
    ask = action["ask"]
    assert ask["question"] == WARNING_N2
    assert [o["label"] for o in ask["options"]] == ["Proceed without a target", "Cancel"]
    assert ask["no_tool"] == "chat" and ask["cancel_answer"] == "cancel"
    assert residue(root) == [], "the question comes before anything is locked"


def test_explicit_no_target_question_carries_scope_pattern_and_count(tmp_path, monkeypatch, capsys):
    root = make_wiki(tmp_path, write_mode="explicit")
    monkeypatch.chdir(tmp_path)
    install_session_fakes(monkeypatch, SIDS, write_mode="explicit")
    rc, action, _ = start_sessions(capsys, root)
    q = action["ask"]["question"]
    assert q.startswith(WARNING_N2)
    assert "scope: pj; pattern: state/*.json; sessions: 2" in q


def test_no_focus_prints_the_first_three_sentences_and_goes_on(implicit, capsys):
    root, calls = implicit
    rc, action, _ = start_sessions(capsys, root, "--no-focus")
    assert action["action"] == "dispatch"
    joined = "\n".join(action["report"])
    assert WARNING_N2.rsplit(" To limit what is filed", 1)[0] in joined
    assert "To limit what is filed" not in joined


def test_focus_prints_the_focus_and_the_ledger_sentence(implicit, capsys):
    root, calls = implicit
    rc, action, _ = start_sessions(capsys, root, "--focus=retry and backoff")
    assert action["action"] == "dispatch"
    assert "focus: retry and backoff" in action["report"]
    assert LEDGER_SENTENCE in action["report"]
    assert not any(line.startswith("No save target named.") for line in action["report"])


def test_explicit_head_question_with_a_focus_carries_the_ledger_sentence(tmp_path, monkeypatch, capsys):
    root = make_wiki(tmp_path, write_mode="explicit")
    monkeypatch.chdir(tmp_path)
    install_session_fakes(monkeypatch, SIDS, write_mode="explicit")
    rc, action, _ = start_sessions(capsys, root, "--focus=retry")
    q = action["ask"]["question"]
    assert "focus: retry" in q and LEDGER_SENTENCE in q
    assert [o["label"] for o in action["ask"]["options"]] == [
        "Yes, run the sweep", "No, cancel"]


def test_write_mode_override_beats_the_plan_value(tmp_path, monkeypatch, capsys):
    root = make_wiki(tmp_path, write_mode="explicit")
    monkeypatch.chdir(tmp_path)
    install_session_fakes(monkeypatch, SIDS, write_mode="explicit")
    rc, action, _ = start_sessions(capsys, root, "--no-focus", "--write_mode=implicit")
    assert action["action"] == "dispatch", "implicit override skips the head question"


def test_cancelling_a_pre_loop_question_deletes_the_turn_files_and_locks_nothing(tmp_path, monkeypatch, capsys):
    root = make_wiki(tmp_path, write_mode="explicit")
    monkeypatch.chdir(tmp_path)
    install_session_fakes(monkeypatch, SIDS, write_mode="explicit")
    rc, action, _ = start_sessions(capsys, root)
    rc, out, _ = nxt(capsys, root, "--answer=cancel")
    assert rc == 0 and out["action"] == "done"
    assert sweep_dirs() == [] and residue(root) == []
    assert not any((root / "raw").rglob("*.md"))


def test_turn_files_live_inside_the_sweep_dir_and_go_with_it(implicit, capsys):
    root, calls = implicit
    rc, action, _ = start_sessions(capsys, root, "--no-focus")
    d = sweep_dirs()[0]
    assert (d / "turns" / "sid-aaa.json").is_file()
    rc, action = play(capsys, root, rc, action, stage1=s1, stage2=s2)
    assert sweep_dirs() == []


def test_begin_gets_each_sid_its_own_turn_file_and_the_batch_output_dir(implicit, capsys, monkeypatch):
    root, calls = implicit
    seen = []
    real = drv.begin

    def begin(wiki_root, source, **kw):
        seen.append((source, kw))
        return real(wiki_root, source, **kw)

    monkeypatch.setattr(drv, "begin", begin)
    rc, action = run(capsys, root, "--no-focus", "--doc_type=transcript",
                     "--apply_fanout_k=5")
    assert [s for s, _ in seen] == SIDS
    for source, kw in seen:
        assert kw["kind"] == "fe_b_prime"
        assert Path(kw["turns"]).name == f"{source}.json"
        assert Path(kw["out_dir"]).name.startswith("item-")
        assert kw["doc_type"] == "transcript" and kw["apply_fanout_k"] == "5"
        assert kw["write_mode"] is None and kw["refile"] is False


def test_failed_stage_for_one_sid_does_not_stop_the_next(implicit, capsys):
    root, calls = implicit

    def stage1(entry):
        return None if item_of(entry) == "sid-aaa" else s1(entry)

    rc, action = run(capsys, root, "--no-focus", stage1=stage1)
    assert "2 total / 1 succeeded / 1 failed / 0 dedup-skipped" in action["report"]
    assert not (root / "wiki" / "derived" / "sid-aaa.md").exists()
    assert (root / "wiki" / "derived" / "sid-bbb.md").is_file()
    assert residue(root) == []


def test_sessions_do_not_accept_the_docs_flags(implicit, capsys):
    root, calls = implicit
    for flag in ("--source=x", "--external=http://x", "--kind=fe_b"):
        rc, out, err = start_sessions(capsys, root, flag)
        assert rc == 64, flag
    assert sweep_dirs() == []


def test_session_plan_failure_exits_two_and_leaves_no_state(tmp_path, monkeypatch, capsys):
    root = make_wiki(tmp_path)
    monkeypatch.chdir(tmp_path)

    def session_plan(*a, **kw):
        raise drv.DriverError("session-plan matched zero sessions")

    monkeypatch.setattr(drv, "session_plan", session_plan)
    rc, out, err = start_sessions(capsys, root, "--no-focus")
    assert rc == 2 and "zero sessions" in err
    assert sweep_dirs() == []


def test_stale_sweep_dirs_are_pruned_like_the_other_driver_temp_dirs():
    assert drv.SWEEP_DIR_PREFIX in drv._PRUNABLE_TEMP_PREFIXES


def test_empty_plan_for_a_session_commits_zero_pages_without_a_stage2_dispatch(implicit, capsys):
    root, calls = implicit
    log = []
    rc, action, _ = start_sessions(capsys, root, "--no-focus")
    rc, action = play(
        capsys, root, rc, action,
        stage1=lambda e: stage1_reply(item_of(e), tier="wiki/derived", pages=[]),
        stage2=s2, log=log)
    assert all(a["dispatch"][0]["subagent_type"].endswith("extract")
               for a in log if a["action"] == "dispatch")
    assert "2 total / 2 succeeded / 0 failed / 0 dedup-skipped" in action["report"]
    assert any("0 pages (turns recorded as filed)" in line for line in action["report"])
    assert residue(root) == []


def test_a_dropped_dated_line_in_a_projection_page_is_carried_back_and_reported(implicit, capsys):
    root, calls = implicit
    (root / "wiki" / "derived").mkdir(parents=True)
    (root / "wiki" / "derived" / "sid-aaa.md").write_text(
        "# x\n\n- 2026-01-02: an earlier event\n", encoding="utf-8")
    rc, action = run(capsys, root, "--no-focus")
    assert "  CARRIED history wiki/derived/sid-aaa.md 1 of 1" in action["report"]
    assert not any("REJECTED" in line for line in action["report"])


def test_an_unknown_write_mode_value_asks_the_head_question(tmp_path, monkeypatch, capsys):
    root = make_wiki(tmp_path, write_mode="sometimes")
    monkeypatch.chdir(tmp_path)
    install_session_fakes(monkeypatch, SIDS, write_mode="sometimes")
    rc, action, _ = start_sessions(capsys, root, "--no-focus")
    assert action["action"] == "ask"
    assert action["ask"]["question"].startswith("Run the sweep?")


def test_refile_reaches_begin_and_a_reused_raw_is_reported_in_the_status_line(tmp_path, monkeypatch, capsys):
    root = make_wiki(tmp_path)
    monkeypatch.chdir(tmp_path)
    install_session_fakes(monkeypatch, SIDS, refiled={"sid-aaa": 2, "sid-bbb": 3})
    rc, action = run(capsys, root, "--no-focus")
    assert "2 total / 2 succeeded / 0 failed / 0 dedup-skipped" in action["report"]
    seen = []
    real = drv.begin
    monkeypatch.setattr(drv, "begin", lambda r, s, **kw: seen.append(kw["refile"]) or real(r, s, **kw))
    rc, action = run(capsys, root, "--no-focus", "--refile",
                     answers=lambda ask: "yes")
    assert seen == [True, True]
    assert any("refiled 2 turns on the existing raw" in line for line in action["report"])
    assert any("refiled 3 turns on the existing raw" in line for line in action["report"])
    assert residue(root) == []


def test_the_refile_question_comes_before_anything_is_locked(tmp_path, monkeypatch, capsys):
    root = make_wiki(tmp_path)
    monkeypatch.chdir(tmp_path)
    install_session_fakes(monkeypatch, SIDS)
    rc, action, _ = start_sessions(capsys, root, "--no-focus", "--refile")
    assert action["action"] == "ask" and residue(root) == []
    assert not any((root / "raw").rglob("*.md"))


def test_a_stage2_reply_that_drops_a_planned_page_leaves_that_sessions_turns_unrecorded(implicit, capsys):
    root, calls = implicit
    two_pages = lambda entry: stage1_reply(
        item_of(entry), tier="wiki/derived",
        pages=[f"wiki/derived/{item_of(entry)}-1.md", f"wiki/derived/{item_of(entry)}-2.md"])

    def drops_one_page_of_aaa(entry):
        pages = re.findall(r"^- (\S+)$", entry["prompt"], re.M)
        return stage2_reply(pages[:1] if "sid-aaa" in pages[0] else pages)

    rc, action = run(capsys, root, "--no-focus", stage1=two_pages, stage2=drops_one_page_of_aaa)
    report = action["report"]
    assert "2 total / 1 succeeded / 1 failed / 0 dedup-skipped" in report
    assert any("REJECTED cluster_pageset" in line and "omits planned rel_path" in line
               and "sid-aaa-2.md" in line for line in report)
    ledger_text = (root / LEDGER_NAME).read_text(encoding="utf-8")
    assert "h-sid-bbb" in ledger_text
    assert "h-sid-aaa" not in ledger_text, (
        "a rejected item records none of its turns as filed, so the next run offers them again")
    assert not list((root / "wiki" / "derived").glob("sid-aaa-*.md"))
    assert residue(root) == []
