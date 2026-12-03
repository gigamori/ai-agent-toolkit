#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""PostToolUse hook: one-line `/wiki-file` offer after a project note is saved (Claude Code only).

After a Write or Edit of `project-notes/specs/<name>.md` or
`project-notes/investigations/<name>.md` of the project whose wiki resolves through the
pj scope, adds a cue asking the model to offer `/wiki-file` in one line at the end of its
reply (see `llmwiki.core.note_offer`, which holds every judgement: main thread only,
wiki on, once per note per session). Only the user can run `/wiki-file`; nothing is
written here.

Best-effort: an unreadable payload, a payload the judge rejects, or any error inside the
hook produces no output and exit 0. `hooks.json` appends `|| true` so that a failure of
the launcher itself is silent as well.

I/O contract:
    stdin : CC PostToolUse hook JSON ({ "tool_name", "tool_input", "cwd", "session_id",
            "agent_id"?, ... })
    stdout: { hookSpecificOutput: { hookEventName: "PostToolUse", additionalContext } }
            when an offer is due; nothing otherwise. Exit code 0 in every case.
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
        from llmwiki.core import note_offer

        data = json.loads(sys.stdin.buffer.read().decode("utf-8-sig"))
        cue = note_offer.check(data)
    except Exception:
        return
    if not cue:
        return
    result = {
        "hookSpecificOutput": {
            "hookEventName": "PostToolUse",
            "additionalContext": cue,
        }
    }
    sys.stdout.buffer.write(json.dumps(result, ensure_ascii=False).encode("utf-8"))
    sys.stdout.buffer.write(b"\n")


if __name__ == "__main__":
    main()
