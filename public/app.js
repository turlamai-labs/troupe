'use strict';

// Troupe prototype shell — fixture-driven and offline. It demonstrates the
// interaction contract for the core screens (conversation, agents,
// Files, apps, settings) on desktop and phone widths. Nothing here talks to a
// network. Review entry: ?view=chat|agents|schedules|apps|settings,
// ?lang=en, ?theme=dark|light, ?chat=<id>, ?app=board|deps|standup|new,
// ?demo=working|error|offline, ?panel=1. Tokens live in shared.css only.

var lang = 'zh';
var $ = function (id) { return document.getElementById(id); };
function L(zh, en) { return lang === 'zh' ? zh : en; }
function S(pair) { if (!pair) return ''; return typeof pair === 'string' ? pair : (lang === 'zh' ? pair.zh : pair.en); }
// Permission option ids and tool kinds arrive from the engine in English;
// map them to the interface language, falling back to the raw label.
var OPTION_LABELS = {
  allow_once: ['允许一次', 'Allow once'],
  allow_always: ['始终允许', 'Allow always'],
  reject_once: ['拒绝', 'Reject'],
  reject_always: ['拒绝并停止', 'Reject and stop'],
  reject: ['拒绝', 'Reject'],
  allow: ['允许', 'Allow'],
  refused: ['已拒绝', 'Refused']
};
function optionLabel(id, fallback) {
  var m = OPTION_LABELS[String(id || '').toLowerCase()];
  return m ? L(m[0], m[1]) : (fallback != null && fallback !== '' ? String(fallback) : String(id || ''));
}
var KIND_LABELS = {
  read: ['读取', 'Read'], edit: ['编辑', 'Edit'], write: ['写入', 'Write'],
  execute: ['执行命令', 'Run a command'], bash: ['运行命令', 'Run a command'],
  search: ['搜索', 'Search'], web: ['网页', 'Web']
};
function kindLabel(k) {
  var m = KIND_LABELS[String(k || '').toLowerCase()];
  return m ? L(m[0], m[1]) : (k ? String(k) : '');
}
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
// Feedback is a toast at the bottom centre: four seconds for something
// done, longer with an action, never automatic for an error — an error
// says what happened and what to do next, never a raw status code.
var toastHost = null, toastTimer = null;
function errorReason(message) {
  var m = String(message || '');
  var table = [
    [/^HTTP 400$/, ['服务器不接受这次请求，检查填写的内容后再试', 'The server refused this request; check what you filled in and try again']],
    [/^HTTP 401$/, ['登录已过期，请重新登录', 'Your sign-in has expired; sign in again']],
    [/^HTTP 403$/, ['当前账户没有权限做这件事', 'This account is not allowed to do that']],
    [/^HTTP 404$/, ['找不到对应的内容，可能已经被删除', 'That content is gone; it may have been deleted']],
    [/^HTTP 409$/, ['和当前状态冲突，刷新后再试', 'This conflicts with the current state; refresh and try again']],
    [/^HTTP 5\d\d$/, ['服务器出了问题，稍后再试', 'The server hit a problem; try again later']],
    [/Failed to fetch|NetworkError|Load failed/i, ['连不上服务器，检查网络后再试', 'The server cannot be reached; check the network and try again']]
  ];
  for (var i = 0; i < table.length; i++) {
    if (table[i][0].test(m)) return L(table[i][1][0], table[i][1][1]);
  }
  return m.replace(/HTTP (\d{3})/g, function (_, code) { return L('服务器返回错误（' + code + '）', 'server error (' + code + ')'); });
}
function toast(text, opts) {
  opts = opts || {};
  if (!toastHost) {
    toastHost = h('div', 'toast-host'); toastHost.setAttribute('role', 'status'); toastHost.setAttribute('aria-live', 'polite');
    document.body.appendChild(toastHost);
  }
  clearTimeout(toastTimer); toastHost.textContent = '';
  // sit above the composer when one is on screen, otherwise 24px from the bottom
          var composer = document.querySelector('.composer');
          var base = composer && composer.offsetParent ? Math.max(0, window.innerHeight - composer.getBoundingClientRect().top) : 0;
          toastHost.style.bottom = base ? base + 16 + 'px' : '';
  var t = h('div', 'toast' + (opts.kind ? ' ' + opts.kind : ''));
  t.appendChild(h('span', 'msg', text));
  if (opts.action) {
    var b = h('button', 'quiet sm', opts.label);
    b.addEventListener('click', function () { toastHost.textContent = ''; opts.action(); });
    t.appendChild(b);
  }
  if (opts.kind === 'error') {
    var x = h('button', 'quiet sm', L('关闭', 'Dismiss'));
    x.addEventListener('click', function () { toastHost.textContent = ''; });
    t.appendChild(x);
  } else {
    toastTimer = setTimeout(function () { if (toastHost) toastHost.textContent = ''; }, opts.action ? 6000 : 4000);
  }
  toastHost.appendChild(t);
}
var errorPattern = /失败|不能|读不到|打不开|不到|先给|先填|至少|只在|原型里|没有|错误|Could not|Failed|Not |cannot|Pick |Give |Fill in|Keep at least|HTTP/i;
function setStatus(text, kind) { toast(text, { kind: kind || (errorPattern.test(String(text)) ? 'error' : '') }); }
// The same toast with one action the owner may take instead of just
// reading it, such as undoing an archive.
function setStatusAction(text, label, action) { toast(text, { action: action, label: label }); }

// Collapsible panels keep their open state for the session, keyed by panel
// id. A list refresh or an action that re-renders the settings body recreates
// the element; restoring from this map keeps the panel where the owner left
// it. The toggle listener records any manual expand/collapse.
var foldState = {};
function attachFold(el, key) {
  if (foldState[key] != null) el.open = !!foldState[key];
  el.addEventListener('toggle', function () { foldState[key] = el.open; });
}

// ---- fixtures ----------------------------------------------------------------
var agents = [
  { id: 'assistant', name: { zh: '助理', en: 'Assistant' }, initial: '助', builtIn: true, engine: 'Claude Code', model: 'default', state: 'needs',
    description: { zh: '运营：日程、日报、发布', en: 'Operations: schedules, digests, releases' },
    instructions: { zh: '你负责日常运转：每个工作日早上整理前一天的进展；发布前检查测试结果，切换流量前必须等用户确认。文件统一放在 notes/ 目录。', en: 'You keep things running: every weekday morning compile the previous day\'s progress; before a release check the test results and always wait for the user to confirm before switching traffic. Files go under notes/.' },
    
    skills: ['gh', 'git', 'daily-digest'], conns: ['GitHub', '飞书'], memory: '~/.local/share/troupe/assistant/memory' },
  { id: 'reviewer', name: 'Reviewer', initial: 'R', engine: 'Claude Code', model: 'sonnet', state: 'working',
    description: { zh: '代码评审与测试', en: 'Code review and tests' },
    instructions: { zh: '收到评审请求后只读代码并运行测试，不修改文件；结论写成通过、不通过或需要人决定，并说明依据。', en: 'On a review request read the code and run the tests without changing files; conclude with pass, fail or needs a human, and say why.' },
    
    skills: ['raco-test', 'gh'], conns: ['GitHub'], memory: '~/.local/share/troupe/reviewer/memory' },
  { id: 'scout', name: 'Scout', initial: 'C', engine: 'ZCode', model: 'glm-4.6', state: 'idle',
    description: { zh: '调研：依赖、资料、对比', en: 'Research: dependencies, sources, comparisons' },
    instructions: { zh: '查资料先找一手来源，结论附链接；找不到可靠来源就直说，不猜。', en: 'Look for primary sources first and attach links; when none is reliable say so instead of guessing.' },
    
    skills: ['web-search', 'deps'], conns: [], memory: '~/.local/share/troupe/scout/memory' },
  { id: 'writer', name: 'Writer', initial: 'W', engine: 'Codex', model: 'default', state: 'offline',
    description: { zh: '文案与发布', en: 'Copy and publishing' },
    instructions: { zh: '把文档改写给外部读者看；发布前给用户看一遍。', en: 'Rewrite documents for outside readers; show the user before publishing.' },
    
    skills: [], conns: [], memory: '~/.local/share/troupe/writer/memory' }
];
// Workspace skills library (fixture): one entry per SKILL.md in the
// workspace. The shell replaces these from GET /api/skills.
var skills = [
  { name: 'gh', description: { zh: '用 gh 处理 GitHub 工单、PR 与查询', en: 'Use gh for GitHub issues, pull requests and queries' },
    markdown: '---\nname: gh\ndescription: Handle GitHub issues, pull requests and queries with the gh CLI.\n---\n\nUse `gh` for GitHub lookups and changes; attach the issue or PR link to the conclusion.' },
  { name: 'git', description: { zh: '提交、分支与变更梳理', en: 'Commits, branches and change review' },
    markdown: '---\nname: git\ndescription: Inspect history, branch and stage changes.\n---\n\nRead history with git log/diff before changing anything; keep commits small and explained.' },
  { name: 'daily-digest', description: { zh: '把一天的进展整理成日报', en: 'Compile the day\'s progress into a digest' },
    markdown: '---\nname: daily-digest\ndescription: Summarize the day\'s merged work, failures and follow-ups.\n---\n\nGroup by item: what merged, what failed, what needs a decision. Keep one line per item.' },
  { name: 'raco-test', description: { zh: '跑 raco 测试并解读失败', en: 'Run raco tests and read the failures' },
    files: 2, scripts: true, bytes: 2048,
    markdown: '---\nname: raco-test\ndescription: Run the Racket test suites and report which case failed.\n---\n\nRun the relevant suite first; quote the failing case and the difference, do not edit files in a review pass.' },
  { name: 'web-search', description: { zh: '查一手资料并附链接', en: 'Look up primary sources and attach links' },
    markdown: '---\nname: web-search\ndescription: Find primary sources first and attach links.\n---\n\nPrefer official docs and source commits; when no reliable source exists, say so instead of guessing.' },
  { name: 'deps', description: { zh: '依赖版本与升级风险体检', en: 'Dependency versions and upgrade risk check' },
    markdown: '---\nname: deps\ndescription: Compare dependency versions and judge upgrade risk.\n---\n\nReport current vs latest, breaking changes and the risk level; do not upgrade without confirmation.' }
];
function agentById(id) { return agents.filter(function (a) { return a.id === id; })[0]; }
// Inside the shell the roster is the Core's (POST /api/agents): what is
// stored on this computer replaces the fixtures above. The Core gives
// engine ids; the page shows the engine's display name.
var liveAgents = null;
// Agents the owner archived: out of every list, kept with their
// conversations until restored or deleted.
var archivedAgents = [];
// A node engine id (node:<nodeId>:<engineId> or node:auto:<engineId>)
// names the engine after its second colon; the node is shown apart.
function engineName(id) {
  var base = typeof id === 'string' && id.indexOf('node:') === 0 ? id.slice(id.indexOf(':', 5) + 1) : id;
  var e = engines.filter(function (x) { return x.id === base; })[0] || liveEngines[base];
  return e ? e.name : base;
}
// The chosen model shown in the header and detail: "default" (and the
// legacy empty marker) read as the engine's own default.
function modelLabel(model) { return (!model || model === '—' || model === 'default') ? L('引擎默认', 'Engine default') : model; }
// The label for an agent's chosen model: "default" resolves to the engine's
// own current default when the node reported one, else the generic default.
function modelLabelFor(agent) {
  var m = agent && agent.model;
  if (!m || m === '—' || m === 'default') {
    var dm = engineDefaultModel(agent.engineId || agent.engine);
    return dm ? L('引擎默认（当前 ', 'Engine default (current ') + dm + '）' : L('引擎默认', 'Engine default');
  }
  return m;
}
// An engine record from the live roster, else the fixture entry.
function engineRecord(id) { return (liveEngines && liveEngines[id]) || (engines || []).filter(function (e) { return e.id === id; })[0]; }
function engineModels(e) { var m = e && e.models; return Array.isArray(m) && m.length ? m.slice() : ['default']; }
// The engine's resolved default model, refreshed with each heartbeat; empty
// when the node could not read one from its config.
function engineDefaultModel(id) { var e = engineRecord(id); return (e && (e.defaultModel || e.default)) || ''; }
// Admin extensions are the models the workspace added after the built-ins.
// The server may send a separate `builtin` list; until then everything but
// the default counts as a built-in below.
function engineExtensions(e) {
  var models = engineModels(e);
  if (e && Array.isArray(e.builtin)) return models.filter(function (m) { return e.builtin.indexOf(m) < 0; });
  return models.filter(function (m) { return m !== 'default'; });
}
function skillLibrary() { return liveSkills || skills; }
function applyLiveAgents(list, archived) {
  liveAgents = list;
  archivedAgents = archived || [];
  agents = list.map(function (m) {
    var old = agentById(m.id) || {};
    return { id: m.id, name: m.name, initial: S(m.name || '?').slice(0, 1), builtIn: !!old.builtIn, engine: engineName(m.engine), engineId: m.engine,
      model: m.model || '—', state: m.state || 'idle', description: m.description || '', instructions: m.instructions || '',
      capabilities: [], skills: Array.isArray(m.skills) ? m.skills : [], conns: old.conns || [], memory: m.memory || old.memory || '', approval: m.approval || '' };
  });
  if (!agentById(selectedAgent)) selectedAgent = agents.length ? agents[0].id : '';
  // A conversation opened before the roster arrived (the landing one) or
  // left on an agent that is gone goes to the first agent, so the first
  // message reaches a member that exists.
  var first = agents.length ? agents[0].id : '';
  convs.forEach(function (c) {
    if (first && /^new-/.test(c.id) && !liveAgents.some(function (m) { return m.id === c.agent; })) c.agent = first;
  });
  renderAgents(); renderChatHead(); renderRecent();
}
function refreshAgents(after) {
  fetch('/api/agents', { method: 'POST' }).then(function (r) { return r.json(); }).then(function (j) {
    applyLiveAgents(j.agents || [], j.archived || []); if (after) after();
  }).catch(function () { if (after) after(); });
}

// Apps: static pages an agent built for the user. One Agent owns an app
// (recorded in the Files); every change request becomes a new version.
var apps = [
  { id: 'board', name: { zh: '合并周报看板', en: 'Merge dashboard' }, glyph: { zh: '合', en: 'MD' }, owner: 'assistant', state: 'ready', v: 3, when: '14:10',
    desc: { zh: '每周合并了多少 PR、哪些没过测试，一页看完。', en: 'How many PRs merged each week and which failed their tests, on one page.' },
    history: [
      { v: 3, when: { zh: '今天 14:10', en: 'today 14:10' }, note: { zh: '按周统计，加上失败数', en: 'Count by week and add failures' } },
      { v: 2, when: { zh: '今天 11:32', en: 'today 11:32' }, note: { zh: '从列表换成表格', en: 'Changed the list into a table' } },
      { v: 1, when: { zh: '昨天', en: 'yesterday' }, note: { zh: '第一版', en: 'First version' } }
    ] },
  { id: 'deps', name: { zh: '依赖体检', en: 'Dependency check' }, glyph: { zh: '依', en: 'DC' }, owner: 'assistant', state: 'building', v: 2, when: '',
    desc: { zh: '哪些依赖落后了、升级风险有多大。', en: 'Which dependencies are behind and how risky an upgrade is.' },
    history: [{ v: 1, when: { zh: '今天 09:40', en: 'today 09:40' }, note: { zh: '第一版', en: 'First version' } }] },
  { id: 'standup', name: { zh: '站会抽签', en: 'Standup picker' }, glyph: { zh: '站', en: 'SP' }, owner: 'writer', state: 'failed', v: 1, when: '',
    desc: { zh: '每天随机挑两个人先讲。', en: 'Picks two people at random to speak first each day.' },
    error: { zh: '没有做完：Writer 的引擎没有登录。', en: 'Not finished: Writer\'s engine is not signed in.' },
    log: 'codex: command not found\nsign in under Settings › Engines, then retry',
    history: [] }
];
function appById(id) { return apps.filter(function (a) { return a.id === id; })[0]; }

var convs = [
  { id: 'digest', agent: 'assistant', title: { zh: '整理昨天的 PR 日报', en: 'Digest of yesterday\'s PRs' }, time: '14:03', state: 'needs' },
  { id: 'build', agent: 'reviewer', title: { zh: '修复构建', en: 'Fix the build' }, time: '13:58', state: 'failed' },
  { id: 'deps', agent: 'scout', title: { zh: '依赖周报', en: 'Weekly dependency report' }, time: '昨天', state: 'idle' },
  { id: 'release', agent: 'assistant', title: { zh: '发布 0.3.0 到预发', en: 'Release 0.3.0 to staging' }, time: '昨天', state: 'idle' }
];

var threads = {
  digest: [
    { type: 'user', text: { zh: '看一下昨天合进 main 的 PR，整理一份日报。', en: 'Look at the PRs merged into main yesterday and write a digest.' } },
    { type: 'agent', text: { zh: '好，我先列出昨天的提交和合并记录。', en: 'Sure. First the commits and merges from yesterday.' } },
    // Consecutive thinking/status notes collapse into one summary row.
    { type: 'tool', kind: 'think', title: '继续处理任务中', state: 'done', atStart: '09:40:12', atEnd: '09:40:14', ms: '2s',
      thought: '先看昨天合进 main 的提交，确认有哪些 PR 进了线。' },
    { type: 'tool', kind: 'think', title: '继续处理任务中', state: 'done', atStart: '09:40:14', atEnd: '09:40:16', ms: '2s',
      thought: '再查这些 PR 的合并标题和跟进事项，凑成日报条目。' },
    { type: 'tool', kind: 'think', title: '继续处理任务中', state: 'done', atStart: '09:40:16', atEnd: '09:40:18', ms: '2s',
      thought: '最后把没关闭的测试失败单独标出来，提醒 Reviewer 复核。' },
    { type: 'tool', kind: 'execute', title: 'git log', cmd: 'git log --since=yesterday --oneline main', state: 'done', ms: '0.4s', exitCode: 0,
      out: 'a1f2c9e release: 0.3.0 to staging\n9b8c7d1 fix: settings file falls back to defaults\n7c6d5e4 feat: signed update feed\n31e8a02 refactor: split engine record lookup\n5d0c7be fix: quiet hours settings schema\n88f1d20 chore: update dev dependencies\n2a4e91f feat: workspace roster refresh' },
    { type: 'tool', kind: 'search', title: '', cmd: 'gh pr list --state merged --limit 20 --json number,title', state: 'done', ms: '1.1s', exitCode: 0,
      out: '[{"number":412,"title":"Signed update feed"},{"number":409,"title":"Settings fallback"}]' },
    { type: 'tool', kind: 'read', title: '', cmd: 'notes/digest-2026-12-24.md', state: 'done', ms: '' },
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
    { type: 'tool', cmd: 'raco test shared/engine/', state: 'fail', ms: '3m 12s', exitCode: 1, out: 'raco test: subprocess failed\n  shared/engine/updater-test.rkt: check-equal? failed' },
    { type: 'error', title: { zh: '这一轮没有完成', en: 'This turn did not finish' }, text: { zh: '引擎节点在超时时间内没有回应。你发的消息还在，可以直接重试。', en: 'The engine node did not answer within the timeout. Your message is still here; retry when ready.' } }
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
  { name: { zh: '早报', en: 'Morning digest' }, agent: 'assistant', when: { zh: '每个工作日 09:00', en: 'Weekdays at 09:00' }, next: { zh: '明天 09:00', en: 'Tomorrow 09:00' }, last: { state: 'ok', text: { zh: '今天 · 已完成', en: 'Today · done' } } },
  { name: { zh: '检查依赖更新', en: 'Check dependency updates' }, agent: 'scout', when: { zh: '每周一 08:00', en: 'Mondays at 08:00' }, next: { zh: '周一 08:00', en: 'Monday 08:00' }, last: { state: 'failed', text: { zh: '12-22 · 失败：GitHub 限流', en: 'Dec 22 · failed: GitHub rate limit' } } },
  { name: { zh: '备份校验', en: 'Backup check' }, agent: 'assistant', when: { zh: '每天 02:00', en: 'Every day at 02:00' }, next: { zh: '今晚 02:00', en: 'Tonight 02:00' }, last: { state: 'ok', text: { zh: '今天 · 已完成', en: 'Today · done' } } }
];
var bgTasks = [
  { name: { zh: '跑完整测试套件', en: 'Run the full test suite' }, agent: 'reviewer', started: '14:02', state: 'working', note: { zh: '约 6 分钟', en: 'about 6 min' } },
  { name: { zh: '重建文档站', en: 'Rebuild the docs site' }, agent: 'assistant', started: '13:40', state: 'done' }
];

// ---- language / theme ---------------------------------------------------------
function applyLang() {
  document.documentElement.lang = lang === 'zh' ? 'zh-CN' : 'en';
  // Each copy pass and each render step is isolated: one failing panel must
  // not blank the rest of the sidebar or abort the boot sequence.
  try {
    document.querySelectorAll('[data-zh]').forEach(function (e) {
      var v = e.getAttribute(lang === 'zh' ? 'data-zh' : 'data-en');
      if (v != null) e.textContent = v;
    });
  } catch (e) { console.error('applyLang: copy labels failed', e); }
  try {
    document.querySelectorAll('[data-zh-placeholder]').forEach(function (e) {
      e.setAttribute('placeholder', e.getAttribute(lang === 'zh' ? 'data-zh-placeholder' : 'data-en-placeholder'));
    });
  } catch (e) { console.error('applyLang: placeholders failed', e); }
  try {
    $('langToggle').textContent = lang === 'zh' ? 'EN' : '中文';
    $('themeToggle').setAttribute('aria-label', L('切换浅色/深色外观', 'Switch light/dark appearance'));
  } catch (e) { console.error('applyLang: chrome failed', e); }
  // The footer says which data the page shows; `live` is set below
  // (hoisted var) before the first applyLang runs at boot.
  document.title = 'Troupe';
  var steps = [renderRecent, renderChatHead, renderThread, renderAgents, renderSchedules, renderApps, renderSettings];
  steps.forEach(function (fn) {
    try { fn(); } catch (e) { console.error('applyLang: render step ' + (fn.name || '?') + ' failed', e); }
  });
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
var VIEWS = ['chat', 'agents', 'schedules', 'apps', 'settings'];
var live = typeof window.glaze !== 'undefined';
var current = { view: 'chat', chat: 'digest', app: null, narrow: window.matchMedia('(max-width: 720px)').matches, open: false };
function show(view, opts) {
  if (VIEWS.indexOf(view) < 0) view = 'chat';
  current.view = view;
  if (opts && opts.chat) { current.chat = opts.chat; current.open = true; }
  if (view === 'chat') current.open = true;
  // A stored conversation shows its saved thread the first time it opens.
  if (view === 'chat' && live && current.chat && !threads[current.chat]) loadHistory(current.chat);
  if (view === 'apps') { if (opts && opts.app) current.app = opts.app; if (!current.app || !appById(current.app)) { current.app = null; } current.open = true; }
  VIEWS.forEach(function (v) {
    var nav = document.querySelector('.nav-item[data-view="' + v + '"]');
    if (nav) { if (v === view) nav.setAttribute('aria-current', 'page'); else nav.removeAttribute('aria-current'); }
    var el = $('view' + v.charAt(0).toUpperCase() + v.slice(1));
    if (el) el.hidden = v !== view;
  });
  // Manage items are tabs of the settings page; the account item is current on the others.
  var manageTab = false;
  document.querySelectorAll('.nav-item[data-manage]').forEach(function (n) {
    var on = view === 'settings' && n.getAttribute('data-manage') === settingsTab;
    if (on) manageTab = true;
    if (on) n.setAttribute('aria-current', 'page'); else n.removeAttribute('aria-current');
  });
  var account = document.getElementById('workspaceBtn');
  if (account) { if (view === 'settings' && !manageTab) account.setAttribute('aria-current', 'page'); else account.removeAttribute('aria-current'); }
  renderRecent();
  syncLayout();
  if (view === 'chat') { renderChatHead(); renderThread(); }
  if (view === 'agents') renderAgents();
  if (view === 'apps') renderApps();
  if (view === 'settings') renderSettings();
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
    // The sidebar's account button opens the settings on the account tab;
    // a manage page's tab (engines, connectors, channels) stays only when
    // it was chosen from its own button.
    if (v === 'settings' && /^(engines|connectors|channels)$/.test(settingsTab)) settingsTab = 'account';
    if (v === 'chat') show('chat'); else { if (v === 'apps') current.app = null; current.open = true; show(v); }
  });
});
document.querySelectorAll('.nav-item[data-manage]').forEach(function (b) {
  b.addEventListener('click', function () { settingsTab = b.getAttribute('data-manage'); current.open = true; show('settings'); });
});
$('workspaceBtn').addEventListener('click', openWorkspaceSwitcher);
$('backBtn').addEventListener('click', function () { current.open = false; syncLayout(); });
// Phone back buttons on the other pages.
[['viewAgents', 'mName'], ['viewSchedules', 'h1'], ['viewApps', 'h1'], ['viewSettings', 'h1']].forEach(function (p) {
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

// ---- sidebar: agents and conversations as two flat lists -------------------------
// An agent row opens that agent's latest conversation (a new one when it
// has none); its dots open the agent's settings. Conversations are
// listed newest first under their own heading, each with the avatar of
// the agent it belongs to, so the owner reads one list instead of
// folding agents open.
function renderRecent() {
  renderSideApps();
  var box = $('sideAgents'); box.textContent = '';
  var open = current.view === 'chat' && chatAgent();
  agents.forEach(function (a) {
    var waiting = convs.filter(function (c) { return c.agent === a.id && c.state === 'needs'; }).length;
    // The row is a non-interactive container with a real button for its
    // trailing "more": nesting an actionable inside a <button> is invalid
    // interactive content, and the more control must be focusable on its own.
    var row = h('div', 'side-agent');
    row.setAttribute('role', 'button');
    row.setAttribute('tabindex', '0');
    row.setAttribute('aria-current', (open && open.id === a.id) || (current.view === 'agents' && selectedAgent === a.id) ? 'true' : 'false');
    row.appendChild(h('span', 'avatar' + (a.builtIn ? ' accent' : ''), a.initial));
    row.appendChild(h('span', 'name', S(a.name)));
    // The number on an agent counts its conversations that wait for the owner.
    if (waiting) row.appendChild(h('span', 'badge', String(waiting)));
    var more = h('button', 'more'); more.type = 'button';
    more.title = L('设置这个智能体', 'Settings for this agent');
    more.setAttribute('aria-label', L('设置这个智能体', 'Settings for this agent'));
    more.appendChild(icon('more'));
    more.addEventListener('click', function (e) { e.stopPropagation(); openAgentMenu(a); });
    row.appendChild(more);
    row.addEventListener('click', function () { openAgent(a.id); });
    row.addEventListener('keydown', function (e) {
      if (e.target !== row) return;
      if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); openAgent(a.id); }
    });
    box.appendChild(row);
  });
  var list = $('sideConvs'); list.textContent = '';
  var openId = current.view === 'chat' ? current.chat : null;
  // A row removed from the list moves the next one up under the finger that
  // confirmed the removal; for a moment the list ignores taps so a stray
  // second event cannot open the next row or its menu.
  function listJustChanged() { return Date.now() - listChangedAt < 400; }
  // Archived conversations are listed under "Archived" below, with the
  // agents' archived ones. A draft (`new-`) has no message yet: it is not a
  // record until the first send, so it never takes a sidebar row.
  convs.filter(function (c) { return !c.archived && !/^new-/.test(c.id); }).forEach(function (c) {
    var a = agentById(c.agent);
    var b = h('div', 'conv'); b.setAttribute('role', 'listitem');
    b.setAttribute('aria-current', c.id === openId ? 'true' : 'false');
    b.appendChild(h('span', 'avatar' + (a && a.builtIn ? ' accent' : ''), a ? a.initial : '?'));
    var title = S(c.title);
    b.appendChild(h('span', 'title' + (title ? '' : ' blank'), title || L('空白对话', 'Empty conversation')));
    // Only what asks for the owner is spelled out; an idle conversation
    // carries no mark.
    var note = c.state === 'needs' ? L('等你回答', 'Waiting for you') : convState[c.id] === 'working' ? L('工作中', 'Working') : c.state === 'failed' ? L('上一轮失败', 'Last turn failed') : '';
    if (note) { var n = h('span', 'note' + (c.state === 'needs' ? ' needs' : ''), note); b.appendChild(n); }
    b.appendChild(h('span', 'time', c.at ? dayLabel(new Date(c.at * 1000)) : ''));
    // Persistent trailing "more": opens the actions bottom sheet. The row
    // itself opens the conversation; the menu never depends on hover/right-click.
    var more = h('button', 'more'); more.type = 'button';
    more.title = L('重命名、归档或删除', 'Rename, archive or delete');
    more.setAttribute('aria-label', L('重命名、归档或删除', 'Rename, archive or delete'));
    more.appendChild(icon('more'));
    more.addEventListener('click', function (e) { e.stopPropagation(); if (listJustChanged()) return; openChatMenu(c, more); });
    b.appendChild(more);
    b.addEventListener('click', function () { if (listJustChanged()) return; show('chat', { chat: c.id }); });
    b.addEventListener('keydown', function (e) {
      if (e.target !== b) return;
      if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); show('chat', { chat: c.id }); }
    });
    list.appendChild(b);
  });
  renderArchivedConvs();
}
// Archived conversations under the recent list: restore puts one back
// in the list; delete asks first and is for good.
function renderArchivedConvs() {
  var box = $('archivedConvs'); box.textContent = '';
  var archived = convs.filter(function (c) { return c.archived; });
  box.hidden = !archived.length;
  if (!archived.length) return;
  box.appendChild(h('div', 'section-label', L('已归档的对话', 'Archived conversations')));
  archived.forEach(function (c) {
    var row = h('div', 'archived-row');
    var a = agentById(c.agent);
    row.appendChild(h('span', 'avatar', a ? a.initial : '?'));
    var t = h('span', 't'); t.appendChild(h('span', 'name', S(c.title || '空白对话')));
    t.appendChild(h('span', 'l2', c.at ? L('归档于 ', 'Archived ') + dayLabel(new Date(c.at * 1000)) : ''));
    row.appendChild(t);
    var restore = h('button', 'quiet sm', L('恢复', 'Restore'));
    restore.addEventListener('click', function () { archiveConversation(c, false); });
    row.appendChild(restore);
    var del = h('button', 'quiet sm', L('删除', 'Delete')); del.style.color = 'var(--danger)';
    del.addEventListener('click', function () { deleteConversation(c, del); });
    row.appendChild(del);
    box.appendChild(row);
  });
}
// The time for today, "yesterday" for the day before, the date before that.
function dayLabel(d) {
  var now = new Date(), start = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  var days = Math.round((start - new Date(d.getFullYear(), d.getMonth(), d.getDate())) / 86400000);
  if (days <= 0) return clock(d);
  if (days === 1) return L('昨天', 'Yesterday');
  return L((d.getMonth() + 1) + '月' + d.getDate() + '日', (d.getMonth() + 1) + '/' + d.getDate());
}
// Opens an agent's newest conversation, or starts one for it.
function openAgent(id) {
  var c = convs.filter(function (x) { return x.agent === id; })[0];
  if (c) show('chat', { chat: c.id }); else newChat(id);
}
// Agent actions menu: edit the agent, archive it, or delete it. Renders as a
// bottom sheet on phones and a panel on desktop, mirroring the conversation
// menu. Archive/delete exist only inside the shell, with the same guards the
// edit form footer uses.
function openAgentMenu(a) {
  selectedAgent = a.id;
  var menu = [
    { label: L('编辑智能体', 'Edit agent'), fn: function () { openAgentSettings(a); } }
  ];
  if (live) {
    menu.push({ label: L('归档智能体', 'Archive'), fn: function () {
      if ((liveAgents || []).length < 2) { setStatus(L('至少保留一个智能体', 'Keep at least one agent')); return; }
      agentAction('/api/agents/archive', { id: a.id }, L('已归档 ' + S(a.name) + '，对话记录保留', 'Archived ' + S(a.name) + '; its conversations stay'), false);
    } });
    var deletable = a.id !== 'assistant' && !convs.some(function (c) { return c.agent === a.id; });
    if (deletable) menu.push({ label: L('删除智能体…', 'Delete agent…'), danger: true, fn: function () {
      if ((liveAgents || []).length < 2) { setStatus(L('至少保留一个智能体', 'Keep at least one agent')); return; }
      agentAction('/api/agents/delete', { id: a.id }, L('已删除 ' + S(a.name), 'Deleted ' + S(a.name)), false);
    } });
  }
  openSheet({ title: S(a.name), menu: menu });
}
// Open an agent's settings: push the sidebar away on narrow screens, show the
// agents detail, then open the edit form. Without this the detail pane stays
// hidden behind the sidebar on phones and the tap appears to do nothing.
function openAgentSettings(a) {
  selectedAgent = a.id;
  current.open = true;
  show('agents');
  openEdit(true);
}
// Conversation menu (inside the shell): rename and delete, both stored by
// the Core. Rename edits the title in place; delete moves the directory to
// trash on the Core side and drops it from the list.
// Conversation menu: rename, archive, delete. It opens from the chat
// header's "more" button, from the "more" that appears on a sidebar
// row, and from a right-click on that row. Keyboard: Escape closes,
// items are buttons in order.
var chatMenu = null;
// When the sidebar list last lost or gained a row (see listJustChanged).
var listChangedAt = 0;
function closeChatMenu() { if (chatMenu) { chatMenu.remove(); chatMenu = null; } }
// The row's "more" opens a bottom sheet with the conversation actions;
// the row itself opens the conversation. No hover-only or right-click
// path on touch.
// The menu of an open application. Archiving is last and asks first.
function openAppMenu(a, anchor) {
  var menu = [];
  if (a.state === 'failed') menu.push({ label: L('重新制作', 'Build again'), fn: function () { post('apps/retry', { id: a.id }, function (j) { setStatus(j.ok ? S(a.name) + L('：重新开始制作', ': building again') : appErrorText(j.error)); if (current.view === 'apps') renderApps(); }); } });
  menu.push({ label: L('归档这个应用…', 'Archive this application…'), danger: true, fn: function () { archiveApp(a, anchor); } });
  openSheet({ menu: menu });
}
function archiveApp(a, back) {
  confirmDialog({
    back: back,
    title: L('归档这个应用？', 'Archive this application?'),
    body: L('「' + S(a.name) + '」会从应用列表收起，可在已归档里恢复。', '"' + S(a.name) + '" leaves the application list; it can be restored from the archived ones.'),
    ok: L('归档', 'Archive'), danger: true
  }).then(function (yes) {
    if (!yes) return;
    post('apps/archive', { id: a.id }, function (j) {
      setStatus(j.ok ? S(a.name) + L('已归档，回到列表', ' archived; back to the list') : appErrorText(j.error));
      if (j.ok) setStatusAction(S(a.name) + L('已归档', ' archived'), L('撤销', 'Undo'), function () {
        post('apps/unarchive', { id: a.id }, function (u) { setStatus(u.ok ? S(a.name) + L('已恢复', ' restored') : appErrorText(u.error)); if (u.ok && current.view === 'apps') renderApps(); });
      });
      appsPanelClose(); if (current.view === 'apps') renderApps();
    });
  });
}
function openChatMenu(conv, anchor) {
  var c = conv;
  openSheet({
    menu: [
      { label: L('重命名', 'Rename'), fn: function () { show('chat', { chat: c.id }); renameChat(c); } },
      { label: c.archived ? L('恢复到对话列表', 'Restore to conversations') : L('归档', 'Archive'), fn: function () { archiveConversation(c, !c.archived); } },
      { label: L('删除对话…', 'Delete conversation…'), danger: true, fn: function () { deleteConversation(c, anchor); } }
    ]
  });
}
// Deleting is for good: the owner is asked first, with the way out
// named (archive instead).
function deleteConversation(c, back) {
  confirmDialog({
      back: back,
      title: L('删除这篇对话？', 'Delete this conversation?'),
      body: L('「' + S(c.title || '空白对话') + '」的记录和产出文件会被删除，无法恢复。只是想收起来的话，用「归档」。', 'The record and files of "' + S(c.title || 'Empty conversation') + '" will be deleted for good. To just put it away, use "Archive".'),
      ok: L('删除', 'Delete'), danger: true
    }).then(function (yes) {
      if (!yes) return;
      fetch('/api/conversations/delete', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ conversation: c.id }) })
        .then(function (r) { return r.json(); })
        .then(function (j) {
          if (j.ok === false) throw new Error(j.error || 'failed');
          convs = convs.filter(function (x) { return x.id !== c.id; }); delete threads[c.id]; listChangedAt = Date.now();
          if (current.view === 'chat' && current.chat === c.id) newChat(c.agent); else renderRecent();
          setStatus(L('已删除对话', 'Conversation deleted'));
        })
        .catch(function (e) { setStatus(L('删除失败：' + errorReason(e.message), 'Could not delete: ' + errorReason(e.message)), 'error'); });
    });
}
function archiveConversation(c, archived) {
  fetch('/api/conversations/archive', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ conversation: c.id, archived: archived }) })
    .then(function (r) { return r.json(); })
    .then(function (j) {
      c.archived = !!j.archived; listChangedAt = Date.now();
      if (archived && current.view === 'chat' && current.chat === c.id) newChat(c.agent); else renderRecent();
      var title = S(c.title || '空白对话');
      if (archived) setStatusAction(L('已归档「' + title + '」', 'Archived "' + title + '"'), L('撤销', 'Undo'), function () { archiveConversation(c, false); });
      else setStatus(L('已恢复「' + title + '」', 'Restored "' + title + '"'));
    })
    .catch(function (e) { setStatus(L('归档失败：' + errorReason(e.message), 'Could not archive: ' + errorReason(e.message)), 'error'); });
}
// A question the page asks before something that cannot be undone:
// a dialog with one destructive button. Answers a promise.
function confirmDialog(opts) {
  return new Promise(function (resolve) {
    var o = h('div', 'confirm'); o.id = 'confirm';
    var card = h('div', 'confirm-card'); card.setAttribute('role', 'dialog'); card.setAttribute('aria-modal', 'true'); card.setAttribute('aria-labelledby', 'confirmTitle');
    card.appendChild(h('h2', null, opts.title)).id = 'confirmTitle';
    if (opts.body) card.appendChild(h('p', 'sub', opts.body));
    var row = h('div', 'confirm-row');
    var cancel = h('button', 'quiet', L('取消', 'Cancel')); var ok = h('button', opts.danger ? 'destructive' : 'primary', opts.ok || L('确定', 'OK'));
    var gone = false;
    function done(v) { gone = true; o.remove(); document.removeEventListener('keydown', key, true); if (opts.back && opts.back.focus) opts.back.focus(); resolve(v); }
    function key(e) { if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); done(false); } }
    // The dialog mounts on the next frame and ignores clicks for a moment:
    // the tap that opened it (and any second event the browser derives from
    // it) must land on nothing.
    var opened = 0;
    function settle() { return Date.now() - opened >= 350; }
    cancel.addEventListener('click', function () { if (settle()) done(false); });
    ok.addEventListener('click', function () { if (settle()) done(true); });
    row.appendChild(cancel); row.appendChild(ok); card.appendChild(row); o.appendChild(card);
    document.addEventListener('keydown', key, true);
    requestAnimationFrame(function () { if (gone) return; document.body.appendChild(o); opened = Date.now(); cancel.focus(); });
  });
}
// Bottom sheet: backdrop + panel, used for row menus and confirmations.
// On wide screens it renders as a centered card; on phones it rises from
// the bottom. Tap the backdrop, press Escape, or the caller's action
// closes it. `menu` items and `actions` buttons wire their own fn; the
// promise resolves false on dismiss without an action.
function openSheet(opts) {
  return new Promise(function (resolve) {
    var o = h('div', 'sheet'); o.id = opts.id || 'sheet';
    var back = h('div', 'sheet-backdrop');
    var panel = h('div', 'sheet-panel'); panel.setAttribute('role', 'dialog'); panel.setAttribute('aria-modal', 'true');
    panel.appendChild(h('div', 'sheet-grab'));
    if (opts.title) panel.appendChild(h('h2', 'sheet-title', opts.title));
    if (opts.sub) panel.appendChild(h('p', 'sheet-sub', opts.sub));
    var body = h('div', 'sheet-body');
    if (opts.body) body.appendChild(opts.body);
    if (opts.menu) {
      var menu = h('div', 'sheet-menu');
      opts.menu.forEach(function (m) {
        var b = h('button', 'sheet-menu-item' + (m.danger ? ' danger' : ''), m.label);
        // The item is its own target: the tap that opened the sheet ended on
        // the caller's button, so no opening gesture can reach this handler.
        b.addEventListener('click', function (e) { e.preventDefault(); e.stopPropagation(); if (!settle()) return; close(); m.fn(); });
        menu.appendChild(b);
      });
      body.appendChild(menu);
    }
    panel.appendChild(body);
    if (opts.actions) {
      var acts = h('div', 'sheet-actions');
      opts.actions.forEach(function (a) {
        var b = h('button', a.danger ? 'destructive' : (a.primary ? 'primary' : 'quiet'), a.label);
        b.addEventListener('click', function () { if (!settle()) return; close(); a.fn(); });
        acts.appendChild(b);
      });
      panel.appendChild(acts);
    }
    // The sheet mounts on the next frame, after the click that opened it has
    // finished dispatching, and ignores clicks on the backdrop and on its
    // own items for a moment: no event derived from the opening tap can
    // close it or pick an item. An item always needs its own tap.
    var opened = 0;
    function settle() { return Date.now() - opened >= 350; }
    function close() { o.remove(); document.removeEventListener('keydown', key, true); resolve(false); }
    function key(e) { if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); close(); } }
    back.addEventListener('click', function () { if (settle()) close(); });
    document.addEventListener('keydown', key, true);
    o.appendChild(back); o.appendChild(panel);
    requestAnimationFrame(function () {
      if (closed) return;
      document.body.appendChild(o); opened = Date.now();
      var first = panel.querySelector('input, select, button'); if (first) first.focus();
    });
    var closed = false; var origClose = close;
    close = function () { closed = true; origClose(); };
  });
}
function renameChat(c) {
  var holder = $('chatName'), input = document.createElement('input');
  input.type = 'text'; input.value = S(c.title); input.style.cssText = 'font-weight:600;width:min(420px,50vw);padding:0 var(--space-2)';
  holder.replaceWith(input); input.focus(); input.select();
  function done(save) {
    var title = input.value.trim();
    var name = document.createElement('h1'); name.id = 'chatName';
    input.replaceWith(name);
    if (save && title && title !== S(c.title)) {
      fetch('/api/conversations/rename', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ conversation: c.id, title: title }) })
        .then(function (r) { return r.json(); }).then(function (j) { c.title = j.title || title; renderChatHead(); renderRecent(); })
        .catch(function (e) { setStatus(L('重命名失败：' + errorReason(e.message), 'Could not rename: ' + errorReason(e.message)), 'error'); renderChatHead(); });
    } else renderChatHead();
  }
  input.addEventListener('keydown', function (e) { if (e.key === 'Enter') { e.preventDefault(); done(true); } else if (e.key === 'Escape') { e.preventDefault(); done(false); } });
  input.addEventListener('blur', function () { done(false); });
}
$('chatMore').addEventListener('click', function (e) { e.stopPropagation(); if (chatMenu) closeChatMenu(); else openChatMenu(convById(current.chat) || convs[0], $('chatMore')); });
document.addEventListener('keydown', function (e) { if (e.key === 'Escape' && chatMenu) closeChatMenu(); });
function stateLabel(s) {
  return { working: L('工作中', 'Working'), needs: L('等你回答', 'Waiting for you'), failed: L('上一轮失败', 'Last turn failed'), idle: L('空闲', 'Idle') }[s];
}

