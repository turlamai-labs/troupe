'use strict';

// Troupe prototype shell — fixture-driven and offline. It demonstrates the
// interaction contract for the core screens (conversation, members, watch,
// ledger, settings) on desktop and phone widths. Nothing here talks to a
// network. Review entry: ?view=chat|members|watch|ledger|settings, ?lang=en,
// ?theme=dark|light, ?chat=<id>, ?demo=working|error|offline, ?panel=1.
// Tokens live in shared.css only.

var lang = 'zh';
var $ = function (id) { return document.getElementById(id); };
function L(zh, en) { return lang === 'zh' ? zh : en; }
function S(pair) { return pair ? (lang === 'zh' ? pair.zh : pair.en) : ''; }
function h(tag, cls, text) {
  var e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = text;
  return e;
}
function icon(name) {
  var s = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  s.setAttribute('fill', 'none'); s.setAttribute('stroke', 'currentColor');
  s.setAttribute('viewBox', '0 0 24 24'); s.setAttribute('width', '16'); s.setAttribute('height', '16');
  s.setAttribute('stroke-width', '1.6'); s.setAttribute('stroke-linecap', 'round');
  s.setAttribute('stroke-linejoin', 'round'); s.setAttribute('aria-hidden', 'true');
  var u = document.createElementNS('http://www.w3.org/2000/svg', 'use');
  u.setAttribute('href', '#i-' + name); s.appendChild(u);
  return s;
}
function pill(state, label) { var p = h('span', 'pill ' + state); p.appendChild(document.createTextNode(label)); return p; }
function tag(text, mono) { return h('span', 'tag' + (mono ? ' mono' : ''), text); }
function setStatus(text) { $('statusBar').textContent = text; }

// ---- fixtures ----------------------------------------------------------------
var CAPS = {
  bg: { zh: '后台任务', en: 'Background tasks' }, schedule: { zh: '定时运行', en: 'Schedules' },
  'ask-agent': { zh: '请其他成员帮忙', en: 'Ask other members' }, 'ask-you': { zh: '向你提问', en: 'Ask you' },
  artifacts: { zh: '产出文件', en: 'Artifacts' }, apps: { zh: '做网页应用', en: 'Build apps' },
  skills: { zh: '自己写技能', en: 'Write its own skills' }, 'make-agent': { zh: '新建成员', en: 'Create members' },
  act: { zh: '代你操作', en: 'Act for you' }
};
var agents = [
  { id: 'stagehand', name: 'Stagehand', initial: 'S', builtIn: true, engine: 'Claude Code', model: 'Opus', state: 'needs',
    role: { zh: '运营：日程、日报、发布', en: 'Operations: schedules, digests, releases' },
    instructions: { zh: '你负责日常运转：每个工作日早上整理前一天的进展；发布前检查测试结果，切换流量前必须等用户确认。文件统一放在 notes/ 目录。', en: 'You keep things running: every weekday morning compile the previous day\'s progress; before a release check the test results and always wait for the user to confirm before switching traffic. Files go under notes/.' },
    caps: { bg: true, schedule: true, 'ask-agent': true, 'ask-you': true, artifacts: true, apps: false, skills: true, 'make-agent': false, act: false },
    skills: ['gh', 'git', 'daily-digest'], conns: ['GitHub', '飞书'], memory: '~/.local/share/troupe/stagehand/memory' },
  { id: 'reviewer', name: 'Reviewer', initial: 'R', engine: 'Claude Code', model: 'Sonnet', state: 'working',
    role: { zh: '代码评审与测试', en: 'Code review and tests' },
    instructions: { zh: '收到评审请求后只读代码并运行测试，不修改文件；结论写成通过、不通过或需要人决定，并说明依据。', en: 'On a review request read the code and run the tests without changing files; conclude with pass, fail or needs a human, and say why.' },
    caps: { bg: true, schedule: false, 'ask-agent': false, 'ask-you': false, artifacts: true, apps: false, skills: false, 'make-agent': false, act: false },
    skills: ['raco-test', 'gh'], conns: ['GitHub'], memory: '~/.local/share/troupe/reviewer/memory' },
  { id: 'scout', name: 'Scout', initial: 'C', engine: '内置引擎', model: 'DeepSeek', state: 'idle',
    role: { zh: '调研：依赖、资料、对比', en: 'Research: dependencies, sources, comparisons' },
    instructions: { zh: '查资料先找一手来源，结论附链接；找不到可靠来源就直说，不猜。', en: 'Look for primary sources first and attach links; when none is reliable say so instead of guessing.' },
    caps: { bg: false, schedule: true, 'ask-agent': false, 'ask-you': true, artifacts: true, apps: false, skills: true, 'make-agent': false, act: false },
    skills: ['web-search', 'deps'], conns: [], memory: '~/.local/share/troupe/scout/memory' },
  { id: 'writer', name: 'Writer', initial: 'W', engine: 'Codex', model: '—', state: 'offline',
    role: { zh: '文案与发布', en: 'Copy and publishing' },
    instructions: { zh: '把文档改写给外部读者看；发布前给用户看一遍。', en: 'Rewrite documents for outside readers; show the user before publishing.' },
    caps: { bg: false, schedule: false, 'ask-agent': false, 'ask-you': true, artifacts: true, apps: false, skills: false, 'make-agent': false, act: false },
    skills: [], conns: [], memory: '~/.local/share/troupe/writer/memory' }
];
function agentById(id) { return agents.filter(function (a) { return a.id === id; })[0]; }

var convs = [
  { id: 'digest', agent: 'stagehand', title: { zh: '整理昨天的 PR 日报', en: 'Digest of yesterday\'s PRs' }, time: '14:03', state: 'needs' },
  { id: 'build', agent: 'reviewer', title: { zh: '修复构建', en: 'Fix the build' }, time: '13:58', state: 'failed' },
  { id: 'deps', agent: 'scout', title: { zh: '依赖周报', en: 'Weekly dependency report' }, time: '昨天', state: 'idle' },
  { id: 'release', agent: 'stagehand', title: { zh: '发布 0.3.0 到预发', en: 'Release 0.3.0 to staging' }, time: '昨天', state: 'idle' }
];

