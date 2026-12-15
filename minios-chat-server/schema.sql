-- MiniOS Chat / social backend schema (Cloudflare D1 / SQLite)
CREATE TABLE IF NOT EXISTS users (
  uid TEXT PRIMARY KEY,
  username TEXT NOT NULL,
  password_hash TEXT NOT NULL,
  salt TEXT NOT NULL,
  token TEXT NOT NULL UNIQUE,
  role TEXT NOT NULL DEFAULT 'User',
  hide_blocked_public INTEGER NOT NULL DEFAULT 1,
  reg_ip TEXT,
  created_at INTEGER NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_users_username_unique ON users(username COLLATE NOCASE);
CREATE INDEX IF NOT EXISTS idx_users_role ON users(role);
CREATE UNIQUE INDEX IF NOT EXISTS idx_users_single_owner ON users(role) WHERE role = 'Owner';
CREATE INDEX IF NOT EXISTS idx_users_reg_ip ON users(reg_ip);

CREATE TABLE IF NOT EXISTS app_settings (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
);
INSERT OR IGNORE INTO app_settings (key, value) VALUES ('max_accounts_per_ip', '2');

CREATE TABLE IF NOT EXISTS server_metrics (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
);
INSERT OR IGNORE INTO server_metrics (key, value) VALUES ('error_count', '0');

CREATE TABLE IF NOT EXISTS posts (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  uid TEXT NOT NULL,
  content TEXT NOT NULL,
  visibility TEXT NOT NULL DEFAULT 'public',
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_posts_id ON posts(id DESC);
CREATE INDEX IF NOT EXISTS idx_posts_uid ON posts(uid, id DESC);

CREATE TABLE IF NOT EXISTS post_audience (
  post_id INTEGER NOT NULL,
  friend_uid TEXT NOT NULL,
  PRIMARY KEY (post_id, friend_uid)
);
CREATE INDEX IF NOT EXISTS idx_post_audience_friend ON post_audience(friend_uid, post_id);

CREATE TABLE IF NOT EXISTS comments (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  post_id INTEGER NOT NULL,
  uid TEXT NOT NULL,
  content TEXT NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_comments_post ON comments(post_id, id);

CREATE TABLE IF NOT EXISTS likes (
  post_id INTEGER NOT NULL,
  uid TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (post_id, uid)
);

CREATE TABLE IF NOT EXISTS friend_requests (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  from_uid TEXT NOT NULL,
  to_uid TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  UNIQUE(from_uid, to_uid)
);
CREATE INDEX IF NOT EXISTS idx_friend_requests_to ON friend_requests(to_uid);

CREATE TABLE IF NOT EXISTS friendships (
  uid TEXT NOT NULL,
  friend_uid TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (uid, friend_uid)
);
CREATE INDEX IF NOT EXISTS idx_friendships_friend ON friendships(friend_uid);

CREATE TABLE IF NOT EXISTS blocks (
  uid TEXT NOT NULL,
  blocked_uid TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (uid, blocked_uid)
);
CREATE INDEX IF NOT EXISTS idx_blocks_target ON blocks(blocked_uid);

CREATE TABLE IF NOT EXISTS groups (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL,
  owner_uid TEXT NOT NULL,
  created_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS group_members (
  group_id INTEGER NOT NULL,
  uid TEXT NOT NULL,
  role TEXT NOT NULL DEFAULT 'member',
  joined_at INTEGER NOT NULL,
  PRIMARY KEY (group_id, uid)
);
CREATE INDEX IF NOT EXISTS idx_group_members_uid ON group_members(uid);

CREATE TABLE IF NOT EXISTS group_messages (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  group_id INTEGER NOT NULL,
  uid TEXT NOT NULL,
  content TEXT NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_group_messages_group ON group_messages(group_id, id);

CREATE TABLE IF NOT EXISTS private_messages (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  from_uid TEXT NOT NULL,
  to_uid TEXT NOT NULL,
  content TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  read_at INTEGER
);
CREATE INDEX IF NOT EXISTS idx_private_messages_pair ON private_messages(from_uid, to_uid, id);
CREATE INDEX IF NOT EXISTS idx_private_messages_to ON private_messages(to_uid, read_at);
