//! API exposée à Dart (flutter_rust_bridge). Fine couche au-dessus de `frigate_core` :
//! types simples, erreurs lisibles, et un runtime tokio unique pour tout le core.

use frigate_core::net::{AuthKind, Route, ServerSecrets, ServerSettings};
use frigate_core::model::Severity;
use frigate_core::notify::Rule;
use frigate_core::{Core, Error};
use std::future::Future;
use std::sync::{Arc, LazyLock};

pub(crate) static RUNTIME: LazyLock<tokio::runtime::Runtime> = LazyLock::new(|| {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .expect("runtime tokio")
});
// Partagé par l'interface Flutter et le service de notifications (même processus, même .so).
static CORE: tokio::sync::OnceCell<Arc<Core>> = tokio::sync::OnceCell::const_new();

/// Erreur présentée à l'interface.
#[derive(Debug)]
pub struct CoreError {
    pub kind: CoreErrorKind,
    /// Message en français, à afficher tel quel.
    pub message: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreErrorKind {
    /// La session Pangolin (SSO) doit être renouvelée dans la WebView.
    AuthRequired,
    BadCredentials,
    Offline,
    /// Saisie refusée (URL en http, en-tête réservé…).
    Invalid,
    Other,
}

impl CoreError {
    fn other(message: impl Into<String>) -> Self {
        Self { kind: CoreErrorKind::Other, message: message.into() }
    }
}

impl From<Error> for CoreError {
    fn from(e: Error) -> Self {
        let kind = match &e {
            Error::AuthRequired => CoreErrorKind::AuthRequired,
            Error::BadCredentials | Error::Unauthorized { .. } => CoreErrorKind::BadCredentials,
            Error::Offline | Error::Network(_) => CoreErrorKind::Offline,
            Error::Config(_) | Error::Tls(_) => CoreErrorKind::Invalid,
            _ => CoreErrorKind::Other,
        };
        Self { kind, message: e.to_string() }
    }
}

#[derive(Debug, Clone, Copy)]
pub enum AuthKindDto {
    None,
    Frigate,
    Basic,
}

#[derive(Debug, Clone)]
pub struct ServerView {
    pub id: i64,
    pub name: String,
    pub local_url: Option<String>,
    pub remote_url: Option<String>,
    pub auth_kind: AuthKindDto,
    pub username: Option<String>,
    pub local_tls_pin: Option<String>,
    /// `false` : secrets illisibles (clé perdue) ou configuration refusée, à ressaisir.
    pub active: bool,
}

#[derive(Debug, Clone)]
pub struct HeaderEntry {
    pub name: String,
    pub value: String,
}

/// Secrets saisis. Envoyés seulement quand l'utilisateur les modifie.
#[derive(Debug, Clone)]
pub struct SecretsInput {
    pub password: Option<String>,
    pub remote_headers: Vec<HeaderEntry>,
    pub client_identity_pem: Option<String>,
}

#[derive(Debug, Clone)]
pub struct ServerInput {
    /// 0 pour un nouveau serveur.
    pub id: i64,
    pub name: String,
    pub local_url: Option<String>,
    pub remote_url: Option<String>,
    pub auth_kind: AuthKindDto,
    pub username: Option<String>,
    pub local_tls_pin: Option<String>,
    /// `None` : garder les secrets déjà enregistrés.
    pub secrets: Option<SecretsInput>,
}

#[derive(Debug, Clone, Copy)]
pub enum RouteDto {
    Local,
    Remote,
}

#[derive(Debug, Clone)]
pub struct ServerStatus {
    pub route: RouteDto,
    pub version: String,
}

#[flutter_rust_bridge::frb(init)]
pub fn init_app() {
    flutter_rust_bridge::setup_default_user_utils();
}

/// Ouvre la base et active les serveurs. `data_key` vient du Keystore Android.
/// Sans effet si le core est déjà ouvert (redémarrage à chaud de Flutter).
pub async fn init_core(db_path: String, data_key: Vec<u8>) -> Result<(), CoreError> {
    open_core(db_path, data_key).await.map(|_| ())
}

/// Ouvre le core une seule fois, même si l'interface et le service démarrent en même temps.
pub(crate) async fn open_core(db_path: String, data_key: Vec<u8>) -> Result<Arc<Core>, CoreError> {
    // Journaux du core visibles dans logcat (balise « frigate »). Jamais de secret journalisé :
    // les jetons et mots de passe ne passent que dans les en-têtes, pas dans les messages.
    #[cfg(target_os = "android")]
    android_logger::init_once(
        android_logger::Config::default().with_tag("frigate").with_max_level(log::LevelFilter::Info),
    );
    run(async move {
        CORE.get_or_try_init(|| Core::open(std::path::Path::new(&db_path), &data_key))
            .await
            .cloned()
    })
    .await
}

pub async fn list_servers() -> Result<Vec<ServerView>, CoreError> {
    let core = core()?;
    let list = run({
        let core = core.clone();
        async move { core.servers().await }
    })
    .await?;
    Ok(list
        .into_iter()
        .map(|s| ServerView {
            active: core.conn(s.id).is_ok(),
            id: s.id,
            name: s.name,
            local_url: s.local_url,
            remote_url: s.remote_url,
            auth_kind: match s.auth_kind {
                AuthKind::None => AuthKindDto::None,
                AuthKind::Frigate => AuthKindDto::Frigate,
                AuthKind::Basic => AuthKindDto::Basic,
            },
            username: s.username,
            local_tls_pin: s.local_tls_pin,
        })
        .collect())
}

pub async fn save_server(input: ServerInput) -> Result<i64, CoreError> {
    let core = core()?;
    let blank = |v: Option<String>| v.map(|s| s.trim().to_owned()).filter(|s| !s.is_empty());
    let settings = ServerSettings {
        id: input.id,
        name: input.name.trim().to_owned(),
        local_url: blank(input.local_url),
        remote_url: blank(input.remote_url),
        auth_kind: match input.auth_kind {
            AuthKindDto::None => AuthKind::None,
            AuthKindDto::Frigate => AuthKind::Frigate,
            AuthKindDto::Basic => AuthKind::Basic,
        },
        username: blank(input.username),
        local_tls_pin: blank(input.local_tls_pin),
    };
    let secrets = input.secrets.map(|s| ServerSecrets {
        password: s.password.filter(|p| !p.is_empty()),
        remote_headers: s.remote_headers.into_iter().map(|h| (h.name, h.value)).collect(),
        client_identity_pem: blank(s.client_identity_pem),
        sso_cookies: None,
    });
    run(async move { core.save_server(&settings, secrets).await }).await
}

pub async fn delete_server(id: i64) -> Result<(), CoreError> {
    let core = core()?;
    run(async move { core.delete_server(id).await }).await
}

/// Teste la connexion : route choisie (local ou distant), session, version de Frigate.
pub async fn check_server(id: i64) -> Result<ServerStatus, CoreError> {
    let core = core()?;
    run(async move {
        let conn = core.conn(id)?;
        conn.forget_route();
        let route = conn.probe().await?;
        let version = String::from_utf8_lossy(&conn.get_bytes("/api/version", 64).await?).trim().to_owned();
        Ok(ServerStatus {
            route: match route {
                Route::Local => RouteDto::Local,
                Route::Remote => RouteDto::Remote,
            },
            version,
        })
    })
    .await
}

/// Empreinte SHA-256 du certificat présenté par `url`, à faire confirmer avant épinglage.
pub async fn tls_fingerprint(url: String) -> Result<String, CoreError> {
    run(async move { frigate_core::net::fetch_tls_fingerprint(&url).await }).await
}


pub(crate) fn core() -> Result<Arc<Core>, CoreError> {
    CORE.get().cloned().ok_or_else(|| CoreError::other("core non initialisé"))
}

/// Exécute sur le runtime du core : ses tâches (surveillance, proxy) y vivent.
async fn run<T: Send + 'static>(fut: impl Future<Output = Result<T, Error>> + Send + 'static) -> Result<T, CoreError> {
    RUNTIME
        .spawn(fut)
        .await
        .map_err(|e| CoreError::other(e.to_string()))?
        .map_err(CoreError::from)
}

