import json
import os
from pathlib import Path

import pytest

from llmwiki.ingest import ingest_driver as drv
from llmwiki.ingest import apply_finish as af
from llmwiki.ingest import cc_log_project
from llmwiki.write import transaction as tx


_SCHEMA = """---
config:
  activation_scope: scoped
  read_grounding:  implicit
  write_mode:      explicit
  write_autocommit: auto
  override_scope:  operation
  apply_fanout_k:  10
  max_count:       100
  max_bytes:       10485760
---
# SCHEMA
"""


def _init_wiki(tmp_path):
    (tmp_path / ".llmwiki").write_text("version: 1\nschema: SCHEMA.md\n",
                                       encoding="utf-8")
    (tmp_path / "SCHEMA.md").write_text(_SCHEMA, encoding="utf-8")
    (tmp_path / "index.md").write_text("# Index\n", encoding="utf-8")
    (tmp_path / "log.md").write_text("# Log\n", encoding="utf-8")


_SCHEMA_TINY_BYTES = """---
config:
  activation_scope: scoped
  read_grounding:  implicit
  write_mode:      explicit
  write_autocommit: auto
  override_scope:  operation
  apply_fanout_k:  10
  max_count:       100
  max_bytes:       100
---
# SCHEMA
"""


def _init_wiki_tiny_bytes(tmp_path):
    (tmp_path / ".llmwiki").write_text("version: 1\nschema: SCHEMA.md\n",
                                       encoding="utf-8")
    (tmp_path / "SCHEMA.md").write_text(_SCHEMA_TINY_BYTES, encoding="utf-8")
    (tmp_path / "index.md").write_text("# Index\n", encoding="utf-8")
    (tmp_path / "log.md").write_text("# Log\n", encoding="utf-8")


def _manifest_file(tmp_path, name, entries):
    path = tmp_path.parent / name
    path.write_text(json.dumps(entries), encoding="utf-8")
    return str(path)


def _begin_and_plan(tmp_path, touched, *, k="1"):
    src = tmp_path / "input.txt"
    src.write_text("apply-finish fixture " + ",".join(touched), encoding="utf-8")
    drv.begin(str(tmp_path), str(src), kind="fe_b", apply_fanout_k=k)
    out = drv.plan_fanout(str(tmp_path), json.dumps(touched))
    return out["clusters"]


def test_apply_finish_success_contract(tmp_path, capsys):
    _init_wiki(tmp_path)
    clusters = _begin_and_plan(tmp_path, ["wiki/a.md", "wiki/b.md"], k="1")
    assert clusters == [["wiki/a.md"], ["wiki/b.md"]]

    m0 = _manifest_file(tmp_path, "m0.json",
                        [{"rel_path": "wiki/a.md", "content": "# A"}])
    m1 = _manifest_file(tmp_path, "m1.json",
                        [{"rel_path": "wiki/b.md", "content": "# B"}])

    rc = af.run_apply_finish_cli(
        [str(tmp_path), "fe_b", "--manifest", m0, "--manifest", m1,
         "--title=two clusters"])
    assert rc == 0

    out = json.loads(capsys.readouterr().out)
    assert out == {
        "clusters": [
            {"ordinal": 0, "written": ["wiki/a.md"]},
            {"ordinal": 1, "written": ["wiki/b.md"]},
        ],
        "committed": True,
    }
    assert (tmp_path / "wiki" / "a.md").read_text(encoding="utf-8") == "# A"
    assert (tmp_path / "wiki" / "b.md").read_text(encoding="utf-8") == "# B"
    index_text = (tmp_path / "index.md").read_text(encoding="utf-8")
    assert "wiki/a.md" in index_text and "wiki/b.md" in index_text
    assert "two clusters" in (tmp_path / "log.md").read_text(encoding="utf-8")
    assert not (tmp_path / drv.SIDECAR_NAME).exists()
    assert not (tmp_path / tx.LOCK_NAME).exists()
    assert not (tmp_path / tx.JOURNAL_DIR).exists()


