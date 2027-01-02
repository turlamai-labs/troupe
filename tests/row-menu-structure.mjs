// Structural guard for the sidebar row "more" controls.
//
// The row container must not be a <button> that nests another actionable
// inside it (invalid interactive content); the trailing "more" must be a
// real <button>, and its click listener must be attached to that same button
// before it is appended to the row. The agent row's more opens the agent
// actions menu; the conversation row's more opens the conversation menu.
//
// This runs against public/app.js source (no DOM dependency): it tracks the
// elements the renderer creates and how they are wired, then fails on any
// button-in-button nesting or on a listener attached to the wrong element.
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, resolve } from "node:path";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const app = readFileSync(resolve(root, "public", "app.js"), "utf8");

const failures = [];
const fail = (msg) => failures.push(msg);

// Extract a function body by brace matching, starting at `startIndex`.
function braceBody(src, startIndex) {
  const open = src.indexOf("{", startIndex);
  let depth = 0;
  for (let i = open; i < src.length; i++) {
    if (src[i] === "{") depth++;
    else if (src[i] === "}") { depth--; if (depth === 0) return src.slice(open, i + 1); }
  }
  throw new Error("unbalanced braces");
}

// Track `var name = h('tag', 'cls')` element creations in a block.
function trackElements(block) {
  const vars = {};
  const re = /var\s+(\w+)\s*=\s*h\(\s*'([^']+)'\s*,\s*'([^']+)'\s*\)/g;
  let m;
  while ((m = re.exec(block))) vars[m[1]] = { tag: m[2], cls: m[3] };
  return vars;
}

// Flag any button appended into another button.
function checkNoNestedButton(block, vars, where) {
  const re = /(\w+)\.appendChild\((\w+)\)/g;
  let m;
  while ((m = re.exec(block))) {
    const parent = vars[m[1]], child = vars[m[2]];
    if (parent && child && parent.tag === "button" && child.tag === "button") {
      fail(`${where}: nested <button> inside <button> (${m[2]} in ${m[1]})`);
    }
  }
}

function rowBlock(label, marker) {
  const idx = app.indexOf(marker);
  if (idx < 0) { fail(`${label}: marker not found: ${marker}`); return null; }
  return braceBody(app, idx);
}

// ---- agent sidebar row ----------------------------------------------------------------
const agentBlock = rowBlock("agent row", "agents.forEach(function (a) {");
if (agentBlock) {
  const vars = trackElements(agentBlock);
  const row = Object.values(vars).find((v) => v.cls === "side-agent");
  const more = Object.entries(vars).find(([, v]) => v.cls === "more");
  if (!row) fail("agent row: no element with class side-agent");
  if (row && row.tag === "button") fail("agent row: container is a <button>; actionable more must not nest in it");
  if (!more) fail("agent row: no .more element");
  if (more && more[1].tag !== "button") fail("agent row: .more must be a real <button>");
  if (more) {
    const [moreName] = more;
    const listenerRe = new RegExp(`${moreName}\\.addEventListener\\('click'`);
    if (!listenerRe.test(agentBlock)) fail("agent row: click listener is not attached to the .more button");
    if (!agentBlock.includes("openAgentMenu(a)")) fail("agent row: .more must open the agent actions menu (openAgentMenu)");
    const appendRe = new RegExp(`row\\.appendChild\\(${moreName}\\)`);
    if (!appendRe.test(agentBlock)) fail("agent row: the .more button is not the element appended to the row");
  }
  checkNoNestedButton(agentBlock, vars, "agent row");
}

// ---- conversation sidebar row ---------------------------------------------------------
const convBlock = rowBlock("conversation row", "!c.archived && !/^new-/.test(c.id); }).forEach(function (c) {");
if (convBlock) {
  const vars = trackElements(convBlock);
  const row = Object.values(vars).find((v) => v.cls === "conv");
  const more = Object.entries(vars).find(([, v]) => v.cls === "more");
  if (!row) fail("conversation row: no element with class conv");
  if (row && row.tag === "button") fail("conversation row: container is a <button>; actionable more must not nest in it");
  if (!more) fail("conversation row: no .more element");
  if (more && more[1].tag !== "button") fail("conversation row: .more must be a real <button>");
  if (more) {
    const [moreName] = more;
    const listenerRe = new RegExp(`${moreName}\\.addEventListener\\('click'`);
    if (!listenerRe.test(convBlock)) fail("conversation row: click listener is not attached to the .more button");
    if (!convBlock.includes("openChatMenu(c")) fail("conversation row: .more must open the conversation menu (openChatMenu)");
  }
  checkNoNestedButton(convBlock, vars, "conversation row");
}

// ---- whole renderRecent: no button-in-button anywhere in the sidebar rows ------------
const recentBlock = rowBlock("renderRecent", "function renderRecent()");
if (recentBlock) {
  const vars = trackElements(recentBlock);
  checkNoNestedButton(recentBlock, vars, "renderRecent");
}

if (failures.length) {
  console.error(failures.join("\n"));
  process.exit(1);
}
console.log("row-menu structure OK: rows are non-button containers, .more is a real button, no nested button");
