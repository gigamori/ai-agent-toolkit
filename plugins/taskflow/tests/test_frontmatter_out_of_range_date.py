#!/usr/bin/env python3
# /// script
# requires-python = ">=3.10"
# dependencies = ["pyyaml"]
# ///
from __future__ import annotations

import importlib.util
import subprocess
import sys
import tempfile
from pathlib import Path

TESTS_DIR = Path(__file__).resolve().parent
SCRIPTS_DIR = TESTS_DIR.parent / "scripts"
REPO_ROOT = TESTS_DIR.parents[2]

OUT_OF_RANGE = [
    ("day out of range", "priority: MID\nupdated: 2026-02-30"),
    ("month out of range", "priority: MID\nupdated: 2026-13-01"),
    ("hour out of range", "priority: MID\nupdated: 2026-09-02T25:00:00+09:00"),
]
VALID = "priority: MID\nupdated: 2026-09-02"

PASS = 0
FAIL = 0


def check(cond: bool, label: str) -> None:
    global PASS, FAIL
    if cond:
        PASS += 1
        print(f"  PASS: {label}")
    else:
        FAIL += 1
        print(f"  FAIL: {label}")


def load(path: Path, name: str):
    sys.path.insert(0, str(path.parent))
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


def doc(fm: str) -> str:
    return f"---\n{fm}\n---\n\n# Title\n"


READERS = [
    ("rebuild_progress.parse_frontmatter", SCRIPTS_DIR / "rebuild_progress.py", "rebuild_progress", "parse_frontmatter", lambda r: r is None),
    ("generate_kanban.parse_frontmatter", SCRIPTS_DIR / "generate_kanban.py", "generate_kanban", "parse_frontmatter", lambda r: r == {}),
    ("walk_tasks.parse_frontmatter", SCRIPTS_DIR / "helpers" / "walk_tasks.py", "walk_tasks", "parse_frontmatter", lambda r: r is None),
    ("backfill_notes.frontmatter", SCRIPTS_DIR / "backfill_notes.py", "backfill_notes", "frontmatter", lambda r: r[0] == {}),
]


def valid_parsed(result) -> bool:
    data = result[0] if isinstance(result, tuple) else result
    return isinstance(data, dict) and "updated" in data


def readers() -> None:
    for label, path, modname, fname, is_empty in READERS:
        fn = getattr(load(path, modname), fname)
        try:
            ok = valid_parsed(fn(doc(VALID)))
        except Exception as e:
            ok = False
            print(f"    valid input raised {type(e).__name__}: {e}")
        check(ok, f"{label}: a valid date still parses into a mapping holding `updated`")
        for shape, fm in OUT_OF_RANGE:
            try:
                result = fn(doc(fm))
                raised = None
            except Exception as e:
                result, raised = None, e
            check(raised is None and is_empty(result),
                  f"{label}: {shape} is read as no frontmatter, the same as malformed YAML"
                  + (f" (raised {type(raised).__name__}: {raised})" if raised else ""))


def rebuild_cli() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        try:
            root.resolve().relative_to(REPO_ROOT.resolve())
            check(False, "temp project is outside the repo tree")
            return
        except ValueError:
            check(True, "temp project is outside the repo tree")
        project = root / "_projects" / "p"
        task_dir = project / "tasks" / "0_todo"
        task_dir.mkdir(parents=True)
        (task_dir / "2026-09-02_bad-date.md").write_text(doc(OUT_OF_RANGE[0][1]).replace("# Title", "# Bad date task"), encoding="utf-8")
        (task_dir / "2026-09-02_good-date.md").write_text(doc(VALID).replace("# Title", "# Good date task"), encoding="utf-8")
        proc = subprocess.run([sys.executable, str(SCRIPTS_DIR / "rebuild_progress.py"), str(project)],
                              capture_output=True, text=True, encoding="utf-8", errors="replace", cwd=str(root))
        check(proc.returncode == 0,
              f"rebuild_progress.py exits 0 on a task whose `updated:` is out of range (rc {proc.returncode}, stderr tail {proc.stderr.strip().splitlines()[-1:]})")
        progress = project / "progress.md"
        text = progress.read_text(encoding="utf-8") if progress.exists() else ""
        check("Bad date task" in text and "Good date task" in text,
              "both tasks reach the progress.md table; the bad-date one is not dropped")


def main() -> int:
    print("=== frontmatter readers: out-of-range YAML dates ===")
    readers()
    rebuild_cli()
    print()
    if FAIL:
        print(f"{FAIL} failed, {PASS} passed.")
        return 1
    print(f"All {PASS} checks passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
