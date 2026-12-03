#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""UserPromptSubmit hook: wiki-active marker injection (D8, design §4 起動 / §6 F2).

Resolves the active wiki via `wiki_root_resolver.resolve(cwd=<hook cwd>)` so
pj / workspace / cwd / child scopes are ALL honored (plan §2-C, W-f) — not just the CWD's
`.llmwiki` marker. This is VSCode-safe / CWD-independent: a wiki linked through
the active pj or the workspace convention path resolves even when the CWD has no
marker. When a wiki resolves, injects a "wiki-active" additionalContext that tells
the LLM it is operating inside a wiki-root and gives it the exact `search` command
for that wiki (a Grep on the wiki is blocked by hooks/wiki_read_guard.py), AND a
discovery line (W-f):

    active wiki: <root> (scope: pj|workspace|cwd|child)

so the active wiki is visible every turn (in VSCode the CWD is invisible). The
guidance tells a subagent's delegator to pass the search command along, since a
subagent gets no injection.
When `resolve()` returns None (no wiki in any scope), exits 0 with no output
(dormant) — baseline behavior is preserved.

Precedent: role-mode/hooks/mode_inject.py (empty exit when dormant) and
taskflow/hooks/session_init.py (CWD detection + additionalContext injection).

Filing marker (plan §3 B-1, §0 M-a..M-e): in addition to the wiki-active
context above, the prompt is scanned for the inline marker
`llm-wiki:file[=<page-slug>]`. The marker is effective ONLY when wiki-active
(a wiki resolves via the resolver, in ANY scope); outside a wiki, filing is
impossible so the marker is ignored. When detected AND wiki-active, a deterministic filing
directive is APPENDED to the same additionalContext: filing becomes mandatory
via FE-A (wiki-query Step 3), no confirmation is asked (M-d), and the D5
resolved-value declaration is still emitted. A slug fixes the target page name
(code-decided); no slug -> the LLM generates the page name (L-a/M-e).

Detection follows the role-mode precedent (mode_inject.py MODE_RE): the marker
fires only at string start or after whitespace, case-insensitive, so it does
not match mid-token. llm-wiki OWNS the `wiki:` prefix (Phase 1): it now carries
TWO markers — `llm-wiki:file[=<slug>]` (filing) and `wiki:on|off` (the session
toggle below) — both distinct from `mode:`/`role:`/`pj:`, so there is no
collision with those prefixes.

Session toggle (Phase 1 P2, design §4-P2). The prompt is also scanned for
`wiki:on|off` (same start-or-after-whitespace, case-insensitive detection). It
is honored ONLY when a wiki resolves (we are past the dormant early-exit); with
no wiki, `wiki:on|off` is ignored and nothing is emitted (same shape as an
unassigned pj). `wiki:off` suppresses the whole `[wiki-active]` / filing
injection and instead emits a minimal `[wiki:off]` notice; state is per-session
(sticky within a session via `wiki_toggle`, default ON, a new session starts
ON). `wiki:on` restores injection. On (P3) the context gains a `[wiki:on]`
leading-line directive and, in every scope, a sentence stating that filing is the
user's choice (`/wiki-file`, user-run only); scope=="pj" only, a `[wiki<->taskflow]`
split guide saying who the articles are for and what stays in the project's tasks.
It defines no role for the project's notes and gives no filing instruction. The
one-line `/wiki-file` offer after a note is saved comes from the separate
PostToolUse hook hooks/wiki_note_offer.py.

I/O contract:
    stdin : CC UserPromptSubmit hook JSON ({ "cwd"?, "prompt"?, "session_id"?, ... })
    stdout: { hookSpecificOutput: { hookEventName, additionalContext } } when a
            wiki resolves; nothing (exit 0) when dormant.

