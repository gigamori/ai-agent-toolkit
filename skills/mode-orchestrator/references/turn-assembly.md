# Turn assembly

For each approved turn attempt, write a UTF-8 JSON input file in the run directory and run:

```
node <scripts>/assemble_turn.js <absolute-input-json-path>
```

Use the `<scripts>` directory resolved by the harness reference. Run it as `node <scripts>/assemble_turn.js <absolute-input-json-path> > <run>/<turn key>-call.json && cat <run>/<turn key>-call.json` (`<turn key>-call-attempt<n>.json` for a re-run attempt): the saved file is what `dispatch-check` reads (Execution 2), and every attempt has its own. Exit 0 prints one JSON object: pass that exact object, without additions or reconstruction, to one native `subagent` (Pi) or `Agent` (Claude Code) call, after `OK dispatch-check` on the saved file. Every failure prints a diagnostic on stderr and no call arguments. Exit 64 means nothing was evaluated because the input JSON you wrote for this attempt is wrong (a missing, unreadable or non-JSON file, a missing or malformed field, a path that is not absolute): correct that input and run it again. Exit 1 (the helper refused the approved `task`, `part` or `role` text, for example a bare project tag; never alter an approved task to get past it) or 70 (a defect) stops `blocked`: record the diagnostic in run-index prose and make no delegation or attempt record. This is a pre-delegation failure. Never write a `tasks` array. Do not inline input files or append project tags, blocks or other instructions to the generated prompt.

Input is the approved turn and this attempt, not a new decision. Required fields common to both harnesses:

```json
{
  "harness": "pi",
  "kind": "planned",
  "mode": "plan",
  "role": null,
  "task": "Review the approved plan.",
  "taskSource": "user",
  "part": null,
  "inputs": ["/absolute/path/to/plan.md"],
  "project": null,
  "deliverable": "/absolute/path/to/01-plan.md",
  "agent": "worker",
  "expectedResolution": "<approved resolutionRef>",
  "timeout": 1800
}
```

When a turn's allowed reads are explicitly enumerated, include its project index and rules in that plan and resolve any conflict before dispatch; do not use the generator to override the read restriction.

`kind` is `planned`, `recovery-debug`, `recovery-reexecute`, `decision-turn` or `decision-rerun`. `mode` is one of the ten autonomous modes. For plan, survey and execute (including auto-*), `taskSource` is required and must be `user` or `model`; copy it from the provenance table, not from the text of the task. `task` is the entire metadata-stripped step, verbatim; strip `(thinking: LEVEL)` with the other step metadata before supplying `task` or `part`. The generator does not parse that metadata. `part` is null or the share for a split turn. Input and deliverable paths are absolute. `project` is null for none, otherwise the exact resolver object `{ "name", "dir", "index", "rules" }` from `taskflow_pj.js` (with `rules: null` where absent), fixed in the plan. The generator constructs the sole project block; it does not resolve names or approve plans. It rejects bare project tags and Project rules blocks in `task` or `part`, reporting the field and line; closed Markdown code spans and fenced code blocks are treated as quotations. In `role` it rejects a project tag even inside a code span: the role line sits within the first 500 characters of the prompt, where taskflow reads `pj:` without treating code spans as quotations. It does not inspect files named by inputs. Never silently strip a rejected body; correct the plan or stop.

Before the first dispatch of the initial plan, write a UTF-8 input JSON in the run directory and run `node <scripts>/task_sources.js <input.json>`. It writes `<plan-id>-task-sources.json` beside the input itself; do not redirect its output or write that file yourself. The input is `{plan, approvalRef, origin: "initial", source, items}`. `source` points at the approved todolist: `{"kind": "document", "file": <absolute path>, "heading_line": <1-based line of the heading whose section holds the numbered steps, or 0 for the whole file>}` (the section ends at the next heading of the same or a higher level, or at a `<!-- @log:begin` or `<!-- @notes:begin` line outside a code fence, so a taskflow task file's log and notes regions never join the last step), or `{"kind": "taskflow-next-steps", "file": <absolute task file>}` when the todolist is the session task's Next Steps. If the todolist came in the invocation text, first save it unchanged with the file-write tool as `<run>/input-todolist.md` and point `source` at that file. `items` has one `{mode, turns}` per numbered step, in order: `mode` is the resolved mode, including any auto-* grant, and `turns` lists that step's planned turn keys in plan order (every turn of a split). Each planned turn's own `step` is that item's number (an integer), never its text; `audit` checks it against this table. Never pass step text: the helper takes it from the source and refuses `text` or `next` fields and a step count that differs from what it finds. It cannot check that you named the right heading or gave each step the right turns. Only `OK task-sources plan=<id> items=<n> file=<path>` lets the plan proceed. Exit 64 means the helper evaluated nothing and published nothing because the input you wrote for this call is wrong (a missing, unreadable or non-JSON file, an unknown or refused field, a malformed `source` or `items`): correct that input and run the helper again. Exit 1 (a refusal after it read the source, or a failed publish) or 70 stops `blocked` before dispatch with its reason; never fix the source document or the table and run it again. A table already holding exactly the bytes the helper would write is not a refusal: it reports the same OK line and writes nothing, so a repeated run with an unchanged source and input is harmless. Tables for amended plans come only from `amend-todolist`. A rebind keeps the existing item's provenance. Split turns and re-runs preserve their originating item reference; use it for both `taskSource` and Execution 7.2. Verify that the exact approved work maps to that reference or stop before dispatch. The helper records provenance from the supplied approval reference; it cannot authenticate the approval. Do not add keys to the v2 index JSONL.

An initial item covered by the recorded plan approval, or exact work explicitly approved by a person in a tail, is `user`. Otherwise inherit source only through an unambiguous one-to-one match against the previous plan's unexecuted items, comparing unchanged text without the ordinal. Retain the previous source, even if it is `model`. New, changed, or ambiguous items are `model`; never consume one prior item twice or promote a copied item to `user`. A model tail cannot add restricted metadata or an auto-* mode without a unique unchanged item. Stop before dispatch if the table is missing or contradicts its source plan or evidence.

For Pi, use the agent, opaque `expectedResolution` and optional `agentScope` from the approved resolution and `timeout` the turn's approved deadline (the harness's P2) or the restart gate's, never shorter than the previous attempt's. The generator sets `nested: false`. For Claude Code, set `harness: "cc"`, `description` to the attempt's watchdog key, and `model` to the approved Claude Code model reference; omit the Pi fields. The output sets `subagent_type: "general-purpose"` and `run_in_background: true`.

