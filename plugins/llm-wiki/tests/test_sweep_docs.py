import json
import tempfile
from pathlib import Path

import pytest

from llmwiki.ingest import apply_finish as apply_finish_mod
from llmwiki.ingest import ingest_driver as drv
from llmwiki.write import transaction as tx

from sweep_support import (
    SID, capture, cli, cluster_of, default_stage1, default_stage2, item_of, make_docs,
    make_wiki, nxt, page_name, play, residue, stage1_reply, stage2_reply,
    start_docs, sweep_dirs,
)


@pytest.fixture
def env(tmp_path, monkeypatch):
    root = make_wiki(tmp_path)
    make_docs(tmp_path)
    monkeypatch.chdir(tmp_path)
    return root, tmp_path


def test_glob_sweep_writes_every_file_and_the_summary_line_counts_them(env, capsys):
    root, base = env
    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    assert rc == 0 and action["action"] == "dispatch"
    rc, action = play(capsys, root, rc, action, stage1=default_stage1,
                      stage2=default_stage2)
    assert rc == 0 and action["action"] == "done"
    assert "3 total / 3 succeeded / 0 failed / 0 dedup-skipped" in action["report"]
    for name in ("a", "b", "c"):
        assert (root / "wiki" / f"{name}.md").is_file()
    assert residue(root) == []
    assert sweep_dirs() == []
    assert any(line.startswith("cleaned up ") for line in action["report"])


def test_every_item_is_closed_before_the_next_item_begins(env, capsys):
    root, base = env
    log = []
    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    rc, action = play(capsys, root, rc, action, stage1=default_stage1,
                      stage2=default_stage2, log=log)
    stage1_dispatches = [a for a in log if a["action"] == "dispatch"
                         and a["dispatch"][0]["subagent_type"].endswith("extract")]
    assert len(stage1_dispatches) == 3
    assert action["action"] == "done"


def test_previous_item_pages_are_on_disk_when_the_next_stage1_is_issued(env, capsys):
    root, base = env
    seen = []

    def stage1(entry):
        item = item_of(entry)
        seen.append((item, sorted(p.name for p in (root / "wiki").glob("*.md"))))
        return stage1_reply(item)

    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    play(capsys, root, rc, action, stage1=stage1, stage2=default_stage2)
    assert [s[0] for s in seen] == ["docs/a.md", "docs/b.md", "docs/c.md"]
    assert seen[1][1] == ["a.md"] and seen[2][1] == ["a.md", "b.md"], (
        "the ledger and the lock are read-after-write: item k+1 begins only "
        "after item k committed")


def test_second_sweep_over_the_same_files_counts_dedup_skips_and_runs_no_stage(env, capsys):
    root, base = env
    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    play(capsys, root, rc, action, stage1=default_stage1, stage2=default_stage2)
    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    assert rc == 0 and action["action"] == "done"
    assert "3 total / 0 succeeded / 0 failed / 3 dedup-skipped" in action["report"]
    assert residue(root) == []


def test_missing_stage1_reply_rolls_that_item_back_and_the_sweep_continues(env, capsys):
    root, base = env

    def stage1(entry):
        item = item_of(entry)
        return None if item.endswith("b.md") else stage1_reply(item)

    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    rc, action = play(capsys, root, rc, action, stage1=stage1,
                      stage2=default_stage2)
    assert "3 total / 2 succeeded / 1 failed / 0 dedup-skipped" in action["report"]
    assert not (root / "wiki" / "b.md").exists()
    raws = sorted(p.name for p in (root / "raw").rglob("*") if p.is_file())
    assert len(raws) == 2, "the failed item's raw was rolled back with its transaction"
    assert residue(root) == []


def test_stage1_reply_that_is_not_json_fails_the_item_at_plan_fanout(env, capsys):
    root, base = env

    def stage1(entry):
        item = item_of(entry)
        return "not json" if item.endswith("a.md") else stage1_reply(item)

    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    rc, action = play(capsys, root, rc, action, stage1=stage1,
                      stage2=default_stage2)
    assert "3 total / 2 succeeded / 1 failed / 0 dedup-skipped" in action["report"]
    assert any("plan-fanout" in line and "failed" in line for line in action["report"])
    assert residue(root) == []


