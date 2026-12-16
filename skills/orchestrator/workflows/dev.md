# Workflow spec: dev (development / implementation tasks)

A workflow spec supplies guidance for one task type. The todolist is authoritative;
this spec only recommends a sequence, pins an effort where needed, and sets failure
policy. See `docs/skills/orchestrator/WORKFLOW_SPEC_AUTHORING.md`.

A follow-up run that is asked for work, with no step list in any of its inputs,
has its steps built on this sequence by the orchestrator's step-design child;
"Building a follow-up run's steps" below says how.

## Target task type

Development / implementation work: investigate → design → build → name the class → test → review → sync docs.

## Recommended step sequence

| id | mode | effort | when | task |
|---|---|---|---|---|
| investigate | survey | (infer) | | Investigate the relevant source |
| design | plan | (infer) | | Design — includes unit- and integration-test strategy from the spec |
| design-review | review-dev | (infer) | | Review the design |
| implement | execute | (infer) | | Implement + unit tests |
| class-disposition | execute | (infer) | | Class disposition — enumerate sites sharing implementation's shape; assign fix / leave + reason / out of scope + reason; do not fix unsanctioned sites |
| integration-test | execute | (infer) | | Run integration tests |
| implementation-review | review-dev | (infer) | | Review the implementation |
| remediate | execute | (infer) | implementation-review | Remediate review findings |
| docs-sync-judgement | survey | ultra | | Docs-sync judgement — enumerate affected surfaces and a drift list, or record no update |
| docs-sync-apply | execute | (infer) | docs-sync-judgement | Docs-sync apply — apply the drift list |

A row with a `when` is needed only if the row it names finds something: that row's
step reports `followup <step>: none` when it leaves no work, and the step built on the
conditional row is then skipped.

`(infer)` is no pin. A pin applies only to a todolist step declaring
`(workflow-step: ID)`; a matching mode or position does not bind it. Step
`docs-sync-judgement` pins `ultra` because cross-doc consistency and EN/JA
equivalence are judgement-heavy.

## Rows kept in separate turns

| rows | rows | reason |
|---|---|---|
| design | design-review | the design is reviewed by someone other than its designer |
| implement, class-disposition, integration-test, remediate | implementation-review | the implementation is reviewed by someone other than whoever wrote it |
| docs-sync-judgement | docs-sync-apply | the cross-document judgement is pinned `ultra` and its drift list stays apart from the change that applies it |

## Building a follow-up run's steps

The rules are in `references/continuing.md` (Follow-up runs, case 3) and
`references/step-design.md`. For this
spec the step-design child also keeps these:

- an ordinary fix is one `execute` step covering `implement`, `class-disposition` and `integration-test`
  (`(workflow-step: implement, class-disposition, integration-test)`), with the work of all three in its text;
- `implementation-review` and the `remediate` step it feeds are separate steps; `remediate` is built with
  `(when: <the review's step number>)`;
- each step names the earlier steps whose deliverables it reads, giving an
  earlier run's deliverables by absolute path.

## Defect-fix clauses

Whoever writes the todolist copies each block verbatim into the text of the
matching step when that step fixes a defect; a step that fixes none carries none.
The orchestrator never adds a clause to a step it was given, so a turn receives a
clause only on its Task line.

In the steps the step-design child builds for a follow-up run, the child is the
writer but does not judge whether the work is a defect fix. It copies a block
only when the follow-up input says the work is a defect fix; otherwise it copies
none, and the orchestrator notes in its warnings that the blocks are to be added
for a defect fix.

### implement

```
Defect fix — regression test:
- A test already failing on this defect is the regression test; leave it
  unchanged. Otherwise add one test for the defect path to the existing
  harness: no new framework, no wider coverage.
- Before you first edit or create each non-test file, copy an existing one to
  a folder beside your deliverable or list a created one; name the folder and
  any created files in your change-report. Run the test before editing and
  after the fix; record each command, exit code and deciding line. The pre-fix
  failure must be the defect's own assertion, not a load, import or setup
  error; it is expected, not a failed check, and only a post-fix check can
  make this turn `failed`. If your inputs show this fix was already attempted
  (a re-run; uncommitted changes alone do not show it), do not revert that
  attempt or save it as a pre-fix copy; say the pre-fix run was not repeated.
- Skip the test only when (1) no harness exists and adding one was not asked
  for, (2) the path needs external services, credentials, live UI or
  hardware unavailable here, or (3) verifying would cost far more than the
  change risks. If you skip it, or a bounded attempt cannot make it fail
  before the fix (then do not add it), record why, what you tried or verified
  instead, and what stays UNVERIFIED; if you never observed the defect, label
  the cause "inference (not reproduced)". Neither is grounds for
  `needs-human`: continue.
```

### implementation-review

```
Defect fix — re-derive the red: in a plain copy beside your deliverable (not
a git worktree), holding what the regression test needs from the current
working tree — earlier steps' uncommitted changes included; HEAD is not the
pre-fix state — put back the pre-fix files and remove the created files the
implement change-report names, keep the test as it stands now, and run it.
Send its output to a file; read only the exit code and the deciding line.
Never revert or switch the working tree; leave the copy in place. Report as
findings: the test passes there; it fails there only by a load, import or
setup error, not the defect's own assertion; or there is no regression test
for a reason other than (1) no harness, (2) unavailable external
dependencies, (3) disproportionate cost, or a recorded attempt that could
not make it fail. If no pre-fix copy is named, or the copy cannot be built
or run, say so and mark the red UNVERIFIED.
```

### remediate

```
Defect fix: if the implement change-report records a regression test, run it
again after your change; it must pass. If you changed the test, also
re-derive its red against the pre-fix files the implement change-report
names, in a plain copy beside your deliverable, never in the working tree,
and record both.
```

## Failure policy

- Recovery cycle cap: 2 per originating execute turn.

## Authoring guidance

- Test design belongs in step 2, derived from the spec.
- A `review-dev` finding needs a following `execute` remediation turn; that turn is conditional on the review (`when`).
- A normal fix does implementation, regression tests, class disposition and the integration run in one session. Its
  change report's `## Verification` section holds each check run before and after the fix with its command and result,
  and each site of the class with its treatment and reason; sites outside the request are not changed.
- Class disposition is unconditional and names sites; it does not bulk-fix them.
- A documentation impact check on the files the change touches, and an update the request permits, belong in the
  `implement` step's text. Cross-document consistency, or a request that names a docs-sync step, keeps `docs-sync-judgement`
  pinned `ultra` and its application in a step of its own.
- In a defect fix, name the `implement` step among the inputs of its `implementation-review` and `remediate` steps: their Defect-fix clauses read its change-report.
- Steps built for a follow-up run apply these notes without reading any earlier deliverable; what a step needs from one reaches it as a path.