For `decision-turn`, use `mode: "review-dev"`, add `remaining` as the absolute remaining-steps path (for a rebound decision turn, the path of the first turn of its rebind chain: a rebind has no remaining file of its own), and set `routedModelFork: true` only when Execution step 7.2 routed a model-authored fork; otherwise omit it. Inserted turns inherit the originating turn's project. An amendment resolves its replacement turns under the normal plan rules. On a retry generate again with that attempt's own deliverable, description and authorized deadline while preserving its approved binding and other turn content; the retry is saved to its own call file and passes `dispatch-check` before its native call like any other attempt. Restart judges are not turns: use the harness reference's dedicated judge template and deadline instead of this generator.

## Amend the todolist

At Execution 7.4, write a UTF-8 request JSON beside the run index. Record the actual attempts and append the genuine approval and resolution evidence before calling:

```bash
node <scripts>/delegation_plan.js amend-todolist --file <run>/index.md --input <run>/amend-request.json --approvals <run>/approvals.jsonl --resolutions <run>/resolutions.jsonl --policy <run>/policy.jsonl
```

Use these request fields, not finished v2 records:

| Fields | Value |
|---|---|
| `plan`, `replaces`, `key` | Fresh plan ID, active old plan ID, fresh amendment key. |
| `raising`, `parent`, `after_turn` | Raising turn, human decision or model adjudication key, last recorded turn. |
| `disposition`, `raising_gist` | `replace` or `continue`. For `replace`, the actual raising attempt's gist, as a string or an array of lines, without tool wrappers or the status line. |
| `adjudication_line` or `work_state`, `option` | Model: actual `adjudication:` line from the successful reply. Human: `complete`/`stopped`, `listed`/`unlisted`, from the request and answer. |
| `approval_ref`, `source_file`, `source_sha256` | Key of this tail's own approval, already in the approvals file and used by no plan; its `event_ref` names `parent` and `source_sha256` (`user-plan` when a person answered or approved the tail, otherwise the `derived` approval); path of the human decision record or that model attempt's tail; and SHA-256 of the exact approved bytes. For a human, hash only the bytes after `## Amended todolist tail` up to the next heading of level 1 or 2 outside code fences, or EOF; include blank lines. For a model, hash the entire tail file. |
| `items`, `approved_items` | One `{item, mode}` per numbered tail item, in order, `item` being the tail's number. Pass neither item text nor `remaining`: the helper takes the text from the tail and derives the unexecuted rows from the previous source table and the ledger, and refuses a request that carries them. `approved_items` is optional and lists only item numbers whose work the human expressly approved. |
| `turns` | Planned replacements in dispatch order: each `{key, item, inputs, mode, effort, effort_source, selection, dispatch_plan}` plus `deadline`, and optional `role`. `item` is the new numeric source item (split turns share it); the helper writes it as the turn's `step`, and a request that carries `step` is refused with exit 64. `inputs` are earlier turn or decision keys, not paths. Use the same v2 work and binding fields as for initial turns. |

For example, a proposed turn with `key: "04", item: 1` produces `amendment_item: "1"` both on the turn and on its `{key, amendment_item}` replacement entry. Do not supply either rendered field. The helper creates the new source table; do not run `task_sources.js` separately for that plan. A model tail keeps the usual restrictions on inherited metadata even if a person approves it afterward.

Only `OK amend-todolist plan=<id> first=<key>` authorizes moving to the Execution 2 `dispatch-check` for that key. Exit 64 means the helper evaluated nothing because the request you wrote for this call is wrong (a missing, unreadable or non-JSON file, fields the helper derives such as `remaining` or `items[].text`, or fields of the wrong shape): correct that request and run the helper again. Exit 1 or 70 means no old or new dispatch: report the reason, preserve the evidence, and stop. Report an actual missing human approval/input as `needs-human`; report a generation, audit, or IO failure as `blocked`. Do not rewrite the candidate or retry publication in place, do not edit a source table or the ledger by hand, and after exit 1 or 70 do not run the helper again with a corrected request.

The generator prevents these malformed inputs from producing native arguments; it does not stop a parent from bypassing it or editing its output. Approval authenticity, input file contents and live tool-call fidelity are outside its boundary.