def test_plan_over_the_budget_fails_the_item_and_rolls_it_back(tmp_path, monkeypatch, capsys):
    root = make_wiki(tmp_path, k=1, max_count=1)
    make_docs(tmp_path, ("a", "b"))
    monkeypatch.chdir(tmp_path)

    def stage1(entry):
        item = item_of(entry)
        if item.endswith("a.md"):
            return stage1_reply(item, pages=["wiki/x1.md", "wiki/x2.md"])
        return stage1_reply(item)

    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    rc, action = play(capsys, root, rc, action, stage1=stage1,
                      stage2=default_stage2)
    assert "2 total / 1 succeeded / 1 failed / 0 dedup-skipped" in action["report"]
    assert any("budget overflow" in line for line in action["report"])
    assert residue(root) == []


def test_empty_plan_commits_zero_pages_without_a_stage2_dispatch(env, capsys):
    root, base = env
    log = []

    def stage1(entry):
        return stage1_reply(item_of(entry), pages=[])

    rc, action, _ = start_docs(capsys, root, "docs/a.md")
    rc, action = play(capsys, root, rc, action, stage1=stage1,
                      stage2=default_stage2, log=log)
    assert action["action"] == "done" and rc == 0
    assert all(a["dispatch"][0]["subagent_type"].endswith("extract")
               for a in log if a["action"] == "dispatch")
    assert any("0 pages (raw kept" in line for line in action["report"])
    assert residue(root) == []


def test_manifest_outside_the_planned_cluster_is_rejected_and_rolled_back(env, capsys):
    root, base = env

    def stage2(entry):
        return stage2_reply(["wiki/elsewhere.md"])

    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    rc, action = play(capsys, root, rc, action, stage1=default_stage1,
                      stage2=stage2)
    assert "3 total / 0 succeeded / 3 failed / 0 dedup-skipped" in action["report"]
    assert any("REJECTED cluster_pageset" in line for line in action["report"])
    assert not (root / "wiki" / "elsewhere.md").exists()
    assert residue(root) == []


def test_missing_stage2_reply_fails_the_item(env, capsys):
    root, base = env
    rc, action, _ = start_docs(capsys, root, "docs/a.md")
    rc, action = play(capsys, root, rc, action, stage1=default_stage1,
                      stage2=lambda entry: None)
    assert action["action"] == "done"
    assert any("failed" in line and "Stage2" in line for line in action["report"])
    assert residue(root) == []


def test_fanout_issues_one_stage2_dispatch_per_cluster_in_ordinal_order(tmp_path, monkeypatch, capsys):
    root = make_wiki(tmp_path, k=2)
    make_docs(tmp_path, ("a",))
    monkeypatch.chdir(tmp_path)
    pages = ["wiki/p1.md", "wiki/p2.md", "wiki/p3.md"]
    log = []
    rc, action, _ = start_docs(capsys, root, "docs/a.md")
    rc, action = play(
        capsys, root, rc, action,
        stage1=lambda e: stage1_reply(item_of(e), pages=pages),
        stage2=default_stage2, log=log)
    stage2 = [a for a in log if a["action"] == "dispatch"
              and a["dispatch"][0]["subagent_type"].endswith("apply")]
    assert len(stage2) == 1 and len(stage2[0]["dispatch"]) == 2
    assert [cluster_of(e) for e in stage2[0]["dispatch"]] == [pages[:2], pages[2:]]
    assert all(e["run_in_background"] is False for e in stage2[0]["dispatch"])
    assert all((root / p).is_file() for p in pages)


def test_a_full_fanout_action_stays_under_sixteen_kilobytes(tmp_path, monkeypatch, capsys):
    root = make_wiki(tmp_path, k=1, max_count=100)
    make_docs(tmp_path, ("a",))
    monkeypatch.chdir(tmp_path)
    pages = [f"wiki/page-with-a-rather-long-descriptive-name-{i}.md" for i in range(10)]
    rc, action, _ = start_docs(capsys, root, "docs/a.md")
    entry = action["dispatch"][0]
    capture(entry, stage1_reply(item_of(entry), pages=pages))
    rc, action, _ = nxt(capsys, root)
    assert action["action"] == "dispatch" and len(action["dispatch"]) == 10
    assert len(json.dumps(action, ensure_ascii=False).encode("utf-8")) <= 16 * 1024