def test_apply_finish_manifest_count_mismatch_rolls_back(tmp_path):
    _init_wiki(tmp_path)
    _begin_and_plan(tmp_path, ["wiki/a.md", "wiki/b.md"], k="1")
    m0 = _manifest_file(tmp_path, "only.json",
                        [{"rel_path": "wiki/a.md", "content": "# A"}])

    with pytest.raises(af.ApplyFinishRejected) as ei:
        af.apply_finish(str(tmp_path), "fe_b", [m0])
    assert ei.value.gate == "manifest_count"
    assert not (tmp_path / "wiki" / "a.md").exists()
    assert not (tmp_path / drv.SIDECAR_NAME).exists()
    assert not (tmp_path / tx.LOCK_NAME).exists()
    assert not (tmp_path / tx.JOURNAL_DIR).exists()


def test_apply_finish_rel_path_not_in_cluster_rolls_back(tmp_path):
    _init_wiki(tmp_path)
    _begin_and_plan(tmp_path, ["wiki/a.md", "wiki/b.md"], k="1")
    m0 = _manifest_file(tmp_path, "p0.json",
                        [{"rel_path": "wiki/a.md", "content": "# A"}])
    m1 = _manifest_file(tmp_path, "p1.json",
                        [{"rel_path": "wiki/c.md", "content": "# C"}])

    with pytest.raises(af.ApplyFinishRejected) as ei:
        af.apply_finish(str(tmp_path), "fe_b", [m0, m1])
    assert ei.value.gate == "cluster_pageset"
    assert not (tmp_path / "wiki" / "a.md").exists()
    assert not (tmp_path / "wiki" / "c.md").exists()
    assert not (tmp_path / drv.SIDECAR_NAME).exists()
    assert not (tmp_path / tx.LOCK_NAME).exists()


def test_apply_finish_second_manifest_reject_rolls_back_first(tmp_path, capsys, monkeypatch):
    _init_wiki(tmp_path)
    _begin_derived(tmp_path, monkeypatch)
    state = drv._read_sidecar(tmp_path)
    state["apply_fanout_k"] = 1
    drv._write_sidecar(tmp_path, state)
    drv.plan_fanout(str(tmp_path), json.dumps(["wiki/derived/a.md", "wiki/derived/b.md"]))
    state = drv._read_sidecar(tmp_path)
    state["planned_clusters"][1] = ["wiki/b.md"]
    drv._write_sidecar(tmp_path, state)
    m0 = _manifest_file(tmp_path, "d0.json",
                        [{"rel_path": "wiki/derived/a.md", "content": "# A"}])
    m1 = _manifest_file(tmp_path, "d1.json",
                        [{"rel_path": "wiki/b.md", "content": "# B"}])

    rc = af.run_apply_finish_cli(
        [str(tmp_path), "fe_b_prime", "--manifest", m0, "--manifest", m1])
    assert rc == 1
    captured = capsys.readouterr()
    assert json.loads(captured.out) == {"rolled_back": True}
    assert "REJECTED cross_namespace" in captured.err
    assert not (tmp_path / "wiki" / "derived" / "a.md").exists()
    assert not (tmp_path / "wiki" / "b.md").exists()
    assert not (tmp_path / drv.SIDECAR_NAME).exists()
    assert not (tmp_path / tx.LOCK_NAME).exists()
    assert not (tmp_path / tx.JOURNAL_DIR).exists()


def test_apply_finish_refuses_foreign_lock(tmp_path):
    _init_wiki(tmp_path)
    _begin_and_plan(tmp_path, ["wiki/a.md"], k="1")
    m0 = _manifest_file(tmp_path, "f0.json",
                        [{"rel_path": "wiki/a.md", "content": "# A"}])
    (tmp_path / tx.LOCK_NAME).write_text(
        json.dumps({"pid": os.getpid(), "token": "FOREIGN"}), encoding="utf-8")

    with pytest.raises(drv.DriverError, match="ownership mismatch"):
        af.apply_finish(str(tmp_path), "fe_b", [m0])
    assert (tmp_path / tx.LOCK_NAME).exists()
    assert (tmp_path / drv.SIDECAR_NAME).exists()
    assert not (tmp_path / "wiki" / "a.md").exists()
    (tmp_path / tx.LOCK_NAME).unlink()


