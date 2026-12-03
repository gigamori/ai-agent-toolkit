#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# ///
"""PostToolUse hook: save a Stage subagent's reply for a running sweep.

`sweep-next` registers every Stage dispatch (session id, subagent type, SHA-256 of
the prompt, output path) in a file inside its `llmwiki-sweep-*` directory and ends
the prompt with a line `llmwiki-capture: <registration path>`. When the Agent tool
returns, this hook writes the reply text to the registered output path, once, only
when the registration and the call agree. Anything else is ignored; a refused
save leaves a `reg-<n>.reason` file beside the registration for `sweep-next` to
report. The hook never blocks the tool flow and writes nowhere else.

Stdlib only; fail-open (any error exits 0).
"""
import hashlib
import json
import os
import re
import sys
import tempfile
from pathlib import Path

SWEEP_DIR_PREFIX = "llmwiki-sweep-"
MARK = "llmwiki-capture:"
REG_NAME = re.compile(r"^reg-\d+\.json$")
HARNESS_NOTE = re.compile(r"^<tools-used-before-summary>.*</tools-used-before-summary>\s*$", re.S)


def _registration(prompt: str):
    for line in reversed(prompt.splitlines()):
        if line.startswith(MARK):
            return Path(line[len(MARK):].strip())
    return None


def _in_sweep_dir(reg: Path) -> bool:
    try:
        parent = reg.resolve().parent
        return (parent.name.startswith(SWEEP_DIR_PREFIX)
                and parent.parent == Path(tempfile.gettempdir()).resolve()
                and REG_NAME.match(reg.name) is not None)
    except OSError:
        return False


def _reply_text(response) -> "tuple[str | None, str]":
    if not isinstance(response, dict):
        return None, "tool_response is not an object"
    status = response.get("status")
    if status != "completed":
        return None, (f"the subagent was not run in the foreground (status "
                      f"{status!r}); no reply to save")
    content = response.get("content")
    if not isinstance(content, list):
        return None, "tool_response has no content list"
    parts = [b.get("text", "") for b in content
             if isinstance(b, dict) and b.get("type") == "text"]
    head, tail = _count(response, "harnessNoteCount"), _count(response, "harnessTailCount")
    if head + tail < len(parts):
        parts = parts[head:len(parts) - tail]
    parts = [p for p in parts if not HARNESS_NOTE.match(p)]
    if not parts:
        return None, "tool_response has no reply text"
    return "".join(parts), ""


def _count(response: dict, key: str) -> int:
    value = response.get(key)
    return value if isinstance(value, int) and value > 0 else 0


def _refuse(reg: Path, why: str) -> None:
    try:
        with open(reg.with_suffix(".reason"), "xb") as f:
            f.write(why.encode("utf-8"))
    except OSError:
        pass


def main() -> int:
    data = json.loads(sys.stdin.buffer.read().decode("utf-8"))
    tool_input = data.get("tool_input")
    if not isinstance(tool_input, dict):
        return 0
    prompt = tool_input.get("prompt")
    if not isinstance(prompt, str):
        return 0
    reg = _registration(prompt)
    if reg is None or not _in_sweep_dir(reg):
        return 0
    if "agent_id" in data:
        _refuse(reg, "the call came from a subagent, not the main thread")
        return 0
    try:
        registered = json.loads(reg.read_text(encoding="utf-8"))
        out = Path(registered["out"])
    except (OSError, ValueError, KeyError, TypeError):
        _refuse(reg, "the registration is unreadable")
        return 0
    if registered.get("session_id") != data.get("session_id"):
        _refuse(reg, "the session id differs from the registration")
        return 0
    if registered.get("subagent_type") != tool_input.get("subagent_type"):
        _refuse(reg, "the subagent type differs from the registration")
        return 0
    if registered.get("prompt_sha256") != hashlib.sha256(
            prompt.encode("utf-8")).hexdigest():
        _refuse(reg, "the prompt differs from the one the code issued")
        return 0
    text, why = _reply_text(data.get("tool_response"))
    if text is None:
        _refuse(reg, why)
        return 0
    try:
        with open(out, "xb") as f:
            f.write(text.encode("utf-8"))
    except FileExistsError:
        _refuse(reg, "an output already exists at the registered path")
    except OSError:
        _refuse(reg, "the registered output path could not be written")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        sys.exit(0)
