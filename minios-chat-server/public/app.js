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

function loadSession() {
  try {
    const raw = localStorage.getItem(SESSION_KEY);
    const s = raw ? JSON.parse(raw) : null;
    if (s && s.uid && s.token) return s;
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

function toast(msg, type = 'info') {
  const el = $('#toast');
  if (!el) return;
  el.textContent = msg;
  el.className = 'toast show ' + type;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { el.className = 'toast'; }, 2800);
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

function errorText(err) {
  return err && err.message ? err.message : String(err || '未知错误');
}

function isLoggedIn() { return !!(state.user && state.user.token); }

function applySession(data) {
  state.user = { uid: data.uid, username: data.username, token: data.token };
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
  stopPolling();
  updateChrome();
  setView('feed');
  toast('已退出登录');
}

function updateChrome() {
  const items = [
    ['feed', '动态'],
    ['chats', '聊天'],
    ['friends', '好友'],
    ['blocks', '黑名单'],
    ['account', '账号'],
  ];
  nav.innerHTML = items.map(([key, label]) =>
    `<button class="nav-btn ${state.view === key ? 'active' : ''}" data-view="${key}">${label}</button>`
  ).join('');
  if (isLoggedIn()) {
    pill.innerHTML = `<button class="pill" id="pill-account" title="账号"><span class="avatar sm">${esc(avatarChar(state.user.username))}</span><span>${esc(state.user.username)}</span><span class="uid">${esc(state.user.uid)}</span></button><button class="btn ghost sm" id="pill-logout">退出</button>`;
    $('#pill-account').onclick = () => setView('account');
    $('#pill-logout').onclick = () => logoutUser();
  } else {
    pill.innerHTML = `<span class="pill guest-pill">访客</span><button class="btn primary sm" id="pill-login">登录 / 注册</button>`;
    $('#pill-login').onclick = () => setView('account');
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
      await loadFeed();
      renderFeed();
    } else if (state.view === 'chats') {
      if (!isLoggedIn()) return renderGate('登录后可以查看私聊和群聊');
      await Promise.all([loadChats(), loadGroups()]);
      renderChats();
      startPolling();
    } else if (state.view === 'friends') {
      if (!isLoggedIn()) return renderGate('登录后可以管理好友');
      await loadFriends();
      renderFriends();
    } else if (state.view === 'blocks') {
      if (!isLoggedIn()) return renderGate('登录后可以管理黑名单');
      await loadBlocks();
      renderBlocks();
    } else if (state.view === 'account') {
      if (isLoggedIn()) await loadProfile();
      renderAccount();
    }
  } catch (e) {
    toast(errorText(e), 'error');
  }
}

function renderGate(message) {
  main.innerHTML = `<div class="card gate"><h2>需要登录</h2><p>${esc(message)}</p><button class="btn primary" id="gate-login">登录 / 注册</button></div>`;
  $('#gate-login').onclick = () => setView('account');
}

// ---------- feed ----------
async function loadFeed() {
  try {
    const d = await api('/posts?scope=' + encodeURIComponent(state.feedScope) + '&limit=50');
    state.posts = d.posts || [];
  } catch (e) {
    state.posts = [];
    toast(errorText(e), 'error');
  }
}

function postCardHtml(p) {
  const vis = p.visibility === 'friends' ? '好友可见' : '全服可见';
  return `<article class="card post" data-id="${Number(p.id)}">
    <div class="post-head">
      <div class="avatar">${esc(avatarChar(p.username))}</div>
      <div class="grow">
        <div class="post-author">${esc(p.username)} <span class="uid">${esc(p.uid)}</span></div>
        <div class="post-meta">
          <span class="badge ${p.visibility === 'friends' ? 'friends' : 'public'}">${vis}</span>
          <span>${fmtTime(p.created_at)}</span>
          ${p.mine ? '<span class="badge">我的</span>' : ''}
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
  if (!state.posts.length) {
    return `<div class="card empty">${isLoggedIn() ? '还没有动态，来发布第一条吧。' : '还没有全服动态。登录后可以发布动态。'}</div>`;
  }
  return state.posts.map(postCardHtml).join('');
}

function renderFeed() {
  const scopes = isLoggedIn()
    ? [['all', '全部'], ['public', '全服'], ['friends', '好友'], ['mine', '我的']]
    : [['all', '全部'], ['public', '全服']];
  if (!scopes.some(([k]) => k === state.feedScope)) state.feedScope = 'all';

  const tabs = scopes.map(([k, label]) =>
    `<button class="tab ${state.feedScope === k ? 'active' : ''}" data-scope="${k}">${label}</button>`
  ).join('');

  const composer = isLoggedIn()
    ? `<form id="post-form" class="card composer">
        <textarea id="post-content" class="input" rows="3" maxlength="1000" placeholder="分享新鲜事... 支持 Markdown：粗体、斜体、列表、引用、代码块、链接、图片"></textarea>
        <div id="post-preview" class="md preview hidden"></div>
        <div class="composer-foot">
          <div class="left">
            <select id="post-vis" class="input">
              <option value="public">全服可见</option>
              <option value="friends">仅好友可见</option>
            </select>
            <button type="button" class="btn ghost sm" id="preview-btn">预览 Markdown</button>
          </div>
          <button class="btn primary" type="submit">发布</button>
        </div>
      </form>`
    : `<div class="card guest-cta">
        <div><strong>访客模式</strong><div class="muted">可以浏览全服动态和评论；登录后可以发动态、评论、点赞、聊天和添加好友。</div></div>
        <button class="btn primary" id="guest-login">登录 / 注册</button>
      </div>`;

  main.innerHTML = `<div class="feed-head">
    <div class="tabs">${tabs}</div>
    <button class="btn ghost sm" id="feed-refresh">刷新</button>
  </div>${composer}<div id="post-list" class="post-list">${postsHtml()}</div>`;

  $$('#main [data-scope]').forEach((b) => {
    b.onclick = async () => {
      state.feedScope = b.dataset.scope;
      await loadFeed();
      renderFeed();
    };
  });
  $('#feed-refresh').onclick = () => refreshView();
  if ($('#guest-login')) $('#guest-login').onclick = () => setView('account');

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
    $('#post-form').onsubmit = async (e) => {
      e.preventDefault();
      const content = ta.value.trim();
      if (!content) { toast('请输入动态内容', 'warn'); return; }
      try {
        await api('/posts', { method: 'POST', body: { content, visibility: $('#post-vis').value } });
        toast('发布成功', 'success');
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
    setView('account');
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
  const vis = post.visibility === 'friends' ? '好友可见' : '全服可见';
  const commentHtml = comments.length
    ? comments.map((c) => `<div class="comment">
        <div class="comment-head"><strong>${esc(c.username)}</strong><span class="uid">${esc(c.uid)}</span><span class="muted">${fmtTime(c.created_at)}</span></div>
        <div class="md">${renderMarkdown(c.content)}</div>
      </div>`).join('')
    : `<div class="empty">还没有评论</div>`;
  const commentForm = isLoggedIn()
    ? `<form id="modal-comment-form" class="comment-form">
        <textarea id="modal-comment" class="input" rows="2" maxlength="500" placeholder="写下评论... 支持 Markdown"></textarea>
        <div class="row end"><button class="btn primary sm" type="submit">发表评论</button></div>
      </form>`
    : `<div class="hint">登录后可以评论和点赞。 <button class="btn primary sm" id="modal-login">登录 / 注册</button></div>`;

  modalRoot.innerHTML = `<div class="modal-backdrop" data-close></div>
    <div class="modal card" role="dialog" aria-modal="true">
      <div class="modal-head"><h3>动态 #${Number(post.id)}</h3><button class="icon-btn" data-close aria-label="关闭">✕</button></div>
      <div class="modal-body">
        <div class="post-head">
          <div class="avatar">${esc(avatarChar(post.username))}</div>
          <div class="grow">
            <div class="post-author">${esc(post.username)} <span class="uid">${esc(post.uid)}</span></div>
            <div class="post-meta"><span class="badge ${post.visibility === 'friends' ? 'friends' : 'public'}">${vis}</span><span>${fmtTime(post.created_at)}</span>${post.mine ? '<span class="badge">我的</span>' : ''}</div>
          </div>
        </div>
        <div class="post-body md">${renderMarkdown(post.content)}</div>
        <div class="post-actions">
          <button class="btn ghost sm like-btn ${post.liked ? 'liked' : ''}" id="modal-like">${post.liked ? '♥' : '♡'} ${Number(post.like_count) || 0}</button>
          ${post.mine ? '<button class="btn danger sm" id="modal-delete">删除动态</button>' : ''}
        </div>
        <hr style="border:0;border-top:1px solid var(--line);margin:16px 0">
        <h4 style="margin:0 0 4px">评论 (${comments.length})</h4>
        <div class="comment-list">${commentHtml}</div>
        ${commentForm}
      </div>
    </div>`;

  $$('[data-close]', modalRoot).forEach((el) => { el.onclick = closeModal; });
  if ($('#modal-login')) {
    $('#modal-login').onclick = () => {
      state.modal = null;
      modalRoot.innerHTML = '';
      setView('account');
    };
  }
  if ($('#modal-like')) {
    $('#modal-like').onclick = async () => {
      if (!isLoggedIn()) {
        toast('访客不能点赞，请先登录或注册', 'warn');
        state.modal = null;
        modalRoot.innerHTML = '';
        setView('account');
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
    if (!silent) toast(errorText(e), 'error');
  }
}

async function loadGroups(silent = false) {
  try {
    const d = await api('/groups');
    state.groups = d.groups || [];
  } catch (e) {
    if (!silent) toast(errorText(e), 'error');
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
      <div class="chat-item-title"><span>${esc(c.username)}</span>${Number(c.unread) > 0 ? `<span class="badge new">${Number(c.unread)} 新</span>` : ''}</div>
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
    <div class="msg-head"><span>${m.mine ? '我' : esc(m.username || m.uid || '')}</span><span>${fmtTime(m.created_at)}</span></div>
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
    ? state.activeGroup.members.map((m) => `<span class="chip">${esc(m.username)}${m.role === 'owner' ? ' (群主)' : ''} <span class="uid">${esc(m.uid)}</span></span>`).join('')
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
  main.innerHTML = `<div class="feed-head">
    <div class="tabs">
      <button class="tab ${state.chatTab === 'private' ? 'active' : ''}" data-chattab="private">私聊</button>
      <button class="tab ${state.chatTab === 'groups' ? 'active' : ''}" data-chattab="groups">群聊</button>
    </div>
    <button class="btn ghost sm" id="chat-refresh">刷新</button>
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
    if (state.chatTab === 'private') await loadChats();
    else await loadGroups();
    renderChats();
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
  const { friends, incoming, outgoing } = state.friendData;
  let searchHtml = '';
  if (state.friendSearchUsers !== null) {
    if (!state.friendSearchUsers.length) {
      searchHtml = `<div class="empty">没有找到用户</div>`;
    } else {
      searchHtml = `<div class="search-results list">${state.friendSearchUsers.map((u) => `<div class="list-item">
        <div class="who"><div class="name">${esc(u.username)}</div><div class="uid">${esc(u.uid)}</div></div>
        <button class="btn primary sm" data-add-friend="${esc(u.uid)}">加好友</button>
      </div>`).join('')}</div>`;
    }
  }
  const friendItem = (u, action, label, cls = '') => `<div class="list-item">
      <div class="who"><div class="name">${esc(u.username)}</div><div class="uid">${esc(u.uid)}</div></div>
      <button class="btn sm ${cls}" data-friend-action="${action}" data-uid="${esc(u.uid)}">${label}</button>
    </div>`;
  main.innerHTML = `<div class="grid-2">
    <section class="card panel">
      <h3 style="margin-top:0">添加好友</h3>
      <form id="friend-search-form" class="row">
        <input id="friend-search" class="input grow" placeholder="搜索用户名或 UID" value="${esc(state.friendSearchQuery)}">
        <button class="btn primary" type="submit">搜索</button>
      </form>
      ${searchHtml}
      <p class="hint">用户名可以重复，请核对 UID 后再发送好友申请。</p>
    </section>
    <section class="card panel">
      <h3 style="margin-top:0">我的好友 (${friends.length})</h3>
      <div class="list">${friends.length ? friends.map((f) => friendItem(f, 'remove', '删除', 'danger')).join('') : '<div class="empty">还没有好友</div>'}</div>
    </section>
    <section class="card panel">
      <h3 style="margin-top:0">收到的申请 (${incoming.length})</h3>
      <div class="list">${incoming.length ? incoming.map((r) => `<div class="list-item">
        <div class="who"><div class="name">${esc(r.username)}</div><div class="uid">${esc(r.uid)}</div></div>
        <div class="row"><button class="btn primary sm" data-friend-action="accept" data-uid="${esc(r.uid)}">接受</button><button class="btn danger sm" data-friend-action="reject" data-uid="${esc(r.uid)}">拒绝</button></div>
      </div>`).join('') : '<div class="empty">没有待处理的申请</div>'}</div>
    </section>
    <section class="card panel">
      <h3 style="margin-top:0">已发送的申请 (${outgoing.length})</h3>
      <div class="list">${outgoing.length ? outgoing.map((r) => friendItem(r, 'cancel', '取消')).join('') : '<div class="empty">没有等待通过的申请</div>'}</div>
    </section>
  </div>`;

  $('#friend-search-form').onsubmit = async (e) => {
    e.preventDefault();
    const q = ($('#friend-search').value || '').trim();
    if (!q) { toast('请输入用户名或 UID', 'warn'); return; }
    try {
      const d = await api('/users?q=' + encodeURIComponent(q));
      state.friendSearchQuery = q;
      state.friendSearchUsers = d.users || [];
      renderFriends();
    } catch (err) { toast(errorText(err), 'error'); }
  };
  main.onclick = async (e) => {
    const add = e.target.closest('[data-add-friend]');
    if (add) {
      try {
        const d = await api('/friends/request', { method: 'POST', body: { uid: add.dataset.addFriend } });
        const msg = d.status === 'accepted' ? '对方已同意，成为好友' : (d.status === 'friends' ? '已经是好友' : '好友申请已发送');
        toast(msg, 'success');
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
      await loadFriends();
      renderFriends();
    } catch (err) { toast(errorText(err), 'error'); }
  };
}

// ---------- blacklist ----------
async function loadBlocks() {
  const d = await api('/blocks');
  state.blocks = d.blocks || [];
}

function renderBlocks() {
  let searchHtml = '';
  if (state.blockSearchUsers !== null) {
    if (!state.blockSearchUsers.length) searchHtml = `<div class="empty">没有找到用户</div>`;
    else searchHtml = `<div class="search-results list">${state.blockSearchUsers.map((u) => `<div class="list-item">
      <div class="who"><div class="name">${esc(u.username)}</div><div class="uid">${esc(u.uid)}</div></div>
      <button class="btn danger sm" data-block-add="${esc(u.uid)}">拉黑</button>
    </div>`).join('')}</div>`;
  }
  main.innerHTML = `<div class="grid-2">
    <section class="card panel">
      <h3 style="margin-top:0">添加黑名单</h3>
      <form id="block-search-form" class="row">
        <input id="block-search" class="input grow" placeholder="搜索用户名或 UID" value="${esc(state.blockSearchQuery)}">
        <button class="btn primary" type="submit">搜索</button>
      </form>
      ${searchHtml}
      <p class="hint">拉黑后双方互相看不到动态，并且不能评论、点赞、私聊或发送好友申请。</p>
    </section>
    <section class="card panel">
      <h3 style="margin-top:0">黑名单 (${state.blocks.length})</h3>
      <div class="list">${state.blocks.length ? state.blocks.map((b) => `<div class="list-item">
        <div class="who"><div class="name">${esc(b.username)}</div><div class="uid">${esc(b.uid)}</div></div>
        <button class="btn sm" data-unblock="${esc(b.uid)}">解除拉黑</button>
      </div>`).join('') : '<div class="empty">黑名单为空</div>'}</div>
    </section>
  </div>`;

  $('#block-search-form').onsubmit = async (e) => {
    e.preventDefault();
    const q = ($('#block-search').value || '').trim();
    if (!q) { toast('请输入用户名或 UID', 'warn'); return; }
    try {
      const d = await api('/users?q=' + encodeURIComponent(q));
      state.blockSearchQuery = q;
      state.blockSearchUsers = d.users || [];
      renderBlocks();
    } catch (err) { toast(errorText(err), 'error'); }
  };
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
  state.profile = await api('/me');
}

function renderAccount() {
  if (!isLoggedIn()) {
    main.innerHTML = `<div class="auth-grid">
      <section class="card panel">
        <h2 style="margin-top:0">登录</h2>
        <p class="hint">使用注册时获得的唯一 UID 和密码登录。</p>
        <form id="login-form" class="form-stack">
          <input id="login-uid" class="input" placeholder="UID（例如 U1A2B3C4D）" autocomplete="username">
          <input id="login-password" type="password" class="input" placeholder="密码" autocomplete="current-password">
          <button class="btn primary" type="submit">登录</button>
        </form>
      </section>
      <section class="card panel">
        <h2 style="margin-top:0">注册</h2>
        <p class="hint">每个用户拥有唯一 UID，用户名可以重复。请妥善保存 UID 和密码。</p>
        <form id="register-form" class="form-stack">
          <input id="reg-username" class="input" maxlength="32" placeholder="用户名（1-32 字符）" autocomplete="username">
          <input id="reg-password" type="password" class="input" placeholder="密码（4-64 字符）" autocomplete="new-password">
          <input id="reg-password2" type="password" class="input" placeholder="确认密码" autocomplete="new-password">
          <button class="btn primary" type="submit">注册并登录</button>
        </form>
      </section>
    </div>`;
    $('#login-form').onsubmit = async (e) => {
      e.preventDefault();
      const uid = ($('#login-uid').value || '').trim().toUpperCase();
      const password = $('#login-password').value || '';
      if (!uid || !password) { toast('请输入 UID 和密码', 'warn'); return; }
      try {
        const d = await api('/login', { method: 'POST', body: { uid, password } });
        applySession(d);
        toast('登录成功', 'success');
        setView('feed');
      } catch (err) { toast(errorText(err), 'error'); }
    };
    $('#register-form').onsubmit = async (e) => {
      e.preventDefault();
      const username = ($('#reg-username').value || '').trim();
      const p1 = $('#reg-password').value || '';
      const p2 = $('#reg-password2').value || '';
      if (!username) { toast('请输入用户名', 'warn'); return; }
      if (p1 !== p2) { toast('两次输入的密码不一致', 'warn'); return; }
      try {
        const d = await api('/register', { method: 'POST', body: { username, password: p1 } });
        applySession(d);
        toast('注册成功，你的 UID：' + d.uid, 'success');
        setView('feed');
      } catch (err) { toast(errorText(err), 'error'); }
    };
    return;
  }

  const p = state.profile || { uid: state.user.uid, username: state.user.username, friends: 0, pending_friends: 0, blocks: 0 };
  main.innerHTML = `<section class="card panel" style="max-width:620px;margin:0 auto">
    <div class="account-head">
      <div class="avatar lg">${esc(avatarChar(p.username))}</div>
      <div><h2 style="margin:0">${esc(p.username)}</h2><div class="uid">UID: ${esc(p.uid)}</div></div>
    </div>
    <div class="profile-stats">
      <div class="stat"><b>${Number(p.friends) || 0}</b><span>好友</span></div>
      <div class="stat"><b>${Number(p.pending_friends) || 0}</b><span>待处理申请</span></div>
      <div class="stat"><b>${Number(p.blocks) || 0}</b><span>黑名单</span></div>
    </div>
    <form id="rename-form" class="row">
      <input id="rename-input" class="input grow" maxlength="32" value="${esc(p.username)}" placeholder="新用户名">
      <button class="btn" type="submit">修改用户名</button>
    </form>
    <p class="hint">UID 唯一且不可修改；用户名可以重复。</p>
    <div class="row"><button class="btn danger" id="account-logout">退出登录</button></div>
  </section>`;
  $('#rename-form').onsubmit = async (e) => {
    e.preventDefault();
    const username = ($('#rename-input').value || '').trim();
    if (!username) { toast('请输入新用户名', 'warn'); return; }
    try {
      const d = await api('/me/rename', { method: 'POST', body: { username } });
      state.user.username = d.username;
      saveSession(state.user);
      updateChrome();
      await loadProfile();
      renderAccount();
      toast('用户名已修改', 'success');
    } catch (err) { toast(errorText(err), 'error'); }
  };
  $('#account-logout').onclick = () => logoutUser();
}

// ---------- global bindings ----------
nav.addEventListener('click', (e) => {
  const btn = e.target.closest('[data-view]');
  if (btn) setView(btn.dataset.view);
});

document.addEventListener('keydown', (e) => {
  if (e.key === 'Escape' && state.modal) closeModal();
});

updateChrome();
setView('feed');
