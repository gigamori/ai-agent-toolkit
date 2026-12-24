// read_tools.js -- the tools a read-only child (step design, reader) may have
// held, and the verdict on the tools its own record shows. A pure helper: it
// reads no file.
//
// On Claude Code the server-side `advisor` the host adds whatever the agent's
// allowlist says is allowed, as is `SubagentHandback`, the host's tool for
// handing a child's report back to its caller: neither runs, delegates or
// writes anything on this machine.
//
// Node's standard library only.

"use strict";

const READ_TOOLS = {
  pi: ["read", "grep", "find"],
  cc: ["Read", "Grep", "Glob", "advisor", "SubagentHandback"],
};

// { ok: true }, or { ok: false, unreadable, reason }: `tools` is the list of
// tool names the child's record shows, or null when the record shows none.
function toolVerdict(harness, tools) {
  const allowed = READ_TOOLS[harness];
  if (allowed === undefined) throw new TypeError(`unknown harness: ${harness}`);
  if (tools === null) return { ok: false, unreadable: true, reason: "the child's record shows no list of its tools" };
  const extra = tools.filter((name) => !allowed.includes(name));
  if (extra.length > 0) return { ok: false, unreadable: false, reason: `the child held tools other than read tools (${extra.join(", ")})` };
  return { ok: true };
}

module.exports = { READ_TOOLS, toolVerdict };
