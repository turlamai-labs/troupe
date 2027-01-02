'use strict';

// GFM-flavoured Markdown -> sanitized HTML for agent replies (used by
// public/app.js). Every text node is HTML-escaped before inline formatting,
// so raw HTML in a reply renders as literal text. Link hrefs are restricted
// to http/https, mailto and relative/anchor URLs; anything else is
// neutralised to plain text. The output contains no unescaped reply text, so
// it is safe to assign through innerHTML.

function mdEsc(s) {
  return String(s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

// Allow http(s), mailto, root-relative, relative and in-page anchor links.
// Protocol-relative //host URLs are treated as unsafe. Returns the URL, or
// null when the scheme must be neutralised.
function mdSafeHref(url) {
  var u = String(url || '');
  if (/^(https?:|mailto:)/i.test(u)) return u;
  if (/^(\/[^/]|\.\/|\.\.\/|#)/.test(u)) return u;
  return null;
}

// Inline formatting: code, links, bold, italic. Plain segments are escaped;
// code/strong/em text and link labels are escaped too.
function mdInline(src) {
  var re = /(`[^`\n]+`|\[[^\]\n]*\]\([^)\s]+\)|\*\*[^*\n]+\*\*|\*[^*\n]+\*)/g;
  var out = '', last = 0, m;
  while ((m = re.exec(src))) {
    if (m.index > last) out += mdEsc(src.slice(last, m.index));
    var t = m[0];
    if (t.charAt(0) === '`') {
      out += '<code>' + mdEsc(t.slice(1, -1)) + '</code>';
    } else if (t.charAt(0) === '[') {
      var lm = /^\[([^\]]*)\]\(([^)\s]+)\)$/.exec(t);
      var href = mdSafeHref(lm[2]);
      if (href) {
        out += '<a href="' + mdEsc(href) + '" target="_blank" rel="noopener noreferrer">' + mdEsc(lm[1]) + '</a>';
      } else {
        out += mdEsc(lm[1]);
      }
    } else if (t.slice(0, 2) === '**') {
      out += '<strong>' + mdEsc(t.slice(2, -2)) + '</strong>';
    } else {
      out += '<em>' + mdEsc(t.slice(1, -1)) + '</em>';
    }
    last = m.index + t.length;
  }
  if (last < src.length) out += mdEsc(src.slice(last));
  return out;
}

function mdTableCells(line) {
  var trimmed = line.trim().replace(/^\|/, '').replace(/\|$/, '');
  return trimmed.split('|').map(function (c) { return c.trim(); });
}

function mdAlign(sep) {
  var s = sep.trim();
  var left = s.charAt(0) === ':';
  var right = s.charAt(s.length - 1) === ':';
  if (left && right) return 'center';
  if (right) return 'right';
  return 'left';
}

function mdIsSep(line) {
  return /^\s*\|?\s*:?-{1,}:?\s*(\|\s*:?-{1,}:?\s*)+\|?\s*$/.test(line);
}

function mdAlignAttr(a) {
  return (a === 'center' || a === 'right') ? ' style="text-align:' + a + '"' : '';
}

// Collect a list block (ordered, unordered, nested, task list) and build a
// tree by indentation, then emit nested <ul>/<ol>.
function mdListBlock(lines, start) {
  var items = [];
  var i = start;
  while (i < lines.length) {
    var item = /^(\s*)([-*+]|\d+[.)])\s+(.*)$/.exec(lines[i]);
    if (item) {
      items.push({
        indent: item[1].length,
        ordered: /\d/.test(item[2].charAt(0)),
        text: item[3],
        extra: []
      });
      i++;
      continue;
    }
    // Indented continuation line under the last item; a blank line ends the
    // list, anything else at column zero breaks out to the paragraph above.
    if (items.length && /^\s+\S/.test(lines[i]) && lines[i].trim()) {
      items[items.length - 1].extra.push(lines[i].trim());
      i++;
      continue;
    }
    break;
  }

  var root = { children: [], indent: -1 };
  var stack = [root];
  items.forEach(function (it) {
    while (stack.length > 1 && stack[stack.length - 1].indent >= it.indent) stack.pop();
    var node = { item: it, children: [], indent: it.indent };
    stack[stack.length - 1].children.push(node);
    stack.push(node);
  });

  function renderList(items, ordered) {
    var tag = ordered ? 'ol' : 'ul';
    var html = '<' + tag + '>';
    items.forEach(function (n) {
      var it = n.item;
      var task = /^\[[ xX]\]\s+/.exec(it.text);
      var cls = '', checkbox = '', text = it.text;
      if (task) {
        cls = ' class="task"';
        var checked = /^\[[xX]\]/.test(it.text) ? ' checked' : '';
        checkbox = '<input type="checkbox" disabled' + checked + '> ';
        text = text.slice(task[0].length);
      }
      if (it.extra.length) text = text + ' ' + it.extra.join(' ');
      html += '<li' + cls + '>' + checkbox + mdInline(text);
      if (n.children.length) html += renderNodes(n.children);
      html += '</li>';
    });
    return html + '</' + tag + '>';
  }

  // Group consecutive siblings that share the marker type, so an unordered
  // run followed by an ordered run emits two separate lists.
  function renderNodes(nodes) {
    var html = '', current = null, group = [];
    function flush() {
      if (!group.length) return;
      html += renderList(group, current);
      group = [];
    }
    nodes.forEach(function (n) {
      var o = n.item.ordered;
      if (current === null) current = o;
      if (o !== current) { flush(); current = o; }
      group.push(n);
    });
    flush();
    return html;
  }

  return { html: renderNodes(root.children), i: i };
}

