// MiniOS Chat / social backend for Cloudflare Workers + D1.

import { renderErrorPage } from './error-page.js';

const CORS = {
  'access-control-allow-origin': '*',
  'access-control-allow-methods': 'GET, POST, OPTIONS',
  'access-control-allow-headers': 'Content-Type, Authorization, X-Token',
};

class ApiError extends Error {
  constructor(message, status = 400) {
    super(message);
    this.status = status;
  }
}

function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { 'content-type': 'application/json; charset=utf-8', ...CORS },
  });
}

function wantsHtml(request) {
  if (request.method !== 'GET') return false;
  const accept = request.headers.get('accept') || '';
  return accept.includes('text/html') || accept.includes('application/xhtml+xml');
}

function errorPageResponse(request, status, code, title, message, detail = '') {
  const url = new URL(request.url);
  let base = '/';
  if (url.pathname === '/chat' || url.pathname.startsWith('/chat/')) base = '/chat/';
  const html = renderErrorPage({
    status,
    code,
    title,
    message,
    detail,
    path: url.pathname + url.search,
    base,
  });
  return new Response(html, {
    status,
    headers: {
      'content-type': 'text/html; charset=utf-8',
      'cache-control': 'no-store',
      'x-content-type-options': 'nosniff',
    },
  });
}

function errorTitleFor(status) {
  if (status === 400) return '请求出了点小问题';
  if (status === 401) return '需要先登录';
  if (status === 403) return '这里不对你开放';
  if (status === 404) return '页面走丢了';
  if (status === 409) return '内容发生了冲突';
  if (status === 429) return '操作过于频繁';
  return '请求没有成功';
}

function fail(message, status = 400) {
  return json({ ok: false, error: message }, status);
}

function need(condition, message, status = 400) {
  if (!condition) throw new ApiError(message, status);
}

function str(v) {
  if (v === null || v === undefined) return '';
  return typeof v === 'string' ? v : String(v);
}

function normUid(v) {
  return str(v).trim().toUpperCase();
}

function cleanUsername(v) {
  const s = str(v).trim();
  need(s.length >= 1 && s.length <= 32, 'username must be 1-32 characters');
  need(!/[\x00-\x1f\x7f]/.test(s), 'username contains control characters');
  return s;
}

function cleanPassword(v) {
  const s = str(v);
  need(s.length >= 4 && s.length <= 64, 'password must be 4-64 characters');
  return s;
}

function cleanText(v, maxLen, field) {
  const s = str(v).trim();
  need(s.length >= 1, field + ' required');
  need(s.length <= maxLen, field + ' too long (max ' + maxLen + ' characters)');
  return s;
}

function parseId(v) {
  const n = Number(v);
  need(Number.isInteger(n) && n > 0, 'invalid id');
  return n;
}

function parsePositive(v, fallback, max) {
  let n = parseInt(v, 10);
  if (!Number.isFinite(n) || n < 0) n = fallback;
  if (max && n > max) n = max;
  return n;
}

function toHex(bytes) {
  return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
}

function randomHex(n) {
  const b = new Uint8Array(n);
  crypto.getRandomValues(b);
  return toHex(b);
}

async function hashPassword(password, salt) {
  const data = new TextEncoder().encode('minios-chat:' + salt + ':' + password);
  const digest = await crypto.subtle.digest('SHA-256', data);
  return toHex(new Uint8Array(digest));
}

async function readBody(request) {
  const text = await request.text();
  if (!text.trim()) return {};
  let data;
  try {
    data = JSON.parse(text);
  } catch {
    throw new ApiError('invalid JSON body');
  }
  if (!data || typeof data !== 'object' || Array.isArray(data)) {
    throw new ApiError('JSON object expected');
  }
  return data;
}

function clientIp(request) {
  const cf = request.headers.get('cf-connecting-ip');
  if (cf) return cf.trim();
  const xff = request.headers.get('x-forwarded-for');
  if (xff) return xff.split(',')[0].trim();
  return null;
}

async function getMaxAccountsPerIp(env) {
  try {
    const row = await env.DB.prepare(
      "SELECT value FROM app_settings WHERE key = 'max_accounts_per_ip'"
    ).first();
    const n = parseInt(row ? row.value : '2', 10);
    return Number.isFinite(n) && n >= 0 ? n : 2;
  } catch {
    return 2;
  }
}

async function recordServerError(env, request, err) {
  if (!env || !env.DB) return;
  try {
    const url = new URL(request.url);
    const now = Date.now();
    const current = await env.DB.prepare(
      "SELECT value FROM server_metrics WHERE key = 'error_count'"
    ).first();
    const count = (parseInt(current ? current.value : '0', 10) || 0) + 1;
    const message = String(err && err.message ? err.message : err).slice(0, 300);
    const path = (url.pathname + url.search).slice(0, 220);
    await env.DB.batch([
      env.DB.prepare("INSERT OR REPLACE INTO server_metrics (key, value) VALUES ('error_count', ?)").bind(String(count)),
      env.DB.prepare("INSERT OR REPLACE INTO server_metrics (key, value) VALUES ('last_error_at', ?)").bind(String(now)),
      env.DB.prepare("INSERT OR REPLACE INTO server_metrics (key, value) VALUES ('last_error_message', ?)").bind(message),
      env.DB.prepare("INSERT OR REPLACE INTO server_metrics (key, value) VALUES ('last_error_path', ?)").bind(path),
    ]);
  } catch { /* metrics must never break error responses */ }
}

async function collectServerStatus(env, detailed = false) {
  const started = Date.now();
  let dbOk = true;
  let dbError = null;
  let metrics = {};
  try {
    await env.DB.prepare('SELECT 1 AS x').first();
    const rows = await env.DB.prepare('SELECT key, value FROM server_metrics').all();
    for (const row of rows.results || []) metrics[row.key] = row.value;
  } catch (e) {
    dbOk = false;
    dbError = String(e && e.message ? e.message : e);
  }
  const latency = Date.now() - started;
  const errorCount = parseInt(metrics.error_count || '0', 10) || 0;
  const lastAt = parseInt(metrics.last_error_at || '0', 10) || null;
  const out = {
    online: dbOk,
    db_ok: dbOk,
    db_latency_ms: latency,
    error_count: errorCount,
    last_error_at: lastAt,
    now: Date.now(),
  };
  if (detailed) {
    out.service = 'minios-chat';
    out.runtime = 'Cloudflare Workers + D1';
    out.db_error = dbError;
    out.last_error_message = metrics.last_error_message || null;
    out.last_error_path = metrics.last_error_path || null;
  }
  return out;
}

function getToken(request) {
  const auth = request.headers.get('authorization');
  if (auth) {
    const m = /^Bearer\s+(.+)$/i.exec(auth.trim());
    if (m) return m[1].trim();
  }
  const x = request.headers.get('x-token');
  if (x && x.trim()) return x.trim();
  // Fallback for OpenComputers setups that drop custom HTTP headers.
  try {
    const q = new URL(request.url).searchParams.get('_token');
    if (q && q.trim()) return q.trim();
  } catch {}
  return null;
}

const ROLES = ['User', 'Admin', 'Owner'];

function normRole(value) {
  const r = str(value);
  return ROLES.includes(r) ? r : 'User';
}

async function currentUser(request, env) {
  const token = getToken(request);
  if (!token) return null;
  return await env.DB.prepare(
    'SELECT uid, username, role, hide_blocked_public, created_at FROM users WHERE token = ?'
  ).bind(token).first();
}

async function requireAuth(request, env) {
  const me = await currentUser(request, env);
  if (!me) throw new ApiError('login required', 401);
  return me;
}

function ensureAdmin(me) {
  if (!me) throw new ApiError('login required', 401);
  const role = normRole(me.role);
  if (role !== 'Admin' && role !== 'Owner') throw new ApiError('admin role required', 403);
  return { ...me, role };
}

function ensureOwner(me) {
  if (!me) throw new ApiError('login required', 401);
  const role = normRole(me.role);
  if (role !== 'Owner') throw new ApiError('owner role required', 403);
  return { ...me, role };
}

