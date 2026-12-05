#!/usr/bin/env node
// split_model_flag.js -- assigns the values of an orchestrator `--model=`
// flag to the three efforts by position.
//
//   node split_model_flag.js --value <text after "--model=">
//
// One value fills ultra, pro and basic alike. Three values are read in the
// order ultra,pro,basic; a zero-length slot is null (that effort has no
// flag request and falls to the lower sources). Two values, four or more,
// and no value at all are refused. A slot is returned exactly as written:
// this script does not read a model name or a `:level` suffix and does not
// resolve anything.
//
// stdout: {"ultra":<text|null>,"pro":<text|null>,"basic":<text|null>}
// Exit 0 printed the object. Exit 1 the value is not an accepted shape (the
// run is blocked before plan approval). Exit 64 the command line is wrong and
// nothing was evaluated. Exit 70 internal.
//
// Needs node.

"use strict";

const { Refusal, UsageError, parseArguments, requireFlag, runCli } = require("./gate_util");

const SCRIPT = "split_model_flag";

const USAGE = [`usage: node ${SCRIPT}.js --value <text after "--model=">`];

function split(value) {
  const slots = value.split(",");
  if (slots.every((slot) => slot === "")) {
    throw new Refusal("--model carries no value");
  }
  if (slots.length === 1) {
    return { ultra: slots[0], pro: slots[0], basic: slots[0] };
  }
  if (slots.length !== 3) {
    throw new Refusal(`--model takes one value or three (ultra,pro,basic); got ${slots.length}`);
  }
  const orNull = (slot) => (slot === "" ? null : slot);
  return {
    ultra: orNull(slots[0]),
    pro: orNull(slots[1]),
    basic: orNull(slots[2]),
  };
}

runCli(SCRIPT, USAGE, function main(args) {
  const { flags, positional } = parseArguments(args, ["value"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  if (flags.value === undefined) requireFlag(flags, "value");
  process.stdout.write(`${JSON.stringify(split(flags.value))}\n`);
  return 0;
});
