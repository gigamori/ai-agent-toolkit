#!/usr/bin/env python3
# /// script
# requires-python = ">=3.10"
# dependencies = ["pyyaml"]
# ///
from __future__ import annotations

import ast
import contextlib
import datetime
import io
import re
import shutil
import sys
import tempfile
from pathlib import Path

TESTS_DIR = Path(__file__).resolve().parent
SCRIPTS_DIR = TESTS_DIR.parent / "scripts"
sys.path.insert(0, str(SCRIPTS_DIR))
import check_progress as cp  # noqa: E402

SAMPLE_V2 = TESTS_DIR / "fixtures" / "sample-v2"
EMPTY_INDEX = "| File | Description | Tags | Updated |\n|---|---|---|---|\n"
LABEL_RE = re.compile(r"^  \[([a-z0-9_]+)\] ", re.MULTILINE)
FOOTER_INPUTS = {"notes_summary_coverage", "near_duplicate_pairs", "qmd_vector_coverage"}
WITNESS = "notes_index"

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


def new_project(root: Path, name: str = "proj") -> Path:
    project_dir = root / "_projects" / name
    project_dir.mkdir(parents=True)
    return project_dir


def copy_sample_v2(root: Path) -> Path:
    project_dir = root / "_projects" / "sample-v2"
    shutil.copytree(SAMPLE_V2, project_dir)
    return project_dir


def table_progress(rows_by_section: dict[str, list[str]]) -> str:
    parts = ["# Progress: proj\n\n", cp.TABLE_BEGIN, "\n"]
    for section, rows in rows_by_section.items():
        parts.append(f"## {section}\n\n| # | Priority | Task | Date | Link |\n|---|---|---|---|---|\n")
        parts.extend(f"{r}\n" for r in rows)
        parts.append("\n")
    parts.append("<!-- @table:end -->\n")
    return "".join(parts)


def seed_task_links(root: Path) -> Path:
    p = new_project(root)
    write(p / "tasks" / "0_todo" / "2026-01-02_here.md", "# Here\n")
    write(p / "progress.md", table_progress({
        "TODO": ["| 1 | MID | Missing | 2026-01-01 | @tasks/0_todo/2026-01-01_missing.md |"],
        "In Progress": ["| 1 | MID | Here | 2026-01-02 | @tasks/0_todo/2026-01-02_here.md |"],
    }))
    return p


def seed_notes_index(root: Path) -> Path:
    p = copy_sample_v2(root)
    with (p / "project-notes" / "index.md").open("a", encoding="utf-8") as fh:
        fh.write("| specs/gone.md | two columns only |\n")
    return p


def seed_desc_length(root: Path) -> Path:
    p = new_project(root)
    write(p / "project-notes" / "index.md", EMPTY_INDEX + f"| specs/a.md | {'x' * 101} | t | 2026-01-01 |\n")
    write(p / "project-notes" / "specs" / "a.md", "# a\n")
    return p


def seed_nested_dir(root: Path) -> Path:
    p = new_project(root)
    (p / "project-notes" / "specs" / "sub").mkdir(parents=True)
    return p


def seed_summary_length(root: Path) -> Path:
    p = new_project(root)
    write(p / "project-notes" / "specs" / "long.md", f"---\nsummary: {'s' * 501}\n---\n\n# L\n")
    return p


def seed_anchor_dangling(root: Path) -> Path:
    p = new_project(root)
    write(p / "project-notes" / "specs" / "anchored.md",
          "---\nanchors:\n  - no/such/file.py\n---\n\n# A\n")
    return p


def seed_project_marker(root: Path) -> Path:
    p = new_project(root, "seedproj")
    write(root / "_projects" / "index.md", "# Index\n\n- other\n")
    return p


def seed_task_body_links(root: Path) -> Path:
    p = new_project(root)
    write(p / "tasks" / "0_todo" / "2026-01-01_a.md",
          "# A\n\nlink @tasks/0_todo/2026-01-01_missing.md\n")
    return p