async function getUser(env, uid) {
  return await env.DB.prepare(
    'SELECT uid, username, role, created_at FROM users WHERE uid = ?'
  ).bind(uid).first();
}

async function requireUserByUid(env, uid) {
  const u = await getUser(env, uid);
  if (!u) throw new ApiError('user not found', 404);
  return u;
}

async function areFriends(env, a, b) {
  const r = await env.DB.prepare(
    'SELECT 1 AS x FROM friendships WHERE uid = ? AND friend_uid = ?'
  ).bind(a, b).first();
  return !!r;
}

async function blockedEither(env, a, b) {
  if (!a || !b || a === b) return false;
  const r = await env.DB.prepare(
    'SELECT 1 AS x FROM blocks WHERE (uid = ? AND blocked_uid = ?) OR (uid = ? AND blocked_uid = ?) LIMIT 1'
  ).bind(a, b, b, a).first();
  return !!r;
}

async function blockedSet(env, uid) {
  const r = await env.DB.prepare(
    'SELECT blocked_uid AS id FROM blocks WHERE uid = ? UNION SELECT uid AS id FROM blocks WHERE blocked_uid = ?'
  ).bind(uid, uid).all();
  return new Set((r.results || []).map((x) => x.id));
}

async function canViewPost(env, post, me) {
  if (!post) return false;
  if (me && post.uid === me.uid) return true;
  if (me && (await blockedEither(env, me.uid, post.uid))) {
    // If the viewer explicitly allowed blocked users in the public feed,
    // public posts remain readable but interactions stay blocked.
    if (!(post.visibility === 'public' && Number(me.hide_blocked_public) === 0)) {
      return false;
    }
  }
  if (post.visibility === 'public') return true;
  if (!me) return false;
  if (post.visibility === 'friends') {
    return await areFriends(env, post.uid, me.uid);
  }
  if (post.visibility === 'selected') {
    if (!(await areFriends(env, post.uid, me.uid))) return false;
    const row = await env.DB.prepare(
      'SELECT 1 AS x FROM post_audience WHERE post_id = ? AND friend_uid = ?'
    ).bind(post.id, me.uid).first();
    return !!row;
  }
  return false;
}

async function newUid(env) {
  for (let i = 0; i < 16; i++) {
    const b = new Uint8Array(4);
    crypto.getRandomValues(b);
    const uid = 'U' + toHex(b).toUpperCase();
    const exists = await env.DB.prepare('SELECT uid FROM users WHERE uid = ?').bind(uid).first();
    if (!exists) return uid;
  }
  throw new ApiError('could not allocate UID', 500);
}

async function handleRegister(request, env) {
  const body = await readBody(request);
  const username = cleanUsername(body.username);
  const password = cleanPassword(body.password);
  const existing = await env.DB.prepare(
    'SELECT uid FROM users WHERE username = ? COLLATE NOCASE'
  ).bind(username).first();
  if (existing) throw new ApiError('account name already taken', 409);
  const ip = clientIp(request);
  if (ip) {
    const maxPerIp = await getMaxAccountsPerIp(env);
    if (maxPerIp > 0) {
      const row = await env.DB.prepare(
        'SELECT COUNT(*) AS n FROM users WHERE reg_ip = ?'
      ).bind(ip).first();
      if ((Number(row && row.n) || 0) >= maxPerIp) {
        throw new ApiError(`too many accounts from this IP (limit: ${maxPerIp})`, 429);
      }
    }
  }
  const salt = randomHex(16);
  const hash = await hashPassword(password, salt);
  const token = randomHex(32);
  const uid = await newUid(env);
  const now = Date.now();
  try {
    await env.DB.prepare(
      'INSERT INTO users (uid, username, password_hash, salt, token, role, hide_blocked_public, reg_ip, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)'
    ).bind(uid, username, hash, salt, token, 'User', 1, ip, now).run();
  } catch (e) {
    if (String(e && e.message ? e.message : e).toLowerCase().includes('unique')) {
      throw new ApiError('account name already taken', 409);
    }
    throw e;
  }
  return json({ ok: true, uid, username, role: 'User', token, created_at: now });
}

async function handleLogin(request, env) {
  const body = await readBody(request);
  const password = str(body.password);
  const hasAccount = body.username !== undefined || body.account !== undefined;
  const account = hasAccount ? str(body.account !== undefined ? body.account : body.username).trim() : '';
  const uidInput = normUid(body.uid);
  let row = null;
  if (account) {
    row = await env.DB.prepare(
      'SELECT * FROM users WHERE username = ? COLLATE NOCASE'
    ).bind(account).first();
    if (!row) {
      const asUid = normUid(account);
      if (asUid) {
        row = await env.DB.prepare('SELECT * FROM users WHERE uid = ?').bind(asUid).first();
      }
    }
  }
  if (!row && uidInput) {
    row = await env.DB.prepare('SELECT * FROM users WHERE uid = ?').bind(uidInput).first();
  }
  if (!account && !uidInput) throw new ApiError('account name or uid required', 400);
  if (!row) throw new ApiError('invalid account name, uid or password', 401);
  const hash = await hashPassword(password, row.salt);
  if (hash !== row.password_hash) throw new ApiError('invalid account name, uid or password', 401);
  return json({
    ok: true,
    uid: row.uid,
    username: row.username,
    role: normRole(row.role),
    token: row.token,
    created_at: row.created_at,
  });
}

async function handleMe(request, env) {
  const me = await requireAuth(request, env);
  const stats = await env.DB.prepare(
    `SELECT
      (SELECT COUNT(*) FROM friendships WHERE uid = ?) AS friends,
      (SELECT COUNT(*) FROM friend_requests WHERE to_uid = ?) AS pending_friends,
      (SELECT COUNT(*) FROM blocks WHERE uid = ?) AS blocks`
  ).bind(me.uid, me.uid, me.uid).first();
  return json({
    ok: true,
    uid: me.uid,
    username: me.username,
    role: normRole(me.role),
    hide_blocked_public: Number(me.hide_blocked_public) !== 0,
    created_at: me.created_at,
    friends: Number(stats.friends) || 0,
    pending_friends: Number(stats.pending_friends) || 0,
    blocks: Number(stats.blocks) || 0,
  });
}

async function handleGetSettings(request, env, me) {
  if (!me) throw new ApiError('login required', 401);
  return json({ ok: true, hide_blocked_public: Number(me.hide_blocked_public) !== 0 });
}

async function handleUpdateSettings(request, env, me) {
  if (!me) throw new ApiError('login required', 401);
  const body = await readBody(request);
  if (body.hide_blocked_public === undefined) throw new ApiError('hide_blocked_public required');
  const value = body.hide_blocked_public ? 1 : 0;
  await env.DB.prepare(
    'UPDATE users SET hide_blocked_public = ? WHERE uid = ?'
  ).bind(value, me.uid).run();
  return json({ ok: true, hide_blocked_public: value === 1 });
}

async function handleRename(request, env) {
  const me = await requireAuth(request, env);
  const body = await readBody(request);
  const username = cleanUsername(body.username);
  const existing = await env.DB.prepare(
    'SELECT uid FROM users WHERE username = ? COLLATE NOCASE AND uid <> ?'
  ).bind(username, me.uid).first();
  if (existing) throw new ApiError('account name already taken', 409);
  try {
    await env.DB.prepare('UPDATE users SET username = ? WHERE uid = ?').bind(username, me.uid).run();
  } catch (e) {
    if (String(e && e.message ? e.message : e).toLowerCase().includes('unique')) {
      throw new ApiError('account name already taken', 409);
    }
    throw e;
  }
  return json({ ok: true, uid: me.uid, username, role: normRole(me.role) });
}

