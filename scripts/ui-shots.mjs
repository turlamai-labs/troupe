#!/usr/bin/env node
// Screenshots of the page from a headless Chromium (Edge or Chrome),
// driven over the DevTools protocol with nothing but Node itself. One
// run takes a URL, a viewport, a theme and a list of steps; every step
// is page JavaScript followed by an optional screenshot.
//
//   node scripts/ui-shots.mjs --url "http://127.0.0.1:8080/?glaze-token=…" \
//     --out /tmp/shots --width 1280 --height 820 --theme dark \
//     --cookie "troupe_session=…" --steps steps.json
//
// steps.json: [{"name": "chat", "js": "show('chat', {chat: 'c1'})",
//               "wait": 300, "shot": true}, …]
// `js` runs in the page; `shot` saves <out>/<name>.png. The browser
// binary is found from --browser, else Edge, else Chrome, else the
// CHROME path on Windows.
import { spawn } from "node:child_process";
import { mkdirSync, readFileSync, existsSync } from "node:fs";
import { resolve } from "node:path";
import { tmpdir } from "node:os";

const args = Object.fromEntries(process.argv.slice(2).reduce((acc, a, i, arr) => {
  if (a.startsWith("--")) acc.push([a.slice(2), arr[i + 1] && !arr[i + 1].startsWith("--") ? arr[i + 1] : "true"]);
  return acc;
}, []));

function findBrowser() {
  if (args.browser) return args.browser;
  const candidates = [
    "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe",
    "C:/Program Files/Microsoft/Edge/Application/msedge.exe",
    "C:/Program Files/Google/Chrome/Application/chrome.exe",
  ];
  return candidates.find((p) => existsSync(p)) || "chromium";
}

const port = 9300 + Math.floor(Math.random() * 500);
const profile = resolve(tmpdir(), `ui-shots-${port}`);
const browser = spawn(findBrowser(), [
  "--headless=new", "--disable-gpu", "--hide-scrollbars", "--no-first-run",
  "--ignore-certificate-errors", `--remote-debugging-port=${port}`,
  `--user-data-dir=${profile}`, "about:blank",
], { stdio: "ignore" });

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function endpoint() {
  for (let i = 0; i < 50; i++) {
    try {
      const r = await fetch(`http://127.0.0.1:${port}/json/version`);
      if (r.ok) return (await r.json()).webSocketDebuggerUrl;
    } catch {}
    await sleep(200);
  }
  throw new Error("browser did not start");
}

const ws = new WebSocket(await endpoint());
await new Promise((r) => (ws.onopen = r));
let id = 0; const pending = new Map();
ws.onmessage = (m) => { const d = JSON.parse(m.data); if (d.id && pending.has(d.id)) { pending.get(d.id)(d); pending.delete(d.id); } };
const send = (method, params = {}) => new Promise((r) => { const i = ++id; pending.set(i, r); ws.send(JSON.stringify({ id: i, method, params })); });
const evaluate = async (expression) => {
  const r = await send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
  if (r.result?.exceptionDetails) throw new Error(JSON.stringify(r.result.exceptionDetails));
  return r.result?.result?.value;
};

const width = Number(args.width || 1280), height = Number(args.height || 820);
const out = resolve(args.out || "shots");
mkdirSync(out, { recursive: true });
const target = (await send("Target.getTargets")).result.targetInfos.find((t) => t.type === "page");
const sessionId = (await send("Target.attachToTarget", { targetId: target.targetId, flatten: true })).result.sessionId;
// Route every send through the page session.
const sendP = (method, params = {}) => new Promise((r) => { const i = ++id; pending.set(i, r); ws.send(JSON.stringify({ id: i, sessionId, method, params })); });
const evaluateP = async (expression) => {
  const r = await sendP("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
  if (r.result?.exceptionDetails) throw new Error(JSON.stringify(r.result.exceptionDetails));
  return r.result?.result?.value;
};
await sendP("Page.enable");
await sendP("Network.enable");
await sendP("Emulation.setDeviceMetricsOverride", { width, height, deviceScaleFactor: Number(args.scale || 2), mobile: width < 700 });
if (args.theme) await sendP("Emulation.setEmulatedMedia", { features: [{ name: "prefers-color-scheme", value: args.theme }] });
if (args.lang) await sendP("Emulation.setLocaleOverride", { locale: args.lang });
await sendP("Page.navigate", { url: args.url });
await sleep(Number(args.settle || 2500));
for (const [k, v] of Object.entries({ ...(args.cookies ? Object.fromEntries(args.cookies.split(";").map((c) => c.split("="))) : {}) })) {
  await sendP("Network.setCookie", { name: k.trim(), value: v.trim(), url: args.url });
}
if (args.cookies) { await sendP("Page.reload"); await sleep(Number(args.settle || 2500)); }
if (args.theme) await evaluateP(`document.documentElement.setAttribute('data-theme', '${args.theme}'); localStorage.setItem('troupe-proto-theme', '${args.theme}'); 1`);
const steps = args.steps ? JSON.parse(readFileSync(args.steps, "utf8")) : [];
const report = [];
for (const step of steps) {
  if (step.js) {
    try { step.result = await evaluateP(step.js); } catch (e) { step.error = String(e); }
  }
  if (step.wait) await sleep(step.wait);
  if (step.shot) {
    const r = await sendP("Page.captureScreenshot", { format: "png" });
    const file = resolve(out, `${step.name}.png`);
    const { writeFileSync } = await import("node:fs");
    writeFileSync(file, Buffer.from(r.result.data, "base64"));
    step.file = file;
  }
  report.push(step);
}
console.log(JSON.stringify(report, null, 1));
ws.close(); browser.kill();
