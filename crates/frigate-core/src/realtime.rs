//! Surveillance en arrière-plan d'un serveur : WebSocket Frigate `/ws` (LAN, VPN ou
//! Pangolin), rattrapage par `/api/review?after=` à chaque (re)connexion, et polling
//! toutes les minutes au plus si le WebSocket est indisponible. Téléphone en veille, au choix de l'utilisateur :
//! lecture espacée (`Pace`), car Frigate diffuse tout à chaque WebSocket et réveillerait la radio sans arrêt.

use crate::model::{FrigateConfig, Review, ReviewMsg, ReviewMsgKind, Severity, Stats, WsEnvelope};
use crate::net::ServerConn;
use crate::notify::{self, NotificationRequest, Outcome};
use crate::store::Store;
use crate::Error;
use futures_util::StreamExt;
use reqwest_websocket::Message;
use std::collections::{BTreeSet, HashMap};
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::watch;
use tokio::time::Instant;

/// Frigate publie au moins `stats` toutes les 60 s : au-delà, la connexion est morte.
#[cfg(not(test))]
fn ws_idle_timeout() -> Duration {
    Duration::from_secs(180)
}
/// Tests : 1 s, pour voir vite une connexion morte ; sauf contre un vrai Frigate, qui se tait parfois plus longtemps.
#[cfg(test)]
fn ws_idle_timeout() -> Duration {
    Duration::from_secs(if std::env::var_os("FRIGATE_DEMO").is_some() { 180 } else { 1 })
}
const RETRY_MIN: Duration = Duration::from_secs(5);
/// Intervalle maximal entre deux tentatives, donc période du polling de secours.
const RETRY_MAX: Duration = Duration::from_secs(60);
/// Entre deux lectures espacées, c'est Android qui réveille ; au-delà, on relit quand même.
const POLL_IDLE: Duration = Duration::from_secs(3600);
/// Attente quand une connexion SSO est requise (relancée plus tôt par un réveil).
const AUTH_WAIT: Duration = Duration::from_secs(15 * 60);
/// Refus signalé une fois, puis rappelé à ce rythme : pas une sonnerie à chaque essai.
const AUTH_REPEAT: Duration = Duration::from_secs(12 * 3600);
/// Au premier lancement ou après une longue coupure, on ne rattrape pas au-delà.
const MAX_CATCH_UP_SECS: f64 = 6.0 * 3600.0;
const CATCH_UP_OVERLAP_SECS: f64 = 60.0;
const CATCH_UP_PAGE: usize = 100;
/// Garde-fou : 2 000 reviews au plus par rattrapage, soit bien plus que 6 h d'activité.
const CATCH_UP_MAX_PAGES: usize = 20;

/// Rythme de la surveillance, fixé par Android.
#[derive(Debug, Clone, Copy, Default)]
pub struct Pace {
    /// Pas de WebSocket : une lecture à chaque `tick`.
    pub polling: bool,
    pub tick: u64,
}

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
    /// Le serveur refuse la connexion : session SSO expirée (`sso`), sinon identifiants Frigate refusés.
    fn auth_required(&self, server_id: i64, sso: bool);
    /// Une caméra activée ne transmet plus d'image. `label` : nom d'affichage.
    fn camera_offline(&self, _server_id: i64, _camera: &str, _label: &str) {}
    /// Serveur injoignable depuis `DOWN_ALERT` (`down`), ou de nouveau joignable (connexion acceptée comprise).
    /// Rend `false` pour être rappelé plus tard (téléphone lui-même sans réseau).
    fn server_down(&self, _server_id: i64, _name: &str, _down: bool) -> bool {
        true
    }
}

/// Coupure trop longue pour un redémarrage : l'utilisateur croit être prévenu et ne l'est plus.
const DOWN_ALERT: f64 = 600.0;

/// Ce que la surveillance d'un serveur retient d'une connexion à l'autre.
#[derive(Default)]
pub(crate) struct Memory {
    pub(crate) offline: OfflineWatch,
    /// Reviews à réévaluer : échéance, id, début.
    pending: Vec<(Instant, String, f64)>,
    /// Secondes Unix : `Instant` s'arrête quand le téléphone dort.
    down_since: Option<f64>,
    down_reported: bool,
    /// Dernier signalement d'un refus de connexion.
    auth_reported: Option<Instant>,
}

impl Memory {
    fn later(&mut self, review: &Review, secs: f64) {
        self.pending.retain(|p| p.1 != review.id);
        self.pending.push((Instant::now() + Duration::from_secs_f64(secs), review.id.clone(), review.start_time));
    }

    fn next_due(&self) -> Option<Instant> {
        self.pending.iter().map(|p| p.0).min()
    }
}