def seed_summary_h1(root: Path) -> Path:
    p = new_project(root)
    write(p / "tasks" / "2_done" / "2026-01-01_done.md", "# Real Title\n")
    write(p / "progress.md", table_progress({
        "Completed": ["| 1 | MID | Other Title | 2026-01-01 | @tasks/2_done/2026-01-01_done.md |"],
    }))
    return p


def seed_filename(root: Path) -> Path:
    p = new_project(root)
    write(p / "tasks" / "0_todo" / "bad-name.md", "# Bad\n")
    return p


def seed_orphan_lock(root: Path) -> Path:
    p = new_project(root)
    write(p / ".locks" / "2026-01-01_gone.md.lock", "")
    return p


def seed_duplicate_basename(root: Path) -> Path:
    p = new_project(root)
    write(p / "tasks" / "0_todo" / "2026-01-01_dup.md", "# Dup\n")
    write(p / "tasks" / "_archive" / "2026-01-01_dup.md", "# Dup\n")
    return p


def seed_duplicate_table_region(root: Path) -> Path:
    p = new_project(root)
    region = f"{cp.TABLE_BEGIN}\n<!-- @table:end -->\n"
    write(p / "progress.md", "# P\n\n" + region + "\n" + region)
    return p


SEEDS = {
    "check_progress_task_links": (seed_task_links, {"task_link", "task_status"}),
    "check_notes_index_consistency": (seed_notes_index, {"notes_index", "notes_index_arity"}),
    "check_notes_index_desc_length": (seed_desc_length, {"notes_index_desc_len"}),
    "check_notes_nested_dir": (seed_nested_dir, {"notes_nested_dir"}),
    "check_notes_summary_length": (seed_summary_length, {"notes_summary_length"}),
    "check_notes_anchor_dangling": (seed_anchor_dangling, {"notes_anchor_dangling"}),
    "check_task_stale": (copy_sample_v2, {"stale"}),
    "check_project_marker": (seed_project_marker, {"project_registration"}),
    "check_task_body_links": (seed_task_body_links, {"task_body_link"}),
    "check_progress_summary_h1_sync": (seed_summary_h1, {"summary_h1"}),
    "check_filename_convention": (seed_filename, {"filename"}),
    "check_pending_approval": (copy_sample_v2, {"pending_approval"}),
    "check_orphan_lock": (seed_orphan_lock, {"orphan_lock"}),
    "check_duplicate_basename": (seed_duplicate_basename, {"duplicate_basename"}),
    "check_duplicate_table_region": (seed_duplicate_table_region, {"duplicate_table_region"}),
}


def run_main(project_dir: Path) -> tuple[int | None, str, BaseException | None]:
    buf = io.StringIO()
    try:
        with contextlib.redirect_stdout(buf):
            rc = cp.main([str(project_dir)])
    except Exception as exc:
        return None, buf.getvalue(), exc
    return rc, buf.getvalue(), None


def labels_in(out: str) -> set[str]:
    return set(LABEL_RE.findall(out))


def wired_checks(source: str) -> tuple[set[str], list[str]]:
    tree = ast.parse(source)
    main_fn = next((n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "main"), None)
    if main_fn is None:
        return set(), ["no top-level main() in the source"]
    found: set[str] = set()
    unresolved: list[str] = []
    for node in ast.walk(main_fn):
        if not isinstance(node, ast.Call) or not isinstance(node.func, ast.Name):
            continue
        callee = node.func.id
        if callee.startswith("check_"):
            found.add(callee)
        elif callee == "run_isolated":
            target = node.args[1] if len(node.args) > 1 else None
            if isinstance(target, ast.Name) and target.id.startswith("check_"):
                found.add(target.id)
            elif not (isinstance(target, ast.Name) and target.id in FOOTER_INPUTS):
                shown = target.id if isinstance(target, ast.Name) else ast.dump(target) if target else "missing"
                unresolved.append(f"run_isolated at line {node.lineno} runs {shown}")
    return found, unresolved


def wiring_failures(source: str) -> list[str]:
    found, unresolved = wired_checks(source)
    reasons = []
    if not found:
        reasons.append("extracted 0 wired checks")
    reasons.extend(f"unresolved: {u}" for u in unresolved)
    missing = sorted(set(SEEDS) - found)
    extra = sorted(found - set(SEEDS))
    if missing:
        reasons.append(f"seeded but not wired: {missing}")
    if extra:
        reasons.append(f"wired but not seeded: {extra}")
    return reasons


