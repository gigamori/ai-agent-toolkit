import contextlib
import io
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from wfrun import decision
from wfrun.__main__ import main
from wfrun.askhook import handle
from wfrun.state import RunState, load_events


def request(kind):
    return f"DECISION: 入力待ち\nfork: 納品先を絶対パスで指定\noptions: {kind}\nrecommendation: none\nwork-state: stopped\n"


class StopContractTest(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.run = Path(tmp.name)
        self.step = "publish"
        self.rid = "publish_d01"
        self.xml = self.run / "workflow.xml"
        self.xml.write_text('<workflow name="local" version="2" max="9" decider="llm"><step id="publish"><task>Do local work</task></step></workflow>', encoding="utf-8")
        (self.run / "steps").mkdir()
        self.result = self.run / "steps" / "publish_result.md"
        self.vars = self.run / "vars.json"
        self.vars.write_text("{}", encoding="utf-8")
        self.file = decision.request_path(self.run, self.rid)
        self.file.parent.mkdir()
        self.answer = decision.answer_path(self.run, self.rid)

    def call(self, *args):
        output = io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            code = main([str(arg) for arg in args])
        return code, output.getvalue()

    def record(self, answer, *flags):
        return self.call("record", self.xml, self.step, "--result", self.result,
                         "--vars", self.vars, "--answer", answer, *flags)

    def test_empty_single_option_and_human_only_with_output_are_not_forks(self):
        for text in [request(""), request("\n  1. A"), request("none") + "output:\n",
                     request("approval").replace("work-state: stopped", "work-state: complete")]:
            with self.subTest(text=text):
                self.assertIsNone(decision.parse_payload(text)[0])

    def test_human_only_types_do_not_create_model_adjudication_records(self):
        for kind in ("none", "approval"):
            with self.subTest(kind=kind):
                self.file.write_text(request(kind), encoding="utf-8")
                result, text = self.call("decide", self.xml, self.step, "--result", self.result)
                self.assertEqual(result, 2, text)
                self.assertIn("human input required", text)
                self.assertEqual(list(self.file.parent.iterdir()), [self.file])

    def test_human_free_text_is_request_bound_and_applied_once_without_echo(self):
        self.file.write_text(request("none"), encoding="utf-8")
        self.answer.write_text("option: none\n秘密-CANARY\n", encoding="utf-8")
        self.assertEqual(self.record(self.answer)[0], 2)
        flags = ("--expect-request", self.rid, "--decider", "human")
        self.assertEqual(self.record(self.answer, "--expect-request", "publish_d02", "--decider", "human")[0], 2)
        other = self.answer.with_name("other.md")
        other.write_bytes(self.answer.read_bytes())
        self.assertEqual(self.record(other, *flags)[0], 2)
        self.answer.write_text("秘密-CANARY", encoding="utf-8")
        code, text = self.record(self.answer, *flags)
        self.assertEqual(code, 2)
        self.assertNotIn("秘密-CANARY", text)
        self.answer.write_text("option: none\n秘密-CANARY\n", encoding="utf-8")
        self.assertEqual(self.record(self.answer, *flags)[0], 5)
        self.assertEqual(self.record(self.answer, *flags)[0], 2)
        self.assertEqual(decision.llm_adjudications(self.file.parent, self.step), 0)

    def test_nonapproval_is_terminal_and_never_a_settled_rerun_context(self):
        self.file.write_text(request("approval"), encoding="utf-8")
        flags = ("--expect-request", self.rid, "--decider", "human")
        for invalid in ("option: none\napprove everything", "option: 1\nmore work", "option: 3", ""):
            self.answer.write_text(invalid, encoding="utf-8")
            self.assertEqual(self.record(self.answer, *flags)[0], 2)
        self.answer.write_text("option: 2\n", encoding="utf-8")
        code, text = self.record(self.answer, *flags)
        self.assertEqual(code, 4)
        self.assertIn("not-approved", text)
        self.assertEqual(self.vars.read_text(encoding="utf-8"), "{}")
        self.assertEqual(self.call("decision-view", self.run, self.step)[0], 2)
        with self.assertRaisesRegex(decision.DecisionError, "not-approved"):
            decision.settled_pairs(self.file.parent, self.step)

    def test_nonapproval_blocks_new_attempts_for_every_step_in_both_interactive_layers(self):
        self.xml.write_text(self.xml.read_text(encoding="utf-8").replace(
            "</workflow>", '<step id="later"><task>Continue local work</task></step></workflow>'),
            encoding="utf-8")
        out = self.run / "prompt.md"
        later = self.run / "steps" / "later_result.md"
        control = self.call("prompt", self.xml, self.step, "--vars", self.vars,
                            "--out", out, "--result", self.result)
        self.assertEqual(control[0], 0, control[1])
        before_prompt = out.read_bytes()

        self.file.write_text(request("approval"), encoding="utf-8")
        self.answer.write_text("option: 2\n", encoding="utf-8")
        self.assertEqual(self.record(self.answer, "--expect-request", self.rid,
                                     "--decider", "human")[0], 4)
        for verb, args in (
            ("prompt", ["--out", out, "--result", later, "--new-cycle"]),
            ("dispatch", ["--run-dir", self.run, "--new-cycle"]),
        ):
            with self.subTest(verb=verb):
                before = sorted(p.relative_to(self.run) for p in self.run.rglob("*"))
                with patch("wfrun.__main__.subprocess.Popen", side_effect=AssertionError("wrapper launched")):
                    code, text = self.call(verb, self.xml, "later", "--vars", self.vars, *args)
                self.assertNotEqual(code, 0, text)
                self.assertIn("not-approved", text)
                self.assertEqual(sorted(p.relative_to(self.run) for p in self.run.rglob("*")), before)
                self.assertEqual(out.read_bytes(), before_prompt)

    def test_batches_record_only_declines_and_keep_terminal_state_on_resume(self):
        state = RunState(self.run)
        state.snapshot(status="awaiting-decision", variables={"untouched": "value"},
                       step_count=2, cost_usd=0.05, decisions=["publish_c01_d01", "later_c01_d01"])
        for step in ("publish", "later"):
            rid = f"{step}_c01_d01"
            file = decision.request_path(self.run, rid)
            file.write_text(request("approval"), encoding="utf-8")
            state.event("decision", key=step, cycle=1, seq=1, valid=True,
                        request_id=rid, request=str(file), request_kind="approval",
                        option_count=2, b_reason="work-state-stopped")
        approve = decision.answer_path(self.run, "publish_c01_d01")
        decline = decision.answer_path(self.run, "later_c01_d01")
        approve.write_text("option: 1\n", encoding="utf-8")
        decline.write_text("option: 2\n", encoding="utf-8")
        args = ("resume", self.run, "--answer", f"publish={approve}", "--answer", f"later={decline}")
        with patch("wfrun.__main__._backend_executor_kwargs", side_effect=AssertionError("backend opened")):
            code, text = self.call(*args)
            self.assertEqual(code, 4, text)
            self.assertIn("not-approved", text)
            self.assertNotIn("continues", text)
            snapshot = json.loads((self.run / "state.json").read_text(encoding="utf-8"))
            self.assertEqual(snapshot["status"], "not-approved")
            self.assertEqual(snapshot["vars"], {"untouched": "value"})
            self.assertEqual(snapshot["step_count"], 2)
            self.assertEqual(snapshot["cost_usd"], 0.05)
            self.assertNotIn("decisions", snapshot)
            events = load_events(self.run)
            self.assertEqual([(e["key"], e["verdict"]) for e in events if e["kind"] == "answer"],
                             [("later", "not-approved")])
            self.assertEqual(self.call(*args)[0], 4)
            self.assertEqual(load_events(self.run), events)

    def test_approval_cannot_relabel_a_delegated_answer_as_human(self):
        self.file.write_text(request("approval"), encoding="utf-8")
        self.answer.write_text("option: 1\n", encoding="utf-8")
        issued = self.file.with_name(self.rid + decision.DECIDER_RECORD_SUFFIX)
        issued.write_text("{}", encoding="utf-8")
        flags = ("--expect-request", self.rid, "--decider", "human")
        self.assertEqual(self.record(self.answer, *flags)[0], 2)
        self.assertFalse(decision.verdict_marker(self.file.parent, self.rid).exists())

    def test_legacy_cycle_approval_requires_human_and_replays_the_ruling_once(self):
        rid = "publish_c01_d01"
        file = decision.request_path(self.run, rid)
        file.write_text(request("approval"), encoding="utf-8")
        answer = decision.answer_path(self.run, rid)
        answer.write_text("option: 1\n", encoding="utf-8")
        self.assertEqual(self.record(answer)[0], 2)
        flags = ("--expect-request", rid, "--decider", "human")
        self.assertEqual(self.record(answer, *flags)[0], 5)
        self.assertEqual(self.record(answer, *flags)[0], 2)
        self.assertEqual(decision.settled_pairs(file.parent, "publish_c01"),
                         [(request("approval"), "option: 1\n")])

    def test_projection_excludes_output_and_stale_digest_cannot_write(self):
        body = request("\n1. first\n2. second").replace("stopped", "complete") + "output: SECRET_OUTPUT\n"
        self.file.write_text(body, encoding="utf-8")
        code, output = self.call("decision-view", self.run, self.step)
        self.assertEqual(code, 0, output)
        self.assertNotIn("SECRET_OUTPUT", output)
        view = json.loads(output)
        self.assertEqual(view["reason"], "入力待ち")
        self.assertEqual([item["number"] for item in view["options"]], [1, 2])
        self.file.write_text(body + "more\n", encoding="utf-8")
        args = ("decision-answer", self.run, self.step, "--request", self.rid, "--digest")
        self.assertEqual(self.call(*args, view["digest"], "--option", "1")[0], 2)
        self.assertFalse(self.answer.exists())
        digest = decision.view_pending(self.run, self.step)["digest"]
        self.assertEqual(self.call(*args, digest, "--option", "1")[0], 0)
        self.assertEqual(self.call(*args, digest, "--option", "2")[0], 2)
        self.assertEqual(self.answer.read_text(encoding="utf-8"), "option: 1\n")

    def test_cc_post_refuses_placeholder_without_updated_question_and_hides_text(self):
        self.file.write_text(request("none"), encoding="utf-8")
        question = f"Placeholder\nwfrun-decision: {self.step} {self.run}"
        event = {"session_id": "session", "tool_use_id": "tool", "tool_input": {"questions": [{"question": question}]}}
        with patch.dict(os.environ, WFRUN_CC_DECISION_PROBE_ROOT=str(self.run)):
            pre = handle("pre", event)["hookSpecificOutput"]
            self.assertEqual(pre["permissionDecision"], "ask")
            response = {"answers": {question: "秘密-CANARY"}}
            post = handle("post", {**event, "tool_response": response})
            self.assertEqual(post["hookSpecificOutput"]["updatedToolOutput"], "wfrun-decision: cancelled")
            self.assertFalse(self.answer.exists())
            updated = handle("pre", {**event, "tool_use_id": "next"})["hookSpecificOutput"]["updatedInput"]
            real = updated["questions"][0]["question"]
            response = {"answers": {real: "秘密-CANARY"}}
            post = handle("post", {**event, "tool_use_id": "next", "tool_response": response})
            message = post["hookSpecificOutput"]["updatedToolOutput"]
            self.assertTrue(message.startswith("wfrun-decision: answered "), message)
            self.assertNotIn("秘密-CANARY", message)
            self.assertEqual(self.answer.read_text(encoding="utf-8"), "option: none\n秘密-CANARY\n")