// ---- conversation -----------------------------------------------------------------
var convState = {}; // per conversation: working | idle | offline
var convNodeLabel = {}; // per conversation: resolved node name from the SSE `node` event
// The agent a conversation belongs to: looked up through the conversation,
// never through its id (a conversation id never names an agent).
function chatAgent() { var c = convById(current.chat); return c && agentById(c.agent); }
function convById(id) { return convs.filter(function (c) { return c.id === id; })[0]; }
function renderChatHead() {
  var c = convById(current.chat), a = c && agentById(c.agent);
  // `?chat=` may name a stored conversation the live list has not loaded
  // yet; the head fills in once refreshConversations renders again.
  if (!c || !a) return;
  $('chatMore').hidden = !live || /^new-/.test(c.id);
  closeChatMenu();
  $('chatAvatar').textContent = a.initial; $('chatAvatar').className = 'avatar lg' + (a.builtIn ? ' accent' : '');
  // A not-yet-sent draft titles the page "新对话"; the agent is still named
  // in the composer placeholder.
  var draftChat = /^new-/.test(current.chat);
  $('chatName').textContent = draftChat ? L('新对话', 'New conversation') : S(a.name);
  // Subtitle parts: engine, node, model, approval mode. A part that is
  // empty (node not resolved yet, default model, no approval mode) is left
  // out instead of printing an empty " · · " gap; the separator only sits
  // between two non-empty parts.
  var resolved = convNodeLabel[c.id];
  var split = splitEngine(a.engineId);
  var nodePart = '';
  // The node name stands alone in zh (no leading "在 " or space); English
  // keeps the "on " preposition.
  if (resolved) nodePart = L(resolved, 'on ' + resolved);
  else if (split.node === 'auto') nodePart = L('自动', 'Auto');
  else if (split.node !== 'local') nodePart = L(nodeName(split.node), 'on ' + nodeName(split.node));
  var enginePart = a.engine || '';
  var modelPart = modelLabelFor(a) || '';
  var approvalPart = a.approval ? S(a.approval) : '';
  var isNarrow = window.matchMedia('(max-width: 720px)').matches;
  // Phones keep engine · node on the meta line; model and approval mode move
  // into the pill row below. Desktops join every non-empty part in one line.
  var headParts = isNarrow ? [enginePart, nodePart] : [enginePart, nodePart, modelPart, approvalPart];
  var parts = headParts.filter(function (p) { return p && String(p).trim(); });
  $('chatMeta').textContent = parts.join(' · ');
  // Phones: the model and approval mode move into a compact pill row under
  // the header; the meta line keeps engine · node on one line with ellipsis.
  var tags = $('chatMetaTags'); tags.textContent = '';
  [modelPart, approvalPart].filter(function (p) { return p && String(p).trim(); })
    .forEach(function (p) { tags.appendChild(tag(p, true)); });
  tags.hidden = !tags.childNodes.length;
  $('toName').textContent = S(a.name);
  var toAv = $('composer').querySelector('.to .avatar'); toAv.textContent = a.initial; toAv.className = 'avatar' + (a.builtIn ? ' accent' : '');
  var input = $('input'); input.setAttribute('aria-label', L('给' + S(a.name) + '发消息', 'Message ' + S(a.name)));
  input.setAttribute('data-zh-placeholder', '给' + S(a.name) + '发消息'); input.setAttribute('data-en-placeholder', 'Message ' + S(a.name));
  input.placeholder = L('给' + S(a.name) + '发消息', 'Message ' + S(a.name));
  var thread = threads[c.id] || [];
  // The latest turn ended with an error: keep the failure state until the
  // next send. A timeout message (超时) reads 超时, any other error reads 出错.
  var lastError = null;
  for (var i = thread.length - 1; i >= 0; i--) {
    if (thread[i].type === 'error') { lastError = thread[i]; break; }
    if (thread[i].type === 'agent' || thread[i].type === 'user') break;
  }
  var st = convState[c.id] || (c.state === 'failed' ? 'failed' : 'idle');
  var pending = thread.some(function (it) { return it.type === 'decision' && !it.answered && it.pending !== false; });
  var errKind = '';
  if (lastError && st !== 'working' && st !== 'offline') {
    errKind = /超时/.test(S(lastError.text || lastError.title || '')) ? 'timeout' : 'error';
  }
  var text = st === 'working' ? L('工作中', 'Working')
    : st === 'offline' ? L('离线', 'Offline')
    : errKind === 'timeout' ? L('超时', 'Timed out')
    : errKind === 'error' ? L('出错', 'Failed')
    : pending ? L('等你回答', 'Waiting for you')
    : L('空闲', 'Idle');
  var wrap = $('chatState'); wrap.className = 'state' + (st === 'working' ? ' working' : errKind ? ' failed' : pending ? ' needs' : '');
  wrap.querySelector('.dot').className = 'dot' + (st === 'working' ? ' working' : '');
  $('chatStateText').textContent = text;
  // Composer: a pending decision is answered in its card, not here.
  var blocked = pending;
  $('composer').classList.toggle('blocked', blocked);
  $('composer').querySelector('textarea').disabled = blocked;
  $('sendBtn').disabled = blocked;
  $('stopBtn').hidden = st !== 'working';
  $('composerHint').className = 'hint' + (blocked ? ' warn' : '');
  $('composerHint').textContent = blocked ? L('先回答上面的问题', 'Answer the question above first')
    : st === 'working' ? L('工作中，发送的内容会排在下一轮', 'Working; a message queues for the next turn')
    : st === 'offline' ? L('离线，恢复后送达', 'Offline; delivered when back')
    : '';
  $('queueNote').hidden = !queueNoteText; $('queueNote').textContent = queueNoteText;
}
var queueNoteText = '';

