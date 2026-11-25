# Turn assembly

For each approved turn attempt, write a UTF-8 JSON input file in the run directory and run:

```
node <scripts>/assemble_turn.js <absolute-input-json-path>
```

Use the `<scripts>` directory resolved by the harness reference. Exit 0 prints one JSON object: pass that exact object, without additions or reconstruction, to one native `subagent` (Pi) or `Agent` (Claude Code) call. Nonzero exit prints a diagnostic on stderr and no call arguments; stop `blocked`, record the diagnostic in run-index prose, and make no delegation or attempt record. This is a pre-delegation failure. Never write a `tasks` array. Do not inline input files or append project tags, blocks or other instructions to the generated prompt.

Input is the approved turn and this attempt, not a new decision. Required fields common to both harnesses:

```json
{
  "harness": "pi",
  "kind": "planned",
  "mode": "plan",
  "role": null,
  "task": "Review the approved plan.",
  "part": null,
  "inputs": ["/absolute/path/to/plan.md"],
  "project": null,
  "deliverable": "/absolute/path/to/01-plan.md",
  "agent": "worker",
  "expectedResolution": "<approved resolutionRef>",
  "timeout": 4800
}
```

When a turn's allowed reads are explicitly enumerated, include its project index and rules in that plan and resolve any conflict before dispatch; do not use the generator to override the read restriction.

`kind` is `planned`, `recovery-debug`, `recovery-reexecute`, `decision-turn` or `decision-rerun`. `mode` is one of the seven autonomous modes. `task` is the entire metadata-stripped step, verbatim; `part` is null or the share for a split turn. Input and deliverable paths are absolute. `project` is null for none, otherwise the exact resolver object `{ "name", "dir", "index", "rules" }` from `taskflow_pj.js` (with `rules: null` where absent), fixed in the plan. The generator constructs the sole project block; it does not resolve names or approve plans. It rejects bare project tags and Project rules blocks in `task` or `part`, reporting the field and line; closed Markdown code spans and fenced code blocks are treated as quotations. It does not inspect files named by inputs. Never silently strip a rejected body; correct the plan or stop.

For Pi, use the agent, opaque `expectedResolution` and optional `agentScope` from the approved resolution and `timeout` from the harness's P2 or restart gate. The generator sets `nested: false`. For Claude Code, set `harness: "cc"`, `description` to the attempt's watchdog key, and `model` to the approved Claude Code model reference; omit the Pi fields. The output sets `subagent_type: "general-purpose"` and `run_in_background: true`.

For `decision-turn`, use `mode: "review-dev"`, add `remaining` as the absolute remaining-steps path, and set `routedModelFork: true` only when Execution step 7.2 routed a model-authored fork; otherwise omit it. Inserted turns inherit the originating turn's project. An amendment resolves its replacement turns under the normal plan rules. On a retry generate again with that attempt's own deliverable, description and authorized deadline while preserving its approved binding and other turn content. Restart judges are not turns: use the harness reference's dedicated judge template and deadline instead of this generator.

The generator prevents these malformed inputs from producing native arguments; it does not stop a parent from bypassing it or editing its output. Approval authenticity, input file contents and live tool-call fidelity are outside its boundary.
