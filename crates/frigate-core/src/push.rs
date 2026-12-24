//! Réveil par Google : Frigate envoie ses notifications Web Push à Google, qui réveille le téléphone. L'app lit alors
//! l'alerte directement dans Frigate. Le contenu du message n'est jamais lu : la clé qui le déchiffrerait est jetée.

use crate::net::ServerConn;
use crate::realtime::now_ts;
use crate::store::Store;
use crate::{Core, Error};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD as B64};
use reqwest::Method;
use serde::{Deserialize, Serialize};

/// Frigate n'envoie pas deux notifications trop rapprochées : une alerte sans réveil n'est suspecte qu'au-delà.
const QUIET_SECS: f64 = 120.0;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct PushState {
    /// Clé publique de Frigate, seule autorisée à réveiller ce téléphone.
    pub vapid: String,
    /// Adresse déjà donnée à Frigate.
    pub endpoint: Option<String>,
    /// Un réveil est arrivé, et aucune alerte n'est passée sans réveil depuis.
    pub ok: bool,
    /// Dernier réveil, secondes Unix.
    pub last: f64,
    /// Inscription dans Frigate, secondes Unix ; 0 : inconnue.
    pub since: f64,
    /// Ce qui a empêché la dernière inscription ou le dernier essai.
    pub error: Option<String>,
}

/// Point P-256 non compressé, en base64 sans remplissage.
fn valid_key(key: &str) -> bool {
    B64.decode(key).is_ok_and(|k| k.len() == 65 && k[0] == 4)
}

fn valid_token(token: &str) -> bool {
    (20..=1024).contains(&token.len()) && token.bytes().all(|b| b.is_ascii_alphanumeric() || b"-_:".contains(&b))
}

/// Clé publique de notification de Frigate, si ses notifications sont prêtes à partir.
async fn fetch_key(conn: &ServerConn) -> Result<String, Error> {
    let config: serde_json::Value = conn.get_json("/api/config").await?;
    let on = |v: &serde_json::Value| v.pointer("/notifications/enabled").and_then(|e| e.as_bool()) == Some(true);
    if !on(&config) && !config["cameras"].as_object().is_some_and(|c| c.values().any(on)) {
        return Err(Error::Rejected("Les notifications sont désactivées dans Frigate.".into()));
    }
    // Sans e-mail, Frigate accepte l'inscription mais n'envoie jamais rien.
    if config.pointer("/notifications/email").is_some_and(|e| e.as_str().is_none_or(str::is_empty)) {
        return Err(Error::Rejected("Il manque l'adresse e-mail des notifications dans Frigate.".into()));
    }
    let key: String = conn.get_json("/api/notifications/pubkey").await?;
    let key = key.trim_end_matches('=').to_owned();
    if !valid_key(&key) {
        return Err(Error::Rejected("Clé de notification de Frigate illisible.".into()));
    }
    Ok(key)
}

/// Compte vu par Frigate : nom et rôle. `None` si cette version ne le dit pas.
async fn account(conn: &ServerConn) -> Option<(String, String)> {
    let v: serde_json::Value = conn.get_json("/api/profile").await.ok()?;
    Some((v["username"].as_str()?.to_owned(), v["role"].as_str()?.to_owned()))
}

/// Frigate répond « enregistré » même quand le compte n'est pas dans ses utilisateurs, sans rien garder.
async fn check_known(conn: &ServerConn) -> Result<(), Error> {
    let Some((mut name, _)) = account(conn).await else { return Ok(()) };
    let config: serde_json::Value = conn.get_json("/api/config").await?;
    if config.pointer("/auth/enabled").and_then(|e| e.as_bool()) == Some(false) {
        name = "admin".into(); // celui que Frigate emploie sans authentification
    }
    // Liste réservée aux administrateurs : sans elle, rien à conclure.
    let Ok(users) = conn.get_json::<Vec<serde_json::Value>>("/api/users").await else { return Ok(()) };
    if users.iter().any(|u| u["username"].as_str() == Some(&name)) {
        return Ok(());
    }
    Err(Error::Rejected(format!(
        "Frigate ne garde pas l'inscription : « {name} » n'est pas dans ses utilisateurs. Ajoutez-le dans Frigate › \
         Paramètres › Utilisateurs, ou connectez ce serveur avec un compte Frigate, puis réessayez."
    )))
}

