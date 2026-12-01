#!/usr/bin/env python3
from __future__ import annotations

import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.stdout.reconfigure(encoding="utf-8")

REPO_ROOT = Path(__file__).resolve().parent.parent.parent.parent
HOOKS = REPO_ROOT / "plugins" / "taskflow" / "hooks"
sys.path.insert(0, str(HOOKS))
import touched_capture as tc  # noqa: E402

TOUCHED = HOOKS / "touched_capture.py"
STOP = HOOKS / "session_progress_capture.py"
REAL_STATE = REPO_ROOT / "_projects" / "_state"

SID = "cpdestin-1111-2222-3333-444455556666"
TASK_DIR = "_projects/demo/tasks/1_in_progress"
TASK_REL = f"{TASK_DIR}/2026-01-01_demo-task.md"
TASK_KEY = "demo/2026-01-01_demo-task.md"
TASK_BODY = (
    "---\npriority: LOW\n---\n\n# demo task\n\n## Next Steps\n\n- [ ] step\n\n"
    "<!-- @log:begin -->\n<!-- @log:end -->\n"
)
ENV = dict(os.environ, PYTHONUTF8="1", PYTHONDONTWRITEBYTECODE="1")

PASS = 0
FAIL = 0


def check(cond: bool, msg: str) -> None:
    global PASS, FAIL
    if cond:
        PASS += 1
        print(f"  PASS: {msg}")
    else:
        FAIL += 1
        print(f"  FAIL: {msg}")


def die(msg: str) -> None:
    print(f"  ABORT: {msg}")
    raise SystemExit(2)


UNIT_CASES = [
    ("U1", "cp a.md b.md", None, ["b.md"]),
    ("U2", "cp a.md b.md 2>&1", None, ["b.md"]),
    ("U3", "cp -p a.md b.md c/", None, ["c/a.md", "c/b.md"]),
    ("U4", "cp -t d a.md b.md", None, ["d/a.md", "d/b.md"]),
    ("U5", "cp --target-directory=d x/a.md", None, ["d/a.md"]),
    ("U6", "cp --target-directory d x/a.md", None, ["d/a.md"]),
    ("U7", "cp -rt d a b", None, ["d/a", "d/b"]),
    ("U8", "cp -S .bak a.md b.md", None, ["b.md"]),
    ("U9", "cp --suffix=.bak a.md b.md", None, ["b.md"]),
    ("U10", "cp -- -x.md y.md", None, ["y.md"]),
    ("U11", "cp a.md", None, []),
    ("U12", "cp a.md dir/", None, ["dir/a.md"]),
    ("U13", "cp -T a d/", None, ["d/"]),
    ("U14", "cp *.md dir/", None, ["dir/"]),
    ("U15", "cp a.md $B/", None, ["$B/a.md"]),
    ("U16", 'cp "a b.md" c/', None, ["c/a b.md"]),
    ("U17", "cp src/a.md d", lambda p: p == "d", ["d/a.md"]),
    ("U18", "cp src/a.md d", lambda p: False, ["d"]),
    ("U19", "cp -T src/a.md d", lambda p: True, ["d"]),
    ("U20", "echo x && cp a.md b.md", None, ["b.md"]),
    ("C1", "mv a.md b.md", None, ["a.md", "b.md"]),
    ("C2", "rm z.md", None, ["z.md"]),
    ("C3", "echo x | tee t.md", None, ["t.md"]),
]


def parse(cmd: str, isdir) -> list[str] | str:
    try:
        if isdir is None:
            return tc.extract_bash_paths(cmd)
        return tc.extract_bash_paths(cmd, isdir=isdir)
    except TypeError as e:
        return f"<{e}>"


def unit_cases() -> None:
    for tid, cmd, isdir, expected in UNIT_CASES:
        got = parse(cmd, isdir)
        check(got == expected,
              f"{tid} {cmd!r} records cp's destination only, never a source "
              f"(expected {expected}, got {got})")
    got = tc.extract_bash_paths("cp a.md d")
    check(got == ["d"],
          f"U21 with no isdir callback the parse stays pure and keeps the operand "
          f"as written (got {got})")


def ancestors_with_state(start: Path) -> list[str]:
    hits: list[str] = []
    d = start.resolve()
    while True:
        if (d / "_projects" / "_state").is_dir():
            hits.append(str(d))
        if d.parent == d:
            return hits
        d = d.parent


def msys_of(p: Path) -> str:
    s = str(p.resolve()).replace("\\", "/")
    return "/" + s[0].lower() + s[2:]


def build_ws(root: Path) -> Path:
    (root / TASK_DIR).mkdir(parents=True)
    (root / "_projects" / "demo" / "tasks" / "0_todo").mkdir(parents=True)
    (root / "_projects" / "_state").mkdir(parents=True)
    (root / "src").mkdir()
    (root / "tmp" / "bk").mkdir(parents=True)
    io.open(root / TASK_REL, "w", encoding="utf-8").write(TASK_BODY)
    io.open(root / "src" / "a.md", "w", encoding="utf-8").write("a\n")
    io.open(root / "backup.md", "w", encoding="utf-8").write(TASK_BODY)
    io.open(root / "_projects" / "_state" / f"{SID}.json", "w",
            encoding="utf-8").write(json.dumps({"session_id": SID, "project": "demo"}))
    return root