def test_a_binary_source_fails_its_begin_and_the_sweep_continues(env, capsys):
    root, base = env
    (base / "docs" / "b.md").write_bytes(b"\xff\xfe\x00\x00 not utf-8")
    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    rc, action = play(capsys, root, rc, action, stage1=default_stage1,
                      stage2=default_stage2)
    assert "3 total / 2 succeeded / 1 failed / 0 dedup-skipped" in action["report"]
    assert residue(root) == []


def test_declaration_is_echoed_once_and_later_files_say_unchanged(env, capsys):
    root, base = env
    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    rc, action = play(capsys, root, rc, action, stage1=default_stage1,
                      stage2=default_stage2)
    text = "\n".join(action["report"])
    assert text.count("[wiki] write_mode = implicit") == 1
    assert text.count("declaration unchanged (= file 1)") == 2
    assert "per-apply confirmation is skipped" in text


def test_begin_lock_held_stops_the_sweep_as_residue_without_touching_it(env, capsys, monkeypatch):
    root, base = env
    real = drv.begin
    calls = {"n": 0}

    def begin(*a, **kw):
        calls["n"] += 1
        if calls["n"] == 2:
            raise tx.LockHeld(f"{tx.LOCK_NAME} already held")
        return real(*a, **kw)

    finishes = []
    real_finish = drv.finish
    monkeypatch.setattr(drv, "begin", begin)
    monkeypatch.setattr(drv, "finish", lambda *a, **kw: finishes.append(a) or real_finish(*a, **kw))
    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    rc, action = play(capsys, root, rc, action, stage1=default_stage1,
                      stage2=default_stage2)
    assert rc == 2 and action["action"] == "stopped"
    text = "\n".join(action["report"])
    assert ".llmwiki.lock already held" in text
    assert "2 docs/b.md" not in text
    assert "3 total / 1 succeeded / 0 failed / 0 dedup-skipped" in text
    assert "2 file(s) left untouched" in text
    assert [a for a in finishes if a[1] == "fail"] == [], (
        "a residue stop must not call finish fail")
    assert not (root / "wiki" / "b.md").exists() and not (root / "wiki" / "c.md").exists()
    assert sweep_dirs() == []


def test_stale_journal_on_begin_stops_the_sweep_with_the_driver_line(env, capsys, monkeypatch):
    root, base = env

    def begin(*a, **kw):
        raise tx.StaleJournal("pre-existing journal")

    monkeypatch.setattr(drv, "begin", begin)
    rc, action, err = start_docs(capsys, root, "docs/*.md")
    assert rc == 2 and action["action"] == "stopped"
    assert "stale-journal: pre-existing journal" in err
    assert "3 file(s) left untouched" in "\n".join(action["report"])


def test_missing_sidecar_at_plan_fanout_stops_the_sweep_without_finish_fail(env, capsys, monkeypatch):
    root, base = env
    finishes = []
    real_finish = drv.finish

    def plan_fanout(*a, **kw):
        raise drv.DriverError("no .llmwiki.txn sidecar; call begin first")

    monkeypatch.setattr(drv, "plan_fanout", plan_fanout)
    monkeypatch.setattr(drv, "finish", lambda *a, **kw: finishes.append(a) or real_finish(*a, **kw))
    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    rc, action = play(capsys, root, rc, action, stage1=default_stage1,
                      stage2=default_stage2)
    assert rc == 2 and action["action"] == "stopped"
    assert finishes == []
    assert (root / tx.LOCK_NAME).exists(), "the transaction was not touched by the stop"


def test_residue_left_after_an_item_closed_stops_the_sweep_and_keeps_the_foreign_lock(env, capsys, monkeypatch):
    root, base = env
    real = apply_finish_mod.apply_finish

    def apply_finish(wiki_root, origin, manifests, **kw):
        result = real(wiki_root, origin, manifests, **kw)
        (Path(wiki_root) / tx.LOCK_NAME).write_text(
            json.dumps({"pid": 1, "token": "foreign"}), encoding="utf-8")
        return result

    monkeypatch.setattr(apply_finish_mod, "apply_finish", apply_finish)
    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    rc, action = play(capsys, root, rc, action, stage1=default_stage1,
                      stage2=default_stage2)
    assert rc == 2 and action["action"] == "stopped"
    assert json.loads((root / tx.LOCK_NAME).read_text(encoding="utf-8"))["token"] == "foreign"
    assert "2 file(s) left untouched" in "\n".join(action["report"])
    assert sweep_dirs() == []


