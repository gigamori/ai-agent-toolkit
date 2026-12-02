#!/usr/bin/env python3
# /// script
# requires-python = ">=3.10"
# dependencies = ["pyyaml"]
# ///
from __future__ import annotations

import os
import subprocess
import sys
import tempfile
from pathlib import Path

TESTS_DIR = Path(__file__).resolve().parent
SCRIPTS_DIR = TESTS_DIR.parent / "scripts"
SCRIPT = SCRIPTS_DIR / "check_progress.py"
REPO_ROOT = TESTS_DIR.parents[2]
LIVE_PROJECTS = REPO_ROOT / "_projects"
EMPTY_INDEX = "| File | Description | Tags | Updated |\n|---|---|---|---|\n"
ISOLATION_OFF = (
    "import sys\n"
    "sys.path.insert(0, sys.argv[1])\n"
    "import check_progress as cp\n"
    "cp.run_isolated = lambda result, fn, project_dir, *args, fallback=None: fn(project_dir, *args)\n"
    "sys.exit(cp.main(sys.argv[2:]))\n"
)

CORPUS = [
    ("bare date", "priority: MID\nupdated: 2026-09-02"),
    ("unquoted timestamp", "priority: MID\nupdated: 2026-09-02T21:33:50+09:00"),
    ("quoted timestamp", 'priority: MID\nupdated: "2026-09-02T21:33:50+09:00"'),
    ("empty value", "priority: MID\nupdated:"),
    ("integer", "priority: MID\nupdated: 20260902"),
    ("list", "priority: MID\nupdated: [2026-09-02]"),
    ("no updated key", "priority: MID"),
    ("non-mapping frontmatter", "- a\n- b"),
    ("day out of range", "priority: MID\nupdated: 2026-02-30"),
    ("month out of range", "priority: MID\nupdated: 2026-13-01"),
    ("hour out of range", "priority: MID\nupdated: 2026-09-02T25:00:00+09:00"),
]
DAY_OUT_OF_RANGE = CORPUS[8][1]
FOLDERS = ("0_todo", "1_in_progress")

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


def write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def corpus_project(projects_root: Path, name: str, frontmatter: str, folder: str) -> Path:
    p = projects_root / name
    write(p / "tasks" / folder / "2026-09-02_x.md", f"---\n{frontmatter}\n---\n\n# T\n")
    write(p / "project-notes" / "index.md", EMPTY_INDEX)
    write(p / "project-notes" / "specs" / "witness.md", "# witness\n")
    return p


def run_cli(project: Path, launcher: list[str] | None = None) -> tuple[int, str, str]:
    cmd = (launcher or [sys.executable, str(SCRIPT)]) + [str(project)]
    env = dict(os.environ, PYTHONUTF8="1",
               TASKFLOW_QMD_BIN=str(project.parent / "no-such-qmd-binary"))
    done = subprocess.run(cmd, shell=False, capture_output=True, encoding="utf-8",
                          errors="strict", env=env, timeout=120)
    return done.returncode, done.stdout, done.stderr


def violates(rc: int, out: str, err: str) -> str | None:
    if rc in (0, 1) and out.startswith(("OK:", "FINDINGS:")):
        return None
    if rc == 2 and err.strip():
        return None
    tail = err.strip().splitlines()[-1:] if err.strip() else []
    if rc == 1 and out == "":
        return f"rc 1 with empty stdout (stderr tail {tail})"
    return f"rc {rc}, stdout begins {out[:40]!r}, stderr tail {tail}"


def isolation_off_launcher(tmp: Path) -> list[str]:
    wrapper = tmp / "isolation_off.py"
    wrapper.write_text(ISOLATION_OFF, encoding="utf-8")
    return [sys.executable, str(wrapper), str(SCRIPTS_DIR)]


def live_projects(projects_root: Path) -> list[Path]:
    if not projects_root.is_dir():
        return []
    return sorted(p for p in projects_root.iterdir() if p.is_dir() and p.name != "_state")


