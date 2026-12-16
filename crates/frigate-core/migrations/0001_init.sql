-- Aucun secret ici : mots de passe, en-têtes, certificats clients et cookies SSO
-- restent dans le SecretStore Android (clé Keystore) et sont passés au core à l'init.
CREATE TABLE servers (
  id              INTEGER PRIMARY KEY,
  name            TEXT NOT NULL,
  position        INTEGER NOT NULL DEFAULT 0,
  local_url       TEXT,
  remote_url      TEXT,                      -- https obligatoire (vérifié dans le core)
  auth_kind       TEXT NOT NULL DEFAULT 'none', -- none | frigate | basic
  username        TEXT,
  local_tls_pin   TEXT,                      -- SHA-256 hex du certificat (TOFU), sinon racines publiques
  remote_tls_pin  TEXT
);

CREATE TABLE camera_groups (
  id       INTEGER PRIMARY KEY,
  name     TEXT NOT NULL,
  icon     TEXT,
  position INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE camera_group_members (
  group_id  INTEGER NOT NULL REFERENCES camera_groups(id) ON DELETE CASCADE,
  server_id INTEGER NOT NULL REFERENCES servers(id) ON DELETE CASCADE,
  camera    TEXT NOT NULL,
  position  INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (group_id, server_id, camera)
);

CREATE TABLE notification_rules (
  id          INTEGER PRIMARY KEY,
  server_id   INTEGER REFERENCES servers(id) ON DELETE CASCADE, -- NULL = tous
  camera      TEXT,                          -- NULL = toutes
  labels_json TEXT,                          -- NULL = tous, sinon ["person","car"]
  zones_json  TEXT,                          -- NULL = toutes
  severity    TEXT NOT NULL DEFAULT 'alert', -- alert | detection | any
  min_score   REAL NOT NULL DEFAULT 0,
  quiet_from  TEXT,                          -- 'HH:MM' heure locale
  quiet_to    TEXT,
  days_mask   INTEGER NOT NULL DEFAULT 127,  -- bit 0 = lundi
  enabled     INTEGER NOT NULL DEFAULT 1
);

CREATE TABLE notified (
  server_id    INTEGER NOT NULL,
  review_id    TEXT NOT NULL,
  at           REAL NOT NULL,
  summary_sent INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (server_id, review_id)
);

CREATE TABLE snoozes (
  server_id INTEGER NOT NULL,
  camera    TEXT NOT NULL,
  until     REAL NOT NULL,
  PRIMARY KEY (server_id, camera)
);

CREATE TABLE poll_cursor (
  server_id INTEGER PRIMARY KEY,
  last_ts   REAL NOT NULL
);
