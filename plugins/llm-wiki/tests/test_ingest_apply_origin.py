import io
import json

import pytest

from llmwiki import cli
from llmwiki.write import transaction
from llmwiki.write.write_tool import WriteRejected


def _init_wiki_with_txn(tmp_path, origin="fe_b"):
    (tmp_path / ".llmwiki").write_text("version: 1\nschema: SCHEMA.md\n",
                                       encoding="utf-8")
    (tmp_path / "SCHEMA.md").write_text("# SCHEMA\n", encoding="utf-8")
    (tmp_path / "index.md").write_text("# Index\n", encoding="utf-8")
    (tmp_path / "log.md").write_text("# Log\n", encoding="utf-8")
    (tmp_path / transaction.JOURNAL_DIR).mkdir()
    (tmp_path / ".llmwiki.txn").write_text(
        json.dumps({"max_count": 100, "max_bytes": 10485760,
                    "origin": origin, "doc_type": "" if origin == "fe_b" else "transcript"}),
        encoding="utf-8")


def _run_ingest_apply(monkeypatch, root, origin, manifest) -> int:
    monkeypatch.setattr("sys.stdin", io.StringIO(json.dumps(manifest)))
    return cli._ingest_apply([str(root), origin])


def test_fe_pi_log_maps_to_derived_tier(tmp_path, monkeypatch):
    _init_wiki_with_txn(tmp_path, "fe_pi_log")
    with pytest.raises(WriteRejected) as exc:
        _run_ingest_apply(monkeypatch, tmp_path, "fe_pi_log",
                          [{"rel_path": "wiki/evil.md", "content": "x"}])
    assert exc.value.gate == "cross_namespace"
    assert not (tmp_path / "wiki" / "evil.md").exists()


def test_fe_pi_log_derived_target_accepted(tmp_path, monkeypatch):
    _init_wiki_with_txn(tmp_path, "fe_pi_log")
    rc = _run_ingest_apply(monkeypatch, tmp_path, "fe_pi_log",
                           [{"rel_path": "wiki/derived/ok.md", "content": "x"}])
    assert rc == 0
    assert (tmp_path / "wiki" / "derived" / "ok.md").is_file()


def test_fe_b_prime_maps_to_derived_tier(tmp_path, monkeypatch):
    _init_wiki_with_txn(tmp_path, "fe_b_prime")
    with pytest.raises(WriteRejected) as exc:
        _run_ingest_apply(monkeypatch, tmp_path, "fe_b_prime",
                          [{"rel_path": "wiki/evil.md", "content": "x"}])
    assert exc.value.gate == "cross_namespace"


def test_fe_b_maps_to_source_tier(tmp_path, monkeypatch):
    _init_wiki_with_txn(tmp_path)
    rc = _run_ingest_apply(monkeypatch, tmp_path, "fe_b",
                           [{"rel_path": "wiki/from-source.md", "content": "x"}])
    assert rc == 0
    assert (tmp_path / "wiki" / "from-source.md").is_file()


def _expected_page(origin, body):
    if origin == "fe_b":
        return body
    axis = "cc-log" if origin == "fe_b_prime" else "pi-log"
    return f"---\nprovenance: derived\nderived_origin: {axis}\ndoc_type: transcript\n---\n" + body


_LOG_OLD = (
    "# Release log\n\n"
    "Current state (checked 2026-08-01).\n\n"
    "- 2026-04-01: A was merged\n"
    "- 2026-05-02: B was released\n"
)

_UPDATE_TARGETS = [
    ("fe_b", "wiki/release-log.md"),
    ("fe_b_prime", "wiki/derived/release-log.md"),
    ("fe_pi_log", "wiki/derived/release-log.md"),
]


def _seed_page(root, rel, text):
    (root / transaction.JOURNAL_DIR / "backup").mkdir(exist_ok=True)
    page = root / rel
    page.parent.mkdir(parents=True, exist_ok=True)
    page.write_text(text, encoding="utf-8")
    return page


@pytest.mark.parametrize("origin,rel", _UPDATE_TARGETS)
def test_ingest_apply_writes_an_update_that_keeps_every_dated_line(
        tmp_path, monkeypatch, origin, rel):
    _init_wiki_with_txn(tmp_path, origin)
    page = _seed_page(tmp_path, rel, _LOG_OLD)
    rewritten = (
        "# Release log\n\n"
        "Current state (checked 2026-09-01).\n\n"
        "    - 2026-04-01:  A was merged   \n"
        "- 2026-05-02:\tB was released\n"
        "- 2026-09-01: C was shipped\n"
    )
    rc = _run_ingest_apply(
        monkeypatch, tmp_path, origin, [{"rel_path": rel, "content": rewritten}])
    assert rc == 0 and page.read_text(encoding="utf-8") == _expected_page(origin, rewritten), (
        "rewording the statements and respacing the dated lines must pass")


@pytest.mark.parametrize("origin,rel", _UPDATE_TARGETS)
def test_ingest_apply_rejects_an_update_that_drops_a_dated_line(
        tmp_path, monkeypatch, capsys, origin, rel):
    _init_wiki_with_txn(tmp_path, origin)
    page = _seed_page(tmp_path, rel, _LOG_OLD)
    dropping = (
        "# Release log\n\n"
        "Current state (checked 2026-09-01).\n\n"
        "- 2026-05-02: B was released\n"
    )
    with pytest.raises(WriteRejected) as exc:
        _run_ingest_apply(
            monkeypatch, tmp_path, origin, [{"rel_path": rel, "content": dropping}])
    assert exc.value.gate == "history_dropped", (
        "dropping a dated line from an existing page is rejected by the "
        "history gate, whatever the origin")
    assert exc.value.reason.startswith(f"{rel}:5 "), (
        "the reason names the page and the line the old page had it on")
    assert page.read_text(encoding="utf-8") == _LOG_OLD
    assert "REJECTED history_dropped" in capsys.readouterr().out


@pytest.mark.parametrize("origin,rel", _UPDATE_TARGETS)
def test_ingest_apply_does_not_check_a_page_that_has_no_existing_content(
        tmp_path, monkeypatch, origin, rel):
    _init_wiki_with_txn(tmp_path, origin)
    content = "# Fresh\n\n- 2026-04-01: only the new text\n"
    rc = _run_ingest_apply(
        monkeypatch, tmp_path, origin, [{"rel_path": rel, "content": content}])
    assert rc == 0 and (tmp_path / rel).read_text(encoding="utf-8") == _expected_page(origin, content), (
        "a page with no existing content has no dated line to keep, so it is written")


def test_ingest_apply_leaves_a_target_outside_wiki_to_the_write_gate(
        tmp_path, monkeypatch, capsys):
    root = tmp_path / "w"
    root.mkdir()
    _init_wiki_with_txn(root)
    (tmp_path / "outside-log.md").write_text(
        "- 2026-04-01: not a wiki page\n", encoding="utf-8")
    with pytest.raises(WriteRejected) as exc:
        _run_ingest_apply(
            monkeypatch, root, "fe_b",
            [{"rel_path": "../outside-log.md", "content": "# Replaced\n"}])
    assert exc.value.gate == "traversal", (
        "a target outside wiki/ is rejected by the write gate, not by the "
        "dated-line check reading a file that is not a wiki page")
    assert "not a wiki page" not in capsys.readouterr().out