pub struct CameraView {
    pub name: String,
    /// Flux go2rtc pour le live.
    pub stream: String,
    /// Objets suivis et zones : choix possibles des règles de notification.
    pub labels: Vec<String>,
    pub zones: Vec<String>,
}

/// Caméras actives et affichées au tableau de bord, dans l'ordre de l'interface Frigate.
pub async fn list_cameras(server_id: i64) -> Result<Vec<CameraView>, CoreError> {
    let core = core()?;
    run(async move { Ok(dashboard_cameras(&core.config(server_id).await?)) }).await
}

fn dashboard_cameras(config: &frigate_core::model::FrigateConfig) -> Vec<CameraView> {
    let mut cams: Vec<_> = config.cameras.iter().filter(|(_, c)| c.enabled && c.ui.dashboard).collect();
    cams.sort_by_key(|(name, c)| (c.ui.order, *name));
    cams.into_iter()
        .map(|(name, c)| CameraView {
            name: name.clone(),
            stream: c.default_stream(name).to_owned(),
            labels: c.objects.track.clone(),
            zones: c.zones.keys().cloned().collect(),
        })
        .collect()
}

pub enum SeverityDto {
    Alert,
    Detection,
}

pub struct ReviewView {
    pub id: String,
    pub camera: String,
    /// Secondes Unix.
    pub start_time: f64,
    /// Absent tant que la review est en cours.
    pub end_time: Option<f64>,
    pub alert: bool,
    pub labels: Vec<String>,
    pub zones: Vec<String>,
    /// Résumé GenAI, s'il existe.
    pub title: Option<String>,
    pub summary: Option<String>,
    /// 0 normal, 1 suspect, 2 menace.
    pub threat_level: Option<u8>,
    /// URL locale (proxy) de la miniature.
    pub thumb_url: Option<String>,
}

