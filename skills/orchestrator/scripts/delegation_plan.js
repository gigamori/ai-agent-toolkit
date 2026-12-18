// delegation_plan.js -- the one entry to the run operations the orchestrator's
// code owns. Every operation reads and writes <run dir>/ledger.jsonl and
// nothing else decides a plan's state.
//
//   node delegation_plan.js init --run <run dir> --input <init input.json>
//   node delegation_plan.js approve --run <run dir> --plan <id> --hash <plan hash>
//        --kind <user-plan|auto-invocation> --evidence <the approving message>
//   node delegation_plan.js next --run <run dir>
//   node delegation_plan.js record --run <run dir> --input <record.json>
//   node delegation_plan.js report --run <run dir>
//   node delegation_plan.js audit --run <run dir> [--calls <calls.json>]
//   node delegation_plan.js next-steps --run <run dir>
//   node delegation_plan.js settle --run <run dir>
//
// init fixes a plan, with the host, the agent, each turn's model binding and
// deadline, in a new run's ledger and prints its table; approve records
// the one start of a presented plan; next derives the next action from the
// ledger and, for a dispatch, reserves the turns and returns the native call
// arguments; record appends what the parent observed; report prints the state
// the ledger replays to; audit replays a ledger and reports every record the
// plan did not allow at its time, and, given the calls the host showed, every
// call that is not the one the plan derives. For a run of a taskflow task's
// Next Steps that ended or stopped, next-steps prints the section's body
// without the items the run and the runs it continues finished, and settle,
// once the task file holds those items, records in each of those runs that
// its work is back in the task, so a later plan of the task no longer lists
// it as the same todolist.
//
// This script never launches a model, a CLI or an agent.
//
// Exit 0 prints one OK line. Exit 1 prints one line `delegation_plan: <reason>`
// (stderr): the input could not be read or the request is not allowed; for
// audit it instead prints VIOLATION lines (stdout): the ledger was read and
// holds a record the plan did not allow. Exit 64 usage: the command line or a file written for the
// call is wrong and nothing was done. Exit 70 internal.
//
// Needs node.

"use strict";

const { UsageError, runCli } = require("./gate_util");

const SCRIPT = "delegation_plan";

const USAGE = [
  `usage: node ${SCRIPT}.js init --run <run dir> --input <init input.json>`,
  `       node ${SCRIPT}.js approve --run <run dir> --plan <id> --hash <plan hash> --kind <user-plan|auto-invocation> --evidence <the approving message>`,
  `       node ${SCRIPT}.js next --run <run dir>`,
  `       node ${SCRIPT}.js record --run <run dir> --input <record.json>`,
  `       node ${SCRIPT}.js report --run <run dir>`,
  `       node ${SCRIPT}.js audit --run <run dir> [--calls <calls.json>]`,
  `       node ${SCRIPT}.js next-steps --run <run dir>`,
  `       node ${SCRIPT}.js settle --run <run dir>`,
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
  throw new UsageError(`unknown operation: ${operation}`);
});
