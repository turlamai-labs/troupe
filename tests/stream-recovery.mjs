// Structural + fixture guard for the chat stream recovery.
//
// When the browser SSE connection closes before a final frame (a silent
// engine, a proxy dropping an idle connection), the page must not end the
// thread: it keeps polling /api/history until the conversation's last entry
// is a final one (agent reply, error, or aborted), then re-renders.
//
// This runs against public/app.js source (no DOM dependency): it checks the
// wiring is present and evaluates the final-entry predicate over fixtures.
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, resolve } from "node:path";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const app = readFileSync(resolve(root, "public", "app.js"), "utf8");

const failures = [];
const fail = (msg) => failures.push(msg);

function braceBody(src, startIndex) {
  const open = src.indexOf("{", startIndex);
  let depth = 0;
  for (let i = open; i < src.length; i++) {
    if (src[i] === "{") depth++;
    else if (src[i] === "}") { depth--; if (depth === 0) return src.slice(open, i + 1); }
  }
  throw new Error("unbalanced braces");
}

// ---- wiring guards ---------------------------------------------------------------------

if (!app.includes("function historyTurnFinal(")) fail("historyTurnFinal predicate is not defined");
if (!app.includes("function recoverFromEarlyStream(")) fail("recoverFromEarlyStream polling is not defined");
if (!app.includes("/api/history")) fail("recovery does not poll /api/history");
if (!app.includes("10000")) fail("recovery does not poll every 10 s");
if (!app.includes("recoverFromEarlyStream(c)")) fail("early stream drop does not start recovery");
if (!app.includes("'aborted'")) fail("aborted entry is not recognized");

// The aborted history entry is mapped into a thread item and rendered.
if (!/fromEvent[\s\S]*?'aborted'/.test(app)) fail("fromEvent does not map the aborted entry");
if (!/it\.type === 'aborted'/.test(app)) fail("thread renderer has no aborted branch");

// ---- predicate fixtures ---------------------------------------------------------------

const idx = app.indexOf("function historyTurnFinal(");
if (idx >= 0) {
  const body = braceBody(app, idx);
  const historyTurnFinal = new Function("events", body);
  // A final agent reply, error, or aborted entry ends the turn.
  if (!historyTurnFinal([{ type: "user" }, { type: "agent" }])) fail("agent reply should count as final");
  if (!historyTurnFinal([{ type: "error" }])) fail("error entry should count as final");
  if (!historyTurnFinal([{ type: "aborted" }])) fail("aborted entry should count as final");
  // A question or a partial chunk does not end the turn.
  if (historyTurnFinal([{ type: "user" }, { type: "question" }])) fail("question should not count as final");
  if (historyTurnFinal([])) fail("empty history should not count as final");
}

if (failures.length) {
  console.error(failures.join("\n"));
  process.exit(1);
}
console.log("stream recovery OK: early stream drop polls history until agent/error/aborted");