var threads = {
  digest: [
    { type: 'user', text: { zh: '看一下昨天合进 main 的 PR，整理一份日报。', en: 'Look at the PRs merged into main yesterday and write a digest.' } },
    { type: 'agent', text: { zh: '好，我先列出昨天的提交和合并记录。', en: 'Sure. First the commits and merges from yesterday.' } },
    { type: 'tool', cmd: 'git log --since=yesterday --oneline main', state: 'done', ms: '0.4s',
      out: 'a1f2c9e release: 0.3.0 to staging\n9b8c7d1 fix: settings file falls back to defaults\n7c6d5e4 feat: signed update feed' },
    { type: 'tool', cmd: 'gh pr list --state merged --limit 20 --json number,title', state: 'done', ms: '1.1s',
      out: '[{"number":412,"title":"Signed update feed"},{"number":409,"title":"Settings fallback"}]' },
    { type: 'handoff', to: 'reviewer', text: { zh: '请 <b>Reviewer</b> 复核 #412 没过的测试', en: 'Asked <b>Reviewer</b> to check the failing test in #412' }, done: true },
    { type: 'agent', text: { zh: '#412 的集成测试没过。Reviewer 跑了一遍，是测试夹具过期，不是代码问题，已经一起修掉了。', en: 'The integration test in #412 failed. Reviewer reran it: the fixture was stale, not the code, and it is fixed now.' } },
    { type: 'decision', kind: 'ask', answered: '带上，写清楚建议', q: { zh: '日报里要不要写上 #412 测试失败的原因和建议？', en: 'Should the digest say why the #412 test failed and what to do?' }, options: ['带上，写清楚建议', '只写结果'] },
    { type: 'agent', text: { zh: '日报写好了，一共 2 个 PR、1 条需要跟进的事。', en: 'The digest is ready: 2 PRs and one follow-up.' } },
    { type: 'artifact', name: 'notes/digest-2026-12-24.md', kind: { zh: 'Markdown · 2.1 KB', en: 'Markdown · 2.1 KB' } },
    { type: 'decision', kind: 'confirm', id: 'd2', q: { zh: '把日报发到团队的 #daily 频道吗？', en: 'Post the digest to the team\'s #daily channel?' },
      detail: { zh: '连接：飞书 · 群 #daily\n内容：1 条消息，带附件 notes/digest-2026-12-24.md', en: 'Connector: Lark · group #daily\nContent: 1 message with the attachment notes/digest-2026-12-24.md' },
      options: [{ t: { zh: '确认发送', en: 'Send' }, v: 'send' }, { t: { zh: '不发', en: "Don't send" }, v: 'no' }], expiry: { zh: '2 小时后没人处理会自动取消。', en: 'Cancelled automatically after 2 hours.' } }
  ],
  build: [
    { type: 'user', text: { zh: '构建挂了，修一下。', en: 'The build is broken, fix it.' } },
    { type: 'tool', cmd: 'raco test shared/engine/', state: 'fail', ms: '3m 12s', out: 'raco test: subprocess failed\n  shared/engine/updater-test.rkt: check-equal? failed' },
    { type: 'error', title: { zh: '这一轮没有完成', en: 'This turn did not finish' }, text: { zh: '引擎 10 分钟没有响应，已停止。你发的消息还在，可以直接重试。', en: 'The engine stopped responding for 10 minutes and was stopped. Your message is still here; retry when ready.' } }
  ],
  deps: [
    { type: 'agent', text: { zh: '本周 3 个依赖有新版本，其中 crypto 的新版本改了工厂初始化方式，建议先不升。', en: 'Three dependencies have new versions this week. The new crypto release changes factory setup; hold off on that one.' } },
    { type: 'artifact', name: 'notes/deps-week51.md', kind: { zh: 'Markdown · 1.4 KB', en: 'Markdown · 1.4 KB' } }
  ],
  release: [
    { type: 'agent', text: { zh: '预发已经部署好，健康检查通过。切流量之前等你确认。', en: 'Staging is deployed and the health check passes. Waiting for your confirmation before switching traffic.' } },
    { type: 'decision', kind: 'confirm', answered: { zh: '确认切换', en: 'Switch' }, q: { zh: '把预发流量切到 0.3.0 吗？', en: 'Switch staging traffic to 0.3.0?' }, options: [{ t: { zh: '确认切换', en: 'Switch' }, v: 'y' }, { t: { zh: '再等等', en: 'Wait' }, v: 'n' }] }
  ]
};

var schedules = [
  { name: { zh: '早报', en: 'Morning digest' }, agent: 'stagehand', when: { zh: '每个工作日 09:00', en: 'Weekdays at 09:00' }, next: '明天 09:00', last: { state: 'ok', text: { zh: '今天 · 已完成', en: 'Today · done' } } },
  { name: { zh: '检查依赖更新', en: 'Check dependency updates' }, agent: 'scout', when: { zh: '每周一 08:00', en: 'Mondays at 08:00' }, next: '周一 08:00', last: { state: 'failed', text: { zh: '12-22 · 失败：GitHub 限流', en: 'Dec 22 · failed: GitHub rate limit' } } },
  { name: { zh: '备份校验', en: 'Backup check' }, agent: 'stagehand', when: { zh: '每天 02:00', en: 'Every day at 02:00' }, next: '今晚 02:00', last: { state: 'ok', text: { zh: '今天 · 已完成', en: 'Today · done' } } }
];
var bgTasks = [
  { name: { zh: '跑完整测试套件', en: 'Run the full test suite' }, agent: 'reviewer', started: '14:02', state: 'working', note: { zh: '约 6 分钟', en: 'about 6 min' } },
  { name: { zh: '重建文档站', en: 'Rebuild the docs site' }, agent: 'stagehand', started: '13:40', state: 'done' }
];
var ledger = [
  { t: '14:03:12', agent: 'reviewer', conv: 'digest', doing: { zh: '运行 raco test', en: 'running raco test' }, files: ['shared/engine/updater-test.rkt', 'shared/engine/ops.rkt'], state: 'working' },
  { t: '14:01:40', agent: 'stagehand', conv: 'digest', doing: { zh: '写日报', en: 'writing the digest' }, files: ['notes/digest-2026-12-24.md'], state: 'working' },
  { t: '13:52:08', agent: 'scout', conv: 'deps', doing: { zh: '读取依赖清单', en: 'reading the dependency list' }, files: ['VERSION'], state: 'done' }
];

// ---- language / theme ---------------------------------------------------------
function applyLang() {
  document.documentElement.lang = lang === 'zh' ? 'zh-CN' : 'en';
  document.querySelectorAll('[data-zh]').forEach(function (e) { e.textContent = e.getAttribute(lang === 'zh' ? 'data-zh' : 'data-en'); });
  document.querySelectorAll('[data-zh-placeholder]').forEach(function (e) { e.setAttribute('placeholder', e.getAttribute(lang === 'zh' ? 'data-zh-placeholder' : 'data-en-placeholder')); });
  $('langToggle').textContent = lang === 'zh' ? 'EN' : '中文';
  $('themeToggle').setAttribute('aria-label', L('切换浅色/深色外观', 'Switch light/dark appearance'));
  $('protoNote').textContent = L('原型 · 固定样例数据', 'Prototype · fixture data');
  document.title = 'Troupe';
  renderRecent(); renderChatHead(); renderThread(); renderMembers(); renderWatch(); renderLedger(); renderSettings();
  setStatus(L('就绪', 'Ready'));
}
var darkQuery = window.matchMedia('(prefers-color-scheme: dark)');
function effectiveDark() {
  var pinned = document.documentElement.getAttribute('data-theme');
  return pinned ? pinned === 'dark' : darkQuery.matches;
}
function syncThemeIcons() {
  var dark = effectiveDark();
  $('iconMoon').style.display = dark ? '' : 'none';
  $('iconSun').style.display = dark ? 'none' : '';
}
(function initTheme() {
  var root = document.documentElement, stored = null;
  try { stored = localStorage.getItem('troupe-proto-theme'); } catch (e) {}
  if (stored === 'light' || stored === 'dark') root.setAttribute('data-theme', stored);
  syncThemeIcons();
  darkQuery.addEventListener('change', syncThemeIcons);
  $('themeToggle').addEventListener('click', function () {
    var next = effectiveDark() ? 'light' : 'dark';
    root.setAttribute('data-theme', next);
    try { localStorage.setItem('troupe-proto-theme', next); } catch (e) {}
    syncThemeIcons();
  });
})();

