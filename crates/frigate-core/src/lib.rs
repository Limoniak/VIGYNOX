//! `frigate-core` : cœur du client mobile Frigate en lecture seule.
//! Réseau (local/distant, Pangolin, mTLS), notifications locales, proxy média.
//! Doit tourner dans un runtime tokio (créé par la couche FFI).

pub mod model;
pub mod net;
pub mod notify;
pub mod proxy;
pub mod realtime;
pub mod store;
pub mod tls;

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

/// Comparaison en temps constant (jetons, empreintes).
pub fn ct_eq(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

pub struct Core {
    pub store: Store,
    servers: Servers,
    pub proxy: MediaProxy,
    wake: watch::Sender<u64>,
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
    pub async fn open(db_path: &std::path::Path) -> Result<Arc<Self>, Error> {
        let servers = Servers::default();
        Ok(Arc::new(Self {
            store: Store::open(db_path).await?,
            proxy: MediaProxy::start(servers.clone()).await?,
            servers,
            wake: watch::channel(0).0,
            watchers: Mutex::new(Vec::new()),
            sink: Mutex::new(None),
        }))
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
        let Some(sink) = self.sink.lock().unwrap().clone() else { return };
        for conn in self.servers.read().unwrap().values().cloned() {
            let task = realtime::watch(conn, self.store.clone(), sink.clone(), self.wake.subscribe());
            handles.push(tokio::spawn(task));
        }
    }

    /// À appeler sur changement de réseau (NetworkCallback Android) : refait la sonde.
    pub fn network_changed(&self) {
        for conn in self.servers.read().unwrap().values() {
            conn.forget_route();
        }
        self.wake.send_modify(|n| *n += 1);
    }

    /// Cookies capturés par la WebView SSO pour ce serveur.
    pub fn set_sso_cookies(&self, server_id: i64, cookies: &str) -> Result<(), Error> {
        self.conn(server_id)?.set_sso_cookies(cookies);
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
        let qs: String = url::form_urlencoded::Serializer::new(String::new()).extend_pairs(query).finish();
        self.conn(server_id)?.get_json(&format!("/api/review?{qs}")).await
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
        let until = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0.0, |d| d.as_secs_f64())
            + f64::from(minutes) * 60.0;
        self.store.snooze(server_id, camera, until).await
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
