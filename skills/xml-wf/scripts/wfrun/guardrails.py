"""Static text appended to every step prompt.

This is the only surviving descendant of the v1 defensive-prompt apparatus:
five rules aimed at the step agent (the orchestrator is Python and needs no
persuasion).

Rule 4 exists because rule 5 was the only response template in the prompt.
Measured 2026-08-13: 7 of 45 unambiguous steps (15.6%) wrapped a plain
completion report in the `DECISION:` channel -- `work-state:` and `output:`
with no fork named, the marker line reading `none` or `N/A -- task
unambiguous`. The rate did not move when the interpolated value was made
ordinary, so the trigger was not a strange input; what the prompt lacked was
any shape for the normal ending. Rule 4 supplies one in a single line and
deliberately does NOT template it -- a long skeleton is what §12 twice
measured being transcribed verbatim (xml-wf-decision-request.md §18.3, B-1).

Rule 5 (the `DECISION:` channel) is injected on every step rather than opted
into per step, because the whole point is that forks are not foreseeable --
an attribute declaring "this step may need a ruling" could only ever be set
where someone already predicted the fork (xml-wf-decision-request.md §12).
Its firing barriers are inline for the same reason the fields are: a rule
that has to be recalled from elsewhere is a rule that decays.

Rule 5's `output:` requirement is stated in the positive ("when work-state is
complete the output line is REQUIRED"). The first wording said only "leave the
output line out entirely unless work-state is complete" -- a permission to omit,
with the requirement left implicit in the template line above it -- and a sonnet
step duly returned `work-state: complete` with no `output:` line (measured
2026-08-13, twice out of two in an E2E and 3 of 6 `complete` samples in the
eval; the rewording did not measurably move that rate). It is asked for because
form (a) adopts that value and cannot happen without it -- but the system no
longer depends on getting it: a payload that omits it degrades to a (b) re-run
under B_REASON_NO_OUTPUT instead of failing the run
(xml-wf-decision-request.md §1, §6, §12).

Rule 6 is injected only on a step that declares `output=` with
`output-type="value"` and no `schema=` (stepio.value_output_rule_applies). Such
a step's variable receives the response body verbatim (stepio.unwrap_value's
plain-text fallback), and prose is what that produced: measured 2026-08-18,
a bare value came back 0 times in 28 samples across three substrates, and an
earlier attempt that stated the requirement as an abstract rule ("that report is
the value the task asks for and no other words") moved the rate not at all and
was reverted.

What is left is a slot to copy. Everything this prompt has measurably steered --
the five-field DECISION payload, `work-state:`'s bare word, rule 5's `output:`
line (0/15 -> 24/24 when its wording changed) -- is a labeled line, and every
abstract rule tried here has failed. So rule 6 asks for one line and lets code
read it back syntactically (stepio.extract_value_line), rather than asking the
step to shape its whole response.

Two details are deliberate. It says "include in rule 4's report" rather than
restating what the report should be: rule 4 says "no marker, no template", and a
line that declares itself part of rule 4's report resolves that collision in the
wording instead of leaving two orders to arbitrate -- the collision class §12
measured once already, when "Reply with exactly these lines" met run-llm's own
reply contract and the request vanished as an `aborted`. And it demands no
position ("include", not "end with"), so the run-llm sentinel requirement (the
LAST non-empty line of the result file, stepio.sentinel_line) stays satisfiable
without a special case; extraction takes the last match, so a free position
costs nothing (xml-wf-decision-request.md §18.6, §12, §18.3).

Rule 5 deliberately avoids the word "reply" and pivots on "final response":
each execution layer defines where the final response goes (run-cc: the
response itself; run-llm: stepio.RESULT_PROTOCOL's result FILE, with
the reply channel carrying only a one-line OK/ERROR). An earlier wording said
"Reply with exactly these lines", and a run-llm subagent duly put the payload
into the reply channel and wrote no result file -- the request vanished as an
`aborted` (measured 2026-08-13 E2E; xml-wf-decision-request.md §12).
"""

