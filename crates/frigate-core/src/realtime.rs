//! Surveillance en arrière-plan d'un serveur : WebSocket Frigate `/ws` (LAN, VPN ou
//! Pangolin), rattrapage par `/api/review?after=` à chaque (re)connexion, et polling
//! toutes les minutes au plus si le WebSocket est indisponible.

use crate::model::{Review, ReviewMsg, ReviewMsgKind, WsEnvelope};
use crate::net::ServerConn;
use crate::notify::{self, NotificationRequest};
use crate::store::Store;
use crate::Error;
use futures_util::StreamExt;
use reqwest_websocket::Message;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::watch;

/// Frigate publie au moins `stats` toutes les 60 s : au-delà, la connexion est morte.
#[cfg(not(test))]
const WS_IDLE_TIMEOUT: Duration = Duration::from_secs(180);
#[cfg(test)]
const WS_IDLE_TIMEOUT: Duration = Duration::from_secs(1);
const RETRY_MIN: Duration = Duration::from_secs(5);
/// Intervalle maximal entre deux tentatives, donc période du polling de secours.
const RETRY_MAX: Duration = Duration::from_secs(60);
/// Attente quand une connexion SSO est requise (relancée plus tôt par un réveil).
const AUTH_WAIT: Duration = Duration::from_secs(15 * 60);
/// Au premier lancement ou après une longue coupure, on ne rattrape pas au-delà.
const MAX_CATCH_UP_SECS: f64 = 6.0 * 3600.0;
const CATCH_UP_OVERLAP_SECS: f64 = 60.0;
const CATCH_UP_PAGE: usize = 100;
/// Garde-fou : 2 000 reviews au plus par rattrapage, soit bien plus que 6 h d'activité.
const CATCH_UP_MAX_PAGES: usize = 20;

/// État de la surveillance d'un serveur, affiché par l'interface.
#[derive(Debug, Clone, PartialEq)]
pub enum WatchState {
    Stopped,
    Connecting,
    /// WebSocket ouvert : les alertes arrivent en direct.
    Connected,
    AuthRequired,
    /// Dernière erreur ; nouvel essai automatique.
    Failed(String),
}

#[derive(Debug, Clone)]
pub struct WatchStatus {
    pub state: WatchState,
    /// Secondes Unix du passage dans cet état.
    pub since: f64,
}

/// Reçoit les résultats du moteur (implémenté côté Kotlin via JNI).
pub trait Sink: Send + Sync + 'static {
    fn notify(&self, n: NotificationRequest);
    /// La session SSO a expiré : afficher « Reconnexion requise ».
    fn auth_required(&self, server_id: i64);
}

/// Boucle de surveillance d'un serveur ; s'arrête quand la tâche est annulée ou quand
/// l'émetteur de `wake` (le `Core`) disparaît.
/// `wake` est incrémenté à chaque changement de réseau ou nouvelle session SSO.
pub async fn watch(conn: Arc<ServerConn>, store: Store, sink: Arc<dyn Sink>, mut wake: watch::Receiver<u64>) {
    let mut delay = RETRY_MIN;
    conn.set_watch_state(WatchState::Connecting);
    loop {
        // Sans émetteur, `changed()` répond tout de suite en erreur : on bouclerait sans pause.
        if wake.has_changed().is_err() {
            return;
        }
        let wait = match run_once(&conn, &store, &*sink, &mut wake).await {
            Ok(()) => {
                delay = RETRY_MIN;
                conn.set_watch_state(WatchState::Connecting);
                continue; // réveillé : on se reconnecte tout de suite
            }
            Err(Error::AuthRequired) => {
                conn.set_watch_state(WatchState::AuthRequired);
                sink.auth_required(conn.id);
                AUTH_WAIT
            }
            Err(e) => {
                tracing::info!(server = conn.id, error = %e, "surveillance interrompue");
                conn.set_watch_state(WatchState::Failed(e.to_string()));
                delay = (delay * 2).min(RETRY_MAX);
                delay
            }
        };
        tokio::select! {
            _ = tokio::time::sleep(wait) => {}
            _ = wake.changed() => { delay = RETRY_MIN; }
        }
    }
}

