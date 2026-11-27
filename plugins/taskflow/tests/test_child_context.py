#!/usr/bin/env python3
from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.stdout.reconfigure(encoding="utf-8")

REPO_ROOT = Path(__file__).resolve().parents[3]
HOOKS = REPO_ROOT / "plugins" / "taskflow" / "hooks"
CHILD_HOOK = HOOKS / "child_context.py"
INIT_HOOK = HOOKS / "session_init.py"
REAL_STATE = REPO_ROOT / "_projects" / "_state"

SID = "chctx000-0000-4000-8000-000000000000"
PROGRESS_MARKER = "[Progress Session] session_id="
INDEX_MARK = "INDEX-MARK-foo 索引"
RULES_MARK = "RULES-MARK-foo 規則"
FRONTMATTER = "inject_every_turn: false\nmax_lines: 100\n"
HEADER_FOO = (
    "[Project Context: foo] This session's prompt names the taskflow project foo. "
    "The index and rules below are reference for your task. "
    "The parent session owns the project's tasks, progress and notes; leave them alone unless your task asks. "
    "Where a rule conflicts with your task, follow the rule and report the conflict in your result. "
    "A mode contract in your prompt still governs the actions it covers."
)
NOTICE = "[Project Context] pj:missing names no project under _projects/; no project context was loaded."

PASS = 0
FAIL = 0


def ok(msg: str) -> None:
    global PASS
    PASS += 1
    print(f"  PASS: {msg}")


def bad(msg: str) -> None:
    global FAIL
    FAIL += 1
    print(f"  FAIL: {msg}")


def check(cond: bool, msg: str) -> None:
    ok(msg) if cond else bad(msg)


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


def assert_isolated(ws: Path) -> None:
    try:
        ws.resolve().relative_to(REPO_ROOT.resolve())
    except ValueError:
        pass
    else:
        die(f"workspace {ws} is inside the repo tree {REPO_ROOT}")
    hits = ancestors_with_state(ws.parent)
    if hits:
        die(f"ancestor(s) of {ws} hold _projects/_state: {hits}")


