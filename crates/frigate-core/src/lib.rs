//! `frigate-core` : cœur du client mobile Frigate en lecture seule.
//! Réseau (local/distant, Pangolin, mTLS), notifications locales, proxy média.
//! Doit tourner dans un runtime tokio (créé par la couche FFI).

pub mod adb;
pub mod advice;
pub mod classify;
pub mod control;
pub mod model;
pub mod net;
pub mod notify;
pub mod pair;
pub mod proxy;
pub mod push;
pub mod realtime;
pub mod store;
pub mod tls;
pub mod vault;

#[cfg(test)]
mod it;

use model::{FrigateConfig, Review, Stats};
use net::{ServerConn, ServerSecrets, ServerSettings};
use proxy::{MediaProxy, Servers};
use realtime::Sink;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use store::Store;
use tokio::sync::watch;
use tokio::task::JoinHandle;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("connexion SSO requise")]
    AuthRequired,
    #[error("authentification Frigate requise")]
    Unauthorized { html: bool },
    #[error("identifiants Frigate refusés")]
    BadCredentials,
    #[error("serveur injoignable")]
    Offline,
    #[error("réponse HTTP {0}")]
    Http(u16),
    /// Refus de Frigate avec son message.
    #[error("{0}")]
    Rejected(String),
    #[error("configuration invalide : {0}")]
    Config(String),
    #[error("TLS : {0}")]
    Tls(String),
    #[error("chemin refusé")]
    BadPath,
    #[error("réponse trop volumineuse")]
    TooLarge,
    #[error("serveur inconnu")]
    UnknownServer,
    #[error("réseau : {0}")]
    Network(#[from] reqwest::Error),
    #[error("websocket : {0}")]
    WebSocket(#[from] reqwest_websocket::Error),
    #[error("JSON : {0}")]
    Json(#[from] serde_json::Error),
    #[error("base locale : {0}")]
    Db(#[from] sqlx::Error),
}

/// Chaîne de requête encodée (`a=1&b=x%20y`).
pub fn query_string(pairs: &[(&str, String)]) -> String {
    url::form_urlencoded::Serializer::new(String::new()).extend_pairs(pairs).finish()
}

/// Comparaison en temps constant (jetons, empreintes).
pub fn ct_eq(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

pub struct Core {
    pub store: Store,
    vault: vault::Vault,
    servers: Servers,
    pub proxy: MediaProxy,
    wake: watch::Sender<u64>,
    pace: watch::Sender<realtime::Pace>,
    watchers: Mutex<Vec<JoinHandle<()>>>,
    /// Présent tant que la surveillance est demandée.
    sink: Mutex<Option<Arc<dyn Sink>>>,
}

impl Drop for Core {
    fn drop(&mut self) {
        self.stop_watchers();
    }
}

impl Core {
    /// Ouvre la base et active les serveurs enregistrés. `data_key` : clé de 32 octets
    /// protégée par le Keystore Android, qui chiffre les secrets des serveurs.
    pub async fn open(db_path: &std::path::Path, data_key: &[u8]) -> Result<Arc<Self>, Error> {
        let servers = Servers::default();
        let core = Arc::new(Self {
            store: Store::open(db_path).await?,
            vault: vault::Vault::new(data_key)?,
            proxy: MediaProxy::start(servers.clone()).await?,
            servers,
            wake: watch::channel(0).0,
            pace: watch::channel(Default::default()).0,
            watchers: Mutex::new(Vec::new()),
            sink: Mutex::new(None),
        });
        for settings in core.store.servers().await? {
            // Un serveur illisible (clé perdue après restauration…) reste à reconfigurer :
            // `conn()` renverra UnknownServer et l'interface le signalera.
            let activated = match core.secrets(settings.id).await {
                Ok(sec) => core.register_server(&settings, &sec),
                Err(e) => Err(e),
            };
            if let Err(e) = activated {
                tracing::warn!(server = settings.id, error = %e, "serveur non activé");
            }
        }
        Ok(core)
    }

    /// Secrets déchiffrés d'un serveur (vides s'il n'en a pas).
    pub async fn secrets(&self, server_id: i64) -> Result<ServerSecrets, Error> {
        match self.store.load_secrets(server_id).await? {
            Some((nonce, sealed)) => Ok(serde_json::from_slice(&self.vault.open(server_id, &nonce, &sealed)?)?),
            None => Ok(ServerSecrets::default()),
        }
    }

    /// Enregistre un serveur (id 0 = nouveau) et l'active. `secrets: None` garde ceux
    /// déjà enregistrés. La configuration est validée avant toute écriture.
    pub async fn save_server(&self, settings: &ServerSettings, secrets: Option<ServerSecrets>) -> Result<i64, Error> {
        let secrets = match secrets {
            Some(s) => s,
            None if settings.id != 0 => self.secrets(settings.id).await?,
            None => ServerSecrets::default(),
        };
        ServerConn::new(settings, &secrets)?;
        let id = self.store.save_server(settings).await?;
        let (nonce, sealed) = self.vault.seal(id, &serde_json::to_vec(&secrets)?)?;
        self.store.save_secrets(id, &nonce, &sealed).await?;
        self.register_server(&ServerSettings { id, ..settings.clone() }, &secrets)?;
        Ok(id)
    }

    pub async fn delete_server(&self, id: i64) -> Result<(), Error> {
        self.unregister_server(id);
        self.store.delete_server(id).await
    }

    /// Serveurs enregistrés, actifs ou non (sans leurs secrets).
    pub async fn servers(&self) -> Result<Vec<ServerSettings>, Error> {
        self.store.servers().await
    }

    /// Active un serveur avec ses secrets (lus par la plateforme dans le Keystore).
    pub fn register_server(&self, settings: &ServerSettings, secrets: &ServerSecrets) -> Result<(), Error> {
        let conn = Arc::new(ServerConn::new(settings, secrets)?);
        self.servers.write().unwrap().insert(settings.id, conn);
        self.restart_watchers(); // sinon l'ancien surveillant garde l'ancienne connexion
        Ok(())
    }

    pub fn unregister_server(&self, id: i64) {
        self.servers.write().unwrap().remove(&id);
        self.restart_watchers();
    }

    pub fn conn(&self, id: i64) -> Result<Arc<ServerConn>, Error> {
        self.servers.read().unwrap().get(&id).cloned().ok_or(Error::UnknownServer)
    }

    /// Lance la surveillance de tous les serveurs actifs. Elle suit ensuite seule les
    /// ajouts, modifications et suppressions de serveurs.
    pub fn start_watchers(&self, sink: Arc<dyn Sink>) {
        *self.sink.lock().unwrap() = Some(sink);
        self.restart_watchers();
    }

    pub fn stop_watchers(&self) {
        *self.sink.lock().unwrap() = None;
        self.restart_watchers();
    }

    fn restart_watchers(&self) {
        let mut handles = self.watchers.lock().unwrap();
        for h in handles.drain(..) {
            h.abort();
        }
        let Some(sink) = self.sink.lock().unwrap().clone() else {
            for conn in self.servers.read().unwrap().values() {
                conn.set_watch_state(realtime::WatchState::Stopped);
            }
            return;
        };
        for conn in self.servers.read().unwrap().values().cloned() {
            let task = realtime::watch(conn, self.store.clone(), sink.clone(), self.wake.subscribe(), self.pace.subscribe());
            handles.push(tokio::spawn(task));
        }
    }

    /// État de la surveillance de chaque serveur actif.
    pub fn watch_statuses(&self) -> Vec<(i64, realtime::WatchStatus)> {
        self.servers.read().unwrap().iter().map(|(id, c)| (*id, c.watch_status())).collect()
    }

    /// À appeler sur changement de réseau (NetworkCallback Android) : refait la sonde.
    pub fn network_changed(&self) {
        for conn in self.servers.read().unwrap().values() {
            conn.forget_route();
        }
        self.wake.send_modify(|n| *n += 1);
    }

    /// Téléphone en veille (`true`) : lectures espacées, une tout de suite puis à chaque [`Core::poll`].
    pub fn set_polling(&self, polling: bool) {
        self.pace.send_if_modified(|p| std::mem::replace(&mut p.polling, polling) != polling);
    }

    /// Lecture demandée par Android ; rend la main une fois faite (ou au bout de 55 s), pour laisser le téléphone se rendormir.
    pub async fn poll(&self) {
        if self.sink.lock().unwrap().is_none() || !self.pace.borrow().polling {
            return;
        }
        let mut tick = 0;
        self.pace.send_modify(|p| {
            p.tick += 1;
            tick = p.tick;
        });
        let conns: Vec<_> = self.servers.read().unwrap().values().cloned().collect();
        let _ = tokio::time::timeout(std::time::Duration::from_secs(55), async {
            for conn in conns {
                let _ = conn.polled.subscribe().wait_for(|done| *done >= tick).await;
            }
        })
        .await;
    }

    /// Cookies capturés par la WebView SSO pour ce serveur.
    /// Conservés chiffrés avec les autres secrets : la session SSO survit au redémarrage.
    pub async fn set_sso_cookies(&self, server_id: i64, cookies: &str) -> Result<(), Error> {
        let conn = self.conn(server_id)?;
        let mut secrets = self.secrets(server_id).await?;
        secrets.sso_cookies = Some(cookies.to_owned());
        let (nonce, sealed) = self.vault.seal(server_id, &serde_json::to_vec(&secrets)?)?;
        self.store.save_secrets(server_id, &nonce, &sealed).await?;
        conn.set_sso_cookies(cookies);
        self.wake.send_modify(|n| *n += 1);
        Ok(())
    }

    pub async fn config(&self, server_id: i64) -> Result<FrigateConfig, Error> {
        self.conn(server_id)?.get_json("/api/config").await
    }

    pub async fn stats(&self, server_id: i64) -> Result<Stats, Error> {
        self.conn(server_id)?.get_json("/api/stats").await
    }

    /// `query` : paramètres de `/api/review` (cameras, labels, zones, severity, before, after, limit).
    pub async fn reviews(&self, server_id: i64, query: &[(&str, String)]) -> Result<Vec<Review>, Error> {
        self.conn(server_id)?.get_json(&format!("/api/review?{}", query_string(query))).await
    }

    /// Signalisation WebRTC go2rtc : envoie l'offre SDP, renvoie la réponse SDP.
    /// Réception seule (pas de micro). Le média passe ensuite en UDP direct vers go2rtc.
    pub async fn webrtc_answer(&self, server_id: i64, stream: &str, offer_sdp: &str) -> Result<String, Error> {
        let qs: String = url::form_urlencoded::Serializer::new(String::new()).append_pair("src", stream).finish();
        let offer = offer_sdp.to_owned();
        let resp = self
            .conn(server_id)?
            .send(reqwest::Method::POST, &format!("/api/go2rtc/webrtc?{qs}"), move |r| {
                r.header(reqwest::header::CONTENT_TYPE, "application/sdp")
                    .body(offer.clone())
                    .timeout(Duration::from_secs(15))
            })
            .await?;
        Ok(resp.text().await?)
    }

    /// URL locale (proxy) du flux live MP4 de secours.
    pub fn live_mp4_url(&self, server_id: i64, stream: &str) -> String {
        self.proxy.url(server_id, &format!("/live/{stream}.mp4"))
    }

    /// Snooze local : plus de notification pour cette caméra pendant `minutes`.
    pub async fn snooze(&self, server_id: i64, camera: &str, minutes: u32) -> Result<(), Error> {
        let until = realtime::now_ts() + f64::from(minutes) * 60.0;
        self.store.snooze(server_id, camera, until).await
    }

    /// « Ce n'était rien » : retient les objets de la review pour les conseils, et la marque vue.
    pub async fn mark_false_alarm(&self, server_id: i64, review_id: &str) -> Result<(), Error> {
        if !control::valid_id(review_id) {
            return Err(Error::BadPath);
        }
        let conn = self.conn(server_id)?;
        let review: Review = conn.get_json(&format!("/api/review/{review_id}")).await?;
        for id in review.data.detections.iter().filter(|id| control::valid_id(id)) {
            // Objet déjà supprimé par la rétention : rien à en apprendre.
            if let Ok(ev) = conn.get_json::<model::Event>(&format!("/api/events/{id}")).await {
                self.store.add_false_alarm(server_id, review_id, &ev, realtime::now_ts()).await?;
            }
        }
        let body = serde_json::json!({ "ids": [review_id], "reviewed": true });
        conn.write_json(reqwest::Method::POST, "/api/reviews/viewed", &body).await.map(drop)
    }

    pub async fn snoozes(&self) -> Result<Vec<(i64, String, f64)>, Error> {
        self.store.snoozes(realtime::now_ts()).await
    }

    pub async fn unsnooze(&self, server_id: i64, camera: &str) -> Result<(), Error> {
        self.store.unsnooze(server_id, camera).await
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn ct_eq_works() {
        assert!(super::ct_eq(b"abc", b"abc"));
        assert!(!super::ct_eq(b"abc", b"abd"));
        assert!(!super::ct_eq(b"abc", b"ab"));
    }
}