def test_apply_finish_cross_cluster_combined_over_budget_rolls_back(tmp_path, capsys):
    _init_wiki_tiny_bytes(tmp_path)
    clusters = _begin_and_plan(
        tmp_path, ["wiki/a.md", "wiki/b.md", "wiki/c.md"], k="1")
    assert clusters == [["wiki/a.md"], ["wiki/b.md"], ["wiki/c.md"]]

    body = "x" * 40
    m0 = _manifest_file(tmp_path, "c0.json",
                        [{"rel_path": "wiki/a.md", "content": body}])
    m1 = _manifest_file(tmp_path, "c1.json",
                        [{"rel_path": "wiki/b.md", "content": body}])
    m2 = _manifest_file(tmp_path, "c2.json",
                        [{"rel_path": "wiki/c.md", "content": body}])

    rc = af.run_apply_finish_cli(
        [str(tmp_path), "fe_b", "--manifest", m0, "--manifest", m1,
         "--manifest", m2])
    assert rc == 1
    captured = capsys.readouterr()
    assert json.loads(captured.out) == {"rolled_back": True}
    assert "REJECTED budget" in captured.err
    assert not (tmp_path / "wiki" / "a.md").exists()
    assert not (tmp_path / "wiki" / "b.md").exists()
    assert not (tmp_path / "wiki" / "c.md").exists()
    assert not (tmp_path / drv.SIDECAR_NAME).exists()
    assert not (tmp_path / tx.LOCK_NAME).exists()
    assert not (tmp_path / tx.JOURNAL_DIR).exists()


def test_apply_finish_cross_cluster_under_combined_budget_succeeds(tmp_path, capsys):
    _init_wiki(tmp_path)
    _begin_and_plan(tmp_path, ["wiki/a.md", "wiki/b.md", "wiki/c.md"], k="1")

    body = "x" * 40
    m0 = _manifest_file(tmp_path, "g0.json",
                        [{"rel_path": "wiki/a.md", "content": body}])
    m1 = _manifest_file(tmp_path, "g1.json",
                        [{"rel_path": "wiki/b.md", "content": body}])
    m2 = _manifest_file(tmp_path, "g2.json",
                        [{"rel_path": "wiki/c.md", "content": body}])

    rc = af.run_apply_finish_cli(
        [str(tmp_path), "fe_b", "--manifest", m0, "--manifest", m1,
         "--manifest", m2])
    assert rc == 0, (
        "the same three manifests commit under the default budget, so the sibling "
        "test fails on the cross-cluster carry and not on a per-cluster limit"
    )
    assert (tmp_path / "wiki" / "a.md").read_text(encoding="utf-8") == body
    assert (tmp_path / "wiki" / "b.md").read_text(encoding="utf-8") == body
    assert (tmp_path / "wiki" / "c.md").read_text(encoding="utf-8") == body


def _new_wiki(tmp_path, name):
    root = tmp_path / name
    root.mkdir()
    _init_wiki(root)
    return root


def _begin_derived(root, monkeypatch):
    monkeypatch.setattr(cc_log_project, "extract_owned",
                        lambda sid, *, ledger: [])
    monkeypatch.setattr(
        cc_log_project, "project_from_turns",
        lambda wiki_root, sid, turn_list, *, ledger:
            cc_log_project.ProjectionResult(markdown="# CC Session transcript\n"))
    drv.begin(str(root), "sid-a", kind="fe_b_prime")


def _unmet(*checks):
    return [label for label, holds in checks if not holds]


def _run_cli(argv, capsys):
    capsys.readouterr()
    rc = af.run_apply_finish_cli(argv)
    return rc, capsys.readouterr()


def test_apply_finish_cli_commits_an_empty_plan_without_manifest(tmp_path, capsys):
    _init_wiki(tmp_path)
    assert _begin_and_plan(tmp_path, []) == []
    rc, captured = _run_cli([str(tmp_path), "fe_b"], capsys)
    raws = [p for p in (tmp_path / "raw").glob("*") if p.is_file()]
    entries = [line for line in (tmp_path / "log.md").read_text(
        encoding="utf-8").splitlines() if line.startswith("## [")]
    unmet = _unmet(
        ("an empty plan needs no manifest and exits 0", rc == 0),
        ("stdout reports the empty commit",
         captured.out.strip() == json.dumps({"clusters": [], "committed": True})),
        ("no sidecar is left", not (tmp_path / drv.SIDECAR_NAME).exists()),
        ("no lock is left", not (tmp_path / tx.LOCK_NAME).exists()),
        ("no journal is left", not (tmp_path / tx.JOURNAL_DIR).exists()),
        ("the raw snapshot is kept when no page is written", len(raws) == 1),
        ("the commit appends exactly one log entry", len(entries) == 1),
    )
    assert not unmet, f"an empty plan must commit without a manifest; unmet: {unmet}"