def test_sweep_start_refuses_to_start_over_existing_residue(env, capsys):
    root, base = env
    (root / tx.LOCK_NAME).write_text(json.dumps({"pid": 1, "token": "x"}), encoding="utf-8")
    rc, action, err = start_docs(capsys, root, "docs/*.md")
    assert rc == 2 and action["action"] == "stopped"
    assert tx.LOCK_NAME in err
    assert sweep_dirs() == []
    assert (root / tx.LOCK_NAME).exists()


def test_second_start_for_the_same_root_and_session_exits_two(env, capsys):
    root, base = env
    start_docs(capsys, root, "docs/*.md")
    rc, action, err = start_docs(capsys, root, "docs/*.md")
    assert rc == 2 and action is None
    assert "sweep-next --pending" in err and "sweep-next --cancel" in err


def test_not_a_wiki_root_exits_two_and_creates_no_state(tmp_path, capsys, monkeypatch):
    make_docs(tmp_path)
    monkeypatch.chdir(tmp_path)
    rc, action, err = start_docs(capsys, tmp_path / "nowhere", "docs/*.md")
    assert rc == 2 and "not a wiki root" in err
    assert sweep_dirs() == []


def test_pending_prints_the_same_action_and_leaves_the_state_bytes_alone(env, capsys):
    root, base = env
    rc, first, _ = start_docs(capsys, root, "docs/*.md")
    state = next(d for d in sweep_dirs()) / "state.json"
    before = state.read_bytes()
    rc, again, _ = nxt(capsys, root, "--pending")
    assert rc == 0 and again == first
    assert state.read_bytes() == before, "--pending must not advance or rewrite state"


def test_answer_without_a_pending_question_is_a_usage_error_and_changes_nothing(env, capsys):
    root, base = env
    start_docs(capsys, root, "docs/*.md")
    state = next(d for d in sweep_dirs()) / "state.json"
    before = state.read_bytes()
    rc, out, err = nxt(capsys, root, "--answer=yes")
    assert rc == 64 and out is None
    assert state.read_bytes() == before


def test_kind_is_not_a_sweep_flag(env, capsys):
    root, base = env
    rc, out, err = start_docs(capsys, root, "docs/*.md", "--kind=fe_b")
    assert rc == 64 and "--kind" in err
    assert sweep_dirs() == []


def test_sweep_next_without_a_sweep_exits_two(env, capsys):
    root, base = env
    rc, out, err = nxt(capsys, root)
    assert rc == 2 and out is None


def test_cancel_closes_the_transaction_this_sweep_opened(env, capsys):
    root, base = env
    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    assert (root / tx.LOCK_NAME).exists()
    rc, out, _ = nxt(capsys, root, "--cancel")
    assert rc == 0 and out["action"] == "done"
    assert residue(root) == []
    assert sweep_dirs() == []
    assert not any((root / "raw").rglob("*.md")), "the open item's raw was rolled back"
    rc, out, _ = nxt(capsys, root, "--pending")
    assert rc == 2, "after --cancel there is no sweep left"


def test_cancel_leaves_a_transaction_it_did_not_open(env, capsys):
    root, base = env
    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    state_path = next(d for d in sweep_dirs()) / "state.json"
    state = json.loads(state_path.read_text(encoding="utf-8"))
    state["open_txn"]["lock_token"] = "someone-else"
    state_path.write_text(json.dumps(state), encoding="utf-8")
    rc, out, _ = nxt(capsys, root, "--cancel")
    assert rc == 0
    assert (root / tx.LOCK_NAME).exists() and (root / drv.SIDECAR_NAME).exists()
    assert any("left untouched" in line for line in out["report"])
    assert sweep_dirs() == []


