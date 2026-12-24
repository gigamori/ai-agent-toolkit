// delegation_plan.js -- the one entry to the run operations the orchestrator's
// code owns. Every operation reads and writes <run dir>/ledger.jsonl and
// nothing else decides a plan's state.
//
//   node delegation_plan.js init --run <run dir> --input <init input.json>
//   node delegation_plan.js approve --run <run dir> --plan <id> --hash <plan hash>
//        --kind <user-plan|auto-invocation|continue-request>
//        [--until <step>] [--release-gates[=<keys>]]
//        (user-plan reads the user's words from <run dir>/approval.md)
//   node delegation_plan.js next --run <run dir>
//   node delegation_plan.js record --run <run dir> --input <record.json>
//   node delegation_plan.js report --run <run dir>
//   node delegation_plan.js audit --run <run dir> [--calls <calls.json>]
//   node delegation_plan.js next-steps --run <run dir>
//   node delegation_plan.js settle --run <run dir>
//   node delegation_plan.js resume --ws <ws> (--path <path> | --run <run dir>
//        | --sid <sid> --project <name> [--pick <run dir>|new]) [--flag <token>]...
//   node delegation_plan.js rebind --run <run dir> --input <rebind input.json>
//
// init fixes a plan, with the host, the agent, each turn's model binding and
// deadline, in a new run's ledger and prints its table; approve records
// the one start of a presented plan; next derives the next action from the
// ledger and, for a dispatch, reserves the turns and returns the native call
// arguments; record appends facts in order and normally returns the next
// action (a decision leaves the parent to act first); report prints the state
// the ledger replays to; audit replays a ledger and reports every record the
// plan did not allow at its time, and, given the calls the host showed, every
// call that is not the one the plan derives. For a run of a taskflow task's
// Next Steps that ended or stopped, next-steps prints the section's body
// without the items the run and the runs it continues finished, and settle,
// once the task file holds those items, records in each of those runs that
// its work is back in the task, so a later plan of the task no longer lists
// it as the same todolist. resume reads what a named run, a run's record file
// or a taskflow project's tasks stand at and prints the one action the parent
// takes (start, present, new, next, continue, writeback, rebind, over,
// needs-human, choose, document); only taking a run over for this session
// writes, and only once one run is chosen. rebind binds the run's remaining
// turns to this host.
//
// This script never launches a model, a CLI or an agent.
//
// Exit 0 prints OK lines. Exit 1 prints one line `delegation_plan: <reason>`
// (stderr): the input could not be read or the request is not allowed; for
// audit it instead prints VIOLATION lines (stdout): the ledger was read and
// holds a record the plan did not allow. Exit 64 usage: the command line or a file written for the
// call is wrong. A record batch keeps its accepted prefix. Exit 70 internal.
//
// Needs node.

"use strict";

const { UsageError, runCli } = require("./gate_util");

const SCRIPT = "delegation_plan";

const USAGE = [
  `usage: node ${SCRIPT}.js init --run <run dir> --input <init input.json>`,
  `       node ${SCRIPT}.js approve --run <run dir> --plan <id> --hash <plan hash> --kind <user-plan|auto-invocation|continue-request> [--until <step>] [--release-gates[=<keys>]]`,
  `       node ${SCRIPT}.js next --run <run dir>`,
  `       node ${SCRIPT}.js record --run <run dir> --input <record.json>`,
  `       node ${SCRIPT}.js report --run <run dir>`,
  `       node ${SCRIPT}.js audit --run <run dir> [--calls <calls.json>]`,
  `       node ${SCRIPT}.js next-steps --run <run dir>`,
  `       node ${SCRIPT}.js settle --run <run dir>`,
  `       node ${SCRIPT}.js resume --ws <ws> (--path <path> | --run <run dir> | --sid <sid> --project <name> [--pick <run dir>|new]) [--flag <token>]...`,
  `       node ${SCRIPT}.js rebind --run <run dir> --input <rebind input.json>`,
];

if (require.main === module) runCli(SCRIPT, USAGE, function main(args) {
  const operation = args[0];
  const rest = args.slice(1);
  if (operation === "init") return require("./plan_ops").opInit(rest);
  if (operation === "approve") return require("./plan_ops").opApprove(rest);
  if (operation === "next") return require("./exec_ops").opNext(rest);
  if (operation === "record") return require("./exec_ops").opRecord(rest);
  if (operation === "report") return require("./exec_ops").opReport(rest);
  if (operation === "audit") return require("./audit_ops").opAudit(rest);
  if (operation === "next-steps") return require("./writeback_ops").opNextSteps(rest);
  if (operation === "settle") return require("./writeback_ops").opSettle(rest);
  if (operation === "resume") return require("./resume_ops").opResume(rest);
  if (operation === "rebind") return require("./rebind_ops").opRebind(rest);
  throw new UsageError(`unknown operation: ${operation}`);
});