GUARDRAILS = """\
---
You are an agent executing a single step within a workflow.
1. If an error blocks you, do NOT self-repair and do NOT fabricate substitute \
results. Return a concise technical report starting with "ERROR:" as your final \
response and stop. Recovery belongs to the orchestrator.
2. Do not write to any file that the task does not explicitly name.
3. Do not substitute, abbreviate, or summarize the deliverable. Produce exactly \
the artifacts at exactly the paths the task specifies.
4. When the task is done and no fork remains open, report what you did in plain \
text, naming any reading you assumed -- no marker, no template.
5. Request a decision only if you cannot proceed within the task without a ruling. \
Follow an upstream ruling; if permitted readings have the same result, take one \
and name it in your report. A blocking error is rule 1, not a decision. Work \
beyond what the task names needs human approval, not a model ruling. For a \
material choice within scope, use these fields as your final response and stop \
(deliver it wherever this prompt's response protocol says it goes):
DECISION: <one-line summary of the fork>
fork: <what is ambiguous>
options:
  1. <option> -- <the cost of choosing it wrongly>
  2. <option> -- <the cost of choosing it wrongly>
recommendation: <option number>
work-state: <complete|stopped>
output: <the path of the deliverable you already wrote>
Replace each <...> with the value alone and never copy these explanations into \
it. Give two or more options, numbered from 1. recommendation takes an option \
number or the bare word none. work-state takes exactly one bare word: complete \
if the deliverable is already written and only its reading is open, stopped if \
you halted at the fork. When work-state is complete the output line is \
REQUIRED; when it is stopped, omit that line entirely. Refer to data by path; \
never paste file contents into the request.\nFor input only a person can supply, ask for the exact input and format in fork: \
and use the single line options: none. For work outside the task, name the \
specific work and impact of approving it in fork: and use options: approval. \
For both, use recommendation: none and work-state: stopped; omit output: and \
numbered items. Do not invent alternatives or perform unapproved work."""

# xml-wf-decision-request.md §18.6. Appended after GUARDRAILS, never merged into
# it: §18.4a's A/B recipe controls injected wording by restoring this file alone
# in a worktree, and wording that lived in stepio.py would drop out of that
# control silently. The prefix and the placeholder are named once and the rule
# text is built from them, so the extractor can compare against the very string
# this prompt asked for without a second copy drifting from it.
VALUE_LINE_PREFIX = "VALUE:"

VALUE_LINE_PLACEHOLDER = "<the value>"

VALUE_LINE_RULE = f"""\
6. Later steps read this step's result as a single value. Include in rule 4's \
report exactly one line:
{VALUE_LINE_PREFIX} {VALUE_LINE_PLACEHOLDER}
Replace {VALUE_LINE_PLACEHOLDER} with the value alone."""

ASK_PROMPT = """\
Answer the following question based on facts. If it references file paths, \
actually read those files before judging.

Question: {question}"""

DEBUG_PROMPT = """\
You are a debugging agent diagnosing a failed workflow step.
Analyze the failure information below and decide an action:
- RETRY: only if one re-run with a concrete fix instruction is likely to \
succeed. Write the instruction (appended to the original task) in fix_instruction.
- FAIL: if the cause lies in the environment, input data, or workflow design — \
or whenever you are uncertain.

Never fabricate substitute results. Never perform the step's own task.

## Failed step definition
{step_xml}

## Prompt that was sent
{prompt}

## Execution result
exit_code: {exit_code}
{result}

## stderr
{stderr}"""

DEBUG_SCHEMA = """\
{"type":"object","properties":{"action":{"type":"string","enum":["RETRY","FAIL"]},\
"reason":{"type":"string"},"fix_instruction":{"type":"string"}},\
"required":["action","reason"]}"""

# The `decider="llm"` adjudicator (xml-wf-decision-request.md §15.2). Its role
# text is a constant rather than a .claude/agents definition on purpose: the
# escalation clause below is part of the contract, and a role file a user can
# swap is a role file that can drop it -- the one place fail-closed must not be
# editable (§5). adp.diagnose's discover_agents dependency is the deliberate
# counter-example; it also buys a failure mode (role missing -> FAIL) that
# adjudication does not want.
DECIDE_ROLE = """\
You adjudicate a fork raised by a workflow step. You did not do the step's \
work and you must not do it now: rule on the fork only.
You must NOT settle a fork whose consequences are irreversible, outward-facing \
(anything that leaves this machine or reaches a third party), or that changes \
what the workflow is trying to achieve. Escalate those to a human instead. \
Escalate whenever you are uncertain: a human ruling costs one round trip, a \
wrong autonomous ruling propagates downstream."""

# Structured output is forced here and only here. The human-facing answer file
# stays the §13.3 text format -- the caller renders this object into it -- so
# both deciders still land in decision.parse_answer, the single validity gate
# (§13.3, §15.2). Free-text generation would reintroduce the transcription trap
# §12 measured (a model copying a template's parenthetical into the value).
DECIDE_PROMPT = """\
## Decision request from step '{step_id}'

{request}

## Your ruling

Return one of:
- verdict "option" with option set to the number of the listed option you \
choose, and text saying why.
- verdict "none" if no listed option is right; text must say what to do \
instead, since the step re-runs on that text alone.
- verdict "escalate" if the escalation clause applies; text says why it does."""

DECIDE_SCHEMA = """\
{"type":"object","properties":{"verdict":{"type":"string",\
"enum":["option","none","escalate"]},"option":{"type":"integer"},\
"text":{"type":"string"}},"required":["verdict","text"]}"""