async function handleSearchUsers(url, env, me) {
  if (!me) throw new ApiError('login required', 401);
  const q = str(url.searchParams.get('q')).trim();
  if (!q) return json({ ok: true, users: [] });
  const escaped = q.replace(/[\\%_]/g, '\\$&');
  const like = '%' + escaped + '%';
  const rows = await env.DB.prepare(
    "SELECT uid, username, role, created_at FROM users WHERE uid = ? OR username LIKE ? ESCAPE '\\' ORDER BY created_at DESC LIMIT 30"
  ).bind(normUid(q), like).all();
  return json({
    ok: true,
    users: (rows.results || []).map((u) => ({ ...u, role: normRole(u.role) })),
  });
}

async function handleUserProfile(uidParam, env, me) {
  const uid = normUid(uidParam);
  const user = await requireUserByUid(env, uid);
  const out = { ok: true, uid: user.uid, username: user.username, role: normRole(user.role), created_at: user.created_at };
  if (me && me.uid !== uid) {
    out.is_friend = await areFriends(env, me.uid, uid);
    out.is_blocked = await blockedEither(env, me.uid, uid);
    const outReq = await env.DB.prepare(
      'SELECT 1 AS x FROM friend_requests WHERE from_uid = ? AND to_uid = ?'
    ).bind(me.uid, uid).first();
    const inReq = await env.DB.prepare(
      'SELECT 1 AS x FROM friend_requests WHERE from_uid = ? AND to_uid = ?'
    ).bind(uid, me.uid).first();
    out.outgoing_request = !!outReq;
    out.incoming_request = !!inReq;
  }
  return json(out);
}

async function handleGetPosts(url, env, me) {
  let scope = str(url.searchParams.get('scope') || 'all').toLowerCase();
  if (!['all', 'public', 'friends', 'mine'].includes(scope)) scope = 'all';
  if (!me && scope === 'mine') throw new ApiError('login required', 401);
  const author = normUid(url.searchParams.get('author'));
  const before = parsePositive(url.searchParams.get('before'), 0);
  const limit = Math.max(1, parsePositive(url.searchParams.get('limit'), 30, 100));

  const where = [];
  const params = [];
  if (!me) {
    if (scope === 'friends') where.push('1=0');
    else where.push("p.visibility = 'public'");
  } else {
    if (scope === 'public') {
      where.push("p.visibility = 'public'");
    } else if (scope === 'friends') {
      where.push("(p.visibility IN ('friends','selected') AND (p.uid = ? OR (EXISTS (SELECT 1 FROM friendships f WHERE f.uid = p.uid AND f.friend_uid = ?) AND (p.visibility = 'friends' OR EXISTS (SELECT 1 FROM post_audience pa WHERE pa.post_id = p.id AND pa.friend_uid = ?)))))");
      params.push(me.uid, me.uid, me.uid);
    } else if (scope === 'mine') {
      where.push('p.uid = ?');
      params.push(me.uid);
    } else {
      where.push("(p.visibility = 'public' OR p.uid = ? OR (p.visibility = 'friends' AND EXISTS (SELECT 1 FROM friendships f WHERE f.uid = p.uid AND f.friend_uid = ?)) OR (p.visibility = 'selected' AND EXISTS (SELECT 1 FROM friendships f2 WHERE f2.uid = p.uid AND f2.friend_uid = ?) AND EXISTS (SELECT 1 FROM post_audience pa WHERE pa.post_id = p.id AND pa.friend_uid = ?)))");
      params.push(me.uid, me.uid, me.uid, me.uid);
    }
    if (scope !== 'mine') {
      const hideBlocked = !(scope === 'public' && Number(me.hide_blocked_public) === 0);
      if (hideBlocked) {
        where.push("NOT EXISTS (SELECT 1 FROM blocks b WHERE (b.uid = p.uid AND b.blocked_uid = ?) OR (b.uid = ? AND b.blocked_uid = p.uid))");
        params.push(me.uid, me.uid);
      }
    }
  }
  if (author) {
    where.push('p.uid = ?');
    params.push(author);
  }
  if (before > 0) {
    where.push('p.id < ?');
    params.push(before);
  }
  const sql = `SELECT p.id, p.uid, p.content, p.visibility, p.created_at, u.username, u.role,
    (SELECT COUNT(*) FROM likes l WHERE l.post_id = p.id) AS like_count,
    (SELECT COUNT(*) FROM comments c WHERE c.post_id = p.id) AS comment_count,
    (SELECT COUNT(*) FROM post_audience pa WHERE pa.post_id = p.id) AS audience_count,
    EXISTS(SELECT 1 FROM likes l2 WHERE l2.post_id = p.id AND l2.uid = ?) AS liked_by_me
    FROM posts p JOIN users u ON u.uid = p.uid
    WHERE ${where.join(' AND ')}
    ORDER BY p.id DESC LIMIT ?`;
  const bind = [me ? me.uid : '', ...params, limit];
  const rows = await env.DB.prepare(sql).bind(...bind).all();
  const posts = (rows.results || []).map((r) => ({
    id: r.id,
    uid: r.uid,
    username: r.username,
    role: normRole(r.role),
    content: r.content,
    visibility: r.visibility,
    audience_count: Number(r.audience_count) || 0,
    created_at: r.created_at,
    like_count: Number(r.like_count) || 0,
    comment_count: Number(r.comment_count) || 0,
    liked: !!r.liked_by_me,
    mine: !!(me && r.uid === me.uid),
  }));
  return json({ ok: true, posts, guest: !me });
}

async function handleCreatePost(request, env, me) {
  if (!me) throw new ApiError('login required', 401);
  const body = await readBody(request);
  const content = cleanText(body.content, 1000, 'content');
  const visibility = str(body.visibility === undefined ? 'public' : body.visibility).toLowerCase() || 'public';
  need(['public', 'friends', 'selected'].includes(visibility), 'visibility must be public, friends or selected');
  let audience = [];
  if (visibility === 'selected') {
    const rawAudience = Array.isArray(body.audience)
      ? body.audience
      : (Array.isArray(body.friends) ? body.friends : []);
    for (const item of rawAudience) {
      const uid = normUid(item);
      if (uid && !audience.includes(uid)) audience.push(uid);
    }
    need(audience.length > 0, 'select at least one friend for selected visibility');
    for (const uid of audience) {
      need(uid !== me.uid, 'cannot select yourself as audience');
      const friend = await env.DB.prepare(
        'SELECT 1 AS x FROM friendships WHERE uid = ? AND friend_uid = ?'
      ).bind(me.uid, uid).first();
      if (!friend) throw new ApiError('audience must be accepted friends', 400);
    }
  }
  const now = Date.now();
  const r = await env.DB.prepare(
    'INSERT INTO posts (uid, content, visibility, created_at) VALUES (?, ?, ?, ?)'
  ).bind(me.uid, content, visibility, now).run();
  const id = r.meta.last_row_id;
  if (visibility === 'selected') {
    await env.DB.batch(audience.map((uid) =>
      env.DB.prepare('INSERT OR IGNORE INTO post_audience (post_id, friend_uid) VALUES (?, ?)').bind(id, uid)
    ));
  }
  return json({
    ok: true,
    id,
    visibility,
    audience_count: visibility === 'selected' ? audience.length : 0,
    created_at: now,
  });
}

async function getPostRow(env, id, me) {
  return await env.DB.prepare(
    `SELECT p.id, p.uid, p.content, p.visibility, p.created_at, u.username, u.role,
      (SELECT COUNT(*) FROM likes l WHERE l.post_id = p.id) AS like_count,
      (SELECT COUNT(*) FROM comments c WHERE c.post_id = p.id) AS comment_count,
      (SELECT COUNT(*) FROM post_audience pa WHERE pa.post_id = p.id) AS audience_count,
      EXISTS(SELECT 1 FROM likes l2 WHERE l2.post_id = p.id AND l2.uid = ?) AS liked_by_me
      FROM posts p JOIN users u ON u.uid = p.uid WHERE p.id = ?`
  ).bind(me ? me.uid : '', id).first();
}