@pytest.fixture
def explicit_env(tmp_path, monkeypatch):
    root = make_wiki(tmp_path, write_mode="explicit")
    make_docs(tmp_path, ("a", "b", "c", "d"))
    monkeypatch.chdir(tmp_path)
    return root, tmp_path


def test_explicit_glob_asks_one_head_question_with_the_three_choices(explicit_env, capsys):
    root, base = explicit_env
    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    assert action["action"] == "ask"
    labels = [o["label"] for o in action["ask"]["options"]]
    assert labels == ["Yes, show each file's pages before writing",
                      "Yes, write without showing pages", "No, cancel"]
    assert action["ask"]["no_tool"] == "cancel"
    assert not residue(root), "nothing is locked while the head question is open"
    for name in ("a.md", "b.md", "c.md", "d.md"):
        assert f"docs/{name}" in action["ask"]["question"]


def test_cancelling_the_head_question_locks_and_writes_nothing(explicit_env, capsys):
    root, base = explicit_env
    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    rc, out, _ = nxt(capsys, root, "--answer=cancel")
    assert rc == 0 and out["action"] == "done"
    assert not any((root / "raw").rglob("*.md")) and residue(root) == []
    assert sweep_dirs() == []


def test_show_pages_asks_step_3a_per_file_and_skip_and_stop_are_not_failures(explicit_env, capsys):
    root, base = explicit_env
    asked = []
    order = iter(["show", "skip", "write", "stop"])

    def answers(ask):
        asked.append(ask)
        return next(order)

    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    rc, action = play(capsys, root, rc, action, stage1=default_stage1,
                      stage2=default_stage2, answers=answers)
    assert rc == 0 and action["action"] == "done"
    report = action["report"]
    assert "4 total / 1 succeeded / 0 failed / 0 dedup-skipped" in report
    assert "skipped by you: 1 / stopped at: docs/c.md / not started: 1" in report
    assert (root / "wiki" / "b.md").is_file()
    assert not (root / "wiki" / "a.md").exists() and not (root / "wiki" / "c.md").exists()
    assert residue(root) == []
    glob_3a = asked[1]
    assert [o["answer"] for o in glob_3a["options"]] == ["write", "skip", "stop"]
    assert glob_3a["cancel_answer"] == "stop"
    assert "file 1 of 4: docs/a.md" in glob_3a["question"]
    assert "NEW: wiki/a.md" in glob_3a["question"]
    assert "title: T wiki/a.md | summary: S wiki/a.md" in glob_3a["question"]


def test_step_3a_says_overwrites_for_a_page_that_exists_and_none_for_empty_fields(explicit_env, capsys):
    root, base = explicit_env
    (root / "wiki").mkdir(exist_ok=True)
    (root / "wiki" / "a.md").write_text("# a old\n", encoding="utf-8")
    asked = []

    def stage1(entry):
        return json.dumps({"touched": ["wiki/a.md"],
                           "edits": [{"rel_path": "wiki/a.md", "op": "create"}],
                           "contradictions": [], "doc_type": "default"})

    rc, action, _ = start_docs(capsys, root, "docs/a.md")
    rc, action = play(capsys, root, rc, action, stage1=stage1,
                      stage2=default_stage2,
                      answers=lambda ask: asked.append(ask) or "write")
    q = asked[0]["question"]
    assert "overwrites an existing page: wiki/a.md | title: (none) | summary: (none)" in q


def test_write_without_showing_pages_asks_no_step_3a_and_lists_the_pages(explicit_env, capsys):
    root, base = explicit_env
    asked = []
    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    rc, action = play(
        capsys, root, rc, action, stage1=default_stage1, stage2=default_stage2,
        answers=lambda ask: asked.append(ask) or "write")
    assert len(asked) == 1, "only the head question is asked when pages are not shown"
    assert "4 total / 4 succeeded / 0 failed / 0 dedup-skipped" in action["report"]
    assert "  NEW: wiki/a.md" in action["report"]


