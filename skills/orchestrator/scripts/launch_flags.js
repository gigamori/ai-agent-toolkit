"use strict";

const { maskCode } = require("./text_mask");

class FlagProblem extends Error {}
class TokenProblem extends Error {}

const AUTO_REPLANS = 2;
const PLAN_NAMES = ["--auto", "--replans", "--decider"];
const START_NAMES = ["--until", "--release-gates"];
const WHOLE = /^[0-9]+$/;
const STEP = /^[1-9][0-9]*$/;
const TURN_KEY = /^[0-9]{2,}$/;
const NAME_LIST = `plan flags ${PLAN_NAMES.join(", ")}; start flags ${START_NAMES.join(", ")}`;
const FLAG_WORD = /^--/;
const TAG_WORD = /^[A-Za-z][A-Za-z0-9_-]+:\S*$/;
const SKILL_WORD = /^[/$][A-Za-z0-9_][A-Za-z0-9_:.-]*$/;
const PLAN_SAID = /(?<![A-Za-z0-9_-])--(?:auto|replans|decider)(?![A-Za-z0-9_-])(?:=[^\s`]*)?/g;

function count(value, token) {
  const number = Number(value);
  if (!Number.isSafeInteger(number)) throw new FlagProblem(`${token}: the number is too large to count`);
  return number;
}

function parseToken(token) {
  if (typeof token !== "string" || token === "") throw new TokenProblem("a token is the launch's text, word for word");
  const at = token.indexOf("=");
  const name = at === -1 ? token : token.slice(0, at);
  const value = at === -1 ? null : token.slice(at + 1);
  if (name === "--auto") {
    if (value === null) return { family: "auto", token, start: "automatic", auto: AUTO_REPLANS };
    if (!WHOLE.test(value)) throw new FlagProblem(`${token}: N must be a whole number`);
    return { family: "auto", token, start: "automatic", auto: count(value, token) };
  }
  if (name === "--replans") {
    if (value === null) throw new FlagProblem("--replans needs =N");
    if (!WHOLE.test(value)) throw new FlagProblem(`${token}: N must be a whole number`);
    return { family: "auto", token, start: "presented", auto: count(value, token) };
  }
  if (name === "--decider") {
    if (value === null) throw new FlagProblem("--decider needs =human or =llm");
    if (value !== "human" && value !== "llm") throw new FlagProblem(`${token}: the decider is human or llm`);
    return { family: "decider", token, decider: value };
  }
  if (name === "--until") {
    if (value === null) throw new FlagProblem("--until needs =<step number>");
    if (!STEP.test(value)) throw new FlagProblem(`${token}: a step number is a whole number from 1`);
    return { family: "until", token, until: count(value, token) };
  }
  if (name === "--release-gates") {
    if (value === null) return { family: "release", token, release: "all" };
    const keys = value.split(",");
    if (keys.some((key) => !TURN_KEY.test(key))) throw new FlagProblem(`${token}: name turn keys of two or more digits, separated by commas`);
    return { family: "release", token, release: keys };
  }
  throw new TokenProblem(`${token} is no flag init takes (${NAME_LIST})`);
}

function families(tokens, allowed) {
  const found = new Map();
  for (const token of tokens) {
    const parsed = parseToken(token);
    if (!allowed.includes(parsed.family)) throw new TokenProblem(`${token} cannot be given here`);
    const earlier = found.get(parsed.family);
    if (earlier !== undefined) {
      const name = (entry) => entry.token.split("=")[0];
      if (parsed.family === "auto" && name(earlier) !== name(parsed)) throw new FlagProblem("--auto and --replans cannot be given together");
      throw new FlagProblem(`${name(parsed)} is given twice`);
    }
    found.set(parsed.family, parsed);
  }
  return found;
}

function partition(tokens) {
  const plan = [];
  const start = [];
  const other = [];
  for (const token of tokens) {
    let parsed = null;
    try {
      parsed = parseToken(token);
    } catch {
      parsed = null;
    }
    if (parsed === null) other.push(token);
    else if (parsed.family === "until" || parsed.family === "release") start.push(token);
    else plan.push(token);
  }
  return { plan, start, other };
}

function startScope(tokens) {
  const found = families(tokens, ["until", "release"]);
  const until = found.get("until");
  const release = found.get("release");
  return {
    until: until === undefined ? null : until.until,
    release: release === undefined ? null : release.release,
    tokens: tokens.slice(),
  };
}

function launchFlags(tokens, inherited = [], isTask = false) {
  const own = families(tokens, ["auto", "decider", "until", "release"]);
  const carried = families(inherited, ["auto", "decider"]);
  const pick = (family) => {
    if (own.has(family)) return { entry: own.get(family), origin: "request" };
    if (carried.has(family)) return { entry: carried.get(family), origin: "carried" };
    return { entry: null, origin: "default" };
  };
  const replans = pick("auto");
  const decider = pick("decider");
  let auto = 0;
  let start = "presented";
  let origin = replans.origin;
  if (replans.entry !== null) {
    auto = replans.entry.auto;
    start = replans.entry.start;
  } else if (isTask) {
    auto = AUTO_REPLANS;
    origin = "task";
  }
  const tokensOf = (entry) => (entry === null ? null : entry.token);
  const flags = [tokensOf(replans.entry), tokensOf(decider.entry)].filter((token) => token !== null);
  return {
    flags,
    start,
    auto,
    decider: decider.entry === null ? "human" : decider.entry.decider,
    origin: { auto: origin, decider: decider.origin },
    tokens: { auto: tokensOf(replans.entry), decider: tokensOf(decider.entry) },
    scope: startScope(tokens.filter((token) => ["until", "release"].includes(parseToken(token).family))),
  };
}

function hasToken(text, token) {
  let at = text.indexOf(token);
  while (at !== -1) {
    const before = at === 0 ? "" : text[at - 1];
    const after = text[at + token.length] ?? "";
    const next = text[at + token.length + 1] ?? "";
    const clearBefore = !/[A-Za-z0-9_-]/.test(before);
    const clearAfter = !/[A-Za-z0-9_=-]/.test(after) && !(after === "," && /[0-9]/.test(next));
    if (clearBefore && clearAfter) return true;
    at = text.indexOf(token, at + 1);
  }
  return false;
}

// The plan tokens of a message that starts a run. `tokens`: the ones among
// its leading tokens, the words before its path or text (flags, `name:value`
// tags, skill invocations). `outside`: a bare plan token anywhere after them.
// Closed code spans and fences are mentions and are not read.
function planTokensSaid(text) {
  const masked = maskCode(String(text).replace(/\r\n?|[\u2028\u2029]/g, "\n"));
  const head = [];
  let end = 0;
  for (const match of masked.matchAll(/\S+/g)) {
    const word = match[0];
    if (!FLAG_WORD.test(word) && !TAG_WORD.test(word) && !SKILL_WORD.test(word)) break;
    head.push(word);
    end = match.index + word.length;
  }
  const tokens = head.filter((word) => PLAN_NAMES.includes(word.split("=")[0]));
  families(tokens, ["auto", "decider"]);
  const outside = [...masked.slice(end).matchAll(PLAN_SAID)].map((match) => match[0]);
  return { tokens, outside };
}

const outsideMessage = (file, token) => `${file} holds ${token} outside its leading tokens`;

// The run's settings as `approve` and `report` show them: each family's own
// token with the file it came from, or `as planned`.
function settingsLine(found, file, used = null) {
  const said = (family) => (found.origin[family] === "request" ? `${found.tokens[family]} from ${file}` : "as planned");
  return `Settings: re-plans ${found.auto}${used === null ? "" : `, ${used} used`} (${said("auto")}); decider ${found.decider} (${said("decider")})`;
}

function untilSaid(text) {
  return [...text.matchAll(/(?<![A-Za-z0-9_-])--until[= ]([0-9]+)(?![A-Za-z0-9_-])/g)].map((match) => Number(match[1]));
}

module.exports = { FlagProblem, TokenProblem, partition, startScope, launchFlags, hasToken, untilSaid, planTokensSaid, outsideMessage, settingsLine };
