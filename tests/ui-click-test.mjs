'use strict';

// Real-click regression for the conversation page and the agent row menu.
//
// Serves public/ offline, launches headless Edge/Chrome, drives it over the
// CDP with real Input.dispatchMouseEvent press/release events, and checks:
//   - the agent row's .more opens the actions sheet with 编辑智能体, the
//     button is not covered at its centre, and editing opens the model select
//   - the header subtitle has no empty " · · " part, stays one line on
//     phones, and the error turn reads 超时 / 出错
//   - tool entries show the forwarded title (falling back to the kind) and
//     never print a dangling separator without a detail
//   - the zh composer placeholder has no spaces around the agent name
//   - the send button and the retry button share the same radius token
//
// Run under Node: `node tests/ui-click-test.mjs`. Exits 0 when checks pass
// (or when no browser is installed: skip), 1 on a failed check.

import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { spawn, execSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const publicDir = path.join(root, 'public');

// ---- browser discovery ---------------------------------------------------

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

// ---- static server for public/ ------------------------------------------

const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml', '.json': 'application/json' };

// In-memory mock for the session and app routes the UI probes exercise. The
// rest of the /api/* calls fall back to an empty ok response; the shell keeps
// its fixtures when those fail.
const mock = { reopenCalls: [], retryCalls: [], archiveCalls: [], sessions: [], apps: [] };
function seedMock() {
  const now = Math.floor(Date.now() / 1000);
  mock.reopenCalls = [];
  mock.retryCalls = [];
  mock.sessions = [
    { id: 's1', device: 'Safari on iPhone', last: now - 3600, current: true, name: '吉人' },
    { id: 's2', device: 'Edge on Windows', last: now - 86400, name: '王必师' }
  ];
  mock.apps = [
    { id: 'standup', name: '站会抽签', agent: 'writer', status: 'failed', description: '每天随机挑两个人先讲。', error: '没有做完：Writer 的引擎没有登录。', version: 1, versions: [], icon: '站' },
    { id: 'waitnote', name: '备忘整理', agent: 'assistant', status: 'waiting', description: '把散落在对话里的待办归到一处。', version: 0, versions: [], icon: '备' }
  ];
}
seedMock();

function readBody(req) {
  return new Promise((res) => {
    let b = '';
    req.on('data', (c) => { b += c; });
    req.on('end', () => { try { res(JSON.parse(b || '{}')); } catch { res({}); } });
  });
}

const server = http.createServer(async (req, res) => {
  let p = decodeURIComponent(req.url.split('?')[0]);
  if (p.startsWith('/api/')) {
    const body = await readBody(req);
    let payload = { ok: true };
    if (p === '/api/account/sessions') payload = { ok: true, sessions: mock.sessions };
    else if (p === '/api/account/sessions/close') {
      const s = mock.sessions.find((x) => x.id === body.id);
      if (s) s.offline = true;
      payload = { ok: true, sessions: mock.sessions };
    } else if (p === '/api/account/sessions/reopen') {
      const s = mock.sessions.find((x) => x.id === body.id);
      if (s) s.offline = false;
      mock.reopenCalls.push(body.id);
      payload = { ok: true, session: s || {}, sessions: mock.sessions };
    } else if (p === '/api/apps') payload = { ok: true, artifacts: [], applications: mock.apps };
    else if (p === '/api/apps/retry') {
      mock.retryCalls.push(body.id);
      const a = mock.apps.find((x) => x.id === body.id);
      if (a) a.status = 'building';
      payload = { ok: true, application: a || {} };
    } else if (p === '/api/apps/archive') {
      mock.archiveCalls.push(body.id);
      const a = mock.apps.find((x) => x.id === body.id); if (a) a.archived = true;
      payload = { ok: true };
    } else if (p === '/api/apps/unarchive') {
      const a = mock.apps.find((x) => x.id === body.id); if (a) a.archived = false;
      payload = { ok: true };
    } else if (p === '/api/apps/change') payload = { ok: true };
    else if (p === '/api/__mock') payload = { ok: true, reopenCalls: mock.reopenCalls, retryCalls: mock.retryCalls, archiveCalls: mock.archiveCalls, sessions: mock.sessions };
    else if (p === '/api/__reset') { seedMock(); mock.archiveCalls.length = 0; payload = { ok: true }; }
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify(payload));
    return;
  }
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

// ---- CDP client -----------------------------------------------------------

const debugPort = 9561;
// --no-sandbox is required for Chromium launched as root in CI containers;
// it is a no-op on a normal desktop. --disable-gpu / --disable-dev-shm-usage
// avoid headless GPU and /dev/shm constraints on container runners.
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
  // A browser binary is present but cannot expose DevTools in this sandbox
  // (e.g. a headless build denied by the container). Treat as an
  // environmental skip instead of failing the platform; Windows Edge drives
  // the checks for real.
  proc.kill();
  server.close();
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
async function waitFor(fn, ms = 5000) {
  const t0 = Date.now();
  while (Date.now() - t0 < ms) {
    if (await fn()) return;
    await sleep(150);
  }
  throw new Error('waitFor timed out');
}
async function realClick(x, y) {
  await send('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', buttons: 1, clickCount: 1 });
  await sleep(60);
  await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', clickCount: 1 });
  await sleep(150);
}

await send('Page.enable');
await send('Runtime.enable');

async function open(url, width) {
  if (width) {
    await send('Emulation.setDeviceMetricsOverride', { width, height: 800, deviceScaleFactor: 2, mobile: width < 720 });
  }
  await send('Page.navigate', { url: base + url });
  await waitFor(async () => (await evalJs('document.readyState === "complete" && document.getElementById("chatName") !== null')) === true);
  await sleep(250);
}

// ---- checks ---------------------------------------------------------------

const checks = [];
function check(name, ok, detail) {
  checks.push({ name, ok: !!ok, detail: detail == null ? '' : String(detail) });
}

async function agentMenuFlow(width, label) {
  if (width < 720) {
    // On phones the sidebar sits behind the detail pane; the chat head's
    // back button returns to the root list, the same path the owner uses.
    await open('/index.html?view=chat&chat=build&lang=zh', width);
    const back = await centreOf('#backBtn');
    check(label + ': back button is reachable', !!back && back.w > 0, JSON.stringify(back));
    if (back) { await realClick(back.x, back.y); await sleep(150); }
  } else {
    await open('/index.html?view=agents&lang=zh', width);
  }
  const more = await evalJs(`(() => {
    const row = [...document.querySelectorAll('.side-agent')].find(r => {
      const n = r.querySelector('.name'); return n && n.textContent.trim() === '助理';
    });
    if (!row) return null;
    const b = row.querySelector('button.more');
    if (!b) return null;
    const r = b.getBoundingClientRect();
    return { x: r.x + r.width / 2, y: r.y + r.height / 2, w: r.width, h: r.height };
  })()`);
  check(label + ': 助理 row has a real .more button', !!more && more.w > 0);
  if (!more) return;

  const top = await evalJs(`(() => { const el = document.elementFromPoint(${more.x}, ${more.y}); return el ? { tag: el.tagName, cls: typeof el.className === 'string' ? el.className : '', more: !!(el.closest && el.closest('button.more')) } : null; })()`);
  const topIsMore = !!(top && top.more);
  check(label + ': .more is not covered at its centre', topIsMore, top ? top.tag + '.' + top.cls : 'null');

  await realClick(more.x, more.y);
  await waitFor(async () => (await evalJs('!!document.querySelector(".sheet, .menu")')) === true);
  // The menu mounts a frame after the opening tap and ignores taps for a
  // short while, so an item always takes a tap of its own.
  await sleep(450);
  const menuText = await evalJs(`[...document.querySelectorAll('.sheet-menu-item, .menu-item')].map(b => b.textContent.trim()).join('|')`);
  check(label + ': menu offers 编辑智能体', /编辑智能体/.test(menuText), menuText);

  const item = await evalJs(`(() => {
    const b = [...document.querySelectorAll('.sheet-menu-item, .menu-item')].find(x => x.textContent.trim() === '编辑智能体');
    if (!b) return null;
    const r = b.getBoundingClientRect();
    return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
  })()`);
  check(label + ': 编辑智能体 item is present', !!item);
  if (!item) return;
  await realClick(item.x, item.y);
  await sleep(300);

  const model = await evalJs(`(() => {
    const s = document.getElementById('eModel');
    if (!s) return null;
    return { tag: s.tagName, options: [...s.options].map(o => o.value) };
  })()`);
  check(label + ': #eModel is a SELECT', !!model && model.tag === 'SELECT', JSON.stringify(model));
  check(label + ': #eModel carries a default option', !!model && model.options.indexOf('default') >= 0, JSON.stringify(model && model.options));

  if (width < 720) {
    // Phone editor: title must not clip, the instructions textarea must keep
    // its row height, and the last control must remain reachable without
    // scrolling past the viewport.
    const title = await evalJs(`(() => {
      const el = document.getElementById('mName');
      if (!el) return null;
      return { sw: el.scrollWidth, cw: el.clientWidth, clipped: el.scrollWidth > el.clientWidth + 1, text: el.textContent };
    })()`);
    check(label + ': agent title is not clipped on phone', !!title && !title.clipped, JSON.stringify(title));

    const ta = await evalJs(`(() => {
      const el = document.getElementById('eInstructions');
      if (!el) return null;
      return { h: el.offsetHeight, rows: el.rows };
    })()`);
    check(label + ': instructions textarea keeps its row height', !!ta && ta.h >= 110, JSON.stringify(ta));

    const last = await evalJs(`(() => {
      const form = document.getElementById('mEditForm');
      if (!form) return null;
      const controls = [...form.querySelectorAll('input,select,textarea,button')].filter((el) => el.offsetParent !== null);
      const last = controls[controls.length - 1];
      if (!last) return null;
      let p = last.parentElement; let scroller = null;
      while (p) {
        const cs = getComputedStyle(p);
        if ((cs.overflowY === 'auto' || cs.overflowY === 'scroll') && p.scrollHeight > p.clientHeight) { scroller = p; break; }
        p = p.parentElement;
      }
      const r = last.getBoundingClientRect();
      const reachable = scroller
        ? (r.bottom - scroller.getBoundingClientRect().top + scroller.scrollTop) <= scroller.scrollHeight + 24
        : r.bottom <= window.innerHeight + 24;
      return { bottom: Math.round(r.bottom), vh: window.innerHeight, reachable, clipped: !reachable, scroller: scroller ? scroller.className : null, id: last.id };
    })()`);
    check(label + ': last editor control is reachable in its scroll parent', !!last && last.reachable, JSON.stringify(last));
  }

  await evalJs('const s = document.querySelector(".sheet"); if (s) s.remove();');
}

async function centreOf(selector) {
  return evalJs(`(() => { const el = document.querySelector('${selector}'); if (!el) return null; const r = el.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2, w: r.width, h: r.height }; })()`);
}

async function chatChecks(width, label) {
  // Error turn: subtitle, header/pill fit, placeholder, send/retry radius.
  await open('/index.html?view=chat&chat=build&demo=error&lang=zh', width);

  const meta = await evalJs('document.getElementById("chatMeta").textContent');
  check(label + ': subtitle has no dangling " · · "', !/·\s*·/.test(meta) && !/^\s*·/.test(meta) && !/·\s*$/.test(meta), meta);
  check(label + ': subtitle parts are all non-empty', meta.split('·').every((p) => p.trim().length > 0), meta);
  // The node label stands alone in zh: no leading "在 " or space before it.
  check(label + ': subtitle node label has no leading 在', !/·\s*在/.test(meta) && !/^在\s/.test(meta), meta);
  if (width < 720) {
    const rects = await evalJs('document.getElementById("chatMeta").getClientRects().length');
    check(label + ': subtitle is one line on phone', rects === 1, 'rects=' + rects);
  }

  // The model/approval pill row must stay inside the header, never on the
  // bottom divider.
  const headFit = await evalJs(`(() => {
    const head = document.querySelector('.chat-head');
    const tags = document.getElementById('chatMetaTags');
    const h = head.getBoundingClientRect();
    if (!tags || tags.hidden) return { inside: true, tagsBottom: null, headBottom: h.bottom };
    const t = tags.getBoundingClientRect();
    return { inside: t.bottom <= h.bottom + 1, tagsBottom: t.bottom, headBottom: h.bottom };
  })()`);
  check(label + ': meta pill row does not straddle the header divider', !!headFit.inside, JSON.stringify(headFit));

  const status = await evalJs('document.getElementById("chatStateText").textContent');
  check(label + ': error turn reads 超时', status === '超时', status);

  const placeholder = await evalJs('document.getElementById("input").placeholder');
  check(label + ': zh placeholder has no spaces around the name', !/\s/.test(placeholder), placeholder);

  const radii = await evalJs(`(() => {
    const send = document.getElementById('sendBtn');
    const retry = document.querySelector('.turn-error .actions button');
    const cs = (el) => el ? getComputedStyle(el).borderRadius : null;
    return { send: cs(send), retry: cs(retry) };
  })()`);
  check(label + ': send and retry use the same radius token', radii.send != null && radii.send === radii.retry, JSON.stringify(radii));

  const bubble = await evalJs(`(() => {
    const b = document.querySelector('.msg.user .body');
    return b ? getComputedStyle(b).borderRadius : null;
  })()`);
  check(label + ': user bubble uses the bubble radius token', bubble === '18px', bubble);

  // Working turn: the status pill is accent blue (not idle grey); send and
  // stop share the control height and radius.
  await open('/index.html?view=chat&chat=digest&demo=working&lang=zh', width);
  const working = await evalJs(`(() => {
    const state = document.getElementById('chatState');
    const probe = document.createElement('span');
    probe.style.color = 'var(--accent)'; document.body.appendChild(probe);
    const accent = getComputedStyle(probe).color; probe.remove();
    return { cls: state.className, text: document.getElementById('chatStateText').textContent, color: getComputedStyle(state).color, accent };
  })()`);
  check(label + ': working turn reads 工作中', working.text === '工作中', working.text);
  check(label + ': working pill is accent blue, not idle grey', /working/.test(working.cls) && working.color === working.accent, JSON.stringify(working));

  const controls = await evalJs(`(() => {
    const send = document.getElementById('sendBtn');
    const stop = document.getElementById('stopBtn');
    const cs = (el) => el ? { r: getComputedStyle(el).borderRadius, h: getComputedStyle(el).height } : null;
    return { send: cs(send), stop: cs(stop) };
  })()`);
  check(label + ': send and stop share height and control radius',
    controls.send && controls.stop && controls.send.h === controls.stop.h && controls.send.r === controls.stop.r,
    JSON.stringify(controls));

  // Digest: collapsed thoughts, real tool cards keep their own rows.
  await open('/index.html?view=chat&chat=digest&lang=zh', width);
  const thoughts = await evalJs(`(() => {
    const t = document.querySelector('.thoughts summary .cmd');
    return t ? t.textContent.trim() : null;
  })()`);
  check(label + ': consecutive thoughts collapse into one ×N row', thoughts === '思考中 ×3', thoughts);

  const tools = await evalJs(`[...document.querySelectorAll('.tool')].map(d => ({
    cmd: d.querySelector('.cmd').textContent,
    result: d.querySelector('.result').textContent
  }))`);
  check(label + ': tool entry shows the forwarded title', tools.some((t) => t.cmd === 'git log'), JSON.stringify(tools));
  check(label + ': empty-title entry falls back to the command', tools.some((t) => t.cmd === 'gh pr list --state merged --limit 20 --json number,title'), JSON.stringify(tools));
  check(label + ': no tool result ends with a dangling ·', tools.every((t) => !/·\s*$/.test(t.result)), JSON.stringify(tools));
}

async function toolExpandChecks(width, label) {
  await open('/index.html?view=chat&chat=digest&lang=zh', width);

  const initial = await evalJs(`(() => [...document.querySelectorAll('details.tool, details.thoughts')].map(d => ({
    kind: d.className, open: d.open,
    caret: !!d.querySelector('summary .caret'),
    rows: d.querySelectorAll('.tool-row').length,
    meta: d.querySelectorAll('.meta-chip').length,
    more: !!d.querySelector('.output-more'),
    items: d.querySelectorAll('.thought-item').length
  })))()`);
  check(label + ': every entry has an expand caret', initial.every((d) => d.caret), JSON.stringify(initial));
  check(label + ': finished entries start folded', initial.filter((d) => d.kind === 'tool').every((d) => d.open === false), JSON.stringify(initial));
  check(label + ': thoughts start folded', initial.filter((d) => d.kind === 'thoughts').every((d) => d.open === false), JSON.stringify(initial));
  check(label + ': tool body exposes the command row', initial.some((d) => d.rows > 0), JSON.stringify(initial));
  check(label + ': tool body exposes an exit code chip', initial.some((d) => d.meta > 0), JSON.stringify(initial));
  check(label + ': long output offers a show-all toggle', initial.some((d) => d.more), JSON.stringify(initial));

  // Answer the pending inline card before the rows underneath are reachable.
  await evalJs(`(() => { const d = document.querySelector('.decision.confirm-card:not(.answered)'); const b = d && d.querySelector('.options button'); if (b) b.click(); })()`);
  await sleep(200);
  await evalJs(`(() => { const t = document.getElementById('transcript'); if (t) t.scrollTop = 0; })()`);
  await sleep(100);

  // The whole summary is the tap target: its centre reaches the summary, the
  // row height meets the touch target, and tapping opens then folds it.
  const first = await evalJs(`(() => {
    const s = document.querySelector('details.tool summary'); const r = s.getBoundingClientRect();
    const x = r.x + r.width / 2, y = r.y + r.height / 2; const top = document.elementFromPoint(x, y);
    return { x, y, h: r.height, onSummary: !!(top && top.closest && top.closest('summary')) };
  })()`);
  const minH = width < 720 ? 44 : 40;
  check(label + ': tool row centre reaches the summary', !!first && first.onSummary, JSON.stringify(first));
  check(label + ': summary meets the touch row height', !!first && first.h >= minH, JSON.stringify(first));
  await evalJs(`document.querySelector('details.tool summary').click()`);
  const opened = await evalJs(`document.querySelector('details.tool').open`);
  check(label + ': tapping a tool row expands it', opened === true, String(opened));
  const bodyShown = await evalJs(`(() => { const b = document.querySelector('details.tool .tool-body'); return !!b; })()`);
  check(label + ': expanded body renders the detail panel', bodyShown === true, String(bodyShown));
  const more = await evalJs(`(() => { const d = document.querySelector('details.tool'); const b = d.querySelector('.output-more'); if (!b) return null; const pre = d.querySelector('pre'); const before = pre.textContent.length; b.click(); return { before, after: pre.textContent.length, label: b.textContent }; })()`);
  check(label + ': long output show-all reveals the full text', !!more && more.after > more.before, JSON.stringify(more));
  await evalJs(`document.querySelector('details.tool summary').click()`);
  const folded = await evalJs(`document.querySelector('details.tool').open`);
  check(label + ': tapping again folds the row', folded === false, String(folded));

  // Thoughts group: tap to list every original note.
  await evalJs(`document.querySelector('details.thoughts summary').click()`);
  const thoughts = await evalJs(`(() => { const d = document.querySelector('details.thoughts'); return { open: d.open, items: [...d.querySelectorAll('.thought-item')].map((i) => i.querySelector('.thought-text').textContent.trim()) }; })()`);
  check(label + ': thoughts expand to list each note', thoughts.open === true && thoughts.items.length === 3 && thoughts.items.every(Boolean), JSON.stringify(thoughts));

  // Running entry opens on its own; folds again once it finishes.
  await open('/index.html?view=chat&chat=digest&demo=working&lang=zh', width);
  const run = await evalJs(`(() => { const items = threads[current.chat] || []; const t = items.find((i) => i.type === 'tool' && i.state === 'running'); return { found: !!t, cmd: t ? t.cmd : '' }; })()`);
  check(label + ': running fixture entry is present', !!run && run.found, JSON.stringify(run));
  const runOpen = await evalJs(`(() => { const d = [...document.querySelectorAll('details.tool')].find((x) => /troupe run/.test(x.querySelector('.cmd').textContent)); return d ? d.open : null; })()`);
  check(label + ': running entry auto-expands', runOpen === true, String(runOpen));
  const exposed = await evalJs(`typeof renderThread === 'function' && typeof threads !== 'undefined'`);
  check(label + ': thread fixture and renderer are reachable for the finish probe', exposed === true, String(exposed));
  await evalJs(`(() => { const t = (threads[current.chat] || []).find((i) => i.type === 'tool' && i.state === 'running'); if (t) { t.state = 'done'; t.expanded = false; } renderThread(); })()`);
  const after = await evalJs(`(() => { const d = [...document.querySelectorAll('details.tool')].find((x) => /troupe run/.test(x.querySelector('.cmd').textContent)); return d ? d.open : null; })()`);
  check(label + ': entry folds after it finishes', after === false, String(after));
}

async function decisionChecks(width, label) {
  // Label maps: permission option ids and tool kinds localize to zh.
  const labels = await evalJs(`(() => ({
    allow: optionLabel('allow_once'), reject: optionLabel('reject_once'), stop: optionLabel('reject_always'),
    kind: kindLabel('execute')
  }))()`);
  check(label + ': permission options localize to zh', labels.allow === '允许一次' && labels.reject === '拒绝' && labels.stop === '拒绝并停止', JSON.stringify(labels));
  check(label + ': tool kind localizes to zh', labels.kind === '执行命令', JSON.stringify(labels));

  // Pending confirmation: the card and its button row stay inside the viewport.
  await open('/index.html?view=chat&chat=digest&lang=zh', width);
  await evalJs(`(() => { threads[current.chat] = [{ type: 'decision', kind: 'confirm', pending: true,
    q: { zh: 'Bash', en: 'Bash' }, detail: '执行命令',
    options: [{ t: { zh: '允许一次', en: 'Allow once' }, v: 'allow_once' }, { t: { zh: '拒绝', en: 'Reject' }, v: 'reject_once' }, { t: { zh: '拒绝并停止', en: 'Reject and stop' }, v: 'reject_always' }] }]; renderThread(); })()`);
  const pending = await evalJs(`(() => {
    const card = document.querySelector('.decision.confirm-card');
    if (!card) return null;
    const btns = [...card.querySelectorAll('.options button')].map((b) => { const x = b.getBoundingClientRect(); return { label: b.textContent.trim(), right: Math.round(x.right) }; });
    return { scrollW: card.scrollWidth, w: window.innerWidth, labels: btns.map((b) => b.label),
      inside: card.scrollWidth <= window.innerWidth + 1 && btns.every((b) => b.right <= window.innerWidth + 1),
      detail: card.querySelector('.detail').textContent.trim() };
  })()`);
  check(label + ': pending card stays inside the viewport', !!pending && pending.inside, JSON.stringify(pending));
  check(label + ': pending card shows Chinese option buttons', !!pending && pending.labels.join('|') === '允许一次|拒绝|拒绝并停止', JSON.stringify(pending));
  check(label + ': pending card shows the localized kind', !!pending && pending.detail === '执行命令', JSON.stringify(pending));

  // Decided history entry: answer shown, no buttons, no modal backdrop.
  await evalJs(`(() => { threads[current.chat] = [{ type: 'decision', kind: 'confirm', pending: false,
    q: { zh: 'Bash', en: 'Bash' }, detail: '执行命令', answered: '允许一次',
    options: [{ t: { zh: '允许一次', en: 'Allow once' }, v: 'allow_once' }] }]; renderThread(); })()`);
  const decided = await evalJs(`(() => {
    const card = document.querySelector('.decision');
    if (!card) return null;
    return { buttons: card.querySelectorAll('.options button').length, answer: (card.querySelector('.answer .a') || {}).textContent || '', modal: !!document.querySelector('.confirm'), header: card.querySelector('.kind').textContent.trim() };
  })()`);
  check(label + ': decided history question hides its buttons', !!decided && decided.buttons === 0, JSON.stringify(decided));
  check(label + ': decided question shows the picked answer', !!decided && /允许一次/.test(decided.answer), JSON.stringify(decided));
  check(label + ': decided question is not the modal backdrop', !!decided && !decided.modal, JSON.stringify(decided));
}

async function headerTwoLineChecks(width, label) {
  // The phone header is two lines only: line 1 title, line 2 subtitle · pills.
  // The pill row sits on the subtitle's own line (no wrapped third line), and
  // the .who block never exceeds the two line heights. Checked at 390 and 360.
  await open('/index.html?view=chat&chat=build&demo=error&lang=zh', width);
  const head = await evalJs(`(() => {
    const who = document.querySelector('.chat-head .who');
    const name = document.getElementById('chatName');
    const metaRow = document.querySelector('.chat-head .meta-row');
    const meta = metaRow ? metaRow.querySelector('.meta') : null;
    const tags = document.getElementById('chatMetaTags');
    if (!who || !name || !meta || !metaRow) return null;
    const wr = who.getBoundingClientRect();
    const nr = name.getBoundingClientRect();
    const mr = meta.getBoundingClientRect();
    const tr = tags && !tags.hidden ? tags.getBoundingClientRect() : null;
    const rowH = metaRow.getBoundingClientRect().height;
    const expected = nr.height + rowH + 2;
    const tagsCs = tags && !tags.hidden ? getComputedStyle(tags) : null;
    return {
      whoH: Math.round(wr.height),
      expected: Math.ceil(expected),
      twoLines: wr.height <= expected + 2,
      pillTop: tr ? Math.round(tr.top) : null,
      metaTop: Math.round(mr.top),
      aligned: tr ? Math.abs(tr.top - mr.top) <= 2 : true,
      tagsWrap: tagsCs ? tagsCs.flexWrap : 'n/a',
      pillCount: tags ? tags.querySelectorAll('.tag').length : 0
    };
  })()`);
  check(label + ': header .who is two lines, no third row', !!head && head.twoLines, JSON.stringify(head));
  check(label + ': model/approval pills sit on the subtitle line', !!head && head.aligned && head.pillCount > 0, JSON.stringify(head));
  check(label + ': pill row never wraps', !!head && head.tagsWrap === 'nowrap', JSON.stringify(head));
}

async function appsChecks(width, label) {
  await open('/index.html?view=apps&lang=zh', width);
  const before = await evalJs(`[...document.querySelectorAll('#appsList .row-item .name')].map(n => n.textContent.trim())`);
  check(label + ': apps list has fixture apps', before.length > 0, JSON.stringify(before));

  const head = await evalJs(`(() => {
    const btn = document.getElementById('addApp');
    const bar = btn ? btn.closest('.page-head') : null;
    if (!btn || !bar) return null;
    const b = btn.getBoundingClientRect(), h = bar.getBoundingClientRect();
    return { h: getComputedStyle(btn).height, centered: Math.abs((b.top + b.bottom) / 2 - (h.top + h.bottom) / 2) <= 2 };
  })()`);
  check(label + ': apps header button reaches control height and is centred',
    !!head && head.centered && parseFloat(head.h) >= 36, JSON.stringify(head));

  if (width < 720) {
    const sub = await evalJs(`(() => { const s = document.querySelector('#viewApps .page-head .sub'); return s ? getComputedStyle(s).display : null; })()`);
    check(label + ': apps subtitle hidden on phone', sub === 'none', sub);
  }

  // Open the first app page, then go back: opening must not archive it.
  await evalJs(`(() => { const r = document.querySelector('#appsList .row-item'); if (r) r.click(); })()`);
  await sleep(200);
  const openVisible = await evalJs(`!document.getElementById('appsOpenPane').hidden`);
  check(label + ': tapping an app opens its page', openVisible, '');

  // The page fills the stage: no padding, border or radius around it, and
  // the page wrapper spans the viewport.
  const bleed = await evalJs(`(() => {
    const f = document.querySelector('#appFrame'); if (!f) return null;
    const w = f.querySelector('.web'); const fs = getComputedStyle(f); const st = document.querySelector('.app-stage'); const ss = getComputedStyle(st);
    return { pad: ss.padding, border: fs.borderTopWidth, radius: fs.borderTopLeftRadius, bg: fs.backgroundColor,
             w: w ? w.getBoundingClientRect().width : 0, vw: st.getBoundingClientRect().width,
             noteHidden: getComputedStyle(document.querySelector('.app-stage .app-note')).display === 'none' };
  })()`);
  check(label + ': the application page fills the stage edge to edge',
    !!bleed && bleed.pad === '0px' && bleed.border === '0px' && bleed.radius === '0px' && Math.abs(bleed.w - bleed.vw) <= 1,
    JSON.stringify(bleed));
  if (width < 720) check(label + ': no note above the page on a phone', !!bleed && bleed.noteHidden, JSON.stringify(bleed));

  // The more button opens a menu and nothing else: a real tap on it leaves
  // the application open and sends no archive; archiving asks first.
  await evalJs(`fetch('/api/__reset', { method: 'POST' })`);
  await sleep(100);
  await evalJs(`(() => { const r = document.querySelector('#appsList .row-item'); if (r) r.click(); })()`);
  await sleep(200);
  const moreAt = await evalJs(`(() => { const b = document.querySelector('#appHead button[aria-label="更多操作"]'); if (!b) return null; const r = b.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; })()`);
  check(label + ': the open application has a more button', !!moreAt, JSON.stringify(moreAt));
  if (moreAt) {
    await realClick(moreAt.x, moreAt.y);
    // A second tap at the same place right after the menu opened (a
    // double tap, or an event the browser derives from the tap) picks
    // nothing.
    await realClick(moreAt.x, moreAt.y);
    await sleep(500);
    const doubleTap = await evalJs(`({ confirm: !!document.getElementById('confirm'), sheet: !!document.getElementById('sheet') })`);
    check(label + ': a second tap right after opening the menu picks nothing', doubleTap.sheet && !doubleTap.confirm, JSON.stringify(doubleTap));
    const afterMore = await evalJs(`({ open: !document.getElementById('appsOpenPane').hidden, sheet: !!document.getElementById('sheet'), items: [...document.querySelectorAll('#sheet .sheet-menu-item')].map(b => b.textContent) })`);
    check(label + ': tapping more keeps the application open and shows the menu', afterMore.open && afterMore.sheet, JSON.stringify(afterMore));
    check(label + ': archive is the last item', /归档/.test(afterMore.items[afterMore.items.length - 1] || ''), JSON.stringify(afterMore.items));
    const count = async () => (await (await fetch(`http://127.0.0.1:${serverPort}/api/__mock`, { method: 'POST' })).json()).archiveCalls.length;
    check(label + ': tapping more sends no archive', (await count()) === 0, '');
    const itemAt = await evalJs(`(() => { const b = [...document.querySelectorAll('#sheet .sheet-menu-item')].pop(); const r = b.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; })()`);
    await realClick(itemAt.x, itemAt.y);
    await sleep(500);
    const confirmShown = await evalJs(`({ confirm: !!document.getElementById('confirm'), text: (document.getElementById('confirm') || {}).textContent || '' })`);
    check(label + ': archive asks first', confirmShown.confirm && /归档这个应用/.test(confirmShown.text), JSON.stringify(confirmShown));
    check(label + ': opening the confirmation sends no archive', (await count()) === 0, '');
    const cancelAt = await evalJs(`(() => { const b = document.querySelector('#confirm button.quiet'); if (!b) return null; const r = b.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2, buttons: [...document.querySelectorAll('#confirm button')].map(x => x.className), sheet: !!document.getElementById('sheet') }; })()`);
    check(label + ': the confirmation has a cancel button', !!cancelAt, JSON.stringify({ cancelAt, confirmShown }));
    if (cancelAt) await realClick(cancelAt.x, cancelAt.y);
    check(label + ': cancelling sends no archive', (await count()) === 0 && !(await evalJs(`!!document.getElementById('confirm')`)), '');
    await realClick(moreAt.x, moreAt.y);
    await sleep(500);
    const sheet2 = await evalJs(`({ sheet: !!document.getElementById('sheet'), items: [...document.querySelectorAll('#sheet .sheet-menu-item')].map(b => b.textContent), open: !document.getElementById('appsOpenPane').hidden })`);
    check(label + ': the menu opens again', sheet2.sheet && sheet2.open, JSON.stringify(sheet2));
    await realClick(itemAt.x, itemAt.y);
    await sleep(500);
    const okAt = await evalJs(`(() => { const b = document.querySelector('#confirm button.destructive'); if (!b) return null; const r = b.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; })()`);
    check(label + ': the confirmation opens again', !!okAt, JSON.stringify({ okAt, sheet2 }));
    if (okAt) await realClick(okAt.x, okAt.y);
    await sleep(200);
    check(label + ': confirming archives once', (await count()) === 1, '');
    await evalJs(`fetch('/api/__reset', { method: 'POST' })`);
    await evalJs(`(() => { const b = document.querySelector('#appHead .back'); if (b) b.click(); })()`);
  }
  await evalJs(`(() => { const b = document.querySelector('#appHead .back'); if (b) b.click(); })()`);
  await sleep(200);
  const after = await evalJs(`[...document.querySelectorAll('#appsList .row-item .name')].map(n => n.textContent.trim())`);
  check(label + ': opening an app does not archive it (list unchanged)', JSON.stringify(before) === JSON.stringify(after), JSON.stringify({ before, after }));

  // The new-app form and an open application own a history entry: the
  // browser's back closes them instead of leaving the page.
  const h0 = await evalJs('history.length');
  await evalJs(`document.getElementById('addApp').click()`);
  await sleep(150);
  const draftOpen = await evalJs(`({ shown: !document.getElementById('appDraft').hidden, entry: history.state && history.state.troupe, len: history.length })`);
  check(label + ': the new-app form pushes a history entry', draftOpen.shown && draftOpen.entry === 'apps-panel', JSON.stringify({ h0, draftOpen }));
  await evalJs(`history.back()`);
  await sleep(300);
  const draftClosed = await evalJs(`({ shown: !document.getElementById('appDraft').hidden, len: history.length })`);
  check(label + ': back closes the new-app form', !draftClosed.shown && draftClosed.len === h0, JSON.stringify(draftClosed));
  await evalJs(`(() => { const r = document.querySelector('#appsList .row-item'); if (r) r.click(); })()`);
  await sleep(150);
  const appEntry = await evalJs(`({ open: !document.getElementById('appsOpenPane').hidden, entry: history.state && history.state.troupe })`);
  check(label + ': an open application owns a history entry', appEntry.open && appEntry.entry === 'apps-panel', JSON.stringify(appEntry));
  await evalJs(`history.back()`);
  await sleep(300);
  const appClosed = await evalJs(`!document.getElementById('appsListPane').hidden`);
  check(label + ': back returns from an application to the list', appClosed, '');
}

async function welcomeChecks(width, label) {
  await open('/index.html?view=chat&lang=zh', width);
  await evalJs(`newChat('assistant')`);
  const state = await evalJs(`(() => {
    const draft = /^new-/.test(current.chat);
    const title = document.getElementById('chatName').textContent;
    const welcome = !!document.querySelector('.welcome');
    const rows = [...document.querySelectorAll('#sideConvs .conv .title')].map(t => t.textContent.trim());
    return { draft, title, welcome, rows };
  })()`);
  check(label + ': draft titles the page 新对话', state.draft && state.title === '新对话', JSON.stringify(state));
  check(label + ': welcome block shows in the empty thread', state.welcome === true, JSON.stringify(state));
  check(label + ': draft does not take a sidebar row', state.rows.every(r => r !== '空白对话' && !/新对话/.test(r)), JSON.stringify(state.rows));
}

const AUDIT_VIEWS = [
  '/index.html?view=chat&chat=digest&lang=zh',
  '/index.html?view=agents&lang=zh',
  '/index.html?view=apps&lang=zh',
  '/index.html?view=schedules&lang=zh',
  '/index.html?view=settings&tab=account&lang=zh',
  '/index.html?view=settings&tab=engines&lang=zh',
  '/index.html?view=settings&tab=access&lang=zh',
  '/index.html?view=settings&tab=devices&lang=zh',
  '/index.html?view=settings&tab=notify&lang=zh',
  '/index.html?view=settings&tab=connectors&lang=zh',
  '/index.html?view=settings&tab=channels&lang=zh'
];
async function controlAuditChecks(width, label) {
  for (const url of AUDIT_VIEWS) {
    await open(url, width);
    const scan = await evalJs(`(() => {
      const banned = /本机|这台电脑|这台机器|undefined|NaN/;
      const vw = innerWidth, overflow = [];
      document.querySelectorAll('button,input,select,textarea,.nav-item,.pill,.card,.tool,.thoughts,.decision').forEach((el) => {
        const r = el.getBoundingClientRect();
        if (r.width && r.right > vw + 1) overflow.push(el.tagName + '.' + (el.className || '').toString().slice(0, 24));
      });
      const m = (document.body.innerText || '').match(banned);
      return { banned: m ? m[0] : null, overflow, vw };
    })()`);
    check(label + ' ' + url.split('view=')[1].split('&')[0] + ': no banned copy or undefined', !scan.banned, JSON.stringify(scan.banned));
    check(label + ' ' + url.split('view=')[1].split('&')[0] + ': controls stay in the viewport', scan.overflow.length === 0, JSON.stringify(scan.overflow));
  }
}

async function settingsChecks(width, label) {
  await open('/index.html?view=settings&tab=devices&lang=zh', width);
  const cloud = await evalJs(`(() => { const c = [...document.querySelectorAll('.setting')].find(r => /云服务|已连接|连接服务器/.test(r.textContent)); return c ? c.textContent : null; })()`);
  check(label + ': devices tab has the cloud service section', !!cloud, JSON.stringify(cloud));
  const fold = await evalJs(`(() => { const f = document.querySelector('details.sessions-fold'); return f ? { open: f.open, rows: document.querySelectorAll('.session-row').length } : null; })()`);
  check(label + ': sessions fold lists devices', !!fold && fold.rows >= 1, JSON.stringify(fold));
  await evalJs(`(() => { const f = document.querySelector('details.sessions-fold'); const s = f && f.querySelector('summary'); if (s) s.click(); })()`);
  const expanded = await evalJs(`document.querySelector('details.sessions-fold').open`);
  check(label + ': sessions fold expands on tap', expanded === true, String(expanded));
  await evalJs(`(() => { const b = [...document.querySelectorAll('.session-row button')].find(x => /下线|Sign out/.test(x.textContent)); if (b) b.click(); })()`);
  await sleep(300);
  const stillOpen = await evalJs(`document.querySelector('details.sessions-fold').open`);
  check(label + ': sessions fold stays expanded after sign-out', stillOpen === true, String(stillOpen));
}

async function notifyChecks(width, label) {
  await open('/index.html?view=settings&tab=notify&lang=zh', width);
  // Simulate the Core returning quiet hours on; the period and exemption
  // controls follow.
  await evalJs(`liveSettings = { 'notify.quiet': true, 'notify.quietStart': '23:00', 'notify.quietEnd': '08:00' }; renderSettings();`);
  const state = await evalJs(`(() => {
    const times = [...document.querySelectorAll('.quiet-time')].map(t => t.value);
    const impRow = [...document.querySelectorAll('.setting')].find(r => { const l = r.querySelector('.l'); return l && /重要事件/.test(l.textContent); });
    const important = impRow ? impRow.querySelector('.switch input').checked : null;
    const labels = [...document.querySelectorAll('.setting .l')].map(x => x.textContent.trim());
    return { times, important, labels };
  })()`);
  check(label + ': quiet period shows start and end times', state.times.length === 2 && state.times[0] === '23:00' && state.times[1] === '08:00', JSON.stringify(state));
  check(label + ': important-events toggle defaults on', state.important === true, JSON.stringify(state));
}

async function liveProbeBoot() {
  // The shell treats window.glaze as the live Core marker. Inject it before
  // app.js so these probes drive the real fetch paths against the mock server.
  const injected = await send('Page.addScriptToEvaluateOnNewDocument', { source: 'window.glaze = {};' });
  return injected.result.identifier;
}

async function sessionUndoChecks() {
  const sid = await liveProbeBoot();
  await fetch(base + '/api/__reset', { method: 'POST' });
  try {
    await open('/index.html?view=settings&tab=devices&lang=zh', 390);
    await sleep(300);
    await evalJs(`(() => { const f = document.querySelector('details.sessions-fold'); const s = f && f.querySelector('summary'); if (s) s.click(); })()`);
    await sleep(150);
    const rows = await evalJs(`(() => [...document.querySelectorAll('.session-row')].map(r => ({
      txt: r.querySelector('.l1').textContent.trim(),
      offline: !!r.querySelector('.pill.offline'),
      btn: r.querySelector('button') ? r.querySelector('button').textContent.trim() : null
    })))()`);
    check('devices: mock sessions render on the devices tab', Array.isArray(rows) && rows.length >= 2, JSON.stringify(rows));

    await evalJs(`(() => { const row = [...document.querySelectorAll('.session-row')].find(r => /下线/.test(r.querySelector('button')?.textContent || '')); if (row) row.querySelector('button').click(); })()`);
    await sleep(300);
    const toast = await evalJs(`(() => { const t = document.querySelector('.toast'); return t ? { msg: t.querySelector('.msg').textContent.trim(), action: t.querySelector('button') ? t.querySelector('button').textContent.trim() : null } : null; })()`);
    check('sign-out toast offers 撤销 undo', !!toast && /撤销/.test(toast.action || ''), JSON.stringify(toast));

    await evalJs(`(() => { const b = [...document.querySelectorAll('.toast button')].find(x => /撤销/.test(x.textContent)); if (b) b.click(); })()`);
    await sleep(300);
    const after = await evalJs(`(() => [...document.querySelectorAll('.session-row')].map(r => ({
      txt: r.querySelector('.l1').textContent.trim(), offline: !!r.querySelector('.pill.offline')
    })))()`);
    const state = await evalJs(`fetch('/api/__mock').then(r => r.json())`);
    check('undo calls sessions/reopen', !!state && state.reopenCalls && state.reopenCalls.length > 0, JSON.stringify(state && state.reopenCalls));
    check('restored session shows no 已下线 pill', Array.isArray(after) && after.every(r => !r.offline), JSON.stringify(after));
  } finally {
    if (sid) await send('Page.removeScriptToEvaluateOnNewDocument', { identifier: sid });
  }
}

async function appsStatusChecks() {
  const sid = await liveProbeBoot();
  await fetch(base + '/api/__reset', { method: 'POST' });
  try {
    await open('/index.html?view=apps&lang=zh', 1280);
    await sleep(300);
    const list = await evalJs(`(() => [...document.querySelectorAll('#appsList .row-item')].map(r => ({
      name: r.querySelector('.name')?.textContent.trim(),
      pill: r.querySelector('.pill')?.textContent.trim() || null,
      line: [...r.querySelectorAll('.l2')].map(x => x.textContent.trim()).join(' / ')
    })))()`);
    const waiting = (list || []).find(a => /备忘整理/.test(a.name || ''));
    check('waiting app second line reads 等待节点上线', !!waiting && /等待节点上线/.test(waiting.line || ''), JSON.stringify(waiting));

    await evalJs(`(() => { const r = [...document.querySelectorAll('#appsList .row-item')].find(x => /站会抽签/.test(x.textContent)); if (r) r.click(); })()`);
    await sleep(300);
    const retry = await evalJs(`(() => { const b = [...document.querySelectorAll('#appFrame button')].find(x => /重试/.test(x.textContent)); return b ? b.textContent.trim() : null; })()`);
    check('failed app retry button reads 制作失败 · 重试', !!retry && /制作失败/.test(retry), retry);

    await evalJs(`(() => { const b = [...document.querySelectorAll('#appFrame button')].find(x => /重试/.test(x.textContent)); if (b) b.click(); })()`);
    await sleep(300);
    const state = await evalJs(`fetch('/api/__mock').then(r => r.json())`);
    check('retry calls apps/retry', !!state && state.retryCalls && state.retryCalls.length > 0, JSON.stringify(state && state.retryCalls));
  } finally {
    if (sid) await send('Page.removeScriptToEvaluateOnNewDocument', { identifier: sid });
  }
}

async function staticCopyChecks() {
  // Regression for #109: an aborted init must not leave the sidebar / nav /
  // buttons blank. The copy lives in the static HTML, and each render step is
  // fault-isolated. A script injected before app.js aborts one render; we then
  // assert the static labels still carry text and the shell finished loading
  // (rawFetch is bound at script completion).
  const injected = await send('Page.addScriptToEvaluateOnNewDocument', {
    source: "window.__troupeBreakRender = 'renderAgents';"
  });
  const scriptId = injected.result && injected.result.identifier;
  try {
    await open('/index.html?view=chat&lang=zh', 1280);
    const labels = await evalJs(`(() => {
      const pick = (sel) => { const el = document.querySelector(sel); return el ? el.textContent.trim() : null; };
      return {
        newChat: pick('#newChat span'),
        agentsLabel: pick('.section-label .grow, .section-label > span'),
        convsLabel: [...document.querySelectorAll('.section-label')].map(s => s.textContent.trim()).join('|'),
        nav: [...document.querySelectorAll('.sidebar .nav-item .grow')].map(s => s.textContent.trim()),
        workspace: pick('#workspaceName'),
        lang: pick('#langToggle')
      };
    })()`);
    const all = [labels.newChat, labels.agentsLabel, labels.workspace, labels.lang].concat(labels.nav || []);
    const nonEmpty = all.every((t) => t && t.length > 0);
    check('sidebar/nav static labels survive a broken render', nonEmpty, JSON.stringify(labels));
    check('conversation section label is present', !!(labels.convsLabel && /对话/.test(labels.convsLabel)), JSON.stringify(labels));
    const fetchType = await evalJs('typeof rawFetch');
    check('shell finished loading (rawFetch bound)', fetchType === 'function', fetchType);
  } finally {
    if (scriptId) await send('Page.removeScriptToEvaluateOnNewDocument', { identifier: scriptId });
  }
}

try {
  await agentMenuFlow(1280, 'desktop 1280');
  await agentMenuFlow(390, 'phone 390');
  await chatChecks(1280, 'desktop 1280');
  await chatChecks(390, 'phone 390');
  await toolExpandChecks(1280, 'desktop 1280');
  await toolExpandChecks(390, 'phone 390');
  await decisionChecks(1280, 'desktop 1280');
  await decisionChecks(390, 'phone 390');
  await headerTwoLineChecks(390, 'phone 390');
  await headerTwoLineChecks(360, 'phone 360');
  await appsChecks(1280, 'desktop 1280');
  await appsChecks(390, 'phone 390');
  await welcomeChecks(1280, 'desktop 1280');
  await welcomeChecks(390, 'phone 390');
  await settingsChecks(1280, 'desktop 1280');
  await settingsChecks(390, 'phone 390');
  await notifyChecks(1280, 'desktop 1280');
  await notifyChecks(390, 'phone 390');
  await controlAuditChecks(1280, 'desktop 1280');
  await controlAuditChecks(390, 'phone 390');
  await sessionUndoChecks();
  await appsStatusChecks();
  await staticCopyChecks();
} finally {
  ws.close();
  proc.kill();
  server.close();
}

let failed = 0;
for (const c of checks) {
  if (c.ok) console.log('PASS ' + c.name + (c.detail ? ' — ' + c.detail : ''));
  else { failed++; console.log('FAIL ' + c.name + (c.detail ? ' — ' + c.detail : '')); }
}

if (failed) {
  console.error('\n' + failed + ' check(s) failed.');
  process.exit(1);
}
console.log('\nAll ' + checks.length + ' UI click checks passed.');