// Kinds that are the engine thinking out loud or a status note, not an
// inspectable tool call. Consecutive entries of this kind collapse into one
// summary row; real calls (read / search / execute / …) keep their own card.
var THOUGHT_KINDS = { think: 1, thinking: 1, note: 1, progress: 1, status: 1, message: 1, comment: 1, plan: 1 };
function isThought(it) {
  if (it.thought) return true;
  var k = String(it.kind || '').toLowerCase();
  if (THOUGHT_KINDS[k]) return true;
  var title = String(it.title || it.cmd || it.kind || '');
  // A continuation/status phrase with no executable command reads as thought.
  return /继续处理|思考中|正在思考|进度|thinking|working|status/i.test(title) &&
    !/^(read|file|open|search|grep|find|glob|list|execute|run|bash|write|edit|web|fetch)/i.test(k);
}
function toolIconFor(it) {
  var k = String(it.kind || '').toLowerCase();
  if (/read|file|open/.test(k)) return 'read';
  if (/search|grep|find|glob|list|web|fetch/.test(k)) return 'search';
  if (isThought(it)) return 'think';
  return 'terminal';
}
function toolCaret() {
  var c = h('span', 'caret');
  c.appendChild(icon('chevron'));
  return c;
}
// A labelled meta chip in the expanded body; rendered only when present.
function metaChip(label, value) {
  if (value == null || value === '') return null;
  var chip = h('span', 'meta-chip');
  chip.appendChild(h('span', 'meta-k', label));
  chip.appendChild(document.createTextNode(String(value)));
  return chip;
}
var OUT_LINES = 5, OUT_CHARS = 300;
// Long output: a short summary up front, with a toggle to reveal the rest.
function outputBlock(out) {
  var box = h('div', 'tool-output');
  var full = String(out);
  var lines = full.split('\n');
  var long = lines.length > OUT_LINES || full.length > OUT_CHARS;
  var summary = long ? lines.slice(0, OUT_LINES).join('\n').slice(0, OUT_CHARS) : full;
  var pre = h('pre', null, summary);
  box.appendChild(pre);
  if (long) {
    var more = h('button', 'output-more', L('展开全量', 'Show all'));
    more.addEventListener('click', function (e) {
      e.preventDefault(); e.stopPropagation();
      var open = box.classList.toggle('full');
      pre.textContent = open ? full : summary;
      more.textContent = open ? L('收起', 'Collapse') : L('展开全量', 'Show all');
    });
    box.appendChild(more);
  }
  return box;
}
function toolBody(it) {
  var body = h('div', 'tool-body');
  var detail = false;
  if (it.cmd) {
    var row = h('div', 'tool-row');
    row.appendChild(h('span', 'meta-k', L('命令', 'Command')));
    row.appendChild(h('span', 'tool-cmd', it.cmd));
    body.appendChild(row); detail = true;
  }
  var meta = h('div', 'tool-meta');
  var ms = metaChip(L('耗时', 'Duration'), it.ms);
  var ec = metaChip(L('退出码', 'Exit code'), it.exitCode);
  if (ms) meta.appendChild(ms);
  if (ec) meta.appendChild(ec);
  if (meta.childNodes.length) { body.appendChild(meta); detail = true; }
  if (it.atStart || it.atEnd) {
    var times = h('div', 'tool-row');
    times.appendChild(h('span', 'meta-k', L('时间', 'Time')));
    times.appendChild(h('span', 'tool-cmd', (it.atStart || '?') + ' → ' + (it.atEnd || '?')));
    body.appendChild(times); detail = true;
  }
  if (it.out) { body.appendChild(outputBlock(it.out)); detail = true; }
  if (!detail) body.appendChild(h('div', 'tool-empty', L('没有可展开的详情。', 'No detail available.')));
  return body;
}
function elTool(it) {
  var d = h('details', 'tool');
  var running = it.state === 'running';
  // Running rows open by themselves; finished rows stay folded unless the
  // user pinned them open. The toggle event persists the user's choice.
  d.open = running ? true : it.expanded === true;
  var s = document.createElement('summary');
  s.appendChild(icon(toolIconFor(it)));
  // The hub forwards the node's tool title (#91); fall back to the kind
  // (command) when no title was sent.
  var title = it.title || it.cmd || it.kind || '';
  s.appendChild(h('span', 'cmd', title));
  var r = h('span', 'result ' + (it.state === 'fail' ? 'fail' : running ? 'running' : ''));
  var label = it.state === 'done' ? L('完成', 'done') : it.state === 'fail' ? L('失败', 'failed') : L('运行中…', 'running…');
  // The duration/detail is a suffix after the label; the separator is
  // printed only when a detail follows, never as a dangling " ·".
  r.textContent = it.ms ? label + ' · ' + it.ms : label;
  s.appendChild(r);
  s.appendChild(toolCaret());
  d.appendChild(s);
  d.appendChild(toolBody(it));
  d.addEventListener('toggle', function () { it.expanded = d.open; });
  return d;
}
// A collapsed run of consecutive thinking/status notes: one summary line that
// expands on tap to list each note.
function elThoughts(group) {
  var d = h('details', 'thoughts');
  var running = group.some(function (it) { return it.state === 'running'; });
  d.open = running ? true : group.expanded === true;
  var s = document.createElement('summary');
  s.appendChild(icon('think'));
  s.appendChild(h('span', 'cmd', L('思考中', 'Thinking') + ' ×' + group.length));
  s.appendChild(toolCaret());
  d.appendChild(s);
  var list = h('div', 'thought-list');
  group.forEach(function (it) {
    var item = h('div', 'thought-item');
    item.appendChild(h('div', 'thought-text', it.thought || it.title || it.cmd || it.kind || ''));
    var parts = [];
    if (it.ms) parts.push(it.ms);
    if (it.atStart) parts.push(it.atStart + (it.atEnd ? ' → ' + it.atEnd : ''));
    if (parts.length) item.appendChild(h('div', 'thought-meta', parts.join(' · ')));
    list.appendChild(item);
  });
  d.appendChild(list);
  d.addEventListener('toggle', function () { group.expanded = d.open; });
  return d;
}
// A card an application answered a tool call with: data the app gave,
// drawn here in Troupe's own look (never HTML from the app). Fields:
// title, subtitle, text, fields {k: v}, items [{title, text}], link
// (a page of the app to open).
function elCard(it) {
  var c = it.card || {};
  var d = h('div', 'app-card');
  var head = h('div', 'app-card-head');
  head.appendChild(h('span', 'glyph', S((it.app || '?').charAt(0).toUpperCase())));
  var names = h('span', 'names'); names.appendChild(h('span', 'app', S(it.app || '')));
  if (it.tool) names.appendChild(h('span', 'tool', S(it.tool))); head.appendChild(names);
  d.appendChild(head);
  var body = h('div', 'app-card-body');
  function line(cls, v) { if (typeof v === 'string' || typeof v === 'number') { var x = h('div', cls); x.textContent = String(v); body.appendChild(x); } }
  line('title', c.title); line('subtitle', c.subtitle); line('text', c.text);
  if (c.fields && typeof c.fields === 'object' && !Array.isArray(c.fields)) {
    var rows = h('dl', 'fields');
    Object.keys(c.fields).forEach(function (k) { rows.appendChild(h('dt', null, S(k))); rows.appendChild(h('dd', null, S(String(c.fields[k])))); });
    body.appendChild(rows);
  }
  if (Array.isArray(c.items)) c.items.forEach(function (it2) {
    var li = h('li');
    if (typeof it2 === 'string') li.textContent = it2;
    else { if (it2 && it2.title) li.appendChild(h('span', 't', S(it2.title))); if (it2 && it2.text) li.appendChild(h('span', 'x', S(it2.text))); }
    body.appendChild(li);
  });
  if (typeof c.link === 'string' && c.link) {
    var open = h('button', 'sm', L('在应用里打开', 'Open in the app'));
    open.addEventListener('click', function () { if (live) { current.app = it.app; show('apps', { app: it.app }); } });
    body.appendChild(open);
  }
  if (!body.childNodes.length) body.appendChild(h('div', 'empty', L('这个应用没有给出可以显示的内容。', 'This app gave nothing to show.')));
  d.appendChild(body);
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
  // Buttons belong only to the in-flight question. A history record is
  // decided: show the picked answer (or the refused fallback), no actions.
  var pending = !it.answered && it.pending !== false;
  // The card stays inline in the thread; confirmations only carry the
  // warning edge, not the fixed modal backdrop used by confirmDialog.
  var d = h('div', 'decision' + (it.kind === 'confirm' && pending ? ' confirm-card' : '') + (pending ? '' : ' answered'));
  var kind = h('span', 'kind'); kind.appendChild(icon(it.kind === 'confirm' ? 'alert' : 'chat'));
  kind.appendChild(document.createTextNode(pending
    ? (it.kind === 'confirm' ? L('需要你确认', 'Confirm') : L('智能体问你', 'Asked you'))
    : L('已决定', 'Decided')));
  d.appendChild(kind);
  var q = h('div', 'q'); q.textContent = S(it.q);
  if (it.detail) q.appendChild(h('div', 'detail', S(it.detail)));
  d.appendChild(q);
  if (it.answered || !pending) {
    var ans = h('div', 'answer'); ans.appendChild(icon('check'));
    var aa = h('span', 'a');
    aa.textContent = it.answered ? (typeof it.answered === 'string' ? it.answered : S(it.answered)) : L('已拒绝', 'Refused');
    ans.appendChild(aa); ans.appendChild(h('span', 'expiry', L('已回答', 'answered')));
    d.appendChild(ans);
  }
  if (pending) {
    var opts = h('div', 'options');
    it.options.forEach(function (o, i) {
      var label = typeof o === 'string' ? o : S(o.t);
      var b = h('button', i === 0 ? 'primary' : '', label);
      b.addEventListener('click', function () { answer(d, it, label, typeof o === 'string' ? null : o.v); });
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
function answer(node, it, label, value) {
  it.answered = label;
  it.pending = false;
  // A live engine question is answered through the Core.
  if (it.onAnswer && value) it.onAnswer(value);
  var fresh = elDecision(it); node.replaceWith(fresh);
  var c = convById(current.chat); c.state = 'idle';
  setStatus(L('已回答：', 'Answered: ') + label);
  renderRecent(); renderChatHead(); renderSchedules();
}
function renderThread() {
  var box = $('thread'); box.textContent = '';
  var a = chatAgent(), lastWho = null;
  var items = threads[current.chat];
  // A draft with no message yet: a centered welcome state, composer below
  // ready to type. Nothing is stored until the first send.
  if (/^new-/.test(current.chat) && (!items || !items.length)) box.appendChild(welcomeBlock(a));
  for (var i = 0; i < items.length; i++) {
    var it = items[i];
    if (it.type === 'user') { box.appendChild(elMsg('user', S(it.text), null)); if (live && it.idx !== undefined) box.lastChild.appendChild(elTurnActs(it)); lastWho = 'user'; continue; }
    if (it.type === 'agent') { box.appendChild(elMsg('agent', S(it.text), lastWho === 'user' ? a : null)); lastWho = 'agent'; continue; }
    lastWho = it.type;
    // Collapse a consecutive run of thinking/status notes into one summary;
    // real tool calls stay individual cards.
    if (it.type === 'tool' && isThought(it)) {
      var group = [];
      while (i < items.length && items[i].type === 'tool' && isThought(items[i])) { group.push(items[i]); i++; }
      box.appendChild(elThoughts(group));
      i--;
      continue;
    }
    if (it.type === 'tool') box.appendChild(elTool(it));
    else if (it.type === 'queued') box.appendChild(elQueued(it));
    else if (it.type === 'card') box.appendChild(elCard(it));
    else if (it.type === 'instructions') box.appendChild(h('div', 'queue-note', L('已把职责说明发给引擎：', 'Instructions given to the engine: ') + S(it.text)));
    else if (it.type === 'artifact') box.appendChild(elArtifact(it));
    else if (it.type === 'handoff') {
      var ho = h('div', 'handoff'); ho.appendChild(icon('handoff'));
      var b = agentById(it.to); ho.appendChild(h('span', 'avatar' + (b.builtIn ? ' accent' : ''), b.initial));
      ho.insertAdjacentHTML('beforeend', S(it.text));
      if (it.done) ho.appendChild(h('span', 'pill idle', L('已回复', 'replied')));
      box.appendChild(ho);
    } else if (it.type === 'decision') box.appendChild(elDecision(it));
    else if (it.type === 'aborted') {
      box.appendChild(h('div', 'queue-note', L('这一轮已停止', 'This turn was stopped') + (S(it.text) ? '：' + S(it.text) : '')));
    }
    else if (it.type === 'error') {
      var e = h('div', 'turn-error'); var t = h('div', 't'); t.appendChild(icon('alert')); t.appendChild(document.createTextNode(S(it.title)));
      e.appendChild(t); e.appendChild(h('p', null, S(it.text)));
      var acts = h('div', 'actions');
      var rb = h('button', 'sm', L('重试', 'Retry')); rb.addEventListener('click', function () { retry(); });
      var lb = h('button', 'quiet sm', L('查看日志', 'View log'));
      acts.appendChild(rb); acts.appendChild(lb); e.appendChild(acts); box.appendChild(e);
    }
  }
  var tr = $('transcript'); tr.scrollTop = tr.scrollHeight;
}
// Empty draft: a heading, one welcome line, the composer below. The state
// holds on the page only; the first message creates and names the record.
function welcomeBlock(a) {
  var w = h('div', 'welcome');
  w.appendChild(h('div', 'welcome-title', L('新对话', 'New conversation')));
  var who = a ? S(a.name) : '';
  w.appendChild(h('div', 'welcome-line', who ? L('先写一句话，' + who + '就开始。', 'Say a few words to start with ' + who + '.') : L('先写一句话开始。', 'Say a few words to start.')));
  return w;
}
function elMsg(who, text, showName) {
  var m = h('div', 'msg ' + who);
  if (who === 'agent' && showName) {
    var w = h('div', 'who'); w.appendChild(h('span', 'avatar' + (showName.builtIn ? ' accent' : ''), showName.initial)); w.appendChild(document.createTextNode(S(showName.name)));
    m.appendChild(w);
  }
  var body = h('div', 'body');
  if (who === 'agent' && /\S/.test(text)) { body.classList.add('md'); body.appendChild(mdNode(text)); }
  else body.textContent = text;
  m.appendChild(body);
  return m;
}
// Markdown an agent writes, rendered to sanitized DOM by public/md.js:
// paragraphs, headings, lists (ordered, unordered, nested, task),
// blockquotes, fenced code, tables, hr, links, inline code, bold, italic.
// The renderer escapes every text node and restricts link schemes; the
// fragment carried here holds no raw reply HTML.
function mdNode(text) {
  var wrap = document.createElement('div');
  wrap.innerHTML = md.mdToHtml(text);
  var frag = document.createDocumentFragment();
  while (wrap.firstChild) frag.appendChild(wrap.firstChild);
  return frag;
}
function retry() {
  var c = convById(current.chat);
  threads[c.id] = threads[c.id].filter(function (it) { return it.type !== 'error'; });
  c.state = 'working'; convState[c.id] = 'working';
  setStatus(L('已重新开始', 'Retried')); renderThread(); renderChatHead(); renderRecent();
  setTimeout(function () { convState[c.id] = 'idle'; c.state = 'idle'; renderChatHead(); renderRecent(); }, 1500);
}

// Live engine: inside the desktop shell a turn goes to the Core, which
// runs the member's engine and streams the reply back (POST /api/chat,
// server-sent events: chunk / done / error). The file:// preview has no
// shell and keeps the fixture turn below.
var liveAbort = null;
// Poll timer kept while a dropped stream is followed up through history,
// so a long turn is not lost when the browser SSE connection closes early.
var recoveryTimer = null;
function stopRecovery() { if (recoveryTimer) { clearTimeout(recoveryTimer); recoveryTimer = null; } }
// A turn has reached its stored final entry: an agent reply, an error, or
// an abort. Questions and partial chunks do not end it.
function historyTurnFinal(events) {
  var last = events[events.length - 1];
  return !!last && ['agent', 'error', 'aborted'].indexOf(last.type) >= 0;
}
// The stream ended before a final frame: keep polling history until the
// turn's final entry lands, then re-render from what the Core recorded.
function recoverFromEarlyStream(c) {
  if (recoveryTimer || !live) return;
  var tick = function () {
    fetch('/api/history', { method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ conversation: c.id }) })
    .then(function (r) { return r.json(); })
    .then(function (j) {
      if (historyTurnFinal(j.events || [])) { recoveryTimer = null; loadHistory(c.id); finishTurn(c); }
      else { recoveryTimer = setTimeout(tick, 10000); }
    })
    .catch(function () { recoveryTimer = setTimeout(tick, 10000); });
  };
  recoveryTimer = setTimeout(tick, 10000);
}

// Stored conversations: inside the shell the sidebar lists what the Core
// kept (POST /api/conversations) instead of the fixtures. A conversation
// that exists only on this page (not yet sent) stays at the top.
function refreshConversations(after) {
  fetch('/api/conversations', { method: 'POST' })
  .then(function (r) { return r.json(); })
  .then(function (j) {
    var local = convs.filter(function (c) { return /^new-/.test(c.id) && !j.conversations.some(function (s) { return s.id === c.id; }); });
    convs.length = 0;
    local.concat(j.conversations.map(function (s) {
      return { id: s.id, agent: s.agent, title: s.title, at: s.at, state: s.state };
    })).forEach(function (c) { convs.push(c); });
    renderRecent(); if (current.view === 'chat') renderChatHead(); if (after) after();
  })
  .catch(function () { if (after) after(); });
}
function clock(d) { var p = function (n) { return (n < 10 ? '0' : '') + n; }; return p(d.getHours()) + ':' + p(d.getMinutes()); }
// A saved event becomes the same item the live turn would have drawn.
function fromEvent(e) {
  var t = function (s) { return { zh: s, en: s }; };
  if (e.type === 'user') return { type: 'user', text: t(e.text) };
  if (e.type === 'agent') return { type: 'agent', text: t(e.text || '') };
  if (e.type === 'aborted') return { type: 'aborted', text: t(e.text || '') };
  if (e.type === 'instructions') return { type: 'instructions', text: t(e.text || '') };
  if (e.type === 'card') return { type: 'card', app: e.app || '', tool: e.tool || '', card: e.card || {} };
  if (e.type === 'tool') return {
    type: 'tool', id: e.toolCallId, title: e.title || '', kind: e.kind || '',
    state: e.status === 'completed' ? 'done' : e.status === 'failed' ? 'fail' : 'done',
    // Detail fields are read defensively: the stored event currently carries
    // only title/kind/status, so command, output, exit code and timing stay
    // blank until the backend forwards them.
    cmd: e.command || e.cmd || '', out: e.output || e.out || '',
    exitCode: e.exitCode != null ? e.exitCode : null,
    ms: e.duration || e.ms || '', atStart: e.startedAt || e.atStart || '',
    atEnd: e.endedAt || e.atEnd || '', thought: e.thought || e.text || ''
  };
  if (e.type === 'question') {
    // A history record is a decided entry: it carries the picked option (or
    // "refused") and never shows buttons again. Only the live in-flight
    // question stays pending.
    var decided = e.answer != null && e.answer !== '';
    var chosen = decided ? optionLabel(e.answer, e.answer === 'refused' ? L('已拒绝', 'Refused') : e.answer) : null;
    return { type: 'decision', kind: e.kind === 'edit' || e.kind === 'execute' ? 'confirm' : 'ask',
      q: t(e.title), detail: kindLabel(e.kind), pending: false, answered: chosen,
      options: (e.options || []).map(function (o) {
        var id = typeof o === 'object' && o ? (o.optionId || o.id) : o;
        var name = typeof o === 'object' && o ? o.name : o;
        return { t: t(optionLabel(id, name)), v: id };
      }) };
  }
  return { type: 'error', title: t(L('引擎没有回答', 'The engine did not answer')), text: t(e.text) };
}
function loadHistory(id) {
  threads[id] = []; renderThread();
  fetch('/api/history', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ conversation: id }) })
  .then(function (r) { return r.json(); })
  .then(function (j) {
    threads[id] = (j.events || []).map(function (e, i) { var it = fromEvent(e); if (it.type === 'user') it.idx = i; return it; }).reduce(function (acc, it) {
      // A tool call is stored when it starts and when it ends; the thread shows it once, as it ended.
      if (it.type === 'tool') {
        var prior = acc.filter(function (x) { return x.type === 'tool' && x.id === it.id; })[0];
        if (prior) { prior.state = it.state; return acc; }
      }
      acc.push(it); return acc;
    }, []);
    if (current.chat === id && current.view === 'chat') renderThread();
  });
}
function newChat(agentId) {
  var agent = typeof agentId === 'string' ? agentId : (liveAgents && liveAgents.length ? liveAgents[0].id : 'assistant');
  // An empty draft for the same agent is the new conversation; opening
  // "new" again does not pile up blank rows.
  var open = convs.filter(function (c) { return /^new-/.test(c.id) && c.agent === agent && !(threads[c.id] && threads[c.id].length); })[0];
  if (open) { show('chat', { chat: open.id }); return; }
  var id = 'new-' + Date.now();
  // This record lives only on the page: it is hidden from the sidebar and
  // nothing reaches the Core until the first send, which creates and names
  // the stored conversation.
  convs.unshift({ id: id, agent: agent, title: '', at: Date.now() / 1000, state: 'idle' });
  threads[id] = [];
  show('chat', { chat: id });
}
if (live) {
  convs.length = 0; Object.keys(threads).forEach(function (k) { delete threads[k]; });
  // The first paint runs before /api/conversations answers, so the landing
  // conversation exists now; the refresh keeps it above the stored ones.
  newChat('assistant');
  refreshConversations();
}
// ---- conversation control ---------------------------------------------------
// Under a message the owner sent: take the conversation back to before
// it (the engine then answers with only what came before in mind), or
// start a second conversation from that point. Both are the Core's
// (POST /api/conversations/rewind, /fork); neither works mid-turn.
function elTurnActs(it) {
  var acts = h('div', 'acts');
  var back = h('button', 'quiet sm', L('回退到这里', 'Rewind to here'));
  var fork = h('button', 'quiet sm', L('从这里分叉', 'Fork from here'));
  back.addEventListener('click', function () { rewindTo(convById(current.chat), it.idx); });
  fork.addEventListener('click', function () { forkFrom(convById(current.chat), it.idx); });
  acts.appendChild(back); acts.appendChild(fork); return acts;
}
function rewindTo(c, keep) {
  if (convState[c.id] === 'working') { setStatus(L('这一轮结束后再回退', 'Rewind after this turn')); return; }
  fetch('/api/conversations/rewind', { method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ conversation: c.id, keep: keep }) })
  .then(function (r) { return r.json(); })
  .then(function (j) {
    if (!j.ok) { setStatus(L('这一轮结束后再回退', 'Rewind after this turn')); return; }
    setStatus(L('已回退到第 ', 'Rewound to before message ') + (keep + 1));
    loadHistory(c.id); refreshConversations();
  });
}
function forkFrom(c, keep) {
  fetch('/api/conversations/fork', { method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ conversation: c.id, keep: keep }) })
  .then(function (r) { return r.json(); })
  .then(function (j) {
    if (!j.ok || !j.conversation) return;
    setStatus(L('已分叉出一条新对话', 'Forked into a new conversation'));
    refreshConversations(function () { show('chat', { chat: j.conversation }); });
  });
}
// A message sent while a turn runs waits its turn: it is shown in the
// thread with a way to cut in (stop the running turn and send it now)
// or to take it back.
var queued = {}; // conversation id -> [{ text }]
function elQueued(it) {
  var c = convById(current.chat);
  var q = h('div', 'queued');
  q.appendChild(h('span', null, S(it.text)));
  var now = h('button', 'quiet sm', L('立即发送', 'Send now'));
  var drop = h('button', 'quiet sm', L('撤回', 'Remove'));
  now.addEventListener('click', function () { unqueue(c.id, it); stop(); send(it.text); });
  drop.addEventListener('click', function () { unqueue(c.id, it); });
  q.appendChild(now); q.appendChild(drop); return q;
}
function unqueue(id, it) {
  queued[id] = (queued[id] || []).filter(function (t) { return t !== it.text; });
  threads[id] = threads[id].filter(function (x) { return x !== it; });
  renderThread();
}
// ---- notifications in a browser (the LAN entry on a phone) --------------------
// The page is usually not in front there, so a question or a finished
// turn becomes a system notification. The desktop shell shows its own
// and the WebView is left alone.
var inWebView = !!(window.chrome && window.chrome.webview);
function notificationsOn() { return !inWebView && typeof Notification !== 'undefined' && Notification.permission === 'granted'; }
// Mirror the Core's quiet window on this device: suppress ordinary events in
// the quiet period; an important event (question, waiting confirmation) is
// exempt unless the owner turned the exemption off.
function quietMuted(important) {
  var p = liveSettings || {};
  if (!p['notify.quiet']) return false;
  var now = new Date(), mins = now.getHours() * 60 + now.getMinutes();
  var pm = function (s) { var m = /^(\d{1,2}):(\d{2})$/.exec(s || ''); return m ? +m[1] * 60 + +m[2] : null; };
  var sv = pm(p['notify.quietStart']), ev = pm(p['notify.quietEnd']);
  var start = sv != null ? sv : 23 * 60, end = ev != null ? ev : 8 * 60;
  var active = start <= end ? (mins >= start && mins <= end) : (mins >= start || mins < end);
  if (!active) return false;
  return !(important && p['notify.important'] !== false);
}
function pageNotify(title, body, important) {
  if (!notificationsOn()) return;
  if (quietMuted(!!important)) return;
  try { new Notification(title, { body: body || '' }); } catch (e) {}
}
// Permission needs a user gesture; the first send is one.
function askNotificationPermission() {
  if (inWebView || typeof Notification === 'undefined' || Notification.permission !== 'default') return;
  try { var p = Notification.requestPermission(); if (p && p.catch) p.catch(function () {}); } catch (e) {}
}
function sendLive(text) {
  var c = convById(current.chat), a = chatAgent();
  // A turn is running: the message waits behind it.
  if (convState[c.id] === 'working') {
    queued[c.id] = (queued[c.id] || []); queued[c.id].push(text);
    threads[c.id].push({ type: 'queued', text: { zh: text, en: text } });
    $('input').value = ''; autosize(); renderThread(); return;
  }
  threads[c.id].push({ type: 'user', text: { zh: text, en: text } });
  // The first message names a new conversation, as the stored title will.
  if (/^new-/.test(c.id) && !S(c.title)) c.title = text.length > 40 ? text.slice(0, 40) + '…' : text;
  convState[c.id] = 'working'; c.state = 'working';
  $('input').value = ''; autosize();
  var reply = { type: 'agent', text: { zh: '', en: '' } };
  threads[c.id].push(reply);
  stopRecovery();
  var buf = '', controller = new AbortController(); liveAbort = controller;
  var finalSeen = false;
  function fail(message) {
    finalSeen = true;
    threads[c.id] = threads[c.id].filter(function (it) { return it !== reply; });
    threads[c.id].push({ type: 'error', title: { zh: '引擎没有回答', en: 'The engine did not answer' }, text: { zh: message, en: message } });
    finishTurn(c);
  }
  fetch('/api/chat', { method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ agent: a.id, conversation: c.id, text: text }), signal: controller.signal })
  .then(function (r) {
    if (!r.ok) { fail('HTTP ' + r.status); return; }
    var reader = r.body.getReader(), dec = new TextDecoder(), pending = '';
    function frame(block) {
      var name = (block.match(/^event: (.*)$/m) || [])[1], data = (block.match(/^data: (.*)$/m) || [])[1];
      if (!name || !data) return;
      var j = JSON.parse(data);
      if (name === 'chunk') { buf += j.text; reply.text = { zh: buf, en: buf }; renderThread(); }
      else if (name === 'node') { convNodeLabel[c.id] = j.name || (j.id ? nodeName(j.id) : ''); renderChatHead(); }
      else if (name === 'done') { finalSeen = true; finishTurn(c); }
      else if (name === 'question') askLive(c, j);
      else if (name === 'tool') toolLive(c, j);
      else if (name === 'error') fail(j.message || 'engine error');
    }
    function pump() {
      return reader.read().then(function (res) {
        if (res.done) {
          // Stream closed without a final frame: the turn may still be
          // running server-side. Follow it through history instead of
          // ending the thread here.
          if (finalSeen) finishTurn(c); else recoverFromEarlyStream(c);
          return;
        }
        pending += dec.decode(res.value, { stream: true });
        var parts = pending.split('\n\n'); pending = parts.pop();
        parts.forEach(frame); renderThread(); return pump();
      });
    }
    return pump();
  })
  .catch(function (e) {
    if (e.name === 'AbortError') return;
    if (finalSeen) { finishTurn(c); return; }
    // Connection dropped mid-turn: poll history until the final entry lands.
    recoverFromEarlyStream(c);
  });
  renderThread(); renderChatHead(); renderRecent();
}
// A tool call as the engine reports it: one entry per call, placed before
// the reply, updated when the call ends.
function toolLive(c, j) {
  var items = threads[c.id];
  var t = items.filter(function (it) { return it.type === 'tool' && it.id === j.toolCallId; })[0];
  if (!t) {
    t = { type: 'tool', id: j.toolCallId, title: j.title || '', kind: j.kind || '', state: 'running', ms: '' };
    items.splice(Math.max(0, items.length - 1), 0, t);
  }
  if (j.title) t.title = j.title;
  if (j.command) t.cmd = j.command;
  if (j.output) t.out = j.output;
  if (j.exitCode != null) t.exitCode = j.exitCode;
  if (j.duration) t.ms = j.duration;
  var finished = j.status === 'completed' || j.status === 'failed';
  if (j.status === 'completed') t.state = 'done';
  else if (j.status === 'failed') t.state = 'fail';
  // A running entry stays open while live; once it ends it folds away again,
  // unless the user manually pinned it open.
  if (finished) t.expanded = false;
  renderThread();
}
function finishTurn(c) {
  liveAbort = null;
  convState[c.id] = 'idle'; c.state = 'idle';
  renderThread(); renderChatHead(); renderRecent();
  // Not in front (another tab, the phone's screen off): the reply is
  // announced; a queued message goes out next without one.
  if (document.hidden && !(queued[c.id] || []).length) {
    var last = threads[c.id].filter(function (it) { return it.type === 'agent'; }).pop();
    if (last && S(last.text)) pageNotify(L('回复完成', 'Reply ready'), S(last.text).slice(0, 120), false);
  }
  // The Core now has this conversation; list it where it belongs.
  refreshConversations();
  if (current.view === 'apps') loadArtifacts(function () { renderAppsList(); });
  // The next message waiting behind this turn goes out now.
  var q = queued[c.id] || [];
  if (q.length) {
    var next = q.shift();
    threads[c.id] = threads[c.id].filter(function (it) { return !(it.type === 'queued' && S(it.text) === next); });
    send(next);
  }
}
// The engine asks before editing or running something: a confirmation
// card in the thread, answered with the option the owner picks.
function askLive(c, j) {
  var detail = kindLabel(j.kind);
  if (document.hidden) pageNotify(L('智能体在等你回答', 'An agent waits for your answer'), j.title, true);
  threads[c.id].push({ type: 'decision', kind: 'confirm', q: { zh: j.title, en: j.title }, detail: detail, pending: true,
    options: j.options.map(function (o) { return { t: t(optionLabel(o.optionId, o.name)), v: o.optionId }; }),
    onAnswer: function (v) {
      fetch('/api/chat/answer', { method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ conversation: c.id, optionId: v }) });
    } });
  renderThread();
}
var timers = [];
function send(text) {
  if (live) return sendLive(text);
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
  if (live && liveAbort) {
    var lc = convById(current.chat);
    liveAbort.abort(); liveAbort = null;
    stopRecovery();
    fetch('/api/chat/cancel', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ conversation: lc.id }) });
    setStatus(L('已停止这一轮', 'Turn stopped')); finishTurn(lc); return;
  }
  timers.forEach(clearTimeout); timers = [];
  var c = convById(current.chat); convState[c.id] = 'idle'; c.state = 'idle';
  threads[c.id] = threads[c.id].filter(function (it) { return !(it.type === 'tool' && it.state === 'running'); });
  setStatus(L('已停止这一轮', 'Turn stopped')); renderThread(); renderChatHead(); renderRecent();
}
$('sendBtn').addEventListener('click', function () { var v = $('input').value.trim(); if (v) { askNotificationPermission(); send(v); } });
$('input').addEventListener('keydown', function (e) {
  if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); $('sendBtn').click(); }
});
function autosize() { var t = $('input'); t.style.height = 'auto'; t.style.height = Math.min(t.scrollHeight, 200) + 'px'; }
$('input').addEventListener('input', autosize);
$('stopBtn').addEventListener('click', stop);
$('newChat').addEventListener('click', function () { newChat(); setTimeout(function () { $('input').focus(); }, 50); });

// ---- viewport / keyboard state ---------------------------------------------------
// Keep --vvh on the live visual viewport so the composer stays above the
// mobile keyboard; the dvh value in CSS is the fallback. Never 100vh.
function applyViewport() {
  var vv = window.visualViewport;
  var h = vv ? vv.height : window.innerHeight;
  document.documentElement.style.setProperty('--vvh', h + 'px');
}
if (window.visualViewport) {
  window.visualViewport.addEventListener('resize', applyViewport);
  window.visualViewport.addEventListener('scroll', applyViewport);
}
window.addEventListener('resize', applyViewport);
applyViewport();

function blurFocused() {
  var ae = document.activeElement;
  if (ae && (ae.tagName === 'INPUT' || ae.tagName === 'TEXTAREA')) ae.blur();
}
// Focusing the input jumps to the newest message; scrolling the transcript
// dismisses the keyboard (iOS on-drag equivalent); tapping blank space does too.
$('input').addEventListener('focus', function () { var tr = $('transcript'); tr.scrollTop = tr.scrollHeight; });
$('transcript').addEventListener('touchmove', function () { blurFocused(); }, { passive: true });
$('transcript').addEventListener('click', function (e) { if (e.target === this || e.target.classList.contains('thread')) blurFocused(); });

// Reconnect: back from the lock screen, after a network switch, or after a
// stream error — refetch the open conversation's history so no streamed
// reply is missed; the login session is never dropped.
function resyncAfterReconnect() {
  if (!live) return;
  refreshConversations();
  if (current.view === 'chat' && current.chat) loadHistory(current.chat);
}
document.addEventListener('visibilitychange', function () { if (!document.hidden) resyncAfterReconnect(); });
window.addEventListener('online', resyncAfterReconnect);

// Conversation list refresh affordance (pull-to-refresh equivalent).
$('refreshConvs').addEventListener('click', function () {
  refreshAgents(function () { refreshConversations(); if (current.view === 'chat') renderThread(); });
  setStatus(L('已刷新', 'Refreshed'));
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
document.addEventListener('keydown', function (e) { if (e.key === 'Escape' && appHistoryOpen) { appHistoryOpen = false; if (current.view === 'apps') renderApps(); } });

// ---- Agents ------------------------------------------------------------------------
var selectedAgent = 'assistant';
// Set inside the shell: hides the delete button for an agent that has
// conversations, as the Core refuses to delete those.
var syncAgentDelete = function () {};
function renderAgents() {
  // Test seam: the click test sets this to abort one render step, proving the
  // other panels and the static sidebar copy survive an isolated failure.
  if (typeof window !== 'undefined' && window.__troupeBreakRender === 'renderAgents') throw new Error('injected render break');
  var box = $('memberList'); box.textContent = '';
  agents.forEach(function (a) {
    var b = h('button', 'row-item'); b.setAttribute('aria-current', a.id === selectedAgent ? 'true' : 'false');
    b.appendChild(h('span', 'avatar lg' + (a.builtIn ? ' accent' : ''), a.initial));
    var t = h('span', 't'); var l1 = h('span', 'l1'); l1.appendChild(h('span', 'name', S(a.name))); if (a.builtIn) l1.appendChild(tag(L('内置', 'built-in')));
    t.appendChild(l1); t.appendChild(h('span', 'l2', S(a.description) + ' · ' + a.engine));
    b.appendChild(t);
    var side = h('span', 'side');
    side.appendChild(pill(a.state === 'needs' ? 'needs' : a.state === 'working' ? 'working' : a.state === 'offline' ? 'offline' : 'idle', agentLabel(a)));
    b.appendChild(side);
    b.addEventListener('click', function () { selectedAgent = a.id; renderAgents(); });
    box.appendChild(b);
  });
  var a = agentById(selectedAgent);
  $('mAvatar').textContent = a.initial; $('mAvatar').className = 'avatar lg' + (a.builtIn ? ' accent' : '');
  $('mName').textContent = S(a.name);
  var p = $('mPill'); p.className = 'pill ' + (a.state === 'needs' ? 'needs' : a.state === 'working' ? 'working' : a.state === 'offline' ? 'offline' : 'idle'); p.textContent = agentLabel(a);
  $('mEngineSub').textContent = L('引擎：', 'Engine: ') + a.engine + ' · ' + L('模型 ', 'model ') + modelLabelFor(a) + (a.state === 'offline' ? ' · ' + L('未登录', 'not signed in') : '');
  $('mInstructions').textContent = S(a.instructions);
  var sk = $('mSkills'); sk.textContent = '';
  (a.skills || []).forEach(function (s) { sk.appendChild(tag(s, true)); });
  if (!(a.skills || []).length) sk.appendChild(h('span', null, L('没有启用技能', 'No skills enabled'))).style.color = 'var(--muted)';
  var cn = $('mConns'); cn.textContent = '';
  (a.conns.length ? a.conns : []).forEach(function (s) { cn.appendChild(tag(s)); });
  if (!a.conns.length) cn.appendChild(h('span', null, L('没有连接', 'No connectors'))).style.color = 'var(--muted)';
  $('mMemory').textContent = a.memory;
  syncAgentDelete();
  renderArchived();
}
// Archived agents under the roster: restore puts one back; delete is
// offered only while nothing refers to it.
function renderArchived() {
  var box = $('archivedList'); box.textContent = '';
  box.hidden = !archivedAgents.length;
  if (!archivedAgents.length) return;
  box.appendChild(h('div', 'section-label', L('已归档', 'Archived')));
  archivedAgents.forEach(function (m) {
    var row = h('div', 'archived-row');
    row.appendChild(h('span', 'avatar', S(m.name || '?').slice(0, 1)));
    var t = h('span', 't');
    var l1 = h('span', 'l1'); l1.appendChild(h('span', 'name', S(m.name)));
    t.appendChild(l1);
    var hasConvs = convs.some(function (c) { return c.agent === m.id; });
    t.appendChild(h('span', 'l2', hasConvs ? L('对话记录保留', 'Conversations kept') : L('没有对话', 'No conversations')));
    row.appendChild(t);
    var restore = h('button', 'quiet sm', L('恢复', 'Restore'));
    restore.addEventListener('click', function () {
      agentAction('/api/agents/update', { id: m.id, archived: false }, L('已恢复 ' + S(m.name), 'Restored ' + S(m.name)), false);
    });
    row.appendChild(restore);
    if (!hasConvs && m.id !== 'assistant') {
      var del = h('button', 'quiet sm', L('删除', 'Delete')); del.style.color = 'var(--danger)';
      del.addEventListener('click', function () { agentAction('/api/agents/delete', { id: m.id }, L('已删除 ' + S(m.name), 'Deleted ' + S(m.name)), false); });
      row.appendChild(del);
    }
    box.appendChild(row);
  });
}
function agentLabel(a) { return a.state === 'working' ? L('工作中', 'Working') : a.state === 'needs' ? L('等你回答', 'Needs you') : a.state === 'offline' ? L('引擎未登录', 'Not signed in') : L('空闲', 'Idle'); }
$('mTalk').addEventListener('click', function () {
  if (live) newChat(selectedAgent);
  else setStatus(L('打开与 ' + S(agentById(selectedAgent).name) + ' 的对话', 'Opening a conversation with ' + S(agentById(selectedAgent).name)));
});
// Edit the selected member: name, description, instructions and engine.
// Each change is one operation on the Core side (agents.update); the
// page never sends the whole roster. The edit form only exists inside
// the shell.
// Engines the edit form offers: what this Troupe reports, by plain engine
// id. The server's engine list also carries one entry per node engine
// (node:<id>:<engine>); those are never a choice here, the node is chosen
// apart and composeEngine builds the full id. Else the built-in list.
function engineChoices() {
  if (!liveEngines) return engines;
  var ids = Object.keys(liveEngines).filter(function (id) { return id.indexOf(':') < 0; });
  return ids.length ? ids.map(function (id) { return { id: id, name: liveEngines[id].name || engineName(id) }; }) : engines;
}
// Engines for a node choice: the chosen node's reported engines, else the
// engines on this machine (the "local" and "auto" choices).
function enginesForNode(nodeVal) {
  if (nodeVal && nodeVal !== 'auto' && nodeVal !== 'local') {
    var n = nodeById(nodeVal);
    if (n && Array.isArray(n.engines) && n.engines.length) {
      return n.engines.map(function (e) { return { id: e.id, name: e.name || e.id }; });
    }
    return [];
  }
  return engineChoices();
}
// The engine a new member gets, and the one the edit form falls back
// to: the first engine installed on this computer, else the first one
// listed. Claude Code is listed first.
function defaultEngine() {
  var all = engineChoices();
  var installed = all.filter(function (e) { return liveEngines && liveEngines[e.id] && liveEngines[e.id].installed; });
  return (installed[0] || all[0]).id;
}
// The local shell is offered when the app runs on this machine with local
// engines (the desktop window); a browser on a server only sees nodes and auto.
function hasLocalEngines() { return !live || localShell; }
function populateNodeSelect(sel) {
  sel.textContent = '';
  var auto = document.createElement('option'); auto.value = 'auto'; auto.textContent = L('自动（任选在线节点）', 'Auto (any online node)'); sel.appendChild(auto);
  if (hasLocalEngines()) { var lo = document.createElement('option'); lo.value = 'local'; lo.textContent = L('本地', 'Local'); sel.appendChild(lo); }
  liveNodes.forEach(function (n) {
    var o = document.createElement('option'); o.value = n.nodeId;
    var label = n.name || n.nodeId;
    if (n.shared && !n.mine) label += L('（共享）', ' (shared)');
    if (!n.online) {
      label += '（' + L('离线', 'offline') + '）';
      // An offline node cannot run the agent yet; grey the option out.
      o.disabled = true;
    }
    o.textContent = label;
    sel.appendChild(o);
  });
}
function populateEngineSelect(sel, nodeVal) {
  sel.textContent = '';
  enginesForNode(nodeVal).forEach(function (e) { var o = document.createElement('option'); o.value = e.id; o.textContent = e.name; sel.appendChild(o); });
}
// Fill the model select from the chosen engine's options: the engine's own
// default first, then every model id. A model stored on the agent but no
// longer offered keeps an extra option, so saving never silently drops it.
function populateModelSelect(sel, engineId, current) {
  sel.textContent = '';
  var rec = engineRecord(engineId);
  var models = engineModels(rec);
  var dm = engineDefaultModel(engineId);
  var def = document.createElement('option'); def.value = 'default';
  def.textContent = dm ? L('引擎默认（当前 ', 'Engine default (current ') + dm + '）' : L('引擎默认', 'Engine default');
  sel.appendChild(def);
  models.forEach(function (m) {
    if (m === 'default') return;
    var o = document.createElement('option'); o.value = m; o.textContent = m; sel.appendChild(o);
  });
  if (current && current !== 'default' && current !== '—' && current !== '' && models.indexOf(current) < 0) {
    var extra = document.createElement('option'); extra.value = current; extra.textContent = current; sel.appendChild(extra);
  }
  sel.value = (current && current !== '—' && current !== '') ? current : 'default';
}
// Editor skills: one switch per library entry, checked when the agent
// enables it.
function renderEditorSkills(a) {
  var box = $('eSkills'); box.textContent = '';
  var enabled = Array.isArray(a.skills) ? a.skills : [];
  var lib = skillLibrary();
  if (!lib.length) {
    var empty = h('span', null, L('工作区还没有可用技能', 'No skills available in this workspace'));
    empty.style.color = 'var(--muted)'; box.appendChild(empty); return;
  }
  lib.forEach(function (sk) {
    var row = h('div', 'skill-row');
    var sw = document.createElement('input'); sw.type = 'checkbox'; sw.checked = enabled.indexOf(sk.name) >= 0;
    sw.setAttribute('aria-label', sk.name);
    var txt = h('span', 'skill-txt');
    txt.appendChild(h('span', 'skill-name', sk.name));
    var desc = S(sk.description); if (desc) txt.appendChild(h('span', 'skill-desc', desc));
    var swrap = h('label', 'switch'); swrap.appendChild(sw);
    row.appendChild(txt); row.appendChild(swrap);
    box.appendChild(row);
  });
}
var editing = false;
function openEdit(open) {
  // The offline prototype opens the form from fixture data so the review
  // build can exercise it; saving still routes through agentAction, which
  // reports the missing Core instead of writing anywhere.
  editing = open; $('mEditForm').hidden = !open;
  if (!open) return;
  var a = agentById(selectedAgent);
  var nodeSel = $('eNode'), sel = $('eEngine');
  var split = splitEngine(a.engineId);
  populateNodeSelect(nodeSel);
  var nodeExists = Array.prototype.some.call(nodeSel.options, function (o) { return o.value === split.node; });
  if (!nodeExists) split.node = hasLocalEngines() ? 'local' : 'auto';
  nodeSel.value = split.node;
  var warnNode = function () { var opt = nodeSel.options[nodeSel.selectedIndex]; $('eNodeWarn').hidden = !(opt && opt.disabled); };
  warnNode();
  populateEngineSelect(sel, split.node);
  var engIds = Array.prototype.map.call(sel.options, function (o) { return o.value; });
  sel.value = engIds.indexOf(split.engine) >= 0 ? split.engine : (engIds[0] || defaultEngine());
  nodeSel.onchange = function () { warnNode(); populateEngineSelect(sel, nodeSel.value); populateModelSelect($('eModel'), sel.value, 'default'); };
  sel.onchange = function () { populateModelSelect($('eModel'), sel.value, 'default'); };
  $('eName').value = S(a.name); $('eRole').value = S(a.description); $('eInstructions').value = S(a.instructions);
  populateModelSelect($('eModel'), sel.value, a.model);
  renderEditorSkills(a);
}
$('mEdit').addEventListener('click', function () { openEdit(!editing); });
$('eCancel').addEventListener('click', function () { openEdit(false); });
$('eSave').addEventListener('click', function () {
  var a = agentById(selectedAgent);
  var skillNames = Array.prototype.map.call($('eSkills').querySelectorAll('.skill-row'), function (row) {
    var cb = row.querySelector('input[type=checkbox]'); var nm = row.querySelector('.skill-name');
    return cb.checked && nm ? nm.textContent : null;
  }).filter(Boolean);
  agentAction('/api/agents/update', {
    id: a.id, name: $('eName').value.trim() || a.name, description: $('eRole').value.trim(), instructions: $('eInstructions').value.trim(),
    engine: composeEngine($('eNode').value, $('eEngine').value), model: $('eModel').value || 'default', skills: skillNames
  }, L('已保存 ' + S(a.name) + ' 的设置', 'Saved settings for ' + S(a.name)), false);
});
// Calls one member operation; the answer carries the member and the
// roster the page then shows.
// Create and update take the settings as one `fields` object; archive
// and delete take the id on its own.
function agentAction(url, body, zh, en, keepEditing) {
  var direct = /\/(archive|delete)$/.test(url);
  fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(direct ? body : { fields: body }) })
    // A refusal names the parameter or the reason; the status line shows it.
    .then(function (r) { return r.json().catch(function () { return {}; }).then(function (j) { if (!r.ok) throw new Error(j.message || (j.error && j.error.message) || j.error || 'HTTP ' + r.status); return j; }); })
    .then(function (j) {
      if (!j.ok) throw new Error(j.message || j.error || 'failed');
      applyLiveAgents(j.agents || [], j.archived || []);
      openEdit(false); refreshAgents();
      if (zh) setStatus(L(zh, en));
      if (keepEditing) { renderAgents(); openEdit(true); }
    })
    .catch(function (e) { setStatus(L('没有保存：' + errorReason(e.message), 'Not saved: ' + errorReason(e.message))); });
}
// New member: the Core creates it from a name and an engine, then the
// edit form opens for the rest. Removing archives: conversations stay.
$('addMember').addEventListener('click', function () {
  if (!live) { setStatus(L('新建智能体：原型里不创建', 'New Agent: not created in the prototype')); return; }
  current.open = true; show('agents');
  var name = L('新智能体', 'New agent');
  // Preselect the account's default node; the owner can change it in the
  // edit form that opens next.
  var defNode = nodeDefault !== 'auto' && nodeById(nodeDefault) ? nodeDefault : 'auto';
  var defEng = (enginesForNode(defNode)[0] || {}).id || defaultEngine();
  fetch('/api/agents/create', { method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ fields: { name: name, engine: composeEngine(defNode, defEng), model: 'default', skills: [] } }) })
    .then(function (r) { return r.json(); })
    .then(function (j) {
      if (!j.ok) throw new Error(j.message || 'failed');
      applyLiveAgents(j.agents || []);
      selectedAgent = j.agent.id;
      setStatus(L('已创建 ' + S(name) + '，补上说明和指令', 'Created ' + S(name) + '; add a description and instructions'));
      renderAgents(); openEdit(true);
    })
    .catch(function (e) { setStatus(L('没有创建：' + errorReason(e.message), 'Not created: ' + errorReason(e.message))); });
});
// The plus on the sidebar's agent heading is the same action.
$('addAgent').addEventListener('click', function () { $('addMember').click(); });
if (live) {
  // Archive keeps the conversations; delete, offered only for an agent
  // without any, removes it with its memory and skills.
  var rm = h('button', 'quiet sm', L('归档智能体', 'Archive')); rm.style.color = 'var(--danger)';
  rm.addEventListener('click', function () {
    var a = agentById(selectedAgent);
    if ((liveAgents || []).length < 2) { setStatus(L('至少保留一个智能体', 'Keep at least one agent')); return; }
    agentAction('/api/agents/archive', { id: a.id }, L('已归档 ' + S(a.name) + '，对话记录保留', 'Archived ' + S(a.name) + '; its conversations stay'), false);
    selectedAgent = 'assistant';
  });
  var del = h('button', 'quiet sm', L('删除智能体', 'Delete')); del.style.color = 'var(--danger)';
  del.addEventListener('click', function () {
    var a = agentById(selectedAgent);
    if ((liveAgents || []).length < 2) { setStatus(L('至少保留一个智能体', 'Keep at least one agent')); return; }
    agentAction('/api/agents/delete', { id: a.id }, L('已删除 ' + S(a.name), 'Deleted ' + S(a.name)), false);
    selectedAgent = 'assistant';
  });
  $('eCancel').parentNode.insertBefore(rm, $('eCancel'));
  $('eCancel').parentNode.insertBefore(del, $('eCancel'));
  syncAgentDelete = function () { var a = agentById(selectedAgent); del.hidden = !a || a.id === 'assistant' || convs.some(function (c) { return c.agent === a.id; }); };
}

