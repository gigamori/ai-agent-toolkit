#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""PreToolUse hook: read-path guard for LLM wikis (Claude Code only).

Denies a Grep tool call, or a Bash / PowerShell command, that text-searches the CONTENT
of an LLM wiki (the wiki root as a search start, `wiki/`, `raw/`, `.qmd/`, `index.md`,
`log.md`; see `llmwiki.core.read_guard`) and names the wiki's `search` verb in the
denial, so wiki content reaches the model only through the plugin's own read path.

Applies to every marked wiki, whether or not it is the active one, to `wiki:off`
sessions and to subagents; it reads no session state. Fail-open: an unreadable
payload, an input the judge cannot parse, or any error inside the hook produces no
output and exit 0 (the tool call proceeds). `hooks.json` appends `|| true` so that a
failure of the launcher itself is an allow as well.

I/O contract:
    stdin : CC PreToolUse hook JSON ({ "tool_name", "tool_input", "cwd", ... })
    stdout: { hookSpecificOutput: { hookEventName: "PreToolUse",
              permissionDecision: "deny", permissionDecisionReason } } on denial;
            nothing otherwise. Exit code 0 in every case.
"""
import json
import os
import sys

_HERE = os.path.dirname(os.path.abspath(__file__))
_PLUGIN_ROOT = os.path.dirname(_HERE)
if _PLUGIN_ROOT not in sys.path:
    sys.path.insert(0, _PLUGIN_ROOT)


def main() -> None:
    try:
        from llmwiki.core import read_guard

        data = json.loads(sys.stdin.buffer.read().decode("utf-8-sig"))
        denial = read_guard.check(
            data.get("tool_name"), data.get("tool_input") or {},
            data.get("cwd") or os.getcwd())
        if denial is None:
            return
        reason = read_guard.deny_reason(denial, _PLUGIN_ROOT.replace("\\", "/"))
    except Exception:
        return
    result = {
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny",
            "permissionDecisionReason": reason,
        }
    }
    sys.stdout.buffer.write(json.dumps(result, ensure_ascii=False).encode("utf-8"))
    sys.stdout.buffer.write(b"\n")


if __name__ == "__main__":
    main()
