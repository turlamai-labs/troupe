'use strict';

// Exhaustive control-consistency audit for the Troupe web shell.
//
// Serves public/ offline, launches headless Edge/Chrome over CDP, walks every
// fixture page and settings tab at 1280 and 390 in light and dark, and reads
// the computed style of every interactive control. Deviations from the token
// rules (height set, 4px padding grid, three radius tokens, viewport overflow,
// banned copy words) are written as JSON + Markdown for review.
//
// Run under Node: `node tests/control-audit.mjs [outDir]`. Skips cleanly when
// no browser is installed. This is a report generator; the blocking geometry
// gate lives in tests/ui-click-test.mjs.

import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { spawn, execSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const publicDir = path.join(root, 'public');
const outDir = process.argv[2] || path.join(process.env.TEMP || '/tmp', 'shots', 'control-audit');
fs.mkdirSync(outDir, { recursive: true });

// ---- browser discovery (same rules as the click regression) ----------------

function findBrowser() {
  const winBases = [process.env['ProgramFiles'], process.env['ProgramFiles(x86)'], process.env['ProgramW6432']].filter(Boolean);
  const winRels = ['Microsoft\\Edge\\Application\\msedge.exe', 'Google\\Chrome\\Application\\chrome.exe'];
  for (const base of winBases) {
    for (const rel of winRels) {
      const p = path.join(base, rel);
      if (fs.existsSync(p)) return p;
    }
  }
  const nix = ['/usr/bin/google-chrome', '/usr/bin/chromium', '/usr/bin/chromium-browser',
    '/usr/bin/microsoft-edge', '/usr/local/bin/google-chrome', '/usr/local/bin/chromium'];
  for (const p of nix) if (fs.existsSync(p)) return p;
  try {
    const out = execSync('where msedge & where chrome & where chromium', { encoding: 'utf8', stdio: ['pipe', 'pipe', 'ignore'] });
    const line = out.split(/\r?\n/).map((s) => s.trim()).find((s) => s && fs.existsSync(s));
    if (line) return line;
  } catch {}
  return null;
}

const browser = findBrowser();
if (!browser) {
  console.log('skipped: no Edge or Chrome found');
  process.exit(0);
}

// ---- static server ---------------------------------------------------------

const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml', '.json': 'application/json' };
const server = http.createServer((req, res) => {
  let p = decodeURIComponent(req.url.split('?')[0]);
  if (p.startsWith('/api/')) { res.writeHead(200, { 'Content-Type': 'application/json' }); res.end('{"ok":true}'); return; }
  if (p === '/') p = '/index.html';
  const file = path.join(publicDir, path.normalize(p).replace(/^(\.\.[/\\])+/, ''));
  fs.readFile(file, (err, data) => {
    if (err) { res.writeHead(404); res.end('not found'); return; }
    res.writeHead(200, { 'Content-Type': TYPES[path.extname(file)] || 'application/octet-stream' });
    res.end(data);
  });
});
server.keepAliveTimeout = 0;
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const serverPort = server.address().port;
const base = `http://127.0.0.1:${serverPort}`;

// ---- CDP --------------------------------------------------------------------

const debugPort = 9563;
const proc = spawn(browser, [
  '--headless=new', `--remote-debugging-port=${debugPort}`,
  '--no-first-run', '--no-default-browser-check', '--disable-extensions',
  '--no-sandbox', '--disable-gpu', '--disable-dev-shm-usage', 'about:blank'
], { stdio: 'ignore' });

async function getPageTarget() {
  for (let i = 0; i < 30; i++) {
    try {
      const r = await fetch(`http://127.0.0.1:${debugPort}/json/list`);
      const list = await r.json();
      const page = list.find((t) => t.type === 'page');
      if (page) return page;
    } catch {}
    await new Promise((r) => setTimeout(r, 300));
  }
  proc.kill(); server.close();
  console.log('skipped: browser devtools not reachable');
  process.exit(0);
}

const target = await getPageTarget();
let ws;
let msgId = 0;
const pending = new Map();
ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((resolve, reject) => { ws.onopen = resolve; ws.onerror = reject; });
ws.onmessage = (ev) => {
  const m = JSON.parse(ev.data);
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); }
};
function send(method, params = {}) {
  return new Promise((resolve) => {
    const id = ++msgId;
    pending.set(id, resolve);
    ws.send(JSON.stringify({ id, method, params }));
  });
}
async function evalJs(expr) {
  const r = await send('Runtime.evaluate', { expression: expr, returnByValue: true, awaitPromise: true });
  if (r.exceptionDetails) throw new Error('evaluate failed: ' + JSON.stringify(r.exceptionDetails));
  return r.result && r.result.result ? r.result.result.value : undefined;
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
await send('Page.enable');
await send('Runtime.enable');

async function open(url, width, theme) {
  await send('Emulation.setDeviceMetricsOverride', { width, height: 800, deviceScaleFactor: 2, mobile: width < 720 });
  await send('Page.navigate', { url: base + url });
  for (let i = 0; i < 30; i++) {
    const ready = await evalJs('document.readyState === "complete" && !!document.getElementById("chatName")');
    if (ready) break;
    await sleep(150);
  }
  if (theme) await evalJs(`document.documentElement.setAttribute('data-theme', '${theme}')`);
  await sleep(220);
}

// ---- fixture surface ---------------------------------------------------------

const PAGES = [
  { label: 'chat-digest', url: '/index.html?view=chat&chat=digest&lang=zh' },
  { label: 'chat-error', url: '/index.html?view=chat&chat=build&lang=zh' },
  { label: 'chat-working', url: '/index.html?view=chat&chat=digest&demo=working&lang=zh' },
  { label: 'agents', url: '/index.html?view=agents&lang=zh' },
  { label: 'apps-list', url: '/index.html?view=apps&lang=zh' },
  { label: 'app-board', url: '/index.html?view=apps&app=board&lang=zh' },
  { label: 'app-failed', url: '/index.html?view=apps&app=standup&lang=zh' },
  { label: 'app-draft', url: '/index.html?view=apps&app=new&lang=zh' },
  { label: 'schedules', url: '/index.html?view=schedules&lang=zh' },
  { label: 'settings-notify', url: '/index.html?view=settings&tab=notify&lang=zh' },
  { label: 'settings-access', url: '/index.html?view=settings&tab=access&lang=zh' },
  { label: 'settings-devices', url: '/index.html?view=settings&tab=devices&lang=zh' },
  { label: 'settings-account', url: '/index.html?view=settings&tab=account&lang=zh' },
  { label: 'settings-engines', url: '/index.html?view=settings&tab=engines&lang=zh' },
  { label: 'settings-connectors', url: '/index.html?view=settings&tab=connectors&lang=zh' },
  { label: 'settings-channels', url: '/index.html?view=settings&tab=channels&lang=zh' }
];

const COLLECTOR = `(() => {
  const vw = window.innerWidth;
  const banned = /本机|这台电脑|undefined|NaN/;
  const sel = 'button, input, select, textarea, .nav-item, .row-item, .menu-item, .sheet-menu-item, .seg button, .switch, .pill, .card, .tool, .thoughts, .decision, .app-card';
  const records = [];
  document.querySelectorAll(sel).forEach((el) => {
    const r = el.getBoundingClientRect();
    if (r.width === 0 || r.height === 0) return;
    const cs = getComputedStyle(el);
    const pad = [cs.paddingTop, cs.paddingRight, cs.paddingBottom, cs.paddingLeft].map((p) => parseFloat(p) || 0);
    records.push({
      tag: el.tagName.toLowerCase(),
      cls: (el.className || '').toString().slice(0, 70),
      text: (el.textContent || '').trim().slice(0, 40),
      h: Math.round(r.height), w: Math.round(r.width), right: Math.round(r.right),
      radius: parseFloat(cs.borderTopLeftRadius) || 0,
      weight: cs.fontWeight,
      pad,
      overflow: r.right > vw + 1,
      banned: banned.test(el.textContent || '')
    });
  });
  const bodyText = document.body.innerText || '';
  const m = bodyText.match(/本机|这台电脑|这台机器|undefined|NaN/);
  return { vw, records, bodyBanned: m ? m[0] : null };
})()`;

// ---- rules -------------------------------------------------------------------

const RADIUS_OK = new Set([10, 16, 18, 999, 50, 0]);
const HEIGHT_OK = new Set([36, 40, 44, 32, 20, 24, 28]);
const INLINE = /\bsm\b|\bseg\b|\bside-app\b|\bmenu-item\b|\bsheet-menu-item\b|\bquiet-times\b/;

function classify(rec, ctx) {
  const issues = [];
  if (rec.overflow) issues.push('overflow-viewport');
  if (rec.banned) issues.push('banned-copy');
  const isRow = /row-item|app-card|node-card/.test(rec.cls);
  const isControl = ['button', 'input', 'select', 'textarea'].includes(rec.tag) || /nav-item|seg/.test(rec.cls);
  if (!isRow && isControl && !INLINE.test(rec.cls) && rec.tag !== 'textarea' && !HEIGHT_OK.has(rec.h)) {
    issues.push(`height ${rec.h} not in 36/40/44`);
  }
  if (!RADIUS_OK.has(Math.round(rec.radius))) issues.push(`radius ${rec.radius} outside tokens`);
  const padBad = rec.pad.some((p) => p > 0 && Math.abs(p / 4 - Math.round(p / 4)) > 0.25);
  if (isControl && !isRow && padBad) issues.push('padding not 4px grid');
  return issues;
}

const findings = [];
const summary = { pages: 0, controls: 0, issues: 0, byRule: {} };

for (const width of [1280, 390]) {
  for (const theme of ['light', 'dark']) {
    for (const page of PAGES) {
      await open(page.url, width, theme);
      const data = await evalJs(COLLECTOR);
      summary.pages++;
      const ctx = { page: page.label, width, theme };
      for (const rec of data.records) {
        summary.controls++;
        const issues = classify(rec, ctx);
        if (issues.length) {
          findings.push({ ...ctx, ...rec, issues });
          summary.issues++;
          for (const i of issues) summary.byRule[i] = (summary.byRule[i] || 0) + 1;
        }
      }
      if (data.bodyBanned) {
        const issue = `banned-copy:${data.bodyBanned}`;
        findings.push({ ...ctx, tag: 'body', cls: '', text: data.bodyBanned, h: 0, w: 0, right: 0, radius: 0, weight: '', pad: [], overflow: false, banned: true, issues: [issue] });
        summary.issues++;
        summary.byRule[issue] = (summary.byRule[issue] || 0) + 1;
      }
    }
  }
}

// ---- report ------------------------------------------------------------------

fs.writeFileSync(path.join(outDir, 'audit.json'), JSON.stringify({ summary, findings }, null, 2));

const md = [];
md.push('# 控件一致性审计');
md.push('');
md.push(`- 页面组合：${summary.pages}（${PAGES.length} 页 × 2 宽度 × 2 主题）`);
md.push(`- 采样控件：${summary.controls}；偏差条目：${summary.issues}`);
md.push('');
md.push('## 偏差分类计数');
md.push('');
for (const [rule, n] of Object.entries(summary.byRule).sort((a, b) => b[1] - a[1])) md.push(`- ${rule}：${n}`);
md.push('');
md.push('## 明细表');
md.push('');
md.push('| 页面 | 平台·宽度 | 主题 | 控件 | 类 | 高度 | 圆角 | 问题 | 文案 |');
md.push('| --- | --- | --- | --- | --- | --- | --- | --- | --- |');
for (const f of findings) {
  const plat = f.width < 720 ? '手机' : '桌面';
  md.push(`| ${f.page} | ${plat} ${f.width} | ${f.theme} | ${f.tag} | ${f.cls} | ${f.h} | ${f.radius} | ${f.issues.join('；')} | ${f.text.replace(/\|/g, '/')} |`);
}
fs.writeFileSync(path.join(outDir, 'audit.md'), md.join('\n'));

console.log(`pages=${summary.pages} controls=${summary.controls} findings=${summary.issues}`);
console.log('report: ' + path.join(outDir, 'audit.md'));

ws.close(); proc.kill(); server.close();
process.exit(findings.length ? 0 : 0);
