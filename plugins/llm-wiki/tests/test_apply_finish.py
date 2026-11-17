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


def test_apply_finish_second_manifest_reject_rolls_back_first(tmp_path, capsys):
    _init_wiki(tmp_path)
    _begin_and_plan(tmp_path, ["wiki/derived/a.md", "wiki/b.md"], k="1")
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


def test_apply_finish_rejects_only_an_unreadable_mark_and_only_from_a_projection_origin(
        tmp_path, monkeypatch, capsys):
    rejected_root = _new_wiki(tmp_path, "rejected")
    _begin_derived(rejected_root, monkeypatch)
    drv.plan_fanout(str(rejected_root), json.dumps(["wiki/derived/a.md"]))
    unreadable = _manifest_file(
        rejected_root, "mark-unreadable.json",
        [{"rel_path": "wiki/derived/a.md", "content": "- [実施 2026/04/01] x"}])
    rc_rejected, rejected = _run_cli(
        [str(rejected_root), "fe_b_prime", "--manifest", unreadable], capsys)

    document_root = _new_wiki(tmp_path, "document")
    _begin_and_plan(document_root, ["wiki/a.md"])
    same_content = _manifest_file(
        document_root, "mark-in-document.json",
        [{"rel_path": "wiki/a.md", "content": "- [実施 2026/04/01] x"}])
    rc_document, _ = _run_cli(
        [str(document_root), "fe_b", "--manifest", same_content], capsys)

    readable_root = _new_wiki(tmp_path, "readable")
    _begin_derived(readable_root, monkeypatch)
    drv.plan_fanout(str(readable_root), json.dumps(["wiki/derived/b.md"]))
    misplaced = _manifest_file(
        readable_root, "mark-misplaced.json",
        [{"rel_path": "wiki/derived/b.md", "content": "- B 案は [不採用] とした"}])
    rc_readable, _ = _run_cli(
        [str(readable_root), "fe_b_prime", "--manifest", misplaced], capsys)

    unmet = _unmet(
        ("an unreadable mark from a projection origin exits 1", rc_rejected == 1),
        ("the rejection names the mark_format gate",
         "REJECTED mark_format" in rejected.err),
        ("the rejection reports the rollback on stdout",
         rejected.out.strip() == json.dumps({"rolled_back": True})),
        ("the rejected page was not written",
         not (rejected_root / "wiki" / "derived" / "a.md").exists()),
        ("the rejected run left no lock",
         not (rejected_root / tx.LOCK_NAME).exists()),
        ("the rejected run left no sidecar",
         not (rejected_root / drv.SIDECAR_NAME).exists()),
        ("document pages carry their author's brackets and are left to lint",
         rc_document == 0 and (document_root / "wiki" / "a.md").is_file()),
        ("a mark a reader can still read is left to lint rather than rolling "
         "back the whole session",
         rc_readable == 0
         and (readable_root / "wiki" / "derived" / "b.md").is_file()),
    )
    assert not unmet, (
        "only an unreadable mark from a projection origin is rejected; "
        f"unmet: {unmet}")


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
