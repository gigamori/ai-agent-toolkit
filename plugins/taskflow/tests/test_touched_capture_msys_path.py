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
TOUCHED = HOOKS / "touched_capture.py"
READ = HOOKS / "read_capture.py"
STOP = HOOKS / "session_progress_capture.py"
REAL_STATE = REPO_ROOT / "_projects" / "_state"

SID = "msyspath-1111-2222-3333-444455556666"
TASK_REL = "_projects/demo/tasks/1_in_progress/2026-01-01_demo-task.md"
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


def drive_of(p: Path) -> str:
    return str(p.resolve()).replace("\\", "/")


def build_ws(root: Path) -> Path:
    (root / "_projects" / "demo" / "tasks" / "1_in_progress").mkdir(parents=True)
    (root / "_projects" / "_state").mkdir(parents=True)
    (root / "src").mkdir()
    io.open(root / TASK_REL, "w", encoding="utf-8").write(TASK_BODY)
    io.open(root / "src" / "a.md", "w", encoding="utf-8").write("a\n")
    io.open(root / "_projects" / "_state" / f"{SID}.json", "w",
            encoding="utf-8").write(json.dumps({"session_id": SID, "project": "demo"}))
    return root


def run(hook: Path, cwd: Path, payload: dict) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["uv", "run", "--no-project", "python", str(hook)],
        cwd=str(cwd), input=json.dumps(payload), capture_output=True,
        text=True, encoding="utf-8", errors="strict", env=ENV, timeout=120,
    )


def post_tool(ws: Path, tool: str, tool_input: dict, hook: Path = TOUCHED) -> None:
    r = run(hook, ws, {"session_id": SID, "hook_event_name": "PostToolUse",
                       "cwd": str(ws), "tool_name": tool, "tool_input": tool_input})
    if r.returncode != 0:
        die(f"{hook.name} exited {r.returncode}: {r.stderr.strip()[:300]}")


def bash(ws: Path, command: str) -> None:
    post_tool(ws, "Bash", {"command": command})


def ledger(ws: Path, suffix: str = "touched") -> list[str] | None:
    p = ws / "_projects" / "_state" / f"{SID}.{suffix}"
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