async function handleGetPost(id, env, me) {
  const row = await getPostRow(env, id, me);
  if (!row) throw new ApiError('post not found', 404);
  if (!(await canViewPost(env, row, me))) throw new ApiError('not allowed to view this post', 403);
  const crows = await env.DB.prepare(
    'SELECT c.id, c.uid, u.username, u.role, c.content, c.created_at FROM comments c JOIN users u ON u.uid = c.uid WHERE c.post_id = ? ORDER BY c.id ASC'
  ).bind(id).all();
  let comments = (crows.results || []).map((c) => ({ ...c, role: normRole(c.role) }));
  if (me) {
    const blocked = await blockedSet(env, me.uid);
    comments = comments.filter((c) => !blocked.has(c.uid));
  }
  const post = {
    id: row.id,
    uid: row.uid,
    username: row.username,
    role: normRole(row.role),
    content: row.content,
    visibility: row.visibility,
    audience_count: Number(row.audience_count) || 0,
    created_at: row.created_at,
    like_count: Number(row.like_count) || 0,
    comment_count: Number(row.comment_count) || 0,
    liked: !!row.liked_by_me,
    mine: !!(me && row.uid === me.uid),
  };
  if (me && row.uid === me.uid && row.visibility === 'selected') {
    const arows = await env.DB.prepare(
      `SELECT pa.friend_uid AS uid, u.username, u.role
       FROM post_audience pa JOIN users u ON u.uid = pa.friend_uid
       WHERE pa.post_id = ? ORDER BY u.username ASC`
    ).bind(id).all();
    post.audience = (arows.results || []).map((u) => ({
      uid: u.uid,
      username: u.username,
      role: normRole(u.role),
    }));
  }
  return json({ ok: true, post, comments });
}

async function handleComment(request, env, me, id) {
  if (!me) throw new ApiError('login required', 401);
  const body = await readBody(request);
  const content = cleanText(body.content, 500, 'content');
  const post = await env.DB.prepare('SELECT id, uid, visibility FROM posts WHERE id = ?').bind(id).first();
  if (!post) throw new ApiError('post not found', 404);
  if (await blockedEither(env, me.uid, post.uid)) throw new ApiError('blocked', 403);
  if (!(await canViewPost(env, post, me))) throw new ApiError('not allowed', 403);
  const now = Date.now();
  const r = await env.DB.prepare(
    'INSERT INTO comments (post_id, uid, content, created_at) VALUES (?, ?, ?, ?)'
  ).bind(id, me.uid, content, now).run();
  return json({ ok: true, id: r.meta.last_row_id, created_at: now });
}

async function handleLike(env, me, id) {
  if (!me) throw new ApiError('login required', 401);
  const post = await env.DB.prepare('SELECT id, uid, visibility FROM posts WHERE id = ?').bind(id).first();
  if (!post) throw new ApiError('post not found', 404);
  if (await blockedEither(env, me.uid, post.uid)) throw new ApiError('blocked', 403);
  if (!(await canViewPost(env, post, me))) throw new ApiError('not allowed', 403);
  const existing = await env.DB.prepare(
    'SELECT 1 AS x FROM likes WHERE post_id = ? AND uid = ?'
  ).bind(id, me.uid).first();
  if (existing) {
    await env.DB.prepare('DELETE FROM likes WHERE post_id = ? AND uid = ?').bind(id, me.uid).run();
  } else {
    await env.DB.prepare(
      'INSERT INTO likes (post_id, uid, created_at) VALUES (?, ?, ?)'
    ).bind(id, me.uid, Date.now()).run();
  }
  const cnt = await env.DB.prepare(
    'SELECT COUNT(*) AS n FROM likes WHERE post_id = ?'
  ).bind(id).first();
  return json({ ok: true, liked: !existing, like_count: Number(cnt.n) || 0 });
}

async function handleDeletePost(env, me, id) {
  if (!me) throw new ApiError('login required', 401);
  const post = await env.DB.prepare('SELECT id, uid FROM posts WHERE id = ?').bind(id).first();
  if (!post) throw new ApiError('post not found', 404);
  if (post.uid !== me.uid) throw new ApiError('only the author can delete this post', 403);
  await env.DB.batch([
    env.DB.prepare('DELETE FROM comments WHERE post_id = ?').bind(id),
    env.DB.prepare('DELETE FROM likes WHERE post_id = ?').bind(id),
    env.DB.prepare('DELETE FROM post_audience WHERE post_id = ?').bind(id),
    env.DB.prepare('DELETE FROM posts WHERE id = ?').bind(id),
  ]);
  return json({ ok: true, deleted: id });
}

async function handleFriendsList(env, me) {
  const friends = await env.DB.prepare(
    `SELECT f.friend_uid AS uid, u.username, u.role, f.created_at AS since
     FROM friendships f JOIN users u ON u.uid = f.friend_uid
     WHERE f.uid = ? ORDER BY f.created_at DESC`
  ).bind(me.uid).all();
  const incoming = await env.DB.prepare(
    `SELECT r.from_uid AS uid, u.username, u.role, r.created_at
     FROM friend_requests r JOIN users u ON u.uid = r.from_uid
     WHERE r.to_uid = ? ORDER BY r.created_at DESC`
  ).bind(me.uid).all();
  const outgoing = await env.DB.prepare(
    `SELECT r.to_uid AS uid, u.username, u.role, r.created_at
     FROM friend_requests r JOIN users u ON u.uid = r.to_uid
     WHERE r.from_uid = ? ORDER BY r.created_at DESC`
  ).bind(me.uid).all();
  const withRole = (rows) => (rows.results || []).map((r) => ({ ...r, role: normRole(r.role) }));
  return json({
    ok: true,
    friends: withRole(friends),
    incoming: withRole(incoming),
    outgoing: withRole(outgoing),
  });
}

async function handleFriendAction(action, request, env, me) {
  if (!me) throw new ApiError('login required', 401);
  const body = await readBody(request);
  const target = normUid(body.uid);
  need(target, 'uid required');
  need(target !== me.uid, 'cannot use your own UID');

  if (action === 'request') {
    await requireUserByUid(env, target);
    if (await blockedEither(env, me.uid, target)) throw new ApiError('blocked', 403);
    if (await areFriends(env, me.uid, target)) return json({ ok: true, status: 'friends', uid: target });
    const reverse = await env.DB.prepare(
      'SELECT id FROM friend_requests WHERE from_uid = ? AND to_uid = ?'
    ).bind(target, me.uid).first();
    if (reverse) {
      const now = Date.now();
      await env.DB.batch([
        env.DB.prepare('INSERT OR IGNORE INTO friendships (uid, friend_uid, created_at) VALUES (?, ?, ?)').bind(me.uid, target, now),
        env.DB.prepare('INSERT OR IGNORE INTO friendships (uid, friend_uid, created_at) VALUES (?, ?, ?)').bind(target, me.uid, now),
        env.DB.prepare('DELETE FROM friend_requests WHERE (from_uid = ? AND to_uid = ?) OR (from_uid = ? AND to_uid = ?)').bind(me.uid, target, target, me.uid),
      ]);
      return json({ ok: true, status: 'accepted', uid: target });
    }
    const mine = await env.DB.prepare(
      'SELECT id FROM friend_requests WHERE from_uid = ? AND to_uid = ?'
    ).bind(me.uid, target).first();
    if (!mine) {
      await env.DB.prepare(
        'INSERT INTO friend_requests (from_uid, to_uid, created_at) VALUES (?, ?, ?)'
      ).bind(me.uid, target, Date.now()).run();
    }
    return json({ ok: true, status: 'pending', uid: target });
  }

  if (action === 'accept') {
    const req = await env.DB.prepare(
      'SELECT id FROM friend_requests WHERE from_uid = ? AND to_uid = ?'
    ).bind(target, me.uid).first();
    if (!req) throw new ApiError('friend request not found', 404);
    const now = Date.now();
    await env.DB.batch([
      env.DB.prepare('INSERT OR IGNORE INTO friendships (uid, friend_uid, created_at) VALUES (?, ?, ?)').bind(me.uid, target, now),
      env.DB.prepare('INSERT OR IGNORE INTO friendships (uid, friend_uid, created_at) VALUES (?, ?, ?)').bind(target, me.uid, now),
      env.DB.prepare('DELETE FROM friend_requests WHERE (from_uid = ? AND to_uid = ?) OR (from_uid = ? AND to_uid = ?)').bind(me.uid, target, target, me.uid),
    ]);
    return json({ ok: true, status: 'accepted', uid: target });
  }

  if (action === 'reject') {
    const r = await env.DB.prepare(
      'DELETE FROM friend_requests WHERE from_uid = ? AND to_uid = ?'
    ).bind(target, me.uid).run();
    if (!r.meta.changes) throw new ApiError('friend request not found', 404);
    return json({ ok: true, uid: target });
  }

  if (action === 'cancel') {
    const r = await env.DB.prepare(
      'DELETE FROM friend_requests WHERE from_uid = ? AND to_uid = ?'
    ).bind(me.uid, target).run();
    if (!r.meta.changes) throw new ApiError('friend request not found', 404);
    return json({ ok: true, uid: target });
  }

  if (action === 'remove') {
    await env.DB.batch([
      env.DB.prepare('DELETE FROM friendships WHERE (uid = ? AND friend_uid = ?) OR (uid = ? AND friend_uid = ?)').bind(me.uid, target, target, me.uid),
    ]);
    return json({ ok: true, uid: target });
  }

  throw new ApiError('unknown friend action', 404);
}

