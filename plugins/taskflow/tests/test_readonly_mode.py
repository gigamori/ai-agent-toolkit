#!/usr/bin/env python3
from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.stdout.reconfigure(encoding="utf-8")

REPO_ROOT = Path(__file__).resolve().parents[3]
PLUGIN = REPO_ROOT / "plugins" / "taskflow"
HOOKS_JSON = PLUGIN / "hooks" / "hooks.json"
PROMPTS = PLUGIN / "prompts"
REAL_STATE = REPO_ROOT / "_projects" / "_state"

sys.path.insert(0, str(PLUGIN / "hooks"))
import readonly  # noqa: E402

SID = "f0ae0000-1111-2222-3333-444455556666"
STALE = "f0ae0001-1111-2222-3333-444455556666"
PROJECT = "demo"
TASK_BASE = "2026-01-01_demo-task.md"
TASK_REL = f"_projects/{PROJECT}/tasks/1_in_progress/{TASK_BASE}"
NOTE_REL = f"_projects/{PROJECT}/project-notes/specs/demo-note.md"
STALE_AGE_S = 8 * 86400

WRITE_DIRECTIVES = ("AUTOSAVE", "TASK WRITE", "/progress", "/pj-rules",
                    "ACTION_REQUIRED", "Next Steps", "@log", "[Forked Session]")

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


def assert_isolated(root: Path) -> None:
    hits = ancestors_with_state(root)
    if hits:
        die(f"temp tree is not isolated: ancestor(s) hold _projects/_state: {hits}")
    try:
        root.resolve().relative_to(REPO_ROOT.resolve())
    except ValueError:
        ok(f"temp tree {root} is outside the repo and no ancestor holds _projects/_state")
    else:
        die(f"temp tree is inside the repo ({REPO_ROOT})")


def real_state_snapshot() -> tuple[int, str]:
    names = sorted(n for n in os.listdir(REAL_STATE) if n.startswith("f0ae")) if REAL_STATE.is_dir() else []
    return len(names), hashlib.md5("\n".join(names).encode("utf-8")).hexdigest()


def hook_scripts() -> list[str]:
    data = json.loads(HOOKS_JSON.read_text(encoding="utf-8"))
    out: list[str] = []
    for groups in data["hooks"].values():
        for group in groups:
            for h in group["hooks"]:
                name = h["command"].rsplit("/hooks/", 1)[1].strip()
                if name not in out:
                    out.append(name)
    return out


def write(p: Path, text: str) -> None:
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text, encoding="utf-8", newline="\n")


def build_ws(root: Path) -> tuple[Path, Path]:
    ws = root / "ws"
    proj = ws / "_projects" / PROJECT
    write(ws / "src" / "a.py", "x = 1\n")
    write(ws / "_projects" / "index.md",
          "| Project | Description | Target |\n|---------|-------------|--------|\n"
          f"| {PROJECT} | demo project | src |\n")
    write(proj / "index.md", f"# {PROJECT}\n\ndemo project\n\n## Target\n- src\n\n## Scope\n- demo\n")
    write(proj / "rules.md", "## demo-rule\n\n- keep src tidy\n")
    write(proj / "progress.md",
          f"# {PROJECT} progress\n\n<!-- @table:begin -->\n<!-- @table:end -->\n\n## Open Issues\n")
    write(ws / TASK_REL,
          "---\npriority: HIGH\ncreated: 2026-01-01\nupdated: 2026-01-01\n---\n\n"
          "# demo task\n\n## Next Steps\n\n- continue\n\n<!-- @log:begin -->\n<!-- @log:end -->\n")
    write(proj / "project-notes" / "index.md",
          "| File | Description | Tags | Updated |\n|------|-------------|------|---------|\n"
          "| specs/demo-note.md | demo readonly note | demo | 2026-01-01 |\n")
    write(ws / NOTE_REL, "---\nsummary: demo readonly note\nanchors: [src/a.py]\n---\n\n# demo note\n")
    state = ws / "_projects" / "_state"
    write(state / f"{SID}.json", json.dumps({"project": PROJECT, "rules_loaded": True,
                                             "indexed_project": PROJECT, "guidelines_loaded": True,
                                             "project_rules_indexed": PROJECT, "origin": "cc"}))
    write(state / f"{SID}.touched", f"{TASK_REL}\n")
    stale = state / f"{STALE}.touched"
    write(stale, "src/a.py\n")
    old = time.time() - STALE_AGE_S
    os.utime(stale, (old, old))
    cfg = root / "cfg"
    write(cfg / "plans" / "plan.md", "# plan\n")
    return ws, cfg