def replay(projects: list[Path], launcher: list[str] | None = None) -> list[tuple[str, str]]:
    failures = []
    for project in projects:
        rc, out, err = run_cli(project, launcher)
        reason = violates(rc, out, err)
        if reason:
            failures.append((project.name, reason))
            continue
        lines = out.splitlines()
        errors = [lines[i + 1].strip().split(" \u2014 ")[0] for i, line in enumerate(lines[:-1])
                  if line.strip().startswith("[check_error]")]
        if errors:
            failures.append((project.name, f"check_error on this data: {errors}"))
    return failures


def test_p4_process_boundary() -> None:
    print("--- P4: the entry point never exits 1 with empty stdout on the corpus ---")
    runs = 0
    with tempfile.TemporaryDirectory() as d:
        for i, (name, frontmatter) in enumerate(CORPUS):
            for folder in FOLDERS:
                project = corpus_project(Path(d) / "_projects", f"c{i}-{folder}", frontmatter, folder)
                rc, out, err = run_cli(project)
                runs += 1
                reason = violates(rc, out, err)
                check(reason is None,
                      f"{name} in {folder}: rc 0/1 with a report on stdout, or rc 2 with stderr "
                      f"(rc={rc}, got {reason})")
    print(f"  entry-point runs: {runs}")
    check(runs == len(CORPUS) * len(FOLDERS) and runs > 0, f"every corpus row ran as a process (got {runs})")

    check(violates(1, "", "Traceback (most recent call last):\nValueError: x\n") is not None,
          "control: rc 1 with empty stdout and a traceback is a violation")
    check(violates(1, "FINDINGS: 1\n", "") is None, "control: rc 1 with a findings report is not a violation")
    check(violates(0, "OK: no drift, no violations, no stale tasks.\n", "") is None,
          "control: rc 0 with the OK line is not a violation")
    check(violates(2, "", "error: not a directory: x\n") is None,
          "control: rc 2 with an error on stderr is the script-error contract, not a violation")

    with tempfile.TemporaryDirectory() as d:
        project = corpus_project(Path(d) / "_projects", "tierb", DAY_OUT_OF_RANGE, "0_todo")
        rc, out, err = run_cli(project, isolation_off_launcher(Path(d)))
        reason = violates(rc, out, err)
    check(reason is not None and reason.startswith("rc 1 with empty stdout") and "ValueError" in err,
          f"control: a real process running main() without per-check isolation on the "
          f"day-out-of-range row is caught (rc={rc}, got {reason})")


def test_p5_live_replay() -> None:
    print("--- P5: the entry point runs to a report on every project in this checkout ---")
    projects = live_projects(LIVE_PROJECTS)
    if not projects:
        print("  SKIPPED: no _projects/ in this checkout")
    else:
        print(f"  live projects scanned: {len(projects)}")
        failures = replay(projects)
        check(not failures,
              f"every live project ends in a report with no check_error; finding content and counts "
              f"are not asserted (failures {failures})")

    with tempfile.TemporaryDirectory() as d:
        root = Path(d) / "_projects"
        corpus_project(root, "tierb", DAY_OUT_OF_RANGE, "0_todo")
        (root / "_state").mkdir()
        found = live_projects(root)
        check([p.name for p in found] == ["tierb"],
              f"control: _state is not replayed as a project (got {[p.name for p in found]})")
        off = replay(found, isolation_off_launcher(Path(d)))
        on = replay(found)
    check(len(off) == 1 and "rc 1 with empty stdout" in off[0][1],
          f"control: the replay catches a process that empties stdout (got {off})")
    check(len(on) == 1 and "check_error" in on[0][1] and "ValueError" in on[0][1],
          f"control: the replay catches a check that raised on the data (got {on})")


def main() -> int:
    print("=== check_progress.py entry point: a crash is never an empty report ===")
    test_p4_process_boundary()
    test_p5_live_replay()
    print()
    if FAIL == 0:
        print(f"All {PASS} checks passed.")
        return 0
    print(f"{FAIL} failed, {PASS} passed.")
    return 1


if __name__ == "__main__":
    sys.exit(main())
