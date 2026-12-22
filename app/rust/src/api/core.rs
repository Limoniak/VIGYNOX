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

/// Dossier privé de la base (hors des sauvegardes), connu dès l'ouverture du core.
static DIR: std::sync::OnceLock<std::path::PathBuf> = std::sync::OnceLock::new();

pub(crate) fn private_dir() -> Result<&'static std::path::Path, CoreError> {
    DIR.get().map(|d| d.as_path()).ok_or_else(|| CoreError::other("application non démarrée"))
}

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
    pub(crate) fn other(message: impl Into<String>) -> Self {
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
        let message = match e {
            Error::UnknownServer => "identifiants illisibles : ouvrez ce serveur dans Réglages et ressaisissez-les".to_owned(),
            Error::Http(403) => "action refusée : réservée aux administrateurs Frigate".to_owned(),
            e => e.to_string(),
        };
        Self { kind, message }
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
    /// Ce qui est enregistré, sans jamais renvoyer les valeurs secrètes.
    pub has_password: bool,
    pub header_names: Vec<String>,
    pub has_client_identity: bool,
}

#[derive(Debug, Clone)]
pub struct HeaderEntry {
    pub name: String,
    /// `None` : garder la valeur enregistrée pour ce nom.
    pub value: Option<String>,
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
    /// `None` ou vide : garder le mot de passe enregistré.
    pub password: Option<String>,
    /// Liste complète voulue des en-têtes distants.
    pub remote_headers: Vec<HeaderEntry>,
    /// `None` : garder ; `Some("")` : retirer ; sinon certificat + clé en PEM.
    pub client_identity_pem: Option<String>,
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
    if let Some(dir) = std::path::Path::new(&db_path).parent() {
        DIR.get_or_init(|| dir.to_owned());
    }
    run(async move {
        CORE.get_or_try_init(|| Core::open(std::path::Path::new(&db_path), &data_key))
            .await
            .cloned()
    })
    .await
}

pub async fn list_servers() -> Result<Vec<ServerView>, CoreError> {
    let core = core()?;
    run(async move {
        let mut out = Vec::new();
        for s in core.servers().await? {
            // Secrets illisibles : le serveur est inactif, on l'affiche quand même.
            let sec = core.secrets(s.id).await.unwrap_or_default();
            out.push(ServerView {
                active: core.conn(s.id).is_ok(),
                has_password: sec.password.is_some(),
                header_names: sec.remote_headers.into_iter().map(|(n, _)| n).collect(),
                has_client_identity: sec.client_identity_pem.is_some(),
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
            });
        }
        Ok(out)
    })
    .await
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
    run(async move {
        let (old_remote, old) = if settings.id == 0 {
            (None, ServerSecrets::default())
        } else {
            let prev = core.servers().await?.into_iter().find(|s| s.id == settings.id);
            // Secrets illisibles (clé du téléphone perdue) : les ressaisir suffit, sans supprimer le serveur.
            let old = match core.secrets(settings.id).await {
                Err(Error::Config(_)) => ServerSecrets::default(),
                other => other?,
            };
            (prev.and_then(|s| s.remote_url), old)
        };
        let secrets = merge_secrets(
            old,
            old_remote != settings.remote_url,
            input.password,
            input.remote_headers,
            input.client_identity_pem,
        )?;
        core.save_server(&settings, Some(secrets)).await
    })
    .await
}

