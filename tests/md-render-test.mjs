'use strict';

// Regression contract for the agent-reply markdown renderer (public/md.js).
// Run under Node: `node tests/md-render-test.mjs`. Exits non-zero on failure.
import { createRequire } from 'module';
const require = createRequire(import.meta.url);
const { mdToHtml } = require('../public/md.js');

const sample = [
  '# 依赖周报',
  '',
  '下面是本周的 **三个** 依赖，详见下表，行内代码 `npm install` 与 *斜体*。',
  '',
  '| 名称 | 分工 | 引擎 |',
  '| :--- | :-: | ---: |',
  '| **Writer** | 写文档 | `Claude Code` |',
  '| Scout | 查依赖 | [Codex](/docs/codex) |',
  '| Reviewer | 跑测试 | Antigravity CLI |',
  '| Ops | 盯发布 | Doubao CLI |',
  '',
  '- 一级条目一',
  '- 一级条目二',
  '  - 嵌套条目 A',
  '  - 嵌套条目 B',
  '1. 有序一',
  '2. 有序二',
  '',
  '- [x] 已完成事项',
  '- [ ] 待办事项',
  '',
  '> 这是一段引用。',
  '',
  '```bash',
  'echo "hello"',
  '```',
  '',
  '---',
  '',
  '链接：[官网](https://example.com)、[相对路径](/docs)、[邮件](mailto:a@b.c)。',
  '',
  '[evil](//evil.com)',
  '',
  '<script>alert(\'xss\')</script>',
  '[x](javascript:alert(1))'
].join('\n');

const html = mdToHtml(sample);

const checks = [
  // Tables: structure, header cells, alignment.
  ['table element', html.includes('<table>')],
  ['thead', html.includes('<thead>')],
  ['tbody', html.includes('<tbody>')],
  ['header cell 名称', html.includes('<th') && html.includes('名称')],
  ['header cell 分工', html.includes('分工')],
  ['header cell 引擎', html.includes('引擎')],
  ['center alignment', html.includes('text-align:center')],
  ['right alignment', html.includes('text-align:right')],
  ['body row Writer', html.includes('<td') && html.includes('Writer')],
  ['bold inside cell', html.includes('<strong>Writer</strong>')],
  ['code inside cell', html.includes('<code>Claude Code</code>')],
  ['link inside cell', html.includes('href="/docs/codex"')],
  // Lists: unordered, ordered, nested, task list.
  ['unordered list', html.includes('<ul>')],
  ['ordered list', html.includes('<ol>')],
  ['nested list', (html.match(/<ul>/g) || []).length >= 2],
  ['task item done', html.includes('<li class="task">') && html.includes('checked')],
  ['task item open', html.includes('type="checkbox" disabled')],
  // Blocks.
  ['heading', html.includes('<h3>')],
  ['blockquote', html.includes('<blockquote>')],
  ['fenced code with language', html.includes('<pre><code class="lang-bash">')],
  ['hr', html.includes('<hr>')],
  // Inline formatting.
  ['inline code', html.includes('<code>npm install</code>')],
  ['strong', html.includes('<strong>三个</strong>')],
  ['em', html.includes('<em>斜体</em>')],
  ['https link', html.includes('<a href="https://example.com" target="_blank" rel="noopener noreferrer">官网</a>')],
  ['relative link', html.includes('href="/docs"')],
  ['mailto link', html.includes('href="mailto:a@b.c"')],
  // Safety.
  ['no raw script tag', !html.includes('<script')],
  ['no javascript: url', !html.includes('javascript:')],
  ['protocol-relative url neutralised', !html.includes('href="//evil.com"')],
  ['noopener present', html.includes('noopener')],
  ['noreferrer present', html.includes('noreferrer')],
  ['raw HTML escaped', html.includes('&lt;script&gt;')]
];

let failed = 0;
for (const [name, ok] of checks) {
  if (ok) { console.log('PASS ' + name); }
  else { failed++; console.log('FAIL ' + name); }
}

if (failed) {
  console.error('\n' + failed + ' check(s) failed. Rendered HTML:\n' + html);
  process.exit(1);
}
console.log('\nAll ' + checks.length + ' markdown renderer checks passed.');
