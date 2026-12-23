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
    /// Ce qui a empêché la dernière inscription.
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

    /// Tous les serveurs réveillent bien ce téléphone : la connexion permanente peut se fermer.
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
            (st.endpoint, st.ok) = (Some(endpoint), false);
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
            (st.ok, st.last) = (true, now_ts());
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
        self.conn(id)?.ws_send("notification_test", "").await
    }

    /// Frigate ne lit les nouvelles inscriptions qu'à son démarrage. Compte administrateur requis.
    pub async fn restart_frigate(&self, id: i64) -> Result<(), Error> {
        self.conn(id)?.ws_send("restart", "").await
    }
}