// ---- navigation -----------------------------------------------------------------
var VIEWS = ['chat', 'members', 'watch', 'ledger', 'settings'];
var current = { view: 'chat', chat: 'digest', narrow: window.matchMedia('(max-width: 720px)').matches, open: false };
function show(view, opts) {
  if (VIEWS.indexOf(view) < 0) view = 'chat';
  current.view = view;
  if (opts && opts.chat) { current.chat = opts.chat; current.open = true; }
  if (view === 'chat') current.open = true;
  VIEWS.forEach(function (v) {
    var nav = document.querySelector('.nav-item[data-view="' + v + '"]');
    if (nav) { if (v === view) nav.setAttribute('aria-current', 'page'); else if (v !== 'settings' || view !== 'settings') nav.removeAttribute('aria-current'); }
    var el = $('view' + v.charAt(0).toUpperCase() + v.slice(1));
    if (el) el.hidden = v !== view;
  });
  syncLayout();
  if (view === 'chat') { renderChatHead(); renderThread(); }
}
function syncLayout() {
  // Phone: the sidebar is the root; opening something pushes it away.
  var sideVisible = !current.narrow || !current.open;
  $('sidebar').classList.toggle('pushed', !sideVisible);
  $('main').classList.toggle('root-hidden', !sideVisible ? false : false);
  $('main').style.display = sideVisible && current.narrow ? 'none' : '';
  if (!current.narrow) $('main').style.display = '';
}
document.querySelectorAll('.nav-item[data-view]').forEach(function (b) {
  b.addEventListener('click', function () {
    var v = b.getAttribute('data-view');
    if (v === 'chat') show('chat'); else { current.open = true; show(v); }
  });
});
$('backBtn').addEventListener('click', function () { current.open = false; syncLayout(); });
// Phone back buttons on the other pages.
[['viewMembers', 'mName'], ['viewWatch', 'h1'], ['viewLedger', 'h1'], ['viewSettings', 'h1']].forEach(function (p) {
  var head = $(p[0]).querySelector('.page-head');
  if (!head) return;
  var b = h('button', 'quiet icon-btn back'); b.setAttribute('aria-label', 'Back'); b.appendChild(icon('back'));
  b.style.display = 'none'; b.style.marginLeft = '-8px';
  head.insertBefore(b, head.firstChild);
  b.addEventListener('click', function () { current.open = false; syncLayout(); });
});
window.matchMedia('(max-width: 720px)').addEventListener('change', function (e) { current.narrow = e.matches; syncLayout(); });
(function stylePhoneBacks() {
  var css = document.createElement('style');
  css.textContent = '@media (max-width: 720px){.page-head .back{display:inline-flex !important}}';
  document.head.appendChild(css);
})();

// ---- sidebar recent list ----------------------------------------------------------
function renderRecent() {
  var box = $('recent'); box.textContent = '';
  convs.forEach(function (c) {
    var b = h('button', 'conv'); b.setAttribute('role', 'listitem');
    b.setAttribute('aria-current', current.view === 'chat' && current.chat === c.id ? 'true' : 'false');
    var a = agentById(c.agent);
    b.appendChild(h('span', 'avatar' + (a.builtIn ? ' accent' : ''), a.initial));
    b.appendChild(h('span', 'title', S(c.title)));
    var st = h('span', 'state ' + (c.state === 'needs' ? 'needs' : ''));
    st.title = stateLabel(c.state);
    st.appendChild(icon(c.state === 'working' ? 'clock' : c.state === 'needs' ? 'dot' : c.state === 'failed' ? 'alert' : 'chevron'));
    b.appendChild(st);
    b.appendChild(h('span', 'time', c.time));
    b.addEventListener('click', function () { show('chat', { chat: c.id }); });
    box.appendChild(b);
  });
  var needs = convs.filter(function (c) { return c.state === 'needs'; }).length;
  var active = convs.filter(function (c) { return c.state === 'working'; }).length + agents.filter(function (a) { return a.state === 'working'; }).length;
  $('nNeeds').textContent = String(needs); $('nNeeds').hidden = needs === 0;
  $('nActive').textContent = String(active);
}
function stateLabel(s) {
  return { working: L('工作中', 'Working'), needs: L('等你回答', 'Waiting for you'), failed: L('上一轮失败', 'Last turn failed'), idle: L('空闲', 'Idle') }[s];
}

// ---- conversation -----------------------------------------------------------------
var convState = {}; // per conversation: working | idle | offline
function chatAgent() { return agentById(agentById(current.chat) && convById(current.chat).agent); }
function convById(id) { return convs.filter(function (c) { return c.id === id; })[0]; }
function renderChatHead() {
  var c = convById(current.chat), a = agentById(c.agent);
  $('chatAvatar').textContent = a.initial; $('chatAvatar').className = 'avatar lg' + (a.builtIn ? ' accent' : '');
  $('chatName').textContent = a.name;
  $('chatEngine').textContent = a.engine + (a.model && a.model !== '—' ? ' · ' + a.model : '');
  $('toName').textContent = a.name;
  var toAv = $('composer').querySelector('.to .avatar'); toAv.textContent = a.initial; toAv.className = 'avatar' + (a.builtIn ? ' accent' : '');
  var input = $('input'); input.setAttribute('aria-label', L('给 ' + a.name + ' 发消息', 'Message ' + a.name));
  input.setAttribute('data-zh-placeholder', '给 ' + a.name + ' 发消息'); input.setAttribute('data-en-placeholder', 'Message ' + a.name);
  input.placeholder = L('给 ' + a.name + ' 发消息', 'Message ' + a.name);
  var st = convState[c.id] || (c.state === 'failed' ? 'failed' : 'idle');
  var pending = threads[c.id].some(function (it) { return it.type === 'decision' && !it.answered; });
  var text = st === 'working' ? L('工作中', 'Working') : st === 'offline' ? L('离线', 'Offline') : pending ? L('等你回答', 'Waiting for you') : L('空闲', 'Idle');
  var wrap = $('chatState'); wrap.className = 'state' + (st === 'working' ? '' : pending ? ' needs' : '');
  wrap.querySelector('.dot').className = 'dot' + (st === 'working' ? ' working' : '');
  $('chatStateText').textContent = text;
  // Composer: a pending decision is answered in its card, not here.
  var blocked = pending;
  $('composer').classList.toggle('blocked', blocked);
  $('composer').querySelector('textarea').disabled = blocked;
  $('sendBtn').disabled = blocked || st === 'working';
  $('stopBtn').hidden = st !== 'working';
  $('composerHint').className = 'hint' + (blocked ? ' warn' : '');
  $('composerHint').textContent = blocked ? L('先回答上面的问题', 'Answer the question above first')
    : st === 'working' ? L('工作中，发送的内容会排在下一轮', 'Working; a message queues for the next turn')
    : st === 'offline' ? L('离线，恢复后送达', 'Offline; delivered when back')
    : '';
  $('queueNote').hidden = !queueNoteText; $('queueNote').textContent = queueNoteText;
}
var queueNoteText = '';