def run(hook: Path, cwd: Path, payload: dict) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["uv", "run", "--no-project", "python", str(hook)],
        cwd=str(cwd), input=json.dumps(payload), capture_output=True,
        text=True, encoding="utf-8", errors="strict", env=ENV, timeout=120,
    )


def bash(ws: Path, command: str) -> None:
    r = run(TOUCHED, ws, {"session_id": SID, "hook_event_name": "PostToolUse",
                          "cwd": str(ws), "tool_name": "Bash",
                          "tool_input": {"command": command}})
    if r.returncode != 0:
        die(f"touched_capture exited {r.returncode}: {r.stderr.strip()[:300]}")


def ledger(ws: Path) -> list[str] | None:
    p = ws / "_projects" / "_state" / f"{SID}.touched"
    if not p.exists():
        return None
    return io.open(p, encoding="utf-8").read().splitlines()


def stop(ws: Path) -> tuple[str | None, list | None]:
    r = run(STOP, ws, {"session_id": SID, "hook_event_name": "Stop", "cwd": str(ws),
                       "stop_hook_active": False, "last_assistant_message": "done"})
    if r.returncode != 0:
        die(f"Stop hook exited {r.returncode}: {r.stderr.strip()[:300]}")
    decision = None
    out = (r.stdout or "").strip()
    if out:
        decision = json.loads(out).get("decision")
    bp = ws / "_projects" / "_state" / f"{SID}.bind"
    items = None
    if bp.exists():
        cap = json.loads(io.open(bp, encoding="utf-8").read()).get("capture") or {}
        got = cap.get("items")
        items = got.get("tasks") if isinstance(got, dict) else None
    return decision, items


def e2e_arms(tmp: Path) -> None:
    ws = build_ws(tmp / "e1")
    bash(ws, f"cp -p {TASK_REL} backup.md")
    got = ledger(ws)
    decision, items = stop(ws)
    check(got == ["backup.md"] and decision is None and not items,
          f"E1 copying a task out only reads it, so the task is not bound "
          f"(ledger={got} decision={decision} tasks={items})")

    ws = build_ws(tmp / "e2")
    bash(ws, f"cp backup.md {TASK_REL}")
    got = ledger(ws)
    decision, items = stop(ws)
    check(got == [TASK_REL] and decision == "block" and items == [TASK_KEY],
          f"E2 copying over a task writes it, so the task is bound "
          f"(ledger={got} decision={decision} tasks={items})")

    ws = build_ws(tmp / "e3")
    dest = msys_of(ws / "tmp" / "bk") + "/" if os.name == "nt" else "tmp/bk/"
    bash(ws, f"cp -p {TASK_REL} {dest}; printf 'y\\n' >> src/marker.md")
    got = ledger(ws)
    decision, items = stop(ws)
    check(got == ["src/marker.md"] and not items,
          f"E3 a backup into the scratch tree records nothing for the task, and the "
          f"marker proves the hook ran (ledger={got} tasks={items})")

    ws = build_ws(tmp / "e4")
    bash(ws, f'mv "{ws / TASK_REL}" tmp/copy.md')
    got = ledger(ws)
    check(got == [TASK_REL],
          f"E4 one command touching both trees keeps the non-scratch path and drops "
          f"the scratch one (ledger={got})")

    ws = build_ws(tmp / "e5")
    io.open(ws / TASK_DIR / "a.md", "w", encoding="utf-8").write(TASK_BODY)
    bash(ws, f"cp src/a.md {TASK_DIR}/")
    got = ledger(ws)
    decision, items = stop(ws)
    check(got == [f"{TASK_DIR}/a.md"] and decision == "block"
          and items == ["demo/a.md"],
          f"E5 a copy into a task directory records the file it created and binds "
          f"it (ledger={got} decision={decision} tasks={items})")

    ws = build_ws(tmp / "e6")
    bash(ws, f"cp src/a.md {TASK_DIR}")
    got = ledger(ws)
    check(got == [f"{TASK_DIR}/a.md"],
          f"E6 a destination with no trailing slash that exists as a directory is "
          f"expanded through the hook's own isdir check (ledger={got})")

    ws = build_ws(tmp / "c1")
    bash(ws, f"mv _projects/demo/tasks/0_todo/2026-01-01_demo-task.md {TASK_DIR}/")
    decision, items = stop(ws)
    check(decision == "block" and items == [TASK_KEY],
          f"C1 control: mv keeps its source, which is what binds a status move "
          f"(decision={decision} tasks={items})")


def main() -> int:
    unit_cases()
    before = sorted(os.listdir(REAL_STATE)) if REAL_STATE.is_dir() else []
    tmp = Path(tempfile.mkdtemp(prefix="tf_cp_dest_"))
    try:
        hits = ancestors_with_state(tmp)
        if hits:
            die(f"temp tree is not isolated: ancestor(s) hold _projects/_state: {hits}")
        try:
            tmp.resolve().relative_to(REPO_ROOT)
            die("temp tree is inside the repository")
        except ValueError:
            pass
        check(True, "isolation: temp tree has no _projects/_state ancestor and is outside the repo")
        e2e_arms(tmp)
        after = sorted(os.listdir(REAL_STATE)) if REAL_STATE.is_dir() else []
        leaked = [f for f in after if SID in f]
        check(not leaked, f"no synthetic-SID file reached the real state dir (got {leaked})")
        check(set(before) - set(after) == set(),
              f"no real state entry disappeared (missing {sorted(set(before) - set(after))})")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    print(f"\n{PASS} passed, {FAIL} failed")
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