def test_apply_finish_cli_without_manifest_against_planned_clusters_rejects_and_rolls_back(
        tmp_path, capsys):
    _init_wiki(tmp_path)
    _begin_and_plan(tmp_path, ["wiki/a.md"])
    rc, captured = _run_cli([str(tmp_path), "fe_b"], capsys)
    raws = [p for p in (tmp_path / "raw").glob("*") if p.is_file()]
    unmet = _unmet(
        ("a planned cluster with no manifest exits 1", rc == 1),
        ("the rejection names the manifest_count gate",
         "REJECTED manifest_count" in captured.err),
        ("the rejection reports the rollback on stdout",
         captured.out.strip() == json.dumps({"rolled_back": True})),
        ("no lock is left", not (tmp_path / tx.LOCK_NAME).exists()),
        ("no sidecar is left", not (tmp_path / drv.SIDECAR_NAME).exists()),
        ("the rollback removes the raw snapshot written by begin", raws == []),
    )
    assert not unmet, (
        f"a planned cluster with no manifest must be rejected; unmet: {unmet}")


_LOG_OLD = (
    "# Release log\n\n"
    "Current state (checked 2026-08-01).\n\n"
    "- 2026-04-01: A was merged\n"
    "- 2026-05-02: B was released\n"
)

_UPDATE_TARGETS = [
    ("fe_b", "wiki/release-log.md"),
    ("fe_b_prime", "wiki/derived/release-log.md"),
]


def _seed_page(root, rel, text):
    page = root / rel
    page.parent.mkdir(parents=True, exist_ok=True)
    page.write_text(text, encoding="utf-8")
    return page


def _open_update(tmp_path, monkeypatch, name, origin, rel, old_text):
    root = _new_wiki(tmp_path, name)
    page = _seed_page(root, rel, old_text) if old_text is not None else root / rel
    if origin == "fe_b_prime":
        _begin_derived(root, monkeypatch)
        drv.plan_fanout(str(root), json.dumps([rel]))
    else:
        _begin_and_plan(root, [rel])
    return root, page


def _apply_one(root, origin, rel, content, name, capsys):
    manifest = _manifest_file(root, name, [{"rel_path": rel, "content": content}])
    return _run_cli([str(root), origin, "--manifest", manifest], capsys)


def _expected_page(origin, body):
    if origin == "fe_b":
        return body
    return "---\nprovenance: derived\nderived_origin: cc-log\ndoc_type: transcript\n---\n" + body


def _no_transaction_left(root):
    return _unmet(
        ("no lock is left", not (root / tx.LOCK_NAME).exists()),
        ("no sidecar is left", not (root / drv.SIDECAR_NAME).exists()),
        ("no journal is left", not (root / tx.JOURNAL_DIR).exists()),
    )


@pytest.mark.parametrize("origin,rel", _UPDATE_TARGETS)
def test_apply_finish_commits_an_update_that_keeps_every_dated_line(
        tmp_path, monkeypatch, capsys, origin, rel):
    root, page = _open_update(tmp_path, monkeypatch, "keeps", origin, rel, _LOG_OLD)
    rewritten = (
        "# Release log\n\n"
        "Current state (checked 2026-09-01).\n\n"
        "    - 2026-04-01:  A was merged   \n"
        "- 2026-05-02:\tB was released\n"
        "- 2026-09-01: C was shipped\n"
    )
    rc, captured = _apply_one(root, origin, rel, rewritten, "keeps.json", capsys)
    unmet = _unmet(
        ("an update that keeps both dated lines exits 0", rc == 0),
        ("the update is committed",
         json.loads(captured.out).get("committed") is True),
        ("the page carries the rewritten text, whitespace changes included",
         page.read_text(encoding="utf-8") == _expected_page(origin, rewritten)),
    )
    assert not unmet, (
        "rewording the statements and respacing the dated lines must pass; "
        f"unmet: {unmet}")