/// Reviews les plus récentes d'abord. `before` : `start_time` de la dernière reçue, pour la page suivante.
pub async fn list_reviews(
    server_id: i64,
    severity: SeverityDto,
    camera: Option<String>,
    before: Option<f64>,
    limit: u32,
) -> Result<Vec<ReviewView>, CoreError> {
    let core = core()?;
    run(async move {
        let mut query = vec![
            ("severity", match severity {
                SeverityDto::Alert => "alert",
                SeverityDto::Detection => "detection",
            }
            .to_owned()),
            ("limit", limit.to_string()),
        ];
        if let Some(c) = camera {
            query.push(("cameras", c));
        }
        if let Some(b) = before {
            query.push(("before", b.to_string()));
        }
        let reviews = core.reviews(server_id, &query).await?;
        Ok(reviews.into_iter().map(|r| review_view(&core, server_id, r)).collect())
    })
    .await
}

pub enum RuleSeverityDto {
    Alert,
    Detection,
    Any,
}

/// Règle de notification. Une review est notifiée si au moins une règle l'accepte.
/// `None` = tous (serveurs, caméra, objets, zones).
pub struct RuleDto {
    /// 0 = nouvelle règle.
    pub id: i64,
    pub server_id: Option<i64>,
    pub camera: Option<String>,
    pub labels: Option<Vec<String>>,
    pub zones: Option<Vec<String>>,
    pub severity: RuleSeverityDto,
    /// 0 à 1 ; 0 = pas de minimum.
    pub min_score: f64,
    /// `HH:MM` : pas de notification entre ces heures.
    pub quiet_from: Option<String>,
    pub quiet_to: Option<String>,
    /// Bit 0 = lundi … bit 6 = dimanche.
    pub days_mask: i64,
}