def put(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(text.encode("utf-8"))


def build_fixture(ws: Path) -> Path:
    projects = ws / "_projects"
    (projects / "_state").mkdir(parents=True, exist_ok=True)
    put(projects / "_state" / "seed.json", json.dumps({"seed": 1}))
    put(projects / "foo" / "index.md", f"# foo\n\n{INDEX_MARK}\n")
    put(projects / "foo" / "rules.md", f"---\n{FRONTMATTER}---\n\n## rule one\n\n{RULES_MARK}\n")
    put(projects / "onlyindex" / "index.md", "# onlyindex\n\nINDEX-MARK-onlyindex\n")
    put(projects / "onlyrules" / "rules.md", "## rule x\n\nRULES-MARK-onlyrules\n")
    put(projects / "a" / "index.md", "# a\n\nINDEX-MARK-a\n")
    put(projects / "b" / "index.md", "# b\n\nINDEX-MARK-b\n")
    assert_isolated(ws)
    return ws


def state_snapshot(ws: Path) -> dict[str, str]:
    state = ws / "_projects" / "_state"
    if not state.is_dir():
        return {}
    return {
        p.relative_to(state).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
        for p in sorted(state.rglob("*")) if p.is_file()
    }


def real_state_names() -> list[str]:
    return sorted(os.listdir(REAL_STATE)) if REAL_STATE.is_dir() else []


def live_prefixes(before: list[str], after: list[str]) -> set[str]:
    jb = {n[:8] for n in before if n.endswith(".json") and len(n) == 41}
    ja = {n[:8] for n in after if n.endswith(".json") and len(n) == 41}
    return jb & ja


def run_script(script: Path, ws: Path, payload: dict) -> tuple[int, str]:
    uv = shutil.which("uv")
    if not uv:
        die("uv not found on PATH")
    env = dict(os.environ, PYTHONUTF8="1")
    proc = subprocess.run(
        [uv, "run", "--no-project", "python", str(script)],
        input=json.dumps(payload).encode("utf-8"),
        cwd=str(ws),
        env=env,
        capture_output=True,
    )
    return proc.returncode, proc.stdout.decode("utf-8")


def child(ws: Path, prompt: str) -> tuple[int, str, str]:
    before = state_snapshot(ws)
    rc, raw = run_script(CHILD_HOOK, ws, {"prompt": prompt, "cwd": str(ws)})
    after = state_snapshot(ws)
    ctx = ""
    try:
        obj = json.loads(raw)
        ctx = obj.get("hookSpecificOutput", {}).get("additionalContext", "")
    except ValueError:
        pass
    check(rc == 0, f"exit 0 for prompt {prompt[:40]!r}")
    check(before == after, f"_projects/_state unchanged for prompt {prompt[:40]!r}")
    return rc, raw, ctx


def expect_empty(label: str, ws: Path, prompt: str) -> None:
    rc, raw, ctx = child(ws, prompt)
    check(raw.strip() == "{}", f"{label}: positive marker, hook emitted exactly {{}} (got {raw.strip()[:60]!r})")
    check(ctx == "", f"{label}: no additionalContext")


def injection_holds(ctx: str) -> bool:
    return (
        "[Project Context: foo]" in ctx
        and "[Project Index: foo]" in ctx
        and INDEX_MARK in ctx
        and "[Project Rules: foo]" in ctx
        and RULES_MARK in ctx
        and "inject_every_turn" not in ctx
    )


def state_unchanged(before: dict[str, str], after: dict[str, str]) -> bool:
    return before == after


def no_session_marker(ctx: str) -> bool:
    return PROGRESS_MARKER not in ctx


def main() -> int:
    for hook in (CHILD_HOOK, INIT_HOOK):
        if not hook.is_file():
            die(f"missing hook {hook}")

    real_before = real_state_names()
    base = Path(tempfile.mkdtemp(prefix="child-context-"))
    assert_isolated(base)
    ok(f"isolated: {base} is outside the repo and no ancestor holds _projects/_state")

    ws = build_fixture(base / "main")
    contexts: list[str] = []

    print("[index and rules injected]")
    rc, raw, ctx = child(ws, "Task: pj:foo\nDo the thing.")
    contexts.append(ctx)
    obj = json.loads(raw)
    check(obj["hookSpecificOutput"]["hookEventName"] == "UserPromptSubmit", "positive marker, UserPromptSubmit output emitted")
    check(injection_holds(ctx), "header, index and rules (frontmatter stripped) are all present")
    positions = [ctx.find(s) for s in ("[Project Context: foo]", "[Project Index: foo]", "[Project Rules: foo]")]
    check(all(p >= 0 for p in positions) and positions == sorted(positions), "order is header, index, rules")
    check(ctx.startswith(HEADER_FOO + "\n\n[Project Index: foo]"), "header text is exactly the specified header, followed by the index block")
    check("`_projects/foo/rules.md`" in ctx, "rules line names the rules.md path to re-open")

    print("[control] removing rules.md turns the injection predicate red")
    ws_ctl = build_fixture(base / "ctl_norules")
    (ws_ctl / "_projects" / "foo" / "rules.md").unlink()
    rc, raw, ctl_ctx = child(ws_ctl, "Task: pj:foo\nDo the thing.")
    check(raw.strip() != "" and "additionalContext" in raw, "control: positive marker, hook still injected the index")
    check(not injection_holds(ctl_ctx), "control: injection predicate is red without rules.md")

    print("[no rules.md]")
    rc, raw, ctx = child(ws, "pj:onlyindex")
    contexts.append(ctx)
    check("[Project Context: onlyindex]" in ctx and "INDEX-MARK-onlyindex" in ctx, "header and index injected")
    check("[Project Rules:" not in ctx, "no rules block")

    print("[no index.md]")
    rc, raw, ctx = child(ws, "pj:onlyrules")
    contexts.append(ctx)
    check("[Project Context: onlyrules]" in ctx and "RULES-MARK-onlyrules" in ctx, "header and rules injected")
    check("[Project Index:" not in ctx, "no index block")

    print("[project directory missing]")
    rc, raw, ctx = child(ws, "pj:missing do it")
    contexts.append(ctx)
    check(ctx == NOTICE, f"one-line notice only (got {ctx[:100]!r})")

    print("[pj:none]")
    expect_empty("pj:none", ws, "pj:none and go")

    print("[pj:?]")
    expect_empty("pj:?", ws, "pj:? list them")

    print("[no pj:]")
    expect_empty("no pj:", ws, "just do the task, no token")

    print("[pj: outside the 500-char window]")
    expect_empty("pj: outside window", ws, "x" * 500 + " pj:foo do it")
    rc, raw, ctx = child(ws, "x" * 495 + " pj:foo do it")
    contexts.append(ctx)
    check(ctx.startswith("[Project Context] pj:f names"),
          f"window boundary: pj: ending at char 500 is read as project 'f' (got {ctx[:60]!r})")

    print("[norouter inside the window]")
    expect_empty("norouter before pj:", ws, "norouter pj:foo do it")
    expect_empty("norouter after pj:", ws, "pj:foo norouter do it")

    print("[first of two pj: wins]")
    rc, raw, ctx = child(ws, "pj:a first, pj:b second")
    contexts.append(ctx)
    check("INDEX-MARK-a" in ctx and "INDEX-MARK-b" not in ctx, "a is injected, b is not")
    rc, raw, ctx = child(ws, "pj:b first, pj:a second")
    contexts.append(ctx)
    check("INDEX-MARK-b" in ctx and "INDEX-MARK-a" not in ctx, "order decides (b first gives b)")

    print("[no _projects/ under the root]")
    bare = base / "bare"
    bare.mkdir()
    assert_isolated(bare)
    expect_empty("no _projects", bare, "pj:foo do it")
    check(not (bare / "_projects").exists(), "hook created no _projects/")

    print("[injected text never carries the session marker]")
    check(len(contexts) >= 7, f"{len(contexts)} injected contexts collected")
    check(all(no_session_marker(c) for c in contexts), "none contains '[Progress Session] session_id='")

    print("[control] session_init on the same fixture")
    ws_init = build_fixture(base / "ctl_init")
    before = state_snapshot(ws_init)
    rc, raw = run_script(INIT_HOOK, ws_init, {"session_id": SID, "prompt": "pj:foo do it", "transcript_path": ""})
    after = state_snapshot(ws_init)
    init_ctx = ""
    try:
        init_ctx = json.loads(raw).get("hookSpecificOutput", {}).get("additionalContext", "")
    except ValueError:
        pass
    check(rc == 0 and init_ctx != "", "control: positive marker, session_init exited 0 and injected context")
    check(not state_unchanged(before, after), "control: state-unchanged predicate is red after session_init (it wrote state)")
    check(f"{SID}.json" in after and f"{SID}.json" not in before, "control: the written file is the session's state json")
    check(not no_session_marker(init_ctx), "control: session-marker predicate is red on session_init output")

    print("[real _projects/_state unchanged]")
    real_after = real_state_names()
    live = live_prefixes(real_before, real_after)
    stable_before = [n for n in real_before if n[:8] not in live]
    stable_after = [n for n in real_after if n[:8] not in live]
    check(stable_before == stable_after,
          f"real _projects/_state names unchanged outside live sessions ({len(stable_before)} -> {len(stable_after)})")
    check(not any(SID in n for n in real_after), "real _projects/_state holds no artifact of the synthetic session id (36-char query)")

    print()
    print(f"executed {PASS + FAIL} checks")
    if FAIL:
        print(f"{FAIL} failed, {PASS} passed. Workspace kept: {base}")
        return 1
    shutil.rmtree(base, ignore_errors=True)
    print(f"All {PASS} checks passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