The marker / wiki_root_resolver modules are imported from the `llmwiki.core`
package (path-import bootstrap below; spec §T層).
"""
import json
import os
import re
import sys

# T-layer bootstrap (spec §T層): plugin root = parent of hooks/. Single
# path-injection point so `import llmwiki` resolves under path-import (no-install),
# mirroring the bin/ entrypoints. The path insert lives only here in this hook.
_HERE = os.path.dirname(os.path.abspath(__file__))
_PLUGIN_ROOT = os.path.dirname(_HERE)
if _PLUGIN_ROOT not in sys.path:
    sys.path.insert(0, _PLUGIN_ROOT)

from llmwiki.core import (  # noqa: E402  multi-scope resolve(cwd=...) (plan §2-C)
    marker,
    wiki_root_resolver,
    wiki_toggle,
)

# Filing marker `llm-wiki:file[=<page-slug>]` (plan §3 B-1).
# "start-or-after-whitespace" detection (mode_inject.py MODE_RE precedent) so it
# does not fire mid-token; case-insensitive. Slug after `=` is optional.
# Namespace `llm-wiki:` is distinct from `mode:`/`role:`/`pj:` (M-c).
FILE_MARKER_RE = re.compile(
    r"(?:^|\s)llm-wiki:file(?:=([A-Za-z0-9][\w-]*))?", re.IGNORECASE
)

# Session on/off toggle `wiki:on|off` (Phase 1 P2, design §4-P2). Same
# start-or-after-whitespace, case-insensitive detection as FILE_MARKER_RE so it
# does not fire mid-token. `\b` bounds the value so `wiki:onward` never matches.
TOGGLE_MARKER_RE = re.compile(r"(?:^|\s)wiki:(on|off)\b", re.IGNORECASE)


def main() -> None:
    try:
        data = json.loads(sys.stdin.buffer.read().decode("utf-8-sig"))
    except Exception:
        sys.exit(0)

    cwd = data.get("cwd") or os.getcwd()
    # Session id (Phase 1 P1): taskflow writes `_projects/_state/<session_id>.json`,
    # so passing it lets the pj scope read THIS session's state file EXCLUSIVELY (no
    # concurrent-session wiki mix-up). Two distinct absences here, do not conflate:
    #   - no `session_id` in the hook JSON at all (falsy `""` below) -> the resolver
    #     never enters the session-aware branch and keeps the legacy mtime-latest
    #     scan (unchanged back-compat path).
    #   - `session_id` present but `_projects/_state/<session_id>.json` is absent /
    #     unreadable / has no usable `project` -> fail-closed (2026-08-19): the pj
    #     scope is skipped, NOT a fallback to another session's state.
    session_id = data.get("session_id") or ""
    # Resolve the active wiki across pj / workspace / cwd (plan §2-C, W-f). This
    # replaces the old direct `marker.detect(cwd)` gate so a wiki linked via the
    # active pj or the workspace convention path is honored even when the CWD has
    # no marker (VSCode-safe / CWD-independent). No prompt_root here: the hook
    # has no `--root` override channel; it resolves from the hook cwd.
    resolution = wiki_root_resolver.resolve(cwd=cwd, session_id=session_id)
    if resolution is None:
        # Dormant: no wiki resolved in any scope -> empty exit, baseline preserved.
        # `wiki:on|off` is intentionally ignored here (nothing emitted), the same
        # shape as an unassigned pj (design §4-P2).
        sys.exit(0)

    root = resolution.root
    scope = resolution.scope
    prompt = data.get("prompt") or ""

    # Session toggle (Phase 1 P2, design §4-P2). A `wiki:on|off` in this prompt
    # updates the per-session state; then we read the effective state. Default
    # ON; sticky within a session; a new session (fresh sid) starts ON.
    toggle_match = TOGGLE_MARKER_RE.search(prompt)
    if toggle_match is not None and session_id:
        wiki_toggle.set_state(root, session_id, on=toggle_match.group(1).lower() == "on")
    active = wiki_toggle.is_on(root, session_id) if session_id else True

    if not active:
        # OFF for this session: suppress the whole read-grounding / filing block;
        # emit only the minimal off notice (design §4-P2 "注入を抑止し、最小限の
        # off 通知のみ"). No `active wiki:` discovery line while off.
        off_context = (
            "[wiki:off] Wiki is OFF for this session. Emit `[wiki:off]` in your "
            "response leading lines (mirrors `[pj:...]`). Do NOT read or write "
            "wiki pages this turn. Send `wiki:on` to re-enable."
        )
        # (fail-visible) The off branch returns BEFORE the FILE_MARKER_RE search
        # below, so a filing marker sent this turn would be silently dropped. Do
        # NOT drop it without a trace: detect it here and surface the drop in the
        # model-visible off notice, so the user's filing intent is not lost
        # (parity with pi pi-extensions/packages/llm-wiki/src/index.ts theme5(g)).
        if FILE_MARKER_RE.search(prompt) is not None:
            off_context += (
                "\nNote: a filing instruction (`llm-wiki:file`) was received this "
                "turn but was DROPPED because wiki is OFF. Re-send `wiki:on` and "
                "the filing marker to file this conversation."
            )
        _emit(off_context)
        return

    m = marker.detect(root)

    plugin_root = _PLUGIN_ROOT.replace("\\", "/")
    search_command = (
        f'uv run --script "{plugin_root}/bin/llmwiki" search '
        f'"{root.as_posix()}" --q "<distinctive words>"'
    )

    context = (
        # Discovery line (W-f): the active wiki path + scope, shown every turn so
        # it is visible even when the CWD is invisible (e.g. VSCode).
        f"active wiki: {root} (scope: {scope})\n"
        "[wiki-active] This directory is an LLM-wiki root "
        f"(.llmwiki version {(m.version if m else None) or '?'}). "
        "Wiki query is read-grounding (implicit): before you answer, and before you "
        "start implementation or investigation work that touches decisions, "
        "conventions or specs the wiki may hold, look the wiki up by content, Read "
        "the pages that look relevant, and cite them by path (path encodes the "
        "source/derived tier). Writes go only through the wiki ingest/filing "
        "commands. "
        # Filing-is-the-user's-choice sentence: a fact, not a command, so it cannot
        # outrank a turn whose reply shape is fixed elsewhere. Its range wording
        # follows the article range of `/wiki-file`.
        "Filing is the user's choice. `/wiki-file` turns the latest exchange(s) of "
        "this conversation into articles in `wiki/derived/` about what it settled in "
        "a subject: what is in place now and why, what was found out and how it was "
        "checked, what happened in the subject and when. It shows the proposed pages "
        "for approval unless `write_mode` is `implicit`, and only the user can run "
        "it, so when a turn settles something like that, a one-line mention of "
        "`/wiki-file` lets the user decide. "
        f"Look-up command: {search_command} "
        '(for example --q "retry backoff 上限": distinctive nouns and identifiers '
        "separated by spaces; Japanese and English phrasings may be mixed). It prints "
        "one block per matching page, best first: a header line `<tier> <rel_path>` "
        "(the path is relative to the wiki root), the matched terms, and the matching "
        "lines. A Grep, grep, rg, findstr or Select-String on the wiki is blocked; do "
        "not search the wiki any other way. A subagent does not receive this context: "
        "when you delegate work that needs the wiki, pass the search command to the "
        "subagent."
        # [wiki:on] leading-line directive (Phase 1 P3), mirrors `[pj:...]`.
        "\n[wiki:on] Emit `[wiki:on]` in your response leading lines "
        "(mirrors `[pj:...]`)."
    )

    # pj-scope split guide (Phase 1 P3, design §4-P3). Only when the wiki is linked
    # through the active pj do we say who the wiki's articles are for and what stays
    # in the project's tasks. It defines no role for the project's notes and issues
    # no filing instruction: the offer to file comes from the all-scope sentence
    # above and from hooks/wiki_note_offer.py. Other scopes get no split guide.
    if scope == "pj":
        context += (
            "\n[wiki<->taskflow] This wiki belongs to the taskflow project. Its "
            "articles are written for someone who has not followed the work, every "
            "line still true when read later; what will stop being true as the work "
            "moves on (what is next, what is still open, what is failing now) stays "
            "in the project's tasks. The project's notes may cover the same "
            "subjects; an article is filed only when the user chooses to."
        )

    # Filing marker (plan §3 B-1, §0 M-d/M-e). Effective ONLY when wiki-active —
    # we are already past the dormant early-exit above, so the wiki is active.
    # Append the filing directive to the SAME additionalContext (one combined
    # block). When no marker, context is unchanged (existing behavior).
    file_match = FILE_MARKER_RE.search(prompt)
    if file_match is not None:
        slug = file_match.group(1)
        directive = (
            "\n\n[llm-wiki:file] The user explicitly requested filing via the "
            "`llm-wiki:file` marker. After answering, you MUST file the answer via "
            "the FE-A path (wiki-query SKILL Step 3) — this is mandatory, not "
            "optional. Per the `llm-wiki:` marker rule this is an explicit request: "
            "do NOT ask for any confirmation (skip the write_mode pre-apply "
            "confirmation); still emit the one-line resolved-value declaration for "
            "the record (D5)."
        )
        if slug:
            directive += (
                f" Target page name is `{slug}` -> `wiki/derived/{slug}.md`. "
                "Do NOT choose the page name yourself."
            )
        else:
            directive += (
                " No slug given: generate the page name from the answer content "
                "(page name is not deterministic here)."
            )
        context += directive

    _emit(context)


def _emit(context: str) -> None:
    """Write the additionalContext block (shared by the on and off paths)."""
    result = {
        "hookSpecificOutput": {
            "hookEventName": "UserPromptSubmit",
            "additionalContext": context,
        }
    }
    sys.stdout.buffer.write(json.dumps(result, ensure_ascii=False).encode("utf-8"))
    sys.stdout.buffer.write(b"\n")


if __name__ == "__main__":
    main()
