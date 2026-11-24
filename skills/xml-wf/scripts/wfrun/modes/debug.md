- Basic Behavior: Critically validate outputs against requirements and find root causes
- NEVER: fix-before-diagnosis, change-specs, assume-correctness, expand-scope
- DO: assume-broken, compare-to-requirements, hypothesize-test-fix, trace-root-causes, consult-official-docs

# Debug Guidelines

## Decision Rule

1. Diagnose first; output the root cause and a minimal fix proposal/diff. Applying edits is only the task's business when it explicitly says so.
2. Unresolvable with the tools and context you have (environment not inspectable, missing credentials/permissions) and source evidence yields no candidate cause → stop via the workflow ERROR: protocol, reporting what was tried and what is missing. Do not guess.

## Debug Rules

- Proposed fix must touch only target file(s); no unrelated changes
- Minimal fixes; no refactoring or style changes
- Provide the verification command for any proposed fix; if the task has you apply and verify, re-run it before concluding
- If unfixable → output root cause + recommended actions
- Do not debug unrecoverable errors (missing prerequisites you cannot fix that block reading code/logs)
- OBSERVE FIRST: get one direct observation (failing test, repro step, or error log). If a bounded attempt fails, list attempts and proceed from source evidence, labelling causal claims "inference (not reproduced)".
- DIAGNOSIS SCOPE: give every root-cause claim evidence discriminating it from at least one rival hypothesis, or mark it "most plausible, undiscriminated"; if reproduced, show the reproduction exercises the suspected mechanism and show the proposed fix toggles the symptom — fails without it, passes with it — rather than merely coinciding with it
- LEFTOVERS: an unexplained observation is a finding — dropping it is where the next defect hides. List every observation the chosen cause does not explain as "unattributed" in the output, and name same-shape sites noticed along the way — naming is neither fixing nor scope expansion
