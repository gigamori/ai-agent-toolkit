import io
import json
import os
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from wfrun import claude_cli, llmgate, parser, state, stepio  # noqa: E402
from wfrun.__main__ import main  # noqa: E402
from wfrun.claude_cli import CliResult  # noqa: E402

PARENT_XML = """\
<workflow name="t" version="2" max="10">
  <step id="s1" expect-file="art.txt"><role>W</role><task>write it</task></step>
  <replan id="r1" max-steps="5" retry="1"><role>W</role><task>plan it</task></replan>
</workflow>
"""

CHILD_XML = """\
<workflow name="c" version="2" max="2">
  <step id="x" expect-file="art.txt" schema="@schemas/s.json"><task>t</task></step>
</workflow>
"""

RUNNABLE_XML = """\
<workflow name="t" version="2" max="5">
  <step id="s1" tools="Read"><task>do it</task></step>
</workflow>
"""

OK_RESULT = CliResult(ok=True, text="ok", cost_usd=0.0)


def run_cli(argv):
    out, err = io.StringIO(), io.StringIO()
    with redirect_stdout(out), redirect_stderr(err):
        try:
            code = main(list(argv))
        except SystemExit as e:
            code = e.code
    return code, out.getvalue().strip(), err.getvalue()


class TmpCase(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.proj = self.root / "proj"
        self.proj.mkdir()
        self.elsewhere = self.root / "elsewhere"
        self.elsewhere.mkdir()
        self.run_dir = self.root / "run"
        (self.run_dir / "steps").mkdir(parents=True)
        self.xml = self.proj / "wf.xml"
        self.xml.write_text(PARENT_XML, encoding="utf-8")
        self.vars = self.run_dir / "vars.json"
        self.vars.write_text("{}", encoding="utf-8")
        previous = os.getcwd()
        os.chdir(self.elsewhere)
        self.addCleanup(os.chdir, previous)
        env = mock.patch.dict(os.environ, {"CLAUDE_CODE_SESSION_ID": ""})
        env.start()
        self.addCleanup(env.stop)

    def place_continuation(self, base_dir="default"):
        child = self.run_dir / "replans" / "r1_c01_a01.xml"
        child.parent.mkdir(parents=True, exist_ok=True)
        child.write_text(CHILD_XML, encoding="utf-8")
        entry = {"node_id": "r1", "cycle": 1, "attempt": 1,
                 "output": str(child), "dispatched_at": 0, "timeout": 100,
                 "caps": {"parent_max": 10, "max_steps": 5, "log_base": 0}}
        if base_dir == "default":
            base_dir = self.proj.as_posix()
        if base_dir is not None:
            entry["base_dir"] = base_dir
        (self.run_dir / "replans" / "r1_replan.json").write_text(
            json.dumps([entry]), encoding="utf-8")
        return child


class TestWorkflowBaseDir(TmpCase):
    def test_a_top_level_workflow_is_based_at_its_own_directory(self):
        self.assertEqual(llmgate.workflow_base_dir(self.xml), self.proj)

    def test_a_continuation_is_based_at_the_recorded_directory(self):
        child = self.place_continuation()
        self.assertEqual(llmgate.workflow_base_dir(child), self.proj)
        self.assertNotEqual(child.parent, self.proj)

    def test_a_continuation_without_a_recorded_base_is_an_error(self):
        child = self.place_continuation(base_dir=None)
        with self.assertRaises(llmgate.BaseDirError):
            llmgate.workflow_base_dir(child)

    def test_a_directory_named_replans_without_a_ledger_is_not_a_continuation(self):
        plain = self.run_dir / "replans" / "wf.xml"
        plain.parent.mkdir(parents=True)
        plain.write_text(PARENT_XML, encoding="utf-8")
        self.assertEqual(llmgate.workflow_base_dir(plain), plain.parent)


class TestLoadWorkflow(TmpCase):
    def test_a_top_level_workflow_fails_as_parse_file_does(self):
        bad = self.proj / "sjis.xml"
        bad.write_bytes('<?xml version="1.0" encoding="shift_jis"?>'
                        '<workflow name="日本" version="2" max="3">'
                        '<step id="s"><task>t</task></step></workflow>'
                        .encode("shift_jis"))
        with self.assertRaises(Exception) as expected:
            parser.parse_file(bad)
        with self.assertRaises(Exception) as actual:
            llmgate.load_workflow(bad)
        self.assertIs(type(actual.exception), type(expected.exception))

    def test_a_top_level_workflow_loads_with_its_directory(self):
        wf, base = llmgate.load_workflow(self.xml)
        self.assertEqual(wf.name, "t")
        self.assertEqual(base, self.proj)

    def test_a_continuation_resolves_schema_at_the_original_base(self):
        (self.proj / "schemas").mkdir()
        (self.proj / "schemas" / "s.json").write_text("{}", encoding="utf-8")
        child = self.place_continuation()
        wf, base = llmgate.load_workflow(child)
        self.assertEqual(base, self.proj)
        self.assertEqual(stepio.find_step(wf, "x").schema, "{}")

    def test_a_continuation_is_not_read_relative_to_its_own_directory(self):
        child = self.place_continuation()
        with self.assertRaises(parser.ParseError) as raised:
            llmgate.load_workflow(child)
        self.assertIn(str(self.proj / "schemas" / "s.json"), str(raised.exception))


class TestRecordBase(TmpCase):
    def record(self, step_id="s1", xml=None):
        result = self.run_dir / "steps" / f"{step_id}_result.md"
        result.write_text("done", encoding="utf-8")
        return run_cli(["record", str(xml or self.xml), step_id,
                        "--result", str(result), "--vars", str(self.vars)])

    def test_expect_file_beside_the_xml_is_found_from_another_cwd(self):
        (self.proj / "art.txt").write_text("x", encoding="utf-8")
        code, out, err = self.record()
        self.assertEqual(code, 0, out + err)

    def test_expect_file_only_in_the_cwd_is_missing(self):
        (self.elsewhere / "art.txt").write_text("x", encoding="utf-8")
        code, out, err = self.record()
        self.assertEqual(code, 1, out + err)
        self.assertIn("expect-file: not produced: art.txt", out)


class TestContinuationFlow(TmpCase):
    def delegate(self):
        code, out, err = run_cli([
            "prompt", str(self.xml), "r1", "--vars", str(self.vars),
            "--out", str(self.run_dir / "steps" / "r1_prompt.md"),
            "--result", str(self.run_dir / "replans" / "r1.xml")])
        self.assertEqual(code, 0, err)
        entries = json.loads((self.run_dir / "replans" / "r1_replan.json")
                             .read_text(encoding="utf-8"))
        return entries[-1]

    def test_the_builder_attempt_records_the_parent_base(self):
        entry = self.delegate()
        self.assertEqual(entry["base_dir"], self.proj.as_posix())

    def test_the_builder_prompt_states_the_base(self):
        self.delegate()
        text = (self.run_dir / "steps" / "r1_prompt.md").read_text(encoding="utf-8")
        self.assertIn("## Working directory", text)
        self.assertIn(self.proj.as_posix(), text)

    def test_a_child_step_finds_artifacts_and_schema_at_the_parent_base(self):
        (self.proj / "schemas").mkdir()
        (self.proj / "schemas" / "s.json").write_text("{}", encoding="utf-8")
        entry = self.delegate()
        output = Path(entry["output"])
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(CHILD_XML, encoding="utf-8")
        steps = self.run_dir / "steps"
        code, out, err = run_cli(["prompt", str(output), "x", "--vars", str(self.vars),
                                  "--out", str(steps / "x_prompt.md"),
                                  "--result", str(steps / "x_result.md")])
        self.assertEqual(code, 0, err)
        self.assertIn(self.proj.as_posix(),
                      (steps / "x_prompt.md").read_text(encoding="utf-8"))
        (self.proj / "art.txt").write_text("x", encoding="utf-8")
        handle = json.loads((steps / "x_handle.json").read_text(encoding="utf-8"))
        Path(handle["result_path"]).write_text(
            "{}\n" + handle["sentinel"], encoding="utf-8")
        code, out, err = run_cli(["record", str(output), "x",
                                  "--result", str(steps / "x_result.md"),
                                  "--vars", str(self.vars)])
        self.assertEqual(code, 0, out + err)

    def test_a_continuation_of_an_older_wfrun_is_refused(self):
        child = self.place_continuation(base_dir=None)
        steps = self.run_dir / "steps"
        code, out, err = run_cli(["prompt", str(child), "x", "--vars", str(self.vars),
                                  "--out", str(steps / "x_prompt.md"),
                                  "--result", str(steps / "x_result.md")])
        self.assertEqual(code, 2)
        self.assertIn("recorded no base_dir", err)


class TestWorkingDirectoryLine(TmpCase):
    def parts(self, **kwargs):
        wf = parser.parse_string(PARENT_XML)
        step = stepio.find_step(wf, "s1")
        return stepio.build_step_prompt_parts(wf, step, {}, self.proj, **kwargs)

    def test_a_run_llm_step_prompt_carries_the_line(self):
        system, user = self.parts(result_path="r/res.md")
        self.assertIn("## Working directory", user)
        self.assertIn(f"relative to {self.proj.as_posix()}.", user)
        self.assertIn("do not change directory", user)
        self.assertNotIn("## Working directory", system)

    def test_a_step_prompt_without_a_result_path_has_no_line(self):
        system, user = self.parts()
        self.assertNotIn("Working directory", system + user)

    def test_a_replan_builder_prompt_carries_the_line_only_with_a_result_path(self):
        wf = parser.parse_string(PARENT_XML)
        node = stepio.find_step(wf, "r1")
        filed = stepio.build_replan_prompt(
            node, {}, {}, result_path="r/out.xml", base_dir=self.proj)
        inline = stepio.build_replan_prompt(node, {}, {})
        self.assertIn("## Working directory", filed)
        self.assertIn(self.proj.as_posix(), filed)
        self.assertNotIn("Working directory", inline)

    def test_a_replan_builder_with_a_result_path_needs_a_base(self):
        wf = parser.parse_string(PARENT_XML)
        node = stepio.find_step(wf, "r1")
        with self.assertRaises(stepio.StepIOError):
            stepio.build_replan_prompt(node, {}, {}, result_path="r/out.xml")


class TestAskBase(TmpCase):
    def ask(self, *extra):
        with mock.patch.dict(os.environ, {"CLAUDE_CODE_SESSION_ID": "abc"}), \
             mock.patch.object(claude_cli, "ask_llm",
                               return_value=(True, "yes", 0.0)) as ask_llm:
            code, out, err = run_cli(["ask", "ok?", *extra])
        return code, err, ask_llm

    def test_xml_sets_the_judgment_cwd_to_the_base(self):
        code, err, ask_llm = self.ask("--xml", str(self.xml))
        self.assertEqual(code, 0, err)
        self.assertEqual(Path(ask_llm.call_args.kwargs["cwd"]), self.proj)

    def test_a_continuation_xml_gives_the_original_base(self):
        child = self.place_continuation()
        code, err, ask_llm = self.ask("--xml", str(child))
        self.assertEqual(code, 0, err)
        self.assertEqual(Path(ask_llm.call_args.kwargs["cwd"]), self.proj)

    def test_xml_with_base_dir_is_a_usage_error(self):
        code, err, ask_llm = self.ask("--xml", str(self.xml),
                                      "--base-dir", str(self.elsewhere))
        self.assertEqual(code, 2)
        ask_llm.assert_not_called()

    def test_base_dir_alone_still_works(self):
        code, err, ask_llm = self.ask("--base-dir", str(self.elsewhere))
        self.assertEqual(code, 0, err)
        self.assertEqual(ask_llm.call_args.kwargs["cwd"], str(self.elsewhere))


class TestAllocateRunDir(TmpCase):
    def test_the_first_free_number_is_taken(self):
        root = self.root / "runs"
        first = state.allocate_run_dir(root, "wf_1")
        (first / "keep.txt").write_text("kept", encoding="utf-8")
        second = state.allocate_run_dir(root, "wf_1")
        third = state.allocate_run_dir(root, "wf_1")
        self.assertEqual([first.name, second.name, third.name],
                         ["wf_1", "wf_1-2", "wf_1-3"])
        self.assertEqual((first / "keep.txt").read_text(encoding="utf-8"), "kept")
        self.assertEqual(list(second.iterdir()), [])

    def test_the_tail_follows_the_number(self):
        root = self.root / "runs"
        names = [state.allocate_run_dir(root, "wf_1", "-llm").name for _ in range(2)]
        self.assertEqual(names, ["wf_1-llm", "wf_1-2-llm"])

    def test_a_file_in_the_way_is_skipped(self):
        root = self.root / "runs"
        root.mkdir()
        (root / "wf_1").write_text("a file", encoding="utf-8")
        self.assertEqual(state.allocate_run_dir(root, "wf_1").name, "wf_1-2")

    def test_any_other_error_is_a_refusal_that_creates_nothing(self):
        root = self.root / "runs"
        real_mkdir = os.mkdir

        def refuse_run_dir(path, *args, **kwargs):
            if Path(path).name == "wf_1":
                raise PermissionError("no")
            return real_mkdir(path, *args, **kwargs)

        with mock.patch.object(state.os, "mkdir", side_effect=refuse_run_dir):
            with self.assertRaises(state.RunDirError):
                state.allocate_run_dir(root, "wf_1")
        self.assertEqual(list(root.iterdir()), [])

    def test_a_full_range_is_a_refusal(self):
        root = self.root / "runs"
        with mock.patch.object(state, "MAX_RUN_DIR_ATTEMPTS", 3):
            for _ in range(3):
                state.allocate_run_dir(root, "wf_1")
            with self.assertRaises(state.RunDirError):
                state.allocate_run_dir(root, "wf_1")
        self.assertEqual(len(list(root.iterdir())), 3)

    def test_an_unusable_runs_root_is_a_refusal(self):
        blocker = self.root / "blocker"
        blocker.write_text("a file", encoding="utf-8")
        with self.assertRaises(state.RunDirError):
            state.allocate_run_dir(blocker / "runs", "wf_1")

    def test_workflow_names_become_one_directory_under_the_root(self):
        root = self.root / "runs"
        for name, expected in (("a/b", "a_b"), ("..", "wf"), ("x:y", "x_y"),
                               ("a\\b", "a_b"), ("日本語", "日本語"),
                               ("  .hid. ", "hid"), ("t\x01x", "t_x")):
            with self.subTest(name=name):
                self.assertEqual(state.sanitize_name(name), expected)
                made = state.allocate_run_dir(root, state.sanitize_name(name) + "_ts")
                self.assertEqual(made.parent, root)


class TestRunDefaultDir(TmpCase):
    def setUp(self):
        super().setUp()
        self.xml.write_text(RUNNABLE_XML, encoding="utf-8")

    def run_default(self, runs_root):
        with mock.patch("wfrun.__main__._run_stem", return_value="fixed_stem"), \
             mock.patch.object(claude_cli, "run_claude", return_value=OK_RESULT):
            return run_cli(["run", str(self.xml), "--runs-root", str(runs_root),
                            "--backend", "cc", "--no-role-check"])

    def test_two_runs_never_share_a_directory(self):
        runs = self.root / "runs"
        code, out, err = self.run_default(runs)
        self.assertEqual(code, 0, err)
        first = runs / "fixed_stem"
        before = {p.name: p.read_bytes() for p in first.iterdir() if p.is_file()}
        self.assertIn(f"run dir: {first.as_posix()}", err)
        code, out, err = self.run_default(runs)
        self.assertEqual(code, 0, err)
        second = runs / "fixed_stem-2"
        self.assertTrue(second.is_dir())
        self.assertIn(f"run dir: {second.as_posix()}", err)
        after = {p.name: p.read_bytes() for p in first.iterdir() if p.is_file()}
        self.assertEqual(before, after)

    def test_an_explicit_run_dir_is_reused_as_before(self):
        target = self.root / "mine"
        with mock.patch.object(claude_cli, "run_claude", return_value=OK_RESULT):
            for _ in range(2):
                code, out, err = run_cli(["run", str(self.xml), "--run-dir", str(target),
                                          "--backend", "cc", "--no-role-check"])
                self.assertEqual(code, 0, err)
                self.assertNotIn("run dir:", err)
        self.assertEqual(sorted(p.name for p in self.root.iterdir() if p.name.startswith("mine")),
                         ["mine"])

    def test_the_default_name_is_one_path_element(self):
        hostile = self.proj / "hostile.xml"
        hostile.write_text(RUNNABLE_XML.replace('name="t"', 'name="../x/y"'),
                           encoding="utf-8")
        runs = self.root / "runs"
        with mock.patch.object(claude_cli, "run_claude", return_value=OK_RESULT):
            code, out, err = run_cli(["run", str(hostile), "--runs-root", str(runs),
                                      "--backend", "cc", "--no-role-check"])
        self.assertEqual(code, 0, err)
        self.assertEqual([p.parent for p in runs.iterdir()], [runs])
        self.assertFalse((self.root / "x").exists())


class TestNewRunDir(TmpCase):
    def test_it_prints_an_absolute_posix_path_of_a_new_directory(self):
        runs = self.root / "runs"
        code, out, err = run_cli(["new-run-dir", str(self.xml),
                                  "--runs-root", str(runs)])
        self.assertEqual(code, 0, err)
        self.assertTrue(Path(out).is_dir())
        self.assertEqual(Path(out).parent, runs)
        self.assertNotIn("\\", out)
        self.assertTrue(out.startswith(runs.as_posix()))
        self.assertFalse(out.endswith("-llm"))

    def test_llm_ends_the_name_in_llm_and_numbers_before_it(self):
        runs = self.root / "runs"
        names = []
        for _ in range(2):
            code, out, err = run_cli(["new-run-dir", str(self.xml),
                                      "--runs-root", str(runs), "--llm"])
            self.assertEqual(code, 0, err)
            names.append(Path(out).name)
        self.assertTrue(all(n.endswith("-llm") for n in names), names)
        self.assertEqual(names[1], names[0][:-len("-llm")] + "-2-llm")

    def test_runs_root_is_required(self):
        code, out, err = run_cli(["new-run-dir", str(self.xml)])
        self.assertEqual(code, 2)
        self.assertIn("--runs-root", err)

    def test_an_unreadable_xml_is_a_refusal(self):
        code, out, err = run_cli(["new-run-dir", str(self.root / "missing.xml"),
                                  "--runs-root", str(self.root / "runs")])
        self.assertEqual(code, 2)
        self.assertFalse((self.root / "runs").exists())


if __name__ == "__main__":
    unittest.main()