function mdToHtml(text) {
  var lines = String(text || '').replace(/\r\n?/g, '\n').split('\n');
  var out = '', i = 0;
  while (i < lines.length) {
    var line = lines[i];

    // Fenced code block; keep the existing language label on the code tag.
    var fence = /^```(\w*)\s*$/.exec(line);
    if (fence) {
      var code = [];
      i++;
      while (i < lines.length && !/^```\s*$/.test(lines[i])) { code.push(lines[i]); i++; }
      i++;
      out += '<pre><code' + (fence[1] ? ' class="lang-' + mdEsc(fence[1]) + '"' : '') + '>' + mdEsc(code.join('\n')) + '</code></pre>';
      continue;
    }

    var head = /^(#{1,4})\s+(.*)$/.exec(line);
    if (head) {
      var level = Math.min(4, head[1].length + 2);
      out += '<h' + level + '>' + mdInline(head[2]) + '</h' + level + '>';
      i++;
      continue;
    }

    if (/^\s*(-{3,}|\*{3,}|_{3,})\s*$/.test(line)) { out += '<hr>'; i++; continue; }

    // Table: a row of cells followed by an alignment separator row.
    if (line.indexOf('|') >= 0 && i + 1 < lines.length && mdIsSep(lines[i + 1])) {
      var headers = mdTableCells(line);
      var seps = mdTableCells(lines[i + 1]).map(mdAlign);
      i += 2;
      var rows = [];
      while (i < lines.length && lines[i].trim() && lines[i].indexOf('|') >= 0) { rows.push(mdTableCells(lines[i])); i++; }
      out += '<div class="md-table-wrap"><table><thead><tr>';
      headers.forEach(function (h, c) {
        out += '<th' + mdAlignAttr(seps[c]) + '>' + mdInline(h) + '</th>';
      });
      out += '</tr></thead><tbody>';
      rows.forEach(function (r) {
        out += '<tr>';
        r.forEach(function (cell, c) {
          out += '<td' + mdAlignAttr(seps[c]) + '>' + mdInline(cell) + '</td>';
        });
        out += '</tr>';
      });
      out += '</tbody></table></div>';
      continue;
    }

    if (/^>\s?/.test(line)) {
      var q = [];
      while (i < lines.length && /^>/.test(lines[i])) { q.push(lines[i].replace(/^>\s?/, '')); i++; }
      out += '<blockquote><p>' + mdInline(q.join(' ')) + '</p></blockquote>';
      continue;
    }

    if (/^\s*([-*+]|\d+[.)])\s+/.test(line)) {
      var lb = mdListBlock(lines, i);
      out += lb.html;
      i = lb.i;
      continue;
    }

    if (!line.trim()) { i++; continue; }

    var para = [];
    while (i < lines.length && lines[i].trim() &&
      !/^(#{1,4}\s|```|>|\s*([-*+]|\d+[.)])\s)/.test(lines[i]) &&
      !(lines[i].indexOf('|') >= 0 && i + 1 < lines.length && mdIsSep(lines[i + 1]))) {
      para.push(lines[i]);
      i++;
    }
    out += '<p>' + mdInline(para.join(' ')) + '</p>';
  }
  return out;
}

if (typeof module !== 'undefined' && module.exports) {
  module.exports = { mdToHtml: mdToHtml, mdEsc: mdEsc };
} else if (typeof window !== 'undefined') {
  window.md = { mdToHtml: mdToHtml };
} else if (typeof globalThis !== 'undefined') {
  globalThis.md = { mdToHtml: mdToHtml };
}