def snapshot(ws: Path) -> dict[str, str]:
    out: dict[str, str] = {}
    base = ws / "_projects"
    for dirpath, dirnames, filenames in os.walk(base):
        for d in dirnames:
            out[os.path.relpath(os.path.join(dirpath, d), base).replace("\\", "/") + "/"] = "<dir>"
        for f in filenames:
            p = os.path.join(dirpath, f)
            with open(p, "rb") as fh:
                out[os.path.relpath(p, base).replace("\\", "/")] = hashlib.sha256(fh.read()).hexdigest()
    return out


def diff(before: dict[str, str], after: dict[str, str]) -> list[str]:
    keys = sorted(set(before) | set(after))
    return [k for k in keys if before.get(k) != after.get(k)]


def payloads(ws: Path, prompt: str) -> dict[str, list[dict]]:
    base = {"session_id": SID, "transcript_path": "", "cwd": str(ws)}
    task = str(ws / TASK_REL)
    return {
        "session_init.py": [{**base, "hook_event_name": "UserPromptSubmit", "prompt": prompt}],
        "notes_index_reminder.py": [{**base, "hook_event_name": "PreToolUse", "tool_name": "Write",
                                     "tool_input": {"file_path": str(ws / NOTE_REL), "content": "x"}}],
        "notes_scan_gate.py": [{**base, "hook_event_name": "PreToolUse", "tool_name": "Grep",
                                "tool_input": {"pattern": "demo",
                                               "path": str(ws / "_projects" / PROJECT / "project-notes")}}],
        "task_rebuild_progress.py": [{**base, "hook_event_name": "PostToolUse", "tool_name": "Edit",
                                      "tool_input": {"file_path": task}}],
        "touched_capture.py": [{**base, "hook_event_name": "PostToolUse", "tool_name": "Write",
                                "tool_input": {"file_path": str(ws / "src" / "a.py")}},
                               {**base, "hook_event_name": "PostToolUse", "tool_name": "Edit",
                                "tool_input": {"file_path": task}}],
        "read_capture.py": [{**base, "hook_event_name": "PostToolUse", "tool_name": "Read",
                             "tool_input": {"file_path": str(ws / "src" / "a.py")}}],
        "precompact_flush.py": [{**base, "hook_event_name": "PreCompact", "trigger": "auto",
                                 "custom_instructions": ""}],
        "session_compact_reset.py": [{**base, "hook_event_name": "SessionStart", "source": "compact"}],
        "session_sync.py": [{**base, "hook_event_name": "Stop", "stop_hook_active": False}],
        "session_progress_capture.py": [{**base, "hook_event_name": "Stop", "stop_hook_active": False,
                                         "last_assistant_message": f"[pj:{PROJECT}] done"}],
    }


TURN_ORDER = ("session_init.py", "notes_index_reminder.py", "notes_scan_gate.py",
              "task_rebuild_progress.py", "touched_capture.py", "read_capture.py",
              "precompact_flush.py", "session_compact_reset.py", "session_sync.py",
              "session_progress_capture.py")


def arm_env(cfg: Path, extra: dict[str, str]) -> dict[str, str]:
    env = {k: v for k, v in os.environ.items() if not k.startswith("TASKFLOW_")}
    env["CLAUDE_CONFIG_DIR"] = str(cfg)
    env["TASKFLOW_NOTES_PUSH"] = "lexical"
    env["PYTHONUTF8"] = "1"
    env.update(extra)
    return env