/// Une même caméra n'est signalée hors ligne qu'une fois par heure (caméra instable).
const OFFLINE_REPEAT_SECS: f64 = 3600.0;
/// Comme l'interface de Frigate : pas d'alerte pendant son démarrage.
const OFFLINE_MIN_UPTIME: u64 = 60;

/// Caméras qui passent hors ligne, d'après les `stats` du WebSocket.
#[derive(Default)]
pub(crate) struct OfflineWatch {
    /// Caméras hors ligne au message précédent ; `None` en début de connexion.
    previous: Option<BTreeSet<String>>,
    alerted: HashMap<String, f64>,
}

impl OfflineWatch {
    /// Caméras à signaler : hors ligne maintenant, en ligne au message précédent.
    pub(crate) fn changes(&mut self, stats: &Stats, now: f64) -> Vec<String> {
        if stats.service.uptime < OFFLINE_MIN_UPTIME {
            return Vec::new();
        }
        let off: BTreeSet<String> = stats.cameras.iter().filter(|(_, c)| !c.online()).map(|(n, _)| n.clone()).collect();
        let fresh = match &self.previous {
            // Déjà hors ligne à la connexion : pas d'alerte à chaque reconnexion.
            None => Vec::new(),
            Some(prev) => off
                .difference(prev)
                .filter(|n| self.alerted.get(*n).is_none_or(|t| now - t >= OFFLINE_REPEAT_SECS))
                .cloned()
                .collect(),
        };
        for n in &fresh {
            self.alerted.insert(n.clone(), now);
        }
        self.previous = Some(off);
        fresh
    }
}


/// Boucle de surveillance d'un serveur ; s'arrête quand la tâche est annulée ou quand
/// l'émetteur de `wake` (le `Core`) disparaît.
/// `wake` est incrémenté à chaque changement de réseau ou nouvelle session SSO.
pub async fn watch(conn: Arc<ServerConn>, store: Store, sink: Arc<dyn Sink>, mut wake: watch::Receiver<u64>, mut pace: watch::Receiver<Pace>) {
    let mut delay = RETRY_MIN;
    let mut mem = Memory::default();
    conn.set_watch_state(WatchState::Connecting);
    loop {
        // Sans émetteur, `changed()` répond tout de suite en erreur : on bouclerait sans pause.
        if wake.has_changed().is_err() {
            return;
        }
        let now = *pace.borrow_and_update();
        let result = match now.polling {
            true => poll_once(&conn, &store, &*sink, &mut mem).await,
            false => run_once(&conn, &store, &*sink, &mut wake, &mut pace, &mut mem).await,
        };
        if conn.watch_status().state == WatchState::Connected {
            delay = RETRY_MIN; // la connexion marchait : une coupure ponctuelle se rattrape vite
        }
        let auth = matches!(result, Err(Error::AuthRequired | Error::BadCredentials));
        let wait = match result {
            Ok(()) if now.polling => POLL_IDLE,
            Ok(()) => {
                delay = RETRY_MIN;
                mem.down_since = None; // le réseau du téléphone a changé : le compte repart
                conn.set_watch_state(WatchState::Connecting);
                continue; // réveillé : on se reconnecte tout de suite
            }
            // Mot de passe changé : insister ferait bloquer le compte par Frigate, et personne ne le saurait.
            Err(e @ (Error::AuthRequired | Error::BadCredentials)) => {
                let sso = matches!(e, Error::AuthRequired);
                conn.set_watch_state(if sso { WatchState::AuthRequired } else { WatchState::Failed(e.to_string()) });
                if mem.auth_reported.is_none_or(|t| t.elapsed() >= AUTH_REPEAT) {
                    mem.auth_reported = Some(Instant::now());
                    sink.auth_required(conn.id, sso);
                }
                AUTH_WAIT
            }
            Err(e) => {
                tracing::info!(server = conn.id, error = %e, "surveillance interrompue");
                conn.set_watch_state(WatchState::Failed(e.to_string()));
                // Route locale devenue injoignable (ou de nouveau joignable) : refaire le choix.
                conn.forget_route();
                let since = *mem.down_since.get_or_insert_with(now_ts);
                if !mem.down_reported && now_ts() - since >= DOWN_ALERT {
                    mem.down_reported = sink.server_down(conn.id, &conn.name, true);
                }
                let wait = delay;
                delay = (delay * 2).min(RETRY_MAX);
                wait
            }
        };
        conn.polled.send_replace(now.tick);
        let until = now_ts() + wait.as_secs_f64();
        loop {
            tokio::select! {
                _ = tokio::time::sleep(Duration::from_secs_f64((until - now_ts()).max(0.0))) => break,
                _ = wake.changed() => {
                    delay = RETRY_MIN;
                    mem.down_since = None;
                    break;
                }
                changed = pace.changed() => {
                    if changed.is_err() || !auth || now_ts() >= until {
                        break;
                    }
                    // Identifiants refusés : une lecture programmée n'insiste pas avant l'heure.
                    conn.polled.send_replace(pace.borrow_and_update().tick);
                }
            }
        }
    }
}

