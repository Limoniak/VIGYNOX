//! Base SQLite locale : réglages non secrets, règles, dédoublonnage des notifications.

use crate::net::{AuthKind, ServerSettings};
use crate::notify::Rule;
use crate::Error;
use sqlx::sqlite::{SqliteConnectOptions, SqlitePool, SqlitePoolOptions};
use sqlx::Row;

/// Durée de conservation de l'historique de dédoublonnage.
const NOTIFIED_RETENTION_SECS: f64 = 7.0 * 86400.0;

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
               (id, server_id, camera, labels_json, zones_json, severity, min_score, quiet_from, quiet_to, days_mask, enabled)
             VALUES (NULLIF(?1, 0), ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
             ON CONFLICT(id) DO UPDATE SET server_id = ?2, camera = ?3, labels_json = ?4, zones_json = ?5,
               severity = ?6, min_score = ?7, quiet_from = ?8, quiet_to = ?9, days_mask = ?10, enabled = ?11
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
        .fetch_one(&self.pool)
        .await?;
        Ok(row.get(0))
    }

    /// Enregistre la review comme notifiée. `false` si elle l'était déjà.
    pub async fn mark_notified(&self, server_id: i64, review_id: &str, now: f64) -> Result<bool, Error> {
        let done = sqlx::query("INSERT OR IGNORE INTO notified (server_id, review_id, at) VALUES (?, ?, ?)")
            .bind(server_id)
            .bind(review_id)
            .bind(now)
            .execute(&self.pool)
            .await?;
        Ok(done.rows_affected() == 1)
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
    }
}