pub async fn list_rules() -> Result<Vec<RuleDto>, CoreError> {
    let core = core()?;
    run(async move {
        Ok(core
            .store
            .all_rules()
            .await?
            .into_iter()
            .map(|r| RuleDto {
                id: r.id,
                server_id: r.server_id,
                camera: r.camera,
                labels: r.labels,
                zones: r.zones,
                severity: match r.severity.as_str() {
                    "detection" => RuleSeverityDto::Detection,
                    "any" => RuleSeverityDto::Any,
                    _ => RuleSeverityDto::Alert,
                },
                min_score: r.min_score,
                quiet_from: r.quiet_from,
                quiet_to: r.quiet_to,
                days_mask: r.days_mask,
            })
            .collect())
    })
    .await
}

/// Enregistre une règle (validée par le core) ; renvoie son id.
pub async fn save_rule(rule: RuleDto) -> Result<i64, CoreError> {
    let core = core()?;
    // Liste vide côté interface = « tous ».
    let some = |v: Option<Vec<String>>| v.filter(|l| !l.is_empty());
    let rule = Rule {
        id: rule.id,
        server_id: rule.server_id,
        camera: rule.camera.filter(|c| !c.is_empty()),
        labels: some(rule.labels),
        zones: some(rule.zones),
        severity: match rule.severity {
            RuleSeverityDto::Alert => "alert",
            RuleSeverityDto::Detection => "detection",
            RuleSeverityDto::Any => "any",
        }
        .into(),
        min_score: rule.min_score,
        quiet_from: rule.quiet_from,
        quiet_to: rule.quiet_to,
        days_mask: rule.days_mask,
    };
    run(async move { core.store.save_rule(&rule).await }).await
}

pub async fn delete_rule(id: i64) -> Result<(), CoreError> {
    let core = core()?;
    run(async move { core.store.delete_rule(id).await }).await
}

pub enum WatchStateDto {
    Stopped,
    Connecting,
    Connected,
    AuthRequired,
    Failed,
}

pub struct WatchStatusView {
    pub server_id: i64,
    pub state: WatchStateDto,
    /// Message d'erreur si `Failed`.
    pub error: Option<String>,
    /// Secondes Unix du passage dans cet état.
    pub since: f64,
}

/// État de la connexion en direct de chaque serveur (service de notifications).
#[flutter_rust_bridge::frb(sync)]
pub fn watch_statuses() -> Result<Vec<WatchStatusView>, CoreError> {
    use frigate_core::realtime::WatchState as S;
    Ok(core()?
        .watch_statuses()
        .into_iter()
        .map(|(server_id, st)| {
            let (state, error) = match st.state {
                S::Stopped => (WatchStateDto::Stopped, None),
                S::Connecting => (WatchStateDto::Connecting, None),
                S::Connected => (WatchStateDto::Connected, None),
                S::AuthRequired => (WatchStateDto::AuthRequired, None),
                S::Failed(m) => (WatchStateDto::Failed, Some(m)),
            };
            WatchStatusView { server_id, state, error, since: st.since }
        })
        .collect())
}

/// Une review par son identifiant (lien d'une notification).
pub async fn get_review(server_id: i64, review_id: String) -> Result<ReviewView, CoreError> {
    // Le lien peut venir d'une autre app : l'id ne doit pas pouvoir changer le chemin.
    if !valid_review_id(&review_id) {
        return Err(CoreError { kind: CoreErrorKind::Invalid, message: "identifiant de review invalide".into() });
    }
    let core = core()?;
    run(async move {
        let r = core.conn(server_id)?.get_json(&format!("/api/review/{review_id}")).await?;
        Ok(review_view(&core, server_id, r))
    })
    .await
}

/// Ids Frigate : `1718000000.5-abc123`. Rien qui puisse sortir de `/api/review/`.
fn valid_review_id(id: &str) -> bool {
    !id.is_empty() && id != "." && id != ".." && id.chars().all(|c| c.is_ascii_alphanumeric() || "._-".contains(c))
}