function elTool(it) {
  var d = h('details', 'tool');
  var s = document.createElement('summary');
  s.appendChild(icon('terminal'));
  s.appendChild(h('span', 'cmd', it.cmd));
  var r = h('span', 'result ' + (it.state === 'fail' ? 'fail' : it.state === 'running' ? 'running' : ''));
  r.textContent = it.state === 'done' ? L('完成 · ', 'done · ') + it.ms : it.state === 'fail' ? L('失败 · ', 'failed · ') + it.ms : L('运行中…', 'running…');
  s.appendChild(r);
  d.appendChild(s);
  if (it.out) d.appendChild(h('pre', null, it.out));
  return d;
}
function elArtifact(it) {
  var b = h('button', 'artifact');
  b.appendChild(icon('file'));
  var n = h('span', 'n'); n.appendChild(h('span', 'name', it.name)); n.appendChild(h('span', 'kind', S(it.kind)));
  b.appendChild(n);
  b.appendChild(h('span', 'open', L('打开', 'Open')));
  b.addEventListener('click', function () { openDetail(it.name); setStatus(L('已打开 ', 'Opened ') + it.name); });
  return b;
}
function elDecision(it) {
  var d = h('div', 'decision ' + (it.kind === 'confirm' ? 'confirm ' : '') + (it.answered ? 'answered' : ''));
  var kind = h('span', 'kind'); kind.appendChild(icon(it.kind === 'confirm' ? 'alert' : 'chat'));
  kind.appendChild(document.createTextNode(it.kind === 'confirm' ? L('需要你确认', 'Confirm') : L('成员问你', 'Asked you')));
  d.appendChild(kind);
  var q = h('div', 'q'); q.textContent = S(it.q);
  if (it.detail) q.appendChild(h('div', 'detail', S(it.detail)));
  d.appendChild(q);
  if (it.answered) {
    var ans = h('div', 'answer'); ans.appendChild(icon('check'));
    var aa = h('span', 'a'); aa.textContent = typeof it.answered === 'string' ? L(it.answered, it.answeredEn || it.answered) : S(it.answered);
    ans.appendChild(aa); ans.appendChild(h('span', 'expiry', L('已回答', 'answered')));
    d.appendChild(ans);
  } else {
    var opts = h('div', 'options');
    it.options.forEach(function (o, i) {
      var label = typeof o === 'string' ? o : S(o.t);
      var b = h('button', i === 0 ? 'primary' : '', label);
      b.addEventListener('click', function () { answer(d, it, label); });
      opts.appendChild(b);
    });
    d.appendChild(opts);
    if (it.kind !== 'confirm') {
      var other = h('div', 'other');
      var ta = document.createElement('textarea'); ta.rows = 1; ta.placeholder = L('其他回答…', 'Another answer…');
      ta.setAttribute('aria-label', L('其他回答', 'Another answer'));
      var sb = h('button', '', L('回答', 'Answer'));
      sb.addEventListener('click', function () { var v = ta.value.trim(); if (v) answer(d, it, v); });
      ta.addEventListener('keydown', function (e) { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); sb.click(); } });
      other.appendChild(ta); other.appendChild(sb); d.appendChild(other);
    }
    d.appendChild(h('div', 'expiry', it.expiry ? S(it.expiry) : L('没人回答会一直等，直到你回来。', 'Waits until you come back.')));
  }
  return d;
}
function answer(node, it, label) {
  it.answered = label;
  var fresh = elDecision(it); node.replaceWith(fresh);
  var c = convById(current.chat); c.state = 'idle';
  setStatus(L('已回答：', 'Answered: ') + label);
  renderRecent(); renderChatHead(); renderWatch();
}
function renderThread() {
  var box = $('thread'); box.textContent = '';
  var a = chatAgent(), lastWho = null;
  threads[current.chat].forEach(function (it) {
    if (it.type === 'user') { box.appendChild(elMsg('user', S(it.text), null)); lastWho = 'user'; return; }
    if (it.type === 'agent') { box.appendChild(elMsg('agent', S(it.text), lastWho === 'user' ? a : null)); lastWho = 'agent'; return; }
    lastWho = it.type;
    if (it.type === 'tool') box.appendChild(elTool(it));
    else if (it.type === 'artifact') box.appendChild(elArtifact(it));
    else if (it.type === 'handoff') {
      var ho = h('div', 'handoff'); ho.appendChild(icon('handoff'));
      var b = agentById(it.to); ho.appendChild(h('span', 'avatar' + (b.builtIn ? ' accent' : ''), b.initial));
      ho.insertAdjacentHTML('beforeend', S(it.text));
      if (it.done) ho.appendChild(h('span', 'pill idle', L('已回复', 'replied')));
      box.appendChild(ho);
    } else if (it.type === 'decision') box.appendChild(elDecision(it));
    else if (it.type === 'error') {
      var e = h('div', 'turn-error'); var t = h('div', 't'); t.appendChild(icon('alert')); t.appendChild(document.createTextNode(S(it.title)));
      e.appendChild(t); e.appendChild(h('p', null, S(it.text)));
      var acts = h('div', 'actions');
      var rb = h('button', 'sm', L('重试', 'Retry')); rb.addEventListener('click', function () { retry(); });
      var lb = h('button', 'quiet sm', L('查看日志', 'View log'));
      acts.appendChild(rb); acts.appendChild(lb); e.appendChild(acts); box.appendChild(e);
    }
  });
  var tr = $('transcript'); tr.scrollTop = tr.scrollHeight;
}
function elMsg(who, text, showName) {
  var m = h('div', 'msg ' + who);
  if (who === 'agent' && showName) {
    var w = h('div', 'who'); w.appendChild(h('span', 'avatar' + (showName.builtIn ? ' accent' : ''), showName.initial)); w.appendChild(document.createTextNode(showName.name));
    m.appendChild(w);
  }
  m.appendChild(h('div', 'body', text));
  return m;
}
function retry() {
  var c = convById(current.chat);
  threads[c.id] = threads[c.id].filter(function (it) { return it.type !== 'error'; });
  c.state = 'working'; convState[c.id] = 'working';
  setStatus(L('已重新开始', 'Retried')); renderThread(); renderChatHead(); renderRecent();
  setTimeout(function () { convState[c.id] = 'idle'; c.state = 'idle'; renderChatHead(); renderRecent(); }, 1500);
}