function renderSchedules() {
  var sb = $('scheduleTable').querySelector('tbody'); sb.textContent = '';
  if (live) { $('bgTable').querySelector('tbody').textContent = ''; renderLiveSchedules(sb); return; }
  schedules.forEach(function (s) {
    var a = agentById(s.agent), tr = document.createElement('tr');
    function td(label, cls, node) { var td = document.createElement('td'); td.className = cls || ''; td.setAttribute('data-label', label); if (node) td.appendChild(node); else td.textContent = ''; return td; }
    tr.appendChild(td('', '', h('span', null, S(s.name))));
    var tdA = td(L('智能体', 'Agent')); tdA.textContent = S(a.name); tr.appendChild(tdA);
    var tdW = td(L('时间', 'When')); tdW.textContent = S(s.when); tr.appendChild(tdW);
    var tdN = td(L('下次', 'Next'), 'mono'); tdN.textContent = S(s.next); tr.appendChild(tdN);
    var tdL = td(L('上次', 'Last run')); var lp = pill(s.last.state === 'ok' ? 'idle' : 'failed', ''); lp.textContent = S(s.last.text); lp.style.paddingLeft = '8px';
    tdL.appendChild(lp); tr.appendChild(tdL);
    sb.appendChild(tr);
  });
  var bb = $('bgTable').querySelector('tbody'); bb.textContent = '';
  bgTasks.forEach(function (t) {
    var a = agentById(t.agent), tr = document.createElement('tr');
    function tdB(label, node) { var td = document.createElement('td'); td.setAttribute('data-label', label); if (node) td.appendChild(node); else td.textContent = ''; return td; }
    tr.appendChild(tdB('', h('span', null, S(t.name))));
    var bA = tdB(L('智能体', 'Agent')); bA.textContent = S(a.name); tr.appendChild(bA);
    var bS = tdB(L('开始', 'Started')); bS.className = 'mono'; bS.textContent = t.started; tr.appendChild(bS);
    tr.appendChild(tdB(L('状态', 'State'), pill(t.state === 'working' ? 'working' : 'idle', t.state === 'working' ? L('进行中 · ', 'Running · ') + S(t.note) : L('已完成', 'Done'))));
    bb.appendChild(tr);
  });
  if (!bgTasks.length) { var tr1 = document.createElement('tr'); var td1 = h('td', 'empty-row', L('没有后台任务。', 'No background tasks.')); td1.colSpan = 4; tr1.appendChild(td1); bb.appendChild(tr1); }
}
$('addSchedule').addEventListener('click', function () {
  if (live) { scheduleFormOpen = !scheduleFormOpen; if (liveArtifacts === null) loadApps(renderSchedules); else renderSchedules(); if (scheduleFormOpen) $('schPrompt').focus(); return; }
  setStatus(L('新建日程：原型里不创建', 'New schedule: not created in the prototype')); });
// Schedules inside the shell (POST /api/schedules): the runner on the Core
// side starts a turn at the given local time; the form adds one, a row's
// button removes it.
var liveSchedules = null, scheduleFormOpen = false;
var DAY_NAMES = [L('日', 'Sun'), L('一', 'Mon'), L('二', 'Tue'), L('三', 'Wed'), L('四', 'Thu'), L('五', 'Fri'), L('六', 'Sat')];
function loadSchedules(after) {
  fetch('/api/schedules', { method: 'POST' }).then(function (r) { return r.json(); }).then(function (j) {
    liveSchedules = j.schedules || []; if (after) after();
  }).catch(function () { liveSchedules = []; if (after) after(); });
}
function saveSchedules(list) {
  fetch('/api/schedules/save', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ schedules: list }) })
    .then(function (r) { if (!r.ok) throw new Error('HTTP ' + r.status); return r.json(); })
    .then(function (j) { liveSchedules = j.schedules || []; setStatus(L('日程已保存', 'Schedule saved')); renderSchedules(); })
    .catch(function (e) { setStatus(L('保存失败：' + errorReason(e.message), 'Could not save: ' + errorReason(e.message))); });
}
function whenText(s) {
  return (s.every === 'weekly' ? L('每周', 'Weekly on ') + (s.days || []).map(function (d) { return DAY_NAMES[d]; }).join(' ') + ' ' : L('每天 ', 'Daily ')) + s.at;
}
function renderLiveSchedules(sb) {
  (liveSchedules || []).forEach(function (s, idx) {
    var a = agentById(s.agent), tr = document.createElement('tr');
    function tdl(label, node) { var td = document.createElement('td'); td.setAttribute('data-label', label); if (node) td.appendChild(node); return td; }
    var nameCell = tdl('', h('span', null, s.prompt)); nameCell.style.maxWidth = '320px'; nameCell.querySelector('span').style.cssText = 'display:block;overflow:hidden;text-overflow:ellipsis;white-space:nowrap'; tr.appendChild(nameCell);
    var tdA = tdl(L('智能体', 'Agent')); tdA.textContent = a ? S(a.name) : s.agent; tr.appendChild(tdA);
    var tdT = tdl(L('目标', 'Target')); var tApp = s.app ? appById(s.app) : null;
    if (s.app) { var link = h('button', 'link', tApp ? S(tApp.name) : s.app); link.addEventListener('click', function () { show('apps', { app: s.app }); }); tdT.appendChild(link); }
    else { tdT.textContent = L('新开一段对话', 'a new conversation'); }
    tr.appendChild(tdT);
    var tdW = tdl(L('时间', 'When')); tdW.textContent = whenText(s); tr.appendChild(tdW);
    var tdL = tdl(L('上次', 'Last run'));
    var state = s.lastState === 'running' ? ['working', L('进行中', 'Running')] : s.lastState === 'failed' ? ['failed', L('失败', 'Failed')] : s.lastState === 'ok' ? ['idle', L('完成', 'Done')] : ['idle', L('还没运行', 'Not yet')];
    var lp = pill(state[0], ''); lp.textContent = state[1]; lp.style.paddingLeft = '8px'; tdL.appendChild(lp); tr.appendChild(tdL);
    var rm = h('button', 'quiet sm', L('移除', 'Remove')); rm.addEventListener('click', function () { saveSchedules(liveSchedules.filter(function (_, i) { return i !== idx; })); });
    tr.appendChild(tdl('', rm));
    sb.appendChild(tr);
  });
  if (!(liveSchedules || []).length) { var tr0 = document.createElement('tr'); var td0 = h('td', 'empty-row', L('还没有日程。', 'No schedules yet.')); td0.colSpan = 5; tr0.appendChild(td0); sb.appendChild(tr0); }
  if (!scheduleFormOpen) return;
  var formRow = document.createElement('tr'); var td = document.createElement('td'); td.colSpan = 5; formRow.appendChild(td); sb.appendChild(formRow);
  var form = h('div', 'card'); form.style.cssText = 'padding:12px;display:flex;flex-direction:column;gap:8px';
  function labelled(text, node) { var w = h('label', null, text); w.style.cssText = 'display:flex;flex-direction:column;gap:4px;font-size:12px'; w.appendChild(node); return w; }
  var sel = document.createElement('select'); sel.id = 'schMember'; sel.style.width = '100%';
  agents.forEach(function (a) { var o = document.createElement('option'); o.value = a.id; o.textContent = S(a.name); sel.appendChild(o); });
  var ev = document.createElement('select'); ev.id = 'schEvery'; ev.style.width = '100%';
  [['daily', L('每天', 'Daily')], ['weekly', L('每周（选星期）', 'Weekly (pick days)')]].forEach(function (o) { var op = document.createElement('option'); op.value = o[0]; op.textContent = o[1]; ev.appendChild(op); });
  var daysRow = h('div'); daysRow.style.cssText = 'display:flex;gap:8px;flex-wrap:wrap';
  var dayBoxes = DAY_NAMES.map(function (n, i) { var l = h('label', null, ''); l.style.cssText = 'display:inline-flex;align-items:center;gap:4px'; var cb = document.createElement('input'); cb.type = 'checkbox'; cb.value = i; l.appendChild(cb); l.appendChild(document.createTextNode(n)); daysRow.appendChild(l); return cb; });
  var at = document.createElement('input'); at.id = 'schAt'; at.type = 'time'; at.value = '09:00'; at.style.width = '140px';
  var prompt = document.createElement('textarea'); prompt.id = 'schPrompt'; prompt.rows = 3; prompt.placeholder = L('到点时发给智能体的话', 'What to send the agent when the time comes'); prompt.style.width = '100%';
  // Target: a new conversation, or an app this schedule keeps up to date
  // (the app's owner changes it on every run; picking an app sets the
  // agent select to its owner).
  var target = document.createElement('select'); target.id = 'schTarget'; target.style.width = '100%';
  [['', L('新开一段对话', 'A new conversation')]].concat(apps.filter(function (a) { return a.state !== 'archived'; }).map(function (a) { return [a.id, L('维护应用：', 'Keep app updated: ') + a.name]; })).forEach(function (o) { var op = document.createElement('option'); op.value = o[0]; op.textContent = o[1]; target.appendChild(op); });
  target.addEventListener('change', function () { var tApp = appById(target.value); if (tApp && tApp.owner) sel.value = tApp.owner; });
  form.appendChild(labelled(L('目标', 'Target'), target));
  form.appendChild(labelled(L('智能体', 'Agent'), sel));
  form.appendChild(labelled(L('频率', 'Frequency'), ev));
  form.appendChild(labelled(L('星期', 'Days'), daysRow));
  form.appendChild(labelled(L('时间', 'Time'), at));
  form.appendChild(labelled(L('提示词', 'Prompt'), prompt));
  var actions = h('div'); actions.style.cssText = 'display:flex;gap:8px;justify-content:flex-end';
  var cancel = h('button', 'quiet sm', L('取消', 'Cancel')); cancel.addEventListener('click', function () { scheduleFormOpen = false; renderSchedules(); });
  var add = h('button', 'sm', L('保存日程', 'Save schedule'));
  add.addEventListener('click', function () {
    var p = prompt.value.trim(); if (!p) { prompt.focus(); return; }
    var rec = { id: 's' + Date.now().toString(36), agent: sel.value, every: ev.value, days: dayBoxes.filter(function (b) { return b.checked; }).map(function (b) { return Number(b.value); }), at: at.value || '09:00', prompt: p, app: target.value, last: 0, lastState: '' };
    if (rec.every === 'weekly' && !rec.days.length) { setStatus(L('每周日程至少选一个星期', 'Pick at least one weekday')); return; }
    scheduleFormOpen = false; saveSchedules((liveSchedules || []).concat([rec]));
  });
  actions.appendChild(cancel); actions.appendChild(add); form.appendChild(actions);
  td.appendChild(form);
}
if (live) loadSchedules(function () { if (current.view === 'schedules') renderSchedules(); });

// ---- Files ---------------------------------------------------------------------------

// ---- apps -------------------------------------------------------------------------------
// An app is a static page an agent built. Its frame is a separate origin in
// the product: the page gets no bridge to the Core. Every change request is a
// new version of the owning Agent's build conversation; older versions can
// be restored.
var appDraft = false, appHistoryOpen = false, appTimers = [], archivedApps = [];
function appPill(a) {
  if (a.state === 'waiting') return pill('needs', L('等待节点上线', 'Waiting for node'));
  if (a.state === 'building') return pill('working', L('制作中', 'Building'));
  if (a.state === 'failed') return pill('failed', L('出错', 'Failed'));
  return pill('idle', L('可用', 'Ready'));
}
function appOwner(a) { return agentById(a.owner) || { id: a.owner, name: a.owner || '?', initial: (a.owner || '?').charAt(0).toUpperCase(), builtIn: false, engine: '', model: '—' }; }
// Inside the shell the apps come from the Core (POST /api/apps):
// applications with versions, plus the files conversations produced.
function fromServerApp(a) {
  var vs = a.versions || [];
  return {
    id: a.id, name: a.name, desc: a.description, glyph: a.icon || (a.name || '?').charAt(0).toUpperCase(),
    owner: a.agent, state: a.status, v: a.version, when: vs.length ? relWhen(vs[0].at) : '', error: a.error, log: '',
    // The loopback URL the page loads from (served with its backend's
    // api/ behind it), the backend's state and the tools it offers.
    url: a.url || '', backend: a.backend || null, tools: a.tools || [], pinned: a.pinned || 0,
    history: vs.map(function (v) { return { v: v.v, when: relWhen(v.at), note: v.note || (L('第 ', 'v') + v.v + L(' 版', '')) }; })
  };
}
function relWhen(sec) {
  var d = Math.max(0, Math.floor(Date.now() / 1000) - sec);
  if (d < 60) return L('刚刚', 'just now');
  if (d < 3600) return L(d + ' 分钟前', d + ' min ago');
  if (d < 86400) return L(Math.floor(d / 3600) + ' 小时前', Math.floor(d / 3600) + ' h ago');
  var t = new Date(sec * 1000);
  return (t.getMonth() + 1) + '-' + t.getDate();
}
function post(op, body, after) {
  fetch('/api/' + op, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body || {}) })
    .then(function (r) { return r.json(); }).then(after)
    .catch(function (e) { setStatus(L('操作失败：', 'Failed: ') + errorReason(e.message), 'error'); });
}
// "Edge on Windows" (the server reads the user agent) reads the natural way
// round in Chinese; a missing part is left out, never printed as undefined.
function deviceLabel(device) {
  var d = String(device || '').trim();
  if (!d) return '';
  var m = /^(.+?)\s+on\s+(.+)$/.exec(d);
  if (!m) return d;
  return lang === 'zh' ? m[2] + ' 上的 ' + m[1] : m[1] + ' on ' + m[2];
}
// Set by the devices tab when it renders, so a close/reopen response can
// refresh the list in place without collapsing the panel.
var renderSessionsList = null;
// Reopen a signed-out session; the response carries the refreshed `sessions`
// list, which re-renders the rows (the restored one drops its offline flag).
function reopenSession(row, after) {
  if (!live) { if (after) after(); return; }
  fetch('/api/account/sessions/reopen', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ id: row.id }) })
    .then(function (r) { return r.json(); }).then(function (j) {
      if (!j.ok) { setStatus(L('恢复失败：' + (j.error || ''), 'Could not restore: ' + (j.error || ''))); if (after) after(); return; }
      if (Array.isArray(j.sessions) && renderSessionsList) renderSessionsList(j.sessions);
      if (after) after();
    })
    .catch(function (e) { setStatus(L('恢复失败：' + errorReason(e.message), 'Could not restore: ' + errorReason(e.message))); if (after) after(); });
}
// Sign a device out; the toast undo calls reopenSession. The refreshed list
// comes from the server response, not a local row re-insert.
function closeSession(row, after) {
  var dev = deviceLabel(row.device) || L('未知设备', 'Unknown device');
  if (!live) { setStatusAction(L('已下线 ' + dev, 'Signed out ' + dev), L('撤销', 'Undo'), function () {}); if (after) after(); return; }
  fetch('/api/account/sessions/close', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ id: row.id }) })
    .then(function (r) { return r.json(); }).then(function (j2) {
      if (!j2.ok) { setStatus(L('下线失败：' + (j2.error || ''), 'Could not sign out: ' + (j2.error || ''))); if (after) after(); return; }
      if (Array.isArray(j2.sessions) && renderSessionsList) renderSessionsList(j2.sessions);
      setStatusAction(L('已下线 ' + dev, 'Signed out ' + dev), L('撤销', 'Undo'), function () { reopenSession(row); });
    })
    .catch(function (e) { setStatus(L('下线失败：' + errorReason(e.message), 'Could not sign out: ' + errorReason(e.message))); if (after) after(); });
}
var appErrors = { 'name-taken': ['已有同名应用', 'An app with this name exists'], 'bad-source': ['目录不对', 'Bad source directory'], 'no-way': ['还没有能做应用的引擎', 'No engine can build apps'], 'no-name': ['先给应用起个名字', 'Give the app a name'], 'not-found': ['找不到这个应用', 'App not found'] };
function appErrorText(code) { var e = appErrors[code]; return e ? L(e[0], e[1]) : code; }
function renderApps() {
  if (live) { loadApps(function () { renderAppsNow(); }); return; }
  renderAppsNow();
}
// An open app panel or the new-app form owns one history entry, so the
// browser's back gesture closes it instead of leaving the page.
var appsPanelEntry = null;
function appsPanelPush(kind, id) {
  if (appsPanelEntry) return;
  appsPanelEntry = { troupe: 'apps-panel', kind: kind, id: id || '' };
  try { history.pushState(appsPanelEntry, ''); } catch (e) { appsPanelEntry = null; }
}
function appsPanelClosed() {
  appsPanelEntry = null;
  current.app = null; appDraft = false; appHistoryOpen = false;
  $('draftText').value = ''; $('draftName').value = '';
  if (current.view === 'apps') renderApps();
}
// Closes the open panel; with a history entry the close happens on the
// popstate that follows, so the entry is consumed.
function appsPanelClose() {
  if (appsPanelEntry) { history.back(); return; }
  appsPanelClosed();
}
window.addEventListener('popstate', function (e) {
  var st = e.state;
  if (current.view !== 'apps') { appsPanelEntry = null; return; }
  if (st && st.troupe === 'apps-panel') {
    // Forward navigation reopens what the entry names.
    appsPanelEntry = st;
    if (st.kind === 'draft') { appDraft = true; current.app = null; }
    else if (appById(st.id)) { current.app = st.id; appDraft = false; }
    else appsPanelClosed();
    renderApps();
    return;
  }
  if (appsPanelEntry) appsPanelClosed();
});
function renderAppsNow() {
  var open = current.app && appById(current.app);
  if (open || appDraft) appsPanelPush(open ? 'app' : 'draft', open ? open.id : '');
  $('nApps').textContent = String(apps.length);
  renderSideApps();
  if (live) { appTimers.forEach(clearTimeout); appTimers = []; }
  $('appsListPane').hidden = !!open; $('appsOpenPane').hidden = !open;
  if (open) { renderAppOpen(open); return; }
  renderAppsList();
}
var liveArtifacts = null;
function loadApps(after) {
  fetch('/api/apps', { method: 'POST' }).then(function (r) { return r.json(); }).then(function (j) {
    liveArtifacts = j.artifacts || [];
    apps = (j.applications || []).map(fromServerApp);
    archivedApps = (j.archived || []).map(fromServerApp);
    if (after) after();
  }).catch(function () { liveArtifacts = []; if (after) after(); });
}
function fmtSize(n) { return n < 1024 ? n + ' B' : n < 1048576 ? (n / 1024).toFixed(1) + ' KB' : (n / 1048576).toFixed(1) + ' MB'; }
function renderLiveArtifacts(box, appsEmpty) {
  if (!liveArtifacts.length) {
    if (appsEmpty) box.appendChild(h('div', 'empty', L('还没有应用。写一句话说明要什么，所属智能体会做出第一版；智能体在对话里写好的页面也会登记在这里。', 'No apps yet. Describe what you want and the owning agent builds the first version; pages agents write in conversations are listed here too.')));
    return;
  }
  var head = h('div', 'section-head'); head.style.margin = 'var(--space-3) 0 var(--space-1)';
  head.appendChild(h('span', 'title', L('对话里写出的文件', 'Files written in conversations')));
  box.appendChild(head);
  liveArtifacts.forEach(function (f) {
    var b = h('button', 'row-item');
    var ext = (f.name.split('.').pop() || '').toUpperCase();
    b.appendChild(h('span', 'app-tile', ext.slice(0, 3)));
    var t = h('span', 't'); var l1 = h('span', 'l1'); l1.appendChild(h('span', 'name', f.name)); t.appendChild(l1);
    var conv = convById(f.conversation);
    t.appendChild(h('span', 'l2', (conv ? S(conv.title) : f.conversation) + ' · ' + ext));
    b.appendChild(t);
    b.appendChild(h('span', 'side', h('span', 'when', fmtSize(f.size))));
    b.addEventListener('click', function () { openArtifact(f); });
    box.appendChild(b);
  });
}
function openArtifact(f) {
  fetch('/api/apps/file', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ conversation: f.conversation, name: f.name }) })
    .then(function (r) { return r.json(); }).then(function (j) {
      if (!j.file) { setStatus(L('读不到这个文件', 'Could not read the file')); return; }
      var file = j.file;
      detailOpen = true;
      $('detail').hidden = false; $('chat').classList.add('with-detail'); $('detailName').textContent = f.name;
      var body = $('detailBody'); body.textContent = '';
      if (file.kind === 'text' && /\.(html?|svg)$/i.test(f.name)) {
        // A produced page runs on its own: sandboxed, no access to the app.
        var fr = document.createElement('iframe'); fr.setAttribute('sandbox', ''); fr.style.cssText = 'width:100%;height:100%;border:0;background:transparent';
        fr.srcdoc = file.text; body.appendChild(fr); return;
      }
      if (file.kind === 'image') { var img = document.createElement('img'); img.style.maxWidth = '100%'; img.src = 'data:image/' + (f.name.split('.').pop() || 'png') + ';base64,' + file.data; body.appendChild(img); return; }
      var pre = h('pre', null, file.text || L('这个文件不能预览（二进制，' + fmtSize(file.size) + '）', 'This file cannot be previewed (binary, ' + fmtSize(file.size) + ')'));
      pre.style.cssText = 'white-space:pre-wrap;font-family:var(--mono);font-size:12px;line-height:1.6;user-select:text;-webkit-user-select:text'; body.appendChild(pre);
    }).catch(function (e) { setStatus(L('打不开：' + errorReason(e.message), 'Could not open: ' + errorReason(e.message))); });
}
function togglePin(a) {
  var want = !a.pinned;
  if (live) post('apps/pin', { id: a.id, pinned: want }, function (j) {
    if (!j.ok) { setStatus(appErrorText(j.error)); return; }
    a.pinned = j.application.pinned || 0; renderApps(); renderRecent();
    setStatus(S(a.name) + (want ? L('已固定到侧栏', ' pinned to the sidebar') : L('已从侧栏取消固定', ' unpinned')));
  });
  else { a.pinned = want ? Math.floor(Date.now() / 1000) : 0; renderApps(); renderRecent(); }
}
// Pinned apps sit under the Apps entry in the sidebar, in the order
// they were pinned; one click opens the app.
function renderSideApps() {
  var box = $('sideApps'); if (!box) return; box.textContent = '';
  apps.filter(function (a) { return a.pinned; }).sort(function (x, y) { return x.pinned - y.pinned; }).forEach(function (a) {
    var b = h('button', 'side-app'); b.setAttribute('aria-current', current.view === 'apps' && current.app === a.id ? 'true' : 'false');
    b.appendChild(h('span', 'app-tile sm', S(a.glyph))); b.appendChild(h('span', 'name', S(a.name)));
    b.addEventListener('click', function () { current.app = a.id; renderApps(); });
    box.appendChild(b);
  });
}
function renderAppsList() {
  var box = $('appsList');
  // The draft form lives inside the list; clear only the rendered rows and
  // notes around it, never the form itself.
  Array.prototype.slice.call(box.children).forEach(function (el) { if (el.id !== 'appDraft') box.removeChild(el); });
  $('appDraft').hidden = !appDraft;
  if (appDraft) {
    var sel = $('draftOwner'); sel.textContent = '';
    agents.forEach(function (a) {
      var o = document.createElement('option'); o.value = a.id; o.textContent = S(a.name); sel.appendChild(o);
    });
    if (!sel.value) sel.appendChild(new Option(L('没有能做应用的智能体', 'No agent can build apps'), ''));
    sel.querySelector('option[value="assistant"]').selected = true;
  }
  apps.forEach(function (a) {
    var o = appOwner(a);
    var b = h('button', 'row-item'); b.setAttribute('aria-label', S(a.name));
    // One icon for every application; the name is not an icon.
    var tile = h('span', 'app-tile'); tile.appendChild(icon('app')); b.appendChild(tile);
    var t = h('span', 't'); var l1 = h('span', 'l1'); l1.appendChild(h('span', 'name', S(a.name))); t.appendChild(l1);
    // The second line is the state and the time: what it is now, then when.
    var line = (a.state === 'ready') ? 'v' + a.v + ' · ' + (a.when || L('昨天', 'yesterday'))
      : (a.state === 'building') ? L('正在做第 ', 'making v') + a.v + L(' 版', '')
      : (a.state === 'waiting') ? L('等待节点上线', 'Waiting for node')
      : L('制作失败 · 重试', 'Failed · Retry');
    var l2 = h('span', 'l2 ' + (a.state === 'failed' ? 'err' : (a.state === 'building' ? 'working' : '')), line);
    if (a.state === 'failed') l2.title = S(a.error || '');
    t.appendChild(l2);
    b.appendChild(t);
    var side = h('span', 'side');
    var ow = h('span', 'owner'); ow.title = L('负责的智能体', 'Owning agent');
    ow.appendChild(h('span', 'avatar' + (o.builtIn ? ' accent' : ''), o.initial)); side.appendChild(ow);
    // Pin: the app joins the sidebar; unpin takes it back out.
    var pin = h('span', 'pin' + (a.pinned ? ' on' : '')); pin.setAttribute('role', 'button'); pin.tabIndex = 0;
    pin.title = a.pinned ? L('从侧栏取消固定', 'Unpin from the sidebar') : L('固定到侧栏', 'Pin to the sidebar'); pin.textContent = a.pinned ? '★' : '☆';
    pin.addEventListener('click', function (e) { e.stopPropagation(); togglePin(a); });
    side.appendChild(pin);
    b.appendChild(side);
    b.addEventListener('click', function () { current.app = a.id; renderApps(); });
    box.appendChild(b);
  });
  if (live) renderLiveArtifacts(box, !apps.length);
  // Archived applications leave every list except this one, with a way back.
  if (live && archivedApps.length) {
    var arch = h('div', 'archived-agents archived-apps');
    arch.appendChild(h('div', 'section-label', L('已归档的应用', 'Archived applications')));
    archivedApps.forEach(function (a) {
      var row = h('div', 'archived-row');
      row.appendChild(h('span', 'avatar', S(a.glyph || '?')));
      var t = h('span', 't'); var l1 = h('span', 'l1'); l1.appendChild(h('span', 'name', S(a.name))); t.appendChild(l1);
      t.appendChild(h('span', 'l2', a.state === 'ready' ? 'v' + a.v : L('制作失败 · 重试', 'Failed · Retry')));
      row.appendChild(t);
      var restore = h('button', 'quiet sm', L('恢复', 'Restore'));
      restore.addEventListener('click', function () {
        post('apps/unarchive', { id: a.id }, function (u) {
          setStatus(u.ok ? S(a.name) + L('已恢复', ' restored') : appErrorText(u.error));
          if (u.ok && current.view === 'apps') renderApps();
        });
      });
      row.appendChild(restore);
      arch.appendChild(row);
    });
    box.appendChild(arch);
  }
}
$('addApp').addEventListener('click', function () {
  if (appDraft) { appsPanelClose(); return; }
  appDraft = true; appsPanelPush('draft'); renderAppsList(); if (appDraft) $('draftText').focus(); });
