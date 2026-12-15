import { renderMarkdown, escapeHtml as esc } from './markdown.js';

const SESSION_KEY = 'minios_chat_session_v1';
const API = (() => {
  const p = location.pathname;
  if (p === '/chat' || p.startsWith('/chat/')) return '/chat';
  const clean = p.replace(/\/[^/]*$/, '');
  return clean === '/' ? '' : clean;
})();

const $ = (sel, root = document) => root.querySelector(sel);
const $$ = (sel, root = document) => Array.from(root.querySelectorAll(sel));
const main = $('#main');
const nav = $('#nav');
const pill = $('#account-pill');
const modalRoot = $('#modal-root');

function normRole(role) {
  return ['User', 'Admin', 'Owner'].includes(role) ? role : 'User';
}

function loadSession() {
  try {
    const raw = localStorage.getItem(SESSION_KEY);
    const s = raw ? JSON.parse(raw) : null;
    if (s && s.uid && s.token) {
      return { uid: s.uid, username: s.username, role: normRole(s.role), token: s.token };
    }
  } catch { /* ignore */ }
  return null;
}

function saveSession(user) {
  try {
    if (user) localStorage.setItem(SESSION_KEY, JSON.stringify(user));
    else localStorage.removeItem(SESSION_KEY);
  } catch { /* ignore */ }
}

const state = {
  user: loadSession(),
  view: 'feed',
  feedScope: 'all',
  posts: [],
  modal: null,
  authModal: null,
  setupStatus: null,
  feedLoading: false,
  feedError: null,
  hideBlockedPublic: true,
  postVisibility: 'public',
  postAudience: [],
  feedFriends: null,
  serverStatus: null,
  pendingChat: null,
  admin: {
    tab: 'users',
    stats: null,
    status: null,
    settings: null,
    users: [],
    posts: [],
    comments: [],
    userQuery: '',
    postQuery: '',
    commentQuery: '',
    loading: false,
  },
  chatTab: 'private',
  chats: [],
  groups: [],
  activeChat: { uid: null, username: '', messages: [], lastId: 0 },
  activeGroup: { id: null, name: '', messages: [], lastId: 0, members: [] },
  friendData: { friends: [], incoming: [], outgoing: [] },
  friendSearchQuery: '',
  friendSearchUsers: null,
  blocks: [],
  blockSearchQuery: '',
  blockSearchUsers: null,
  profile: null,
};

let pollTimer = null;
let toastTimer = null;

async function api(path, options = {}) {
  const method = options.method || (options.body !== undefined ? 'POST' : 'GET');
  const headers = {};
  if (options.body !== undefined) headers['Content-Type'] = 'application/json';
  if (state.user && state.user.token) headers.Authorization = 'Bearer ' + state.user.token;
  let res;
  try {
    res = await fetch(API + path, {
      method,
      headers,
      body: options.body !== undefined ? JSON.stringify(options.body) : undefined,
    });
  } catch (e) {
    throw new Error('网络请求失败：' + (e && e.message ? e.message : String(e)));
  }
  const text = await res.text();
  let data = {};
  try {
    data = text ? JSON.parse(text) : {};
  } catch {
    throw new Error('服务器返回了无法解析的数据（HTTP ' + res.status + '）');
  }
  if (!res.ok || data.ok === false) throw new Error(data.error || ('请求失败 HTTP ' + res.status));
  return data;
}

function toast(msg, type = 'info', duration = 2800) {
  const el = $('#toast');
  if (!el) return;
  el.textContent = msg;
  el.className = 'toast show ' + type;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { el.className = 'toast'; }, duration);
}

