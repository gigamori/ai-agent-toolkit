# Reading a deliverable

A reader extracts evidence, never approvals or judgements. Use only the helper's checked answer.

- For a `read` action take its `id`, `file`, `kind`, `status`, `effort` and deadline. Use `--kind <kind>` and, for `ask`, `--status <status>`.
- For a user's question write their words unchanged to a fresh question file under the run directory. Run `node <scripts>/reader.js prepare --run <run dir> --file <deliverable> --question <question file>`. Use its id and effort, and `--question <question file>` instead of `--kind`.

Resolve the returned effort as for step design. Check the bundled `orchestrator-reader` definition as for `orchestrator-step-design` on this host: only Read, Grep and Glob. Never substitute a general agent. If absent or the model is unavailable or not exact, use `node <scripts>/reader.js skip --run <run dir> --id <id> --reason <reason>`; do not request model approval. A definition with extra or unknown tools is `blocked`.

```
node <scripts>/reader.js launch --run <run dir> --id <id> --file <deliverable> <kind or question arguments> --harness pi|cc --resolved-model <model> (--expected-resolution <ref> on Pi | --model <model> on Claude Code)
```

Send the printed call unchanged, isolated from conversation history. Follow the host's step-design wait and watchdog procedure with the reader's description and deadline. No turn or ledger entry. On completion run `node <scripts>/reader.js reply --run <run dir> --id <id>` with `--pi-session <child session file>` on Pi. Retry only when directed, repeating launch with `--retry <reason>`. A tool-set refusal stops `blocked`.

For `read`, return to `next` after an answer or skip. For a user question paste the checked answer with its quotes, or the failure reason and path; do not advance the run. `Not written:` means the reader did not find it, not that absence was verified.