/// Connexion acceptée : la panne ou le refus éventuel est terminé.
fn connected(conn: &ServerConn, sink: &dyn Sink, mem: &mut Memory) {
    conn.set_watch_state(WatchState::Connected);
    mem.down_since = None;
    mem.down_reported = false;
    mem.auth_reported = None;
    // À chaque connexion : une notification de panne a pu survivre à un redémarrage de la surveillance.
    sink.server_down(conn.id, &conn.name, false);
}

/// Une lecture, téléphone en veille : alertes depuis la précédente (celles en cours comprises) et caméras hors ligne.
pub(crate) async fn poll_once(conn: &ServerConn, store: &Store, sink: &dyn Sink, mem: &mut Memory) -> Result<(), Error> {
    mem.pending.clear(); // relues par le rattrapage
    if let Some(start) = catch_up(conn, store, sink, mem).await? {
        crate::push::check_missed(store, conn.id, start).await?;
    }
    connected(conn, sink, mem);
    // Présence à confirmer, visage à reconnaître : quelques secondes, le téléphone reste éveillé.
    while let Some(due) = mem.next_due() {
        tokio::time::sleep_until(due).await;
        recheck(conn, store, sink, mem).await?;
    }
    // Les alertes sont passées : des statistiques refusées ne font pas une panne.
    if let Ok(stats) = conn.get_json::<Stats>("/api/stats").await {
        report_offline(conn, store, sink, mem.offline.changes(&stats, now_ts())).await;
    }
    Ok(())
}

/// `Ok(())` : réveil ou lecture espacée demandés. `Err` : à réessayer plus tard.
pub(crate) async fn run_once(
    conn: &ServerConn,
    store: &Store,
    sink: &dyn Sink,
    wake: &mut watch::Receiver<u64>,
    pace: &mut watch::Receiver<Pace>,
    mem: &mut Memory,
) -> Result<(), Error> {
    mem.offline.previous = None;
    mem.pending.clear(); // relues par le rattrapage
    conn.ensure_session().await?;
    catch_up(conn, store, sink, mem).await?;
    let mut ws = conn.websocket("/ws").await?;
    connected(conn, sink, mem);
    // Dernier instant où la connexion était sûrement vivante. Une connexion morte en
    // silence n'est détectée qu'après ws_idle_timeout() : reprendre plus tard perdrait
    // les reviews de cet intervalle.
    let mut alive = now_ts();
    let result = loop {
        let due = mem.next_due();
        tokio::select! {
            _ = tokio::time::sleep_until(due.unwrap_or_else(Instant::now)), if due.is_some() => {
                if let Err(e) = recheck(conn, store, sink, mem).await {
                    break Err(e);
                }
            }
            msg = tokio::time::timeout(ws_idle_timeout(), ws.next()) => match msg {
                Ok(Some(Ok(m))) => {
                    alive = now_ts();
                    if let Message::Text(text) = m {
                        on_text(conn, store, sink, &text, mem).await;
                    }
                }
                Ok(Some(Err(e))) => break Err(e.into()),
                Ok(None) | Err(_) => break Err(Error::Offline),
            },
            _ = wake.changed() => {
                conn.forget_route();
                break Ok(());
            }
            _ = async { pace.wait_for(|p| p.polling).await.map(drop) } => break Ok(()),
        }
    };
    // Le rattrapage suivant reprendra d'ici.
    let oldest = mem.pending.iter().map(|p| p.2).fold(alive, f64::min);
    store.set_poll_cursor(conn.id, oldest).await?;
    result
}

/// Relit et réévalue les reviews arrivées à échéance.
async fn recheck(conn: &ServerConn, store: &Store, sink: &dyn Sink, mem: &mut Memory) -> Result<(), Error> {
    let now = Instant::now();
    while let Some(i) = mem.pending.iter().position(|p| p.0 <= now) {
        let id = mem.pending[i].1.clone();
        match conn.get_json::<Review>(&format!("/api/review/{id}")).await {
            Ok(after) => {
                mem.pending.swap_remove(i);
                deliver(conn, store, sink, &ReviewMsg { kind: ReviewMsgKind::Update, after }, mem).await;
            }
            // Supprimée entre-temps, ou refus qui ne changera pas.
            Err(Error::Http(404 | 400) | Error::Rejected(_) | Error::Json(_)) => drop(mem.pending.swap_remove(i)),
            Err(e) => return Err(e), // gardée : le rattrapage la reprendra
        }
    }
    Ok(())
}