def test_p1_wiring_lockstep() -> None:
    print("--- P1: every check main() runs has a reach seed, and every seed's check is wired ---")
    source = (SCRIPTS_DIR / "check_progress.py").read_text(encoding="utf-8")
    found, _ = wired_checks(source)
    print(f"  wired checks: {len(found)}")
    reasons = wiring_failures(source)
    check(not reasons, f"main()'s check calls equal the P2 seed table ({len(SEEDS)} rows): {reasons}")
    check(len(found) == len(SEEDS) and len(found) > 0,
          f"wired check count equals the seed table size (got {len(found)} vs {len(SEEDS)})")

    line = "    run_isolated(result, check_orphan_lock, project_dir, result)\n"
    check(source.count(line) == 1,
          f"control setup: the check_orphan_lock call line occurs once in the source (got {source.count(line)})")
    reasons = wiring_failures(source.replace(line, "", 1))
    check(reasons == ["seeded but not wired: ['check_orphan_lock']"],
          f"control: removing one call line reports exactly that check as unwired (got {reasons})")

    loop_main = (
        "def main(argv=None):\n"
        "    result = None\n"
        "    for fn in (check_a, check_b):\n"
        "        run_isolated(result, fn, None, result)\n"
        "    return 0\n"
    )
    found, unresolved = wired_checks(loop_main)
    check(not found and unresolved and wiring_failures(loop_main),
          f"control: a loop-shaped main() fails as unresolved with 0 extracted, never passes "
          f"(found {sorted(found)}, unresolved {unresolved})")


def test_p2_reach_matrix() -> None:
    print("--- P2: each wired check's finding reaches main()'s stdout, and only that check produces it ---")
    vanished = 0
    for name, (seed, labels) in SEEDS.items():
        with tempfile.TemporaryDirectory() as d:
            project = seed(Path(d))
            rc, out, exc = run_main(project)
            got = labels_in(out)
            check(exc is None and rc == 1 and labels <= got,
                  f"{name}: main() exits 1 and prints {sorted(labels)} for its seed "
                  f"(rc={rc}, exc={exc!r}, labels={sorted(got)})")
            check("check_error" not in got, f"{name}: its seed raises nothing inside main()")

            original = getattr(cp, name)
            setattr(cp, name, lambda *a, **k: 0)
            try:
                rc2, out2, exc2 = run_main(project)
            finally:
                setattr(cp, name, original)
            left = labels & labels_in(out2)
            if exc2 is None and not left:
                vanished += 1
            check(exc2 is None and not left,
                  f"control {name}: with the check replaced by a no-op its labels leave stdout, "
                  f"so the finding above is attributed to this check (left {sorted(left)}, exc={exc2!r})")
    check(vanished == len(SEEDS), f"control: {vanished} of {len(SEEDS)} no-op patches removed their labels")


CORPUS = [
    ("bare date", "priority: MID\nupdated: 2026-09-02", "A", True),
    ("unquoted timestamp", "priority: MID\nupdated: 2026-09-02T21:33:50+09:00", "A", True),
    ("quoted timestamp", 'priority: MID\nupdated: "2026-09-02T21:33:50+09:00"', "A", False),
    ("empty value", "priority: MID\nupdated:", "A", False),
    ("integer", "priority: MID\nupdated: 20260902", "A", False),
    ("list", "priority: MID\nupdated: [2026-09-02]", "A", False),
    ("no updated key", "priority: MID", "A", False),
    ("non-mapping frontmatter", "- a\n- b", "A", False),
    ("day out of range", "priority: MID\nupdated: 2026-02-30", "B", False),
    ("month out of range", "priority: MID\nupdated: 2026-13-01", "B", False),
    ("hour out of range", "priority: MID\nupdated: 2026-09-02T25:00:00+09:00", "B", False),
]
FOLDERS = ("0_todo", "1_in_progress")


