// Self-contained site-styled error pages for browser navigations.

function esc(value) {
  return String(value ?? '').replace(/[&<>"']/g, (c) => ({
    '&': '&amp;',
    '<': '&lt;',
    '>': '&gt;',
    '"': '&quot;',
    "'": '&#39;',
  }[c]));
}

export function renderErrorPage({ status = 500, code = 'ERROR', title = '出了点问题', message = '', detail = '', path = '/', base = '/' }) {
  const safeBase = esc(base || '/');
  const statusText = esc(String(status));
  const codeText = esc(String(code));
  const titleText = esc(title);
  const messageText = esc(message);
  const detailHtml = detail ? `<pre class="detail">${esc(detail)}</pre>` : '';
  const pathText = esc(path || '/');
  return `<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="theme-color" content="#f4efe4">
<title>${codeText} · ${titleText} · MiniOS Social</title>
<style>
  :root {
    --paper: #f4efe4;
    --paper-2: #fffaf0;
    --ink: #172033;
    --ink-2: #2e3955;
    --muted: #69738a;
    --blue: #2657ff;
    --coral: #ff5a36;
    --sun: #ffd166;
    --mint: #9fe3c2;
    --font-display: "Georgia", "Palatino Linotype", "Songti SC", "STSong", serif;
    --font-body: "Trebuchet MS", "Avenir Next", "PingFang SC", "Microsoft YaHei", sans-serif;
    --font-mono: "Cascadia Mono", "SFMono-Regular", "Consolas", "PingFang SC", monospace;
  }
  * { box-sizing: border-box; }
  html, body { min-height: 100%; }
  body {
    margin: 0; color: var(--ink);
    background:
      radial-gradient(900px 520px at 88% -8%, rgba(255, 90, 54, 0.16), transparent 60%),
      radial-gradient(760px 480px at -8% 18%, rgba(38, 87, 255, 0.13), transparent 60%),
      var(--paper);
    font-family: var(--font-body); font-size: 15px; line-height: 1.55;
    overflow-x: hidden;
  }
  .grid {
    position: fixed; inset: 0; pointer-events: none;
    background-image:
      linear-gradient(rgba(23, 32, 51, 0.055) 1px, transparent 1px),
      linear-gradient(90deg, rgba(23, 32, 51, 0.055) 1px, transparent 1px);
    background-size: 32px 32px;
    -webkit-mask-image: linear-gradient(to bottom, black, transparent 90%);
    mask-image: linear-gradient(to bottom, black, transparent 90%);
  }
  .shape {
    position: fixed; z-index: 0; pointer-events: none;
    border: 2px solid var(--ink); opacity: 0.75;
  }
  .shape.a {
    width: 250px; height: 250px; border-radius: 50%;
    right: -120px; top: 70px;
    background: repeating-linear-gradient(45deg, transparent 0 8px, rgba(23, 32, 51, 0.09) 8px 10px);
  }
  .shape.b {
    width: 150px; height: 150px; left: -70px; bottom: 50px;
    background: var(--sun); transform: rotate(14deg); box-shadow: 8px 8px 0 var(--ink);
  }
  .shell {
    position: relative; z-index: 2;
    width: min(920px, 100%); margin: 0 auto;
    padding: clamp(20px, 5vw, 64px) clamp(14px, 3vw, 28px);
  }
  .window {
    background: var(--paper-2); border: 2px solid var(--ink);
    border-radius: 18px; overflow: hidden;
    box-shadow: 10px 10px 0 var(--ink);
    animation: pop .26s cubic-bezier(.2, .85, .25, 1) both;
  }
  .bar {
    display: flex; align-items: center; gap: 10px;
    padding: 10px 13px; border-bottom: 2px solid var(--ink);
    background: var(--paper);
  }
  .dots { display: flex; gap: 5px; }
  .dots i { width: 11px; height: 11px; border-radius: 50%; border: 1.5px solid var(--ink); display: block; }
  .dots i:nth-child(1) { background: var(--coral); }
  .dots i:nth-child(2) { background: var(--sun); }
  .dots i:nth-child(3) { background: var(--mint); }
  .win-title {
    flex: 1; min-width: 0; font-family: var(--font-mono);
    font-size: 11px; font-weight: 700; letter-spacing: 0.06em; color: var(--ink-2);
  }
  .status {
    font-family: var(--font-mono); font-size: 10px; font-weight: 700;
    border: 1.5px solid var(--ink); padding: 2px 7px; border-radius: 999px; background: var(--sun);
  }
  .body { padding: clamp(18px, 4vw, 34px); }
  .art {
    display: flex; align-items: center; justify-content: space-between;
    gap: 18px; margin-bottom: 6px;
  }
  .code {
    font-family: var(--font-display); font-weight: 700;
    font-size: clamp(72px, 18vw, 150px); line-height: 0.9;
    letter-spacing: -0.06em; color: var(--ink);
    text-shadow: 6px 6px 0 var(--coral);
    overflow-wrap: anywhere;
  }
  .stamp {
    flex: 0 0 auto; width: 96px; height: 96px; border-radius: 50%;
    border: 2px solid var(--ink); background: var(--sun);
    box-shadow: 4px 4px 0 var(--ink); transform: rotate(7deg);
    display: flex; flex-direction: column; align-items: center; justify-content: center;
    font-family: var(--font-mono); font-size: 9px; line-height: 1.25;
    letter-spacing: 0.1em; text-align: center; font-weight: 700;
  }
  .kicker {
    font-family: var(--font-mono); font-size: 10px; font-weight: 700;
    letter-spacing: 0.14em; text-transform: uppercase; color: var(--muted);
    margin: 10px 0 6px;
  }
  h1 {
    margin: 0 0 8px; font-family: var(--font-display);
    font-size: clamp(28px, 5vw, 42px); line-height: 1.08; letter-spacing: -0.03em;
  }
  p { margin: 0 0 14px; color: var(--ink-2); max-width: 620px; }
  .detail {
    margin: 12px 0 0; padding: 10px 12px;
    background: var(--paper); border: 1.5px dashed rgba(23, 32, 51, 0.25);
    border-radius: 10px; color: var(--ink-2);
    font-family: var(--font-mono); font-size: 11px;
    white-space: pre-wrap; overflow-wrap: anywhere;
  }
  .actions { display: flex; gap: 10px; flex-wrap: wrap; margin-top: 18px; }
  .btn {
    display: inline-flex; align-items: center; justify-content: center;
    border: 2px solid var(--ink); border-radius: 11px;
    background: var(--paper-2); color: var(--ink);
    padding: 9px 15px; text-decoration: none;
    font-family: var(--font-mono); font-size: 12.5px; font-weight: 700;
    box-shadow: 3px 3px 0 var(--ink); cursor: pointer;
    transition: transform .12s ease, box-shadow .12s ease;
  }
  .btn:hover { transform: translate(-1.5px, -1.5px); box-shadow: 4.5px 4.5px 0 var(--ink); }
  .btn.primary { background: var(--coral); color: var(--ink); }
  .path {
    margin-top: 18px; padding-top: 10px; border-top: 2px dashed rgba(23, 32, 51, 0.18);
    font-family: var(--font-mono); font-size: 10px; color: var(--muted);
    overflow-wrap: anywhere;
  }
  .foot {
    display: flex; justify-content: space-between; gap: 10px; flex-wrap: wrap;
    margin-top: 22px; font-family: var(--font-mono); font-size: 10px;
    letter-spacing: 0.08em; color: var(--muted);
  }
  @keyframes pop { from { opacity: 0; transform: translateY(10px) scale(.97); } to { opacity: 1; transform: none; } }
  @media (max-width: 560px) {
    .stamp { width: 72px; height: 72px; font-size: 8px; }
    .code { text-shadow: 4px 4px 0 var(--coral); }
  }
  @media (prefers-reduced-motion: reduce) { * { animation-duration: .01ms !important; } }
</style>
</head>
<body>
  <div class="grid" aria-hidden="true"></div>
  <div class="shape a" aria-hidden="true"></div>
  <div class="shape b" aria-hidden="true"></div>
  <main class="shell">
    <section class="window" role="alert" aria-live="assertive">
      <div class="bar">
        <span class="dots" aria-hidden="true"><i></i><i></i><i></i></span>
        <span class="win-title">MINIOS_SOCIAL / ERROR.LOG</span>
        <span class="status">HTTP ${statusText}</span>
      </div>
      <div class="body">
        <div class="art">
          <div class="code">${codeText}</div>
          <div class="stamp">MINIOS<br>SOCIAL<br>FAULT</div>
        </div>
        <div class="kicker">ERROR / ${statusText} · MINIOS DISPATCH</div>
        <h1>${titleText}</h1>
        <p>${messageText}</p>
        ${detailHtml}
        <div class="actions">
          <a class="btn primary" href="${safeBase}">返回首页</a>
          <button class="btn" type="button" onclick="location.reload()">重新加载</button>
        </div>
        <div class="path">REQUEST: ${pathText}</div>
      </div>
    </section>
    <div class="foot">
      <span>MINIOS SOCIAL / DISPATCH</span>
      <span>CLOUDFLARE WORKER + D1</span>
      <span>MARKDOWN READY</span>
    </div>
  </main>
</body>
</html>`;
}