# The same adjudication, for an execution facility with no forced structured
# output (the pi backend -- xml-wf-decision-request.md §17.1). The ruling is
# written in the §13.3 answer format itself, so decision.parse_answer stays the
# single validity gate for every decider: schema where one exists, this shape
# where it does not.
#
# Three rules earn their place, all from measurement:
# - the template block carries `<...>` placeholders only, with every condition
#   after it, and states requirements in the positive: an explanation next to a
#   value gets transcribed with the value, and a requirement phrased as
#   permission-to-omit gets read as permission (§12, both measured).
# - "final response" rather than "reply": each execution layer defines where a
#   final response goes, and "reply" collided with a layer's own reply-channel
#   contract once already (§12).
# - nothing above the ruling and no quoting of the request. Prose above a
#   protocol line is measured behaviour (§16's preamble claim exists because a
#   step did it 3 times in 10), and here it would push the first line off the
#   anchor that decides between `option:` and `escalate:`. Quoting is worse
#   than untidy: the reply is classified before it reaches the adjudicator's
#   own parsing, so a quoted request can make the whole response read as a
#   fresh DECISION: request (§17.1).
DECIDE_PROMPT_TEXT = """\
## Decision request from step '{step_id}'

{request}

## Your ruling

Make your final response exactly one of these two shapes and nothing else.

To settle it:
option: <the number of the option you choose, or the bare word none>
<why -- one short paragraph>

To decline it:
escalate: <why the escalation clause applies>

Choose the second shape when the escalation clause applies, and whenever you \
are unsure. Use `option: none` only when no listed option is right: the step \
re-runs on your text alone, so say what to do instead. Start your final \
response with `option:` or `escalate:` -- write nothing above it, and do not \
quote the request back."""

ASK_SCHEMA = """\
{"type":"object","properties":{"answer":{"type":"boolean"},"reason":{"type":"string"}},\
"required":["answer","reason"]}"""

# The re-dispatch judge of run-llm (llmgate.issue_judge): the one delegation
# that decides whether an aborted attempt's work may run again from the start.
# It is fixed -- this text, a fixed model class, tool list, deadline and budget
# -- and worded for no particular skill, because mode-orchestrator delegates
# the same judge under the same contract (its own implementation). Paths and
# rules only: like every run-llm prompt it is assembled by code, so no task
# content passes through the orchestrator. The record's fields are what code
# checks (llmgate.check_judge), and the reply is one line because the reply is
# the one channel back into an orchestrator that never reads task content.
JUDGE_PROMPT = """\
You judge one thing: whether running a piece of delegated work again from \
the start could duplicate an effect of an earlier attempt at it. That attempt \
stopped because {cause}, and it has been stopped for good. Decide nothing \
else, and do none of the work yourself.

## Evidence
You may cite only these files, by line. Read what you need and change none of \
them: their checksums are recorded in {manifest}, and a changed file voids \
your record.
{files}

## How to judge
- Work out from the evidence what the attempt did. Files it wrote or edited \
are stock. Anything that acted outside files -- a command with side effects, \
a request, a job, a message, an agent it started -- is flow.
- Stock alone: a run from the start is safe only if it would rewrite those \
files whole rather than add to them, and nothing else uses them in between.
- Any flow: allow only if a cited line shows that repeating it cannot \
duplicate its effect (it checks an idempotency key, or it only reads). If you \
cannot see the state of an operation, deny.
- Only cited lines are evidence. Your own reasoning, the work's name and its \
mode are not. When the evidence is incomplete or ambiguous, deny.
{deadline_clause}
## Record
Write this record to {record}, and write nothing to any other file:

verdict: <allow or deny>
method: <restart or none>
{next_timeout_line}evidence:
- <file path>#L<first>-L<last>: <what those lines show>
limits: <what you could not check, or none>
{sentinel}

Replace each <...> with the value alone. method is restart only with allow, \
and means running the work again from the start; adopting the attempt's \
result or resuming it from a saved state are not choices here, so when a run \
from the start is not safe the verdict is deny. Give one evidence line per \
cited range. Copy the last line exactly as it stands.

## Reply
Your reply is exactly one line: `allow {record}` or `deny {record}`. Put \
nothing else in it."""

# Added to JUDGE_PROMPT when the attempt was stopped at its deadline: a restart
# with the same deadline would only hit it again (llmgate.check_judge).
JUDGE_DEADLINE_CLAUSE = """\
- The attempt was stopped at its deadline of {d_prev} seconds, which began at \
{t0}. A run with the same deadline would only hit it again. Allow only if you \
also give a longer one, next-timeout greater than {d_prev}, and cite at least \
one transcript line stamped between {t0} and {deadline} that shows the \
attempt was still making progress.
"""

JUDGE_NEXT_TIMEOUT_LINE = "next-timeout: <seconds>\n"