function fmtTime(ts) {
  if (!ts) return '';
  const d = new Date(Number(ts));
  if (Number.isNaN(d.getTime())) return '';
  const diff = Date.now() - d.getTime();
  if (diff >= 0 && diff < 60000) return '刚刚';
  if (diff >= 0 && diff < 3600000) return Math.floor(diff / 60000) + ' 分钟前';
  if (diff >= 0 && diff < 86400000) return Math.floor(diff / 3600000) + ' 小时前';
  return d.toLocaleString('zh-CN', { month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit' });
}

function avatarChar(name) {
  const s = String(name || '?').trim();
  return (s ? s.charAt(0) : '?').toUpperCase();
}

function avatarClass(name) {
  let h = 0;
  for (const ch of String(name || '?')) h = (h * 31 + (ch.codePointAt(0) || 0)) >>> 0;
  return 'c' + (h % 6);
}

function avatarHtml(name, extra = '') {
  return `<div class="avatar ${avatarClass(name)} ${extra}">${esc(avatarChar(name))}</div>`;
}

function visBadgeHtml(post) {
  if (post.visibility === 'selected') {
    const n = Number(post.audience_count) || 0;
    const label = post.mine && n > 0 ? `仅 ${n} 位好友可见` : '指定好友可见';
    return `<span class="badge selected">${label}</span>`;
  }
  if (post.visibility === 'friends') return '<span class="badge friends">好友可见</span>';
  return '<span class="badge public">全服可见</span>';
}

function errorText(err) {
  return err && err.message ? err.message : String(err || '未知错误');
}

function isLoggedIn() { return !!(state.user && state.user.token); }

function hasAdminRole() {
  return isLoggedIn() && ['Admin', 'Owner'].includes(normRole(state.user.role));
}

function rolePlate(role, extra = '') {
  const r = normRole(role);
  return `<span class="role-plate ${r}${extra ? ' ' + extra : ''}" title="${r} 组">${r}</span>`;
}

function applySession(data) {
  state.user = {
    uid: data.uid,
    username: data.username,
    role: normRole(data.role),
    token: data.token,
  };
  saveSession(state.user);
  updateChrome();
}

function logoutUser() {
  state.user = null;
  saveSession(null);
  state.profile = null;
  state.activeChat = { uid: null, username: '', messages: [], lastId: 0 };
  state.activeGroup = { id: null, name: '', messages: [], lastId: 0, members: [] };
  state.chats = [];
  state.groups = [];
  state.postVisibility = 'public';
  state.postAudience = [];
  state.feedFriends = null;
  stopPolling();
  updateChrome();
  setView('feed');
  toast('已退出登录');
}

function updateChrome() {
  const items = [
    ['feed', '动态'],
    ['chats', '聊天'],
  ];
  if (isLoggedIn()) {
    items.push(['friends', '好友'], ['blocks', '黑名单']);
  }
  items.push(['account', '账号']);
  if (hasAdminRole()) items.push(['admin', '后台']);
  nav.innerHTML = items.map(([key, label], idx) =>
    `<button class="nav-btn ${state.view === key ? 'active' : ''}" data-view="${key}"><span class="nav-num">0${idx + 1}</span>${label}</button>`
  ).join('');
  if (isLoggedIn()) {
    const role = normRole(state.user.role);
    pill.innerHTML = `<button class="account-chip" id="pill-account" title="账号设置">${avatarHtml(state.user.username, 'sm')}<span class="chip-text"><span class="chip-line"><span class="chip-name">${esc(state.user.username)}</span>${rolePlate(role, 'sm')}</span><span class="uid">${esc(state.user.uid)}</span></span></button><button class="icon-btn" id="pill-logout" title="退出登录" aria-label="退出登录">↪</button>`;
    $('#pill-account').onclick = () => setView('account');
    $('#pill-logout').onclick = () => logoutUser();
  } else {
    pill.innerHTML = `<button class="btn sm ghost" id="pill-login">登录</button><button class="btn sm primary" id="pill-register">注册</button>`;
    $('#pill-login').onclick = () => openAuthModal('login');
    $('#pill-register').onclick = () => openAuthModal('register');
  }
}

function setView(view) {
  state.view = view;
  stopPolling();
  updateChrome();
  refreshView();
}

async function refreshView() {
  try {
    if (state.view === 'feed') {
      if (!isLoggedIn() && state.feedScope !== 'all' && state.feedScope !== 'public') state.feedScope = 'all';
      if (!state.posts.length && !state.feedError) {
        state.feedLoading = true;
        renderFeed();
      }
      await loadFeed();
      state.feedLoading = false;
      renderFeed();
      refreshServerStatus();
    } else if (state.view === 'chats') {
      if (!isLoggedIn()) return renderGate('登录后可以查看私聊和群聊');
      renderLoading('CHAT / PRIVATE & GROUPS', '聊天<em>室</em>', '正在加载私聊和群聊...');
      await Promise.all([loadChats(), loadGroups()]);
      renderChats();
      startPolling();
      if (state.pendingChat) {
        const target = state.pendingChat;
        state.pendingChat = null;
        await openPrivate(target.uid, target.username);
      }
    } else if (state.view === 'friends') {
      if (!isLoggedIn()) return renderGate('登录后可以管理好友');
      renderLoading('SOCIAL GRAPH / FRIENDS', '好友<em>名单</em>', '正在加载好友列表...');
      await loadFriends();
      renderFriends();
    } else if (state.view === 'blocks') {
      if (!isLoggedIn()) return renderGate('登录后可以管理黑名单');
      renderLoading('SAFETY / BLACKLIST', '黑名<em>单</em>', '正在加载黑名单...');
      await loadBlocks();
      renderBlocks();
    } else if (state.view === 'account') {
      if (isLoggedIn()) {
        renderLoading('ACCOUNT / PROFILE', '我的<em>账号</em>', '正在加载账号信息...');
        await Promise.all([loadProfile(), loadSetupStatus()]);
      }
      renderAccount();
    } else if (state.view === 'admin') {
      if (!isLoggedIn()) return renderGate('登录后可以进入管理后台');
      if (!hasAdminRole()) return renderForbidden('需要 Admin 或 Owner 组权限才能进入管理后台');
      renderLoading('ADMIN CONSOLE / MODERATION', '管理<em>后台</em>', '正在加载后台数据...');
      await loadAdminData();
      renderAdmin();
    }
  } catch (e) {
    state.feedLoading = false;
    if (state.view === 'feed') {
      state.feedError = errorText(e);
      renderFeed();
    } else {
      renderErrorState('网络连接失败', errorText(e), () => refreshView());
    }
  }
}

function renderLoading(kicker, title, text) {
  main.onclick = null;
  main.innerHTML = `<div class="page-head"><div><div class="kicker">${kicker}</div><h1>${title}</h1><p>${text}</p></div></div>
    <div class="card empty loading-card"><span class="spinner"></span>加载中...</div>`;
}

function renderGate(message) {
  main.onclick = null;
  main.innerHTML = `<div class="card gate">
    <div class="kicker" style="margin-bottom:8px">ACCESS RESTRICTED</div>
    <h2>需要登录</h2>
    <p>${esc(message)}</p>
    <button class="btn primary" data-open-auth="login">登录 / 注册</button>
  </div>`;
}

function renderForbidden(message) {
  main.onclick = null;
  main.innerHTML = `<div class="card gate">
    <div class="kicker" style="margin-bottom:8px">PERMISSION DENIED</div>
    <h2>权限不足</h2>
    <p>${esc(message)}</p>
    <button class="btn primary" onclick="window.location.reload()">刷新权限</button>
  </div>`;
}

function errorWindowHtml(code, title, message, detail, prefix = 'err') {
  return `<div class="error-page-wrap">
    <section class="card error-window" role="alert" aria-live="assertive">
      <div class="window-bar">
        <div class="window-dots"><i class="dot-a"></i><i class="dot-b"></i><i class="dot-c"></i></div>
        <span class="window-title">MINIOS_SOCIAL / NETWORK_ERR.LOG</span>
        <span class="badge dark">${esc(code)}</span>
      </div>
      <div class="error-body">
        <div class="error-art">
          <div class="error-code">${esc(code)}</div>
          <div class="error-stamp">NETWORK<br>ERROR</div>
        </div>
        <div class="kicker">CONNECTION / NETWORK</div>
        <h2>${esc(title)}</h2>
        <p>${esc(message)}</p>
        ${detail ? `<div class="error-detail">${esc(detail)}</div>` : ''}
        <div class="error-actions">
          <button class="btn primary" id="${prefix}-retry" type="button">重新连接</button>
          <button class="btn" id="${prefix}-home" type="button">回到动态</button>
          <button class="btn ghost" id="${prefix}-reload" type="button">重新加载页面</button>
        </div>
      </div>
    </section>
  </div>`;
}

function renderErrorState(title, message, retry) {
  main.onclick = null;
  main.innerHTML = errorWindowHtml('ERR', title, message, '无法连接到 MiniOS Social 服务器，请检查网络连接后重试。', 'err');
  const retryBtn = $('#err-retry');
  if (retryBtn) retryBtn.onclick = () => { if (retry) retry(); else refreshView(); };
  const homeBtn = $('#err-home');
  if (homeBtn) homeBtn.onclick = () => setView('feed');
  const reloadBtn = $('#err-reload');
  if (reloadBtn) reloadBtn.onclick = () => window.location.reload();
}

async function retryNetwork(btn) {
  const oldText = btn ? btn.textContent : '';
  if (btn) { btn.disabled = true; btn.textContent = '正在重连...'; }
  try {
    const res = await fetch(API + '/health', { cache: 'no-store' });
    if (!res.ok) throw new Error('HTTP ' + res.status);
    hideOfflineOverlay();
    refreshView();
    toast('网络已恢复', 'success');
  } catch {
    if (btn) { btn.disabled = false; btn.textContent = oldText || '重新连接'; }
    toast('仍然无法连接服务器，请检查网络', 'error');
  }
}

function showOfflineOverlay() {
  let el = $('#net-overlay');
  if (!el) {
    el = document.createElement('div');
    el.id = 'net-overlay';
    el.className = 'net-overlay';
    document.body.appendChild(el);
  }
  el.innerHTML = `<div class="net-backdrop"></div>${errorWindowHtml('OFFLINE', '网络连接中断', '设备当前处于离线状态，无法加载或同步 MiniOS Social 的内容。', '请检查网络连接，恢复后点击重新连接。', 'net')}`;
  const retryBtn = el.querySelector('#net-retry');
  if (retryBtn) retryBtn.onclick = () => retryNetwork(retryBtn);
  const homeBtn = el.querySelector('#net-home');
  if (homeBtn) homeBtn.onclick = () => { hideOfflineOverlay(); setView('feed'); };
  const reloadBtn = el.querySelector('#net-reload');
  if (reloadBtn) reloadBtn.onclick = () => window.location.reload();
}

function hideOfflineOverlay() {
  const el = $('#net-overlay');
  if (el) el.remove();
}

// ---------- auth modal ----------
function openAuthModal(mode = 'login', loginMode = 'account') {
  state.modal = null;
  state.authModal = { mode, loginMode };
  renderAuthModal();
}

function closeAuthModal() {
  state.authModal = null;
  modalRoot.innerHTML = '';
}

function finishAuth(data, isRegister) {
  applySession(data);
  closeAuthModal();
  refreshView();
  if (isRegister) {
    toast('注册成功！你的 UID：' + data.uid + '（请保存，忘记账号名时可用 UID 登录）', 'success', 5400);
  } else {
    toast('登录成功，欢迎 ' + data.username, 'success');
  }
}

function renderAuthModal() {
  if (!state.authModal) { modalRoot.innerHTML = ''; return; }
  const { mode, loginMode } = state.authModal;
  const isLogin = mode !== 'register';
  const loginForm = `<h2 class="auth-heading">${loginMode === 'uid' ? '用 UID 找回' : '欢迎回来'}</h2>
    <p class="auth-sub">${loginMode === 'uid' ? '忘记账号名？输入 UID 和密码即可辅助登录。' : '使用唯一的账号名和密码登录。'}</p>
    <form id="login-form" class="form-stack">
      <div class="field">
        <label for="login-account">${loginMode === 'uid' ? 'UID（辅助验证）' : '账号名'}</label>
        <input id="login-account" class="input" placeholder="${loginMode === 'uid' ? '输入 UID，例如 U1A2B3C4D' : '输入账号名'}" autocomplete="username">
      </div>
      <div class="field">
        <label for="login-password">密码</label>
        <input id="login-password" type="password" class="input" placeholder="输入密码" autocomplete="current-password">
      </div>
      <button class="btn primary full" type="submit">登录</button>
    </form>
    <div class="auth-switch-line"><button class="link-btn" id="auth-toggle-mode" type="button">${loginMode === 'uid' ? '使用账号名登录' : '忘记账号名？改用 UID 登录'}</button></div>
    <div class="auth-note"><b>规则：</b>账号名唯一。UID 仅在忘记账号名时作为辅助登录凭证。</div>`;

  const registerForm = `<h2 class="auth-heading">创建账号</h2>
    <p class="auth-sub">账号名唯一，注册后会分配你的唯一 UID。</p>
    <form id="register-form" class="form-stack">
      <div class="field">
        <label for="reg-username">账号名（唯一）</label>
        <input id="reg-username" class="input" maxlength="32" placeholder="1-32 个字符，不能与其他账号重复" autocomplete="username">
      </div>
      <div class="field">
        <label for="reg-password">密码</label>
        <input id="reg-password" type="password" class="input" placeholder="4-64 个字符" autocomplete="new-password">
      </div>
      <div class="field">
        <label for="reg-password2">确认密码</label>
        <input id="reg-password2" type="password" class="input" placeholder="再次输入密码" autocomplete="new-password">
      </div>
      <button class="btn primary full" type="submit">注册并登录</button>
    </form>
    <div class="auth-note"><b>请记住：</b>注册成功后会显示唯一 UID，请妥善保存。忘记账号名时可用 UID + 密码登录。<br><b>注册限制：</b>同一 IP 默认最多注册 2 个账号（管理员可在后台调整）。</div>`;

  modalRoot.innerHTML = `<div class="modal-backdrop" data-close></div>
    <div class="modal auth-modal card" role="dialog" aria-modal="true" aria-label="${isLogin ? '登录' : '注册'}">
      <div class="window-bar">
        <div class="window-dots"><i class="dot-a"></i><i class="dot-b"></i><i class="dot-c"></i></div>
        <span class="window-title">AUTH.EXE — ${isLogin ? 'LOGIN' : 'REGISTER'}</span>
        <button class="icon-btn" data-close aria-label="关闭">✕</button>
      </div>
      <div class="auth-body">
        <div class="auth-tabs">
          <button class="auth-tab ${isLogin ? 'active' : ''}" data-auth-mode="login" type="button">登录</button>
          <button class="auth-tab ${!isLogin ? 'active' : ''}" data-auth-mode="register" type="button">注册</button>
        </div>
        ${isLogin ? loginForm : registerForm}
      </div>
    </div>`;

  $$('[data-close]', modalRoot).forEach((el) => { el.onclick = closeAuthModal; });
  $$('[data-auth-mode]', modalRoot).forEach((b) => {
    b.onclick = () => openAuthModal(b.dataset.authMode, 'account');
  });
  if ($('#auth-toggle-mode')) {
    $('#auth-toggle-mode').onclick = () => openAuthModal('login', loginMode === 'uid' ? 'account' : 'uid');
  }
  if ($('#login-form')) {
    $('#login-form').onsubmit = async (e) => {
      e.preventDefault();
      const ident = ($('#login-account').value || '').trim();
      const password = $('#login-password').value || '';
      if (!ident) { toast(loginMode === 'uid' ? '请输入 UID' : '请输入账号名', 'warn'); return; }
      if (!password) { toast('请输入密码', 'warn'); return; }
      try {
        const body = loginMode === 'uid'
          ? { uid: ident.toUpperCase(), password }
          : { username: ident, password };
        const d = await api('/login', { method: 'POST', body });
        finishAuth(d, false);
      } catch (err) { toast(errorText(err), 'error'); }
    };
  }
  if ($('#register-form')) {
    $('#register-form').onsubmit = async (e) => {
      e.preventDefault();
      const username = ($('#reg-username').value || '').trim();
      const p1 = $('#reg-password').value || '';
      const p2 = $('#reg-password2').value || '';
      if (!username) { toast('请输入账号名', 'warn'); return; }
      if (p1 !== p2) { toast('两次输入的密码不一致', 'warn'); return; }
      try {
        const d = await api('/register', { method: 'POST', body: { username, password: p1 } });
        finishAuth(d, true);
      } catch (err) { toast(errorText(err), 'error'); }
    };
  }
  setTimeout(() => {
    const first = $('#login-account') || $('#reg-username');
    if (first) first.focus();
  }, 0);
}

// ---------- feed ----------
async function loadFeed() {
  try {
    const d = await api('/posts?scope=' + encodeURIComponent(state.feedScope) + '&limit=50');
    state.posts = d.posts || [];
    state.feedError = null;
  } catch (e) {
    state.posts = [];
    state.feedError = errorText(e);
    toast(errorText(e), 'error');
  }
}

async function showAudiencePicker() {
  const panel = $('#post-audience');
  if (!panel) return;
  panel.classList.remove('hidden');
  if (state.feedFriends === null) {
    const list = $('#audience-list');
    if (list) list.innerHTML = '<div class="empty" style="padding:14px">正在加载好友列表...</div>';
    try {
      const d = await api('/friends');
      state.feedFriends = d.friends || [];
    } catch (e) {
      toast(errorText(e), 'error');
      state.feedFriends = [];
    }
  }
  renderAudienceList();
}

function updateAudienceCount() {
  const el = $('#audience-count');
  if (el) el.textContent = '已选 ' + state.postAudience.length + ' 人';
}

function renderAudienceList() {
  const list = $('#audience-list');
  if (!list) return;
  const friends = state.feedFriends || [];
  if (!friends.length) {
    list.innerHTML = '<div class="empty" style="padding:14px">还没有好友，先添加好友后再使用“仅指定好友可见”。</div>';
    updateAudienceCount();
    return;
  }
  list.innerHTML = friends.map((f) => {
    const active = state.postAudience.includes(f.uid);
    return `<button type="button" class="audience-chip ${active ? 'active' : ''}" data-audience-uid="${esc(f.uid)}">
      ${avatarHtml(f.username, 'sm')}
      <span class="audience-name">${esc(f.username)} ${rolePlate(f.role, 'sm')}</span>
      <span class="uid">${esc(f.uid)}</span>
    </button>`;
  }).join('');
  list.onclick = (e) => {
    const btn = e.target.closest('[data-audience-uid]');
    if (!btn) return;
    const uid = btn.dataset.audienceUid;
    const idx = state.postAudience.indexOf(uid);
    if (idx >= 0) state.postAudience.splice(idx, 1);
    else state.postAudience.push(uid);
    btn.classList.toggle('active', idx < 0);
    updateAudienceCount();
  };
  updateAudienceCount();
}

function statusCardHtml() {
  const s = state.serverStatus;
  if (!s) {
    return `<div class="rail-kicker">SERVER / STATUS</div>
      <div class="status-line"><span class="status-dot pending"></span><strong>正在检查服务器状态...</strong></div>`;
  }
  const online = s.online !== false && s.db_ok !== false;
  const errCount = Number(s.error_count) || 0;
  const lastAt = Number(s.last_error_at) || 0;
  return `<div class="rail-kicker">SERVER / STATUS</div>
    <div class="status-line"><span class="status-dot ${online ? 'online' : 'error'}"></span><strong>${online ? '服务器运行正常' : '服务器异常'}</strong><span class="badge ${online ? 'friends' : 'new'}">${online ? 'ONLINE' : 'ERROR'}</span></div>
    <div class="status-meta">${online ? `数据库正常 · 延迟 ${Number(s.db_latency_ms) || 0} ms` : esc(s.offline_error || '数据库暂时无法访问')}</div>
    <div class="status-meta">${errCount > 0 ? `运行记录：${errCount} 次错误${lastAt ? ' · 最近 ' + fmtTime(lastAt) : ''}` : '运行期间没有记录到错误'}</div>
    <div class="rail-kicker" style="margin:8px 0 0">最近检查 ${fmtTime(s.now || Date.now())}</div>`;
}

async function loadServerStatus() {
  try {
    state.serverStatus = await api('/status');
  } catch (e) {
    state.serverStatus = { online: false, db_ok: false, offline_error: errorText(e), error_count: 0, now: Date.now() };
  }
}

function updateStatusCardDom() {
  const el = $('#server-status-card');
  if (el) el.innerHTML = statusCardHtml();
}

async function refreshServerStatus() {
  await loadServerStatus();
  updateStatusCardDom();
}

function postCardHtml(p) {
  return `<article class="card post" data-id="${Number(p.id)}">
    <div class="post-head">
      ${avatarHtml(p.username)}
      <div class="grow">
        <div class="post-author">${esc(p.username)} ${rolePlate(p.role)} <span class="uid">${esc(p.uid)}</span></div>
        <div class="post-meta">
          ${visBadgeHtml(p)}
          <span>${fmtTime(p.created_at)}</span>
          ${p.mine ? '<span class="badge mine">我的</span>' : ''}
        </div>
      </div>
    </div>
    <div class="post-body md">${renderMarkdown(p.content)}</div>
    <div class="post-actions">
      <button class="btn ghost sm like-btn ${p.liked ? 'liked' : ''}" data-act="like" data-id="${Number(p.id)}">${p.liked ? '♥' : '♡'} ${Number(p.like_count) || 0}</button>
      <button class="btn ghost sm" data-act="view" data-id="${Number(p.id)}">评论 ${Number(p.comment_count) || 0}</button>
    </div>
  </article>`;
}

function postsHtml() {
  if (state.feedLoading) {
    return `<div class="card post skeleton-card"><div class="skeleton sk-avatar"></div><div class="grow"><div class="skeleton sk-line w40"></div><div class="skeleton sk-line w70"></div><div class="skeleton sk-line w90"></div></div></div>
      <div class="card post skeleton-card"><div class="skeleton sk-avatar"></div><div class="grow"><div class="skeleton sk-line w35"></div><div class="skeleton sk-line w80"></div><div class="skeleton sk-line w60"></div></div></div>`;
  }
  if (state.feedError) {
    return `<div class="card error-state">
      <div class="error-state-head"><span class="badge dark">NETWORK ERROR</span><span class="hint">动态加载失败</span></div>
      <h3>网络连接失败</h3>
      <p class="hint">${esc(state.feedError)}</p>
      <div class="error-actions"><button class="btn primary" id="feed-retry" type="button">重新连接</button></div>
    </div>`;
  }
  if (!state.posts.length) {
    return `<div class="card empty">${isLoggedIn() ? '还没有动态，来发布第一条吧。' : '还没有全服动态。登录后可以发布 Markdown 动态。'}</div>`;
  }
  return state.posts.map(postCardHtml).join('');
}

function railHtml() {
  const account = isLoggedIn()
    ? `<section class="card rail-card">
        <div class="rail-kicker">ACCOUNT / MEMBER</div>
        <div class="rail-account">
          ${avatarHtml(state.user.username)}
          <div class="grow">
            <div class="name">${esc(state.user.username)} ${rolePlate(state.user.role)}</div>
            <div class="uid">UID ${esc(state.user.uid)}</div>
          </div>
        </div>
        <div class="rail-actions">
          <button class="btn sm" id="rail-account-btn">账号设置</button>
          <button class="btn sm ghost" id="rail-mine-btn">我的动态</button>
        </div>
      </section>`
    : `<section class="card rail-card">
        <div class="rail-kicker">ACCOUNT / GUEST</div>
        <h3>访客通行证</h3>
        <p>访客可以阅读全服公开动态。登录后可以发布 Markdown 动态、评论、点赞、私聊和群聊。</p>
        <div class="rail-actions">
          <button class="btn sm" data-open-auth="login">登录</button>
          <button class="btn sm primary" data-open-auth="register">注册账号</button>
        </div>
      </section>`;
  return `${account}
    <section class="card rail-card">
      <div class="rail-kicker">MARKDOWN / 速查</div>
      <h3>写点有格式的</h3>
      <div class="md-cheats">
        <code># 标题</code>
        <code>**粗体**</code>
        <code>*斜体*</code>
        <code>[链接](url)</code>
        <code>&gt; 引用</code>
        <code>- 列表</code>
        <code>&#96;行内代码&#96;</code>
        <code>&#96;&#96;&#96;代码块&#96;&#96;&#96;</code>
      </div>
    </section>
    <section class="card rail-card rail-note">
      <div class="rail-kicker">ACCOUNT RULE</div>
      <h3>账号名唯一</h3>
      <p>登录使用账号名 + 密码。如果忘记账号名，可以用 <b>UID + 密码</b> 辅助登录。</p>
    </section>
    <section class="card rail-card status-card" id="server-status-card">${statusCardHtml()}</section>`;
}

function renderFeed() {
  main.onclick = null;
  const scopes = isLoggedIn()
    ? [['all', '全部'], ['public', '全服'], ['friends', '好友'], ['mine', '我的']]
    : [['all', '全部'], ['public', '全服']];
  if (!scopes.some(([k]) => k === state.feedScope)) state.feedScope = 'all';

  const tabs = scopes.map(([k, label]) =>
    `<button class="tab ${state.feedScope === k ? 'active' : ''}" data-scope="${k}">${label}</button>`
  ).join('');

  const composer = isLoggedIn()
    ? `<form id="post-form" class="card composer">
        <div class="composer-top">
          <span class="composer-label">NEW POST</span>
          <span class="composer-hint">MARKDOWN SUPPORTED</span>
        </div>
        <textarea id="post-content" class="input" rows="3" maxlength="1000" placeholder="分享新鲜事... 支持 Markdown：标题、粗体、斜体、列表、引用、代码块、链接、图片"></textarea>
        <div id="post-preview" class="md preview hidden"></div>
        <div class="composer-foot">
          <div class="left">
            <select id="post-vis" class="input" aria-label="可见范围">
              <option value="public">全服可见</option>
              <option value="friends">所有好友可见</option>
              <option value="selected">仅指定好友可见</option>
            </select>
            <button type="button" class="btn ghost sm" id="preview-btn">预览 Markdown</button>
          </div>
          <button class="btn primary" type="submit">发布动态</button>
        </div>
        <div id="post-audience" class="audience-picker hidden">
          <div class="audience-head">
            <span class="kicker">仅指定好友可见</span>
            <span class="hint" id="audience-count">已选 0 人</span>
          </div>
          <div id="audience-list" class="audience-list"></div>
        </div>
      </form>`
    : `<div class="card guest-cta">
        <div><strong>访客模式</strong><p class="hint" style="margin:3px 0 0;color:var(--ink-2)">可以浏览全服公开动态和评论。登录后可以发动态、评论、点赞、聊天和添加好友。</p></div>
        <div class="cta-actions">
          <button class="btn" data-open-auth="login">登录</button>
          <button class="btn primary" data-open-auth="register">注册账号</button>
        </div>
      </div>`;

  main.innerHTML = `<section class="masthead">
      <div class="masthead-copy">
        <div class="eyebrow"><span class="live-dot"></span> LIVE DISPATCH · ${isLoggedIn() ? 'MEMBER EDITION' : 'GUEST EDITION'}</div>
        <h1>把想法，<em>贴到网上。</em></h1>
        <p>MiniOS Social 是一个为 4KB 电脑准备的迷你社交网络。支持 Markdown、动态、好友、群聊与私聊。</p>
      </div>
      <div class="issue-stamp" aria-hidden="true"><span>ISSUE</span><b>04KB</b><small>MINIOS / SOCIAL</small></div>
    </section>
    <div class="feed-layout">
      <div class="feed-main">
        <div class="feed-toolbar">
          <div class="tabs">${tabs}</div>
          <div class="row">
            <span class="feed-count">${state.posts.length} 条动态</span>
            <button class="btn ghost sm" id="feed-refresh">刷新</button>
          </div>
        </div>
        ${composer}
        <div id="post-list" class="post-list">${postsHtml()}</div>
      </div>
      <aside class="rail">${railHtml()}</aside>
    </div>`;

  $$('#main [data-scope]').forEach((b) => {
    b.onclick = async () => {
      state.feedScope = b.dataset.scope;
      state.feedLoading = true;
      renderFeed();
      await loadFeed();
      state.feedLoading = false;
      renderFeed();
    };
  });
  $('#feed-refresh').onclick = () => refreshView();
  const feedRetry = $('#feed-retry');
  if (feedRetry) {
    feedRetry.onclick = () => {
      state.feedError = null;
      state.feedLoading = true;
      renderFeed();
      refreshView();
    };
  }

  if ($('#rail-account-btn')) $('#rail-account-btn').onclick = () => setView('account');
  if ($('#rail-mine-btn')) {
    $('#rail-mine-btn').onclick = async () => {
      state.feedScope = 'mine';
      state.feedLoading = true;
      renderFeed();
      await loadFeed();
      state.feedLoading = false;
      renderFeed();
    };
  }

  if ($('#post-form')) {
    const ta = $('#post-content');
    const preview = $('#post-preview');
    const updatePreview = () => {
      if (preview.classList.contains('hidden')) return;
      preview.innerHTML = ta.value.trim() ? renderMarkdown(ta.value) : '<span class="muted">预览区域</span>';
    };
    ta.addEventListener('input', updatePreview);
    $('#preview-btn').onclick = () => {
      preview.classList.toggle('hidden');
      updatePreview();
    };
    const visSel = $('#post-vis');
    if (visSel) {
      visSel.value = ['public', 'friends', 'selected'].includes(state.postVisibility) ? state.postVisibility : 'public';
      const syncVisibility = () => {
        state.postVisibility = visSel.value;
        if (visSel.value === 'selected') {
          showAudiencePicker();
        } else {
          const panel = $('#post-audience');
          if (panel) panel.classList.add('hidden');
        }
      };
      visSel.onchange = syncVisibility;
      if (visSel.value === 'selected') syncVisibility();
    }
    $('#post-form').onsubmit = async (e) => {
      e.preventDefault();
      const content = ta.value.trim();
      if (!content) { toast('请输入动态内容', 'warn'); return; }
      const visibility = visSel ? visSel.value : 'public';
      if (visibility === 'selected' && state.postAudience.length === 0) {
        toast('请至少选择一位好友', 'warn');
        return;
      }
      const body = { content, visibility };
      if (visibility === 'selected') body.audience = state.postAudience.slice();
      try {
        await api('/posts', { method: 'POST', body });
        toast('发布成功', 'success');
        state.postVisibility = 'public';
        state.postAudience = [];
        await loadFeed();
        renderFeed();
      } catch (err) { toast(errorText(err), 'error'); }
    };
  }

  const list = $('#post-list');
  if (list) {
    list.onclick = (e) => {
      const btn = e.target.closest('button[data-act]');
      if (!btn) return;
      if (btn.dataset.act === 'view') openPostModal(btn.dataset.id);
      else if (btn.dataset.act === 'like') likeFromFeed(btn.dataset.id, btn);
    };
  }
}

async function likeFromFeed(id, btn) {
  if (!isLoggedIn()) {
    toast('访客不能点赞，请先登录或注册', 'warn');
    openAuthModal('login');
    return;
  }
  const p = state.posts.find((x) => String(x.id) === String(id));
  if (!p || btn.disabled) return;
  btn.disabled = true;
  try {
    const d = await api('/posts/' + encodeURIComponent(id) + '/like', { method: 'POST', body: {} });
    p.liked = !!d.liked;
    p.like_count = Number(d.like_count) || 0;
    btn.classList.toggle('liked', p.liked);
    btn.textContent = (p.liked ? '♥' : '♡') + ' ' + p.like_count;
  } catch (err) {
    toast(errorText(err), 'error');
  } finally {
    btn.disabled = false;
  }
}

// ---------- post modal ----------
async function openPostModal(id) {
  state.authModal = null;
  try {
    const d = await api('/posts/' + encodeURIComponent(id));
    state.modal = { post: d.post, comments: d.comments || [] };
    renderPostModal();
  } catch (e) {
    toast(errorText(e), 'error');
  }
}

function closeModal() {
  state.modal = null;
  modalRoot.innerHTML = '';
  if (state.view === 'feed') refreshView();
}

async function refreshModal(id) {
  const d = await api('/posts/' + encodeURIComponent(id));
  state.modal = { post: d.post, comments: d.comments || [] };
  renderPostModal();
}

function renderPostModal() {
  if (!state.modal) { modalRoot.innerHTML = ''; return; }
  const { post, comments } = state.modal;
  const audienceHtml = (post.visibility === 'selected' && Array.isArray(post.audience) && post.audience.length)
    ? `<div class="auth-note" style="margin:0 0 10px"><b>可见好友：</b>${post.audience.map((u) => `${esc(u.username)} ${rolePlate(u.role, 'sm')} <span class="uid">${esc(u.uid)}</span>`).join('、')}</div>`
    : '';
  const commentHtml = comments.length
    ? comments.map((c) => `<div class="comment">
        <div class="comment-head"><strong>${esc(c.username)}</strong>${rolePlate(c.role)}<span class="uid">${esc(c.uid)}</span><span class="muted">${fmtTime(c.created_at)}</span></div>
        <div class="md">${renderMarkdown(c.content)}</div>
      </div>`).join('')
    : `<div class="empty">还没有评论</div>`;
  const commentForm = isLoggedIn()
    ? `<form id="modal-comment-form" class="comment-form">
        <textarea id="modal-comment" class="input" rows="2" maxlength="500" placeholder="写下评论... 支持 Markdown"></textarea>
        <div class="row end"><button class="btn primary sm" type="submit">发表评论</button></div>
      </form>`
    : `<div class="auth-note">登录后可以评论和点赞。 <button class="btn primary sm" id="modal-login" type="button" style="margin-left:6px">登录 / 注册</button></div>`;

  modalRoot.innerHTML = `<div class="modal-backdrop" data-close></div>
    <div class="modal card" role="dialog" aria-modal="true">
      <div class="window-bar">
        <div class="window-dots"><i class="dot-a"></i><i class="dot-b"></i><i class="dot-c"></i></div>
        <span class="window-title">POST_#${Number(post.id)}.MD</span>
        <button class="icon-btn" data-close aria-label="关闭">✕</button>
      </div>
      <div class="modal-body">
        <div class="post-head">
          ${avatarHtml(post.username)}
          <div class="grow">
            <div class="post-author">${esc(post.username)} ${rolePlate(post.role)} <span class="uid">${esc(post.uid)}</span></div>
            <div class="post-meta">${visBadgeHtml(post)}<span>${fmtTime(post.created_at)}</span>${post.mine ? '<span class="badge mine">我的</span>' : ''}</div>
          </div>
        </div>
        ${audienceHtml}
        <div class="post-body md">${renderMarkdown(post.content)}</div>
        <div class="post-actions">
          <button class="btn ghost sm like-btn ${post.liked ? 'liked' : ''}" id="modal-like">${post.liked ? '♥' : '♡'} ${Number(post.like_count) || 0}</button>
          ${post.mine ? '<button class="btn danger sm" id="modal-delete">删除动态</button>' : ''}
        </div>
        <hr class="modal-divider">
        <h3 style="margin:0 0 4px;font-family:var(--font-display);font-size:22px">评论 (${comments.length})</h3>
        <div class="comment-list">${commentHtml}</div>
        ${commentForm}
      </div>
    </div>`;

  $$('[data-close]', modalRoot).forEach((el) => { el.onclick = closeModal; });
  if ($('#modal-login')) {
    $('#modal-login').onclick = () => {
      state.modal = null;
      modalRoot.innerHTML = '';
      openAuthModal('login');
    };
  }
  if ($('#modal-like')) {
    $('#modal-like').onclick = async () => {
      if (!isLoggedIn()) {
        toast('访客不能点赞，请先登录或注册', 'warn');
        state.modal = null;
        modalRoot.innerHTML = '';
        openAuthModal('login');
        return;
      }
      try {
        const d = await api('/posts/' + encodeURIComponent(post.id) + '/like', { method: 'POST', body: {} });
        post.liked = !!d.liked;
        post.like_count = Number(d.like_count) || 0;
        renderPostModal();
      } catch (e) { toast(errorText(e), 'error'); }
    };
  }
  if ($('#modal-delete')) {
    $('#modal-delete').onclick = async () => {
      if (!window.confirm('确定删除这条动态吗？')) return;
      try {
        await api('/posts/' + encodeURIComponent(post.id) + '/delete', { method: 'POST', body: {} });
        toast('已删除', 'success');
        closeModal();
      } catch (e) { toast(errorText(e), 'error'); }
    };
  }
  if ($('#modal-comment-form')) {
    $('#modal-comment-form').onsubmit = async (e) => {
      e.preventDefault();
      const ta = $('#modal-comment');
      const content = ta.value.trim();
      if (!content) { toast('请输入评论内容', 'warn'); return; }
      try {
        await api('/posts/' + encodeURIComponent(post.id) + '/comments', { method: 'POST', body: { content } });
        toast('评论成功', 'success');
        await refreshModal(post.id);
      } catch (err) { toast(errorText(err), 'error'); }
    };
  }
}

// ---------- chats ----------
async function loadChats(silent = false) {
  try {
    const d = await api('/chats');
    state.chats = d.chats || [];
  } catch (e) {
    if (!silent) throw e;
  }
}

async function loadGroups(silent = false) {
  try {
    const d = await api('/groups');
    state.groups = d.groups || [];
  } catch (e) {
    if (!silent) throw e;
  }
}

function maxId(list) {
  let m = 0;
  for (const x of list || []) m = Math.max(m, Number(x.id) || 0);
  return m;
}

function appendMessages(target, list) {
  let added = false;
  for (const m of list || []) {
    const id = Number(m.id) || 0;
    if (id > target.lastId) {
      target.messages.push(m);
      target.lastId = id;
      added = true;
    }
  }
  return added;
}

function chatListHtml() {
  if (state.chatTab === 'private') {
    if (!state.chats.length) return `<div class="empty">暂无私聊会话</div>`;
    return state.chats.map((c) => `<button class="chat-item ${state.activeChat.uid === c.uid ? 'active' : ''}" data-chat-uid="${esc(c.uid)}" data-chat-name="${esc(c.username)}">
      <div class="chat-item-title"><span>${esc(c.username)} ${rolePlate(c.role, 'sm')}</span>${Number(c.unread) > 0 ? `<span class="badge new">${Number(c.unread)} 新</span>` : ''}</div>
      <div class="chat-item-sub">${esc(c.uid)} · ${esc(c.last_message || '')}</div>
    </button>`).join('');
  }
  if (!state.groups.length) return `<div class="empty">暂无群聊</div>`;
  return state.groups.map((g) => `<button class="chat-item ${String(state.activeGroup.id) === String(g.id) ? 'active' : ''}" data-group-id="${Number(g.id)}" data-group-name="${esc(g.name)}">
    <div class="chat-item-title"><span>${esc(g.name)}</span><span class="badge">${Number(g.member_count) || 0} 人</span></div>
    <div class="chat-item-sub">#${Number(g.id)} · ${esc(g.last_message || '暂无消息')}</div>
  </button>`).join('');
}

function messagesHtml(list) {
  if (!list || !list.length) return `<div class="empty">还没有消息，发送第一条吧。</div>`;
  return list.map((m) => `<div class="msg ${m.mine ? 'mine' : ''}">
    <div class="msg-head"><span>${m.mine ? '我' : esc(m.username || m.uid || '')}</span>${rolePlate(m.role, 'sm')}<span>${fmtTime(m.created_at)}</span></div>
    <div class="md">${renderMarkdown(m.content)}</div>
  </div>`).join('');
}

function chatPanelHtml() {
  if (state.chatTab === 'private') {
    if (!state.activeChat.uid) return `<div class="chat-empty">选择一个会话，或在左侧输入 UID 开始私聊</div>`;
    return `<div class="chat-head">
        <div><span class="title">${esc(state.activeChat.username || state.activeChat.uid)}</span> <span class="uid">${esc(state.activeChat.uid)}</span></div>
        <span class="hint">每 2.5 秒自动刷新</span>
      </div>
      <div class="messages" id="messages">${messagesHtml(state.activeChat.messages)}</div>
      <form class="chat-form" id="chat-form">
        <input class="input grow" id="chat-input" maxlength="1000" placeholder="输入消息，支持 Markdown..." autocomplete="off">
        <button class="btn primary" type="submit">发送</button>
      </form>`;
  }
  if (!state.activeGroup.id) return `<div class="chat-empty">选择一个群聊，或在左侧创建新群</div>`;
  const chips = state.activeGroup.members.length
    ? state.activeGroup.members.map((m) => `<span class="chip">${esc(m.username)} ${rolePlate(m.user_role, 'sm')}${m.role === 'owner' ? ' (群主)' : ''} <span class="uid">${esc(m.uid)}</span></span>`).join('')
    : `<span class="hint">暂无成员信息</span>`;
  return `<div class="chat-head">
      <div><span class="title">${esc(state.activeGroup.name)}</span> <span class="uid">#${Number(state.activeGroup.id)}</span></div>
      <div class="row"><span class="hint">成员 ${state.activeGroup.members.length}</span><button class="btn danger sm" id="group-leave">退出群聊</button></div>
    </div>
    <div class="member-chips">${chips}</div>
    <div class="group-bar">
      <input class="input" id="group-member-uid" placeholder="成员 UID" autocomplete="off">
      <button class="btn sm" id="group-add-btn">添加成员</button>
      <button class="btn sm ghost" id="group-remove-btn">移除成员</button>
    </div>
    <div class="messages" id="messages">${messagesHtml(state.activeGroup.messages)}</div>
    <form class="chat-form" id="chat-form">
      <input class="input grow" id="chat-input" maxlength="1000" placeholder="发送群消息，支持 Markdown..." autocomplete="off">
      <button class="btn primary" type="submit">发送</button>
    </form>`;
}

function renderChats() {
  main.onclick = null;
  main.innerHTML = `<div class="page-head">
      <div>
        <div class="kicker">CHAT / PRIVATE &amp; GROUPS</div>
        <h1>聊天<em>室</em></h1>
        <p>私聊和群聊消息支持 Markdown，并自动刷新。群聊可添加成员或退出。</p>
      </div>
      <div class="row">
        <div class="tabs">
          <button class="tab ${state.chatTab === 'private' ? 'active' : ''}" data-chattab="private">私聊</button>
          <button class="tab ${state.chatTab === 'groups' ? 'active' : ''}" data-chattab="groups">群聊</button>
        </div>
        <button class="btn ghost sm" id="chat-refresh">刷新</button>
      </div>
    </div>
    <div class="chat-layout">
      <aside class="card chat-sidebar">
        <div class="sidebar-head">${state.chatTab === 'private'
          ? `<div class="row"><input id="new-chat-uid" class="input grow" placeholder="对方 UID"><button class="btn primary sm" id="new-chat-btn">开始私聊</button></div>`
          : `<div class="row"><input id="new-group-name" class="input grow" maxlength="40" placeholder="新群名称"><button class="btn primary sm" id="new-group-btn">创建群聊</button></div>`}</div>
        <div id="chat-list" class="chat-list">${chatListHtml()}</div>
      </aside>
      <section class="card chat-panel" id="chat-panel">${chatPanelHtml()}</section>
    </div>`;

  $$('[data-chattab]').forEach((b) => {
    b.onclick = () => {
      state.chatTab = b.dataset.chattab;
      renderChats();
    };
  });
  $('#chat-refresh').onclick = async () => {
    try {
      if (state.chatTab === 'private') await loadChats();
      else await loadGroups();
      renderChats();
    } catch (e) {
      renderErrorState('聊天加载失败', errorText(e), () => setView('chats'));
    }
  };
  const list = $('#chat-list');
  if (list) {
    list.onclick = (e) => {
      const btn = e.target.closest('button.chat-item');
      if (!btn) return;
      if (btn.dataset.chatUid) openPrivate(btn.dataset.chatUid, btn.dataset.chatName || btn.dataset.chatUid);
      else if (btn.dataset.groupId) openGroup(Number(btn.dataset.groupId), btn.dataset.groupName);
    };
  }
  const newChatBtn = $('#new-chat-btn');
  if (newChatBtn) {
    newChatBtn.onclick = () => {
      const uid = ($('#new-chat-uid').value || '').trim().toUpperCase();
      if (!uid) { toast('请输入对方 UID', 'warn'); return; }
      state.chatTab = 'private';
      openPrivate(uid, uid);
    };
  }
  const newGroupBtn = $('#new-group-btn');
  if (newGroupBtn) {
    newGroupBtn.onclick = async () => {
      const name = ($('#new-group-name').value || '').trim();
      if (!name) { toast('请输入群名称', 'warn'); return; }
      try {
        const d = await api('/groups', { method: 'POST', body: { name } });
        toast('群聊已创建', 'success');
        await loadGroups();
        state.chatTab = 'groups';
        await openGroup(d.id, d.name);
      } catch (e) { toast(errorText(e), 'error'); }
    };
  }
  const form = $('#chat-form');
  if (form) {
    form.onsubmit = async (e) => {
      e.preventDefault();
      await sendChatMessage();
    };
  }
  const addBtn = $('#group-add-btn');
  if (addBtn) {
    addBtn.onclick = async () => {
      const uid = ($('#group-member-uid').value || '').trim().toUpperCase();
      if (!uid) { toast('请输入成员 UID', 'warn'); return; }
      try {
        await api('/groups/' + encodeURIComponent(state.activeGroup.id) + '/members/add', { method: 'POST', body: { uid } });
        toast('成员已添加', 'success');
        await loadGroupDetail(state.activeGroup.id);
        await loadGroups(true);
        renderChats();
      } catch (e) { toast(errorText(e), 'error'); }
    };
  }
  const removeBtn = $('#group-remove-btn');
  if (removeBtn) {
    removeBtn.onclick = async () => {
      const uid = ($('#group-member-uid').value || '').trim().toUpperCase();
      if (!uid) { toast('请输入成员 UID', 'warn'); return; }
      try {
        await api('/groups/' + encodeURIComponent(state.activeGroup.id) + '/members/remove', { method: 'POST', body: { uid } });
        toast('成员已移除', 'success');
        await loadGroupDetail(state.activeGroup.id);
        await loadGroups(true);
        renderChats();
      } catch (e) { toast(errorText(e), 'error'); }
    };
  }
  const leaveBtn = $('#group-leave');
  if (leaveBtn) {
    leaveBtn.onclick = async () => {
      if (!window.confirm('确定退出这个群聊吗？')) return;
      try {
        await api('/groups/' + encodeURIComponent(state.activeGroup.id) + '/leave', { method: 'POST', body: {} });
        state.activeGroup = { id: null, name: '', messages: [], lastId: 0, members: [] };
        toast('已退出群聊', 'success');
        await loadGroups();
        renderChats();
      } catch (e) { toast(errorText(e), 'error'); }
    };
  }
  const msgs = $('#messages');
  if (msgs) msgs.scrollTop = msgs.scrollHeight;
}

async function openPrivate(uid, username) {
  state.activeChat = { uid, username: username || uid, messages: [], lastId: 0 };
  renderChats();
  try {
    const d = await api('/private/' + encodeURIComponent(uid) + '/messages?limit=100');
    state.activeChat.messages = d.messages || [];
    state.activeChat.lastId = maxId(state.activeChat.messages);
    for (let i = state.activeChat.messages.length - 1; i >= 0; i--) {
      const m = state.activeChat.messages[i];
      if (!m.mine && m.username) { state.activeChat.username = m.username; break; }
    }
    await loadChats(true);
    renderChats();
  } catch (e) {
    toast(errorText(e), 'error');
    renderChats();
  }
}

async function loadGroupDetail(id) {
  try {
    const detail = await api('/groups/' + encodeURIComponent(id));
    if (String(state.activeGroup.id) === String(id)) {
      state.activeGroup.name = detail.group.name;
      state.activeGroup.members = detail.group.members || [];
    }
  } catch (e) { toast(errorText(e), 'error'); }
}

async function openGroup(id, name) {
  state.activeGroup = { id, name: name || ('#' + id), messages: [], lastId: 0, members: [] };
  renderChats();
  try {
    const [detail, msgs] = await Promise.all([
      api('/groups/' + encodeURIComponent(id)),
      api('/groups/' + encodeURIComponent(id) + '/messages?limit=100'),
    ]);
    state.activeGroup.name = detail.group.name;
    state.activeGroup.members = detail.group.members || [];
    state.activeGroup.messages = msgs.messages || [];
    state.activeGroup.lastId = maxId(state.activeGroup.messages);
    await loadGroups(true);
    renderChats();
  } catch (e) {
    toast(errorText(e), 'error');
    renderChats();
  }
}

async function sendChatMessage() {
  const input = $('#chat-input');
  if (!input) return;
  const text = input.value.trim();
  if (!text) { toast('请输入消息内容', 'warn'); return; }
  try {
    if (state.chatTab === 'private') {
      if (!state.activeChat.uid) return;
      await api('/private/' + encodeURIComponent(state.activeChat.uid) + '/messages', { method: 'POST', body: { content: text } });
    } else {
      if (!state.activeGroup.id) return;
      await api('/groups/' + encodeURIComponent(state.activeGroup.id) + '/messages', { method: 'POST', body: { content: text } });
    }
    input.value = '';
    await pollActiveMessages();
    if (state.chatTab === 'private') await loadChats(true);
    else await loadGroups(true);
    updateMessagesDom();
    updateSidebar();
  } catch (e) {
    toast(errorText(e), 'error');
  }
}

async function pollActiveMessages() {
  if (state.chatTab === 'private' && state.activeChat.uid) {
    const d = await api('/private/' + encodeURIComponent(state.activeChat.uid) + '/messages?after=' + state.activeChat.lastId);
    return appendMessages(state.activeChat, d.messages);
  }
  if (state.chatTab === 'groups' && state.activeGroup.id) {
    const d = await api('/groups/' + encodeURIComponent(state.activeGroup.id) + '/messages?after=' + state.activeGroup.lastId);
    return appendMessages(state.activeGroup, d.messages);
  }
  return false;
}

function updateMessagesDom() {
  const el = $('#messages');
  if (!el) return;
  const active = state.chatTab === 'private' ? state.activeChat : state.activeGroup;
  el.innerHTML = messagesHtml(active.messages);
  el.scrollTop = el.scrollHeight;
}

function updateSidebar() {
  const el = $('#chat-list');
  if (el) el.innerHTML = chatListHtml();
}

async function pollTick() {
  if (!isLoggedIn() || state.view !== 'chats') return;
  try {
    const added = await pollActiveMessages();
    if (added) updateMessagesDom();
    if (state.chatTab === 'private') await loadChats(true);
    else await loadGroups(true);
    updateSidebar();
  } catch { /* ignore poll errors */ }
}

function startPolling() {
  stopPolling();
  if (state.view === 'chats' && isLoggedIn()) pollTimer = setInterval(pollTick, 2500);
}

function stopPolling() {
  if (pollTimer) { clearInterval(pollTimer); pollTimer = null; }
}

// ---------- friends ----------
async function loadFriends() {
  const d = await api('/friends');
  state.friendData = {
    friends: d.friends || [],
    incoming: d.incoming || [],
    outgoing: d.outgoing || [],
  };
}

function renderFriends() {
  main.onclick = null;
  const { friends, incoming, outgoing } = state.friendData;
  let searchHtml = '';
  if (state.friendSearchUsers !== null) {
    if (!state.friendSearchUsers.length) {
      searchHtml = `<div class="empty" style="margin-top:12px">没有找到用户</div>`;
    } else {
      searchHtml = `<div class="search-results list">${state.friendSearchUsers.map((u) => `<div class="list-item">
        <div class="who"><div class="name">${esc(u.username)} ${rolePlate(u.role)}</div><div class="uid">${esc(u.uid)}</div></div>
        <button class="btn primary sm" data-add-friend="${esc(u.uid)}">加好友</button>
      </div>`).join('')}</div>`;
    }
  }
  const friendItem = (u, action, label, cls = '') => `<div class="list-item">
      <div class="who"><div class="name">${esc(u.username)} ${rolePlate(u.role)}</div><div class="uid">${esc(u.uid)}</div></div>
      <button class="btn sm ${cls}" data-friend-action="${action}" data-uid="${esc(u.uid)}">${label}</button>
    </div>`;
  main.innerHTML = `<div class="page-head">
      <div>
        <div class="kicker">SOCIAL GRAPH / FRIENDS</div>
        <h1>好友<em>名单</em></h1>
        <p>通过唯一的账号名或 UID 搜索用户并发送申请。好友可以查看彼此的“仅好友可见”动态。</p>
      </div>
    </div>
    <div class="grid-2">
      <section class="card panel">
        <h3>添加好友</h3>
        <form id="friend-search-form" class="row">
          <input id="friend-search" class="input grow" placeholder="搜索账号名或 UID" value="${esc(state.friendSearchQuery)}">
          <button class="btn primary" type="submit">搜索</button>
        </form>
        ${searchHtml}
        <p class="hint" style="margin-top:10px">账号名唯一；请核对 UID 后再发送好友申请。</p>
      </section>
      <section class="card panel">
        <h3>我的好友 (${friends.length})</h3>
        <div class="list">${friends.length ? friends.map((f) => `<div class="list-item">
          <div class="who"><div class="name">${esc(f.username)} ${rolePlate(f.role)}</div><div class="uid">${esc(f.uid)}</div></div>
          <div class="row">
            <button class="btn blue sm" data-message-friend="${esc(f.uid)}" data-message-name="${esc(f.username)}">发消息</button>
            <button class="btn danger sm" data-friend-action="remove" data-uid="${esc(f.uid)}">删除</button>
          </div>
        </div>`).join('') : '<div class="empty">还没有好友</div>'}</div>
      </section>
      <section class="card panel">
        <h3>收到的申请 (${incoming.length})</h3>
        <div class="list">${incoming.length ? incoming.map((r) => `<div class="list-item">
          <div class="who"><div class="name">${esc(r.username)} ${rolePlate(r.role)}</div><div class="uid">${esc(r.uid)}</div></div>
          <div class="row"><button class="btn primary sm" data-friend-action="accept" data-uid="${esc(r.uid)}">接受</button><button class="btn danger sm" data-friend-action="reject" data-uid="${esc(r.uid)}">拒绝</button></div>
        </div>`).join('') : '<div class="empty">没有待处理的申请</div>'}</div>
      </section>
      <section class="card panel">
        <h3>已发送的申请 (${outgoing.length})</h3>
        <div class="list">${outgoing.length ? outgoing.map((r) => friendItem(r, 'cancel', '取消')).join('') : '<div class="empty">没有等待通过的申请</div>'}</div>
      </section>
    </div>`;

  $('#friend-search-form').onsubmit = async (e) => {
    e.preventDefault();
    const q = ($('#friend-search').value || '').trim();
    if (!q) { toast('请输入账号名或 UID', 'warn'); return; }
    try {
      const d = await api('/users?q=' + encodeURIComponent(q));
      state.friendSearchQuery = q;
      state.friendSearchUsers = d.users || [];
      renderFriends();
    } catch (err) { toast(errorText(err), 'error'); }
  };
  main.onclick = async (e) => {
    const msgBtn = e.target.closest('[data-message-friend]');
    if (msgBtn) {
      state.chatTab = 'private';
      state.pendingChat = {
        uid: msgBtn.dataset.messageFriend,
        username: msgBtn.dataset.messageName || msgBtn.dataset.messageFriend,
      };
      setView('chats');
      return;
    }
    const add = e.target.closest('[data-add-friend]');
    if (add) {
      try {
        const d = await api('/friends/request', { method: 'POST', body: { uid: add.dataset.addFriend } });
        const msg = d.status === 'accepted' ? '对方已同意，成为好友' : (d.status === 'friends' ? '已经是好友' : '好友申请已发送');
        toast(msg, 'success');
        state.feedFriends = null;
        await loadFriends();
        renderFriends();
      } catch (err) { toast(errorText(err), 'error'); }
      return;
    }
    const btn = e.target.closest('[data-friend-action]');
    if (!btn) return;
    const path = '/friends/' + btn.dataset.friendAction;
    try {
      await api(path, { method: 'POST', body: { uid: btn.dataset.uid } });
      toast('操作成功', 'success');
      state.feedFriends = null;
      await loadFriends();
      renderFriends();
    } catch (err) { toast(errorText(err), 'error'); }
  };
}

// ---------- blacklist ----------
async function loadBlocks() {
  const [d, settings] = await Promise.all([api('/blocks'), api('/settings')]);
  state.blocks = d.blocks || [];
  state.hideBlockedPublic = !!settings.hide_blocked_public;
}

function renderBlocks() {
  main.onclick = null;
  let searchHtml = '';
  if (state.blockSearchUsers !== null) {
    if (!state.blockSearchUsers.length) searchHtml = `<div class="empty" style="margin-top:12px">没有找到用户</div>`;
    else searchHtml = `<div class="search-results list">${state.blockSearchUsers.map((u) => `<div class="list-item">
      <div class="who"><div class="name">${esc(u.username)} ${rolePlate(u.role)}</div><div class="uid">${esc(u.uid)}</div></div>
      <button class="btn danger sm" data-block-add="${esc(u.uid)}">拉黑</button>
    </div>`).join('')}</div>`;
  }
  main.innerHTML = `<div class="page-head">
      <div>
        <div class="kicker">SAFETY / BLACKLIST</div>
        <h1>黑名<em>单</em></h1>
        <p>默认屏蔽黑名单用户：双方互相看不到动态，且不能评论、点赞、私聊或发送好友申请。</p>
      </div>
    </div>
    <section class="card panel block-setting-panel">
      <div class="setting-row">
        <div>
          <div class="kicker">BLACKLIST / PUBLIC FEED SETTING</div>
          <h3>全服动态页屏蔽黑名单用户</h3>
          <p class="hint">默认开启：开启后，「全服」动态页不会显示黑名单用户的公开动态。关闭后，全服页会显示其公开动态，但黑名单仍会阻止评论、点赞、私聊和好友申请，「全部」动态页仍默认屏蔽黑名单。</p>
        </div>
        <label class="switch" title="在全服动态页屏蔽黑名单用户">
          <input type="checkbox" id="hide-blocked-public" ${state.hideBlockedPublic ? 'checked' : ''}>
          <span class="switch-track"><span class="switch-thumb"></span></span>
        </label>
      </div>
    </section>
    <div class="grid-2">
      <section class="card panel">
        <h3>添加黑名单</h3>
        <form id="block-search-form" class="row">
          <input id="block-search" class="input grow" placeholder="搜索账号名或 UID" value="${esc(state.blockSearchQuery)}">
          <button class="btn primary" type="submit">搜索</button>
        </form>
        ${searchHtml}
        <p class="hint" style="margin-top:10px">账号名唯一；拉黑不会删除已有聊天记录，但会阻止之后的互动。</p>
      </section>
      <section class="card panel">
        <h3>黑名单 (${state.blocks.length})</h3>
        <div class="list">${state.blocks.length ? state.blocks.map((b) => `<div class="list-item">
          <div class="who"><div class="name">${esc(b.username)} ${rolePlate(b.role)}</div><div class="uid">${esc(b.uid)}</div></div>
          <button class="btn sm" data-unblock="${esc(b.uid)}">解除拉黑</button>
        </div>`).join('') : '<div class="empty">黑名单为空</div>'}</div>
      </section>
    </div>`;

  $('#block-search-form').onsubmit = async (e) => {
    e.preventDefault();
    const q = ($('#block-search').value || '').trim();
    if (!q) { toast('请输入账号名或 UID', 'warn'); return; }
    try {
      const d = await api('/users?q=' + encodeURIComponent(q));
      state.blockSearchQuery = q;
      state.blockSearchUsers = d.users || [];
      renderBlocks();
    } catch (err) { toast(errorText(err), 'error'); }
  };
  if ($('#hide-blocked-public')) {
    $('#hide-blocked-public').onchange = async (e) => {
      const checked = e.target.checked;
      try {
        const d = await api('/settings', { method: 'POST', body: { hide_blocked_public: checked } });
        state.hideBlockedPublic = !!d.hide_blocked_public;
        toast(state.hideBlockedPublic ? '已开启：全服页屏蔽黑名单用户' : '已关闭：全服页显示黑名单公开动态', 'success');
      } catch (err) {
        e.target.checked = !checked;
        toast(errorText(err), 'error');
      }
    };
  }
  main.onclick = async (e) => {
    const add = e.target.closest('[data-block-add]');
    if (add) {
      try {
        await api('/blocks/add', { method: 'POST', body: { uid: add.dataset.blockAdd } });
        toast('已拉黑', 'success');
        await loadBlocks();
        renderBlocks();
      } catch (err) { toast(errorText(err), 'error'); }
      return;
    }
    const un = e.target.closest('[data-unblock]');
    if (un) {
      try {
        await api('/blocks/remove', { method: 'POST', body: { uid: un.dataset.unblock } });
        toast('已解除拉黑', 'success');
        await loadBlocks();
        renderBlocks();
      } catch (err) { toast(errorText(err), 'error'); }
    }
  };
}

// ---------- account ----------
async function loadProfile() {
  const d = await api('/me');
  state.profile = d;
  if (state.user && d.role) {
    const role = normRole(d.role);
    if (state.user.role !== role || state.user.username !== d.username) {
      state.user.role = role;
      state.user.username = d.username;
      saveSession(state.user);
      updateChrome();
    }
  }
}

async function loadSetupStatus() {
  try {
    state.setupStatus = await api('/setup/status');
  } catch {
    state.setupStatus = null;
  }
}

function renderAccount() {
  main.onclick = null;
  if (!isLoggedIn()) {
    main.innerHTML = `<div class="page-head">
        <div>
          <div class="kicker">ACCOUNT / ACCESS</div>
          <h1>账号与<em>身份</em></h1>
          <p>登录与注册均使用弹窗完成。登录使用账号名 + 密码，忘记账号名时可用 UID 辅助验证。</p>
        </div>
      </div>
      <section class="card panel account-auth-landing">
        <div class="account-head">
          ${avatarHtml('?', 'lg c2')}
          <div>
            <h2>你正在以访客身份浏览</h2>
            <div class="uid">GUEST SESSION · READ ONLY</div>
          </div>
        </div>
        <p class="hint">访客可以查看全服公开动态和评论。登录后可以发布 Markdown 动态、评论、点赞、添加好友、私聊和群聊。</p>
        <div class="auth-option-grid">
          <div class="auth-option sun">
            <div class="kicker">RETURNING</div>
            <h3>登录</h3>
            <p>使用账号名 + 密码登录；如果忘记账号名，可在弹窗中切换到 UID + 密码辅助登录。</p>
            <button class="btn" data-open-auth="login">打开登录弹窗</button>
          </div>
          <div class="auth-option mint">
            <div class="kicker">NEW HERE</div>
            <h3>注册</h3>
            <p>账号名唯一。注册后会分配唯一 UID，作为忘记账号名时的辅助登录凭证。</p>
            <button class="btn primary" data-open-auth="register">打开注册弹窗</button>
          </div>
        </div>
      </section>`;
    return;
  }

  const p = state.profile || { uid: state.user.uid, username: state.user.username, role: state.user.role, friends: 0, pending_friends: 0, blocks: 0 };
  const role = normRole(p.role);
  const needsOwner = state.setupStatus && state.setupStatus.needs_owner && state.setupStatus.owner_code_configured;
  const ownerCard = needsOwner
    ? `<section class="card panel owner-card">
        <div class="kicker">OWNER SETUP / ONE-TIME</div>
        <h3 style="margin:6px 0 4px">激活 Owner 组</h3>
        <p class="hint">当前还没有 Owner。输入 Owner 激活码，将当前账号提升为 Owner，即可在后台调整其他用户的 User / Admin / Owner 铭牌。</p>
        <form id="owner-claim-form" class="row" style="margin-top:10px">
          <input id="owner-code" class="input grow" placeholder="Owner 激活码">
          <button class="btn primary" type="submit">激活 Owner</button>
        </form>
      </section>`
    : '';
  main.innerHTML = `<div class="page-head">
      <div>
        <div class="kicker">ACCOUNT / PROFILE</div>
        <h1>我的<em>账号</em></h1>
        <p>账号名唯一；UID 唯一且不可修改，可用于忘记账号名时的辅助登录。</p>
      </div>
    </div>
    <div class="account-stack">
    <section class="card panel account-card">
      <div class="account-head">
        ${avatarHtml(p.username, 'lg')}
        <div>
          <h2>${esc(p.username)} ${rolePlate(role)}</h2>
          <div class="uid">UID: ${esc(p.uid)} · ${role} 组</div>
        </div>
      </div>
      <div class="profile-stats">
        <div class="stat"><b>${Number(p.friends) || 0}</b><span>好友</span></div>
        <div class="stat"><b>${Number(p.pending_friends) || 0}</b><span>待处理申请</span></div>
        <div class="stat"><b>${Number(p.blocks) || 0}</b><span>黑名单</span></div>
      </div>
      <form id="rename-form" class="row">
        <input id="rename-input" class="input grow" maxlength="32" value="${esc(p.username)}" placeholder="新账号名">
        <button class="btn" type="submit">修改账号名</button>
      </form>
      <p class="hint" style="margin-top:9px">账号名唯一且不区分大小写重复；修改后需使用新账号名登录，UID 保持不变。</p>
      <div class="row" style="margin-top:14px">
        ${hasAdminRole() ? '<button class="btn sun" id="account-admin-btn">进入管理后台</button>' : ''}
        <button class="btn danger" id="account-logout">退出登录</button>
      </div>
    </section>
    ${ownerCard}
    </div>`;
  $('#rename-form').onsubmit = async (e) => {
    e.preventDefault();
    const username = ($('#rename-input').value || '').trim();
    if (!username) { toast('请输入新账号名', 'warn'); return; }
    try {
      const d = await api('/me/rename', { method: 'POST', body: { username } });
      state.user.username = d.username;
      saveSession(state.user);
      updateChrome();
      await loadProfile();
      renderAccount();
      toast('账号名已修改', 'success');
    } catch (err) { toast(errorText(err), 'error'); }
  };
  $('#account-logout').onclick = () => logoutUser();
  if ($('#account-admin-btn')) $('#account-admin-btn').onclick = () => setView('admin');
  if ($('#owner-claim-form')) {
    $('#owner-claim-form').onsubmit = async (e) => {
      e.preventDefault();
      const code = ($('#owner-code').value || '').trim();
      if (!code) { toast('请输入 Owner 激活码', 'warn'); return; }
      try {
        const d = await api('/admin/claim-owner', { method: 'POST', body: { code } });
        state.user.role = normRole(d.role);
        saveSession(state.user);
        updateChrome();
        await Promise.all([loadProfile(), loadSetupStatus()]);
        renderAccount();
        toast('已激活 Owner 组，管理后台已解锁', 'success', 4000);
      } catch (err) { toast(errorText(err), 'error'); }
    };
  }
}

// ---------- admin console ----------
async function loadAdminTab() {
  const admin = state.admin;
  try {
    if (admin.tab === 'users') {
      const q = admin.userQuery ? '&q=' + encodeURIComponent(admin.userQuery) : '';
      const d = await api('/admin/users?limit=100' + q);
      admin.users = d.users || [];
    } else if (admin.tab === 'posts') {
      const q = admin.postQuery ? '&q=' + encodeURIComponent(admin.postQuery) : '';
      const d = await api('/admin/posts?limit=100' + q);
      admin.posts = d.posts || [];
    } else {
      const q = admin.commentQuery ? '&q=' + encodeURIComponent(admin.commentQuery) : '';
      const d = await api('/admin/comments?limit=100' + q);
      admin.comments = d.comments || [];
    }
  } catch (e) {
    toast(errorText(e), 'error');
  }
}

async function loadAdminData() {
  const admin = state.admin;
  admin.loading = true;
  try {
    const [statsResp, , statusResp] = await Promise.all([
      api('/admin/stats'),
      loadAdminTab(),
      api('/admin/status'),
    ]);
    admin.stats = statsResp.stats || null;
    admin.status = statusResp.status || null;
    admin.settings = statusResp.settings || null;
  } catch (e) {
    throw e;
  } finally {
    admin.loading = false;
  }
}

function adminUserRow(u) {
  const isOwner = normRole(state.user.role) === 'Owner';
  const isSelf = u.uid === state.user.uid;
  const role = normRole(u.role);
  let actions;
  if (isOwner && !isSelf) {
    actions = ['User', 'Admin'].map((r) =>
      `<button class="btn sm ${r === role ? 'sun active' : ''}" data-admin-role="${esc(u.uid)}" data-role="${r}">${r}</button>`
    ).join('') + '<span class="hint">Owner 仅唯一</span>';
  } else if (isSelf) {
    actions = `<span class="hint">当前账号 · ${role}</span>`;
  } else {
    actions = `<span class="hint">仅 Owner 可调整铭牌</span>`;
  }
  return `<div class="admin-row">
    <div class="who admin-who">
      ${avatarHtml(u.username, 'sm')}
      <div>
        <div class="name">${esc(u.username)} ${rolePlate(role)}</div>
        <div class="uid">${esc(u.uid)} · 注册 ${fmtTime(u.created_at)}</div>
        <div class="hint">动态 ${Number(u.posts) || 0} · 评论 ${Number(u.comments) || 0} · 好友 ${Number(u.friends) || 0}</div>
      </div>
    </div>
    <div class="admin-actions">${actions}</div>
  </div>`;
}

function adminTabHtml() {
  const admin = state.admin;
  if (admin.tab === 'users') {
    return `<div class="row" style="margin-bottom:12px">
        <form id="admin-user-search" class="row grow">
          <input id="admin-user-q" class="input grow" placeholder="搜索账号名或 UID" value="${esc(admin.userQuery)}">
          <button class="btn primary sm" type="submit">搜索</button>
        </form>
      </div>
      <div class="list">${admin.users.length ? admin.users.map(adminUserRow).join('') : '<div class="empty">没有用户</div>'}</div>`;
  }
  if (admin.tab === 'posts') {
    return `<form id="admin-post-search" class="row" style="margin-bottom:12px">
        <input id="admin-post-q" class="input grow" placeholder="搜索动态内容、账号名或 UID" value="${esc(admin.postQuery)}">
        <button class="btn primary sm" type="submit">搜索</button>
      </form>
      <div class="list">${admin.posts.length ? admin.posts.map((p) => `<div class="admin-row">
        <div class="grow">
          <div class="admin-row-head">
            <strong>${esc(p.username)}</strong> ${rolePlate(p.role)} <span class="uid">${esc(p.uid)}</span>
            ${visBadgeHtml(p)}
            <span class="hint">#${Number(p.id)} · ${fmtTime(p.created_at)}</span>
          </div>
          <div class="md admin-content">${renderMarkdown(p.content)}</div>
          <div class="hint">赞 ${Number(p.like_count) || 0} · 评论 ${Number(p.comment_count) || 0}</div>
        </div>
        <div class="admin-actions"><button class="btn danger sm" data-admin-delete-post="${Number(p.id)}">删除动态</button></div>
      </div>`).join('') : '<div class="empty">没有动态</div>'}</div>`;
  }
  return `<form id="admin-comment-search" class="row" style="margin-bottom:12px">
      <input id="admin-comment-q" class="input grow" placeholder="搜索评论内容、账号名或 UID" value="${esc(admin.commentQuery)}">
      <button class="btn primary sm" type="submit">搜索</button>
    </form>
    <div class="list">${admin.comments.length ? admin.comments.map((c) => `<div class="admin-row">
      <div class="grow">
        <div class="admin-row-head">
          <strong>${esc(c.username)}</strong> ${rolePlate(c.role)} <span class="uid">${esc(c.uid)}</span>
          <span class="hint">评论 #${Number(c.id)} · 动态 #${Number(c.post_id)} · ${fmtTime(c.created_at)}</span>
        </div>
        <div class="md admin-content">${renderMarkdown(c.content)}</div>
      </div>
      <div class="admin-actions"><button class="btn danger sm" data-admin-delete-comment="${Number(c.id)}">删除评论</button></div>
    </div>`).join('') : '<div class="empty">没有评论</div>'}</div>`;
}

function renderAdmin() {
  main.onclick = null;
  if (!hasAdminRole()) { renderForbidden('需要 Admin 或 Owner 组权限才能进入管理后台'); return; }
  const admin = state.admin;
  const s = admin.stats || {};
  const server = admin.status || {};
  const online = server.online !== false && server.db_ok !== false;
  const errCount = Number(server.error_count) || 0;
  const maxIp = admin.settings ? Number(admin.settings.max_accounts_per_ip) : 2;
  const statCard = (num, label) => `<div class="admin-stat"><b>${Number(num) || 0}</b><span>${label}</span></div>`;
  main.innerHTML = `<div class="page-head">
      <div>
        <div class="kicker">ADMIN CONSOLE / ${normRole(state.user.role)} PLATE</div>
        <h1>管理<em>后台</em></h1>
        <p>查看服务器状态与站点统计、调整注册限制和用户铭牌，并处理动态与评论。</p>
      </div>
      <div class="row">
        ${rolePlate(state.user.role)}
        <button class="btn ghost sm" id="admin-refresh">刷新</button>
      </div>
    </div>
    <section class="card panel admin-server-panel">
      <div class="server-panel-grid">
        <div class="server-runtime">
          <div class="kicker">SERVER / RUNTIME</div>
          <h3>服务器状态</h3>
          <div class="status-line">
            <span class="status-dot ${online ? 'online' : 'error'}"></span>
            <strong>${online ? '运行正常' : '服务异常'}</strong>
            <span class="badge ${online ? 'friends' : 'new'}">${online ? 'ONLINE' : 'ERROR'}</span>
          </div>
          <div class="status-meta">数据库：${server.db_ok !== false ? '正常' : '无法连接'} · 延迟 ${Number(server.db_latency_ms) || 0} ms · 检查时间 ${fmtTime(server.now || Date.now())}</div>
          <div class="status-meta">${errCount > 0
            ? `运行期间记录到 ${errCount} 次错误${server.last_error_at ? ' · 最近 ' + fmtTime(server.last_error_at) : ''}${server.last_error_message ? ' · ' + esc(server.last_error_message) : ''}${server.last_error_path ? ' (' + esc(server.last_error_path) + ')' : ''}`
            : '运行期间没有记录到错误'}</div>
          <div class="hint">运行时：${esc(server.runtime || 'Cloudflare Workers + D1')} · 服务：${esc(server.service || 'minios-chat')}</div>
        </div>
        <div class="server-settings">
          <div class="kicker">REGISTRATION / IP LIMIT</div>
          <h3>同 IP 注册数量限制</h3>
          <p class="hint">默认每个 IP 最多注册 2 个账号；设为 0 表示不限制。</p>
          <form id="admin-ip-limit-form" class="row">
            <input id="admin-ip-limit" type="number" class="input" min="0" max="1000" step="1" style="width:120px" value="${maxIp}">
            <button class="btn primary sm" type="submit">保存限制</button>
          </form>
        </div>
      </div>
    </section>
    <div class="admin-stats">
      ${statCard(s.users, '用户')}
      ${statCard(s.posts, '动态')}
      ${statCard(s.comments, '评论')}
      ${statCard(s.likes, '点赞')}
      ${statCard(s.groups, '群聊')}
      ${statCard(s.private_messages, '私信')}
      ${statCard(s.group_messages, '群消息')}
      ${statCard(s.friendships, '好友关系')}
    </div>
    <div class="tabs admin-tabs">
      <button class="tab ${admin.tab === 'users' ? 'active' : ''}" data-admin-tab="users">用户管理</button>
      <button class="tab ${admin.tab === 'posts' ? 'active' : ''}" data-admin-tab="posts">动态管理</button>
      <button class="tab ${admin.tab === 'comments' ? 'active' : ''}" data-admin-tab="comments">评论管理</button>
    </div>
    <section class="card panel admin-panel" id="admin-panel">${adminTabHtml()}</section>`;

  $('#admin-ip-limit-form').onsubmit = async (e) => {
    e.preventDefault();
    const raw = $('#admin-ip-limit').value;
    const max = Number(raw);
    if (!Number.isInteger(max) || max < 0 || max > 1000) {
      toast('请输入 0-1000 之间的整数（0 表示不限制）', 'warn');
      return;
    }
    try {
      const d = await api('/admin/settings', { method: 'POST', body: { max_accounts_per_ip: max } });
      state.admin.settings = d.settings;
      toast('已保存：每个 IP 最多注册 ' + max + ' 个账号' + (max === 0 ? '（不限制）' : ''), 'success');
    } catch (err) { toast(errorText(err), 'error'); }
  };

  $('#admin-refresh').onclick = async () => {
    try {
      await loadAdminData();
      renderAdmin();
      toast('后台数据已刷新', 'success');
    } catch (e) {
      renderErrorState('后台加载失败', errorText(e), () => setView('admin'));
    }
  };
  $$('[data-admin-tab]').forEach((b) => {
    b.onclick = async () => {
      if (state.admin.tab === b.dataset.adminTab) return;
      state.admin.tab = b.dataset.adminTab;
      await loadAdminTab();
      renderAdmin();
    };
  });
  if ($('#admin-user-search')) {
    $('#admin-user-search').onsubmit = async (e) => {
      e.preventDefault();
      state.admin.userQuery = ($('#admin-user-q').value || '').trim();
      await loadAdminTab();
      renderAdmin();
    };
  }
  if ($('#admin-post-search')) {
    $('#admin-post-search').onsubmit = async (e) => {
      e.preventDefault();
      state.admin.postQuery = ($('#admin-post-q').value || '').trim();
      await loadAdminTab();
      renderAdmin();
    };
  }
  if ($('#admin-comment-search')) {
    $('#admin-comment-search').onsubmit = async (e) => {
      e.preventDefault();
      state.admin.commentQuery = ($('#admin-comment-q').value || '').trim();
      await loadAdminTab();
      renderAdmin();
    };
  }
  main.onclick = async (e) => {
    const roleBtn = e.target.closest('[data-admin-role]');
    if (roleBtn) {
      try {
        const d = await api('/admin/users/role', {
          method: 'POST',
          body: { uid: roleBtn.dataset.adminRole, role: roleBtn.dataset.role },
        });
        toast('已将 ' + d.username + ' 设为 ' + d.role + ' 组', 'success');
        await loadAdminData();
        renderAdmin();
      } catch (err) { toast(errorText(err), 'error'); }
      return;
    }
    const delPost = e.target.closest('[data-admin-delete-post]');
    if (delPost) {
      if (!window.confirm('确定删除这条动态及其评论/点赞吗？')) return;
      try {
        await api('/admin/posts/' + encodeURIComponent(delPost.dataset.adminDeletePost) + '/delete', { method: 'POST', body: {} });
        toast('动态已删除', 'success');
        await loadAdminData();
        renderAdmin();
      } catch (err) { toast(errorText(err), 'error'); }
      return;
    }
    const delComment = e.target.closest('[data-admin-delete-comment]');
    if (delComment) {
      if (!window.confirm('确定删除这条评论吗？')) return;
      try {
        await api('/admin/comments/' + encodeURIComponent(delComment.dataset.adminDeleteComment) + '/delete', { method: 'POST', body: {} });
        toast('评论已删除', 'success');
        await loadAdminData();
        renderAdmin();
      } catch (err) { toast(errorText(err), 'error'); }
    }
  };
}

// ---------- global bindings ----------
nav.addEventListener('click', (e) => {
  const btn = e.target.closest('[data-view]');
  if (btn) setView(btn.dataset.view);
});

$('#brand-home').onclick = () => setView('feed');

document.addEventListener('click', (e) => {
  const btn = e.target.closest('[data-open-auth]');
  if (!btn) return;
  e.preventDefault();
  openAuthModal(btn.dataset.openAuth === 'register' ? 'register' : 'login');
});

document.addEventListener('keydown', (e) => {
  if (e.key !== 'Escape') return;
  if (state.authModal) { closeAuthModal(); return; }
  if (state.modal) closeModal();
});

window.addEventListener('offline', () => {
  toast('网络已断开', 'warn');
  showOfflineOverlay();
});
window.addEventListener('online', () => {
  hideOfflineOverlay();
  toast('网络已恢复', 'success');
  refreshView();
});

updateChrome();
setView('feed');
if (navigator.onLine === false) showOfflineOverlay();

// Refresh role/name in the background so promoted accounts unlock the admin nav
// without blocking first paint.
if (isLoggedIn()) {
  api('/me').then((d) => {
    if (!isLoggedIn() || d.uid !== state.user.uid) return;
    const role = normRole(d.role);
    if (state.user.role !== role || state.user.username !== d.username) {
      state.user.role = role;
      state.user.username = d.username;
      saveSession(state.user);
      updateChrome();
    }
    state.profile = d;
  }).catch(() => { /* token may be stale; handled on next action */ });
}