def windows_arms(tmp: Path) -> int:
    ran = 0

    ws = build_ws(tmp / "m1")
    bash(ws, f"printf 'x\\n' >> {msys_of(ws / TASK_REL)}")
    check(ledger(ws) == [TASK_REL],
          f"M1 a Git Bash /c/ redirect target inside the workspace is recorded "
          f"repo-relative so extract_project can bind it (got {ledger(ws)})")
    ran += 1

    ws = build_ws(tmp / "m2")
    bash(ws, f"printf 'x\\n' | tee -a {msys_of(ws / TASK_REL)}")
    check(ledger(ws) == [TASK_REL],
          f"M2 a /c/ tee -a operand is recorded repo-relative (got {ledger(ws)})")
    ran += 1

    ws = build_ws(tmp / "m3")
    bash(ws, f"mv src/a.md {msys_of(ws / TASK_REL)}")
    got = ledger(ws) or []
    check(TASK_REL in got and not any(ln.startswith("/") or ":" in ln for ln in got),
          f"M3 a /c/ mv destination is recorded repo-relative and no operand stays "
          f"absolute (got {got})")
    ran += 1

    ws = build_ws(tmp / "m4")
    post_tool(ws, "Write", {"file_path": msys_of(ws / "src" / "w.py"), "content": "x"})
    check(ledger(ws) == ["src/w.py"],
          f"M4 a Write file_path spelled /c/ is recorded repo-relative (got {ledger(ws)})")
    ran += 1

    ws = build_ws(tmp / "m5")
    bash(ws, f"printf 'x\\n' >> {msys_of(ws / 'tmp' / 's.md')}; printf 'y\\n' >> src/marker.md")
    check(ledger(ws) == ["src/marker.md"],
          f"M5 a /c/ write under the workspace tmp/ is dropped like its relative "
          f"spelling, and the marker proves the hook ran (got {ledger(ws)})")
    ran += 1

    ws = build_ws(tmp / "m6")
    bash(ws, f"printf 'x\\n' >> {msys_of(ws / '_projects' / '_state' / 'z.txt')}; "
             f"printf 'y\\n' >> src/marker2.md")
    check(ledger(ws) == ["src/marker2.md"],
          f"M6 a /c/ write into the state dir is dropped like its relative "
          f"spelling (got {ledger(ws)})")
    ran += 1

    ws = build_ws(tmp / "m7")
    post_tool(ws, "Read", {"file_path": msys_of(ws / "src" / "r.py")}, hook=READ)
    check(ledger(ws, "reads") == ["src/r.py"],
          f"M7 read_capture shares normalize_path, so a /c/ Read is recorded "
          f"repo-relative instead of dropped as absolute (got {ledger(ws, 'reads')})")
    ran += 1

    ws = build_ws(tmp / "s1")
    bash(ws, f"printf 'x\\n' >> {msys_of(ws / TASK_REL)}")
    decision, items = stop(ws)
    check(decision == "block" and items == [TASK_KEY],
          f"S1 the Stop after a /c/ task write opens a capture round bound to that "
          f"task (decision={decision} tasks={items})")
    ran += 1

    ws = build_ws(tmp / "s2")
    io.open(ws / "_projects" / "_state" / f"{SID}.touched", "w", encoding="utf-8",
            newline="\n").write(msys_of(ws / TASK_REL) + "\n")
    decision, items = stop(ws)
    check(decision == "block" and items == [TASK_KEY],
          f"S2 a /c/ line already in a ledger is still bound on the read side, "
          f"since session_progress_capture uses the same normalize_path "
          f"(decision={decision} tasks={items})")
    ran += 1

    ws = build_ws(tmp / "c1")
    bash(ws, f"printf 'x\\n' >> {drive_of(ws / TASK_REL)}")
    check(ledger(ws) == [TASK_REL],
          f"C1 control: the drive-letter spelling is recorded repo-relative (got {ledger(ws)})")

    ws = build_ws(tmp / "c2")
    bash(ws, f"printf 'x\\n' >> {TASK_REL}")
    check(ledger(ws) == [TASK_REL],
          f"C2 control: the relative spelling is recorded as written (got {ledger(ws)})")

    ws = build_ws(tmp / "n1")
    bash(ws, "printf 'x\\n' >> /outside/abs.md")
    check(ledger(ws) == ["/outside/abs.md"],
          f"N1 only a single-letter first segment is a drive; /outside/ stays "
          f"verbatim (got {ledger(ws)})")

    other = tmp / "elsewhere"
    other.mkdir()
    ws = build_ws(tmp / "n2")
    bash(ws, f"printf 'x\\n' >> {msys_of(other / 'x.md')}")
    got = ledger(ws) or []
    decision, items = stop(ws)
    check(len(got) == 1 and not got[0].startswith("_projects/") and got[0] != "x.md"
          and not items,
          f"N2 a /c/ path outside the workspace is not stripped into a relative "
          f"one and binds nothing (ledger={got} tasks={items})")
    return ran


def posix_arm(tmp: Path) -> None:
    ws = build_ws(tmp / "p1")
    bash(ws, "printf 'x\\n' >> /c/demo/x.md")
    check(ledger(ws) == ["/c/demo/x.md"],
          f"P1 on POSIX /c/ is a real absolute path and is kept verbatim (got {ledger(ws)})")


def main() -> int:
    before = sorted(os.listdir(REAL_STATE)) if REAL_STATE.is_dir() else []
    tmp = Path(tempfile.mkdtemp(prefix="tf_msys_path_"))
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

        if os.name == "nt":
            ran = windows_arms(tmp)
            check(ran > 0, f"MSYS arms ran on Windows (count={ran})")
        else:
            print("  SKIP: M1-M7, S1, S2, C1, C2, N1, N2 need Windows")
            posix_arm(tmp)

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