// Send: fixture turn — working → one tool call → reply.
var timers = [];
function send(text) {
  var c = convById(current.chat);
  threads[c.id].push({ type: 'user', text: { zh: text, en: text } });
  convState[c.id] = 'working'; c.state = 'working';
  $('input').value = ''; autosize();
  renderThread(); renderChatHead(); renderRecent();
  var a = chatAgent();
  threads[c.id].push({ type: 'agent', text: { zh: '收到，我先看一下。', en: 'Got it, taking a look.' } });
  var tool = { type: 'tool', cmd: (a.engine === 'Codex' ? 'codex' : 'troupe') + ' run --conversation ' + c.id, state: 'running', ms: '' };
  threads[c.id].push(tool);
  renderThread();
  timers.push(setTimeout(function () { tool.state = 'done'; tool.ms = '0.8s'; renderThread(); }, 900));
  timers.push(setTimeout(function () {
    threads[c.id].push({ type: 'agent', text: { zh: '这件事我做完了。还有别的要处理吗？', en: 'Done with that. Anything else?' } });
    convState[c.id] = 'idle'; c.state = 'idle';
    renderThread(); renderChatHead(); renderRecent();
  }, 1900));
}
function stop() {
  timers.forEach(clearTimeout); timers = [];
  var c = convById(current.chat); convState[c.id] = 'idle'; c.state = 'idle';
  threads[c.id] = threads[c.id].filter(function (it) { return !(it.type === 'tool' && it.state === 'running'); });
  setStatus(L('已停止这一轮', 'Turn stopped')); renderThread(); renderChatHead(); renderRecent();
}
$('sendBtn').addEventListener('click', function () { var v = $('input').value.trim(); if (v) send(v); });
$('input').addEventListener('keydown', function (e) {
  if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); $('sendBtn').click(); }
});
function autosize() { var t = $('input'); t.style.height = 'auto'; t.style.height = Math.min(t.scrollHeight, 200) + 'px'; }
$('input').addEventListener('input', autosize);
$('stopBtn').addEventListener('click', stop);
$('newChat').addEventListener('click', function () {
  var id = 'new-' + Date.now();
  convs.unshift({ id: id, agent: 'stagehand', title: { zh: '新对话', en: 'New conversation' }, time: '', state: 'idle' });
  threads[id] = [];
  show('chat', { chat: id }); setTimeout(function () { $('input').focus(); }, 50);
});

// ---- detail panel (artifact preview) -------------------------------------------
var detailOpen = false;
function openDetail(name) {
  detailOpen = true;
  $('detail').hidden = false; $('chat').classList.add('with-detail'); $('detailName').textContent = name;
  var body = $('detailBody'); body.textContent = '';
  var doc = h('div', 'doc');
  if (/digest/.test(name)) {
    doc.innerHTML = lang === 'zh'
      ? '<h1>12 月 23 日日报</h1><h2>合并</h2><ul><li><code>#409</code> 设置文件损坏时回退到默认值</li><li><code>#412</code> 签名的更新清单</li></ul><h2>需要跟进</h2><p><code>#412</code> 的集成测试一度失败，原因是测试夹具过期。已修正；建议在 CI 里给夹具加一个有效期检查，避免再次过期。</p><table><tr><th>项目</th><th>结果</th></tr><tr><td>合并的 PR</td><td>2</td></tr><tr><td>测试</td><td>全部通过</td></tr><tr><td>待跟进</td><td>1</td></tr></table>'
      : '<h1>Digest, December 23</h1><h2>Merged</h2><ul><li><code>#409</code> Settings fall back to defaults when the file is corrupt</li><li><code>#412</code> Signed update feed</li></ul><h2>Follow-up</h2><p>The integration test in <code>#412</code> failed once because the fixture was stale. It is fixed; consider a fixture expiry check in CI so it cannot go stale again.</p><table><tr><th>Item</th><th>Result</th></tr><tr><td>PRs merged</td><td>2</td></tr><tr><td>Tests</td><td>all pass</td></tr><tr><td>Open follow-ups</td><td>1</td></tr></table>';
  } else {
    doc.innerHTML = lang === 'zh'
      ? '<h1>本周依赖</h1><ul><li><code>crypto</code> 有新版本，改了工厂初始化方式，建议暂不升级</li><li><code>web-server</code> 小版本更新，可直接升</li><li><code>sqlite-table</code> 修正了 Windows 上的路径处理</li></ul>'
      : '<h1>Dependencies this week</h1><ul><li><code>crypto</code> has a release that changes factory setup; hold off</li><li><code>web-server</code> has a patch release; safe to take</li><li><code>sqlite-table</code> fixes path handling on Windows</li></ul>';
  }
  body.appendChild(doc);
  var diff = h('div', 'diff'); diff.style.marginTop = '24px';
  diff.appendChild(h('div', 'hunk', '--- a/VERSION\n+++ b/VERSION\n@@ -1 +1 @@'));
  diff.appendChild(h('div', 'del', '-0.2.0')); diff.appendChild(h('div', 'add', '+0.3.0'));
  body.appendChild(diff);
}
function closeDetail() { detailOpen = false; $('detail').hidden = true; $('chat').classList.remove('with-detail'); $('detailBody').textContent = ''; }
$('detailClose').addEventListener('click', closeDetail);
document.addEventListener('keydown', function (e) { if (e.key === 'Escape' && detailOpen) { closeDetail(); setStatus(L('已关闭预览', 'Preview closed')); } });