@pytest.mark.parametrize("origin,rel", _UPDATE_TARGETS)
def test_apply_finish_rejects_an_update_that_drops_a_dated_line(
        tmp_path, monkeypatch, capsys, origin, rel):
    root, page = _open_update(tmp_path, monkeypatch, "drops", origin, rel, _LOG_OLD)
    dropping = (
        "# Release log\n\n"
        "Current state (checked 2026-09-01).\n\n"
        "- 2026-05-02: B was released\n"
    )
    rc, captured = _apply_one(root, origin, rel, dropping, "drops.json", capsys)
    unmet = _unmet(
        ("an update that drops a dated line exits 1", rc == 1),
        ("the rejection names the history_dropped gate, the page and the old line",
         f"REJECTED history_dropped {rel}:5 " in captured.err),
        ("the rejection reports the rollback on stdout",
         captured.out.strip() == json.dumps({"rolled_back": True})),
        ("the existing page is untouched",
         page.read_text(encoding="utf-8") == _LOG_OLD),
        *[(label, False) for label in _no_transaction_left(root)],
    )
    assert not unmet, (
        f"dropping a dated line from an existing page must be rejected; unmet: {unmet}")


@pytest.mark.parametrize("origin,rel", _UPDATE_TARGETS)
def test_apply_finish_does_not_check_a_page_that_has_no_existing_content(
        tmp_path, monkeypatch, capsys, origin, rel):
    root, page = _open_update(tmp_path, monkeypatch, "fresh", origin, rel, None)
    content = "# Fresh\n\n- 2026-04-01: only the new text\n"
    rc, _ = _apply_one(root, origin, rel, content, "fresh.json", capsys)
    assert rc == 0 and page.read_text(encoding="utf-8") == _expected_page(origin, content), (
        "a page with no existing content has no dated line to keep, so it is written")


def test_apply_finish_counts_dated_lines_outside_front_matter_and_fences_only(
        tmp_path, monkeypatch, capsys):
    old = (
        "---\ndates:\n  - 2026-01-01\n---\n"
        "# Notes\n\n"
        "```\n- 2026-02-02: inside a fence\n```\n\n"
        "- 2026-03-03: outside\n"
    )
    rel = "wiki/notes.md"
    keeps_root, keeps_page = _open_update(
        tmp_path, monkeypatch, "skips", "fe_b", rel, old)
    kept = "# Notes\n\n- 2026-03-03: outside\n"
    rc_kept, _ = _apply_one(keeps_root, "fe_b", rel, kept, "skips.json", capsys)

    drops_root, drops_page = _open_update(
        tmp_path, monkeypatch, "counts", "fe_b", rel, old)
    dropped = "# Notes\n\nnothing dated\n"
    rc_dropped, rejected = _apply_one(
        drops_root, "fe_b", rel, dropped, "counts.json", capsys)

    unmet = _unmet(
        ("dropping the front matter and the fenced dated line passes",
         rc_kept == 0 and keeps_page.read_text(encoding="utf-8") == kept),
        ("dropping the dated line outside both is rejected at its own line",
         rc_dropped == 1
         and f"REJECTED history_dropped {rel}:11 " in rejected.err),
        ("the rejected page is untouched",
         drops_page.read_text(encoding="utf-8") == old),
    )
    assert not unmet, (
        f"only dated lines outside front matter and fences are kept; unmet: {unmet}")


def test_apply_finish_counts_a_repeated_dated_line_each_time(
        tmp_path, monkeypatch, capsys):
    rel = "wiki/repeat.md"
    old = "- 2026-04-01: A was merged\n- 2026-04-01: A was merged\n"
    root, page = _open_update(tmp_path, monkeypatch, "repeat", "fe_b", rel, old)
    rc, captured = _apply_one(
        root, "fe_b", rel, "- 2026-04-01: A was merged\n", "repeat.json", capsys)
    assert rc == 1 and f"REJECTED history_dropped {rel}:2 " in captured.err, (
        "one copy of a line that appeared twice leaves the second copy dropped")
    assert page.read_text(encoding="utf-8") == old