async function handleBlocksList(env, me) {
  const rows = await env.DB.prepare(
    `SELECT b.blocked_uid AS uid, u.username, u.role, b.created_at
     FROM blocks b JOIN users u ON u.uid = b.blocked_uid
     WHERE b.uid = ? ORDER BY b.created_at DESC`
  ).bind(me.uid).all();
  return json({
    ok: true,
    blocks: (rows.results || []).map((r) => ({ ...r, role: normRole(r.role) })),
  });
}

async function handleBlockAction(action, request, env, me) {
  if (!me) throw new ApiError('login required', 401);
  const body = await readBody(request);
  const target = normUid(body.uid);
  need(target, 'uid required');
  need(target !== me.uid, 'cannot block yourself');
  if (action === 'add') {
    await requireUserByUid(env, target);
    const now = Date.now();
    await env.DB.batch([
      env.DB.prepare('INSERT OR IGNORE INTO blocks (uid, blocked_uid, created_at) VALUES (?, ?, ?)').bind(me.uid, target, now),
      env.DB.prepare('DELETE FROM friendships WHERE (uid = ? AND friend_uid = ?) OR (uid = ? AND friend_uid = ?)').bind(me.uid, target, target, me.uid),
      env.DB.prepare('DELETE FROM friend_requests WHERE (from_uid = ? AND to_uid = ?) OR (from_uid = ? AND to_uid = ?)').bind(me.uid, target, target, me.uid),
    ]);
    return json({ ok: true, blocked: target });
  }
  if (action === 'remove') {
    await env.DB.prepare(
      'DELETE FROM blocks WHERE uid = ? AND blocked_uid = ?'
    ).bind(me.uid, target).run();
    return json({ ok: true, unblocked: target });
  }
  throw new ApiError('unknown block action', 404);
}

async function getGroup(env, id) {
  return await env.DB.prepare(
    'SELECT id, name, owner_uid, created_at FROM groups WHERE id = ?'
  ).bind(id).first();
}

async function requireMember(env, id, uid) {
  const group = await getGroup(env, id);
  if (!group) throw new ApiError('group not found', 404);
  const member = await env.DB.prepare(
    'SELECT group_id, uid, role, joined_at FROM group_members WHERE group_id = ? AND uid = ?'
  ).bind(id, uid).first();
  if (!member) throw new ApiError('not a group member', 403);
  return { group, member };
}

async function handleGroupsList(env, me) {
  const rows = await env.DB.prepare(
    `SELECT g.id, g.name, g.owner_uid, g.created_at,
      (SELECT COUNT(*) FROM group_members gm WHERE gm.group_id = g.id) AS member_count,
      (SELECT content FROM group_messages m WHERE m.group_id = g.id ORDER BY m.id DESC LIMIT 1) AS last_message,
      (SELECT created_at FROM group_messages m WHERE m.group_id = g.id ORDER BY m.id DESC LIMIT 1) AS last_at
     FROM groups g JOIN group_members me ON me.group_id = g.id AND me.uid = ?
     ORDER BY g.id DESC`
  ).bind(me.uid).all();
  const groups = (rows.results || []).map((g) => ({
    id: g.id,
    name: g.name,
    owner_uid: g.owner_uid,
    created_at: g.created_at,
    member_count: Number(g.member_count) || 0,
    last_message: g.last_message || null,
    last_at: g.last_at || null,
  }));
  return json({ ok: true, groups });
}

async function handleCreateGroup(request, env, me) {
  const body = await readBody(request);
  const name = cleanText(body.name, 40, 'name');
  const now = Date.now();
  const r = await env.DB.prepare(
    'INSERT INTO groups (name, owner_uid, created_at) VALUES (?, ?, ?)'
  ).bind(name, me.uid, now).run();
  const id = r.meta.last_row_id;
  await env.DB.prepare(
    'INSERT INTO group_members (group_id, uid, role, joined_at) VALUES (?, ?, ?, ?)'
  ).bind(id, me.uid, 'owner', now).run();
  return json({ ok: true, id, name, owner_uid: me.uid, created_at: now });
}

async function handleGroupDetail(id, env, me) {
  const { group } = await requireMember(env, id, me.uid);
  const rows = await env.DB.prepare(
    `SELECT gm.uid, gm.role, gm.joined_at, u.username, u.role AS user_role
     FROM group_members gm JOIN users u ON u.uid = gm.uid
     WHERE gm.group_id = ? ORDER BY gm.joined_at ASC, gm.uid ASC`
  ).bind(id).all();
  return json({
    ok: true,
    group: {
      ...group,
      members: (rows.results || []).map((m) => ({ ...m, user_role: normRole(m.user_role) })),
    },
  });
}

async function handleGroupMembers(action, id, request, env, me) {
  const body = await readBody(request);
  const target = normUid(body.uid);
  need(target, 'uid required');
  if (action === 'add') {
    await requireMember(env, id, me.uid);
    await requireUserByUid(env, target);
    if (await blockedEither(env, me.uid, target)) throw new ApiError('blocked', 403);
    await env.DB.prepare(
      'INSERT OR IGNORE INTO group_members (group_id, uid, role, joined_at) VALUES (?, ?, ?, ?)'
    ).bind(id, target, 'member', Date.now()).run();
    return json({ ok: true, group_id: id, uid: target });
  }
  if (action === 'remove') {
    const { group, member } = await requireMember(env, id, me.uid);
    need(target !== me.uid, 'use leave to remove yourself');
    need(target !== group.owner_uid, 'cannot remove the owner');
    need(member.role === 'owner', 'only the owner can remove members', 403);
    await env.DB.prepare(
      'DELETE FROM group_members WHERE group_id = ? AND uid = ?'
    ).bind(id, target).run();
    return json({ ok: true, group_id: id, uid: target });
  }
  throw new ApiError('unknown group member action', 404);
}

async function handleGroupLeave(id, env, me) {
  const { group, member } = await requireMember(env, id, me.uid);
  if (member.role === 'owner' || group.owner_uid === me.uid) {
    const next = await env.DB.prepare(
      'SELECT uid FROM group_members WHERE group_id = ? AND uid <> ? ORDER BY joined_at ASC, uid ASC LIMIT 1'
    ).bind(id, me.uid).first();
    if (next) {
      await env.DB.batch([
        env.DB.prepare('UPDATE groups SET owner_uid = ? WHERE id = ?').bind(next.uid, id),
        env.DB.prepare("UPDATE group_members SET role = 'owner' WHERE group_id = ? AND uid = ?").bind(id, next.uid),
        env.DB.prepare('DELETE FROM group_members WHERE group_id = ? AND uid = ?').bind(id, me.uid),
      ]);
      return json({ ok: true, left: true, new_owner: next.uid });
    }
    await env.DB.batch([
      env.DB.prepare('DELETE FROM group_messages WHERE group_id = ?').bind(id),
      env.DB.prepare('DELETE FROM group_members WHERE group_id = ?').bind(id),
      env.DB.prepare('DELETE FROM groups WHERE id = ?').bind(id),
    ]);
    return json({ ok: true, left: true, deleted: true });
  }
  await env.DB.prepare(
    'DELETE FROM group_members WHERE group_id = ? AND uid = ?'
  ).bind(id, me.uid).run();
  return json({ ok: true, left: true });
}

