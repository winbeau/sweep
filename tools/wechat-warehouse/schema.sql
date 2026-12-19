-- 微信数据仓库。事实表由 wxkit 的 JSON 灌入。
PRAGMA journal_mode = WAL;

CREATE TABLE IF NOT EXISTS chats (
  username     TEXT PRIMARY KEY,
  name         TEXT,
  is_group     INTEGER DEFAULT 0,
  msg_count    INTEGER DEFAULT 0,
  media_bytes  INTEGER DEFAULT 0,
  last_msg_at  INTEGER
);

CREATE TABLE IF NOT EXISTS messages (
  chat_username TEXT,
  server_id     INTEGER,
  local_id      INTEGER,
  shard         TEXT,
  sender        TEXT,
  ts            INTEGER,
  type          TEXT,
  text          TEXT,
  PRIMARY KEY (chat_username, shard, local_id)
);

CREATE TABLE IF NOT EXISTS files (
  rel            TEXT PRIMARY KEY,
  kind           TEXT,
  bytes          INTEGER DEFAULT 0,
  mtime          INTEGER,
  nlink          INTEGER DEFAULT 1,
  md5            TEXT,
  chat_username  TEXT,
  attribution    TEXT
);
CREATE INDEX IF NOT EXISTS idx_files_chat ON files(chat_username);
CREATE INDEX IF NOT EXISTS idx_files_kind ON files(kind);

CREATE TABLE IF NOT EXISTS suggestions (
  id          TEXT PRIMARY KEY,
  created_at  INTEGER,
  title       TEXT,
  scope_json  TEXT,
  bytes       INTEGER,
  count       INTEGER,
  confidence  TEXT,
  reason      TEXT,
  consequence TEXT,
  reversible  INTEGER,
  action      TEXT,
  status      TEXT DEFAULT 'new'
);

CREATE TABLE IF NOT EXISTS clean_batches (
  batch_id   TEXT PRIMARY KEY,
  created_at INTEGER,
  bytes      INTEGER,
  status     TEXT,
  plan_name  TEXT
);

CREATE TABLE IF NOT EXISTS clean_entries (
  batch_id       TEXT,
  rel            TEXT,
  bytes          INTEGER,
  kind           TEXT,
  chat_username  TEXT,
  restored       INTEGER DEFAULT 0
);