/// Applique la saisie aux secrets enregistrés : ce qui n'est pas ressaisi est gardé.
/// Si l'adresse distante change, rien de ce qui part vers elle n'est gardé sans être ressaisi.
fn merge_secrets(
    mut old: ServerSecrets,
    remote_changed: bool,
    password: Option<String>,
    headers: Vec<HeaderEntry>,
    identity_pem: Option<String>,
) -> Result<ServerSecrets, Error> {
    if let Some(p) = password.filter(|p| !p.is_empty()) {
        old.password = Some(p);
    }
    let mut kept = Vec::with_capacity(headers.len());
    for h in headers {
        let name = h.name.trim().to_owned();
        if name.is_empty() {
            continue;
        }
        let value = match h.value {
            Some(v) => v,
            None if remote_changed => {
                return Err(Error::Config(format!("adresse distante modifiée : ressaisissez la valeur de {name}")));
            }
            None => old
                .remote_headers
                .iter()
                .find(|(n, _)| n.eq_ignore_ascii_case(&name))
                .map(|(_, v)| v.clone())
                .ok_or_else(|| Error::Config(format!("valeur manquante pour {name}")))?,
        };
        kept.push((name, value));
    }
    old.remote_headers = kept;
    if let Some(pem) = identity_pem {
        old.client_identity_pem = Some(pem.trim().to_owned()).filter(|p| !p.is_empty());
    }
    if remote_changed {
        old.sso_cookies = None; // cookies de l'ancienne adresse
    }
    Ok(old)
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

/// Empreinte à faire accepter avant d'enregistrer, si le certificat local n'est pas reconnu (voir le core).
pub async fn untrusted_fingerprint(url: String, pin: Option<String>) -> Result<Option<String>, CoreError> {
    run(async move { frigate_core::net::untrusted_fingerprint(&url, pin.as_deref()).await }).await
}

pub(crate) fn core() -> Result<Arc<Core>, CoreError> {
    CORE.get().cloned().ok_or_else(|| CoreError::other("core non initialisé"))
}

/// Exécute sur le runtime du core : ses tâches (surveillance, proxy) y vivent.
pub(crate) async fn run<T: Send + 'static>(fut: impl Future<Output = Result<T, Error>> + Send + 'static) -> Result<T, CoreError> {
    RUNTIME
        .spawn(fut)
        .await
        .map_err(|e| CoreError::other(e.to_string()))?
        .map_err(CoreError::from)
}

pub struct CameraView {
    pub name: String,
    /// Nom à afficher : `friendly_name` de Frigate s'il est renseigné, sinon le nom.
    pub label: String,
    /// Flux go2rtc pour le live.
    pub stream: String,
    /// Objets suivis et zones : choix possibles des règles de notification.
    pub labels: Vec<String>,
    pub zones: Vec<String>,
    /// Flux proposés par Frigate (`live.streams`), le premier par défaut ; vide s'il n'y en a pas.
    pub streams: Vec<LiveStream>,
}

pub struct LiveStream {
    /// Libellé choisi dans Frigate (« Principal », « Secondaire »…).
    pub label: String,
    /// Flux go2rtc.
    pub stream: String,
}

/// Caméras actives et affichées au tableau de bord, dans l'ordre de l'interface Frigate.
pub async fn list_cameras(server_id: i64) -> Result<Vec<CameraView>, CoreError> {
    let core = core()?;
    run(async move {
        let cams = dashboard_cameras(&core.config(server_id).await?);
        // Noms d'affichage gardés pour les notifications, qui partent sans l'interface.
        let labels = cams.iter().map(|c| (c.name.clone(), c.label.clone())).collect();
        core.store.set_camera_labels(server_id, &labels).await?;
        Ok(cams)
    })
    .await
}