def test_apply_finish_keeps_a_dated_line_whose_date_is_followed_by_text_but_not_by_a_digit(
        tmp_path, monkeypatch, capsys):
    rel = "wiki/suffix.md"
    old = (
        "# Notes\n\n"
        "- 2026-04-01\u306bA\u3092\u30de\u30fc\u30b8\u3057\u305f\n"
        "- 2026-04-02T09:00 B was released\n"
        "- 2026-04-010 C is not a date\n"
    )
    runs = {}
    for name, new in {
        "overflow": old.replace("- 2026-04-010 C is not a date\n", ""),
        "particle": old.replace("- 2026-04-01\u306bA\u3092\u30de\u30fc\u30b8\u3057\u305f\n", ""),
        "time": old.replace("- 2026-04-02T09:00 B was released\n", ""),
    }.items():
        root, page = _open_update(tmp_path, monkeypatch, name, "fe_b", rel, old)
        rc, captured = _apply_one(root, "fe_b", rel, new, f"{name}.json", capsys)
        runs[name] = (rc, captured.err, page.read_text(encoding="utf-8"), new)

    unmet = _unmet(
        ("dropping the line whose date runs on into more digits is not a drop",
         runs["overflow"][0] == 0 and runs["overflow"][2] == runs["overflow"][3]),
        ("dropping the line whose date is followed by a particle is rejected at line 3",
         runs["particle"][0] == 1
         and f"REJECTED history_dropped {rel}:3 " in runs["particle"][1]),
        ("dropping the line whose date is followed by a time is rejected at line 4",
         runs["time"][0] == 1
         and f"REJECTED history_dropped {rel}:4 " in runs["time"][1]),
    )
    assert not unmet, (
        "a bullet line that starts with YYYY-MM-DD is a dated line whatever text "
        f"follows the date, unless a further digit does; unmet: {unmet}")


def test_apply_finish_writes_nothing_when_a_later_cluster_drops_a_dated_line(
        tmp_path, capsys):
    root = _new_wiki(tmp_path, "two")
    rel = "wiki/release-log.md"
    page = _seed_page(root, rel, _LOG_OLD)
    clusters = _begin_and_plan(root, ["wiki/a.md", rel], k="1")
    assert clusters == [["wiki/a.md"], [rel]]
    m0 = _manifest_file(root, "two0.json",
                        [{"rel_path": "wiki/a.md", "content": "# A"}])
    m1 = _manifest_file(root, "two1.json",
                        [{"rel_path": rel,
                          "content": "# Release log\n"}])
    rc, captured = _run_cli(
        [str(root), "fe_b", "--manifest", m0, "--manifest", m1], capsys)
    unmet = _unmet(
        ("the run exits 1", rc == 1),
        ("the rejection names the history_dropped gate",
         f"REJECTED history_dropped {rel}:5 " in captured.err),
        ("the first cluster's page is not on disk",
         not (root / "wiki" / "a.md").exists()),
        ("the existing page is untouched",
         page.read_text(encoding="utf-8") == _LOG_OLD),
        *[(label, False) for label in _no_transaction_left(root)],
    )
    assert not unmet, (
        f"a dated-line drop in any cluster rolls back the whole run; unmet: {unmet}")


def test_apply_finish_leaves_a_target_outside_wiki_to_the_write_gate(
        tmp_path, capsys):
    root = _new_wiki(tmp_path, "outside")
    secret = tmp_path / "outside-log.md"
    secret.write_text("- 2026-04-01: not a wiki page\n", encoding="utf-8")
    rel = "../outside-log.md"
    _begin_and_plan(root, [rel])
    rc, captured = _apply_one(root, "fe_b", rel, "# Replaced\n", "outside.json", capsys)
    unmet = _unmet(
        ("the run exits 1", rc == 1),
        ("the write gate names the traversal", "REJECTED traversal" in captured.err),
        ("the dated-line check never reads outside wiki/",
         "history_dropped" not in captured.err
         and "not a wiki page" not in captured.err),
    )
    assert not unmet, (
        f"a target outside wiki/ is the write gate's to reject; unmet: {unmet}")
