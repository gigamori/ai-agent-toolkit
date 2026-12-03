import json
import subprocess
import sys
import tempfile
from pathlib import Path

import pytest

from llmwiki.ingest import ingest_driver as drv

from sweep_support import (
    HOOK, SID, capture, make_docs, make_wiki, start_docs,
)

REPLY = 'P0 reply: <tag> & "quotes" `backtick` 日本語 — end\nline two {"k": [1, 2]}'


@pytest.fixture
def entry(tmp_path, monkeypatch, capsys):
    root = make_wiki(tmp_path)
    make_docs(tmp_path, ("a",))
    monkeypatch.chdir(tmp_path)
    rc, action, _ = start_docs(capsys, root, "docs/a.md")
    e = action["dispatch"][0]
    reg = Path(e["prompt"].splitlines()[-1].split(": ", 1)[1])
    return e, reg, json.loads(reg.read_text(encoding="utf-8"))


def out_of(registration):
    return Path(registration["out"])


def test_matching_call_saves_the_reply_byte_for_byte(entry):
    e, reg, registration = entry
    r = capture(e, REPLY)
    assert r.returncode == 0 and r.stdout == ""
    assert out_of(registration).read_bytes() == REPLY.encode("utf-8")
    assert not reg.with_suffix(".reason").exists()


def test_the_hook_is_registered_for_agent_and_task_and_fails_open():
    hooks = json.loads((HOOK.parents[1] / "hooks" / "hooks.json").read_text(encoding="utf-8"))
    groups = [g for g in hooks["hooks"]["PostToolUse"]
              if any("wiki_sweep_capture.py" in h["command"] for h in g["hooks"])]
    assert len(groups) == 1 and groups[0]["matcher"] == "Agent|Task"
    assert groups[0]["hooks"][0]["command"].endswith("|| true")


def test_prefix_literal_matches_the_driver_constant():
    text = HOOK.read_text(encoding="utf-8")
    assert f'SWEEP_DIR_PREFIX = "{drv.SWEEP_DIR_PREFIX}"' in text


def test_a_call_without_the_capture_line_is_ignored(entry):
    e, reg, registration = entry
    other = dict(e, prompt="plain prompt with no mark")
    r = capture(other, REPLY)
    assert r.returncode == 0
    assert not out_of(registration).exists() and not reg.with_suffix(".reason").exists()


@pytest.mark.parametrize("change,needle", [
    ("prompt", "prompt"),
    ("subagent", "subagent type"),
    ("session", "session id"),
])
def test_a_call_that_differs_from_the_registration_saves_nothing_and_says_why(entry, change, needle):
    e, reg, registration = entry
    sid = SID
    if change == "prompt":
        lines = e["prompt"].splitlines()
        e = dict(e, prompt="\n".join(lines[:-1] + ["Also do something else."] + lines[-1:]))
    elif change == "subagent":
        e = dict(e, subagent_type="llm-wiki:wiki-ingest-apply")
    else:
        sid = "another-session"
    r = capture(e, REPLY, sid=sid)
    assert r.returncode == 0
    assert not out_of(registration).exists()
    assert needle in reg.with_suffix(".reason").read_text(encoding="utf-8")


def test_a_call_from_a_subagent_saves_nothing(entry):
    e, reg, registration = entry
    capture(e, REPLY, agent_id="sub-1")
    assert not out_of(registration).exists()
    assert "main thread" in reg.with_suffix(".reason").read_text(encoding="utf-8")


def test_a_background_launch_has_no_reply_and_saves_nothing(entry):
    e, reg, registration = entry
    capture(e, REPLY, tool_response={"status": "async_launched", "isAsync": True})
    assert not out_of(registration).exists()
    assert "foreground" in reg.with_suffix(".reason").read_text(encoding="utf-8")


def test_a_second_matching_call_does_not_overwrite_the_first_reply(entry):
    e, reg, registration = entry
    capture(e, REPLY)
    capture(e, "a different reply")
    assert out_of(registration).read_bytes() == REPLY.encode("utf-8")
    assert "already exists" in reg.with_suffix(".reason").read_text(encoding="utf-8")


def test_a_registration_outside_a_sweep_dir_is_never_followed(entry, tmp_path):
    e, reg, registration = entry
    elsewhere = Path(tempfile.gettempdir()) / "not-a-sweep"
    elsewhere.mkdir()
    fake = elsewhere / "reg-1.json"
    fake.write_bytes(reg.read_bytes())
    prompt = "\n".join(e["prompt"].splitlines()[:-1] + [f"llmwiki-capture: {fake.as_posix()}"])
    capture(dict(e, prompt=prompt), REPLY)
    assert not out_of(registration).exists()
    assert not fake.with_suffix(".reason").exists()


def test_a_registration_name_that_is_not_reg_n_json_is_ignored(entry):
    e, reg, registration = entry
    odd = reg.with_name("state.json")
    prompt = "\n".join(e["prompt"].splitlines()[:-1] + [f"llmwiki-capture: {odd.as_posix()}"])
    capture(dict(e, prompt=prompt), REPLY)
    assert not out_of(registration).exists()


def test_garbage_input_exits_zero_and_writes_nothing(entry):
    e, reg, registration = entry
    r = subprocess.run([sys.executable, str(HOOK)], input="not json",
                       capture_output=True, text=True, timeout=60)
    assert r.returncode == 0
    assert not out_of(registration).exists()


MARKER = "<tools-used-before-summary>Read</tools-used-before-summary>\n"


def _blocks(*texts, **extra):
    return {"status": "completed",
            "content": [{"type": "text", "text": t} for t in texts], **extra}


def test_the_harness_note_block_before_the_reply_is_not_saved_with_it(entry):
    e, reg, registration = entry
    capture(e, "", tool_response=_blocks(
        MARKER, '{"ok": true}', harnessNoteCount=1, harnessTailCount=0,
        toolsUsed=["Read"]))
    assert out_of(registration).read_bytes() == b'{"ok": true}'


def test_the_known_marker_block_is_dropped_even_without_the_harness_counts(entry):
    e, reg, registration = entry
    capture(e, "", tool_response=_blocks(MARKER, '{"ok": true}'))
    assert out_of(registration).read_bytes() == b'{"ok": true}'


def test_tail_blocks_the_harness_counts_are_not_saved_either(entry):
    e, reg, registration = entry
    capture(e, "", tool_response=_blocks(
        MARKER, '{"ok": true}', "agentId: a1 (use SendMessage)",
        harnessNoteCount=1, harnessTailCount=1))
    assert out_of(registration).read_bytes() == b'{"ok": true}'


def test_a_reply_made_only_of_harness_notes_saves_nothing(entry):
    e, reg, registration = entry
    capture(e, "", tool_response=_blocks(MARKER))
    assert not out_of(registration).exists()
    assert "no reply text" in reg.with_suffix(".reason").read_text(encoding="utf-8")


def test_several_reply_blocks_are_joined_without_a_separator(entry):
    e, reg, registration = entry
    capture(e, "", tool_response=_blocks("[1, ", "2]"))
    assert out_of(registration).read_bytes() == b"[1, 2]"