/// Frigate ignore sans le dire les demandes d'un compte qui n'est pas administrateur.
pub(crate) async fn check_admin(conn: &ServerConn) -> Result<(), Error> {
    let refused = |a: &Option<(String, String)>| a.as_ref().is_some_and(|(_, role)| role != "admin");
    let mut who = account(conn).await;
    // Rôle changé depuis l'ouverture de la session ?
    if refused(&who) && conn.relogin().await? {
        who = account(conn).await;
    }
    let Some((name, role)) = who.filter(|(_, role)| role != "admin") else { return Ok(()) };
    let config: serde_json::Value = conn.get_json("/api/config").await?;
    if config.pointer("/auth/enabled").and_then(|e| e.as_bool()) == Some(false) {
        return Err(Error::Rejected(format!(
            "Frigate ignore cette demande : son authentification est désactivée, et il donne alors à tous le rôle {role}, \
             quel que soit le compte (réglage « default_role » de la section « proxy »)."
        )));
    }
    Err(Error::Rejected(format!("Frigate ignore cette demande : « {name} » n'est pas administrateur (rôle {role}).")))
}

/// Dernière ligne du journal de Frigate sur un envoi raté, sans l'adresse du téléphone.
fn log_failure(lines: &[String]) -> Option<String> {
    const SIGNS: [&str; 5] = [
        "Failed to send notification",
        "Error processing notification",
        "Skipping invalid notification",
        "notification subscriptions for",
        "Email must be provided",
    ];
    let line = lines.iter().rev().find(|l| SIGNS.iter().any(|s| l.contains(s)))?;
    let line = line.split_once(" : ").map_or(line.as_str(), |(_, message)| message); // sans date ni module
    let words = line.split_whitespace().map(|w| if w.contains("/fcm/send/") { "…" } else { w });
    Some(words.collect::<Vec<_>>().join(" ").chars().take(300).collect())
}

/// Une lecture programmée a trouvé une alerte commencée à `start` : sans réveil autour, Google ne prévient plus.
pub(crate) async fn check_missed(store: &Store, server_id: i64, start: f64) -> Result<(), Error> {
    let mut st = store.push(server_id).await?;
    if st.ok && st.last < start - QUIET_SECS {
        st.ok = false;
        store.set_push(server_id, &st).await?;
    }
    Ok(())
}

impl Core {
    fn active_ids(&self) -> Vec<i64> {
        self.servers.read().unwrap().keys().copied().collect()
    }

    pub async fn push_states(&self) -> Result<Vec<(i64, PushState)>, Error> {
        let mut out = Vec::new();
        for id in self.active_ids() {
            out.push((id, self.store.push(id).await?));
        }
        Ok(out)
    }

    /// Tous les serveurs réveillent bien ce téléphone : la lecture chaque minute peut s'espacer.
    pub async fn push_ready(&self) -> bool {
        self.push_states().await.is_ok_and(|s| !s.is_empty() && s.iter().all(|(_, st)| st.ok))
    }

    /// Clé de chaque serveur, à présenter à Google. Une erreur est gardée pour l'écran, sans toucher à ce qui marchait.
    pub async fn push_keys(&self) -> Result<Vec<(i64, String)>, Error> {
        let mut out = Vec::new();
        for id in self.active_ids() {
            let key = fetch_key(&*self.conn(id)?).await;
            let mut st = self.store.push(id).await?;
            match key {
                Ok(key) => {
                    // Autre Frigate à la même place : tout est à refaire.
                    if st.vapid != key {
                        st = PushState { vapid: key.clone(), ..Default::default() };
                    }
                    st.error = None;
                    out.push((id, key));
                }
                Err(e) => st.error = Some(e.to_string()),
            }
            self.store.set_push(id, &st).await?;
        }
        Ok(out)
    }

    /// Jeton donné par Google : l'adresse est transmise à Frigate si elle est nouvelle.
    pub async fn push_registered(&self, id: i64, token: &str) -> Result<(), Error> {
        let mut st = self.store.push(id).await?;
        if st.vapid.is_empty() {
            return Err(Error::Rejected("inscription inattendue".into()));
        }
        if !valid_token(token) {
            self.push_failed(id, "jeton illisible").await?;
            return Err(Error::Rejected("jeton Google illisible".into()));
        }
        let endpoint = format!("https://fcm.googleapis.com/fcm/send/{token}");
        if st.endpoint.as_ref() == Some(&endpoint) {
            return Ok(()); // Frigate ajoute sans vérifier : une deuxième fois ferait deux réveils
        }
        let result = self.push_subscribe(id, &endpoint).await;
        st.error = result.as_ref().err().map(|e| e.to_string());
        if result.is_ok() {
            (st.endpoint, st.ok, st.since) = (Some(endpoint), false, now_ts());
        }
        self.store.set_push(id, &st).await?;
        result
    }

