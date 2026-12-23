//! Base SQLite locale : réglages non secrets, règles, dédoublonnage des notifications.

use crate::model::Event;
use crate::net::{AuthKind, ServerSettings};
use crate::notify::{in_hours, Rule};
use crate::Error;
use crate::push::PushState;
use chrono::NaiveTime;
use sqlx::sqlite::{SqliteConnectOptions, SqlitePool, SqlitePoolOptions};
use sqlx::Row;
use std::collections::BTreeMap;

/// Durée de conservation de l'historique de dédoublonnage.
const NOTIFIED_RETENTION_SECS: f64 = 7.0 * 86400.0;

/// Les conseils portent sur la saison en cours : passé ce délai, la scène a changé.
const FALSE_ALARM_RETENTION_SECS: f64 = 60.0 * 86400.0;

/// Objet signalé « Ce n'était rien ».
#[derive(Debug, Clone)]
pub struct FalseAlarm {
    pub event_id: String,
    pub camera: String,
    pub label: String,
    pub score: Option<f64>,
    pub bbox: Option<[f64; 4]>,
}

#[derive(Clone)]
pub struct Store {
    pool: SqlitePool,
}

impl Store {
    pub async fn open(path: &std::path::Path) -> Result<Self, Error> {
        let opts = SqliteConnectOptions::new()
            .filename(path)
            .create_if_missing(true)
            .foreign_keys(true);
        let pool = SqlitePoolOptions::new().max_connections(4).connect_with(opts).await?;
        sqlx::migrate!("./migrations").run(&pool).await.map_err(sqlx::Error::from)?;
        Ok(Self { pool })
    }