/// `Ok(())` : réveil demandé. `Err` : à réessayer plus tard.
pub(crate) async fn run_once(
    conn: &ServerConn,
    store: &Store,
    sink: &dyn Sink,
    wake: &mut watch::Receiver<u64>,
) -> Result<(), Error> {
    conn.ensure_session().await?;
    catch_up(conn, store, sink).await?;
    let mut ws = conn.websocket("/ws").await?;
    conn.set_watch_state(WatchState::Connected);
    // Dernier instant où la connexion était sûrement vivante. Une connexion morte en
    // silence n'est détectée qu'après WS_IDLE_TIMEOUT : reprendre plus tard perdrait
    // les reviews de cet intervalle.
    let mut alive = now_ts();
    let result = loop {
        tokio::select! {
            msg = tokio::time::timeout(WS_IDLE_TIMEOUT, ws.next()) => match msg {
                Ok(Some(Ok(m))) => {
                    alive = now_ts();
                    if let Message::Text(text) = m {
                        on_text(conn, store, sink, &text).await;
                    }
                }
                Ok(Some(Err(e))) => break Err(e.into()),
                Ok(None) | Err(_) => break Err(Error::Offline),
            },
            _ = wake.changed() => {
                conn.forget_route();
                break Ok(());
            }
        }
    };
    // Le rattrapage suivant reprendra d'ici.
    store.set_poll_cursor(conn.id, alive).await?;
    result
}

pub(crate) async fn on_text(conn: &ServerConn, store: &Store, sink: &dyn Sink, text: &str) {
    let Ok(env) = serde_json::from_str::<WsEnvelope>(text) else { return };
    if env.topic != "reviews" {
        return;
    }
    let Some(msg) = env.decode::<ReviewMsg>() else {
        tracing::warn!("message reviews illisible");
        return;
    };
    deliver(conn, store, sink, &msg).await;
}

async fn deliver(conn: &ServerConn, store: &Store, sink: &dyn Sink, msg: &ReviewMsg) {
    let now_local = chrono::Local::now().naive_local();
    match notify::handle(conn, store, msg, now_ts(), now_local).await {
        Ok(Some(n)) => sink.notify(n),
        Ok(None) => {}
        Err(e) => tracing::warn!(error = %e, "notification non traitée"),
    }
}

/// Repasse les reviews terminées ou en cours depuis la dernière connexion.
pub(crate) async fn catch_up(conn: &ServerConn, store: &Store, sink: &dyn Sink) -> Result<(), Error> {
    let now = now_ts();
    store.purge(now).await?;
    let Some(cursor) = store.poll_cursor(conn.id).await? else {
        // Premier lancement : pas de rafale de vieilles alertes.
        return store.set_poll_cursor(conn.id, now).await;
    };
    let after = cursor.max(now - MAX_CATCH_UP_SECS) - CATCH_UP_OVERLAP_SECS;
    // Frigate renvoie les plus récentes d'abord : on recule page par page avec `before`
    // (filtre `start_time < before`) jusqu'à une page incomplète.
    let mut reviews: Vec<Review> = Vec::new();
    let mut before = None;
    for _ in 0..CATCH_UP_MAX_PAGES {
        let mut url = format!("/api/review?after={after}&limit={CATCH_UP_PAGE}");
        if let Some(b) = before {
            url.push_str(&format!("&before={b}"));
        }
        let page: Vec<Review> = conn.get_json(&url).await?;
        let full = page.len() == CATCH_UP_PAGE;
        before = page.iter().map(|r| r.start_time).reduce(f64::min);
        reviews.extend(page);
        if !full || before.is_none() {
            break;
        }
    }
    reviews.sort_by(|a, b| a.start_time.total_cmp(&b.start_time));
    for review in reviews {
        let kind = if review.data.metadata.is_some() { ReviewMsgKind::Genai } else { ReviewMsgKind::Update };
        deliver(conn, store, sink, &ReviewMsg { kind, after: review }).await;
    }
    store.set_poll_cursor(conn.id, now).await
}

pub(crate) fn now_ts() -> f64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64())
}