def test_single_file_run_takes_no_head_question_and_cancelling_3a_rolls_back(explicit_env, capsys):
    root, base = explicit_env
    asked = []
    rc, action, _ = start_docs(capsys, root, "docs/a.md")
    assert action["action"] == "dispatch"
    rc, action = play(capsys, root, rc, action, stage1=default_stage1,
                      stage2=default_stage2,
                      answers=lambda ask: asked.append(ask) or "cancel")
    assert [o["answer"] for o in asked[0]["options"]] == ["write", "cancel"]
    assert action["action"] == "done"
    assert any("cancelled by you" in line for line in action["report"])
    assert not any((root / "raw").rglob("*.md")) and residue(root) == []
    assert not any("total" in line for line in action["report"])


def test_an_asking_run_without_a_question_tool_stops_before_enumerate(explicit_env, capsys, monkeypatch):
    root, base = explicit_env
    seen = []
    real = drv.enumerate_files
    monkeypatch.setattr(drv, "enumerate_files", lambda *a, **kw: seen.append(a) or real(*a, **kw))
    rc, action, err = start_docs(capsys, root, "docs/*.md", "--no-question-tool")
    assert rc == 2 and action["action"] == "stopped"
    assert "write_mode=implicit" in err
    assert seen == [] and residue(root) == [] and sweep_dirs() == []


def test_implicit_run_with_no_question_tool_still_runs(env, capsys):
    root, base = env
    rc, action, _ = start_docs(capsys, root, "docs/a.md", "--no-question-tool")
    assert rc == 0 and action["action"] == "dispatch"


def test_stage1_prompt_for_a_document_names_the_source_tier_and_no_reread_sentence(env, capsys):
    root, base = env
    rc, action, _ = start_docs(capsys, root, "docs/a.md", "--doc_type=spec")
    entry = action["dispatch"][0]
    assert entry["subagent_type"] == "llm-wiki:wiki-ingest-extract"
    assert "source tier" in entry["prompt"] and "wiki/derived" not in entry["prompt"].split("Tier:")[1].split("\n")[0].replace("not wiki/derived/", "")
    assert "doc_type hint: spec" in entry["prompt"]
    assert "reread each proposed line" not in entry["prompt"]
    assert entry["prompt"].splitlines()[-1].startswith("llmwiki-capture: ")
    assert entry["run_in_background"] is False


def test_the_capture_line_is_the_last_line_and_names_a_registration_in_the_sweep_dir(env, capsys):
    root, base = env
    rc, action, _ = start_docs(capsys, root, "docs/a.md")
    entry = action["dispatch"][0]
    reg = Path(entry["prompt"].splitlines()[-1].split(": ", 1)[1])
    assert reg.parent.name.startswith(drv.SWEEP_DIR_PREFIX)
    assert reg.parent.parent == Path(tempfile.gettempdir())
    data = json.loads(reg.read_text(encoding="utf-8"))
    assert data["session_id"] == SID
    assert data["subagent_type"] == entry["subagent_type"]


def test_a_jsonl_document_is_refused_by_the_driver_gate_as_a_failed_item(env, capsys):
    root, base = env
    (base / "docs" / "log.jsonl").write_text('{"a": 1}\n', encoding="utf-8")
    rc, action, _ = start_docs(capsys, root, "docs/*.jsonl")
    assert action["action"] == "done"
    assert "1 total / 0 succeeded / 1 failed / 0 dedup-skipped" in action["report"]
    assert any("jsonl source under --kind=auto" in line for line in action["report"])
    assert residue(root) == []


def test_enumerate_entries_reach_begin_unchanged_and_the_base_is_reported(env, capsys, monkeypatch):
    root, base = env
    seen = []
    real = drv.begin

    def begin(wiki_root, source, **kw):
        seen.append(source)
        return real(wiki_root, source, **kw)

    monkeypatch.setattr(drv, "begin", begin)
    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    rc, action = play(capsys, root, rc, action, stage1=default_stage1,
                      stage2=default_stage2)
    assert seen == ["docs/a.md", "docs/b.md", "docs/c.md"]
    assert any(line.startswith("pattern: docs/*.md (base: ") for line in action["report"])


def test_stage1_prompt_names_the_catalog_file_begin_wrote(env, capsys):
    root, base = env
    rc, action, _ = start_docs(capsys, root, "docs/a.md")
    prompt = action["dispatch"][0]["prompt"]
    line = next(l for l in prompt.splitlines() if l.startswith("catalog_path: "))
    assert Path(line.split(": ", 1)[1]).is_file()
    assert "empty proposal" not in prompt