    pub async fn servers(&self) -> Result<Vec<ServerSettings>, Error> {
        let rows = sqlx::query(
            "SELECT id, name, local_url, remote_url, auth_kind, username, local_tls_pin
             FROM servers ORDER BY position, id",
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(rows
            .iter()
            .map(|r| ServerSettings {
                id: r.get("id"),
                name: r.get("name"),
                local_url: r.get("local_url"),
                remote_url: r.get("remote_url"),
                auth_kind: match r.get::<&str, _>("auth_kind") {
                    "frigate" => AuthKind::Frigate,
                    "basic" => AuthKind::Basic,
                    _ => AuthKind::None,
                },
                username: r.get("username"),
                local_tls_pin: r.get("local_tls_pin"),
            })
            .collect())
    }

    /// Insère (id = 0) ou met à jour un serveur ; renvoie son id.
    pub async fn save_server(&self, s: &ServerSettings) -> Result<i64, Error> {
        let auth = match s.auth_kind {
            AuthKind::None => "none",
            AuthKind::Frigate => "frigate",
            AuthKind::Basic => "basic",
        };
        let row = sqlx::query(
            "INSERT INTO servers (id, name, local_url, remote_url, auth_kind, username, local_tls_pin)
             VALUES (NULLIF(?1, 0), ?2, ?3, ?4, ?5, ?6, ?7)
             ON CONFLICT(id) DO UPDATE SET name = ?2, local_url = ?3, remote_url = ?4, auth_kind = ?5,
               username = ?6, local_tls_pin = ?7
             RETURNING id",
        )
        .bind(s.id)
        .bind(&s.name)
        .bind(&s.local_url)
        .bind(&s.remote_url)
        .bind(auth)
        .bind(&s.username)
        .bind(&s.local_tls_pin)
        .fetch_one(&self.pool)
        .await?;
        Ok(row.get(0))
    }

    /// Supprime le serveur et tout son état. SQLite peut réattribuer son identifiant au
    /// prochain serveur créé : rien ne doit rester attaché à cet id.
    /// Règles et membres de groupes partent par `ON DELETE CASCADE`.
    pub async fn delete_server(&self, id: i64) -> Result<(), Error> {
        let mut tx = self.pool.begin().await?;
        for sql in [
            "DELETE FROM servers WHERE id = ?",
            "DELETE FROM notified WHERE server_id = ?",
            "DELETE FROM snoozes WHERE server_id = ?",
            "DELETE FROM poll_cursor WHERE server_id = ?",
            "DELETE FROM settings WHERE key = 'cameras/' || ?",
            "DELETE FROM settings WHERE key = 'push/' || ?",
        ] {
            sqlx::query(sql).bind(id).execute(&mut *tx).await?;
        }
        tx.commit().await?;
        Ok(())
    }

    pub async fn save_secrets(&self, server_id: i64, nonce: &[u8], sealed: &[u8]) -> Result<(), Error> {
        sqlx::query("INSERT OR REPLACE INTO server_secrets (server_id, nonce, sealed) VALUES (?, ?, ?)")
            .bind(server_id)
            .bind(nonce)
            .bind(sealed)
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    pub async fn load_secrets(&self, server_id: i64) -> Result<Option<(Vec<u8>, Vec<u8>)>, Error> {
        let row = sqlx::query("SELECT nonce, sealed FROM server_secrets WHERE server_id = ?")
            .bind(server_id)
            .fetch_optional(&self.pool)
            .await?;
        Ok(row.map(|r| (r.get(0), r.get(1))))
    }

    /// Règles actives qui concernent ce serveur.
    pub async fn rules_for(&self, server_id: i64) -> Result<Vec<Rule>, Error> {
        let rows = sqlx::query(
            "SELECT * FROM notification_rules WHERE enabled = 1 AND (server_id IS NULL OR server_id = ?)",
        )
        .bind(server_id)
        .fetch_all(&self.pool)
        .await?;
        Ok(rows.iter().map(rule_from_row).collect())
    }

    /// Toutes les règles, pour l'écran de réglage.
    pub async fn all_rules(&self) -> Result<Vec<Rule>, Error> {
        let rows = sqlx::query("SELECT * FROM notification_rules ORDER BY id").fetch_all(&self.pool).await?;
        Ok(rows.iter().map(rule_from_row).collect())
    }

    pub async fn delete_rule(&self, id: i64) -> Result<(), Error> {
        sqlx::query("DELETE FROM notification_rules WHERE id = ?").bind(id).execute(&self.pool).await?;
        Ok(())
    }

    pub async fn save_rule(&self, rule: &Rule) -> Result<i64, Error> {
        rule.validate()?;
        let json = |v: &Option<Vec<String>>| v.as_ref().map(|l| serde_json::to_string(l).unwrap());
        let row = sqlx::query(
            "INSERT INTO notification_rules
               (id, server_id, camera, labels_json, zones_json, severity, min_score, quiet_from, quiet_to, days_mask, enabled,
                name, style, image, cooldown_min, confirm_secs, skip_known, modes)
             VALUES (NULLIF(?1, 0), ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18)
             ON CONFLICT(id) DO UPDATE SET server_id = ?2, camera = ?3, labels_json = ?4, zones_json = ?5,
               severity = ?6, min_score = ?7, quiet_from = ?8, quiet_to = ?9, days_mask = ?10, enabled = ?11,
               name = ?12, style = ?13, image = ?14, cooldown_min = ?15, confirm_secs = ?16, skip_known = ?17, modes = ?18
             RETURNING id",
        )
        .bind(rule.id)
        .bind(rule.server_id)
        .bind(&rule.camera)
        .bind(json(&rule.labels))
        .bind(json(&rule.zones))
        .bind(&rule.severity)
        .bind(rule.min_score)
        .bind(&rule.quiet_from)
        .bind(&rule.quiet_to)
        .bind(rule.days_mask)
        .bind(rule.enabled)
        .bind(&rule.name)
        .bind(&rule.style)
        .bind(&rule.image)
        .bind(rule.cooldown_min)
        .bind(rule.confirm_secs)
        .bind(rule.skip_known)
        .bind(rule.modes)
        .fetch_one(&self.pool)
        .await?;
        Ok(row.get(0))
    }

    /// Enregistre la review comme notifiée. `false` si elle l'était déjà.
    /// `image` : chemin de l'image affichée, vide sans image.
    pub async fn mark_notified(&self, server_id: i64, review_id: &str, camera: &str, image: &str, now: f64) -> Result<bool, Error> {
        let done = sqlx::query("INSERT OR IGNORE INTO notified (server_id, review_id, camera, image_path, at) VALUES (?, ?, ?, ?, ?)")
            .bind(server_id)
            .bind(review_id)
            .bind(camera)
            .bind(image)
            .bind(now)
            .execute(&self.pool)
            .await?;
        Ok(done.rows_affected() == 1)
    }

    pub async fn was_notified(&self, server_id: i64, review_id: &str) -> Result<bool, Error> {
        let row = sqlx::query("SELECT 1 FROM notified WHERE server_id = ? AND review_id = ?")
            .bind(server_id)
            .bind(review_id)
            .fetch_optional(&self.pool)
            .await?;
        Ok(row.is_some())
    }

    /// Image choisie pour une alerte déjà affichée ; absente si elle date d'avant ce choix.
    pub async fn notified_image(&self, server_id: i64, review_id: &str) -> Result<Option<String>, Error> {
        let row = sqlx::query("SELECT image_path FROM notified WHERE server_id = ? AND review_id = ?")
            .bind(server_id)
            .bind(review_id)
            .fetch_optional(&self.pool)
            .await?;
        Ok(row.and_then(|r| r.get(0)))
    }

    /// Heure de la dernière alerte affichée pour cette caméra.
    pub async fn last_notified(&self, server_id: i64, camera: &str) -> Result<Option<f64>, Error> {
        let row = sqlx::query("SELECT MAX(at) FROM notified WHERE server_id = ? AND camera = ?")
            .bind(server_id)
            .bind(camera)
            .fetch_one(&self.pool)
            .await?;
        Ok(row.get(0))
    }

    pub async fn setting(&self, key: &str) -> Result<Option<String>, Error> {
        let row = sqlx::query("SELECT value FROM settings WHERE key = ?").bind(key).fetch_optional(&self.pool).await?;
        Ok(row.map(|r| r.get(0)))
    }

    pub async fn set_setting(&self, key: &str, value: &str) -> Result<(), Error> {
        sqlx::query("INSERT OR REPLACE INTO settings (key, value) VALUES (?, ?)")
            .bind(key)
            .bind(value)
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    /// Réveil par Google d'un serveur (voir `push.rs`).
    pub async fn push(&self, server_id: i64) -> Result<PushState, Error> {
        let saved = self.setting(&format!("push/{server_id}")).await?;
        Ok(saved.and_then(|v| serde_json::from_str(&v).ok()).unwrap_or_default())
    }

    pub async fn set_push(&self, server_id: i64, st: &PushState) -> Result<(), Error> {
        self.set_setting(&format!("push/{server_id}"), &serde_json::to_string(st)?).await
    }

    /// Mode à l'heure `t` : 0 maison, 1 absent, 2 nuit. Aux heures de nuit, « maison » devient « nuit ».
    pub async fn mode(&self, t: NaiveTime) -> Result<u8, Error> {
        let chosen = self.setting("mode").await?.and_then(|m| m.parse().ok()).filter(|m| *m <= 2).unwrap_or(0);
        Ok(if chosen == 0 && self.is_night(t).await? { 2 } else { chosen })
    }

    /// « Nuit » choisie pendant les heures de nuit revient à « maison » le matin, comme le passage automatique.
    pub async fn set_mode(&self, mode: u8, t: NaiveTime) -> Result<(), Error> {
        let mode = if mode == 2 && self.is_night(t).await? { 0 } else { mode.min(2) };
        self.set_setting("mode", &mode.to_string()).await
    }

    /// Heures de nuit (`HH:MM`, heure locale) ; `None` : passage automatique coupé.
    pub async fn night_hours(&self) -> Result<Option<(String, String)>, Error> {
        let hours = self.setting("night").await?;
        Ok(hours.as_deref().and_then(|h| h.split_once('-')).map(|(from, to)| (from.to_owned(), to.to_owned())))
    }

    pub async fn set_night_hours(&self, hours: Option<(String, String)>) -> Result<(), Error> {
        let Some((from, to)) = hours else { return self.set_setting("night", "").await };
        if from == to || [&from, &to].iter().any(|t| NaiveTime::parse_from_str(t, "%H:%M").is_err()) {
            return Err(Error::Config("heures de nuit : deux heures différentes".into()));
        }
        self.set_setting("night", &format!("{from}-{to}")).await?;
        // « Nuit » mise à la main resterait active toute la journée : l'horaire prend le relais.
        if self.setting("mode").await?.as_deref() == Some("2") {
            self.set_setting("mode", "0").await?;
        }
        Ok(())
    }

    async fn is_night(&self, t: NaiveTime) -> Result<bool, Error> {
        let hours = self.night_hours().await?;
        Ok(hours.is_some_and(|(from, to)| in_hours(Some(&from), Some(&to), t)))
    }

    /// Noms d'affichage des caméras, lus dans la config Frigate par l'app.
    pub async fn set_camera_labels(&self, server_id: i64, labels: &BTreeMap<String, String>) -> Result<(), Error> {
        self.set_setting(&format!("cameras/{server_id}"), &serde_json::to_string(labels)?).await
    }

    /// Nom d'affichage d'une caméra ; à défaut, son nom Frigate sans `_`.
    pub async fn camera_label(&self, server_id: i64, camera: &str) -> String {
        let labels = self.setting(&format!("cameras/{server_id}")).await.ok().flatten();
        labels
            .and_then(|j| serde_json::from_str::<BTreeMap<String, String>>(&j).ok())
            .and_then(|mut m| m.remove(camera))
            .unwrap_or_else(|| camera.replace('_', " "))
    }

    /// Note un objet signalé « Ce n'était rien ».
    pub async fn add_false_alarm(&self, server_id: i64, review_id: &str, ev: &Event, now: f64) -> Result<(), Error> {
        sqlx::query("INSERT OR REPLACE INTO false_alarms (server_id, event_id, review_id, camera, label, score, box_json, at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)")
            .bind(server_id)
            .bind(&ev.id)
            .bind(review_id)
            .bind(&ev.camera)
            .bind(&ev.label)
            .bind(ev.threshold_score())
            .bind(ev.data.bbox.map(|b| serde_json::to_string(&b).unwrap()))
            .bind(now)
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    pub async fn false_alarms(&self, server_id: i64) -> Result<Vec<FalseAlarm>, Error> {
        let rows = sqlx::query("SELECT event_id, camera, label, score, box_json FROM false_alarms WHERE server_id = ? ORDER BY at DESC")
            .bind(server_id)
            .fetch_all(&self.pool)
            .await?;
        Ok(rows
            .iter()
            .map(|r| FalseAlarm {
                event_id: r.get(0),
                camera: r.get(1),
                label: r.get(2),
                score: r.get(3),
                bbox: r.get::<Option<String>, _>(4).and_then(|j| serde_json::from_str(&j).ok()),
            })
            .collect())
    }

    /// Oublie les faux positifs d'une caméra et d'un objet (réglage corrigé).
    pub async fn clear_false_alarms(&self, server_id: i64, camera: &str, label: &str) -> Result<(), Error> {
        sqlx::query("DELETE FROM false_alarms WHERE server_id = ? AND camera = ? AND label = ?")
            .bind(server_id)
            .bind(camera)
            .bind(label)
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    /// Passe `summary_sent` à 1. `true` si c'est la première fois (notification à mettre à jour).
    pub async fn mark_summary_sent(&self, server_id: i64, review_id: &str) -> Result<bool, Error> {
        let done = sqlx::query(
            "UPDATE notified SET summary_sent = 1 WHERE server_id = ? AND review_id = ? AND summary_sent = 0",
        )
        .bind(server_id)
        .bind(review_id)
        .execute(&self.pool)
        .await?;
        Ok(done.rows_affected() == 1)
    }

    pub async fn snooze(&self, server_id: i64, camera: &str, until: f64) -> Result<(), Error> {
        sqlx::query("INSERT OR REPLACE INTO snoozes (server_id, camera, until) VALUES (?, ?, ?)")
            .bind(server_id)
            .bind(camera)
            .bind(until)
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    /// Silences en cours : (serveur, caméra, fin en secondes Unix).
    pub async fn snoozes(&self, now: f64) -> Result<Vec<(i64, String, f64)>, Error> {
        let rows = sqlx::query("SELECT server_id, camera, until FROM snoozes WHERE until > ? ORDER BY until")
            .bind(now)
            .fetch_all(&self.pool)
            .await?;
        Ok(rows.iter().map(|r| (r.get(0), r.get(1), r.get(2))).collect())
    }

    pub async fn unsnooze(&self, server_id: i64, camera: &str) -> Result<(), Error> {
        sqlx::query("DELETE FROM snoozes WHERE server_id = ? AND camera = ?")
            .bind(server_id)
            .bind(camera)
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    pub async fn is_snoozed(&self, server_id: i64, camera: &str, now: f64) -> Result<bool, Error> {
        let row = sqlx::query("SELECT 1 FROM snoozes WHERE server_id = ? AND camera = ? AND until > ?")
            .bind(server_id)
            .bind(camera)
            .bind(now)
            .fetch_optional(&self.pool)
            .await?;
        Ok(row.is_some())
    }

    pub async fn poll_cursor(&self, server_id: i64) -> Result<Option<f64>, Error> {
        let row = sqlx::query("SELECT last_ts FROM poll_cursor WHERE server_id = ?")
            .bind(server_id)
            .fetch_optional(&self.pool)
            .await?;
        Ok(row.map(|r| r.get(0)))
    }

    pub async fn set_poll_cursor(&self, server_id: i64, ts: f64) -> Result<(), Error> {
        sqlx::query("INSERT OR REPLACE INTO poll_cursor (server_id, last_ts) VALUES (?, ?)")
            .bind(server_id)
            .bind(ts)
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    /// Purge l'historique de dédoublonnage et les snoozes expirés.
    pub async fn purge(&self, now: f64) -> Result<(), Error> {
        sqlx::query("DELETE FROM notified WHERE at < ?")
            .bind(now - NOTIFIED_RETENTION_SECS)
            .execute(&self.pool)
            .await?;
        sqlx::query("DELETE FROM false_alarms WHERE at < ?")
            .bind(now - FALSE_ALARM_RETENTION_SECS)
            .execute(&self.pool)
            .await?;
        sqlx::query("DELETE FROM snoozes WHERE until <= ?").bind(now).execute(&self.pool).await?;
        Ok(())
    }
}

fn rule_from_row(r: &sqlx::sqlite::SqliteRow) -> Rule {
    let list = |col: &str| -> Option<Vec<String>> {
        r.get::<Option<String>, _>(col).and_then(|j| serde_json::from_str(&j).ok())
    };
    Rule {
        id: r.get("id"),
        server_id: r.get("server_id"),
        camera: r.get("camera"),
        labels: list("labels_json"),
        zones: list("zones_json"),
        severity: r.get("severity"),
        min_score: r.get("min_score"),
        quiet_from: r.get("quiet_from"),
        quiet_to: r.get("quiet_to"),
        days_mask: r.get("days_mask"),
        enabled: r.get::<i64, _>("enabled") != 0,
        name: r.get("name"),
        style: r.get("style"),
        image: r.get("image"),
        cooldown_min: r.get("cooldown_min"),
        confirm_secs: r.get("confirm_secs"),
        skip_known: r.get::<i64, _>("skip_known") != 0,
        modes: r.get("modes"),
    }
}