$('draftCancel').addEventListener('click', appsPanelClose);
$('draftStart').addEventListener('click', function () {
  var text = $('draftText').value.trim(); if (!text) { $('draftText').focus(); return; }
  var owner = $('draftOwner').value || 'assistant'; var o = agentById(owner);
  if (live) {
    // Empty name defaults to 新应用; a collision renumbers 新应用 2, 3 …
    // The brief stays the description, not the title.
    var base = $('draftName').value.trim() || L('新应用', 'New app');
    var name = base; var dup = 2;
    while (apps.some(function (x) { return S(x.name) === name; })) { name = base + ' ' + dup; dup++; }
    $('draftStart').disabled = true;
    post('apps/create', { name: name, description: text, icon: '', agent: owner, conversation: '', from: '', brief: text }, function (j) {
      $('draftStart').disabled = false;
      if (!j.ok) { setStatus(appErrorText(j.error)); return; }
      appDraft = false; $('draftText').value = ''; $('draftName').value = '';
      setStatus(L('已交给 ', 'Given to ') + S(o.name) + L(' 制作', ' to build'));
      current.app = j.application.id; loadApps(function () { renderAppsNow(); });
    });
    return;
  }
  var a = { id: 'app-' + Date.now(), name: { zh: text.length > 12 ? text.slice(0, 12) + '…' : text, en: text.length > 12 ? text.slice(0, 12) + '…' : text }, glyph: { zh: text.charAt(0), en: text.charAt(0) }, owner: owner, state: 'building', v: 1, when: '', desc: { zh: text, en: text }, history: [] };
  apps.unshift(a); appDraft = false; $('draftText').value = '';
  setStatus(L('已交给 ', 'Given to ') + S(o.name) + L(' 制作', ' to build'));
  current.app = a.id; renderApps();
  appTimers.push(setTimeout(function () { finishApp(a, { zh: '第一版', en: 'First version' }); }, 2600));
});
function finishApp(a, note) {
  a.state = 'ready'; a.when = L('刚刚', 'just now');
  a.history.unshift({ v: a.v, when: { zh: '刚刚', en: 'just now' }, note: note }); delete a.error;
  if (current.view === 'apps') renderApps();
  setStatus(S(a.name) + L('：第 ', ': v') + a.v + L(' 版可以打开了', ' is ready to open'));
}
function elWeb(a) {
  var w = h('div', 'web');
  w.innerHTML = lang === 'zh'
    ? '<h1>最近四周的合并</h1><p class="when">数据来自 main 分支，今天 14:00 更新</p><div class="stats"><div class="stat"><b>38</b><span>合并的 PR</span></div><div class="stat"><b>3</b><span>没过测试</span></div><div class="stat"><b>1 天 4 小时</b><span>从提出到合并，平均</span></div></div><h2>按周</h2><table><tr><th>周</th><th class="num">合并</th><th class="num">没过测试</th><th>趋势</th></tr><tr><td>12-15 至 12-21</td><td class="num">12</td><td class="num">0</td><td><div class="bar"><i style="width:86%"></i></div></td></tr><tr><td>12-08 至 12-14</td><td class="num">14</td><td class="num">2</td><td><div class="bar"><i style="width:100%"></i></div></td></tr><tr><td>12-01 至 12-07</td><td class="num">8</td><td class="num">1</td><td><div class="bar"><i style="width:57%"></i></div></td></tr><tr><td>11-24 至 11-30</td><td class="num">4</td><td class="num">0</td><td><div class="bar"><i style="width:29%"></i></div></td></tr></table>'
    : '<h1>Merges, last four weeks</h1><p class="when">From the main branch, updated today at 14:00</p><div class="stats"><div class="stat"><b>38</b><span>PRs merged</span></div><div class="stat"><b>3</b><span>failed tests</span></div><div class="stat"><b>1d 4h</b><span>median time to merge</span></div></div><h2>By week</h2><table><tr><th>Week</th><th class="num">Merged</th><th class="num">Failed</th><th>Trend</th></tr><tr><td>Dec 15 to 21</td><td class="num">12</td><td class="num">0</td><td><div class="bar"><i style="width:86%"></i></div></td></tr><tr><td>Dec 8 to 14</td><td class="num">14</td><td class="num">2</td><td><div class="bar"><i style="width:100%"></i></div></td></tr><tr><td>Dec 1 to 7</td><td class="num">8</td><td class="num">1</td><td><div class="bar"><i style="width:57%"></i></div></td></tr><tr><td>Nov 24 to 30</td><td class="num">4</td><td class="num">0</td><td><div class="bar"><i style="width:29%"></i></div></td></tr></table>';
  return w;
}
function renderAppOpen(a) {
  var o = appOwner(a);
  var head = $('appHead'); head.textContent = '';
  var back = h('button', 'quiet icon-btn back'); back.setAttribute('aria-label', L('返回应用列表', 'Back to apps')); back.appendChild(icon('back'));
  back.addEventListener('click', appsPanelClose);
  head.appendChild(back);
  head.appendChild(h('span', 'app-tile lg', S(a.glyph)));
  head.appendChild(h('span', 'name', S(a.name)));
  head.appendChild(appPill(a));
  head.appendChild(h('span', 'owner', L('负责：', 'Built by ') + S(o.name)));
  head.appendChild(h('span', 'grow'));
  // The same page on its own tab, for the full screen.
  if (a.state === 'ready' && (a.url || a.backend)) {
    var ext = h('button', 'quiet icon-btn'); ext.type = 'button'; ext.setAttribute('aria-label', L('在新标签页打开', 'Open in a new tab'));
    ext.appendChild(icon('external')); ext.title = L('在新标签页打开', 'Open in a new tab');
    ext.addEventListener('click', function (e) { e.stopPropagation(); window.open(appPageUrl(a.url), '_blank', 'noopener'); });
    head.appendChild(ext);
  }
  var hist = h('button', 'quiet sm'); hist.appendChild(icon('history'));
  hist.appendChild(h('span', 'history-label', a.history.length ? L('历史 · ', 'History · ') + a.history.length + L(' 版', ' versions') : L('历史', 'History')));
  hist.setAttribute('aria-expanded', appHistoryOpen ? 'true' : 'false');
  hist.addEventListener('click', function (e) { e.stopPropagation(); appHistoryOpen = !appHistoryOpen; renderApps(); });
  head.appendChild(hist);
  if (appHistoryOpen) {
    var pop = h('div', 'card app-history'); pop.addEventListener('click', function (e) { e.stopPropagation(); });
    if (!a.history.length) pop.appendChild(h('div', 'empty', L('还没有完成的版本。', 'No finished version yet.')));
    a.history.forEach(function (v) {
      var r = h('div', 'row-item');
      r.appendChild(h('span', 'v', 'v' + v.v));
      var t = h('span', 't'); t.appendChild(h('span', 'l1', S(v.note))); t.appendChild(h('span', 'l2', S(v.when))); r.appendChild(t);
      var side = h('span', 'side');
      if (v.v === a.v) side.appendChild(h('span', 'pill idle', L('当前', 'current')));
      else { var rb = h('button', 'sm', L('回到这一版', 'Restore')); rb.addEventListener('click', function () {
        if (live) {
          post('apps/restore', { id: a.id, version: String(v.v) }, function (j) {
            appHistoryOpen = false;
            setStatus(j.ok ? S(a.name) + L('：已回到第 ', ': restored v') + j.application.version : appErrorText(j.error));
            if (current.view === 'apps') renderApps();
          });
          return;
        }
        a.v = v.v; a.state = 'ready'; a.when = L('刚刚', 'just now'); appHistoryOpen = false; setStatus(S(a.name) + L('：已回到第 ', ': restored v') + a.v); renderApps(); }); side.appendChild(rb); }
      r.appendChild(side); pop.appendChild(r);
    });
    head.appendChild(pop);
  }
  // Archive belongs to the more button's click, not to page render: running
  // it here on open archived every app the moment its page was shown.
  var more = h('button', 'quiet icon-btn'); more.type = 'button';
  more.setAttribute('aria-label', L('更多操作', 'More')); more.appendChild(icon('more'));
  // The more button opens a menu; nothing in it runs on the tap that
  // opened it. Archiving is the last item and asks first.
  more.addEventListener('click', function (e) { e.preventDefault(); e.stopPropagation(); openAppMenu(a, more); });
  head.appendChild(more);
  // Stage note: says where the page runs, in one line.
  var note = $('appNote'); note.textContent = ''; note.hidden = a.state !== 'ready'; note.appendChild(icon('shield'));
  note.appendChild(document.createTextNode(L('这个页面运行在独立环境里，接触不到 Troupe 的登录信息和你的对话。', 'This page runs on its own; it cannot reach your Troupe sign-in or your conversations.')));
  var frame = $('appFrame'); frame.textContent = '';
  if (a.state === 'waiting') {
    var w = h('div', 'app-building');
    w.appendChild(h('div', 't', L('等待节点上线', 'Waiting for a node to come online')));
    w.appendChild(h('p', 'sub', L('节点上线后自动开始制作', 'The build starts automatically when a node comes online')));
    frame.appendChild(w);
  } else if (a.state === 'building') {
    var b = h('div', 'app-building');
    b.appendChild(h('div', 't', S(o.name) + L(' 正在做第 ', ' is making v') + a.v + L(' 版', '')));
    [62, 88, 74, 50, 80].forEach(function (p) { var s = h('div', 'skel'); s.style.width = p + '%'; b.appendChild(s); });
    frame.appendChild(b);
    // In the shell the build runs in the Core; look again until it ends.
    if (live) appTimers.push(setTimeout(function () { if (current.view === 'apps') renderApps(); }, 3000));
  } else if (a.state === 'failed') {
    var e = h('div', 'turn-error app-fail'); var t = h('div', 't'); t.appendChild(icon('alert')); t.appendChild(document.createTextNode(S(a.error))); e.appendChild(t);
    e.appendChild(h('pre', null, a.log || ''));
    var acts = h('div', 'actions'); var rb = h('button', 'sm', L('制作失败 · 重试', 'Failed · Retry'));
    rb.addEventListener('click', function () { retryApp(a); }); acts.appendChild(rb); e.appendChild(acts);
    frame.appendChild(e);
  } else {
    if (live && (a.backend || a.url)) {
      frame.appendChild(appBackendStrip(a, a.backend));
      pollAppBackend(a);
    }
    frame.appendChild(live ? liveAppFrame(a) : elWeb(a));
  }
  // Composer: change requests go to the owning Agent as a new version.
  $('appTo').textContent = S(o.name); $('appToAvatar').textContent = o.initial; $('appToAvatar').className = 'avatar' + (o.builtIn ? ' accent' : '');
  var input = $('appInput'); var ph = L('告诉 ' + S(o.name) + ' 怎么改', 'Tell ' + S(o.name) + ' what to change');
  input.setAttribute('aria-label', ph); input.placeholder = ph;
  input.setAttribute('data-zh-placeholder', '告诉 ' + S(o.name) + ' 怎么改'); input.setAttribute('data-en-placeholder', 'Tell ' + S(o.name) + ' what to change');
  input.disabled = a.state === 'building' || a.state === 'waiting'; $('appSend').disabled = a.state === 'building' || a.state === 'waiting';
  $('appHint').textContent = a.state === 'building' ? L('正在制作，做完后可以继续提要求', 'Building; you can ask for changes once it is done') : a.state === 'waiting' ? L('等节点上线后自动开始制作', 'The build starts automatically when a node comes online') : a.state === 'ready' ? L('每次修改都会存成一个新版本', 'Each change is saved as a new version') : '';
}
function liveAppFrame(a) {
  var w = h('div', 'web'); w.style.padding = '0';
  var fr = document.createElement('iframe');
  fr.setAttribute('title', S(a.name));
  fr.style.cssText = 'width:100%;height:100%;border:0;background:transparent';
  if (a.url) {
    // Served from the loopback server: the page and its backend share
    // one origin, so its own api/ fetches work; it still cannot reach
    // the shell (another origin) or anything on the network.
    fr.setAttribute('sandbox', 'allow-scripts allow-same-origin allow-forms allow-popups');
    // On the web the loopback address is the server's own: the public
    // entry serves the same page at /apps/<id>/ on this origin.
    fr.src = appPageUrl(a.url);
  } else {
    // No backend behind this version: the page is shown on its own.
    fr.setAttribute('sandbox', 'allow-scripts');
    post('apps/open', { id: a.id, version: String(a.v) }, function (j) {
      if (!j.file || j.file.kind !== 'text') { w.appendChild(h('div', 'empty', L('这一版没有可以显示的入口页。', 'This version has no page to show.'))); return; }
      fr.srcdoc = j.file.text;
    });
  }
  w.appendChild(fr);
  return w;
}
// The backend strip under an open app: what it is doing, its last
// lines when it failed, and a way to stop it.
// Where an application's page loads from: on the web the loopback
// address is the server's own and the public entry serves it on this
// origin; the shell opens the loopback address directly.
function appPageUrl(url) {
  return /^http:\/\/127\.0\.0\.1:\d+\/apps\//.test(url) && !/^https?:\/\/127\.0\.0\.1/.test(location.origin)
    ? url.replace(/^http:\/\/127\.0\.0\.1:\d+/, '') : url;
}

function appBackendStrip(a, b) {
  var bar = h('div', 'app-backend');
  b = b || { state: 'absent' };
  bar.setAttribute('data-state', b.state || 'absent');
  bar.setAttribute('data-log', (b.log || []).join('\n'));
  var label = { absent: L('没有后端，页面自己运行', 'No backend; the page runs on its own'), stopped: L('后端已停止，用到工具时会自动启动', 'Backend stopped; starts again when a tool is called'),
    starting: L('后端正在启动…', 'Backend starting…'), running: L('后端运行中', 'Backend running'), failed: L('后端启动失败', 'Backend failed') }[b.state] || b.state;
  var pill = { absent: L('无后端', 'none'), stopped: L('已停止', 'stopped'), starting: L('启动中', 'starting'), running: L('运行中', 'running'), failed: L('失败', 'failed') }[b.state] || b.state;
  bar.appendChild(h('span', 'pill ' + (b.state === 'running' ? 'ok' : (b.state === 'failed' ? 'err' : 'idle')), S(pill)));
  bar.appendChild(h('span', 'l', label));
  if (b.error) { var e = h('span', 'err'); e.textContent = b.error; bar.appendChild(e); }
  bar.appendChild(h('span', 'grow'));
  if (b.log && b.log.length) {
    var lg = h('button', 'quiet sm', L('日志', 'Log')); lg.addEventListener('click', function () {
      var box = $('appFrame'); var pre = box.querySelector('pre.backend-log');
      if (pre) { pre.remove(); return; }
      pre = document.createElement('pre'); pre.className = 'backend-log'; pre.textContent = b.log.join('\n'); box.insertBefore(pre, box.firstChild);
    }); bar.appendChild(lg);
  }
  if (b.state === 'running' || b.state === 'starting') {
    var st = h('button', 'sm', L('停止', 'Stop')); st.addEventListener('click', function () {
      post('apps/backend/stop', { id: a.id }, function (j) { if (j.ok) { renderApps(); } else setStatus(appErrorText(j.error)); });
    }); bar.appendChild(st);
  }
  return bar;
}
// The backend's state changes on its own (start, fail, idle stop); the
// strip is replaced in place so the page itself is not reloaded.
function pollAppBackend(a) {
  appTimers.push(setTimeout(function () {
    if (current.view !== 'apps' || current.app !== a.id) return;
    post('apps/backend', { id: a.id }, function (j) {
      if (!j.ok || !j.result) return;
      var old = $('appFrame').querySelector('.app-backend');
      if (!old) return;
      var fresh = j.result;
      var same = old.getAttribute('data-state') === (fresh.state || 'absent') && old.getAttribute('data-log') === (fresh.log || []).join('\n');
      if (!same) old.replaceWith(appBackendStrip(a, fresh));
      if (fresh.state === 'starting') pollAppBackend(a);
    });
  }, 2000));
}
function requestAppChange(a, text, silent) {
  var o = appOwner(a);
  if (live) {
    post('apps/change', { id: a.id, text: text }, function (j) {
      if (!j.ok) { setStatus(appErrorText(j.error)); return; }
      setStatus(L('已告诉 ', 'Told ') + S(o.name) + L('：', ': ') + text);
      if (current.view === 'apps') renderApps();
    });
    return;
  }
  var next = a.v + 1;
  a.state = 'building'; a.v = next; delete a.error;
  if (silent) { a.history.unshift({ v: next, when: { zh: '刚刚', en: 'just now' }, note: { zh: '重试', en: 'Retried' } }); }
  setStatus(L('已告诉 ', 'Told ') + S(o.name) + L('：', ': ') + text);
  if (current.view === 'apps') renderApps();
  appTimers.push(setTimeout(function () {
    a.v = Math.max(a.v, next);
    if (!a.history.length || a.history[0].v !== next) a.history.unshift({ v: next, when: { zh: '刚刚', en: 'just now' }, note: { zh: text, en: text } });
    a.state = 'ready'; a.when = L('刚刚', 'just now');
    if (current.view === 'apps') renderApps();
    setStatus(S(a.name) + L('：第 ', ': v') + a.v + L(' 版可以打开了', ' is ready to open'));
  }, 2400));
}
// Retry a failed build. The dedicated apps/retry route resubmits the stored
// brief; an older server that answers 404 falls back to apps/change with the
// stored description.
function retryApp(a) {
  if (!live) { requestAppChange(a, L('重试', 'Retry'), true); return; }
  fetch('/api/apps/retry', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ id: a.id }) })
    .then(function (r) {
      if (r.status === 404) return fallbackAppChange(a);
      return r.json().then(function (j) {
        if (!j.ok) { setStatus(appErrorText(j.error)); return; }
        setStatus(L('已重新提交制作', 'Resubmitted to build'));
        loadApps(function () { renderAppsNow(); });
      });
    })
    .catch(function (e) { setStatus(L('重试失败：' + errorReason(e.message), 'Retry failed: ' + errorReason(e.message))); });
}
function fallbackAppChange(a) {
  var brief = S(a.desc) || '';
  post('apps/change', { id: a.id, text: brief }, function (j) {
    if (!j.ok) { setStatus(appErrorText(j.error)); return; }
    setStatus(L('已重新提交制作', 'Resubmitted to build'));
    if (current.view === 'apps') renderApps();
  });
}
$('appSend').addEventListener('click', function () {
  var a = appById(current.app); if (!a || a.state === 'building') return;
  var v = $('appInput').value.trim(); if (!v) return;
  $('appInput').value = ''; $('appInput').style.height = '';
  requestAppChange(a, v);
});
$('appInput').addEventListener('keydown', function (e) {
  if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); $('appSend').click(); }
});
$('appInput').addEventListener('input', function () { var t = $('appInput'); t.style.height = 'auto'; t.style.height = Math.min(t.scrollHeight, 160) + 'px'; });
document.addEventListener('click', function () { if (appHistoryOpen) { appHistoryOpen = false; if (current.view === 'apps') renderApps(); } });

