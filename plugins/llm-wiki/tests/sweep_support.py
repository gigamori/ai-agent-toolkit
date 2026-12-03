import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

from llmwiki.ingest import cc_log_project
from llmwiki.ingest import ingest_driver as drv

HOOK = Path(__file__).resolve().parents[1] / "hooks" / "wiki_sweep_capture.py"
SID = "11111111-2222-3333-4444-555555555555"

SCHEMA = """---
config:
  activation_scope: scoped
  read_grounding:  implicit
  write_mode:      {write_mode}
  write_autocommit: auto
  override_scope:  operation
  apply_fanout_k:  {k}
  max_count:       {max_count}
  max_bytes:       10485760
---
# SCHEMA
"""


def make_wiki(base, *, write_mode="implicit", k=10, max_count=100):
    root = Path(base) / "wiki-root"
    root.mkdir()
    (root / ".llmwiki").write_text("version: 1\nschema: SCHEMA.md\n", encoding="utf-8")
    (root / "SCHEMA.md").write_text(
        SCHEMA.format(write_mode=write_mode, k=k, max_count=max_count),
        encoding="utf-8")
    (root / "index.md").write_text("# Index\n", encoding="utf-8")
    (root / "log.md").write_text("# Log\n", encoding="utf-8")
    return root


def make_docs(base, names=("a", "b", "c")):
    d = Path(base) / "docs"
    d.mkdir()
    for n in names:
        (d / f"{n}.md").write_text(f"# {n}\n\nbody of {n}\n", encoding="utf-8")
    return d


def cli(capsys, *argv):
    rc = drv.main(list(argv))
    cap = capsys.readouterr()
    out = json.loads(cap.out) if cap.out.strip() else None
    return rc, out, cap.err


def start_docs(capsys, root, source, *extra, sid=SID):
    return cli(capsys, "sweep-start", str(root), f"--sid={sid}", "--items=docs",
               f"--source={source}", *extra)


def start_sessions(capsys, root, *extra, sid=SID):
    return cli(capsys, "sweep-start", str(root), f"--sid={sid}",
               "--items=sessions", *extra)


def nxt(capsys, root, *extra, sid=SID):
    return cli(capsys, "sweep-next", str(root), f"--sid={sid}", *extra)


def capture(entry, text, *, sid=SID, **override):
    payload = {
        "session_id": sid,
        "tool_name": "Agent",
        "tool_input": {"description": entry["description"],
                       "prompt": entry["prompt"],
                       "subagent_type": entry["subagent_type"],
                       "run_in_background": False},
        "tool_response": {"status": "completed",
                          "content": [{"type": "text", "text": text}]},
    }
    payload.update(override)
    temp = tempfile.gettempdir()
    env = dict(os.environ, TMP=temp, TEMP=temp, TMPDIR=temp, PYTHONUTF8="1")
    return subprocess.run(
        [sys.executable, str(HOOK)], input=json.dumps(payload),
        capture_output=True, text=True, encoding="utf-8", timeout=60, env=env)


def item_of(entry):
    m = re.search(r"(?:file|sid) \d+/\d+ (\S+)", entry["description"])
    return m.group(1) if m else entry["description"]


def page_name(item):
    return Path(item).stem


def stage1_reply(item, *, tier="wiki", pages=None):
    pages = pages if pages is not None else [f"{tier}/{page_name(item)}.md"]
    return json.dumps({
        "touched": pages,
        "edits": [{"rel_path": p, "op": "create", "title": f"T {p}",
                   "summary": f"S {p}", "proposal": "p"} for p in pages],
        "contradictions": [], "doc_type": "default"})


def stage2_reply(rel_paths):
    return json.dumps([{"rel_path": p, "content": f"# {Path(p).stem}\n\nbody\n"}
                       for p in rel_paths])


def cluster_of(entry):
    return [m for m in re.findall(r"^- (\S+)$", entry["prompt"], re.M)]


def play(capsys, root, rc, action, *, stage1=None, stage2=None, answers=None,
         sid=SID, log=None):
    lines = []
    while action is not None and action["action"] in ("dispatch", "ask"):
        lines.extend(action["report"])
        if log is not None:
            log.append(action)
        if action["action"] == "dispatch":
            for entry in action["dispatch"]:
                if entry["subagent_type"].endswith("extract"):
                    fn = stage1
                else:
                    fn = stage2
                text = fn(entry) if fn is not None else None
                if text is not None:
                    capture(entry, text, sid=sid)
            rc, action, _ = nxt(capsys, root, sid=sid)
        else:
            answer = answers(action["ask"])
            rc, action, _ = nxt(capsys, root, f"--answer={answer}", sid=sid)
    if action is not None:
        action = dict(action, report=lines + action["report"])
    return rc, action


def default_stage1(entry):
    return stage1_reply(item_of(entry))


def default_stage2(entry):
    return stage2_reply(cluster_of(entry))


def sweep_dirs():
    return sorted(Path(tempfile.gettempdir()).glob(f"{drv.SWEEP_DIR_PREFIX}*"))


def residue(root):
    return [n for n in (".llmwiki.lock", ".llmwiki.txn", ".llmwiki.txn.d")
            if (Path(root) / n).exists()]


def install_session_fakes(monkeypatch, sids, *, scope="pj", write_mode="implicit",
                          ledger_skipped=None, refiled=None, same_markdown=False,
                          turns_total=5):
    calls = {"plan": [], "batch": [], "project": []}

    def session_plan(wiki_root, **kw):
        calls["plan"].append(kw)
        return {"sids": list(sids), "scope": scope, "pattern": "state/*.json",
                "filtered_out": 0, "write_mode": write_mode}

    def project_batch(wiki_root, given, *, kind="auto", _dest_dir=None,
                      _narrow_scan=False):
        calls["batch"].append(list(given))
        calls.setdefault("batch_narrow", []).append(_narrow_scan)
        out = Path(_dest_dir)
        out.mkdir(parents=True, exist_ok=True)
        turns = {}
        for sid in given:
            p = out / f"{sid}.json"
            p.write_text(json.dumps({"sid": sid, "origin": "fe_b_prime",
                                     "turns": []}), encoding="utf-8")
            turns[sid] = str(p)
        return {"out_dir": str(out), "turns": turns, "scanned": len(given),
                "turns_total": turns_total}

    def project_from_turns(root, sid, turns, *, ledger, refile_sid=None):
        calls["project"].append(sid)
        text = "same" if same_markdown else sid
        skipped = (ledger_skipped or {}).get(sid, 0)
        shown = (refiled or {}).get(sid, 0) if refile_sid else 0
        return cc_log_project.ProjectionResult(
            markdown=f"# CC Session transcript\n\n## Turn 1 [t]\n\n**Human**: {text}\n",
            novel_entries=[{"hash": f"h-{sid}", "first_sid": sid,
                            "first_uuid": "u", "first_ts": "t"}],
            ledger_skipped=skipped, refiled=shown)

    monkeypatch.setattr(drv, "session_plan", session_plan)
    monkeypatch.setattr(drv, "project_batch", project_batch)
    monkeypatch.setattr(cc_log_project, "project_from_turns", project_from_turns)
    return calls