def run_hook(ws: Path, env: dict[str, str], script: str, payload: dict) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["uv", "run", "--no-project", "python", str(PLUGIN / "hooks" / script)],
        cwd=str(ws), env=env, input=json.dumps(payload), capture_output=True,
        text=True, encoding="utf-8", errors="replace", timeout=120,
    )


def run_turn(ws: Path, env: dict[str, str], prompt: str) -> dict[str, list[subprocess.CompletedProcess]]:
    table = payloads(ws, prompt)
    return {s: [run_hook(ws, env, s, p) for p in table[s]] for s in TURN_ORDER}


def context_of(cp: subprocess.CompletedProcess) -> str:
    out = cp.stdout.strip()
    if not out:
        return ""
    return json.loads(out).get("hookSpecificOutput", {}).get("additionalContext", "")


def check_rc(results: dict[str, list[subprocess.CompletedProcess]], label: str) -> None:
    bad_rc = {s: [(c.returncode, c.stderr[-300:]) for c in cps if c.returncode != 0]
              for s, cps in results.items()}
    bad_rc = {s: v for s, v in bad_rc.items() if v}
    check(not bad_rc, f"{label}: every hook exits 0 (failures: {bad_rc})")


def check_readonly_context(ctx: str, label: str) -> None:
    found = [d for d in WRITE_DIRECTIVES if d in ctx]
    check(not found, f"{label}: the injected context carries no write directive (found {found})")
    check(readonly.READONLY_NOTICE in ctx, f"{label}: the read-only notice is injected")


def check_silent_side_hooks(results: dict[str, list[subprocess.CompletedProcess]], label: str) -> None:
    for s in ("notes_index_reminder.py", "task_rebuild_progress.py", "precompact_flush.py",
              "session_sync.py", "session_progress_capture.py"):
        outs = [c.stdout.strip() for c in results[s]]
        check(all(o == "" for o in outs),
              f"{label}: {s} emits nothing in read-only mode, so no index.md rule, rebuild ack, flush line or Stop block reaches the model (got {outs})")
    gate = results["notes_scan_gate.py"][0].stdout
    check('"deny"' in gate, f"{label}: notes_scan_gate still denies a corpus Grep, since it guards a read route and writes nothing")


def test_allowlists() -> None:
    print("--- read-only allowlists name existing sections ---")
    routing = (PROMPTS / "project_routing.md").read_text(encoding="utf-8")
    for h in readonly.ROUTING_KEEP:
        check(readonly.filter_sections(routing, (h,)) != "", f"project_routing.md has a `## {h}` section")
    for name, keep in readonly.GUIDELINES_KEEP.items():
        text = (PROMPTS / name).read_text(encoding="utf-8")
        for h in keep:
            check(readonly.filter_sections(text, (h,)) != "", f"{name} has a `## {h}` section")
    filtered = readonly.filter_sections(routing, readonly.ROUTING_KEEP)
    check("## Target" not in filtered and "Project index format" not in filtered,
          "a fenced `## Target` inside a dropped section does not reopen the filter")
    reminder = (PROMPTS / "guidelines_reminder.md").read_text(encoding="utf-8")
    kept = readonly.filter_labeled_lines(reminder, readonly.REMINDER_KEEP)
    for label in readonly.REMINDER_KEEP:
        check(f"\n{label}:" in "\n" + kept, f"guidelines_reminder.md keeps a `{label}:` line")