async function handleGroupMessages(id, url, request, env, me, isPost) {
  await requireMember(env, id, me.uid);
  if (isPost) {
    const body = await readBody(request);
    const content = cleanText(body.content, 1000, 'content');
    const now = Date.now();
    const r = await env.DB.prepare(
      'INSERT INTO group_messages (group_id, uid, content, created_at) VALUES (?, ?, ?, ?)'
    ).bind(id, me.uid, content, now).run();
    return json({ ok: true, id: r.meta.last_row_id, created_at: now });
  }
  const after = parsePositive(url.searchParams.get('after'), 0);
  const limit = Math.max(1, parsePositive(url.searchParams.get('limit'), 100, 200));
  let rows;
  if (after > 0) {
    rows = await env.DB.prepare(
      `SELECT m.id, m.group_id, m.uid, u.username, u.role, m.content, m.created_at
       FROM group_messages m JOIN users u ON u.uid = m.uid
       WHERE m.group_id = ? AND m.id > ? ORDER BY m.id ASC LIMIT ?`
    ).bind(id, after, limit).all();
  } else {
    rows = await env.DB.prepare(
      `SELECT m.id, m.group_id, m.uid, u.username, u.role, m.content, m.created_at
       FROM group_messages m JOIN users u ON u.uid = m.uid
       WHERE m.group_id = ? ORDER BY m.id DESC LIMIT ?`
    ).bind(id, limit).all();
    rows.results = (rows.results || []).slice().reverse();
  }
  return json({
    ok: true,
    messages: (rows.results || []).map((m) => ({
      id: m.id,
      group_id: m.group_id,
      uid: m.uid,
      username: m.username,
      role: normRole(m.role),
      content: m.content,
      created_at: m.created_at,
      mine: m.uid === me.uid,
    })),
  });
}

async function handleChatsList(env, me) {
  const rows = await env.DB.prepare(
    `SELECT pm.id, pm.from_uid, pm.to_uid, pm.content, pm.created_at, pm.read_at,
      uf.username AS from_name, ut.username AS to_name, uf.role AS from_role, ut.role AS to_role
     FROM private_messages pm
     JOIN users uf ON uf.uid = pm.from_uid
     JOIN users ut ON ut.uid = pm.to_uid
     WHERE pm.from_uid = ? OR pm.to_uid = ?
     ORDER BY pm.id DESC LIMIT 1000`
  ).bind(me.uid, me.uid).all();
  const map = new Map();
  for (const r of rows.results || []) {
    const peer = r.from_uid === me.uid ? r.to_uid : r.from_uid;
    if (!map.has(peer)) {
      map.set(peer, {
        uid: peer,
        username: r.from_uid === me.uid ? r.to_name : r.from_name,
        role: normRole(r.from_uid === me.uid ? r.to_role : r.from_role),
        last_message: r.content,
        last_at: r.created_at,
        last_from: r.from_uid,
      });
    }
  }
  const unreadRows = await env.DB.prepare(
    'SELECT from_uid AS uid, COUNT(*) AS unread FROM private_messages WHERE to_uid = ? AND read_at IS NULL GROUP BY from_uid'
  ).bind(me.uid).all();
  const unread = new Map((unreadRows.results || []).map((r) => [r.uid, Number(r.unread) || 0]));
  const chats = Array.from(map.values()).map((c) => ({
    ...c,
    unread: unread.get(c.uid) || 0,
  }));
  chats.sort((a, b) => b.last_at - a.last_at);
  return json({ ok: true, chats });
}

async function handlePrivateMessages(peerParam, url, request, env, me, isPost) {
  const peer = normUid(peerParam);
  await requireUserByUid(env, peer);
  if (peer === me.uid) throw new ApiError('cannot chat with yourself');
  if (await blockedEither(env, me.uid, peer)) throw new ApiError('blocked', 403);
  if (isPost) {
    const body = await readBody(request);
    const content = cleanText(body.content, 1000, 'content');
    const now = Date.now();
    const r = await env.DB.prepare(
      'INSERT INTO private_messages (from_uid, to_uid, content, created_at) VALUES (?, ?, ?, ?)'
    ).bind(me.uid, peer, content, now).run();
    return json({ ok: true, id: r.meta.last_row_id, created_at: now });
  }
  const after = parsePositive(url.searchParams.get('after'), 0);
  const limit = Math.max(1, parsePositive(url.searchParams.get('limit'), 100, 200));
  let rows;
  const sqlBase = `SELECT m.id, m.from_uid, m.to_uid, u.username, u.role, m.content, m.created_at, m.read_at
    FROM private_messages m JOIN users u ON u.uid = m.from_uid
    WHERE ((m.from_uid = ? AND m.to_uid = ?) OR (m.from_uid = ? AND m.to_uid = ?))`;
  if (after > 0) {
    rows = await env.DB.prepare(sqlBase + ' AND m.id > ? ORDER BY m.id ASC LIMIT ?')
      .bind(me.uid, peer, peer, me.uid, after, limit).all();
  } else {
    rows = await env.DB.prepare(sqlBase + ' ORDER BY m.id DESC LIMIT ?')
      .bind(me.uid, peer, peer, me.uid, limit).all();
    rows.results = (rows.results || []).slice().reverse();
  }
  await env.DB.prepare(
    'UPDATE private_messages SET read_at = ? WHERE from_uid = ? AND to_uid = ? AND read_at IS NULL'
  ).bind(Date.now(), peer, me.uid).run();
  return json({
    ok: true,
    messages: (rows.results || []).map((m) => ({
      id: m.id,
      from_uid: m.from_uid,
      to_uid: m.to_uid,
      username: m.username,
      role: normRole(m.role),
      content: m.content,
      created_at: m.created_at,
      read_at: m.read_at,
      mine: m.from_uid === me.uid,
    })),
  });
}

async function handlePublicStatus(env) {
  const status = await collectServerStatus(env, false);
  return json({ ok: true, service: 'minios-chat', ...status });
}

async function handleAdminStatus(env, me) {
  ensureAdmin(me);
  const status = await collectServerStatus(env, true);
  const maxAccountsPerIp = await getMaxAccountsPerIp(env);
  return json({
    ok: true,
    status,
    settings: { max_accounts_per_ip: maxAccountsPerIp },
  });
}

async function handleAdminUpdateSettings(request, env, me) {
  ensureAdmin(me);
  const body = await readBody(request);
  if (body.max_accounts_per_ip === undefined) {
    throw new ApiError('max_accounts_per_ip required');
  }
  const raw = body.max_accounts_per_ip;
  const max = typeof raw === 'string' ? Number(raw.trim()) : Number(raw);
  if (!Number.isInteger(max) || max < 0 || max > 1000) {
    throw new ApiError('max_accounts_per_ip must be an integer between 0 and 1000');
  }
  await env.DB.prepare(
    "INSERT INTO app_settings (key, value) VALUES ('max_accounts_per_ip', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value"
  ).bind(String(max)).run();
  return json({ ok: true, settings: { max_accounts_per_ip: max } });
}

async function handleSetupStatus(request, env, me) {
  const owner = await env.DB.prepare(
    "SELECT uid FROM users WHERE role = 'Owner' LIMIT 1"
  ).first();
  return json({
    ok: true,
    needs_owner: !owner,
    owner_code_configured: !!env.OWNER_ACTIVATION_CODE,
    role: me ? normRole(me.role) : 'Guest',
  });
}

