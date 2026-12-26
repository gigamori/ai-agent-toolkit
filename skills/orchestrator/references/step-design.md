# The step-design child

Read this when `SKILL.md` (Making the plan, 2) sends you here. The step-design child decides the steps of a run. It is one read-only delegation that `scripts/step_design.js` builds and whose reply it checks: planning done by a child instead of you, not a turn. The ledger holds none of it, no table or approval stands in front of it, and it runs once the run directory holds `request.md`. Its record is the files the helper writes there: `step-design-<n>.json` for each launch and `step-design-<n>-reply.md` for each reply read.

## When, and with which flag

Give `launch` exactly one situation flag; none, or two, is exit 64.

| Situation | Flag | Document |
|---|---|---|
| The launch carries `--plan`, or `resume` returns `new` | `--plan` | the input document or task's Next Steps |
| A follow-up with work but no steps or workflow | `--plan` | `request.md` and the context in `references/continuing.md` |
| After a plan was presented, the user asked in words for other steps | `--revision` | the presented plan's input document, with `--context <earlier run dir>/<plan>-table.md` |
| A follow-up run built on a workflow's recommended sequence (`references/continuing.md`) | `--draft`, with `--workflow-spec` | `<run dir>/request.md`, heading line `0` |
| A plan that continues a stopped or re-planned run (`references/continuing.md`) | `--continue <earlier run dir>/remaining.md` | the document the earlier run's steps came from |

The document is `--document <file> --heading-line <n>` (`n` as in `init`'s `source`, `0` for the whole file), or `--next-steps <task file>` when the todolist is a taskflow task's Next Steps (`references/taskflow-pj.md`).

## Its model and agent

Resolve `ultra` as for a turn before launch, including whole-run or `ultra` model requests. If unavailable, stop `blocked`: fix that setting or explicitly name a supported model at launch where the host permits it. Never fall through to a lower source. A resolution that is not an `exact` match needs the user's approval first: show it and wait; a non-interactive run stops `needs-human`.

The child runs as the bundled agent `orchestrator-step-design`, whose definition grants `Read`, `Grep` and `Glob` only. Check it once per invocation, before its first launch, as the harness reference's step-design check says. Not found, or a definition with other tools or unknown tools, is `blocked` before plan approval. Never launch it as `general-purpose`, which has every tool.

## Launch

```
node <scripts>/step_design.js launch --run <run dir> --harness pi|cc <document> <situation flag> --resolved-model <the resolved model> (--expected-resolution <ref> on Pi | --model <sonnet|opus|haiku|fable> on Claude Code) [--workflow-spec <file>] [--context <file>]...
```

- `--workflow-spec` names the active workflow spec, if any.
- Each `--context` is a file the child also reads. On Claude Code the child does not see this conversation: write the user's words and facts from it that bear on the steps into a file in the run directory, quotations only, never a prohibition or a permission of your own, and give that file. On Pi the child inherits the conversation. For a follow-up built on a workflow, also give a file naming the rows of the spec the earlier run covered.
- It writes `<run dir>/step-design-<n>.json` and prints the native call on one line. Make that call unchanged, as the harness reference says (The step-design child). Its deadline is fixed.
- Exit 64: correct the command line. Exit 1 or 70: nothing was launched. A message that begins `not taken, stop needs-human` stops the run `needs-human`; any other is `blocked` before plan approval, quoting it.

## The reply

With an active workflow, pass `workflowSpec` to `init` for either result, `steps` or `document`.

When the call ends — replied, timed out or stopped — run `node <scripts>/step_design.js reply --run <run dir>` with `--pi-session <the child's session file>` on Pi; on Claude Code the helper finds the transcript by the call's description. It checks the tools the child actually held before anything else, then reads the one block that ends the reply. Never read the child's record or `step-design-<n>-reply.md`.

- `OK step-design attempt=<n> result=steps file=<path>`: the child wrote `<run dir>/steps.md`. It is the plan's source: `{"kind": "document", "file": "<run dir>/steps.md", "heading_line": 0, "from": <the document>}`, `from` being `{"file": <document>, "heading_line": <n>}`, or for a task's Next Steps `{"file": <task file>, "heading_line": <line of its "## Next Steps" heading>, "taskflow": true}`.
- `OK step-design attempt=<n> result=document …`: the document's numbered list is the steps as written; the source is the document. The child's reasons for the boundaries between its steps are in `split-reasons.md`, which `init` checks.
- Exit 1, `not taken, launch again: <reason>`: launch once more with the same document, situation flag, remaining-work file and workflow spec (`--context` may differ), adding `--retry '<reason>'`, and read that reply the same way. An `init` exit 64 whose message, after its prefix, begins with `steps.md` or `split-reasons.md` is the same case, as is an exit 1 refusing a conditional gate target. Use the message as the reason; for that target, require an unconditional step without changing the approval requirement.
- Exit 1, `not taken, stop needs-human`: `launch` refuses a third launch with it. Stop `needs-human`, naming the last reply file. There is no third launch.
- Any other exit 1, and 70: `blocked`, quoting the message. A child that held more than read tools, or whose tools could not be read, ends here (`not taken, stop blocked: …`): such a child may have written or delegated, so the user checks the working tree before anyone plans again.

You never write or edit `steps.md`. `init` checks its form — a reason on every boundary between steps (not needed where the two steps carry different `(model:)`, `(thinking:)`, `(agent:)` or `(effort:)` marks of the document, or exactly one of them waits on an earlier step), the `(when: N)` of a step that waits on an earlier step of the list (N is an earlier step the step takes as an input; the active workflow must call each row the step covers conditional), the rows in a `(workflow-step: a, b)` mark (each listed in the spec, none of the pairs the spec keeps in separate turns, no row pinning an effort the main row does not), the origins `(from: …)` a step names, which every step of a first plan written from a task's Next Steps needs unless the user edited `steps.md`, and, in a continuing plan, the answers `(basis: …)` and the open steps of the earlier run `(carries: …)` it names, the user's words a `(split: approval)` boundary quotes (found in the document, `request.md` or a person's answer of a run the plan continues), no `(model:)`, `(thinking:)`, `(pj:)`, `(agent:)` or auto-* mode the document does not carry — and the retry rules above decide which refusals go back to the child.