// ---- settings ---------------------------------------------------------------------------
var settingsTab = 'engines';
var engines = [
  { id: 'claude-code', name: 'Claude Code', model: 'Claude', on: true, path: 'acp',
    builtin: ['default', 'opus', 'sonnet', 'haiku'], models: ['default', 'opus', 'sonnet', 'haiku', 'claude-opus-4.5'] },
  { id: 'codex', name: 'Codex', model: 'GPT', on: false, path: 'codex 未安装',
    builtin: ['default', 'gpt-5-codex'], models: ['default', 'gpt-5-codex'] },
  { id: 'antigravity', name: 'Antigravity CLI', model: 'Gemini', on: false, path: 'agy 未安装',
    builtin: ['default', 'gemini-2.5-pro'], models: ['default', 'gemini-2.5-pro'] },
  { id: 'zcode', name: 'ZCode', model: 'GLM', on: false, path: 'ZCode 未安装',
    builtin: ['default', 'glm-4.6'], models: ['default', 'glm-4.6'] },
  { id: 'doubao', name: 'Doubao CLI', model: 'Doubao', on: false, path: 'doubao 未安装',
    builtin: ['default', 'doubao-seed-1.6'], models: ['default', 'doubao-seed-1.6'] }
];
// Inside the shell the page shows what the Core found on this computer
// (GET /api/engines); the fixtures above only serve the offline preview.
var liveEngines = null;
if (live) fetch('/api/engines', { method: 'POST' }).then(function (r) { return r.json(); }).then(function (j) {
  liveEngines = {}; (j.engines || []).forEach(function (e) { liveEngines[e.id] = e; });
  if (current.view === 'settings' && settingsTab === 'engines') renderSettings();
}).catch(function () {});
// Workspace skill library: names an agent can enable. The fixtures above
// serve the offline preview; the shell replaces them from GET /api/skills.
var liveSkills = null;
function refreshSkills(after) {
  if (!live) { if (after) after(); return; }
  fetch('/api/skills').then(function (r) { return r.json(); }).then(function (j) {
    liveSkills = j.skills || []; if (after) after();
  }).catch(function () { if (after) after(); });
}
if (live) refreshSkills(function () { if (current.view === 'settings' && settingsTab === 'account') renderSettings(); });
// Nodes: the computers (desktop or cloud) that run engines for this
// account. Every signed-in device sees the same data; remote operation
// controls a node. `default` is the node a new agent starts on: "auto"
// or a nodeId.
var liveNodes = [];
var nodeDefault = 'auto';
// Offline prototype fixtures: own node, a member-shared node, an offline node.
var fallbackNodes = [
  { nodeId: 'n-local', name: '我的 Windows', platform: 'windows', online: true, mine: true, shared: false,
    running: [ { title: '整理昨天的 PR 日报' } ] },
  { nodeId: 'n-review', name: '评审机', platform: 'linux', online: true, mine: false, owner: '王必师', shared: true },
  { nodeId: 'n-old-mac', name: '旧 Mac', platform: 'macos', online: false, mine: true, shared: false }
];
function loadNodes(after) {
  if (!live) { liveNodes = fallbackNodes.map(function (n) { return Object.assign({}, n); }); nodeDefault = 'auto'; if (after) after(); return; }
  fetch('/api/nodes', { method: 'POST' }).then(function (r) { return r.json(); }).then(function (j) {
    liveNodes = (j && j.ok) ? (j.nodes || []) : [];
    nodeDefault = (j && (j.default || j.default === 0)) ? j.default : 'auto';
    if (after) after();
  }).catch(function () { liveNodes = []; if (after) after(); });
}
if (live) loadNodes(function () { if (current.view === 'settings' && settingsTab === 'devices') renderSettings(); });
// Rename a node: bottom sheet with a 1–40 char input. Only the node's own
// member can rename it; shared nodes from other members keep their hostname.
function renameNode(node) {
  var input = document.createElement('input');
  input.type = 'text'; input.maxLength = 40; input.value = node.name || '';
  input.setAttribute('aria-label', L('节点名字', 'Node name'));
  openSheet({
    title: L('改名节点', 'Rename node'),
    body: input,
    actions: [
      { label: L('取消', 'Cancel'), fn: function () {} },
      { label: L('保存', 'Save'), primary: true, fn: function () { saveNodeName(node, input.value.trim()); } }
    ]
  });
}
function saveNodeName(node, name) {
  if (!name) { setStatus(L('名字不能空', 'Name cannot be empty')); return; }
  fetch('/api/nodes/rename', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ nodeId: node.nodeId, name: name }) })
    .then(function (r) { return r.json(); }).then(function (j) {
      if (!j.ok) { setStatus(L('改名失败：' + (j.error || ''), 'Could not rename: ' + (j.error || ''))); return; }
      setStatus(L('已改名', 'Renamed')); loadNodes(renderSettings);
    })
    .catch(function (e) { setStatus(L('改名失败：' + errorReason(e.message), 'Could not rename: ' + errorReason(e.message))); });
}
// Take a node offline: confirm in a sheet, then close its session.
function closeNode(node) {
  openSheet({
    title: L('下线这个节点？', 'Take this node offline?'),
    sub: L('它上面正在跑的对话会回到等待状态；本地数据不受影响。', 'Turns running there go back to waiting; local data is untouched.'),
    actions: [
      { label: L('取消', 'Cancel'), fn: function () {} },
      { label: L('下线', 'Sign out'), danger: true, fn: function () { doCloseNode(node); } }
    ]
  });
}
function doCloseNode(node) {
  fetch('/api/nodes/close', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ nodeId: node.nodeId }) })
    .then(function (r) { return r.json(); }).then(function (j) {
      if (!j.ok) { setStatus(L('下线失败：' + (j.error || ''), 'Could not sign out: ' + (j.error || ''))); return; }
      loadNodes(renderSettings);
    })
    .catch(function (e) { setStatus(L('下线失败：' + errorReason(e.message), 'Could not sign out: ' + errorReason(e.message))); });
}
function nodeById(id) { return liveNodes.filter(function (n) { return n.nodeId === id; })[0]; }
function nodeName(id) { var n = nodeById(id); return n ? (n.name || n.nodeId) : id; }
// Engine id encodes where the engine runs: plain id = this machine,
// `node:auto:<engineId>` = any online node, `node:<nodeId>:<engineId>`
// = the chosen node.
function splitEngine(engineId) {
  var m = /^node:(auto|[^:]+):(.+)$/.exec(engineId || '');
  if (m) return { node: m[1] === 'auto' ? 'auto' : m[1], engine: m[2] };
  return { node: 'local', engineId: engineId, engine: engineId };
}
function composeEngine(nodeVal, engineId) {
  if (nodeVal === 'local' || !nodeVal) return engineId;
  if (nodeVal === 'auto') return 'node:auto:' + engineId;
  return 'node:' + nodeVal + ':' + engineId;
}
// Owner preferences the Core keeps (notifications); the prototype has no Core.
var liveSettings = {};
if (live) fetch('/api/settings', { method: 'POST' }).then(function (r) { return r.json(); }).then(function (j) {
  liveSettings = j.settings || {};
  if (current.view === 'settings' && settingsTab === 'notify') renderSettings();
}).catch(function () {});
var connectors = [
  { name: 'GitHub', d: { zh: '3 个智能体在用', en: 'Used by 3 agents' }, on: true },
  { name: { zh: '飞书', en: 'Lark' }, d: { zh: '助理在用', en: 'Used by the Assistant' }, on: true },
  { name: 'Gmail', d: { zh: '未连接', en: 'Not connected' }, on: false },
  { name: 'MCP 服务器', d: { zh: '按地址添加任意 MCP 服务器', en: 'Add any MCP server by address' }, on: null }
];
// MCP servers registered on this computer (POST /api/connectors). Every
// new engine session receives the whole list; one line per server with a
// remove button, and a form to add a stdio (command) or http (url) one.
var mcpServers = null;
function loadMcp(after) {
  fetch('/api/connectors', { method: 'POST' }).then(function (r) { return r.json(); }).then(function (j) {
    mcpServers = j.connectors || []; if (after) after();
  }).catch(function () { mcpServers = []; if (after) after(); });
}
function saveMcp(list, ok) {
  fetch('/api/connectors/save', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ connectors: list }) })
    .then(function (r) { if (!r.ok) throw new Error('HTTP ' + r.status); return r.json(); })
    .then(function (j) { mcpServers = j.connectors || []; setStatus(L('MCP 服务器已保存，新对话生效', 'MCP servers saved; new conversations use them')); if (ok) ok(); })
    .catch(function (e) { setStatus(L('保存失败：' + errorReason(e.message), 'Could not save: ' + errorReason(e.message))); });
}
function input(id, placeholder) { var i = document.createElement('input'); i.id = id; i.type = 'text'; i.placeholder = placeholder || ''; i.style.width = '100%'; return i; }
function renderMcp(body) {
  var s = h('div', 'section'); s.style.marginTop = '16px'; s.style.marginBottom = '0';
  var hd = h('div', 'section-head'); hd.appendChild(h('h2', null, L('MCP 服务器', 'MCP servers')));
  hd.appendChild(h('span', 'sub', L('所有引擎的新对话都会带上这些服务器。', 'Every new engine conversation gets these servers.'))); s.appendChild(hd);
  var card = h('div', 'card'); card.style.padding = '0 16px';
  function row(label, desc, control) { var r = h('div', 'setting'); var t = h('span', 'txt'); t.appendChild(h('div', 'l', label)); if (desc) t.appendChild(h('div', null, desc)); r.appendChild(t); if (control) r.appendChild(control); return r; }
  (mcpServers || []).forEach(function (c, idx) {
    var desc = c.url ? c.url : [c.command].concat(c.args || []).join(' ');
    var b = h('button', 'sm', L('移除', 'Remove'));
    b.addEventListener('click', function () { saveMcp(mcpServers.filter(function (_, i) { return i !== idx; }), function () { renderSettings(); }); });
    card.appendChild(row(c.name, desc, b));
  });
  if (!(mcpServers || []).length) card.appendChild(row(L('还没有 MCP 服务器', 'No MCP servers yet'), '', null));
  var form = h('div', 'field'); form.style.padding = '16px 0'; form.style.display = 'flex'; form.style.flexDirection = 'column'; form.style.gap = '8px';
  function labelled(text, node) { var w = h('label', null, text); w.style.display = 'flex'; w.style.flexDirection = 'column'; w.style.gap = '4px'; w.style.fontSize = '12px'; w.appendChild(node); return w; }
  var fName = input('mcpName', 'github'), fCmd = input('mcpCmd', 'npx'), fArgs = input('mcpArgs', '-y @modelcontextprotocol/server-github'), fUrl = input('mcpUrl', 'https://…/mcp（留空则用命令）');
  form.appendChild(labelled(L('名字', 'Name'), fName));
  form.appendChild(labelled(L('启动命令', 'Command'), fCmd));
  form.appendChild(labelled(L('参数（空格分隔）', 'Arguments (space separated)'), fArgs));
  form.appendChild(labelled(L('或 HTTP 地址', 'or HTTP url'), fUrl));
  var add = h('button', 'sm', L('添加', 'Add'));
  add.addEventListener('click', function () {
    var name = fName.value.trim(); if (!name) { setStatus(L('先给服务器起个名字', 'Give the server a name first')); return; }
    var rec = { name: name, command: fCmd.value.trim(), args: fArgs.value.trim() ? fArgs.value.trim().split(/\s+/) : [], url: fUrl.value.trim() };
    if (!rec.command && !rec.url) { setStatus(L('命令和地址至少填一个', 'Fill in a command or a url')); return; }
    saveMcp((mcpServers || []).concat([rec]), function () { renderSettings(); });
  });
  var actions = h('div'); actions.style.display = 'flex'; actions.style.justifyContent = 'flex-end'; actions.appendChild(add); form.appendChild(actions);
  card.appendChild(form); s.appendChild(card); body.appendChild(s);
}
if (live) loadMcp(function () { if (current.view === 'settings' && settingsTab === 'connectors') renderSettings(); });
// A titled block of a settings page, and one label/description/control row.
function settingsSection(title, sub) { var s = h('div', 'section'); s.style.marginBottom = '0'; var hd = h('div', 'section-head'); hd.appendChild(h('h2', null, title)); if (sub) hd.appendChild(h('span', 'sub', sub)); s.appendChild(hd); return s; }
function settingsRow(label, desc, control) { var r = h('div', 'setting'); var t = h('span', 'txt'); t.appendChild(h('div', 'l', label)); if (desc) t.appendChild(h('div', null, desc)); r.appendChild(t); if (control) r.appendChild(control); return r; }
// The Lark channel (POST /api/lark): the long connection's state, the app
// credentials, the member that answers and the bound owner.
var liveLark = null;
function loadLark(after) {
  fetch('/api/lark', { method: 'POST' }).then(function (r) { return r.json(); }).then(function (j) {
    liveLark = j.lark || {}; if (after) after();
  }).catch(function () { liveLark = {}; if (after) after(); });
}
if (live) loadLark(function () { if (current.view === 'settings' && settingsTab === 'channels') renderSettings(); });
// The Lark part of the Channels page: the long connection's state, the
// app credentials, the member that answers and the bound owner. `box` is
// the page section the card goes into.
function renderLark(box) {
  var st = liveLark || {};
  var s = box;
  s.appendChild(h('div', 'section-head')).appendChild(h('h3', null, L('飞书', 'Lark'))); var card = h('div', 'card'); card.style.padding = '0 16px';
  function row(label, desc, control) { var r = h('div', 'setting'); var t = h('span', 'txt'); t.appendChild(h('div', 'l', label)); if (desc) t.appendChild(h('div', null, desc)); r.appendChild(t); if (control) r.appendChild(control); return r; }
  function labelled(text, node) { var w = h('label', null, text); w.style.display = 'flex'; w.style.flexDirection = 'column'; w.style.gap = '4px'; w.style.fontSize = '12px'; w.appendChild(node); return w; }
  var states = { online: L('已连接', 'Connected'), connecting: L('连接中', 'Connecting'), error: L('连接失败', 'Failed'), off: L('未开启', 'Off') };
  var state = pill(st.state === 'online' ? 'idle' : 'offline', states[st.state] || st.state || states.off);
  if (st.state === 'error' && st.message) state.title = st.message;
  card.appendChild(row(L('长连接', 'Long connection'), st.state === 'error' && st.message ? st.message : (st.appId ? (st.botName ? st.botName + ' · ' + st.appId : st.appId) : L('填下面这项，保存后自动连接。', 'Fill in the form below; it connects once saved.')), state));
  var form = h('div', 'field'); form.style.padding = '16px 0'; form.style.display = 'flex'; form.style.flexDirection = 'column'; form.style.gap = '8px';
  var fId = input('larkAppId', 'cli_...'); fId.value = st.appId || '';
  var fSecret = input('larkAppSecret', st.appId ? L('已保存，留空则不改', 'Saved; leave empty to keep') : ''); fSecret.type = 'password';
  var fMember = document.createElement('select'); fMember.style.width = '100%';
  (liveAgents || st.agents || []).forEach(function (m) { var o = document.createElement('option'); o.value = m.id; o.textContent = m.name || m.id; fMember.appendChild(o); });
  fMember.value = st.agent || ((liveAgents && liveAgents[0]) || {}).id || '';
  var fOn = h('label', 'switch'); var fOnInput = document.createElement('input'); fOnInput.type = 'checkbox'; fOnInput.checked = !!st.enabled; fOn.appendChild(fOnInput);
  form.appendChild(labelled(L('App ID', 'App ID'), fId));
  form.appendChild(labelled(L('App Secret', 'App Secret'), fSecret));
  form.appendChild(labelled(L('回答的智能体', 'The agent that answers'), fMember));
  var onRow = h('div'); onRow.style.display = 'flex'; onRow.style.justifyContent = 'space-between'; onRow.style.alignItems = 'center'; onRow.appendChild(h('span', null, L('开启飞书渠道', 'Turn on the Lark channel'))); onRow.appendChild(fOn); form.appendChild(onRow);
  var save = h('button', 'sm', L('保存', 'Save'));
  save.addEventListener('click', function () {
    var appId = fId.value.trim(); if (!appId) { setStatus(L('先填 App ID', 'Fill in the App ID first')); return; }
    fetch('/api/lark/save', { method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ appId: appId, appSecret: fSecret.value, member: fMember.value, enabled: fOnInput.checked }) })
      .then(function (r) { return r.json(); }).then(function (j) { liveLark = j.lark || {}; fSecret.value = ''; setStatus(L('飞书设置已保存', 'Lark settings saved')); renderSettings(); })
      .catch(function (e) { setStatus(L('保存失败：' + errorReason(e.message), 'Could not save: ' + errorReason(e.message))); });
  });
  var actions = h('div'); actions.style.display = 'flex'; actions.style.justifyContent = 'flex-end'; actions.appendChild(save); form.appendChild(actions);
  form.appendChild(h('div', null, L('自建应用里：开启机器人，事件订阅选「长连接」，订阅 im.message.receive_v1，权限加 im:message（读、写）和 im:message.group_at_msg，然后发布版本。', 'In the custom app: enable the bot, choose the long connection for events, subscribe to im.message.receive_v1, grant im:message (read, write) and im:message.group_at_msg, then publish.')));
  card.appendChild(form);
  if (st.owner) {
    var un = h('button', 'sm', L('解除', 'Unbind'));
    un.addEventListener('click', function () {
      fetch('/api/lark/unbind', { method: 'POST' }).then(function (r) { return r.json(); }).then(function (j) { liveLark = j.lark || {}; setStatus(L('已解除绑定，下一个私聊的人成为主人', 'Unbound; the next person to write privately becomes the owner')); renderSettings(); });
    });
    card.appendChild(row(L('主人', 'Owner'), st.owner, un));
  }
  s.appendChild(card);
}
// Engines page: the model ids an engine offers, with the workspace's admin
// extensions editable in a textarea (one id per line). Built-ins come
// first; the server merges the extensions after them on PUT.
function engineModelRow(rec) {
  var admin = canManageWorkspace();
  var row = h('div', 'setting engine-model-setting');
  var txt = h('span', 'txt');
  txt.appendChild(h('div', 'l', L('模型选项', 'Model options')));
  var builtin = (rec && Array.isArray(rec.builtin)) ? rec.builtin : engineModels(rec).filter(function (m) { return m !== 'default'; });
  var builtinLabel = builtin.filter(function (m) { return m !== 'default'; }).join(', ');
  txt.appendChild(h('div', 'd', builtinLabel || L('引擎默认', 'Engine default')));
  row.appendChild(txt);
  var stack = h('span', 'stack');
  var area = document.createElement('textarea');
  area.rows = 3; area.style.width = '100%';
  area.placeholder = L('每行一个扩展模型 id', 'One extension model id per line');
  area.value = engineExtensions(rec).join('\n');
  area.readOnly = !admin;
  stack.appendChild(area);
  if (admin) {
    var save = h('button', 'sm', L('保存扩展模型', 'Save extensions'));
    save.addEventListener('click', function () { saveEngineModels(rec, area, save); });
    stack.appendChild(save);
  }
  row.appendChild(stack);
  return row;
}
function saveEngineModels(rec, area, btn) {
  var list = area.value.split('\n').map(function (s) { return s.trim(); }).filter(Boolean);
  btn.disabled = true;
  fetch('/api/engines/' + encodeURIComponent(rec.id) + '/models', { method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ models: list }) })
    .then(function (r) { return r.json().catch(function () { return {}; }).then(function (j) { if (!r.ok) throw new Error(j.message || (j.error && j.error.message) || j.error || 'HTTP ' + r.status); return j; }); })
    .then(function (j) {
      if (!j.ok) throw new Error(j.message || j.error || 'failed');
      if (liveEngines && liveEngines[rec.id]) {
        var builtin = Array.isArray(liveEngines[rec.id].builtin) ? liveEngines[rec.id].builtin : engineModels(rec).filter(function (m) { return m !== 'default'; });
        liveEngines[rec.id].models = j.models || builtin.concat(list);
      }
      setStatus(L('已保存 ' + rec.name + ' 的模型选项', 'Saved model options for ' + rec.name));
      renderSettings();
    })
    .catch(function (e) { btn.disabled = false; setStatus(L('保存失败：' + errorReason(e.message), 'Could not save: ' + errorReason(e.message)), 'error'); });
}
function renderSettings() {
  var TAB_TITLES = { skills: L('技能库', 'Skills'), engines: L('引擎', 'Engines'), connectors: L('连接', 'Connectors'), channels: L('渠道', 'Channels'), notify: L('通知', 'Notifications'), access: L('访问', 'Access'), devices: L('设备', 'Devices'), account: L('工作区与外观', 'Workspace and appearance'), platform: L('平台管理', 'Platform') };
  $('settingsTitle').textContent = TAB_TITLES[settingsTab] || '';
  // The platform admin tab only exists for account-level platform admins.
  var navPlatform = $('navPlatform');
  if (navPlatform) navPlatform.hidden = !(me && me.platformAdmin);
  // Manage tabs are chosen in the sidebar; the inner tabs only cover account-side pages.
  var manage = /^(engines|connectors|channels)$/.test(settingsTab);
  $('settingsNav').hidden = manage;
  $('settingsNav').parentNode.classList.toggle('no-tabs', manage);
  $('settingsNav').querySelectorAll('.nav-item').forEach(function (b) { if (b.getAttribute('data-s') === settingsTab) b.setAttribute('aria-current', 'page'); else b.removeAttribute('aria-current'); });
  var body = $('settingsBody'); body.textContent = '';
  var section = settingsSection, setting = settingsRow;
  function toggle(on, onChange) { var l = h('label', 'switch'); var i = document.createElement('input'); i.type = 'checkbox'; i.checked = !!on; i.addEventListener('change', function () { onChange(i.checked); }); l.appendChild(i); return l; }
  if (settingsTab === 'engines') {
    var s = section(L('引擎', 'Engines'), L('智能体思考用的工具。登录一次，所有智能体共用；也可以直接用本地已经登录的命令行工具。', 'The tools agents think with. Sign in once and every agent shares it, or reuse a CLI that is already signed in locally.'));
    var card = h('div', 'card'); card.style.padding = '0 16px';
    engines.forEach(function (e) {
      var control, desc;
      var real = liveEngines && liveEngines[e.id];
      if (real) {
        // What the Core found: installed means the launch command exists here.
        if (real.installed) { control = pill('idle', real.version ? L('已安装 · ', 'Installed · ') + real.version : L('已安装', 'Installed')); }
        else { control = pill('offline', L('未安装', 'Not installed')); }
        desc = (real.protocol === 'acp' ? 'ACP' : 'headless') + (real.installed && real.command ? ' · ' + real.command : (real.note ? ' · ' + real.note : ''));
      } else {
        if (e.on) control = pill('idle', L('已登录', 'Signed in'));
        else { control = h('button', 'sm', L('登录', 'Sign in')); control.addEventListener('click', function () { e.on = true; setStatus(L(e.name + '：已登录（原型）', e.name + ': signed in (prototype)')); renderSettings(); }); }
        desc = e.model + ' · ' + e.path;
      }
      card.appendChild(setting(e.name, desc, control));
      card.appendChild(engineModelRow(real || e));
    });
    s.appendChild(card); body.appendChild(s);
  } else if (settingsTab === 'connectors') {
    // Inside the shell the only connectors are the MCP servers the owner
    // registered; the service list below is the prototype's.
    if (!live) {
    var s2 = section(L('连接', 'Connectors'), L('智能体可以使用的服务。每个智能体只能用你分配给它的连接。', 'Services agents may use. An agent only reaches the connectors you give it.'));
    var c2 = h('div', 'card'); c2.style.padding = '0 16px';
    connectors.forEach(function (c) {
      var control;
      if (c.on === null) { control = h('button', 'sm', L('添加', 'Add')); control.addEventListener('click', function () { setStatus(L('添加 MCP 服务器：原型里不添加', 'Add MCP server: not added in the prototype')); }); }
      else control = toggle(c.on, function (v) { c.on = v; setStatus((typeof c.name === 'string' ? c.name : S(c.name)) + (v ? L(' 已连接', ' connected') : L(' 已断开', ' disconnected'))); renderSettings(); });
      c2.appendChild(setting(typeof c.name === 'string' ? c.name : S(c.name), S(c.d), control));
    });
    s2.appendChild(c2); body.appendChild(s2);
    }
    if (live) renderMcp(body);
  } else if (settingsTab === 'notify') {
    var s3 = section(L('通知', 'Notifications'), L('只在智能体问你或等你确认时通知，其他时候不打扰。', 'Only when an agent asks or waits for you. Nothing else.'));
    var c3 = h('div', 'card'); c3.style.padding = '0 16px';
    function setPref(key, v) {
      fetch('/api/settings/save', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ key: key, value: v }) })
        .then(function (r) { return r.json(); }).then(function (j) { liveSettings = j.settings || {}; renderSettings(); })
        .catch(function (e) { setStatus(L('保存失败：' + errorReason(e.message), 'Could not save: ' + errorReason(e.message))); });
    }
    var prefs = liveSettings || {};
    var quietOn = !!prefs['notify.quiet'];
    var quietStart = prefs['notify.quietStart'] || '23:00';
    var quietEnd = prefs['notify.quietEnd'] || '08:00';
    var important = prefs['notify.important'] !== false;
    function quietTimeInput(val) { var t = document.createElement('input'); t.type = 'time'; t.value = val; t.className = 'quiet-time'; return t; }
    c3.appendChild(setting(L('系统通知', 'System notifications'), L('智能体提问或等你确认时弹出系统通知；窗口开着时只在应用里标出来。', 'A system notification when an agent asks or waits; inside the app it is only marked.'), toggle(live ? prefs['notify.device'] !== false : true, function (v) { if (live) setPref('notify.device', v); })));
    c3.appendChild(setting(L('免打扰', 'Quiet hours'), L('这段时间不弹系统通知，对话里的事件照常显示。', 'No system notifications in this window; in-app events still show.'), toggle(quietOn, function (v) { if (live) setPref('notify.quiet', v); })));
    if (quietOn) {
      var period = h('div', 'quiet-times');
      var start = quietTimeInput(quietStart), end = quietTimeInput(quietEnd);
      start.addEventListener('change', function () { if (live && /^\d{1,2}:\d{2}$/.test(start.value)) setPref('notify.quietStart', start.value); });
      end.addEventListener('change', function () { if (live && /^\d{1,2}:\d{2}$/.test(end.value)) setPref('notify.quietEnd', end.value); });
      period.appendChild(start); period.appendChild(h('span', 'quiet-sep', '–')); period.appendChild(end);
      c3.appendChild(settingRow(L('免打扰时段', 'Quiet period'), L('可以跨午夜，比如 23:00 到 08:00。', 'May cross midnight, e.g. 23:00 to 08:00.'), period));
      c3.appendChild(settingRow(L('重要事件仍通知', 'Notify important events'), L('智能体提问、等你确认时，即使在免打扰时段也通知。', 'Agent questions and waiting confirmations still notify during quiet hours.'), toggle(important, function (v) { if (live) setPref('notify.important', v); })));
    }
    if (!live) {
      c3.appendChild(setting('iPhone 与 iPad', L('原生应用，随移动端提供。通知里可以直接确认或拒绝。', 'Native app, delivered with the mobile phase. Confirm or decline right in the notification.'), toggle(false, null)));
      c3.appendChild(setting('Android', L('原生应用，随移动端提供。', 'Native app, delivered with the mobile phase.'), toggle(false, null)));
    } else {
      c3.appendChild(setting(L('手机', 'Phone'), L('手机端随移动端阶段提供；现在智能体在等你时，只有这部电脑会收到通知。', 'Phone apps come with the mobile phase; for now only this computer is notified when an agent waits.'), h('span', 'pill offline', L('未提供', 'Not yet'))));
    }
    s3.appendChild(c3); body.appendChild(s3);
  } else if (settingsTab === 'access') {
    var s4 = section(L('访问', 'Access'), L('从别的设备连接到这台服务器。', 'Reach this server from other devices.'));
    if (live) {
      var c4l = h('div', 'card'); c4l.style.padding = '0 16px';
      c4l.appendChild(setting(L('局域网地址', 'Local address'), L('Troupe 目前运行在本地，还没有开放局域网访问；开放后这里会显示地址。', 'Troupe runs locally for now; no LAN access yet. The address will show here when it opens.'), h('span', 'pill offline', L('未开放', 'Not open'))));
      c4l.appendChild(setting(L('公网访问', 'Public address'), L('公网地址随服务器版本提供。', 'A public address comes with the server version.'), h('span', 'pill offline', L('未开放', 'Not open'))));
      s4.appendChild(c4l);
    } else {
      var c4 = h('div', 'card'); c4.style.padding = '0 16px';
      c4.appendChild(setting(L('局域网地址', 'Local address'), null, h('span', 'mono', 'http://192.168.1.10:8080')));
      c4.appendChild(setting(L('公网访问', 'Public address'), L('一个命令生成带 HTTPS 的公网地址，随时可以关掉。', 'One command gives an HTTPS address you can turn off at any time.'), toggle(true, function (v) { setStatus(v ? L('公网地址：https://ren.troupe.site', 'Public address: https://ren.troupe.site') : L('公网访问已关闭', 'Public access turned off')); })));
      s4.appendChild(c4);
    }
    var s5 = section(L('手机应用', 'Phone apps'), L('iPhone、iPad 和 Android 的原生应用是手机上唯一的入口；通知只带一句「有智能体在等你」，内容回到这台服务器上取。', 'Native apps on iPhone, iPad and Android are the only phone entry. A notification carries just "an agent needs you"; the content is fetched from this server.'));
    body.appendChild(s4); body.appendChild(s5);
  } else if (settingsTab === 'devices') {
    // The cloud service: this computer signs in to a troupe-server, offers
    // its engines to it as a node, and the window can show that server's
    // page in place of the local one. Nothing is copied here: the server's
    // page reads the server's own data.
        var cs = section(L('云服务', 'Cloud service'));
    var csCard = h('div', 'card'); csCard.style.padding = '0 16px';
    var csList = h('div'); csList.style.padding = 'var(--space-2) 0';
    csCard.appendChild(csList); cs.appendChild(csCard); body.appendChild(cs);
    function cloudRender(j) {
      if (current.view !== 'settings' || settingsTab !== 'devices') return;
      csList.textContent = '';
      if (j && j.connected) {
        var host = (j.server || '').replace(/^https?:\/\//, '').replace(/\/$/, '');
        var act = h('span', 'row-actions');
        var openBtn = h('button', 'sm', L('打开服务器工作区', 'Open the server workspace'));
        openBtn.addEventListener('click', function () { openBtn.disabled = true; post('client/open', {}, function (r) { openBtn.disabled = false; if (r && r.ok === false) setStatus(L('打不开服务器页面', 'Could not open the server page'), 'error'); }); });
        act.appendChild(openBtn);
        var offBtn = h('button', 'sm', L('断开，只在本地使用', 'Disconnect, use this computer only')); offBtn.style.color = 'var(--danger)';
        offBtn.addEventListener('click', function () { offBtn.disabled = true; post('client/disconnect', {}, function () { loadNodes(); post('client/status', {}, cloudRender); }); });
        act.appendChild(offBtn);
        csList.appendChild(settingRow(L('已连接 ', 'Connected to ') + host, S(j.account) + (j.device ? ' · ' + S(j.device) : ''), act));
        if (j.node && j.node.state) csList.appendChild(settingRow(L('本地节点', 'This computer as a node'), S(j.node.state), null));
        return;
      }
      var form = h('form', 'cloud-form');
      var fServer = h('input'); fServer.placeholder = 'https://'; fServer.setAttribute('aria-label', L('服务器地址', 'Server address')); fServer.required = true;
      var fName = h('input'); fName.placeholder = L('账号', 'Account'); fName.setAttribute('aria-label', L('账号', 'Account')); fName.required = true; fName.autocomplete = 'username';
      var fPw = h('input'); fPw.type = 'password'; fPw.placeholder = L('密码', 'Password'); fPw.setAttribute('aria-label', L('密码', 'Password')); fPw.required = true; fPw.autocomplete = 'current-password';
      [fServer, fName, fPw].forEach(function (i) { i.className = 'cloud-input'; form.appendChild(i); });
      var go = h('button', 'sm primary', L('连接', 'Connect')); go.type = 'submit';
      form.appendChild(go);
      form.addEventListener('submit', function (e) {
        e.preventDefault(); go.disabled = true;
        var s = fServer.value.trim(); if (s && !/^https?:\/\//.test(s)) s = 'https://' + s;
        fetch('/api/client/connect', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ server: s, name: fName.value.trim(), password: fPw.value, device: (navigator.platform || 'desktop') }) })
          .then(function (r) { return r.json(); }).then(function (r) {
            go.disabled = false;
            if (!r || !r.ok) { setStatus(L('连接失败：账号或密码不对，或服务器地址有误', 'Could not connect: wrong account, password or server address'), 'error'); return; }
            fPw.value = ''; loadNodes();
            post('client/open', {}, function () { post('client/status', {}, cloudRender); });
          }).catch(function (e2) { go.disabled = false; setStatus(L('连接失败：', 'Could not connect: ') + errorReason(e2.message), 'error'); });
      });
      csList.appendChild(settingRow(L('连接服务器', 'Connect a server'), L('连接后这个窗口打开服务器上的工作区，数据都在服务器上。', 'Once connected this window opens the server\'s workspace; the data stays on the server.'), form));
    }
    // Only the desktop application shows this section: its window opens the
    // page with `client=1`, which the page remembers for this origin. A
    // browser never gets the flag, so the section is not in its page at all.
    if (!live || localStorage.getItem('troupeClient') === '1') post('client/status', {}, cloudRender); else cs.remove();
    // Nodes: the computers that run engines. Remote operation controls a
    // node; every signed-in device sees the same data, there is no
    // "switch device".
    var sd = section(L('节点', 'Nodes'), L('能运行引擎的电脑', 'A computer that runs engines'));
    var nodesCard = h('div', 'card'); nodesCard.style.padding = '0 16px';
    var nodesList = h('div', 'node-list'); nodesList.style.padding = 'var(--space-2) 0';
    var nodesLoading = h('div', 'setting', L('读取中…', 'Loading…'));
    nodesList.appendChild(nodesLoading);
    nodesCard.appendChild(nodesList);
    // The node a new agent starts on: auto or a chosen node.
    var defRow = h('div', 'node-default');
    var defLabel = h('label', null, L('新建智能体默认用：', 'New agents default to:'));
    var defSel = document.createElement('select'); defSel.setAttribute('aria-label', L('默认节点', 'Default node'));
    defRow.appendChild(defLabel); defRow.appendChild(defSel);
    nodesCard.appendChild(defRow);
    sd.appendChild(nodesCard); body.appendChild(sd);

    function nodePlatform(p) {
      if (p === 'macos') return 'macOS';
      if (p === 'windows') return 'Windows';
      if (p === 'linux') return 'Linux';
      return p || '';
    }
    function nodeCardEl(node) {
      var card = h('div', 'node-card');
      var top = h('div', 'node-top');
      top.appendChild(h('span', 'node-name', node.name || node.nodeId));
      var plat = nodePlatform(node.platform);
      if (plat) top.appendChild(h('span', 'node-plat', plat));
      top.appendChild(h('span', 'grow'));
      top.appendChild(h('span', node.online ? 'pill idle' : 'pill offline', node.online ? L('在线', 'Online') : L('离线', 'Offline')));
      card.appendChild(top);
      // Which engines this node can run, so the owner knows before picking
      // an engine for an agent. Installed ones are on, the rest dimmed.
      if (Array.isArray(node.engines) && node.engines.length) {
        var eng = h('div', 'node-engines');
        node.engines.forEach(function (e) {
          var t = tag(e.name || e.id); t.classList.add('engine'); t.classList.add(e.installed ? 'on' : 'off');
          t.title = e.installed ? L('这台节点能运行', 'Runs on this node') : L('这台节点没有装', 'Not installed on this node');
          eng.appendChild(t);
        });
        card.appendChild(eng);
      }
      // Runtimes the node reports: Racket/Python/Node with their versions;
      // a missing one is dimmed with 缺. An older node sends no runtimes.
      if (node.runtimes && typeof node.runtimes === 'object') {
        var rt = h('div', 'node-runtimes');
        [{ k: 'racket', label: 'Racket' }, { k: 'python', label: 'Python' }, { k: 'node', label: 'Node' }].forEach(function (r) {
          var v = node.runtimes[r.k];
          var t = tag(v ? r.label + ' ' + v : r.label + ' 缺');
          t.classList.add('engine'); t.classList.add(v ? 'on' : 'off');
          t.title = v ? L('这台节点已安装', 'Installed on this node') : L('这台节点没有装', 'Not installed on this node');
          rt.appendChild(t);
        });
        card.appendChild(rt);
      }
      // A node owned by another workspace member shows who owns it; own
      // nodes can be shared with the rest of the workspace.
      if (node.owner && !node.mine) {
        card.appendChild(h('div', 'node-owner', L('所有者：', 'Owner: ') + node.owner));
      }
      var running = node.running || [];
      if (running.length) {
        var run = h('div', 'node-run');
        run.appendChild(document.createTextNode(L('正在跑：', 'Running: ')));
        run.appendChild(h('b', null, running.map(function (r) { return r.title || r.conversation; }).filter(Boolean).join('、')));
        card.appendChild(run);
      }
      var acts = h('div', 'node-actions');
      if (node.mine) {
        var rename = h('button', 'sm', L('改名', 'Rename'));
        rename.addEventListener('click', function () { renameNode(node); });
        acts.appendChild(rename);
      }
      var off = h('button', 'sm', L('下线', 'Offline')); off.style.color = 'var(--danger)';
      off.addEventListener('click', function () { closeNode(node); });
      acts.appendChild(off);
      card.appendChild(acts);
      if (node.mine) {
        var shareRow = h('div', 'node-share');
        shareRow.appendChild(h('span', null, L('给工作区其他成员使用', 'Share with other workspace members')));
        shareRow.appendChild(toggle(!!node.shared, function (v) {
          fetch('/api/nodes/share', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ nodeId: node.nodeId, shared: v }) })
            .then(function (r) { return r.json(); }).then(function (j) {
              if (!j.ok) { setStatus(L('分享失败：' + (j.error || ''), 'Could not share: ' + (j.error || ''))); renderSettings(); return; }
              node.shared = v;
            })
            .catch(function (e) { setStatus(L('分享失败：' + errorReason(e.message), 'Could not share: ' + errorReason(e.message))); renderSettings(); });
        }));
        card.appendChild(shareRow);
      }
      return card;
    }
    function fillNodes() {
      nodesLoading.remove();
      nodesList.textContent = '';
      if (!liveNodes.length) {
        nodesList.appendChild(settingRow(L('还没有接入节点', 'No connected nodes yet'),
          L('在另一台电脑上登录同一个账号，那边的桌面端会出现在这里。', 'Sign in to the same account on another machine; its desktop client shows up here.'), null));
      } else {
        liveNodes.forEach(function (node) { nodesList.appendChild(nodeCardEl(node)); });
      }
      defSel.textContent = '';
      var auto = document.createElement('option'); auto.value = 'auto'; auto.textContent = L('自动', 'Auto'); defSel.appendChild(auto);
      liveNodes.forEach(function (n) {
        var o = document.createElement('option'); o.value = n.nodeId;
        o.textContent = (n.name || n.nodeId) + (n.online ? '' : '（' + L('离线', 'offline') + '）');
        defSel.appendChild(o);
      });
      defSel.value = nodeDefault;
    }
    defSel.addEventListener('change', function () {
      fetch('/api/nodes/default', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ default: defSel.value }) })
        .then(function (r) { return r.json(); }).then(function (j) {
          if (!j.ok) { setStatus(L('保存失败：' + (j.error || ''), 'Could not save: ' + (j.error || ''))); return; }
          nodeDefault = j.default || defSel.value; setStatus(L('默认节点已保存', 'Default node saved'));
        })
        .catch(function (e) { setStatus(L('保存失败：' + errorReason(e.message), 'Could not save: ' + errorReason(e.message))); });
    });
    loadNodes(fillNodes);

    // Signed-in sessions: security only, collapsed by default.
    var fold = h('details', 'sessions-fold');
    var summary = h('summary');
    summary.appendChild(h('span', null, L('登录设备 · 安全', 'Signed-in devices · Security')));
    var badge = h('span', 'count', '0'); summary.appendChild(badge);
    summary.appendChild(icon('chevron')).classList.add('caret');
    fold.appendChild(summary);
    var sbody = h('div', 'sessions-body');
    sbody.appendChild(h('p', 'section-intro', L('仅用于安全：手机丢了就在这里下线。', 'Security only: sign a lost phone out here.')));
    var sessList = h('div'); sbody.appendChild(sessList);
    fold.appendChild(sbody); body.appendChild(fold);
    attachFold(fold, 'sessions');
    var sessionsDone = function (rows) {
      if (current.view !== 'settings' || settingsTab !== 'devices') return;
      renderSessionsList = sessionsDone;
      var list = rows || [];
      badge.textContent = String(list.length);
      sessList.textContent = '';
      if (!list.length) { sessList.appendChild(settingRow(L('没有其他设备', 'No other devices'), null, null)); return; }
      list.slice().sort(function (a, b) { return (b.last || 0) - (a.last || 0); }).forEach(function (row) {
        var right;
        // A session belonging to another account carries an `account` block;
        // only an admin may act on that one. Members see their own sessions.
        var otherAccount = !!row.account && (!me || me.role !== 'admin');
        if (row.current) right = h('span', 'pill idle', L('当前设备', 'This device'));
        else if (row.offline) {
          var actions = h('span', 'row-actions');
          actions.appendChild(pill('offline', L('已下线', 'Signed out')));
          var restore = h('button', 'sm', L('恢复', 'Reopen'));
          restore.addEventListener('click', function () {
            restore.disabled = true;
            reopenSession(row, function () { restore.disabled = false; });
          });
          actions.appendChild(restore);
          right = actions;
        }
        else if (otherAccount) right = h('span', 'pill offline', L('无权限', 'No access'));
        else {
          right = h('button', 'sm', L('下线', 'Sign out')); right.style.color = 'var(--danger)';
          right.addEventListener('click', function () {
            right.disabled = true;
            closeSession(row, function () { right.disabled = false; });
          });
        }
        var who = row.name || (row.account && typeof row.account === 'object' ? row.account.name : '');
        var dev = deviceLabel(row.device);
        var name = [who, dev].filter(Boolean).join(' · ') || L('未知设备', 'Unknown device');
        var desc = row.last ? L('最近使用 ', 'Last used ') + relWhen(row.last) : L('最近使用时间未知', 'Last use unknown');
        var rowEl = h('div', 'session-row');
        var txt = h('span', 'txt'); txt.appendChild(h('div', 'l1', name)); txt.appendChild(h('div', 'l2', desc));
        rowEl.appendChild(txt); rowEl.appendChild(right);
        sessList.appendChild(rowEl);
      });
    };
    if (!live) {
      var now = Math.floor(Date.now() / 1000);
      sessionsDone([
        { id: 's1', device: 'Safari on iPhone', last: now - 3600, current: true, account: { id: 'ji', name: '吉人' } },
        { id: 's2', device: 'Edge on Windows', last: now - 86400, account: { id: 'wang', name: '王必师' } },
        { id: 's3', device: 'Safari on Mac', last: now - 7200, offline: true, account: { id: 'ji', name: '吉人' } }
      ]);
    } else {
      fetch('/api/account/sessions', { method: 'POST' }).then(function (r) { return r.json(); }).then(function (j) {
        sessionsDone((j && j.ok) ? (j.sessions || []) : []);
      }).catch(function (e) { setStatus(L('读取设备失败：' + errorReason(e.message), 'Could not read devices: ' + errorReason(e.message))); });
    }
  } else if (settingsTab === 'channels') {
    var s7 = section(L('渠道', 'Channels'), L('你已有的聊天工具和别的客户端，可以直接找到你的智能体。', 'The chat tools you already use, and other clients, can reach your agents.'));
    if (live) { renderLark(s7); }
    var c7 = h('div', 'card'); c7.style.padding = '0 16px';
    if (live) {
      // The MCP server every client can add (POST /api/lark shows the Lark side above).
      s7.appendChild(h('div', 'section-head')).appendChild(h('h3', null, L('其他客户端', 'Other clients')));
      var snip = h('span', 'mono', 'racket app/mcp.rkt');
      c7.appendChild(setting(L('MCP 客户端', 'MCP clients'), L('Claude、ZCode 或任何 MCP 客户端把 Troupe 加为服务器，就能和智能体对话、把活交给别的智能体。', 'Claude, ZCode or any MCP client adds Troupe as a server to talk to agents and hand work to another agent.'), snip));
    } else {
      c7.appendChild(setting(L('外部渠道', 'Outside channels'), L('飞书等聊天工具的接入还没有做；做之前智能体只能在这个应用里对话。', 'Chat tools such as Lark are not connected yet; until then agents talk only inside this app.'), h('span', 'pill offline', L('未接入', 'Not connected'))));
    }
    s7.appendChild(c7);
    body.appendChild(s7);
  } else if (settingsTab === 'platform') {
    renderPlatformAdmin(body);
  } else {
    var s6 = section(L('工作区', 'Workspace'));
    var c6 = h('div', 'card'); c6.style.padding = '0 16px';
    if (workspace) {
      var nameCtl = canManageWorkspace() ? h('button', 'sm', L('改名', 'Rename')) : null;
      if (nameCtl) nameCtl.addEventListener('click', renameWorkspace);
      c6.appendChild(settingRow(L('工作区名称', 'Workspace name'), workspace.name, nameCtl));
    }
    renderWorkspaceMembers(c6);
    s6.appendChild(c6);
    body.appendChild(renderGlobalInstructions());
    body.appendChild(renderSkillLibrary());
    var hintCard = h('div', 'card'); hintCard.style.padding = '0 16px';
    hintCard.appendChild(h('p', 'section-intro', L('节点用你自己的电脑，或另找一台 Linux 机器安装节点（见文档）；中枢服务器只存数据、不跑引擎。', 'Nodes run on your own computer, or another Linux machine with the node installed (see the docs); the hub server stores data only and runs no engines.')));
    s6.appendChild(hintCard);
    body.appendChild(s6);
    var sAcc = section(L('账户', 'Account'));
    var cAcc = h('div', 'card'); cAcc.style.padding = '0 16px'; renderAccounts(cAcc);
    sAcc.appendChild(cAcc); body.appendChild(sAcc);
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
    s7.appendChild(c7); body.appendChild(s7);
  }
    // About: the version this shell runs and the signed update feed. The
    // check reports; the release page opens in the system browser. Shown
    // under every settings tab.
    var s8 = section(L('关于', 'About'));
    var c8 = h('div', 'card'); c8.style.padding = '0 16px';
    var shown = (typeof st !== 'undefined' && st && st.version) || (!live && '0.1.0') || '…';
    var upd = pill('idle', 'v' + shown);
    if (live) fetch('/api/health').then(function (r) { return r.json(); }).then(function (j) { if (!updReleaseUrl && upd.className === 'pill idle' && j.version) upd.textContent = 'v' + j.version; });
    var updBtn = h('button', 'sm', L('检查更新', 'Check for updates'));
    var updReleaseUrl = '';
    var updCtl = h('span', 'row-actions'); updCtl.style.cssText = 'display:inline-flex;align-items:center;gap:8px'; updCtl.appendChild(upd); updCtl.appendChild(updBtn);
    updBtn.addEventListener('click', function () {
      if (updReleaseUrl) { if (live) post('app/open-url', { url: updReleaseUrl }, function () {}); return; }
      upd.className = 'pill working'; upd.textContent = L('检查中…', 'Checking…'); updBtn.disabled = true;
      var found = function (version, url) {
        upd.className = 'pill idle'; upd.textContent = L('有新版本 · v', 'Update available · v') + version;
        updBtn.textContent = L('打开发布页', 'Open release page'); updBtn.disabled = false; updReleaseUrl = url || 'release';
      };
      if (!live) { setTimeout(function () { found('0.3.0'); }, 700); return; }
      post('app/update-check', {}, function (j) {
        if (j.updateAvailable) { found(j.version, j.url); return; }
        upd.className = 'pill offline'; upd.textContent = L('已是最新', 'Up to date'); updBtn.disabled = false;
      });
    });
    c8.appendChild(setting(L('软件更新', 'Software updates'), L('新版本以 Ed25519 签名的清单发布，应用只认签名正确的版本。', 'New versions ship as an Ed25519-signed feed; the app accepts only a correctly signed one.'), updCtl));
    s8.appendChild(c8);
    body.appendChild(s8);
}
$('settingsNav').querySelectorAll('.nav-item').forEach(function (b) { b.addEventListener('click', function () { settingsTab = b.getAttribute('data-s'); renderSettings(); }); });
$('langToggle').addEventListener('click', function () { lang = lang === 'zh' ? 'en' : 'zh'; applyLang(); });