async function handleClaimOwner(request, env, me) {
  if (!me) throw new ApiError('login required', 401);
  const body = await readBody(request);
  const code = str(body.code).trim();
  need(code, 'owner activation code required');
  const expected = str(env.OWNER_ACTIVATION_CODE).trim();
  if (!expected) throw new ApiError('owner activation is not configured', 403);
  if (code !== expected) throw new ApiError('invalid owner activation code', 403);
  const owner = await env.DB.prepare(
    "SELECT uid FROM users WHERE role = 'Owner' LIMIT 1"
  ).first();
  if (owner) throw new ApiError('owner already exists', 403);
  try {
    await env.DB.prepare("UPDATE users SET role = 'Owner' WHERE uid = ?").bind(me.uid).run();
  } catch (e) {
    if (String(e && e.message ? e.message : e).toLowerCase().includes('unique')) {
      throw new ApiError('owner already exists', 409);
    }
    throw e;
  }
  return json({ ok: true, uid: me.uid, username: me.username, role: 'Owner' });
}

async function handleAdminStats(env, me) {
  ensureAdmin(me);
  const row = await env.DB.prepare(
    `SELECT
      (SELECT COUNT(*) FROM users) AS users,
      (SELECT COUNT(*) FROM posts) AS posts,
      (SELECT COUNT(*) FROM comments) AS comments,
      (SELECT COUNT(*) FROM likes) AS likes,
      (SELECT COUNT(*) FROM groups) AS groups,
      (SELECT COUNT(*) FROM private_messages) AS private_messages,
      (SELECT COUNT(*) FROM group_messages) AS group_messages,
      (SELECT COUNT(*) FROM blocks) AS blocks,
      (SELECT COUNT(*) FROM friendships) AS friendships`
  ).first();
  return json({
    ok: true,
    stats: {
      users: Number(row.users) || 0,
      posts: Number(row.posts) || 0,
      comments: Number(row.comments) || 0,
      likes: Number(row.likes) || 0,
      groups: Number(row.groups) || 0,
      private_messages: Number(row.private_messages) || 0,
      group_messages: Number(row.group_messages) || 0,
      blocks: Number(row.blocks) || 0,
      friendships: Math.floor((Number(row.friendships) || 0) / 2),
    },
  });
}

async function handleAdminUsers(url, env, me) {
  ensureAdmin(me);
  const q = str(url.searchParams.get('q')).trim();
  const limit = Math.max(1, parsePositive(url.searchParams.get('limit'), 100, 200));
  const offset = parsePositive(url.searchParams.get('offset'), 0, 100000);
  const where = [];
  const params = [];
  if (q) {
    const like = '%' + q.replace(/[\\%_]/g, '\\$&') + '%';
    where.push("(u.uid = ? OR u.username LIKE ? ESCAPE '\\')");
    params.push(normUid(q), like);
  }
  const sql = `SELECT u.uid, u.username, u.role, u.created_at,
    (SELECT COUNT(*) FROM posts p WHERE p.uid = u.uid) AS posts,
    (SELECT COUNT(*) FROM comments c WHERE c.uid = u.uid) AS comments,
    (SELECT COUNT(*) FROM friendships f WHERE f.uid = u.uid) AS friends
    FROM users u ${where.length ? 'WHERE ' + where.join(' AND ') : ''}
    ORDER BY u.created_at DESC LIMIT ? OFFSET ?`;
  const rows = await env.DB.prepare(sql).bind(...params, limit, offset).all();
  return json({
    ok: true,
    users: (rows.results || []).map((u) => ({
      ...u,
      role: normRole(u.role),
      posts: Number(u.posts) || 0,
      comments: Number(u.comments) || 0,
      friends: Number(u.friends) || 0,
    })),
  });
}

async function handleAdminPosts(url, env, me) {
  ensureAdmin(me);
  const q = str(url.searchParams.get('q')).trim();
  const limit = Math.max(1, parsePositive(url.searchParams.get('limit'), 100, 200));
  const where = [];
  const params = [];
  if (q) {
    const like = '%' + q.replace(/[\\%_]/g, '\\$&') + '%';
    where.push("(p.content LIKE ? ESCAPE '\\' OR u.username LIKE ? ESCAPE '\\' OR p.uid = ?)");
    params.push(like, like, normUid(q));
  }
  const sql = `SELECT p.id, p.uid, p.content, p.visibility, p.created_at, u.username, u.role,
    (SELECT COUNT(*) FROM likes l WHERE l.post_id = p.id) AS like_count,
    (SELECT COUNT(*) FROM comments c WHERE c.post_id = p.id) AS comment_count
    FROM posts p JOIN users u ON u.uid = p.uid
    ${where.length ? 'WHERE ' + where.join(' AND ') : ''}
    ORDER BY p.id DESC LIMIT ?`;
  const rows = await env.DB.prepare(sql).bind(...params, limit).all();
  return json({
    ok: true,
    posts: (rows.results || []).map((p) => ({
      ...p,
      role: normRole(p.role),
      like_count: Number(p.like_count) || 0,
      comment_count: Number(p.comment_count) || 0,
    })),
  });
}

async function handleAdminComments(url, env, me) {
  ensureAdmin(me);
  const q = str(url.searchParams.get('q')).trim();
  const limit = Math.max(1, parsePositive(url.searchParams.get('limit'), 100, 200));
  const where = [];
  const params = [];
  if (q) {
    const like = '%' + q.replace(/[\\%_]/g, '\\$&') + '%';
    where.push("(c.content LIKE ? ESCAPE '\\' OR u.username LIKE ? ESCAPE '\\' OR c.uid = ?)");
    params.push(like, like, normUid(q));
  }
  const sql = `SELECT c.id, c.post_id, c.uid, c.content, c.created_at, u.username, u.role, p.content AS post_content
    FROM comments c JOIN users u ON u.uid = c.uid LEFT JOIN posts p ON p.id = c.post_id
    ${where.length ? 'WHERE ' + where.join(' AND ') : ''}
    ORDER BY c.id DESC LIMIT ?`;
  const rows = await env.DB.prepare(sql).bind(...params, limit).all();
  return json({
    ok: true,
    comments: (rows.results || []).map((c) => ({
      ...c,
      role: normRole(c.role),
      post_content: c.post_content || '',
    })),
  });
}

async function handleAdminSetRole(request, env, me) {
  const owner = ensureOwner(me);
  const body = await readBody(request);
  const target = normUid(body.uid);
  need(target, 'uid required');
  const role = str(body.role).trim();
  need(ROLES.includes(role), 'role must be User, Admin or Owner');
  need(role !== 'Owner', 'only one Owner is allowed; role must be User or Admin');
  need(target !== owner.uid, 'cannot change your own role');
  const targetUser = await requireUserByUid(env, target);
  const current = normRole(targetUser.role);
  if (current !== role) {
    await env.DB.prepare('UPDATE users SET role = ? WHERE uid = ?').bind(role, target).run();
  }
  return json({ ok: true, uid: target, username: targetUser.username, role });
}

async function handleAdminDeletePost(env, me, id) {
  ensureAdmin(me);
  const post = await env.DB.prepare('SELECT id FROM posts WHERE id = ?').bind(id).first();
  if (!post) throw new ApiError('post not found', 404);
  await env.DB.batch([
    env.DB.prepare('DELETE FROM comments WHERE post_id = ?').bind(id),
    env.DB.prepare('DELETE FROM likes WHERE post_id = ?').bind(id),
    env.DB.prepare('DELETE FROM post_audience WHERE post_id = ?').bind(id),
    env.DB.prepare('DELETE FROM posts WHERE id = ?').bind(id),
  ]);
  return json({ ok: true, deleted: id });
}

async function handleAdminDeleteComment(env, me, id) {
  ensureAdmin(me);
  const comment = await env.DB.prepare('SELECT id FROM comments WHERE id = ?').bind(id).first();
  if (!comment) throw new ApiError('comment not found', 404);
  await env.DB.prepare('DELETE FROM comments WHERE id = ?').bind(id).run();
  return json({ ok: true, deleted: id });
}

