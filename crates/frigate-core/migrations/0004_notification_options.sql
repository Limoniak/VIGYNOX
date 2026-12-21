-- Présentation et filtres anti-bruit par règle. Les valeurs par défaut gardent le comportement d'avant.
ALTER TABLE notification_rules ADD COLUMN name TEXT;
ALTER TABLE notification_rules ADD COLUMN style TEXT NOT NULL DEFAULT 'normal';       -- urgent | normal | silent
ALTER TABLE notification_rules ADD COLUMN show_image INTEGER NOT NULL DEFAULT 1;
ALTER TABLE notification_rules ADD COLUMN cooldown_min INTEGER NOT NULL DEFAULT 0;    -- une alerte au plus par caméra
ALTER TABLE notification_rules ADD COLUMN confirm_secs INTEGER NOT NULL DEFAULT 0;    -- présence minimale de l'objet
ALTER TABLE notification_rules ADD COLUMN skip_known INTEGER NOT NULL DEFAULT 0;      -- ignore les visages reconnus
ALTER TABLE notification_rules ADD COLUMN modes INTEGER NOT NULL DEFAULT 7;           -- bit 0 maison, 1 absent, 2 nuit
ALTER TABLE notified ADD COLUMN camera TEXT;

-- Réglages du core : mode en cours, noms d'affichage des caméras.
CREATE TABLE settings (
  key   TEXT PRIMARY KEY,
  value TEXT NOT NULL
);

-- Alertes signalées « Ce n'était rien » : sert aux conseils contre les faux positifs.
CREATE TABLE false_alarms (
  server_id INTEGER NOT NULL REFERENCES servers(id) ON DELETE CASCADE,
  event_id  TEXT NOT NULL,
  review_id TEXT NOT NULL,
  camera    TEXT NOT NULL,
  label     TEXT NOT NULL,
  score     REAL,
  box_json  TEXT,                            -- [x, y, largeur, hauteur], de 0 à 1
  at        REAL NOT NULL,
  PRIMARY KEY (server_id, event_id)
);