def corpus_project(root: Path, frontmatter: str, folder: str) -> Path:
    p = new_project(root)
    write(p / "tasks" / folder / "2026-09-02_x.md", f"---\n{frontmatter}\n---\n\n# T\n")
    write(p / "project-notes" / "index.md", EMPTY_INDEX)
    write(p / "project-notes" / "specs" / "witness.md", "# witness\n")
    return p


def reaches_output(project: Path) -> tuple[str | None, set[str], str]:
    rc, out, exc = run_main(project)
    if exc is not None:
        return f"main() raised {type(exc).__name__}: {exc} with {len(out)} chars on stdout", set(), out
    if not out.startswith(("OK:", "FINDINGS:")):
        return f"stdout does not begin with OK: or FINDINGS: ({out[:60]!r})", set(), out
    labels = labels_in(out)
    if WITNESS not in labels:
        return f"the witness finding [{WITNESS}] computed before the task checks is missing", labels, out
    return None, labels, out


def row_failure(project: Path, tier: str, stale_expected: bool) -> str | None:
    reason, labels, out = reaches_output(project)
    if reason:
        return reason
    if tier == "A":
        if "check_error" in labels:
            msg = next((l.strip() for l in out.splitlines() if "raised" in l), "").split(" \u2014 ")[0]
            return f"a tolerated shape produced check_error: {msg}"
        if stale_expected and "stale" not in labels:
            return f"the stale finding is missing (labels {sorted(labels)})"
    elif "check_error" not in labels or "ValueError" not in out:
        return f"no check_error naming ValueError (labels {sorted(labels)})"
    return None


def parse_date_without_datetime_branch(value: object) -> datetime.date | None:
    if isinstance(value, datetime.date):
        return value
    if isinstance(value, str):
        try:
            return datetime.date.fromisoformat(value)
        except ValueError:
            return None
    return None


def isolation_off(result, fn, project_dir, *args, fallback=None):
    return fn(project_dir, *args)


def test_p3_hostile_corpus() -> None:
    print("--- P3: hostile updated: values never cost the findings computed around them ---")
    rows = 0
    for name, frontmatter, tier, stale_expected in CORPUS:
        for folder in FOLDERS:
            with tempfile.TemporaryDirectory() as d:
                reason = row_failure(corpus_project(Path(d), frontmatter, folder), tier, stale_expected)
            rows += 1
            expect = ("reaches stdout with no check_error" if tier == "A"
                      else "reaches stdout as a check_error finding naming ValueError, witness kept")
            check(reason is None, f"tier {tier} {name} in {folder}: {expect} (got {reason})")
    print(f"  corpus rows run: {rows}")
    check(rows == len(CORPUS) * len(FOLDERS) and rows > 0, f"every corpus row ran (got {rows})")

    original = cp.parse_date
    cp.parse_date = parse_date_without_datetime_branch
    try:
        with tempfile.TemporaryDirectory() as d:
            reason = row_failure(corpus_project(Path(d), CORPUS[1][1], "1_in_progress"), "A", True)
    finally:
        cp.parse_date = original
    check(reason is not None,
          f"control: with parse_date unable to coerce a YAML timestamp, the unquoted-timestamp row fails "
          f"(got {reason})")

    original = cp.run_isolated
    cp.run_isolated = isolation_off
    try:
        with tempfile.TemporaryDirectory() as d:
            reason = row_failure(corpus_project(Path(d), CORPUS[8][1], "0_todo"), "B", False)
    finally:
        cp.run_isolated = original
    check(reason is not None and reason.startswith("main() raised ValueError") and "0 chars on stdout" in reason,
          f"control: with per-check isolation removed, the day-out-of-range row empties stdout (got {reason})")


def main() -> int:
    print("=== check_progress.py: computed findings reach main()'s output ===")
    test_p1_wiring_lockstep()
    test_p2_reach_matrix()
    test_p3_hostile_corpus()
    print()
    if FAIL == 0:
        print(f"All {PASS} checks passed.")
        return 0
    print(f"{FAIL} failed, {PASS} passed.")
    return 1


if __name__ == "__main__":
    sys.exit(main())