// ---- members ------------------------------------------------------------------------
var selectedMember = 'stagehand';
function renderMembers() {
  var box = $('memberList'); box.textContent = '';
  agents.forEach(function (a) {
    var b = h('button', 'row-item'); b.setAttribute('aria-current', a.id === selectedMember ? 'true' : 'false');
    b.appendChild(h('span', 'avatar lg' + (a.builtIn ? ' accent' : ''), a.initial));
    var t = h('span', 't'); var l1 = h('span', 'l1'); l1.appendChild(h('span', 'name', a.name)); if (a.builtIn) l1.appendChild(tag(L('内置', 'built-in')));
    t.appendChild(l1); t.appendChild(h('span', 'l2', S(a.role) + ' · ' + a.engine));
    b.appendChild(t);
    var side = h('span', 'side');
    side.appendChild(pill(a.state === 'needs' ? 'needs' : a.state === 'working' ? 'working' : a.state === 'offline' ? 'offline' : 'idle', agentLabel(a)));
    b.appendChild(side);
    b.addEventListener('click', function () { selectedMember = a.id; renderMembers(); });
    box.appendChild(b);
  });
  var a = agentById(selectedMember);
  $('mAvatar').textContent = a.initial; $('mAvatar').className = 'avatar lg' + (a.builtIn ? ' accent' : '');
  $('mName').textContent = a.name;
  var p = $('mPill'); p.className = 'pill ' + (a.state === 'needs' ? 'needs' : a.state === 'working' ? 'working' : a.state === 'offline' ? 'offline' : 'idle'); p.textContent = agentLabel(a);
  $('mEngineSub').textContent = L('引擎：', 'Engine: ') + a.engine + (a.model !== '—' ? ' · ' + L('模型 ', 'model ') + a.model : '') + (a.state === 'offline' ? ' · ' + L('未登录', 'not signed in') : '');
  $('mInstructions').textContent = S(a.instructions);
  var caps = $('mCaps'); caps.textContent = '';
  Object.keys(CAPS).forEach(function (k) {
    var row = h('div', 'setting');
    var txt = h('span', 'txt'); txt.appendChild(h('div', 'l', CAPS[k][lang === 'zh' ? 'zh' : 'en']));
    var d = { act: L('允许它在界面里替你操作（登录和密钥除外）。建议只给长期信任的成员打开。', 'Lets it act in the app on your behalf (sign-in and secrets excepted). Only for members you trust.'), apps: L('成员可以做出带后端的网页应用。', 'The member can build web apps, with a backend.'), 'make-agent': L('成员可以自己新建成员。', 'The member can create further members.') }[k];
    if (d) txt.appendChild(h('div', 'd', d));
    row.appendChild(txt);
    var sw = h('label', 'switch'); var inp = document.createElement('input'); inp.type = 'checkbox'; inp.checked = a.caps[k]; inp.setAttribute('aria-label', CAPS[k].en);
    inp.addEventListener('change', function () { a.caps[k] = inp.checked; setStatus(L(a.name + ' 的「' + CAPS[k].zh + '」已' + (inp.checked ? '打开' : '关闭'), a.name + ': ' + CAPS[k].en + (inp.checked ? ' on' : ' off'))); });
    sw.appendChild(inp); sw.appendChild(h('span', null, inp.checked ? L('开', 'On') : L('关', 'Off')));
    row.appendChild(sw); caps.appendChild(row);
  });
  var sk = $('mSkills'); sk.textContent = '';
  (a.skills.length ? a.skills : []).forEach(function (s) { sk.appendChild(tag(s, true)); });
  if (!a.skills.length) sk.appendChild(h('span', null, L('没有技能', 'No skills'))).style.color = 'var(--muted)';
  var cn = $('mConns'); cn.textContent = '';
  (a.conns.length ? a.conns : []).forEach(function (s) { cn.appendChild(tag(s)); });
  if (!a.conns.length) cn.appendChild(h('span', null, L('没有连接', 'No connectors'))).style.color = 'var(--muted)';
  $('mMemory').textContent = a.memory;
}
function agentLabel(a) { return a.state === 'working' ? L('工作中', 'Working') : a.state === 'needs' ? L('等你回答', 'Needs you') : a.state === 'offline' ? L('引擎未登录', 'Not signed in') : L('空闲', 'Idle'); }
$('addMember').addEventListener('click', function () { setStatus(L('新建成员：原型里不创建', 'New member: not created in the prototype')); });
$('mTalk').addEventListener('click', function () { setStatus(L('打开与 ' + agentById(selectedMember).name + ' 的对话', 'Opening a conversation with ' + agentById(selectedMember).name)); });

// ---- watch ------------------------------------------------------------------------------
function renderWatch() {
  var list = $('needsList'); list.textContent = '';
  var pending = [];
  convs.forEach(function (c) { threads[c.id].forEach(function (it) { if (it.type === 'decision' && !it.answered) pending.push({ conv: c, it: it }); }); });
  $('needsSub').textContent = pending.length ? L('这些事在等你回答，其他工作照常进行。', 'These wait for you; everything else keeps running.') : '';
  if (!pending.length) {
    var e = h('div', 'card'); var inner = h('div', 'empty'); inner.style.padding = '24px 32px';
    inner.appendChild(h('h3', null, L('现在没有等你决定的事。', 'Nothing waits for you right now.')));
    inner.appendChild(h('p', null, L('成员遇到需要你拍板的事，会出现在这里，并发到你的手机应用上。', 'When a member needs a decision it shows up here and is sent to your phone app.')));
    e.appendChild(inner); list.appendChild(e);
  }
  pending.forEach(function (p) {
    var card = h('div', 'card'); var row = h('div', 'row-item');
    var a = agentById(p.conv.agent);
    row.appendChild(h('span', 'avatar lg' + (a.builtIn ? ' accent' : ''), a.initial));
    var t = h('span', 't'); var l1 = h('span', 'l1'); l1.appendChild(h('span', 'name', a.name)); l1.appendChild(h('span', 'pill ' + (p.it.kind === 'confirm' ? 'needs' : ''), p.it.kind === 'confirm' ? L('确认', 'Confirm') : L('提问', 'Question')));
    t.appendChild(l1); t.appendChild(h('span', 'l2', S(p.it.q)));
    row.appendChild(t);
    var side = h('span', 'side'); side.appendChild(h('span', null, L('已等 12 分钟', 'waiting 12 min'))).style.cssText = 'font-size:12px;color:var(--muted);white-space:nowrap';
    var go = h('button', 'sm primary', L('去回答', 'Answer')); go.addEventListener('click', function () { show('chat', { chat: p.conv.id }); });
    side.appendChild(go); row.appendChild(side); card.appendChild(row); list.appendChild(card);
  });
  var sb = $('scheduleTable').querySelector('tbody'); sb.textContent = '';
  schedules.forEach(function (s) {
    var a = agentById(s.agent), tr = document.createElement('tr');
    function td(label, cls, node) { var td = document.createElement('td'); td.className = cls || ''; td.setAttribute('data-label', label); if (node) td.appendChild(node); else td.textContent = ''; return td; }
    tr.appendChild(td('', '', h('span', null, S(s.name))));
    var tdA = td(L('成员', 'Member')); tdA.textContent = a.name; tr.appendChild(tdA);
    var tdW = td(L('时间', 'When')); tdW.textContent = S(s.when); tr.appendChild(tdW);
    var tdN = td(L('下次', 'Next'), 'mono'); tdN.textContent = s.next; tr.appendChild(tdN);
    var tdL = td(L('上次', 'Last run')); var lp = pill(s.last.state === 'ok' ? 'idle' : 'failed', ''); lp.textContent = S(s.last.text); lp.style.paddingLeft = '8px';
    tdL.appendChild(lp); tr.appendChild(tdL);
    sb.appendChild(tr);
  });
  var bb = $('bgTable').querySelector('tbody'); bb.textContent = '';
  bgTasks.forEach(function (t) {
    var a = agentById(t.agent), tr = document.createElement('tr');
    function tdB(label, node) { var td = document.createElement('td'); td.setAttribute('data-label', label); if (node) td.appendChild(node); else td.textContent = ''; return td; }
    tr.appendChild(tdB('', h('span', null, S(t.name))));
    var bA = tdB(L('成员', 'Member')); bA.textContent = a.name; tr.appendChild(bA);
    var bS = tdB(L('开始', 'Started')); bS.className = 'mono'; bS.textContent = t.started; tr.appendChild(bS);
    tr.appendChild(tdB(L('状态', 'State'), pill(t.state === 'working' ? 'working' : 'idle', t.state === 'working' ? L('进行中 · ', 'Running · ') + S(t.note) : L('已完成', 'Done'))));
    bb.appendChild(tr);
  });
}
$('addSchedule').addEventListener('click', function () { setStatus(L('新建日程：原型里不创建', 'New schedule: not created in the prototype')); });

