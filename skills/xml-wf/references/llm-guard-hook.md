# run-llm guard hook for `vars.json` (Claude Code only)

Read this only to set up the hook, or when `wfrun prompt` prints
`note: no 'xml-wf-llm-guard' hook in .claude settings`. A run does not need it
otherwise.

run-llm's no-read firewall is prompt-level (`references/run-llm.md`,
"Enforcement boundaries"). This hook is a partial deterministic backstop. Add
it to the project's `.claude/settings.json` (wfrun also finds it in
`.claude/settings.local.json` and in the user's Claude Code `settings.json`)
and restart the session to load it. It denies Read/Grep/Glob on the run's
`vars.json` — the one file no agent ever legitimately reads through tools
(wfrun accesses it in-process; step and debug subagents never touch it):

```json
{
  "hooks": {
    "PreToolUse": [{
      "matcher": "Read|Grep|Glob",
      "hooks": [{
        "type": "command",
        "command": "uv run python -c 'import json,sys; d=json.load(sys.stdin); p=\" \".join(str(v) for v in (d.get(\"tool_input\") or {}).values()); b=\"-llm/vars.json\" in p; b and sys.stderr.write(\"xml-wf-llm-guard: run-llm vars.json is off-limits to agents\"); sys.exit(2 if b else 0)'"
      }]
    }]
  }
}
```

- `wfrun prompt` looks for the marker `xml-wf-llm-guard` in those settings
  files; the snippet carries it.
- Prompt/result files stay hook-free by design: hooks fire for subagent tool
  calls too, and the step subagent must Read its prompt file (the debug
  subagent its result file), so a broader deny would break them.
- Any hook can be bypassed via Bash file reads, so this closes only the
  *accidental* read path; the primary defense remains ⟦STEP-GATE⟧ in
  `references/run-llm.md`.
- A step subagent that reads `vars.json` anyway is refused by this hook, so
  `record` reports `error: denied`.
- The hook is a Claude Code mechanism, so this backstop exists only there.