def test_state_dir_resolution(root: Path) -> None:
    print("--- TASKFLOW_STATE_DIR resolution ---")
    d = str(root / "rostate")
    check(readonly.effective_state_dir("X", {"TASKFLOW_STATE_DIR": d}) == "X",
          "normal mode ignores TASKFLOW_STATE_DIR")
    check(readonly.effective_state_dir("X", {"TASKFLOW_READONLY": "1", "TASKFLOW_STATE_DIR": d}) == os.path.abspath(d),
          "read-only mode takes TASKFLOW_STATE_DIR")
    check(readonly.effective_state_dir("X", {"TASKFLOW_READONLY": "1"}) == "",
          "read-only mode without TASKFLOW_STATE_DIR keeps no state")
    inside = str(root / "ws" / "_projects" / "_state")
    check(readonly.effective_state_dir("X", {"TASKFLOW_READONLY": "1", "TASKFLOW_STATE_DIR": inside}) == "",
          "a TASKFLOW_STATE_DIR under _projects is refused")
    check(not readonly.is_readonly({"TASKFLOW_READONLY": "0"}) and not readonly.is_readonly({}),
          "only the value 1 turns read-only mode on")


def arm_readonly_with_state(root: Path) -> None:
    print("--- arm R-a: TASKFLOW_READONLY=1, TASKFLOW_STATE_DIR outside _projects ---")
    ws, cfg = build_ws(root)
    rostate = root / "rostate"
    env = arm_env(cfg, {"TASKFLOW_READONLY": "1", "TASKFLOW_STATE_DIR": str(rostate)})
    before = snapshot(ws)
    first = run_turn(ws, env, f"pj:{PROJECT} hello")
    second = run_turn(ws, env, "how is src/a.py doing")
    reprime = run_hook(ws, env, "session_init.py", payloads(ws, "after compact")["session_init.py"][0])
    third = run_hook(ws, env, "session_init.py", payloads(ws, "and now")["session_init.py"][0])
    changed = diff(before, snapshot(ws))
    check(not changed, f"R-a: nothing under _projects changed after all hooks ran twice (changed: {changed})")
    check_rc(first, "R-a turn 1")
    check_rc(second, "R-a turn 2")
    check((rostate / f"{SID}.json").is_file(), "R-a: the state json lands in TASKFLOW_STATE_DIR")
    check((rostate / f"{SID}.reads").is_file(), "R-a: the read ledger lands in TASKFLOW_STATE_DIR")
    ctx1 = context_of(first["session_init.py"][0])
    ctx2 = context_of(second["session_init.py"][0])
    check("## Running the project router" in context_of(reprime),
          "R-a: the compact reset in TASKFLOW_STATE_DIR makes the next turn inject the full routing text again")
    ctx3 = context_of(third)
    check(f"state_file={rostate / (SID + '.json')}" in ctx1,
          "R-a: the session header names the state json in TASKFLOW_STATE_DIR")
    check(f"current_project={PROJECT}" in ctx2,
          "R-a: turn 2 without pj: keeps the project through the state in TASKFLOW_STATE_DIR")
    for label, ctx in (("R-a turn 1", ctx1), ("R-a turn 2", ctx2), ("R-a turn 3", ctx3)):
        check_readonly_context(ctx, label)
    for marker in (f"[Project Index: {PROJECT}]", f"[Project Rules: {PROJECT}]",
                   "## Running the project router", "## Loading", "project-notes (index rows):"):
        check(marker in ctx1, f"R-a turn 1: the read-side block {marker!r} is still injected")
    check("[taskflow guidelines reminder]" in ctx3 and "ROUTER:" in ctx3 and "RESPONSE LEADING LINES:" in ctx3,
          "R-a turn 3: the per-turn reminder keeps the ROUTER and leading-lines lines")
    check_silent_side_hooks(first, "R-a turn 1")


def arm_readonly_stateless(root: Path, label: str, extra: dict[str, str]) -> None:
    print(f"--- arm {label}: TASKFLOW_READONLY=1, no usable TASKFLOW_STATE_DIR ---")
    ws, cfg = build_ws(root)
    env = arm_env(cfg, {"TASKFLOW_READONLY": "1", **extra})
    before = snapshot(ws)
    first = run_turn(ws, env, f"pj:{PROJECT} hello")
    second = run_turn(ws, env, "hello again")
    changed = diff(before, snapshot(ws))
    check(not changed, f"{label}: nothing under _projects changed (changed: {changed})")
    check_rc(first, f"{label} turn 1")
    ctx1 = context_of(first["session_init.py"][0])
    check("state_file=- " in ctx1 and f"current_project={PROJECT}" in ctx1,
          f"{label}: the header carries state_file=- and the pj: project")
    check_readonly_context(ctx1, f"{label} turn 1")
    check(second["session_init.py"][0].stdout.strip() == "{}",
          f"{label}: without state, a turn with no pj: injects nothing")
    check_silent_side_hooks(first, f"{label} turn 1")