fn review_view(core: &Core, server_id: i64, r: frigate_core::model::Review) -> ReviewView {
    let meta = r.data.metadata.clone().unwrap_or_default();
    ReviewView {
        thumb_url: r.thumb_url_path().map(|p| core.proxy.url(server_id, p)),
        labels: r.labels().into_iter().map(str::to_owned).collect(),
        alert: r.severity == Severity::Alert,
        id: r.id,
        camera: r.camera,
        start_time: r.start_time,
        end_time: r.end_time,
        zones: r.data.zones,
        title: meta.title,
        summary: meta.short_summary,
        threat_level: meta.potential_threat_level,
    }
}

/// URL locale du clip HLS d'une review, avec quelques secondes avant et après.
#[flutter_rust_bridge::frb(sync)]
pub fn review_clip_url(server_id: i64, camera: String, start_time: f64, end_time: Option<f64>) -> Result<String, CoreError> {
    Ok(core()?.proxy.url(server_id, &clip_path(&camera, start_time, end_time, unix_now())))
}

const CLIP_PADDING: f64 = 4.0;

fn clip_path(camera: &str, start: f64, end: Option<f64>, now: f64) -> String {
    // Review en cours : jusqu'à maintenant.
    let end = end.unwrap_or(now) + CLIP_PADDING;
    let start = start - CLIP_PADDING;
    format!("/vod/{camera}/start/{start:.0}/end/{end:.0}/master.m3u8")
}

fn unix_now() -> f64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64())
}

#[cfg(test)]
mod tests {
    #[test]
    fn review_id_validation() {
        assert!(super::valid_review_id("1718000000.5-xyz"));
        for bad in ["", ".", "..", "../config", "a/b", "a?b=1", "a%2f", "é"] {
            assert!(!super::valid_review_id(bad), "{bad}");
        }
    }

    #[test]
    fn clip_path_pads_and_handles_ongoing() {
        assert_eq!(super::clip_path("cour", 1000.4, Some(1010.0), 5000.0), "/vod/cour/start/996/end/1014/master.m3u8");
        assert_eq!(super::clip_path("cour", 1000.0, None, 1030.0), "/vod/cour/start/996/end/1034/master.m3u8");
    }

    #[test]
    fn dashboard_cameras_filters_and_orders() {
        let config = serde_json::from_value(serde_json::json!({"cameras": {
            "a_cour": {"ui": {"order": 2}},
            "b_porte": {"ui": {"order": 1}, "live": {"streams": {"HD": "porte_hd", "Basse": "porte_sd"}}},
            "c_off": {"enabled": false},
            "d_cachee": {"ui": {"dashboard": false}},
            "e_garage": {"ui": {"order": 1}},
        }}))
        .unwrap();
        let got: Vec<_> = super::dashboard_cameras(&config).into_iter().map(|c| (c.name, c.stream)).collect();
        let want = [("b_porte", "porte_hd"), ("e_garage", "e_garage"), ("a_cour", "a_cour")];
        assert_eq!(got, want.map(|(a, b)| (a.to_owned(), b.to_owned())));
    }
}

/// URL locale (proxy authentifié) de la dernière image d'une caméra.
#[flutter_rust_bridge::frb(sync)]
pub fn snapshot_url(server_id: i64, camera: String, height: u32) -> Result<String, CoreError> {
    Ok(core()?.proxy.url(server_id, &format!("/api/{camera}/latest.webp?height={height}")))
}

/// URL locale du flux live MP4 de secours (lu par ExoPlayer).
#[flutter_rust_bridge::frb(sync)]
pub fn live_mp4_url(server_id: i64, stream: String) -> Result<String, CoreError> {
    Ok(core()?.live_mp4_url(server_id, &stream))
}

/// Échange WebRTC go2rtc : offre SDP du téléphone → réponse SDP.
pub async fn webrtc_answer(server_id: i64, stream: String, offer_sdp: String) -> Result<String, CoreError> {
    let core = core()?;
    run(async move { core.webrtc_answer(server_id, &stream, &offer_sdp).await }).await
}