    /// Google n'a pas donné de jeton : la raison est gardée pour l'écran.
    pub async fn push_failed(&self, id: i64, reason: &str) -> Result<(), Error> {
        let mut st = self.store.push(id).await?;
        let reason: String = reason.chars().take(120).collect();
        st.error = Some(format!("Google n'a pas inscrit ce téléphone : {reason}."));
        self.store.set_push(id, &st).await
    }

    async fn push_subscribe(&self, id: i64, endpoint: &str) -> Result<(), Error> {
        check_known(&*self.conn(id)?).await?;
        let failed = |_| Error::Rejected("tirage aléatoire impossible".into());
        let rng = ring::rand::SystemRandom::new();
        // Clé privée jetée aussitôt : personne ne pourra lire ces messages, l'app comprise.
        let public = ring::agreement::EphemeralPrivateKey::generate(&ring::agreement::ECDH_P256, &rng)
            .and_then(|k| k.compute_public_key())
            .map_err(failed)?;
        let auth: [u8; 16] = ring::rand::generate(&rng).map_err(failed)?.expose();
        let keys = serde_json::json!({ "p256dh": B64.encode(public), "auth": B64.encode(auth) });
        let body = serde_json::json!({ "sub": { "endpoint": endpoint, "expirationTime": null, "keys": keys } });
        self.conn(id)?.write_json(Method::POST, "/api/notifications/register", &body).await.map(drop)
    }

    /// Réveil reçu. `key` : début de la clé de Frigate, pour ignorer un serveur supprimé dont l'identifiant a resservi.
    pub async fn push_received(&self, id: i64, key: &str) -> Result<(), Error> {
        let mut st = self.store.push(id).await?;
        if st.endpoint.is_some() && !key.is_empty() && st.vapid.starts_with(key) {
            (st.ok, st.last, st.error) = (true, now_ts(), None);
            self.store.set_push(id, &st).await?;
        }
        Ok(())
    }

    /// Google abandonné : tout est oublié. Rend les clés, pour annuler les inscriptions.
    pub async fn push_forget(&self) -> Result<Vec<(i64, String)>, Error> {
        let mut out = Vec::new();
        for (id, st) in self.push_states().await? {
            if !st.vapid.is_empty() {
                out.push((id, st.vapid));
            }
            self.store.set_push(id, &PushState::default()).await?;
        }
        Ok(out)
    }

    /// Notification d'essai de Frigate, envoyée à tous ses appareils inscrits.
    pub async fn push_test(&self, id: i64) -> Result<(), Error> {
        let conn = self.conn(id)?;
        check_admin(&conn).await?;
        conn.ws_send("notification_test", "").await
    }

    /// Essai sans réveil : la lecture chaque minute reprend, et la cause trouvée est gardée pour l'écran.
    pub async fn push_diagnose(&self, id: i64) -> Result<(), Error> {
        let conn = self.conn(id)?;
        let since = self.store.push(id).await?.since;
        let lost = check_known(&conn).await.err().map(|e| e.to_string());
        let forget = lost.is_some();
        let cause = if let Some(cause) = lost {
            cause
        } else if self.stats(id).await.is_ok_and(|s| now_ts() - (s.service.uptime as f64) < since) {
            "Frigate n'a pas redémarré depuis l'inscription de ce téléphone.".into()
        } else {
            let log = conn.get_json::<serde_json::Value>("/api/logs/frigate?start=-1000").await.ok();
            let lines = log.and_then(|v| serde_json::from_value::<Vec<String>>(v["lines"].clone()).ok());
            match lines.map(|l| log_failure(&l)) {
                Some(Some(line)) => format!("Journal de Frigate : {line}"),
                Some(None) => "Frigate ne signale aucun échec, mais aucun réveil n'est arrivé jusqu'ici.".into(),
                None => "Aucun réveil reçu, et le journal de Frigate est illisible avec ce compte.".into(),
            }
        };
        let mut st = self.store.push(id).await?;
        if st.last >= now_ts() - 60.0 {
            return Ok(()); // arrivé pendant la recherche
        }
        (st.ok, st.error) = (false, Some(cause));
        if forget {
            st.endpoint = None; // à refaire une fois le compte corrigé
        }
        self.store.set_push(id, &st).await
    }

    /// Frigate ne lit les nouvelles inscriptions qu'à son démarrage. Compte administrateur requis.
    pub async fn restart_frigate(&self, id: i64) -> Result<(), Error> {
        let conn = self.conn(id)?;
        check_admin(&conn).await?;
        conn.ws_send("restart", "").await
    }
}