def arm_child_context(root: Path) -> None:
    print("--- child_context.py (adapter-only hook, not in hooks.json) ---")
    ws, cfg = build_ws(root)
    payload = {"prompt": f"pj:{PROJECT} do the subtask", "cwd": str(ws)}
    before = snapshot(ws)
    ro = run_hook(ws, arm_env(cfg, {"TASKFLOW_READONLY": "1"}), "child_context.py", payload)
    normal = run_hook(ws, arm_env(cfg, {}), "child_context.py", payload)
    check(not diff(before, snapshot(ws)), "child_context writes nothing under _projects in either mode")
    ro_ctx, normal_ctx = context_of(ro), context_of(normal)
    check(readonly.READONLY_NOTICE in ro_ctx and "unless your task asks" not in ro_ctx,
          "read-only child context carries the notice and drops the licence to change tasks")
    check("unless your task asks" in normal_ctx and readonly.READONLY_NOTICE not in normal_ctx,
          "normal child context keeps its wording and carries no notice")


def arm_control(root: Path) -> None:
    print("--- arm C: control, TASKFLOW_READONLY=0 with TASKFLOW_STATE_DIR set ---")
    ws, cfg = build_ws(root)
    ctlstate = root / "ctlstate"
    env = arm_env(cfg, {"TASKFLOW_READONLY": "0", "TASKFLOW_STATE_DIR": str(ctlstate)})
    before = snapshot(ws)
    first = run_turn(ws, env, f"pj:{PROJECT} hello")
    changed = diff(before, snapshot(ws))
    print(f"  (control changed: {changed})")
    check_rc(first, "C")
    check(len(changed) >= 1, f"C: the snapshot detects at least one change without read-only mode ({len(changed)} changed)")
    for path, why in (("_state/" + SID + ".reads", "read_capture writes its ledger"),
                      ("_state/" + SID + ".touched", "touched_capture appends"),
                      ("_state/" + STALE + ".touched", "the Stop sweep removes the stale marker"),
                      (f"{PROJECT}/plans/plan.md", "session_sync copies the plan"),
                      (f"{PROJECT}/progress.md", "the rebuild hook rewrites the table")):
        check(path in changed, f"C: {path} changed because {why}")
    check(not ctlstate.exists(), "C: normal mode never writes to TASKFLOW_STATE_DIR")


def main() -> int:
    print("=== read-only mode (TASKFLOW_READONLY) ===")
    scripts = hook_scripts()
    missing = [s for s in scripts if s not in TURN_ORDER]
    check(not missing, f"every hooks.json script has a payload in this test (missing: {missing})")
    test_allowlists()
    real_before = real_state_snapshot()
    for arm in (test_state_dir_resolution, arm_readonly_with_state,
                lambda r: arm_readonly_stateless(r, "R-b", {}),
                lambda r: arm_readonly_stateless(
                    r, "R-c", {"TASKFLOW_STATE_DIR": str(r / "ws" / "_projects" / "_state")}),
                arm_child_context, arm_control):
        root = Path(tempfile.mkdtemp(prefix="tf-readonly-"))
        assert_isolated(root)
        arm(root)
        print(f"  (temp tree kept for inspection: {root})")
    real_after = real_state_snapshot()
    check(real_before == real_after,
          f"no synthetic-SID file reached the real _projects/_state (before={real_before}, after={real_after})")
    print()
    if FAIL == 0:
        print(f"All {PASS} checks passed.")
        return 0
    print(f"{FAIL} failed, {PASS} passed.")
    return 1


if __name__ == "__main__":
    sys.exit(main())