// ---- ledger ---------------------------------------------------------------------------
var ledgerFilter = 'active';
function renderLedger() {
  var tb = $('ledgerTable').querySelector('tbody'); tb.textContent = '';
  var rows = ledger.filter(function (r) { return ledgerFilter === 'all' || r.state === 'working'; });
  rows.forEach(function (r) {
    var a = agentById(r.agent), tr = document.createElement('tr');
    tr.appendChild(h('td', 'mono', r.t));
    var tdA = document.createElement('td'); tdA.appendChild(h('span', null, a.name)); tr.appendChild(tdA);
    tr.appendChild(h('td', null, S(convById(r.conv).title)));
    tr.appendChild(h('td', null, S(r.doing)));
    var tdF = document.createElement('td'); tdF.className = 'files'; r.files.forEach(function (f) { tdF.appendChild(tag(f, true)); }); tr.appendChild(tdF);
    var tdS = document.createElement('td'); tdS.appendChild(pill(r.state === 'working' ? 'working' : 'idle', r.state === 'working' ? L('进行中', 'Active') : L('已完成', 'Done'))); tr.appendChild(tdS);
    tb.appendChild(tr);
  });
  $('ledgerEmpty').hidden = rows.length > 0;
}
$('ledgerSeg').querySelectorAll('button').forEach(function (b) {
  b.addEventListener('click', function () {
    ledgerFilter = b.getAttribute('data-k');
    $('ledgerSeg').querySelectorAll('button').forEach(function (x) { x.setAttribute('aria-selected', x === b ? 'true' : 'false'); });
    renderLedger();
  });
});