// ---- accounts -------------------------------------------------------------------------
// An installation has accounts: the owner who claimed it (admin) and the
// members added to workspaces. A browser signs in with a session cookie; the
// desktop shell is the owner and never signs in. When a route answers
// 401 account-required, the sign-in sheet comes up over the page.
var me = null; // the signed-in account: { id, name, role, platformAdmin }
var liveRegistrationMode = 'code'; // platform setting: "code" | "open"

// ---- workspaces -----------------------------------------------------------------------
// The account reaches one workspace at a time. The sidebar button names it
// and opens the switcher; switching reloads the page so agents,
// conversations, nodes and settings all come back for the new workspace.
// Routes: POST /api/account/me ({account, workspace, workspaces}),
// POST /api/workspaces ({ok, workspaces:[{id,name,role,memberCount,members?}]}),
// POST /api/workspaces/switch {id}, POST /api/workspaces/create {name},
// POST /api/workspaces/update {id,name},
// POST /api/workspaces/members {id}, /members/add {id,name,role},
// /members/remove {id,account}.
var workspace = null; // current workspace detail
var workspaces = [];  // every workspace the account can reach
// Offline prototype fixtures; the shell replaces these from the routes.
var fallbackMe = { id: 'ji', name: '吉人', role: 'admin' };
var fallbackWorkspaces = [
  { id: 'ws-main', name: '我的工作区', role: 'owner', memberCount: 3,
    members: [
      { account: 'ji', name: '吉人', role: 'owner' },
      { account: 'wang', name: '王必师', role: 'admin' },
      { account: 'li', name: '小李', role: 'member' }
    ] },
  { id: 'ws-private', name: '个人项目', role: 'member', memberCount: 1,
    members: [ { account: 'ji', name: '吉人', role: 'member' } ] }
];
function wsRoleLabel(role) {
  return { owner: L('所有者', 'owner'), admin: L('管理员', 'admin'), member: L('成员', 'member') }[role] || role;
}
// Owner/admin of the current workspace can rename it and manage members;
// the installation admin counts as a workspace manager too.
function canManageWorkspace() {
  if (me && me.role === 'admin') return true;
  return !!(workspace && (workspace.role === 'owner' || workspace.role === 'admin'));
}
function applyWorkspaceData(acc, list, currentId, instructions) {
  if (acc) me = acc;
  if (Array.isArray(list) && list.length) workspaces = list;
  workspace = workspaces.filter(function (w) { return w.id === currentId; })[0] || workspaces[0] || null;
  if (workspace) workspace.instructions = (typeof instructions === 'string') ? instructions : (workspace.instructions || '');
  renderWorkspaceButton();
  syncExpiredBanner();
}
// Show the expired notice on the chat page when the current workspace is
// past its deadline. Read-only enforcement lives in the core; this is the
// page's mirror of that state.
function syncExpiredBanner() {
  var banner = $('expiredBanner'); if (!banner) return;
  banner.hidden = !(workspace && workspace.plan && workspace.plan.expired);
}
function refreshWorkspace(after) {
  if (!live) { applyWorkspaceData(fallbackMe, fallbackWorkspaces, fallbackWorkspaces[0].id, ''); if (after) after(); return; }
  apiPost('/api/account/me').then(function (j) {
    var acc = j && j.account, list = j && j.workspaces, cur = j && j.workspace;
    if (j && j.registration) liveRegistrationMode = j.registration;
    return apiPost('/api/workspaces').then(function (w) {
      if (w && w.ok !== false && Array.isArray(w.workspaces) && w.workspaces.length) list = w.workspaces;
      applyWorkspaceData(acc, list, cur, w && w.instructions);
    }).catch(function () { applyWorkspaceData(acc, list, cur); });
  }).catch(function () {}).then(function () { if (after) after(); });
}
// Sidebar bottom button: current workspace name (fallback: account name)
// with a chevron; tapping opens the switcher.
function renderWorkspaceButton() {
  var name = (workspace && workspace.name) || (me && me.name) || L('工作区', 'Workspace');
  var el = $('workspaceName'); if (!el) return;
  el.textContent = name;
  var av = $('workspaceAvatar'); if (av) av.textContent = (name || '?').slice(0, 1);
}
function wsMenuItem(button, item) {
  if (item.checked) {
    var c = icon('check'); c.style.marginRight = '8px'; c.style.flex = 'none';
    button.appendChild(c);
  }
  button.appendChild(document.createTextNode(item.label));
}
function openWorkspaceSwitcher() {
  var oldSheet = $('sheet'); if (oldSheet) oldSheet.remove();
  var items = workspaces.map(function (ws) {
    return { label: ws.name || ws.id, checked: !!(workspace && ws.id === workspace.id),
      fn: function () { switchWorkspace(ws.id); } };
  });
  if (canManageWorkspace()) items.push({ label: L('新建工作区', 'New workspace'), fn: openCreateWorkspace });
  items.push({ label: L('工作区设置', 'Workspace settings'), fn: function () { settingsTab = 'account'; current.open = true; show('settings'); } });
  // Phones: a bottom sheet; wide screens: a dropdown menu by the button.
  if (window.matchMedia('(min-width: 760px)').matches) openWorkspaceMenu(items);
  else openWorkspaceSheet(items);
}
function closeWorkspaceSheet() { var s = document.getElementById('sheet'); if (s) s.remove(); }
function openWorkspaceSheet(items) {
  var body = h('div', 'sheet-menu');
  items.forEach(function (m) {
    var b = h('button', 'sheet-menu-item');
    wsMenuItem(b, m);
    b.addEventListener('click', function () { closeWorkspaceSheet(); m.fn(); });
    body.appendChild(b);
  });
  openSheet({ title: L('工作区', 'Workspace'), body: body });
}
function openWorkspaceMenu(items) {
  var btn = $('workspaceBtn');
  var menu = h('div', 'menu');
  items.forEach(function (m) {
    var b = h('button', 'menu-item');
    wsMenuItem(b, m);
    b.addEventListener('click', function () { close(); m.fn(); });
    menu.appendChild(b);
  });
  document.body.appendChild(menu);
  var r = btn.getBoundingClientRect();
  menu.style.position = 'fixed';
  menu.style.left = Math.max(8, Math.min(r.left, window.innerWidth - menu.offsetWidth - 8)) + 'px';
  // The button sits in the sidebar footer: open upward so the menu stays on screen.
  menu.style.bottom = (window.innerHeight - r.top + 8) + 'px';
  function close() { menu.remove(); document.removeEventListener('click', onDoc, true); document.removeEventListener('keydown', onKey); }
  function onDoc(e) { if (!menu.contains(e.target)) close(); }
  function onKey(e) { if (e.key === 'Escape') close(); }
  setTimeout(function () { document.addEventListener('click', onDoc, true); }, 0);
  document.addEventListener('keydown', onKey);
}
function switchWorkspace(id) {
  if (workspace && workspace.id === id) return;
  post('workspaces/switch', { id: id }, function (j) {
    if (j && j.ok) location.reload();
    else setStatus(L('切换工作区失败：', 'Could not switch workspace: ') + accountError(j), 'error');
  });
}
function openCreateWorkspace() {
  var input = document.createElement('input');
  input.type = 'text'; input.maxLength = 40;
  input.setAttribute('aria-label', L('工作区名字', 'Workspace name'));
  openSheet({ title: L('新建工作区', 'New workspace'), body: input, actions: [
    { label: L('取消', 'Cancel'), fn: function () {} },
    { label: L('创建', 'Create'), primary: true, fn: function () { createWorkspace(input.value.trim()); } }
  ]});
}
function createWorkspace(name) {
  if (!name) { setStatus(L('名字不能空', 'Name cannot be empty')); return; }
  post('workspaces/create', { name: name }, function (j) {
    if (j && j.ok) location.reload();
    else setStatus(L('创建失败：', 'Could not create: ') + accountError(j), 'error');
  });
}
function renameWorkspace() {
  if (!workspace) return;
  var input = document.createElement('input');
  input.type = 'text'; input.maxLength = 40; input.value = workspace.name || '';
  input.setAttribute('aria-label', L('工作区名字', 'Workspace name'));
  openSheet({ title: L('重命名工作区', 'Rename workspace'), body: input, actions: [
    { label: L('取消', 'Cancel'), fn: function () {} },
    { label: L('保存', 'Save'), primary: true, fn: function () { saveWorkspaceName(input.value.trim()); } }
  ]});
}
function saveWorkspaceName(name) {
  if (!name) { setStatus(L('名字不能空', 'Name cannot be empty')); return; }
  post('workspaces/update', { id: workspace.id, name: name }, function (j) {
    if (j && j.ok) { workspace.name = name; renderWorkspaceButton(); renderSettings(); setStatus(L('工作区已改名', 'Workspace renamed')); }
    else setStatus(L('改名失败：', 'Could not rename: ') + accountError(j), 'error');
  });
}
function renderWorkspaceMembers(card) {
  if (!workspace) return;
  var members = workspace.members || [];
  var plan = workspace.plan || {};
  var seatUsed = plan.seatsUsed != null ? plan.seatsUsed : members.length;
  var nodeUsed = plan.nodesUsed != null ? plan.nodesUsed : liveNodes.length;
  if (plan.expired) {
    card.appendChild(settingRow(L('已到期', 'Expired'), L('已到期，请联系开通方', 'Expired; contact the provider to renew'), pill('failed', L('已到期', 'Expired'))));
  }
  var usageWrap = h('div', 'usage-wrap');
  usageWrap.appendChild(usageBar(seatUsed, plan.seats));
  usageWrap.appendChild(usageBar(nodeUsed, plan.nodes));
  card.appendChild(settingRow(L('套餐用量', 'Plan usage'), planSummary(plan), usageWrap));
  if (!canManageWorkspace()) {
    var count = workspace ? (workspace.memberCount || members.length) : members.length;
    card.appendChild(settingRow(L('成员', 'Members'), L('成员 ' + count + ' 人', count + (count === 1 ? ' member' : ' members')), null));
    return;
  }
  members.forEach(function (m) {
    var ctl = h('span', 'row-actions'); ctl.style.cssText = 'display:inline-flex;gap:8px;align-items:center';
    ctl.appendChild(h('span', 'role', wsRoleLabel(m.role)));
    var isSelf = me && m.account === me.id;
    if (!isSelf && m.role !== 'owner') {
      var rm = h('button', 'sm', L('移除', 'Remove')); rm.style.color = 'var(--danger)';
      rm.addEventListener('click', function () { removeMember(m); });
      ctl.appendChild(rm);
    }
    card.appendChild(settingRow(m.name, m.account, ctl));
  });
  var fName = textField(L('账户名', 'Account name'), 'wsMemberName');
  var fRole = document.createElement('select');
  fRole.style.minWidth = '120px';
  [['member', L('成员', 'member')], ['admin', L('管理员', 'admin')]].forEach(function (o) {
    var op = document.createElement('option'); op.value = o[0]; op.textContent = o[1]; fRole.appendChild(op);
  });
  card.appendChild(formRow([fName, fRole], L('添加成员', 'Add member'),
    L('按已有账户的名字添加；成员只能看到这个工作区的内容。', 'Add an existing account by name; members see only this workspace.'),
    function (done, btn) {
      var name = fName.querySelector('input').value.trim();
      if (!name) { done(L('先填账户名', 'Fill in the account name first')); return; }
      btn.disabled = true;
      post('workspaces/members/add', { id: workspace.id, name: name, role: fRole.value }, function (j) {
        btn.disabled = false;
        if (!j.ok) { done(accountError(j)); return; }
        setStatus(L('已添加 ' + name, 'Added ' + name));
        refreshWorkspace(renderSettings);
      });
    }));
}
// Workspace global instructions: standing text placed ahead of every agent's
// own instructions. Admins edit; members see it read-only.
function renderGlobalInstructions() {
  var admin = canManageWorkspace();
  var card = h('div', 'card'); card.style.padding = '0 16px';
  var row = h('div', 'setting engine-model-setting');
  var txt = h('span', 'txt');
  txt.appendChild(h('div', 'l', L('全局指令', 'Global instructions')));
  txt.appendChild(h('div', 'd', L('对所有智能体生效，写在每个智能体的指令之前。', 'Applies to every agent; placed ahead of each agent\'s own instructions.')));
  row.appendChild(txt);
  var stack = h('span', 'stack');
  var area = document.createElement('textarea');
  area.rows = 6;
  area.style.width = '100%';
  area.style.fontFamily = 'var(--mono)';
  area.placeholder = L('对所有智能体生效，写在每个智能体的指令之前', 'Applies to every agent; written ahead of each agent\'s instructions');
  area.value = (workspace && workspace.instructions) || '';
  area.readOnly = !admin;
  stack.appendChild(area);
  if (admin) {
    var save = h('button', 'sm', L('保存', 'Save'));
    save.addEventListener('click', function () { saveGlobalInstructions(area, save); });
    stack.appendChild(save);
  }
  row.appendChild(stack);
  card.appendChild(row);
  return card;
}
function saveGlobalInstructions(area, btn) {
  btn.disabled = true;
  post('workspaces/instructions', { text: area.value }, function (j) {
    btn.disabled = false;
    if (j && j.ok) {
      if (workspace) workspace.instructions = j.instructions || '';
      setStatus(L('全局指令已保存', 'Global instructions saved'));
      renderSettings();
    } else setStatus(L('保存失败：', 'Could not save: ') + accountError(j), 'error');
  });
}
// Skill library: workspace admins add whole skill directories; members see
// the list read-only. The editor enables a subset per agent.
var skillErrors = {
  'bad-skill-name': ['名字要用小写字母、数字与连字符', 'Use lowercase letters, digits and hyphens in the name'],
  'skill-exists': ['这个技能已经存在', 'That skill already exists'],
  'no-such-skill': ['找不到这个技能，可能已经被删除', 'That skill is gone; it may have been removed'],
  'too-large': ['技能超过大小上限（单个文件 1 MB，整个技能 8 MB）', 'The skill exceeds the size limit (1 MB per file, 8 MB per skill)'],
  'too-many-files': ['文件数量超过上限 200', 'Too many files; the limit is 200'],
  'invalid-skill-payload': ['技能包内容不对，根目录需要有 SKILL.md', 'The archive is missing a SKILL.md at its root']
};
function skillErrorText(j) {
  var code = j && (j.code || (j.error && j.error.code));
  var e = skillErrors[code];
  return e ? L(e[0], e[1]) : (j && (j.message || (j.error && j.error.message) || j.error)) || '';
}

// Text extensions read straight as UTF-8; everything else goes up as base64.
var SKILL_TEXT_EXT = ['md', 'markdown', 'txt', 'rkt', 'rktd', 'json', 'js', 'jsx', 'ts', 'tsx',
  'css', 'html', 'yml', 'yaml', 'toml', 'sh', 'ps1', 'csv', 'xml', 'svg', 'ini', 'conf'];
function skillTextFile(name) {
  var i = name.lastIndexOf('.');
  return i >= 0 && SKILL_TEXT_EXT.indexOf(name.slice(i + 1).toLowerCase()) >= 0;
}
// One picked file as an upload entry: text under `content`, binary under
// `base64` with `binary` set.
function readSkillFileEntry(file) {
  var rel = file.webkitRelativePath || file.name;
  return new Promise(function (resolve, reject) {
    if (skillTextFile(file.name)) {
      var r = new FileReader();
      r.onload = function () { resolve({ path: rel, content: r.result }); };
      r.onerror = function () { reject(r.error); };
      r.readAsText(file, 'utf-8');
    } else {
      var r2 = new FileReader();
      r2.onload = function () {
        var url = r2.result;
        var comma = url.indexOf(',');
        resolve({ path: rel, base64: comma >= 0 ? url.slice(comma + 1) : url, binary: true });
      };
      r2.onerror = function () { reject(r2.error); };
      r2.readAsDataURL(file);
    }
  });
}
// Post a list of entries to the multi-file endpoint; `done` gets an error
// message or null on success.
function postSkillEntries(entries, done) {
  if (!entries.length) { done(L('文件夹里没有文件', 'No files to upload')); return; }
  fetch('/api/skills/files', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ files: entries }) })
    .then(function (r) { return r.json().catch(function () { return {}; }).then(function (j) { if (!r.ok) throw new Error(skillErrorText(j) || 'HTTP ' + r.status); return j; }); })
    .then(function (j) {
      if (!j.ok) { done(skillErrorText(j)); return; }
      setStatus(L('已添加技能', 'Skill added'));
      refreshSkills(renderSettings);
    })
    .catch(function (e) { done(errorReason(e.message)); });
}
// Post one picked .zip as base64 to the archive endpoint.
function postSkillZip(file, done) {
  var r = new FileReader();
  r.onload = function () {
    var url = r.result;
    var comma = url.indexOf(',');
    var base64 = comma >= 0 ? url.slice(comma + 1) : url;
    fetch('/api/skills/upload', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ zip: base64 }) })
      .then(function (r) { return r.json().catch(function () { return {}; }).then(function (j) { if (!r.ok) throw new Error(skillErrorText(j) || 'HTTP ' + r.status); return j; }); })
      .then(function (j) {
        if (!j.ok) { done(skillErrorText(j)); return; }
        setStatus(L('已添加技能', 'Skill added'));
        refreshSkills(renderSettings);
      })
      .catch(function (e) { done(errorReason(e.message)); });
  };
  r.onerror = function () { done(errorReason(String(r.error))); };
  r.readAsDataURL(file);
}

function renderSkillLibrary() {
  var s = settingsSection(L('技能库', 'Skill library'), L('工作区可用的技能；在智能体编辑里勾选启用。', 'Skills available in this workspace; enable them on each agent.'));
  var card = h('div', 'card'); card.style.padding = '0 16px';
  var lib = skillLibrary();
  var admin = canManageWorkspace();
  if (!lib.length) card.appendChild(settingRow(L('还没有技能', 'No skills yet'), L('添加后可以在智能体编辑里启用。', 'Add one, then enable it on an agent.'), null));
  lib.forEach(function (sk) {
    // Meta on one line: the badge, then the count and the size, never split
    // between a number and its unit.
    var meta = h('div', 'd skill-meta');
    if (sk.scripts) meta.appendChild(h('span', 'tag', L('脚本', 'scripts')));
    var parts = [];
    if (typeof sk.files === 'number') parts.push(L(sk.files + ' 个文件', sk.files === 1 ? '1 file' : sk.files + ' files'));
    if (sk.bytes) parts.push(fmtSize(sk.bytes));
    if (parts.length) meta.appendChild(h('span', 'skill-meta-num', parts.join(' · ')));
    var ctl = null;
    if (admin) {
      ctl = h('span', 'skill-actions row-actions');
      var rename = h('button', 'sm', L('改名', 'Rename'));
      rename.addEventListener('click', function () { renameSkill(sk); });
      var edit = h('button', 'sm', L('编辑', 'Edit'));
      edit.addEventListener('click', function () { editSkill(sk); });
      var del = h('button', 'sm', L('删除', 'Delete')); del.style.color = 'var(--danger)';
      del.addEventListener('click', function () { deleteSkill(sk); });
      ctl.appendChild(rename); ctl.appendChild(edit); ctl.appendChild(del);
    }
    // The description shows three lines; a longer one gets an expander.
    var desc = h('div', 'skill-desc'); desc.textContent = S(sk.description || '');
    var row = settingRow(sk.name, desc, ctl);
    row.classList.add('skill-row');
    row.querySelector('.txt').appendChild(meta);
    card.appendChild(row);
    requestAnimationFrame(function () {
      if (!desc.parentNode || desc.scrollHeight <= desc.clientHeight + 1) return;
      var more = h('button', 'skill-more', L('展开', 'More'));
      more.addEventListener('click', function () {
        var open = desc.classList.toggle('open');
        more.textContent = open ? L('收起', 'Less') : L('展开', 'More');
      });
      desc.parentNode.appendChild(more);
    });
  });
  if (admin) {
    var fName = textField(L('技能名', 'Skill name'), 'skillName');
    var fMd = document.createElement('textarea'); fMd.rows = 6; fMd.style.width = '100%';
    fMd.setAttribute('aria-label', 'SKILL.md');
    var form = formRow([fName, fMd], L('添加技能', 'Add skill'),
      L('粘贴 SKILL.md 内容；名字用小写字母与连字符。', 'Paste the SKILL.md; use lowercase letters and hyphens in the name.'),
      function (done, btn) {
        var name = fName.querySelector('input').value.trim();
        var markdown = fMd.value;
        if (!name) { done(L('先填技能名', 'Give the skill a name first')); return; }
        btn.disabled = true;
        fetch('/api/skills', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ name: name, markdown: markdown }) })
          .then(function (r) { return r.json().catch(function () { return {}; }).then(function (j) { if (!r.ok) throw new Error(skillErrorText(j) || 'HTTP ' + r.status); return j; }); })
          .then(function (j) {
            btn.disabled = false;
            if (!j.ok) { done(skillErrorText(j)); return; }
            setStatus(L('已添加技能 ' + name, 'Added skill ' + name));
            refreshSkills(renderSettings);
          })
          .catch(function (e) { btn.disabled = false; done(errorReason(e.message)); });
      });
    form.classList.add('skill-library-form');
    card.appendChild(form);

    var dirInput = document.createElement('input');
    dirInput.type = 'file'; dirInput.setAttribute('webkitdirectory', ''); dirInput.style.display = 'none';
    var dirMsg = h('div', 'd'); dirMsg.style.color = 'var(--error)';
    var dirBtn = h('button', 'sm', L('从文件夹上传', 'Upload folder'));
    dirBtn.addEventListener('click', function () { dirInput.click(); });
    dirInput.addEventListener('change', function () {
      var files = Array.prototype.slice.call(dirInput.files || []);
      if (!files.length) return;
      Promise.all(files.map(readSkillFileEntry))
        .then(function (entries) { postSkillEntries(entries, function (err) { if (err) dirMsg.textContent = err; }); })
        .catch(function (e) { dirMsg.textContent = errorReason(e.message); });
    });
    var dirRow = settingRow(L('整个技能文件夹', 'Whole skill folder'),
      L('选择包含 SKILL.md 的文件夹；脚本与参考资料一并上传。', 'Pick the folder holding SKILL.md; scripts and references go with it.'), dirBtn);
    dirRow.querySelector('.txt').appendChild(dirMsg);
    card.appendChild(dirRow);

    var zipInput = document.createElement('input');
    zipInput.type = 'file'; zipInput.accept = '.zip,application/zip'; zipInput.style.display = 'none';
    var zipMsg = h('div', 'd'); zipMsg.style.color = 'var(--error)';
    var zipBtn = h('button', 'sm', L('上传 .zip', 'Upload .zip'));
    zipBtn.addEventListener('click', function () { zipInput.click(); });
    zipInput.addEventListener('change', function () {
      var file = zipInput.files && zipInput.files[0];
      if (!file) return;
      postSkillZip(file, function (err) { if (err) zipMsg.textContent = err; });
    });
    var zipRow = settingRow(L('技能压缩包', 'Skill archive'),
      L('一个 .zip，根目录带 SKILL.md。', 'A .zip with SKILL.md at its root.'), zipBtn);
    zipRow.querySelector('.txt').appendChild(zipMsg);
    card.appendChild(zipRow);
  }
  s.appendChild(card);
  return s;
}
function renameSkill(sk) {
  var input = document.createElement('input');
  input.type = 'text'; input.value = sk.name;
  input.setAttribute('aria-label', L('技能新名字', 'New skill name'));
  openSheet({ title: L('改名技能', 'Rename skill'), body: input, actions: [
    { label: L('取消', 'Cancel'), fn: function () {} },
    { label: L('保存', 'Save'), primary: true, fn: function () { saveSkillRename(sk, input.value.trim()); } }
  ]});
}
function saveSkillRename(sk, to) {
  if (!to) { setStatus(L('先填新名字', 'Give a new name first'), 'error'); return; }
  post('skills/rename', { name: sk.name, to: to }, function (j) {
    if (j && j.ok) { setStatus(L('已改名', 'Skill renamed')); refreshSkills(renderSettings); }
    else setStatus(skillErrorText(j) || errorReason('HTTP 400'), 'error');
  });
}
function editSkill(sk) {
  fetch('/api/skills/' + encodeURIComponent(sk.name))
    .then(function (r) { return r.json(); })
    .then(function (j) {
      if (!j.ok) { setStatus(skillErrorText(j) || errorReason('HTTP 400'), 'error'); return; }
      openSkillMarkdown(sk, (j.skill && j.skill.markdown) || '');
    })
    .catch(function (e) { setStatus(errorReason(e.message), 'error'); });
}
function openSkillMarkdown(sk, markdown) {
  var ta = document.createElement('textarea');
  ta.rows = 14; ta.style.width = '100%'; ta.value = markdown;
  ta.setAttribute('aria-label', 'SKILL.md');
  openSheet({ title: L('编辑 SKILL.md', 'Edit SKILL.md'), sub: sk.name, body: ta, actions: [
    { label: L('取消', 'Cancel'), fn: function () {} },
    { label: L('保存', 'Save'), primary: true, fn: function () { saveSkillMarkdown(sk, ta.value); } }
  ]});
}
function saveSkillMarkdown(sk, markdown) {
  fetch('/api/skills/' + encodeURIComponent(sk.name) + '/markdown', {
    method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ markdown: markdown }) })
    .then(function (r) { return r.json().catch(function () { return {}; }).then(function (j) { if (!r.ok) throw new Error(skillErrorText(j) || 'HTTP ' + r.status); return j; }); })
    .then(function (j) {
      if (!j.ok) { setStatus(skillErrorText(j), 'error'); return; }
      setStatus(L('已保存 SKILL.md', 'SKILL.md saved'));
      refreshSkills(renderSettings);
    })
    .catch(function (e) { setStatus(errorReason(e.message), 'error'); });
}
function deleteSkill(sk) {
  confirmDialog({ title: L('删除技能 ' + sk.name + '？', 'Delete skill ' + sk.name + '?'),
    body: L('启用了它的智能体将不再带上这个技能。', 'Agents that enabled it stop carrying this skill.'),
    ok: L('删除', 'Delete'), danger: true }).then(function (yes) {
    if (!yes) return;
    fetch('/api/skills/' + encodeURIComponent(sk.name), { method: 'DELETE' })
      .then(function (r) { return r.json().catch(function () { return {}; }).then(function (j) { if (!r.ok) throw new Error(skillErrorText(j) || 'HTTP ' + r.status); return j; }); })
      .then(function (j) {
        if (!j.ok) { setStatus(skillErrorText(j) || errorReason('HTTP 400'), 'error'); return; }
        setStatus(L('已删除 ' + sk.name, 'Deleted ' + sk.name));
        refreshSkills(renderSettings);
      })
      .catch(function (e) { setStatus(L('删除失败：' + errorReason(e.message), 'Could not delete: ' + errorReason(e.message)), 'error'); });
  });
}
function removeMember(m) {
  confirmDialog({ title: L('移除 ' + m.name + '？', 'Remove ' + m.name + '?'),
    body: L('他将不能再访问这个工作区。', 'They lose access to this workspace.'),
    ok: L('移除', 'Remove'), danger: true }).then(function (yes) {
    if (!yes) return;
    post('workspaces/members/remove', { id: workspace.id, account: m.account }, function (j) {
      if (!j.ok) setStatus(accountError(j));
      else { setStatus(L('已移除 ' + m.name, 'Removed ' + m.name)); refreshWorkspace(renderSettings); }
    });
  });
}
var rawFetch = window.fetch.bind(window);
var localShell = false; // true once the backend says this page runs in the desktop window
var localShellKnown = rawFetch('api/app/meta', { method: 'POST' }).then(function (r) { return r.json(); })
  .then(function (j) { localShell = !!j.local; }).catch(function () {});