pub(crate) async fn on_text(conn: &ServerConn, store: &Store, sink: &dyn Sink, text: &str, mem: &mut Memory) {
    let Ok(env) = serde_json::from_str::<WsEnvelope>(text) else { return };
    if env.topic == "stats" {
        if let Some(stats) = env.decode::<Stats>() {
            report_offline(conn, store, sink, mem.offline.changes(&stats, now_ts())).await;
        }
        return;
    }
    if env.topic != "reviews" {
        return;
    }
    let Some(msg) = env.decode::<ReviewMsg>() else {
        tracing::warn!("message reviews illisible");
        return;
    };
    deliver(conn, store, sink, &msg, mem).await;
}

async fn report_offline(conn: &ServerConn, store: &Store, sink: &dyn Sink, cameras: Vec<String>) {
    if cameras.is_empty() {
        return;
    }
    // Une caméra désactivée n'envoie plus d'image non plus : la config dit laquelle l'est.
    // Config illisible : on signale quand même, mieux vaut une alerte de trop.
    let config = conn.get_json::<FrigateConfig>("/api/config").await.ok();
    for camera in cameras {
        if config.as_ref().is_none_or(|c| c.cameras.get(&camera).is_none_or(|c| c.enabled)) {
            sink.camera_offline(conn.id, &camera, &store.camera_label(conn.id, &camera).await);
        }
    }
}

async fn deliver(conn: &ServerConn, store: &Store, sink: &dyn Sink, msg: &ReviewMsg, mem: &mut Memory) {
    let now_local = chrono::Local::now().naive_local();
    match notify::handle(conn, store, msg, now_ts(), now_local).await {
        Ok(Outcome::Notify(n)) => sink.notify(*n),
        Ok(Outcome::Later(secs)) => mem.later(&msg.after, secs),
        Ok(Outcome::Ignore) => {}
        Err(e) => tracing::warn!(error = %e, "notification non traitée"),
    }
}

/// Repasse les reviews terminées ou en cours depuis la dernière connexion. Rend le début de la dernière alerte
/// nouvelle, sauf toute récente : son réveil par Google est peut-être encore en route.
pub(crate) async fn catch_up(conn: &ServerConn, store: &Store, sink: &dyn Sink, mem: &mut Memory) -> Result<Option<f64>, Error> {
    let now = now_ts();
    store.purge(now).await?;
    let Some(cursor) = store.poll_cursor(conn.id).await? else {
        // Premier lancement : pas de rafale de vieilles alertes.
        store.set_poll_cursor(conn.id, now).await?;
        return Ok(None);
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
    let fresh = |r: &&Review| r.severity == Severity::Alert && r.start_time > cursor && r.start_time < now - 30.0;
    let last_alert = reviews.iter().filter(fresh).map(|r| r.start_time).next_back();
    for review in reviews {
        let kind = if review.data.metadata.is_some() { ReviewMsgKind::Genai } else { ReviewMsgKind::Update };
        deliver(conn, store, sink, &ReviewMsg { kind, after: review }, mem).await;
    }
    store.set_poll_cursor(conn.id, now).await?;
    Ok(last_alert)
}

pub fn now_ts() -> f64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stats(uptime: u64, cams: &[(&str, f64)]) -> Stats {
        let cameras: serde_json::Map<_, _> =
            cams.iter().map(|(n, fps)| (n.to_string(), serde_json::json!({ "camera_fps": fps }))).collect();
        serde_json::from_value(serde_json::json!({ "cameras": cameras, "service": { "uptime": uptime } })).unwrap()
    }

    #[test]
    fn offline_only_on_transition_and_once_per_hour() {
        let mut w = OfflineWatch::default();
        // Frigate démarre : rien.
        assert!(w.changes(&stats(10, &[("a", 0.0), ("b", 5.0)]), 0.0).is_empty());
        // Début de connexion : « a » déjà hors ligne, pas d'alerte.
        assert!(w.changes(&stats(100, &[("a", 0.0), ("b", 5.0)]), 1.0).is_empty());
        assert_eq!(w.changes(&stats(115, &[("a", 0.0), ("b", 0.0)]), 15.0), ["b"]);
        // « b » revient puis retombe dans l'heure : pas de nouvelle alerte.
        assert!(w.changes(&stats(130, &[("a", 0.0), ("b", 5.0)]), 30.0).is_empty());
        assert!(w.changes(&stats(145, &[("a", 0.0), ("b", 0.0)]), 45.0).is_empty());
        assert!(w.changes(&stats(160, &[("a", 0.0), ("b", 5.0)]), 3700.0).is_empty());
        assert_eq!(w.changes(&stats(175, &[("a", 0.0), ("b", 0.0)]), 3715.0), ["b"]);
    }
}