pub(crate) fn dashboard_cameras(config: &frigate_core::model::FrigateConfig) -> Vec<CameraView> {
    let mut cams: Vec<_> = config.cameras.iter().filter(|(_, c)| c.enabled && c.ui.dashboard).collect();
    cams.sort_by_key(|(name, c)| (c.ui.order, *name));
    cams.into_iter()
        .map(|(name, c)| CameraView {
            name: name.clone(),
            label: c
                .friendly_name
                .as_deref()
                .map(str::trim)
                .filter(|f| !f.is_empty())
                .unwrap_or(name)
                .to_owned(),
            stream: c.default_stream(name).to_owned(),
            labels: c.objects.track.clone(),
            zones: c.zones.keys().cloned().collect(),
            streams: c
                .live
                .streams
                .iter()
                .filter_map(|(label, s)| Some(LiveStream { label: label.clone(), stream: s.as_str()?.to_owned() }))
                .collect(),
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
    /// Objets suivis de la review (voir `review_events`).
    pub detections: Vec<String>,
    pub reviewed: bool,
    /// Résumé GenAI, s'il existe.
    pub title: Option<String>,
    pub summary: Option<String>,
    pub scene: Option<String>,
    /// 0 normal, 1 suspect, 2 menace.
    pub threat_level: Option<u8>,
    /// URL locale (proxy) de la miniature.
    pub thumb_url: Option<String>,
}

/// Reviews les plus récentes d'abord. `before` : `start_time` de la dernière reçue, pour la page suivante.
/// `after` : début de la période (filtre de date) ; `unreviewed` : seulement les non vues.
#[allow(clippy::too_many_arguments)]
pub async fn list_reviews(
    server_id: i64,
    severity: SeverityDto,
    camera: Option<String>,
    label: Option<String>,
    zone: Option<String>,
    unreviewed: bool,
    after: Option<f64>,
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
        for (key, value) in [("cameras", camera), ("labels", label), ("zones", zone)] {
            if let Some(v) = value {
                query.push((key, v));
            }
        }
        if unreviewed {
            query.push(("reviewed", "0".to_owned()));
        }
        if let Some(a) = after {
            query.push(("after", a.to_string()));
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
    /// Désactivée : gardée mais ignorée.
    pub enabled: bool,
    pub name: Option<String>,
    pub style: RuleStyleDto,
    pub image: RuleImageDto,
    /// Minutes entre deux alertes d'une même caméra ; 0 = pas de limite.
    pub cooldown_min: i64,
    /// Présence minimale de l'objet, en secondes ; 0 = alerte immédiate.
    pub confirm_secs: i64,
    /// Pas d'alerte si toutes les personnes sont reconnues.
    pub skip_known: bool,
    /// Bit 0 maison, 1 absent, 2 nuit.
    pub modes: i64,
}

/// Image de l'alerte.
pub enum RuleImageDto {
    /// Cadrage de Frigate autour de l'action.
    Scene,
    /// Gros plan de l'objet.
    Zoom,
    Full,
    /// Image entière, objet encadré.
    Boxed,
    Hidden,
}

/// Façon dont Android présente l'alerte.
pub enum RuleStyleDto {
    /// Sonne même en « Ne pas déranger ».
    Urgent,
    Normal,
    /// Ni son ni bandeau.
    Silent,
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
                enabled: r.enabled,
                name: r.name,
                style: match r.style.as_str() {
                    "urgent" => RuleStyleDto::Urgent,
                    "silent" => RuleStyleDto::Silent,
                    _ => RuleStyleDto::Normal,
                },
                image: match r.image.as_str() {
                    "zoom" => RuleImageDto::Zoom,
                    "full" => RuleImageDto::Full,
                    "boxed" => RuleImageDto::Boxed,
                    "none" => RuleImageDto::Hidden,
                    _ => RuleImageDto::Scene,
                },
                cooldown_min: r.cooldown_min,
                confirm_secs: r.confirm_secs,
                skip_known: r.skip_known,
                modes: r.modes,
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
        enabled: rule.enabled,
        name: rule.name.map(|n| n.trim().chars().take(60).collect::<String>()).filter(|n| !n.is_empty()),
        style: match rule.style {
            RuleStyleDto::Urgent => "urgent",
            RuleStyleDto::Normal => "normal",
            RuleStyleDto::Silent => "silent",
        }
        .into(),
        image: match rule.image {
            RuleImageDto::Scene => "scene",
            RuleImageDto::Zoom => "zoom",
            RuleImageDto::Full => "full",
            RuleImageDto::Boxed => "boxed",
            RuleImageDto::Hidden => "none",
        }
        .into(),
        cooldown_min: rule.cooldown_min,
        confirm_secs: rule.confirm_secs,
        skip_known: rule.skip_known,
        modes: rule.modes,
    };
    run(async move { core.store.save_rule(&rule).await }).await
}

pub async fn delete_rule(id: i64) -> Result<(), CoreError> {
    let core = core()?;
    run(async move { core.store.delete_rule(id).await }).await
}

/// Silence local d'une caméra : ses alertes ne sont plus notifiées jusqu'à `until`.
pub struct SilenceView {
    pub server_id: i64,
    pub camera: String,
    /// Secondes Unix.
    pub until: f64,
}

pub async fn list_silences() -> Result<Vec<SilenceView>, CoreError> {
    let core = core()?;
    run(async move {
        Ok(core.snoozes().await?.into_iter().map(|(server_id, camera, until)| SilenceView { server_id, camera, until }).collect())
    })
    .await
}

/// Plus de notification pour cette caméra pendant `minutes` (1 min à 7 jours).
pub async fn silence_camera(server_id: i64, camera: String, minutes: u32) -> Result<(), CoreError> {
    if !frigate_core::control::valid_camera(&camera) || !(1..=7 * 24 * 60).contains(&minutes) {
        return Err(Error::Config("silence invalide".into()).into());
    }
    let core = core()?;
    run(async move { core.snooze(server_id, &camera, minutes).await }).await
}

pub async fn cancel_silence(server_id: i64, camera: String) -> Result<(), CoreError> {
    let core = core()?;
    run(async move { core.unsnooze(server_id, &camera).await }).await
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

pub struct CameraHealth {
    pub name: String,
    pub online: bool,
    /// Désactivée dans Frigate : sans image, mais pas en panne.
    pub disabled: bool,
    pub camera_fps: f64,
    pub detection_fps: f64,
    /// Images sautées par la détection, par seconde (détecteur saturé).
    pub skipped_fps: f64,
}

pub struct DetectorHealth {
    pub name: String,
    /// Millisecondes par inférence.
    pub inference_ms: f64,
}

pub struct StorageHealth {
    pub path: String,
    /// Mio.
    pub used_mb: f64,
    pub total_mb: f64,
}

pub struct HealthView {
    pub version: String,
    /// Renseignée seulement si une version plus récente existe.
    pub update_available: Option<String>,
    pub uptime_secs: u64,
    pub retention_unmet: bool,
    pub cameras: Vec<CameraHealth>,
    pub detectors: Vec<DetectorHealth>,
    pub storage: Vec<StorageHealth>,
}

/// Historique récent des stats de Frigate (80 points, environ 20 min), pour les courbes de Santé.
pub struct StatsHistory {
    /// Secondes Unix de chaque point.
    pub times: Vec<f64>,
    /// % du système entier.
    pub cpu: Vec<f64>,
    pub mem: Vec<f64>,
    pub detectors: Vec<DetectorHistory>,
}

pub struct DetectorHistory {
    pub name: String,
    /// Millisecondes par inférence.
    pub inference_ms: Vec<f64>,
}

/// Réservé aux administrateurs Frigate.
pub async fn stats_history(server_id: i64) -> Result<StatsHistory, CoreError> {
    let core = core()?;
    run(async move {
        let keys = "cpu_usages.cpu,cpu_usages.mem,detectors.inference_speed,service.last_updated";
        let points: Vec<serde_json::Value> = core.conn(server_id)?.get_json(&format!("/api/stats/history?keys={keys}")).await?;
        Ok(history_view(&points))
    })
    .await
}

fn history_view(points: &[serde_json::Value]) -> StatsHistory {
    // Frigate publie les pourcentages en texte (« 12.5 »).
    let num = |v: &serde_json::Value| v.as_f64().or_else(|| v.as_str()?.parse().ok()).unwrap_or(0.0);
    let mut names: Vec<String> = points
        .iter()
        .filter_map(|p| p["detectors"].as_object())
        .flat_map(|d| d.keys().cloned())
        .collect();
    names.sort();
    names.dedup();
    StatsHistory {
        times: points.iter().map(|p| num(&p["service"]["last_updated"])).collect(),
        cpu: points.iter().map(|p| num(&p["cpu_usages"]["frigate.full_system"]["cpu"])).collect(),
        mem: points.iter().map(|p| num(&p["cpu_usages"]["frigate.full_system"]["mem"])).collect(),
        detectors: names
            .into_iter()
            .map(|name| DetectorHistory {
                inference_ms: points.iter().map(|p| num(&p["detectors"][&name]["inference_speed"])).collect(),
                name,
            })
            .collect(),
    }
}

pub struct CameraStorage {
    pub name: String,
    /// Mio d'enregistrements.
    pub used_mb: f64,
    /// Part du disque des enregistrements.
    pub percent: f64,
    /// Mio par heure.
    pub bandwidth_mb_h: f64,
}

/// Place prise par chaque caméra (`/api/recordings/storage`, administrateurs), la plus gourmande d'abord.
pub async fn camera_storage(server_id: i64) -> Result<Vec<CameraStorage>, CoreError> {
    let core = core()?;
    run(async move {
        let v: serde_json::Value = core.conn(server_id)?.get_json("/api/recordings/storage").await?;
        Ok(camera_storage_view(&v))
    })
    .await
}

fn camera_storage_view(v: &serde_json::Value) -> Vec<CameraStorage> {
    let mut out: Vec<CameraStorage> = v
        .as_object()
        .into_iter()
        .flatten()
        .map(|(name, c)| CameraStorage {
            name: name.clone(),
            used_mb: c["usage"].as_f64().unwrap_or(0.0),
            percent: c["usage_percent"].as_f64().unwrap_or(0.0),
            bandwidth_mb_h: c["bandwidth"].as_f64().unwrap_or(0.0),
        })
        .collect();
    out.sort_by(|a, b| b.used_mb.total_cmp(&a.used_mb));
    out
}

/// Alertes des dernières 24 h pas encore vues par ce compte (`/api/review/summary`).
pub async fn unreviewed_alerts(server_id: i64) -> Result<u32, CoreError> {
    let core = core()?;
    run(async move {
        let v: serde_json::Value = core.conn(server_id)?.get_json("/api/review/summary").await?;
        Ok(unreviewed_count(&v))
    })
    .await
}

fn unreviewed_count(summary: &serde_json::Value) -> u32 {
    // SUM d'un ensemble vide : null.
    let n = |k: &str| summary["last24Hours"][k].as_u64().unwrap_or(0);
    u32::try_from(n("total_alert").saturating_sub(n("reviewed_alert"))).unwrap_or(u32::MAX)
}

/// État du serveur Frigate (`/api/stats`).
pub async fn server_health(server_id: i64) -> Result<HealthView, CoreError> {
    let core = core()?;
    run(async move {
        let (stats, config) = tokio::join!(core.stats(server_id), core.config(server_id));
        // Config illisible : toutes les caméras comptent comme activées.
        let disabled = config.map_or_else(
            |_| Vec::new(),
            |c| c.cameras.into_iter().filter(|(_, c)| !c.enabled).map(|(n, _)| n).collect(),
        );
        Ok(health_view(stats?, &disabled))
    })
    .await
}

fn health_view(st: frigate_core::model::Stats, disabled: &[String]) -> HealthView {
    let svc = st.service;
    // Frigate s'annonce « 0.19.0-<build> » mais publie « 0.19.0 » : on compare sans le suffixe.
    let running = svc.version.split('-').next().unwrap_or_default();
    let update_available = svc
        .latest_version
        .filter(|v| !v.is_empty() && v != "disabled" && v != "unknown" && v != running);
    HealthView {
        update_available,
        uptime_secs: svc.uptime,
        retention_unmet: svc.retention_unmet,
        cameras: st
            .cameras
            .into_iter()
            .map(|(name, c)| CameraHealth {
                online: c.online(),
                disabled: disabled.contains(&name),
                camera_fps: c.camera_fps,
                detection_fps: c.detection_fps,
                skipped_fps: c.skipped_fps,
                name,
            })
            .collect(),
        detectors: st
            .detectors
            .into_iter()
            .map(|(name, d)| DetectorHealth { name, inference_ms: d.inference_speed })
            .collect(),
        // Seuls les disques mesurés (Frigate renvoie {} pour un dossier absent).
        storage: svc
            .storage
            .into_iter()
            .filter_map(|(path, s)| match (s.used, s.total) {
                (Some(used_mb), Some(total_mb)) if total_mb > 0.0 => Some(StorageHealth { path, used_mb, total_mb }),
                _ => None,
            })
            .collect(),
        version: svc.version,
    }
}

/// Cookies de session capturés dans la WebView SSO (format `a=b; c=d`), stockés chiffrés.
pub async fn set_sso_cookies(server_id: i64, cookies: String) -> Result<(), CoreError> {
    if cookies.trim().is_empty() {
        return Err(CoreError { kind: CoreErrorKind::AuthRequired, message: "aucune session reçue".into() });
    }
    let core = core()?;
    run(async move {
        // Session vérifiée avant d'être gardée : un cookie posé avant la connexion ne suffit pas.
        core.conn(server_id)?.verify_sso(&cookies).await?;
        core.set_sso_cookies(server_id, &cookies).await
    })
    .await
}

/// Une review par son identifiant (lien d'une notification).
pub async fn get_review(server_id: i64, review_id: String) -> Result<ReviewView, CoreError> {
    // Le lien peut venir d'une autre app : l'id ne doit pas pouvoir changer le chemin.
    if !valid_review_id(&review_id) {
        return Err(CoreError { kind: CoreErrorKind::Invalid, message: "identifiant de review invalide".into() });
    }
    let core = core()?;
    run(async move {
        let mut r: frigate_core::model::Review = core.conn(server_id)?.get_json(&format!("/api/review/{review_id}")).await?;
        // Frigate 0.18+ : l'état « vu » est propre à chaque compte et seule la liste le renvoie.
        let around = [
            ("cameras", r.camera.clone()),
            ("after", r.start_time.to_string()),
            ("before", (r.start_time + 0.001).to_string()),
            ("limit", "50".to_owned()),
        ];
        if let Ok(list) = core.reviews(server_id, &around).await
            && let Some(same) = list.into_iter().find(|x| x.id == r.id)
        {
            r.has_been_reviewed = same.has_been_reviewed;
        }
        Ok(review_view(&core, server_id, r))
    })
    .await
}

/// Ids Frigate : `1718000000.5-abc123`. Rien qui puisse sortir de `/api/review/`.
pub(crate) fn valid_review_id(id: &str) -> bool {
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
        detections: r.data.detections,
        reviewed: r.has_been_reviewed,
        title: meta.title,
        summary: meta.short_summary,
        scene: meta.scene,
        threat_level: meta.potential_threat_level,
    }
}

/// URL locale du clip HLS d'une review, avec quelques secondes avant et après.
#[flutter_rust_bridge::frb(sync)]
pub fn review_clip_url(server_id: i64, camera: String, start_time: f64, end_time: Option<f64>) -> Result<String, CoreError> {
    Ok(core()?.proxy.url(server_id, &clip_path(&camera, start_time, end_time, unix_now())))
}

/// URL locale d'un fichier à télécharger : `snapshot` (JPEG) ou `clip` (MP4) d'un objet suivi,
/// `review` (MP4) d'une review, `latest` (JPEG pleine définition) d'une caméra (`id` = son nom).
#[flutter_rust_bridge::frb(sync)]
pub fn media_file_url(server_id: i64, kind: String, id: String) -> Result<String, CoreError> {
    if !frigate_core::control::valid_id(&id) {
        return Err(Error::Config("identifiant invalide".into()).into());
    }
    let path = match kind.as_str() {
        "snapshot" => format!("/api/events/{id}/snapshot.jpg"),
        "clip" => format!("/api/events/{id}/clip.mp4"),
        "review" => format!("/api/review/{id}/clip.mp4"),
        "latest" => format!("/api/{id}/latest.jpg"),
        _ => return Err(Error::Config("média inconnu".into()).into()),
    };
    Ok(core()?.proxy.url(server_id, &path))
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
    use frigate_core::net::ServerSecrets;

    fn secrets_with(password: &str, headers: &[(&str, &str)]) -> ServerSecrets {
        ServerSecrets {
            password: Some(password.into()),
            remote_headers: headers.iter().map(|(n, v)| (n.to_string(), v.to_string())).collect(),
            client_identity_pem: Some("PEM".into()),
            sso_cookies: Some("p_session=1".into()),
        }
    }

    fn keep(name: &str) -> super::HeaderEntry {
        super::HeaderEntry { name: name.into(), value: None }
    }

    #[test]
    fn changing_password_keeps_headers_and_identity() {
        let old = secrets_with("ancien", &[("P-Access-Token-Id", "id"), ("P-Access-Token", "jeton")]);
        let new = super::merge_secrets(old, false, Some("nouveau".into()), vec![keep("P-Access-Token-Id"), keep("P-Access-Token")], None).unwrap();
        assert_eq!(new.password.as_deref(), Some("nouveau"));
        assert_eq!(new.remote_headers, vec![("P-Access-Token-Id".into(), "id".into()), ("P-Access-Token".into(), "jeton".into())]);
        assert_eq!(new.client_identity_pem.as_deref(), Some("PEM"));
        assert_eq!(new.sso_cookies.as_deref(), Some("p_session=1"));
    }

    #[test]
    fn empty_password_keeps_it_and_headers_can_be_replaced_or_removed() {
        let old = secrets_with("mdp", &[("A", "1"), ("B", "2")]);
        let new = super::merge_secrets(
            old,
            false,
            Some(String::new()),
            vec![super::HeaderEntry { name: "A".into(), value: Some("9".into()) }],
            Some(String::new()),
        )
        .unwrap();
        assert_eq!(new.password.as_deref(), Some("mdp"));
        assert_eq!(new.remote_headers, vec![("A".into(), "9".into())], "B retiré, A remplacé");
        assert_eq!(new.client_identity_pem, None, "certificat retiré");
    }

    #[test]
    fn new_remote_address_never_inherits_token_or_cookies() {
        let old = secrets_with("mdp", &[("P-Access-Token", "jeton")]);
        assert!(super::merge_secrets(old.clone(), true, None, vec![keep("P-Access-Token")], None).is_err());
        let new = super::merge_secrets(old, true, None, vec![], None).unwrap();
        assert!(new.remote_headers.is_empty());
        assert_eq!(new.sso_cookies, None);
    }

    #[test]
    fn camera_storage_biggest_first() {
        let v = serde_json::json!({
            "cour": {"usage": 100.0, "bandwidth": 12.5, "usage_percent": 10.0},
            "porte": {"usage": 400.0, "bandwidth": 50.0, "usage_percent": 40.0},
            "garage": {"usage": 0, "bandwidth": 0}
        });
        let got = super::camera_storage_view(&v);
        let names: Vec<_> = got.iter().map(|c| c.name.as_str()).collect();
        assert_eq!(names, ["porte", "cour", "garage"]);
        assert_eq!(got[0].bandwidth_mb_h, 50.0);
        assert_eq!(got[2].percent, 0.0);
    }

    #[test]
    fn unreviewed_count_handles_nulls() {
        let v = serde_json::json!({"last24Hours": {"total_alert": 5, "reviewed_alert": 2, "total_detection": 9}});
        assert_eq!(super::unreviewed_count(&v), 3);
        let empty = serde_json::json!({"last24Hours": {"total_alert": null, "reviewed_alert": null}});
        assert_eq!(super::unreviewed_count(&empty), 0);
        assert_eq!(super::unreviewed_count(&serde_json::json!({})), 0);
    }

    #[test]
    fn health_view_filters_unknown_storage_and_same_version() {
        let stats = serde_json::from_value(serde_json::json!({
            "cameras": {"porte": {"camera_fps": 5.0, "detection_fps": 1.2}, "cour": {"camera_fps": 0.0}},
            "detectors": {"coral": {"inference_speed": 8.5}},
            "service": {
                "version": "0.19.0-abc", "latest_version": "0.19.0", "uptime": 3600, "retention_unmet": true,
                "storage": {"/media/frigate/recordings": {"total": 1000.0, "used": 250.0, "free": 750.0},
                            "/tmp/cache": {}}
            }
        }))
        .unwrap();
        let h = super::health_view(stats, &["cour".to_owned()]);
        assert_eq!(h.update_available, None, "même version");
        assert!(h.retention_unmet);
        assert_eq!(h.storage.len(), 1);
        assert_eq!(h.storage[0].path, "/media/frigate/recordings");
        assert_eq!(h.cameras.iter().filter(|c| c.online).count(), 1);
        assert_eq!(h.cameras.iter().filter(|c| c.disabled).map(|c| c.name.as_str()).collect::<Vec<_>>(), ["cour"]);
        assert_eq!(h.detectors[0].inference_ms, 8.5);

        let newer = serde_json::from_value(serde_json::json!({"service": {"version": "0.18.1", "latest_version": "0.19.0"}})).unwrap();
        assert_eq!(super::health_view(newer, &[]).update_available.as_deref(), Some("0.19.0"));
    }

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
    fn stats_history_reads_text_percentages_and_detectors() {
        let points = [
            serde_json::json!({ "cpu_usages": { "frigate.full_system": { "cpu": "12.5", "mem": "40" } },
                                "detectors": { "coral": { "inference_speed": 8.2 } }, "service": { "last_updated": 100 } }),
            serde_json::json!({ "cpu_usages": {}, "detectors": { "coral": { "inference_speed": 9.0 }, "ov": { "inference_speed": 20.0 } },
                                "service": { "last_updated": 115 } }),
        ];
        let h = super::history_view(&points);
        assert_eq!(h.times, [100.0, 115.0]);
        assert_eq!(h.cpu, [12.5, 0.0]);
        assert_eq!(h.mem, [40.0, 0.0]);
        assert_eq!(h.detectors.iter().map(|d| d.name.as_str()).collect::<Vec<_>>(), ["coral", "ov"]);
        assert_eq!(h.detectors[1].inference_ms, [0.0, 20.0]);
    }

    #[test]
    fn dashboard_cameras_filters_and_orders() {
        let config = serde_json::from_value(serde_json::json!({"cameras": {
            "a_cour": {"ui": {"order": 2}, "friendly_name": "  "},
            "b_porte": {"ui": {"order": 1}, "friendly_name": "Porte d'entrée", "live": {"streams": {"HD": "porte_hd", "Basse": "porte_sd"}}},
            "c_off": {"enabled": false},
            "d_cachee": {"ui": {"dashboard": false}},
            "e_garage": {"ui": {"order": 1}},
        }}))
        .unwrap();
        let got: Vec<_> = super::dashboard_cameras(&config).into_iter().map(|c| (c.name, c.stream)).collect();
        let porte = super::dashboard_cameras(&config).remove(0);
        let streams: Vec<_> = porte.streams.iter().map(|s| (s.label.as_str(), s.stream.as_str())).collect();
        assert_eq!(streams, [("HD", "porte_hd"), ("Basse", "porte_sd")]);
        let labels: Vec<_> = super::dashboard_cameras(&config).into_iter().map(|c| c.label).collect();
        assert_eq!(labels, ["Porte d'entrée", "e_garage", "a_cour"], "nom d'affichage, sinon le nom (vide ignoré)");
        let want = [("b_porte", "porte_hd"), ("e_garage", "e_garage"), ("a_cour", "a_cour")];
        assert_eq!(got, want.map(|(a, b)| (a.to_owned(), b.to_owned())));
    }
}

/// URL locale (proxy authentifié) de la dernière image d'une caméra.
#[flutter_rust_bridge::frb(sync)]
pub fn snapshot_url(server_id: i64, camera: String, height: u32) -> Result<String, CoreError> {
    if !frigate_core::control::valid_camera(&camera) {
        return Err(Error::Config("nom de caméra invalide".into()).into());
    }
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
