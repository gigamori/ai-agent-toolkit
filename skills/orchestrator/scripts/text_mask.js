"use strict";

// Closed inline code spans and closed code fences, each character but a line
// break replaced with \0, so a token quoted in them reads as a mention and
// line numbers stay where they were.

const mask = (value) => value.replace(/[^\n]/g, "\0");

function maskSpans(value) {
  const ticks = [...value.matchAll(/`+/g)];
  const next = new Map();
  const close = [];
  for (let i = ticks.length - 1; i >= 0; --i) {
    const width = ticks[i][0].length;
    close[i] = next.get(width);
    next.set(width, i);
  }
  let from = 0;
  const parts = [];
  for (let i = 0; i < ticks.length; ++i) {
    const start = ticks[i].index;
    let previous = start;
    while (previous > 0 && value[previous - 1] === "\\") --previous;
    if ((start - previous) % 2 || close[i] === undefined) continue;
    i = close[i];
    const end = ticks[i].index + ticks[i][0].length;
    parts.push(value.slice(from, start), mask(value.slice(start, end)));
    from = end;
  }
  return parts.join("") + value.slice(from);
}

function maskCode(value) {
  const lines = value.split("\n");
  let paragraph = 0;
  function flush(end) {
    const masked = maskSpans(lines.slice(paragraph, end).join("\n")).split("\n");
    for (let j = paragraph; j < end; ++j) lines[j] = masked[j - paragraph];
  }
  for (let i = 0; i < lines.length; ++i) {
    const open = /^ {0,3}(`{3,}(?!`)[^`]*|~{3,}.*)$/.exec(lines[i]);
    if (open) {
      flush(i);
      const fence = /^(`+|~+)/.exec(open[1])[0];
      const close = new RegExp(`^ {0,3}${fence[0]}{${fence.length},}[ \\t]*$`);
      let j = i + 1;
      while (j < lines.length && !close.test(lines[j])) ++j;
      if (j === lines.length) return lines.join("\n"); // Unclosed: not a quotation.
      for (; i <= j; ++i) lines[i] = mask(lines[i]);
      paragraph = i;
      --i;
    } else if (!lines[i].trim()) {
      flush(i);
      paragraph = i + 1;
    }
  }
  flush(lines.length);
  return lines.join("\n");
}

module.exports = { maskCode };