// The desktop window is the owner of its computer and never signs in:
// a 401 there is a bug to show, not a login to ask for.
window.fetch = function (url, opts) {
  return rawFetch(url, opts).then(function (r) {
    if (r.status !== 401) return r;
    return r.clone().json().catch(function () { return {}; }).then(function (j) {
      return localShellKnown.then(function () {
        if (j && j.code === 'account-required' && !localShell) requireLogin();
        return r;
      });
    });
  });
};
function accountError(j) {
  var codes = {
    'weak-password': ['密码至少 8 个字符', 'The password needs 8 characters at least'],
    'bad-credentials': ['名字或密码不对', 'Wrong name or password'],
    'already-claimed': ['这台安装已经有管理员了', 'This installation already has an owner'],
    'forbidden': ['只有管理员能做这件事', 'Only the admin can do that'],
    'protected': ['管理员账户不能移除', 'The admin account cannot be removed'],
    'name-taken': ['这个名字已经被占用', 'That name is taken'],
    'code-required': ['请填写开通码', 'An activation code is required'],
    'invalid-code': ['开通码不存在', 'This activation code is unknown'],
    'code-revoked': ['开通码已作废', 'This activation code was revoked'],
    'code-used': ['开通码已被使用', 'This activation code has already been used'],
    'seat-limit': ['工作区成员数已达上限', 'The workspace is at its member seat limit'],
    'node-limit': ['节点数已达上限', 'The workspace is at its node limit'],
    'workspace-expired': ['已到期，请联系开通方', 'Expired; contact the provider to renew'],
    'invalid-count': ['批量数量要在 1 到 50 之间', 'Batch count must be between 1 and 50'],
    'invalid-args': ['填写的内容不对，检查后再试', 'Check what you filled in and try again'],
    'too-long': ['全局指令不能超过 64 KB', 'Global instructions are limited to 64 KB']
  };
  if (!j || !j.error) return '';
  var c = codes[j.code];
  return c ? L(c[0], c[1]) : j.error;
}
// One row of a settings card, outside renderSettings: label and note on the
// left, the control on the right.
function settingRow(label, desc, control) {
  var r = h('div', 'setting'); var t = h('span', 'txt');
  var l = h('div', 'l');
  if (label instanceof Node) l.appendChild(label); else l.textContent = label;
  t.appendChild(l);
  if (desc) { var d = h('div', null); if (desc instanceof Node) d.appendChild(desc); else d.textContent = desc; t.appendChild(d); }
  r.appendChild(t); if (control) r.appendChild(control);
  return r;
}
function passwordField(labelText, id) {
  var f = h('div', 'field'); var lab = h('label', null, labelText); lab.setAttribute('for', id);
  var i = document.createElement('input'); i.type = 'password'; i.id = id; i.style.minWidth = '200px'; i.autocomplete = 'new-password';
  f.appendChild(lab); f.appendChild(i); return f;
}
function textField(labelText, id) {
  var f = h('div', 'field'); var lab = h('label', null, labelText); lab.setAttribute('for', id);
  var i = document.createElement('input'); i.type = 'text'; i.id = id; i.style.minWidth = '200px';
  f.appendChild(lab); f.appendChild(i); return f;
}
// A form row inside a settings card: the fields on the left, the action on
// the right, and a line for the server's reason when it refuses.
function formRow(fields, label, note, action) {
  var r = h('div', 'setting'); var t = h('span', 'txt'); t.style.display = 'flex'; t.style.gap = '12px'; t.style.flexWrap = 'wrap';
  fields.forEach(function (f) { t.appendChild(f); });
  var msg = h('div', 'd'); msg.style.flexBasis = '100%'; msg.style.color = 'var(--error)'; t.appendChild(msg);
  if (note) t.appendChild(h('div', null, note));
  r.appendChild(t);
  var b = h('button', 'sm', label);
  b.addEventListener('click', function () { msg.textContent = ''; action(function (err) { msg.textContent = err || ''; }, b); });
  r.appendChild(b); return r;
}
// A JSON POST answered as JSON (the raw fetch, so a 401 does not loop).
function apiPost(path, body) {
  return rawFetch(path, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body || {}) })
    .then(function (r) { return r.text().then(function (t) { var j; try { j = JSON.parse(t); } catch (e) { throw new Error(path + ' -> ' + r.status + ' ' + t.slice(0, 60)); } j._status = r.status; return j; }); });
}
// ---------- platform admin ------------------------------------------------
// Plan expiry as a short label: an epoch second count, or "never".
function planExpiryText(expiresAt) {
  if (!expiresAt) return L('永不过期', 'Never');
  var t = new Date(expiresAt * 1000);
  var mm = String(t.getMonth() + 1).padStart(2, '0'), dd = String(t.getDate()).padStart(2, '0');
  return t.getFullYear() + '-' + mm + '-' + dd;
}
// Seats / nodes / expiry summary for a plan object.
function planSummary(plan) {
  if (!plan) return '';
  var seats = (plan.seats == null || plan.seats === 0) ? L('不限', 'unlimited') : plan.seats;
  var nodes = (plan.nodes == null || plan.nodes === 0) ? L('不限', 'unlimited') : plan.nodes;
  var parts = [L('席位 ', 'Seats ') + seats, L('节点 ', 'Nodes ') + nodes];
  if (plan.expiresAt != null) parts.push(planExpiryText(plan.expiresAt));
  return parts.join(' · ');
}
// A usage bar shown once a limit is at least 80% used. `limit` 0 is
// unlimited and never shows a bar.
function usageBar(used, limit) {
  var box = h('div', 'usage');
  if (!limit) return box;
  var ratio = used / limit;
  if (ratio < 0.8) return box;
  if (ratio >= 1) box.classList.add('hot');
  var row = h('div', 'u-row');
  row.appendChild(h('span', null, L('已用 ', 'Used ') + used + ' / ' + limit));
  var bar = h('div', 'bar');
  var fill = h('i'); fill.style.width = Math.min(100, Math.round(ratio * 100)) + '%';
  bar.appendChild(fill);
  box.appendChild(row); box.appendChild(bar);
  return box;
}
function numField(labelText, id, value, min) {
  var f = h('div', 'field'); var lab = h('label', null, labelText); lab.setAttribute('for', id);
  var i = document.createElement('input'); i.type = 'number'; i.id = id; i.min = String(min == null ? 0 : min);
  i.value = String(value == null ? 0 : value); i.style.minWidth = '120px';
  f.appendChild(lab); f.appendChild(i); return f;
}
// The platform admin tab: registration mode, code generation, the code list,
// and per-workspace plan adjustment.
function renderPlatformAdmin(body) {
  if (!(me && me.platformAdmin)) { body.appendChild(settingRow(L('仅平台管理员可见', 'Visible to platform admins only'), null, null)); return; }

  // Registration mode: code (default) requires an activation code to
  // sign up; open lets anyone register.
  var sMode = settingsSection(L('注册方式', 'Registration'), L('新成员开通账号时是否需要开通码。', 'Whether a new sign-up needs an activation code.'));
  var cMode = h('div', 'card'); cMode.style.padding = '0 16px';
  var modeSeg = h('div', 'seg');
  [['code', L('凭开通码', 'With code')], ['open', L('开放注册', 'Open')]].forEach(function (o) {
    var b = h('button', '', o[1]);
    b.setAttribute('aria-selected', (liveRegistrationMode === 'code' || (!liveRegistrationMode && o[0] === 'code')) ? 'true' : 'false');
    b.addEventListener('click', function () {
      post('platform/registration-mode', { mode: o[0] }, function (j) {
        if (j && j.ok) { liveRegistrationMode = j.registration; setStatus(L('注册方式已保存', 'Registration mode saved')); renderPlatformAdmin(body); }
        else setStatus(L('保存失败：', 'Could not save: ') + accountError(j), 'error');
      });
    });
    modeSeg.appendChild(b);
  });
  cMode.appendChild(settingRow(L('开通码要求', 'Activation code'), L('默认凭开通码注册。', 'Code registration is the default.'), modeSeg));
  sMode.appendChild(cMode); body.appendChild(sMode);

  // Codes: generate one or a batch, then list with status and usage.
  var sCodes = settingsSection(L('开通码', 'Activation codes'), L('生成开通码发给新成员；码开通后绑定到该成员的工作区。', 'Mint codes to hand out; a code binds to the member\'s workspace on redemption.'));
  var cCodes = h('div', 'card'); cCodes.style.padding = '0 16px';
  var fName = textField(L('套餐名', 'Plan name'), 'plnName'); fName.querySelector('input').value = '团队';
  var fSeats = numField(L('席位（0 不限）', 'Seats (0 = unlimited)'), 'plnSeats', 5);
  var fNodes = numField(L('节点（0 不限）', 'Nodes (0 = unlimited)'), 'plnNodes', 2);
  var fDays = numField(L('有效期天数（0 不过期）', 'Days (0 = never)'), 'plnDays', 30);
  var fNote = textField(L('备注', 'Note'), 'plnNote');
  var fCount = numField(L('批量数量', 'Batch count'), 'plnCount', 1, 1);
  cCodes.appendChild(formRow([fName, fSeats, fNodes, fDays, fNote, fCount], L('生成', 'Generate'),
    L('席位、节点为上限；有效期从开通时算起。批量一次最多 50 个。', 'Seats and nodes are limits; validity starts at redemption. Up to 50 per batch.'),
    function (done, btn) {
      var seats = Math.max(0, parseInt(fSeats.querySelector('input').value, 10) || 0);
      var nodes = Math.max(0, parseInt(fNodes.querySelector('input').value, 10) || 0);
      var days = Math.max(0, parseInt(fDays.querySelector('input').value, 10) || 0);
      var count = parseInt(fCount.querySelector('input').value, 10) || 1;
      if (count < 1 || count > 50) { done(L('批量数量在 1 到 50 之间', 'Batch count must be between 1 and 50')); return; }
      var payload = { name: fName.querySelector('input').value.trim(), seats: seats, nodes: nodes,
        days: days, note: fNote.querySelector('input').value.trim() };
      btn.disabled = true;
      var route = count > 1 ? 'platform/codes/batch' : 'platform/codes';
      if (count > 1) payload.count = count;
      post(route, payload, function (j) {
        btn.disabled = false;
        if (!j.ok) { done(accountError(j)); return; }
        setStatus(count > 1 ? L('已生成 ' + count + ' 个开通码', 'Generated ' + count + ' codes') : L('已生成开通码', 'Code generated'));
        loadCodes(cCodes);
      });
    }));
  var codeList = h('div', 'platform-codes'); cCodes.appendChild(codeList);
  sCodes.appendChild(cCodes); body.appendChild(sCodes);
  loadCodes(cCodes);

  // Workspaces: every workspace with its plan and current usage; the admin
  // can adjust limits and extend the expiry here.
  var sWs = settingsSection(L('工作区套餐', 'Workspace plans'), L('调整成员席位、节点上限，或顺延到期时间；延期后立即恢复可用。', 'Adjust seat and node limits, or extend the expiry; an extension restores the workspace at once.'));
  var cWs = h('div', 'card'); cWs.style.padding = '0 16px';
  var wsList = h('div', 'platform-workspaces'); cWs.appendChild(wsList);
  sWs.appendChild(cWs); body.appendChild(sWs);
  loadWorkspaces(wsList);
}
function loadCodes(card) {
  var box = card.querySelector('.platform-codes'); if (!box) return;
  box.textContent = '';
  apiPost('/api/platform/codes/list').then(function (j) {
    if (!j.ok) { box.appendChild(settingRow(L('读取开通码失败', 'Could not read codes'), accountError(j), null)); return; }
    var codes = j.codes || [];
    if (!codes.length) { box.appendChild(settingRow(L('还没有开通码', 'No codes yet'), null, null)); return; }
    codes.forEach(function (c) {
      var right = h('span'); right.style.cssText = 'display:inline-flex;gap:8px;align-items:center';
      var copy = h('button', 'sm', L('复制', 'Copy'));
      copy.addEventListener('click', function () {
        if (navigator.clipboard && navigator.clipboard.writeText) {
          navigator.clipboard.writeText(c.code).then(function () { setStatus(L('已复制开通码', 'Code copied')); }).catch(function () { setStatus(c.code); });
        } else { setStatus(c.code); }
      });
      var state;
      if (c.status === 'revoked') state = pill('offline', L('已作废', 'Revoked'));
      else if (c.status === 'used') state = pill('idle', L('已开通', 'Redeemed'));
      else state = pill('idle', L('未使用', 'Open'));
      var desc = planSummary(c.plan);
      if (c.status === 'used') desc += ' · ' + L('开通给 ', 'by ') + (c.usedBy || '') + (c.workspace ? ' / ' + c.workspace : '');
      if (c.note) desc += ' · ' + c.note;
      if (c.status === 'unused') {
        var revoke = h('button', 'sm', L('作废', 'Revoke')); revoke.style.color = 'var(--danger)';
        revoke.addEventListener('click', function () {
          if (!window.confirm(L('作废开通码 ' + c.code + '？', 'Revoke code ' + c.code + '?'))) return;
          post('platform/codes/revoke', { code: c.code }, function (r) {
            if (!r.ok) { setStatus(accountError(r), 'error'); return; }
            setStatus(L('开通码已作废', 'Code revoked')); loadCodes(card);
          });
        });
        right.appendChild(revoke);
      }
      right.appendChild(state); right.appendChild(copy);
      box.appendChild(settingRow(tag(c.code, true), desc, right));
    });
  }).catch(function (e) { box.appendChild(settingRow(L('读取开通码失败：', 'Could not read codes: ') + errorReason(e.message), null, null)); });
}
function loadWorkspaces(box) {
  box.textContent = '';
  apiPost('/api/platform/workspaces').then(function (j) {
    if (!j.ok) { box.appendChild(settingRow(L('读取工作区失败', 'Could not read workspaces'), accountError(j), null)); return; }
    var rows = j.workspaces || [];
    if (!rows.length) { box.appendChild(settingRow(L('还没有工作区', 'No workspaces yet'), null, null)); return; }
    rows.forEach(function (ws) {
      var plan = ws.plan || {};
      var right = h('span'); right.style.cssText = 'display:inline-flex;gap:8px;align-items:center';
      var adjust = h('button', 'sm', L('调整套餐', 'Adjust'));
      adjust.addEventListener('click', function () { openPlanAdjust(ws); });
      right.appendChild(adjust);
      var desc = (ws.ownerName || ws.owner || '') + ' · ' + planSummary(plan);
      if (plan.expired) { var ex = pill('failed', L('已到期', 'Expired')); right.appendChild(ex); }
      box.appendChild(settingRow(ws.name, desc, right));
    });
  }).catch(function (e) { box.appendChild(settingRow(L('读取工作区失败：', 'Could not read workspaces: ') + errorReason(e.message), null, null)); });
}
// Sheet to adjust one workspace's plan: limits and an optional extension.
function openPlanAdjust(ws) {
  var plan = ws.plan || {};
  var body = h('div');
  var fName = textField(L('套餐名（可留空保留）', 'Plan name (blank to keep)'), 'adjName');
  fName.querySelector('input').value = plan.name || '';
  var fSeats = numField(L('席位（0 不限）', 'Seats (0 = unlimited)'), 'adjSeats', plan.seats || 0);
  var fNodes = numField(L('节点（0 不限）', 'Nodes (0 = unlimited)'), 'adjNodes', plan.nodes || 0);
  var fDays = numField(L('顺延天数', 'Extend days'), 'adjDays', 0);
  body.appendChild(fName); body.appendChild(fSeats); body.appendChild(fNodes); body.appendChild(fDays);
  var msg = h('div'); msg.style.color = 'var(--error)'; msg.style.fontSize = '13px'; body.appendChild(msg);
  openSheet({ title: L('调整套餐 · ', 'Adjust plan · ') + ws.name, body: body, actions: [
    { label: L('取消', 'Cancel'), fn: function () {} },
    { label: L('保存', 'Save'), primary: true, fn: function () {
      var payload = { id: ws.id, name: fName.querySelector('input').value.trim(),
        seats: Math.max(0, parseInt(fSeats.querySelector('input').value, 10) || 0),
        nodes: Math.max(0, parseInt(fNodes.querySelector('input').value, 10) || 0),
        extendDays: Math.max(0, parseInt(fDays.querySelector('input').value, 10) || 0) };
      post('platform/workspaces/plan', payload, function (j) {
        if (j && j.ok) { setStatus(L('套餐已保存', 'Plan saved')); renderSettings(); }
        else { msg.textContent = accountError(j); }
      });
    } }
  ]});
}
function renderAccounts(card) {
  var fill = function (acc, claimed) {
    me = acc || me;
    if (me) renderWorkspaceButton();
    var who = h('span'); who.style.cssText = 'display:inline-flex;align-items:center;gap:8px';
    who.appendChild(h('span', 'pill idle', me.role === 'admin' ? L('管理员', 'admin') : L('成员', 'member')));
    who.appendChild(h('span', 'mono', me.id));
    card.appendChild(settingRow(L('当前账户', 'Signed in'), me.name, who));
    if (!claimed) {
      // The owner names the installation and sets the first password; the
      // data already on this machine becomes the owner's.
      var n = textField(L('你的名字', 'Your name'), 'claimName');
      var pw = passwordField(L('密码（至少 8 个字符）', 'Password (8 characters at least)'), 'claimPw');
      card.appendChild(formRow([n, pw], L('设为管理员', 'Claim as owner'), L('还没有管理员。设好后，别的设备要用账户登录才能进来。', 'No owner yet. Once set, other devices sign in with an account.'), function (done, btn) {
        if (pw.querySelector('input').value.length < 8) { done(L('密码至少 8 个字符', 'The password needs 8 characters at least')); return; }
        btn.disabled = true;
        post('account/claim', { name: n.querySelector('input').value, password: pw.querySelector('input').value }, function (j) {
          btn.disabled = false;
          if (!j.ok) { done(accountError(j)); return; }
          setStatus(L('已是这台安装的管理员', 'You now own this installation')); renderSettings();
        });
      }));
      return;
    }
    // Changing one's own password asks for the current one.
    var old = passwordField(L('当前密码', 'Current password'), 'oldPw');
    var np = passwordField(L('新密码', 'New password'), 'newPw');
    card.appendChild(formRow([old, np], L('修改密码', 'Change password'), L('改完后其他设备需要重新登录。', 'Other devices sign in again afterwards.'), function (done, btn) {
      if (np.querySelector('input').value.length < 8) { done(L('密码至少 8 个字符', 'The password needs 8 characters at least')); return; }
      btn.disabled = true;
      post('account/password', { oldPassword: old.querySelector('input').value, newPassword: np.querySelector('input').value }, function (j) {
        btn.disabled = false;
        if (!j.ok) { done(accountError(j)); return; }
        old.querySelector('input').value = ''; np.querySelector('input').value = ''; setStatus(L('密码已改好', 'Password changed'));
      });
    }));
    if (!inWebView) {
      var out = h('button', 'sm', L('退出登录', 'Sign out')); out.style.color = 'var(--danger)';
      out.addEventListener('click', function () { post('account/logout', {}, function () { location.reload(); }); });
      card.appendChild(settingRow(L('这台设备', 'This device'), L('退出后要重新登录。', 'You sign in again to come back.'), out));
    }
  };
  if (!live) { fill(fallbackMe, true); return; }
  var loading = h('div', 'setting', L('读取中…', 'Loading…')); card.appendChild(loading);
  apiPost('/api/account/me').then(function (j) {
    loading.remove();
    if (!j.ok) { requireLogin('login'); return; }
    fill(j.account, !!j.claimed);
  }).catch(function (e) { loading.remove(); setStatus(L('账户信息读不到：', 'Could not read the account: ') + (e && errorReason(e.message) ? errorReason(e.message) : e)); });
}
// The sign-in sheet: shown over the page until the session is back.
// mode: 'login' (name + password) or 'redeem' (register a new account).
function requireLogin(mode) {
  var existing = $('login');
  if (existing) existing.remove();
  var o = h('div', 'login'); o.id = 'login';
  var card = h('div', 'login-card');
  var title = h('h2', null, '');
  var sub = h('p', 'sub', '');
  var fields = h('div');
  var err = h('div', 'login-error');
  var action = h('button', 'primary', '');
  var link = h('button', 'quiet sm', '');
  link.style.marginTop = '8px';
  card.appendChild(title); card.appendChild(sub); card.appendChild(fields);
  card.appendChild(err); card.appendChild(action); card.appendChild(link);
  o.appendChild(card); document.body.appendChild(o);

  function field(type, labelText, id, autocomplete) {
    var f = h('div', 'field'); var lab = h('label', null, labelText); lab.setAttribute('for', id);
    var i = document.createElement('input'); i.type = type; i.id = id; i.autocomplete = autocomplete || '';
    f.appendChild(lab); f.appendChild(i); return f;
  }
  function answer(url, body, btn, onOk, onFail) {
    btn.disabled = true; err.textContent = '';
    rawFetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
      .then(function (r) { return r.json(); }).then(function (j) {
        btn.disabled = false;
        if (j.ok) onOk(j); else if (onFail) onFail(j); else err.textContent = accountError(j);
      }).catch(function () { btn.disabled = false; err.textContent = L('连不上服务器', 'The server did not answer'); });
  }

  var views = {
    login: function () {
      title.textContent = L('登录', 'Sign in');
      sub.textContent = L('这台 Troupe 有账户了，用你的名字和密码登录。', 'This Troupe has accounts. Sign in with your name and password.');
      var n = field('text', L('名字', 'Name'), 'loginName');
      var pw = field('password', L('密码', 'Password'), 'loginPw', 'current-password');
      fields.textContent = ''; fields.appendChild(n); fields.appendChild(pw);
      action.textContent = L('登录', 'Sign in');
      link.textContent = liveRegistrationMode === 'open'
        ? L('注册新账号', 'Create an account')
        : L('有开通码？注册账号', 'Have a code? Create an account');
      link.onclick = function () { views.redeem(); };
      action.onclick = function () {
        answer('/api/account/login', { name: n.querySelector('input').value, password: pw.querySelector('input').value }, action,
          function () { location.reload(); });
      };
    },
    redeem: function () {
      title.textContent = L('注册账号', 'Create an account');
      sub.textContent = liveRegistrationMode === 'open'
        ? L('填写名字和密码注册；开放注册不需要开通码。', 'Fill in a name and password; open registration needs no code.')
        : L('凭开通码注册；注册后进入你自己的工作区。', 'Register with a code; you get your own workspace.');
      var c = field('text', L('开通码', 'Activation code'), 'redeemCode');
      if (liveRegistrationMode === 'open') c.style.display = 'none';
      var n = field('text', L('名字', 'Name'), 'redeemName');
      var pw = field('password', L('密码（至少 8 个字符）', 'Password (8 characters at least)'), 'redeemPw', 'new-password');
      fields.textContent = ''; fields.appendChild(c); fields.appendChild(n); fields.appendChild(pw);
      action.textContent = L('注册', 'Register');
      link.textContent = L('返回登录', 'Back to sign in');
      link.onclick = function () { views.login(); };
      action.onclick = function () {
        answer('/api/account/register',
          { code: c.querySelector('input').value.trim(), name: n.querySelector('input').value, password: pw.querySelector('input').value },
          action, function () { location.reload(); });
      };
    }
  };
  (views[mode] || views.login)();
}

// ---- boot --------------------------------------------------------------------------------
// The WebView's own menu (back, reload, print, inspect) is a browser's, not
// this app's: it is replaced. Text fields keep the system menu, whose paste
// is needed there.
document.addEventListener('contextmenu', function (e) {
  var t = e.target;
  var editable = t && t.closest && t.closest('input, textarea, [contenteditable="true"]');
  if (!editable) e.preventDefault();
});
(function boot() {
  var q = null;
  try { q = new URLSearchParams(location.search); } catch (e) {}
  if (q && q.get('tab')) settingsTab = q.get('tab');
  // The desktop window marks its page once; the flag stays for this origin.
  if (q && q.get('client') === '1') { try { localStorage.setItem('troupeClient', '1'); } catch (e) {} }
  if (q && q.get('lang') === 'en') lang = 'en';
  if (q && (q.get('theme') === 'light' || q.get('theme') === 'dark')) {
    document.documentElement.setAttribute('data-theme', q.get('theme'));
    syncThemeIcons();
  }
  if (q && q.get('chat')) current.chat = q.get('chat');
  var app = q && q.get('app');
  if (app === 'new') appDraft = true; else if (app && appById(app)) current.app = app;
  if (q && q.get('history') === '1') appHistoryOpen = true;
  var demo = q && q.get('demo');
  try {
    if (demo === 'working') { convState[current.chat] = 'working'; convById(current.chat).state = 'working'; threads[current.chat].push({ type: 'tool', cmd: 'troupe run --conversation ' + current.chat, state: 'running', ms: '' }); }
    if (demo === 'offline') { $('offline').hidden = false; convState[current.chat] = 'offline'; }
    if (demo === 'error') current.chat = 'build';
  } catch (e) { console.error('boot: demo fixture failed', e); }
  try { applyLang(); } catch (e) { console.error('boot: applyLang failed', e); }
  // The desktop window opens the page with the session it saved for this
  // server: adopt it into the cookie, then load the page without it.
  if (q && q.get('session')) {
    var handoff = q.get('session'); q.delete('session');
    var rest = q.toString();
    rawFetch('/api/account/adopt', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ token: handoff }) })
      .then(function (r) { return r.json(); }).then(function () { location.replace(location.pathname + (rest ? '?' + rest : '')); })
      .catch(function () { location.replace(location.pathname + (rest ? '?' + rest : '')); });
    return;
  }
  try { show((q && q.get('view')) || 'chat', { chat: current.chat }); } catch (e) { console.error('boot: show failed', e); }
  // The roster comes from the Core before anything is edited: the
  // fixture agents never stand in for the owner's own.
  try { if (live) refreshAgents(function () { if (current.view === 'chat') renderThread(); }); }
  catch (e) { console.error('boot: refreshAgents failed', e); }
  // Workspace list and current workspace for the sidebar switcher and the
  // workspace settings tab; fixtures stand in when the Core is offline.
  try { refreshWorkspace(function () { if (current.view === 'settings') renderSettings(); }); }
  catch (e) { console.error('boot: refreshWorkspace failed', e); }
  // Phone: without an explicit page the sidebar is the landing screen.
  try { if (current.narrow && !(q && (q.get('view') || q.get('chat')))) { current.open = false; syncLayout(); } }
  catch (e) { console.error('boot: layout failed', e); }
  try {
    if (q && q.get('panel') === '1') { var art = threads[current.chat].filter(function (i) { return i.type === 'artifact'; })[0]; if (art) openDetail(art.name); }
    if (q && q.get('lang') === 'en' && $('input').getAttribute('data-en-placeholder')) $('input').placeholder = $('input').getAttribute('data-en-placeholder');
  } catch (e) { console.error('boot: panel/lang failed', e); }
  // Layout probe for review: lists what is wider than the viewport.
  if (q && q.get('probe') === '1') setTimeout(function () {
    var vw = document.documentElement.clientWidth, wide = [];
    document.querySelectorAll('body *').forEach(function (el) {
      var r = el.getBoundingClientRect();
      if (r.width > 0 && r.right > vw + 1) wide.push(el.tagName.toLowerCase() + (el.id ? '#' + el.id : '') + (el.className && typeof el.className === 'string' ? '.' + el.className.split(' ').join('.') : '') + ' w=' + Math.round(r.width) + ' r=' + Math.round(r.right));
    });
    console.log('viewport=' + vw + ' scrollW=' + document.documentElement.scrollWidth + ' | ' + wide.slice(0, 8).join(' | '));
  }, 800);
})();