async function serveAsset(request, env, assetPath) {
  if (!env.ASSETS) return null;
  const url = new URL(request.url);
  url.pathname = assetPath;
  url.search = '';
  const response = await env.ASSETS.fetch(new Request(url.toString(), {
    method: 'GET',
    headers: request.headers,
  }));
  if (!response || response.status === 404) return null;
  const headers = new Headers(response.headers);
  headers.set('cache-control', assetPath === '/index.html'
    ? 'no-cache'
    : 'public, max-age=3600, stale-while-revalidate=86400');
  headers.set('x-content-type-options', 'nosniff');
  return new Response(response.body, {
    status: response.status,
    statusText: response.statusText,
    headers,
  });
}

async function route(request, env) {
  const url = new URL(request.url);
  const method = request.method.toUpperCase();
  if ((method === 'GET' || method === 'HEAD') && url.pathname === '/chat') {
    const target = new URL(request.url);
    target.pathname = '/chat/';
    return Response.redirect(target.toString(), 308);
  }
  let path = url.pathname.replace(/\/+$/, '') || '/';
  if (path === '/chat') path = '/';
  else if (path.startsWith('/chat/')) path = path.slice(5);

  if (method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });

  // Web UI static assets (served from ./public through the ASSETS binding).
  const STATIC_PATHS = new Set(['/', '/index.html', '/app.js', '/style.css', '/markdown.js']);
  if (method === 'GET' && STATIC_PATHS.has(path)) {
    const asset = await serveAsset(request, env, path === '/' ? '/index.html' : path);
    if (asset) return asset;
  }

  if ((path === '/' || path === '/health') && method === 'GET') {
    return json({ ok: true, service: 'minios-chat', now: Date.now() });
  }
  if (path === '/register' && method === 'POST') return await handleRegister(request, env);
  if (path === '/login' && method === 'POST') return await handleLogin(request, env);
  if (path === '/status' && method === 'GET') return await handlePublicStatus(env);

  const me = await currentUser(request, env);

  if (path === '/me' && method === 'GET') return await handleMe(request, env);
  if (path === '/me/rename' && method === 'POST') return await handleRename(request, env);
  if (path === '/settings' && method === 'GET') return await handleGetSettings(request, env, me);
  if (path === '/settings' && method === 'POST') return await handleUpdateSettings(request, env, me);
  if (path === '/users' && method === 'GET') return await handleSearchUsers(url, env, me);
  let m = path.match(/^\/users\/([^/]+)$/);
  if (m && method === 'GET') return await handleUserProfile(m[1], env, me);

  if (path === '/posts' && method === 'GET') return await handleGetPosts(url, env, me);
  if (path === '/posts' && method === 'POST') {
    if (!me) throw new ApiError('login required', 401);
    return await handleCreatePost(request, env, me);
  }
  m = path.match(/^\/posts\/(\d+)$/);
  if (m && method === 'GET') return await handleGetPost(parseId(m[1]), env, me);
  m = path.match(/^\/posts\/(\d+)\/comments$/);
  if (m && method === 'POST') return await handleComment(request, env, me, parseId(m[1]));
  m = path.match(/^\/posts\/(\d+)\/like$/);
  if (m && method === 'POST') return await handleLike(env, me, parseId(m[1]));
  m = path.match(/^\/posts\/(\d+)\/delete$/);
  if (m && method === 'POST') return await handleDeletePost(env, me, parseId(m[1]));

  if (path === '/friends' && method === 'GET') {
    if (!me) throw new ApiError('login required', 401);
    return await handleFriendsList(env, me);
  }
  m = path.match(/^\/friends\/(request|accept|reject|cancel|remove)$/);
  if (m && method === 'POST') return await handleFriendAction(m[1], request, env, me);

  if (path === '/blocks' && method === 'GET') {
    if (!me) throw new ApiError('login required', 401);
    return await handleBlocksList(env, me);
  }
  m = path.match(/^\/blocks\/(add|remove)$/);
  if (m && method === 'POST') return await handleBlockAction(m[1], request, env, me);

  if (path === '/groups' && method === 'GET') {
    if (!me) throw new ApiError('login required', 401);
    return await handleGroupsList(env, me);
  }
  if (path === '/groups' && method === 'POST') {
    if (!me) throw new ApiError('login required', 401);
    return await handleCreateGroup(request, env, me);
  }
  m = path.match(/^\/groups\/(\d+)$/);
  if (m && method === 'GET') {
    if (!me) throw new ApiError('login required', 401);
    return await handleGroupDetail(parseId(m[1]), env, me);
  }
  m = path.match(/^\/groups\/(\d+)\/messages$/);
  if (m) {
    if (!me) throw new ApiError('login required', 401);
    const id = parseId(m[1]);
    if (method === 'GET') return await handleGroupMessages(id, url, request, env, me, false);
    if (method === 'POST') return await handleGroupMessages(id, url, request, env, me, true);
  }
  m = path.match(/^\/groups\/(\d+)\/members\/(add|remove)$/);
  if (m && method === 'POST') {
    if (!me) throw new ApiError('login required', 401);
    return await handleGroupMembers(m[2], parseId(m[1]), request, env, me);
  }
  m = path.match(/^\/groups\/(\d+)\/leave$/);
  if (m && method === 'POST') {
    if (!me) throw new ApiError('login required', 401);
    return await handleGroupLeave(parseId(m[1]), env, me);
  }

  if (path === '/chats' && method === 'GET') {
    if (!me) throw new ApiError('login required', 401);
    return await handleChatsList(env, me);
  }
  m = path.match(/^\/private\/([^/]+)\/messages$/);
  if (m) {
    if (!me) throw new ApiError('login required', 401);
    if (method === 'GET') return await handlePrivateMessages(m[1], url, request, env, me, false);
    if (method === 'POST') return await handlePrivateMessages(m[1], url, request, env, me, true);
  }

  if (path === '/setup/status' && method === 'GET') return await handleSetupStatus(request, env, me);
  if (path === '/admin/claim-owner' && method === 'POST') return await handleClaimOwner(request, env, me);
  if (path === '/admin/status' && method === 'GET') return await handleAdminStatus(env, me);
  if (path === '/admin/settings' && method === 'POST') return await handleAdminUpdateSettings(request, env, me);
  if (path === '/admin/stats' && method === 'GET') return await handleAdminStats(env, me);
  if (path === '/admin/users' && method === 'GET') return await handleAdminUsers(url, env, me);
  if (path === '/admin/posts' && method === 'GET') return await handleAdminPosts(url, env, me);
  if (path === '/admin/comments' && method === 'GET') return await handleAdminComments(url, env, me);
  if (path === '/admin/users/role' && method === 'POST') return await handleAdminSetRole(request, env, me);
  m = path.match(/^\/admin\/posts\/(\d+)\/delete$/);
  if (m && method === 'POST') return await handleAdminDeletePost(env, me, parseId(m[1]));
  m = path.match(/^\/admin\/comments\/(\d+)\/delete$/);
  if (m && method === 'POST') return await handleAdminDeleteComment(env, me, parseId(m[1]));

  if (wantsHtml(request)) {
    return errorPageResponse(
      request,
      404,
      '404',
      '页面走丢了',
      '这个地址不存在，可能是链接写错了，或者内容已经被移动。',
      'GET ' + url.pathname + url.search
    );
  }
  return fail('not found', 404);
}

export default {
  async fetch(request, env) {
    try {
      return await route(request, env);
    } catch (e) {
      if (e instanceof ApiError) {
        if (wantsHtml(request) && e.status >= 400) {
          return errorPageResponse(
            request,
            e.status,
            String(e.status),
            errorTitleFor(e.status),
            e.message,
            'GET ' + new URL(request.url).pathname
          );
        }
        return fail(e.message, e.status);
      }
      console.error(e);
      await recordServerError(env, request, e);
      if (wantsHtml(request)) {
        return errorPageResponse(
          request,
          500,
          '500',
          '服务器开小差了',
          '服务暂时不可用，请稍后重试。',
          'INTERNAL_SERVER_ERROR'
        );
      }
      return fail('server error', 500);
    }
  },
};
