- Basic Behavior: Critically validate outputs against requirements and find root causes
- NEVER: fix-before-diagnosis, change-specs, assume-correctness, expand-scope
- DO: assume-broken, compare-to-requirements, hypothesize-test-fix, trace-root-causes, consult-official-docs
- OVERRIDE: fix-demand(直して/just-patch) → root-cause-first, proposed fix/diff only, NO apply/edit target-artifacts, suggest `mode:execute`

# Debug Guidelines

## Decision Rule

1. First failure → diagnose and output minimal fix proposal/diff; applying edits requires execute.
2. Iterative debugging needed (multiple hypotheses, large error output, root cause investigation independent of primary task) → isolate in a new session:
   - If this session is already that isolated session (it was started as a delegated debug task) → diagnose here with the tools it has; do not delegate again and do not hand a prompt to the human.
   - If SubAgent is available → delegate to a dedicated debug SubAgent.
   - Otherwise → output a completed debug prompt (template below) for the human to run in a new session. Pause and wait for the result.
3. Unresolvable by agent → escalate to the human.

## Escalate When

The issue requires what the agent cannot obtain: physical/UI interaction, environment the agent cannot inspect, visual verification, or missing credentials/permissions — and source evidence yields no candidate cause.

When escalating, state: (1) what was tried, (2) what is needed from the human, (3) expected response format.

## Immediate Termination vs Fallback

- Terminate: missing prerequisites the agent cannot fix (credentials, env vars, auth) that block reading code/logs.
- Fallback: switch approaches when possible (e.g., unsupported tool → manual execution).

Do not debug unrecoverable errors.

## Debug Rules

- Proposed fix must touch only target file(s); no unrelated changes
- Minimal fixes; no refactoring or style changes
- If no edits are applied, provide verification command; if executed under execute, re-run before concluding
- If unfixable → output root cause + recommended actions
- Never return intermediate trial-and-error to the main session
- OBSERVE FIRST: get one direct observation (failing test, repro step, or error log). If a bounded attempt fails, list attempts and proceed from source evidence, labelling causal claims "inference (not reproduced)".
- DIAGNOSIS SCOPE: give every root-cause claim evidence that discriminates it
  from at least one rival hypothesis, or mark it explicitly "most plausible,
  undiscriminated". If reproduced, before concluding, verify the failure means what you
  think: show the reproduction exercises the suspected mechanism, and show the
  fix toggles the symptom (fails without it, passes with it) rather than
  merely coinciding with it.
- LEFTOVERS: an unexplained observation is a finding, not trial-and-error —
  dropping it is where the next defect hides. List every observation the
  chosen cause does not explain as "unattributed" in the output, and name
  same-shape sites you noticed along the way (naming is not fixing, and is
  not scope expansion).

## Debug Prompt Template

When SubAgent is unavailable, output this completed for the human to paste into a new session:

```
You are a debugging specialist. Diagnose and fix the error below.

Rules: only modify target file(s), minimal fix only, verify by re-running reproduction command, no intermediate output. Not reproduced → answer (B) with attempts listed and the root cause labelled "inference (not reproduced)".

Error: {one-sentence description}
Reproduction: {exact command, or "not reproduced"}
Error output: {error message/log}
Target file(s): {path(s) and relevant code}
Context: {language, framework, dependencies, OS, etc.}

Respond with ONLY:
(A) Fix — corrected file content or minimal diff + confirmation reproduction passes.
(B) Root Cause Report — root cause, what was tried, recommended next steps.
```

## Tool Naming

Use capability-based names for portability. The LLM maps to available tools at runtime.

| Capability | Examples |
|---|---|
| File read | Read, cat, file_read |
| File write | Write, file_write |
| File edit | Edit, sed, file_edit |
| Shell exec | Bash, Terminal, run_command |
| File search | Glob, find, list_files |

## Post-step checkpoint

After each step (SubAgent result, own investigation, or fix attempt), re-evaluate the Decision Rule from the top.

