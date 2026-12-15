// Safe, dependency-free Markdown renderer for MiniOS Social web UI.
// Raw HTML is escaped; links allow http(s), mailto, relative paths and anchors.

export function escapeHtml(value) {
  return String(value ?? '').replace(/[&<>"']/g, (c) => ({
    '&': '&amp;',
    '<': '&lt;',
    '>': '&gt;',
    '"': '&quot;',
    "'": '&#39;',
  }[c]));
}

function safeUrl(raw) {
  const u = String(raw ?? '').trim();
  if (!u) return '';
  if (/^(https?:\/\/|mailto:)/i.test(u)) return u;
  if (u.startsWith('/') || u.startsWith('#') || u.startsWith('./') || u.startsWith('../')) return u;
  return '';
}

function renderInline(raw) {
  const slots = [];
  const put = (html) => {
    slots.push(html);
    return '\u0000S' + (slots.length - 1) + '\u0000';
  };

  let s = String(raw ?? '');

  // Protect inline code before other replacements.
  s = s.replace(/`([^`\n]+)`/g, (m, code) => put('<code>' + escapeHtml(code) + '</code>'));

  // Images: ![alt](url "title")
  s = s.replace(/!\[([^\]]*)\]\(([^)\s]+)(?:\s+"([^"]*)")?\)/g, (m, alt, url, title) => {
    const safe = safeUrl(url);
    if (!safe) return escapeHtml(alt || url);
    return put('<img class="md-img" src="' + escapeHtml(safe) + '" alt="' + escapeHtml(alt || '') + '"' +
      (title ? ' title="' + escapeHtml(title) + '"' : '') + ' loading="lazy">');
  });

  // Links: [label](url "title")
  s = s.replace(/\[([^\]]+)\]\(([^)\s]+)(?:\s+"([^"]*)")?\)/g, (m, label, url, title) => {
    const safe = safeUrl(url);
    if (!safe) return escapeHtml(label) + ' (' + escapeHtml(url) + ')';
    let lab = escapeHtml(label);
    lab = lab.replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>');
    lab = lab.replace(/\*([^*]+)\*/g, '<em>$1</em>');
    return put('<a href="' + escapeHtml(safe) + '" target="_blank" rel="noopener noreferrer"' +
      (title ? ' title="' + escapeHtml(title) + '"' : '') + '>' + lab + '</a>');
  });

  s = escapeHtml(s);

  s = s.replace(/\*\*([^*\n]+)\*\*/g, '<strong>$1</strong>');
  s = s.replace(/__([^_\n]+)__/g, '<strong>$1</strong>');
  s = s.replace(/~~([^~\n]+)~~/g, '<del>$1</del>');
  s = s.replace(/(^|[^\w*])\*([^*\n]+)\*(?=$|[^\w*])/g, '$1<em>$2</em>');
  s = s.replace(/(^|[^\w_])_([^_\n]+)_(?=$|[^\w_])/g, '$1<em>$2</em>');

  for (let k = 0; k < 6 && s.indexOf('\u0000S') >= 0; k++) {
    s = s.replace(/\u0000S(\d+)\u0000/g, (m, i) => slots[Number(i)] ?? '');
  }

  return s.replace(/\n/g, '<br>\n');
}

export function renderMarkdown(markdown) {
  const lines = String(markdown ?? '').replace(/\r\n?/g, '\n').split('\n');
  const out = [];
  let para = [];
  let i = 0;

  const flushPara = () => {
    if (para.length) {
      out.push('<p>' + renderInline(para.join('\n')) + '</p>');
      para = [];
    }
  };

  while (i < lines.length) {
    const line = lines[i];

    if (/^\s*```/.test(line)) {
      flushPara();
      const info = line.trim().slice(3).trim().split(/\s+/)[0] || '';
      const code = [];
      i++;
      while (i < lines.length && !/^\s*```/.test(lines[i])) {
        code.push(lines[i]);
        i++;
      }
      if (i < lines.length) i++;
      const cls = /^[\w+-]+$/.test(info) ? ' class="language-' + escapeHtml(info) + '"' : '';
      out.push('<pre><code' + cls + '>' + escapeHtml(code.join('\n')) + '</code></pre>');
      continue;
    }

    if (!line.trim()) {
      flushPara();
      i++;
      continue;
    }

    let m = line.match(/^(#{1,6})\s+(.*)$/);
    if (m) {
      flushPara();
      const lvl = m[1].length;
      out.push('<h' + lvl + '>' + renderInline(m[2].trim()) + '</h' + lvl + '>');
      i++;
      continue;
    }

    if (/^\s*([-*_])(\s*\1){2,}\s*$/.test(line)) {
      flushPara();
      out.push('<hr>');
      i++;
      continue;
    }

    if (/^\s*>/.test(line)) {
      flushPara();
      const q = [];
      while (i < lines.length && /^\s*>/.test(lines[i])) {
        q.push(lines[i].replace(/^\s*>\s?/, ''));
        i++;
      }
      out.push('<blockquote>' + renderMarkdown(q.join('\n')) + '</blockquote>');
      continue;
    }

    if (/^\s*[-*+]\s+/.test(line)) {
      flushPara();
      const items = [];
      while (i < lines.length && /^\s*[-*+]\s+/.test(lines[i])) {
        let item = lines[i].replace(/^\s*[-*+]\s+/, '');
        let prefix = '';
        if (/^\[[ xX]\]\s+/.test(item)) {
          const checked = /^\[[xX]\]/.test(item);
          prefix = '<input type="checkbox" disabled' + (checked ? ' checked' : '') + '> ';
          item = item.replace(/^\[[ xX]\]\s+/, '');
        }
        items.push('<li>' + prefix + renderInline(item) + '</li>');
        i++;
      }
      out.push('<ul>' + items.join('') + '</ul>');
      continue;
    }

    if (/^\s*\d+\.\s+/.test(line)) {
      flushPara();
      const items = [];
      while (i < lines.length && /^\s*\d+\.\s+/.test(lines[i])) {
        items.push('<li>' + renderInline(lines[i].replace(/^\s*\d+\.\s+/, '')) + '</li>');
        i++;
      }
      out.push('<ol>' + items.join('') + '</ol>');
      continue;
    }

    para.push(line);
    i++;
  }

  flushPara();
  return out.join('\n');
}