def test_stage2_prompt_hands_over_the_wiki_root_and_limits_the_worker_to_its_cluster(env, capsys):
    root, base = env
    rc, action, _ = start_docs(capsys, root, "docs/a.md")
    entry = action["dispatch"][0]
    capture(entry, default_stage1(entry))
    rc, action, _ = nxt(capsys, root)
    prompt = action["dispatch"][0]["prompt"]
    assert f"WIKI_ROOT: {root}" in prompt
    assert "only the pages of your own cluster" in prompt
    assert "Reply with the manifest JSON array only" in prompt
    assert action["dispatch"][0]["subagent_type"] == "llm-wiki:wiki-ingest-apply"


def test_step_3a_sits_after_plan_fanout_and_before_the_first_stage2_dispatch(explicit_env, capsys):
    root, base = explicit_env
    log = []
    rc, action, _ = start_docs(capsys, root, "docs/a.md")
    rc, action = play(capsys, root, rc, action, stage1=default_stage1,
                      stage2=default_stage2, answers=lambda ask: "write", log=log)
    kinds = [a["action"] + (":" + a["dispatch"][0]["subagent_type"].rsplit("-", 1)[1]
                            if a["action"] == "dispatch" else "") for a in log]
    assert kinds == ["dispatch:extract", "ask", "dispatch:apply"]
    assert log[1]["ask"]["no_tool"] == "cancel"


def test_a_write_mode_override_decides_whether_a_document_run_asks(explicit_env, capsys):
    root, base = explicit_env
    rc, action, _ = start_docs(capsys, root, "docs/*.md", "--write_mode=implicit")
    assert action["action"] == "dispatch"


def test_an_unknown_write_mode_value_asks_like_explicit(tmp_path, monkeypatch, capsys):
    root = make_wiki(tmp_path, write_mode="sometimes")
    make_docs(tmp_path)
    monkeypatch.chdir(tmp_path)
    rc, action, _ = start_docs(capsys, root, "docs/*.md")
    assert action["action"] == "ask"


def test_a_dropped_dated_line_is_carried_back_not_rejected_and_reported(env, capsys):
    root, base = env
    (root / "wiki").mkdir(exist_ok=True)
    (root / "wiki" / "a.md").write_text(
        "# a\n\n- 2026-01-02: an earlier event\n", encoding="utf-8")
    rc, action, _ = start_docs(capsys, root, "docs/a.md")
    rc, action = play(capsys, root, rc, action, stage1=default_stage1,
                      stage2=default_stage2)
    assert "  CARRIED history wiki/a.md 1 of 1" in action["report"]
    page = (root / "wiki" / "a.md").read_text(encoding="utf-8")
    assert "## Earlier dated lines" in page and "- 2026-01-02: an earlier event" in page
    assert not any("REJECTED" in line for line in action["report"])


def test_a_stage2_reply_that_drops_a_planned_page_fails_the_item_and_the_rerun_writes_everything(env, capsys):
    root, base = env
    two_pages = lambda entry: stage1_reply(item_of(entry), pages=["wiki/x1.md", "wiki/x2.md"])
    drops_x2 = lambda entry: stage2_reply(["wiki/x1.md"])

    rc, action, _ = start_docs(capsys, root, "docs/a.md")
    rc, action = play(capsys, root, rc, action, stage1=two_pages, stage2=drops_x2)
    assert any(line.startswith("file 1/1 docs/a.md: failed - REJECTED cluster_pageset")
               and "omits planned rel_path" in line and "wiki/x2.md" in line
               for line in action["report"])
    assert not (root / "wiki" / "x1.md").exists()
    assert not (root / "wiki" / "x2.md").exists()
    assert residue(root) == []

    rc, action, _ = start_docs(capsys, root, "docs/a.md")
    rc, action = play(capsys, root, rc, action, stage1=two_pages, stage2=default_stage2)
    assert any(line.startswith("file 1/1 docs/a.md: 2 page(s) written")
               for line in action["report"]), (
        "the rejected run left no raw behind, so the same document is ingested again")
    assert (root / "wiki" / "x1.md").is_file() and (root / "wiki" / "x2.md").is_file()