// ---- settings ---------------------------------------------------------------------------
var settingsTab = 'engines';
var engines = [
  { id: 'claude', name: 'Claude Code', model: 'Opus · Sonnet', on: true, path: 'claude 2.1.4 · /usr/local/bin/claude' },
  { id: 'codex', name: 'Codex', model: 'gpt-5', on: false, path: 'codex 未安装' },
  { id: 'gemini', name: 'Gemini CLI', model: 'Gemini 3', on: false, path: 'gemini 未安装' },
  { id: 'builtin', name: { zh: '内置引擎', en: 'Built-in engine' }, model: L('自带你的 API key', 'bring your own API key'), on: true, path: 'DeepSeek · key 已设置' }
];
var connectors = [
  { name: 'GitHub', d: { zh: '3 个成员在用', en: 'Used by 3 members' }, on: true },
  { name: { zh: '飞书', en: 'Lark' }, d: { zh: 'Stagehand 在用', en: 'Used by Stagehand' }, on: true },
  { name: 'Gmail', d: { zh: '未连接', en: 'Not connected' }, on: false },
  { name: 'MCP 服务器', d: { zh: '按地址添加任意 MCP 服务器', en: 'Add any MCP server by address' }, on: null }
];
function renderSettings() {
  $('settingsNav').querySelectorAll('.nav-item').forEach(function (b) { if (b.getAttribute('data-s') === settingsTab) b.setAttribute('aria-current', 'page'); else b.removeAttribute('aria-current'); });
  var body = $('settingsBody'); body.textContent = '';
  function section(title, sub) { var s = h('div', 'section'); s.style.marginBottom = '0'; var hd = h('div', 'section-head'); hd.appendChild(h('h2', null, title)); if (sub) hd.appendChild(h('span', 'sub', sub)); s.appendChild(hd); return s; }
  function setting(label, desc, control) { var r = h('div', 'setting'); var t = h('span', 'txt'); t.appendChild(h('div', 'l', label)); if (desc) t.appendChild(h('div', 'd', desc)); r.appendChild(t); if (control) r.appendChild(control); return r; }
  function toggle(on, onChange) { var l = h('label', 'switch'); var i = document.createElement('input'); i.type = 'checkbox'; i.checked = !!on; i.addEventListener('change', function () { onChange(i.checked); }); l.appendChild(i); return l; }
  if (settingsTab === 'engines') {
    var s = section(L('引擎', 'Engines'), L('成员思考用的工具。登录一次，所有成员共用；也可以用内置引擎和你自己的 API key。', 'The tools members think with. Sign in once and every member shares it, or use the built-in engine with your own API key.'));
    var card = h('div', 'card'); card.style.padding = '0 16px';
    engines.forEach(function (e) {
      var control;
      if (e.on) control = pill('idle', L('已登录', 'Signed in'));
      else { control = h('button', 'sm', L('登录', 'Sign in')); control.addEventListener('click', function () { e.on = true; setStatus(L(e.name + '：已登录（原型）', e.name + ': signed in (prototype)')); renderSettings(); }); }
      var r = setting(typeof e.name === 'string' ? e.name : S(e.name), e.model + ' · ' + e.path, control);
      card.appendChild(r);
    });
    s.appendChild(card); body.appendChild(s);
  } else if (settingsTab === 'connectors') {
    var s2 = section(L('连接', 'Connectors'), L('成员可以使用的服务。每个成员只能用你分配给它的连接。', 'Services members may use. A member only reaches the connectors you give it.'));
    var c2 = h('div', 'card'); c2.style.padding = '0 16px';
    connectors.forEach(function (c) {
      var control;
      if (c.on === null) { control = h('button', 'sm', L('添加', 'Add')); control.addEventListener('click', function () { setStatus(L('添加 MCP 服务器：原型里不添加', 'Add MCP server: not added in the prototype')); }); }
      else control = toggle(c.on, function (v) { c.on = v; setStatus((typeof c.name === 'string' ? c.name : S(c.name)) + (v ? L(' 已连接', ' connected') : L(' 已断开', ' disconnected'))); renderSettings(); });
      c2.appendChild(setting(typeof c.name === 'string' ? c.name : S(c.name), S(c.d), control));
    });
    s2.appendChild(c2); body.appendChild(s2);
  } else if (settingsTab === 'notify') {
    var s3 = section(L('通知', 'Notifications'), L('只在成员问你或等你确认时通知，其他时候不打扰。', 'Only when a member asks or waits for you. Nothing else.'));
    var c3 = h('div', 'card'); c3.style.padding = '0 16px';
    c3.appendChild(setting(L('这部设备', 'This device'), L('你正在使用的浏览器或桌面应用。', 'The browser or desktop app you are using now.'), toggle(true, null)));
    c3.appendChild(setting('iPhone 与 iPad', L('原生应用，随移动端提供。通知里可以直接确认或拒绝。', 'Native app, delivered with the mobile phase. Confirm or decline right in the notification.'), toggle(false, null)));
    c3.appendChild(setting('Android', L('原生应用，随移动端提供。', 'Native app, delivered with the mobile phase.'), toggle(false, null)));
    c3.appendChild(setting(L('免打扰', 'Quiet hours'), L('23:00 到 08:00 之间不推送，等你确认的事照常等。', 'No push between 23:00 and 08:00; confirmations simply wait.'), toggle(false, null)));
    s3.appendChild(c3); body.appendChild(s3);
  } else if (settingsTab === 'access') {
    var s4 = section(L('访问', 'Access'), L('从别的设备连接到这台服务器。', 'Reach this server from other devices.'));
    var c4 = h('div', 'card'); c4.style.padding = '0 16px';
    c4.appendChild(setting(L('局域网地址', 'Local address'), null, h('span', 'mono', 'http://192.168.1.10:8080')));
    c4.appendChild(setting(L('公网访问', 'Public address'), L('一个命令生成带 HTTPS 的公网地址，随时可以关掉。', 'One command gives an HTTPS address you can turn off at any time.'), toggle(true, function (v) { setStatus(v ? L('公网地址：https://ren.troupe.site', 'Public address: https://ren.troupe.site') : L('公网访问已关闭', 'Public access turned off')); })));
    c4.appendChild(setting(L('外部渠道', 'Outside channels'), L('Claude、Gemini 或任何 MCP 客户端可以和你指定的成员对话。', 'Claude, Gemini or any MCP client can talk to the members you choose.'), h('button', 'sm', L('管理', 'Manage'))));
    s4.appendChild(c4);
    var s5 = section(L('手机应用', 'Phone apps'), L('iPhone、iPad 和 Android 的原生应用是手机上唯一的入口；通知只带一句「有成员在等你」，内容回到这台服务器上取。', 'Native apps on iPhone, iPad and Android are the only phone entry. A notification carries just "a member needs you"; the content is fetched from this server.'));
    body.appendChild(s4); body.appendChild(s5);
  } else {
    var s6 = section(L('账户', 'Account'));
    var c6 = h('div', 'card'); c6.style.padding = '0 16px';
    c6.appendChild(setting(L('管理员', 'Admin'), L('吉人 · ren.ji', '吉人 · ren.ji'), h('span', 'pill idle', L('本机', 'local'))));
    c6.appendChild(setting(L('邀请', 'Invite'), L('新账户只能由管理员邀请加入。', 'New accounts join by invitation only.'), h('button', 'sm', L('邀请', 'Invite'))));
    s6.appendChild(c6);
    var s7 = section(L('外观', 'Appearance'));
    var c7 = h('div', 'card'); c7.style.padding = '0 16px';
    var seg = h('div', 'seg'); [['system', L('跟随系统', 'System')], ['light', L('浅色', 'Light')], ['dark', L('深色', 'Dark')]].forEach(function (o) {
      var b = h('button', '', o[1]); b.setAttribute('aria-selected', (document.documentElement.getAttribute('data-theme') || 'system') === o[0] ? 'true' : 'false');
      b.addEventListener('click', function () { if (o[0] === 'system') document.documentElement.removeAttribute('data-theme'); else document.documentElement.setAttribute('data-theme', o[0]); try { localStorage.setItem('troupe-proto-theme', o[0]); } catch (e) {} syncThemeIcons(); renderSettings(); });
      seg.appendChild(b);
    });
    c7.appendChild(setting(L('主题', 'Theme'), null, seg));
    var segL = h('div', 'seg'); [['zh', '中文'], ['en', 'English']].forEach(function (o) {
      var b = h('button', '', o[1]); b.setAttribute('aria-selected', lang === o[0] ? 'true' : 'false');
      b.addEventListener('click', function () { lang = o[0]; applyLang(); });
      segL.appendChild(b);
    });
    c7.appendChild(setting(L('语言', 'Language'), null, segL));
    s7.appendChild(c7); body.appendChild(s6); body.appendChild(s7);
  }
}
$('settingsNav').querySelectorAll('.nav-item').forEach(function (b) { b.addEventListener('click', function () { settingsTab = b.getAttribute('data-s'); renderSettings(); }); });
$('langToggle').addEventListener('click', function () { lang = lang === 'zh' ? 'en' : 'zh'; applyLang(); });

// ---- boot --------------------------------------------------------------------------------
(function boot() {
  var q = null;
  try { q = new URLSearchParams(location.search); } catch (e) {}
  if (q && q.get('lang') === 'en') lang = 'en';
  if (q && (q.get('theme') === 'light' || q.get('theme') === 'dark')) {
    document.documentElement.setAttribute('data-theme', q.get('theme'));
    syncThemeIcons();
  }
  if (q && q.get('chat')) current.chat = q.get('chat');
  var demo = q && q.get('demo');
  if (demo === 'working') { convState[current.chat] = 'working'; convById(current.chat).state = 'working'; threads[current.chat].push({ type: 'tool', cmd: 'troupe run --conversation ' + current.chat, state: 'running', ms: '' }); }
  if (demo === 'offline') { $('offline').hidden = false; convState[current.chat] = 'offline'; }
  if (demo === 'error') current.chat = 'build';
  applyLang();
  show((q && q.get('view')) || 'chat', { chat: current.chat });
  if (q && q.get('panel') === '1') { var art = threads[current.chat].filter(function (i) { return i.type === 'artifact'; })[0]; if (art) openDetail(art.name); }
  if (q && q.get('lang') === 'en' && $('input').getAttribute('data-en-placeholder')) $('input').placeholder = $('input').getAttribute('data-en-placeholder');
  // Layout probe for review: lists what is wider than the viewport.
  if (q && q.get('probe') === '1') setTimeout(function () {
    var vw = document.documentElement.clientWidth, wide = [];
    document.querySelectorAll('body *').forEach(function (el) {
      var r = el.getBoundingClientRect();
      if (r.width > 0 && r.right > vw + 1) wide.push(el.tagName.toLowerCase() + (el.id ? '#' + el.id : '') + (el.className && typeof el.className === 'string' ? '.' + el.className.split(' ').join('.') : '') + ' w=' + Math.round(r.width) + ' r=' + Math.round(r.right));
    });
    var st = $('statusBar'); st.style.whiteSpace = 'normal'; st.style.display = 'block'; st.style.height = 'auto'; st.style.paddingBottom = '8px';
    st.textContent = 'viewport=' + vw + ' scrollW=' + document.documentElement.scrollWidth + ' | ' + wide.slice(0, 8).join(' | ');
  }, 800);
})();
