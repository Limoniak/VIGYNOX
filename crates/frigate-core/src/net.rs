//! Client HTTP par serveur Frigate : bascule local/distant, authentification Frigate,
//! en-têtes Pangolin, mTLS, cookies SSO, détection d'une page de connexion SSO.
//!
//! Règles de sécurité appliquées ici :
//! - l'URL distante est obligatoirement en HTTPS ;
//! - les deux URL sont en HTTPS : en HTTP, n'importe quel appareil à la même adresse sur un
//!   autre réseau (Wi-Fi d'hôtel…) serait pris pour Frigate, et un mot de passe passerait en clair ;
//! - les en-têtes personnalisés et l'auth Basic ne partent que vers l'URL distante ;
//! - aucune redirection n'est suivie : un jeton ne peut pas être renvoyé vers un autre hôte ;
//! - les chemins demandés ne peuvent pas sortir de l'hôte ni du préfixe configurés.

use crate::realtime::{WatchState, WatchStatus};
use crate::tls::{self, Pin};
use crate::Error;
use base64::Engine;
use reqwest::cookie::Jar;
use reqwest::header::{HeaderMap, HeaderName, HeaderValue, AUTHORIZATION, CONTENT_TYPE};
use reqwest::{Client, Method, RequestBuilder, Response, StatusCode};
use reqwest_websocket::{Upgrade, WebSocket};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use url::Url;

const LOCAL_PROBE_TIMEOUT: Duration = Duration::from_millis(1500);
const REMOTE_PROBE_TIMEOUT: Duration = Duration::from_secs(8);
const LOGIN_TIMEOUT: Duration = Duration::from_secs(10);
/// En-têtes qu'un utilisateur ne peut pas surcharger.
const RESERVED_HEADERS: &[&str] = &[
    "host", "cookie", "content-length", "transfer-encoding", "connection", "upgrade", "origin",
];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Route {
    Local,
    Remote,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AuthKind {
    None,
    /// Compte Frigate (port 8971) : login, puis cookie JWT renouvelé par Frigate.
    Frigate,
    /// Basic devant un reverse proxy : envoyé uniquement vers l'URL distante.
    Basic,
}

/// Réglages non secrets d'un serveur (stockés en SQLite).
#[derive(Debug, Clone)]
pub struct ServerSettings {
    pub id: i64,
    pub name: String,
    pub local_url: Option<String>,
    pub remote_url: Option<String>,
    pub auth_kind: AuthKind,
    pub username: Option<String>,
    /// Empreinte SHA-256 (hex) du certificat local, pour le certificat auto-signé de Frigate.
    /// L'URL distante n'a pas d'épingle : autorités publiques uniquement (voir tls.rs).
    pub local_tls_pin: Option<String>,
}

/// Secrets d'un serveur. Stockés uniquement chiffrés (voir `vault.rs`).
#[derive(Clone, Default, serde::Serialize, serde::Deserialize)]
pub struct ServerSecrets {
    pub password: Option<String>,
    /// En-têtes ajoutés aux requêtes distantes (jeton d'accès Pangolin, Cloudflare Access…).
    pub remote_headers: Vec<(String, String)>,
    /// Certificat client + clé privée en PEM (mTLS).
    pub client_identity_pem: Option<String>,
    /// Cookies capturés après la connexion SSO, au format `a=b; c=d`.
    pub sso_cookies: Option<String>,
}

impl std::fmt::Debug for ServerSecrets {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("ServerSecrets { <masqué> }")
    }
}

struct Endpoint {
    base: Url,
    http: Client,
}

pub struct ServerConn {
    pub id: i64,
    pub name: String,
    local: Option<Endpoint>,
    remote: Option<Endpoint>,
    login: Option<(String, String)>,
    jar: Arc<Jar>,
    route: Mutex<Option<Route>>,
    login_lock: tokio::sync::Mutex<()>,
    /// Incrémenté à chaque login réussi : une requête refusée avant un login fait
    /// entre-temps réessaie sans se reconnecter.
    login_gen: AtomicU64,
    watch_status: Mutex<WatchStatus>,
    /// Dernière lecture espacée terminée (`Pace::tick`).
    pub(crate) polled: tokio::sync::watch::Sender<u64>,
    /// Connexion WebSocket des commandes (voir `control.rs`), ouverte à l'usage, et numéro du dernier envoi.
    pub(crate) control: Arc<tokio::sync::Mutex<(Option<WebSocket>, u64)>>,
}

impl ServerConn {
    pub fn watch_status(&self) -> WatchStatus {
        self.watch_status.lock().unwrap().clone()
    }

    /// Garde l'heure d'entrée si l'état ne change pas (erreur répétée, par exemple).
    pub(crate) fn set_watch_state(&self, state: WatchState) {
        let mut st = self.watch_status.lock().unwrap();
        if st.state != state {
            *st = WatchStatus { state, since: crate::realtime::now_ts() };
        }
    }

    pub fn new(settings: &ServerSettings, secrets: &ServerSecrets) -> Result<Self, Error> {
        validate(settings, secrets)?;
        Self::build(settings, secrets)
    }

    /// Construction sans les contrôles de schéma (tests contre un serveur HTTP local).
    pub(crate) fn build(s: &ServerSettings, sec: &ServerSecrets) -> Result<Self, Error> {
        let jar = Arc::new(Jar::default());
        let identity = sec.client_identity_pem.as_deref();

        let local = match &s.local_url {
            Some(u) => {
                let pin = s.local_tls_pin.as_deref().map(tls::parse_pin).transpose()?;
                Some(endpoint(u, pin, identity, HeaderMap::new(), &jar)?)
            }
            None => None,
        };
        let remote = match &s.remote_url {
            Some(u) => Some(endpoint(u, None, identity, remote_headers(s, sec)?, &jar)?),
            None => None,
        };
        let login = match s.auth_kind {
            AuthKind::Frigate => Some((
                s.username.clone().unwrap_or_default(),
                sec.password.clone().unwrap_or_default(),
            )),
            _ => None,
        };
        let conn = Self {
            id: s.id,
            name: s.name.clone(),
            local,
            remote,
            login,
            jar,
            route: Mutex::new(None),
            login_lock: tokio::sync::Mutex::new(()),
            login_gen: AtomicU64::new(0),
            watch_status: Mutex::new(WatchStatus { state: WatchState::Stopped, since: 0.0 }),
            polled: tokio::sync::watch::channel(0).0,
            control: Arc::default(),
        };
        if let Some(c) = &sec.sso_cookies {
            conn.set_sso_cookies(c);
        }
        Ok(conn)
    }

    /// Injecte les cookies capturés par la WebView SSO, pour l'hôte distant uniquement.
    pub fn set_sso_cookies(&self, cookies: &str) {
        let Some(remote) = &self.remote else { return };
        for part in cookies.split(';').map(str::trim).filter(|p| p.contains('=')) {
            // Session Frigate de la page web : valide, elle passerait avant le compte saisi, qui ne servirait jamais.
            if self.login.is_some() && part.starts_with("frigate_token=") {
                continue;
            }
            self.jar.add_cookie_str(&format!("{part}; Secure; HttpOnly"), &remote.base);
        }
    }

    #[cfg(test)]
    pub(crate) fn cookies_for(&self, url: &str) -> String {
        use reqwest::cookie::CookieStore;
        self.jar.cookies(&url.parse().unwrap()).map_or(String::new(), |v| v.to_str().unwrap().to_owned())
    }

    /// Vérifie que des cookies SSO ouvrent bien Frigate par l'accès distant, sans les garder.
    /// `AuthRequired` : Pangolin demande toujours une connexion (session incomplète).
    pub async fn verify_sso(&self, cookies: &str) -> Result<(), Error> {
        let remote = self.remote.as_ref().ok_or(Error::AuthRequired)?;
        let cookie = HeaderValue::from_str(cookies.trim()).map_err(|_| Error::AuthRequired)?;
        // En-tête explicite : reqwest n'y ajoute pas le magasin, la session en place reste intacte.
        let resp = remote
            .http
            .get(join(&remote.base, "/api/version")?)
            .header(reqwest::header::COOKIE, cookie)
            .timeout(REMOTE_PROBE_TIMEOUT)
            .send()
            .await?;
        match classify(Route::Remote, resp) {
            // 401 de Frigate lui-même (JSON) : Pangolin a laissé passer.
            Ok(_) | Err(Error::Unauthorized { html: false }) => Ok(()),
            Err(Error::Unauthorized { html: true }) => Err(Error::AuthRequired),
            Err(e) => Err(e),
        }
    }

    /// URL distante à charger dans la WebView SSO (jamais une URL reçue du réseau).
    pub fn sso_url(&self) -> Option<&str> {
        self.remote.as_ref().map(|e| e.base.as_str())
    }

    pub fn current_route(&self) -> Option<Route> {
        *self.route.lock().unwrap()
    }

    #[cfg(test)]
    pub(crate) fn set_route(&self, r: Route) {
        *self.route.lock().unwrap() = Some(r);
    }

    /// Oublie la route : la prochaine requête refera la sonde (changement de réseau).
    pub fn forget_route(&self) {
        *self.route.lock().unwrap() = None;
    }

    /// Essaie l'URL locale (LAN/VPN), puis l'URL distante.
    pub async fn probe(&self) -> Result<Route, Error> {
        if let Some(ep) = &self.local
            && reachable(ep, Route::Local, LOCAL_PROBE_TIMEOUT).await.is_ok()
        {
            *self.route.lock().unwrap() = Some(Route::Local);
            return Ok(Route::Local);
        }
        if let Some(ep) = &self.remote {
            reachable(ep, Route::Remote, REMOTE_PROBE_TIMEOUT).await?;
            *self.route.lock().unwrap() = Some(Route::Remote);
            return Ok(Route::Remote);
        }
        Err(Error::Offline)
    }

    async fn route(&self) -> Result<Route, Error> {
        match self.current_route() {
            Some(r) => Ok(r),
            None => self.probe().await,
        }
    }

    fn endpoint(&self, route: Route) -> &Endpoint {
        match route {
            Route::Local => self.local.as_ref(),
            Route::Remote => self.remote.as_ref(),
        }
        .expect("une route n'est choisie que si son URL existe")
    }

    /// Envoie une requête sur la route active. Refait la sonde une fois si le réseau a
    /// changé, et se reconnecte à Frigate une fois si la session a expiré.
    /// `prep` est rappelée à chaque tentative pour ajouter corps, en-têtes ou délai.
    pub async fn send<F>(&self, method: Method, path: &str, prep: F) -> Result<Response, Error>
    where
        F: Fn(RequestBuilder) -> RequestBuilder,
    {
        let (mut relogged, mut reprobed) = (false, false);
        loop {
            let route = self.route().await?;
            let ep = self.endpoint(route);
            // Comme l'interface de Frigate : sans cet en-tête, nginx sert une copie de l'API vieille de 5 s au plus,
            // et un écran relu juste après une écriture (vu, renommage, groupe) montrerait l'ancien état.
            let req = prep(ep.http.request(method.clone(), join(&ep.base, path)?).header("X-Cache-Bypass", "1"));
            let gen_before = self.login_gen.load(Ordering::Acquire);
            match req.send().await {
                // Une écriture expirée a pu arriver à Frigate : la renvoyer la ferait deux fois.
                Err(e) if !reprobed && (e.is_connect() || (e.is_timeout() && method == Method::GET)) => {
                    self.forget_route();
                    reprobed = true;
                }
                Err(e) => return Err(e.into()),
                // Requête refusée par Frigate : son message (config invalide, GenAI absent…) est utile à l'écran.
                Ok(resp) if resp.status() == StatusCode::BAD_REQUEST => return Err(rejected(resp).await),
                Ok(resp) => match classify(route, resp) {
                    Err(Error::Unauthorized { .. }) if self.login.is_some() && !relogged => {
                        self.login(route, gen_before).await?;
                        relogged = true;
                    }
                    // Toujours 401 après login, ou pas de compte Frigate : page HTML côté
                    // distant = proxy SSO devant Frigate.
                    Err(Error::Unauthorized { html: true }) if route == Route::Remote => {
                        return Err(Error::AuthRequired);
                    }
                    other => return other,
                },
            }
        }
    }

    pub async fn get_json<T: serde::de::DeserializeOwned>(&self, path: &str) -> Result<T, Error> {
        let resp = self.send(Method::GET, path, |r| r.timeout(Duration::from_secs(15))).await?;
        Ok(serde_json::from_slice(&read_limited(resp, 16 << 20).await?)?)
    }

    /// Télécharge un média court (miniature) avec une taille maximale.
    pub async fn get_bytes(&self, path: &str, max: usize) -> Result<Vec<u8>, Error> {
        let resp = self.send(Method::GET, path, |r| r.timeout(Duration::from_secs(15))).await?;
        read_limited(resp, max).await
    }

    /// Vérifie que la session est valide (login Frigate ou SSO si besoin).
    pub async fn ensure_session(&self) -> Result<(), Error> {
        self.send(Method::GET, "/api/version", |r| r.timeout(Duration::from_secs(10)))
            .await
            .map(drop)
    }

    /// Ouvre un WebSocket authentifié (mêmes TLS, en-têtes et cookies). Aucun en-tête
    /// `Origin` n'est envoyé : Frigate traite alors la connexion comme un client natif.
    pub async fn websocket(&self, path: &str) -> Result<WebSocket, Error> {
        let route = self.route().await?;
        let ep = self.endpoint(route);
        // Connexion acceptée puis muette (box saturée, proxy bloqué) : sans délai, on attendrait sans fin.
        let resp = tokio::time::timeout(Duration::from_secs(15), ep.http.get(join(&ep.base, path)?).upgrade().send())
            .await
            .map_err(|_| Error::Offline)??;
        if resp.status() != StatusCode::SWITCHING_PROTOCOLS {
            return Err(match classify(route, resp.into_inner()) {
                Err(Error::Unauthorized { html: true }) if route == Route::Remote => Error::AuthRequired,
                Err(e) => e,
                Ok(r) => Error::Http(r.status().as_u16()),
            });
        }
        Ok(resp.into_websocket().await?)
    }

    /// Nouvelle session avec le compte enregistré : Frigate garde l'ancien rôle dans une session ouverte. `false` : pas de compte.
    pub async fn relogin(&self) -> Result<bool, Error> {
        if self.login.is_none() {
            return Ok(false);
        }
        self.login(self.route().await?, self.login_gen.load(Ordering::Acquire)).await?;
        self.control.lock().await.0 = None; // ouverte avec l'ancien rôle
        Ok(true)
    }

    /// `gen_before` : génération vue avant la requête refusée. Si un autre appel s'est
    /// reconnecté depuis, on ne refait pas de login (Frigate peut limiter les logins).
    async fn login(&self, route: Route, gen_before: u64) -> Result<(), Error> {
        let _guard = self.login_lock.lock().await;
        if self.login_gen.load(Ordering::Acquire) != gen_before {
            return Ok(());
        }
        let (user, password) = self.login.as_ref().ok_or(Error::BadCredentials)?;
        let ep = self.endpoint(route);
        let resp = ep
            .http
            .post(join(&ep.base, "/api/login")?)
            .json(&serde_json::json!({ "user": user, "password": password }))
            .timeout(LOGIN_TIMEOUT)
            .send()
            .await?;
        match classify(route, resp) {
            Ok(_) => {
                self.login_gen.fetch_add(1, Ordering::AcqRel); // cookie JWT enregistré dans le jar
                Ok(())
            }
            Err(Error::Unauthorized { html: true }) if route == Route::Remote => Err(Error::AuthRequired),
            Err(Error::Unauthorized { .. }) => Err(Error::BadCredentials),
            Err(e) => Err(e),
        }
    }
}

/// Récupère l'empreinte SHA-256 du certificat présenté par `url`, pour que l'utilisateur
/// la compare puis l'épingle. Aucun identifiant n'est envoyé.
pub async fn fetch_tls_fingerprint(url: &str) -> Result<String, Error> {
    let base = Url::parse(url).map_err(|_| Error::Config("URL invalide".into()))?;
    if base.scheme() != "https" {
        return Err(Error::Config("l'URL doit être en https".into()));
    }
    let (cfg, seen) = tls::recording_config();
    let client = Client::builder()
        .tls_backend_preconfigured(cfg)
        .redirect(reqwest::redirect::Policy::none())
        .no_proxy()
        .timeout(Duration::from_secs(8))
        .build()?;
    let _ = client.get(base).send().await; // seule la poignée de main TLS compte
    let pin = seen.lock().unwrap().ok_or(Error::Offline)?;
    Ok(hex::encode(pin))
}

/// Empreinte du certificat de `url` s'il n'est pas accepté en l'état : ni épinglé (`pin`), ni signé par une
/// autorité publique. `None` : accepté, ou serveur injoignable (hors de chez soi).
pub async fn untrusted_fingerprint(url: &str, pin: Option<&str>) -> Result<Option<String>, Error> {
    let seen = match tokio::time::timeout(LOCAL_PROBE_TIMEOUT, fetch_tls_fingerprint(url)).await {
        Ok(Ok(seen)) => seen,
        Ok(Err(e @ Error::Config(_))) => return Err(e),
        _ => return Ok(None),
    };
    if let Some(pin) = pin {
        return Ok((tls::parse_pin(pin)?.as_slice() != hex::decode(&seen).unwrap_or_default()).then_some(seen));
    }
    let client = Client::builder()
        .tls_backend_preconfigured(tls::client_config(None, None)?)
        .redirect(reqwest::redirect::Policy::none())
        .no_proxy()
        .timeout(LOCAL_PROBE_TIMEOUT)
        .build()?;
    Ok(client.get(url).send().await.is_err().then_some(seen))
}

fn endpoint(
    url: &str,
    pin: Option<Pin>,
    identity: Option<&str>,
    headers: HeaderMap,
    jar: &Arc<Jar>,
) -> Result<Endpoint, Error> {
    let base = Url::parse(url).map_err(|_| Error::Config(format!("URL invalide : {url}")))?;
    let http = Client::builder()
        .tls_backend_preconfigured(tls::client_config(pin, identity)?)
        .cookie_provider(jar.clone())
        .redirect(reqwest::redirect::Policy::none())
        .default_headers(headers)
        .connect_timeout(Duration::from_secs(5))
        .user_agent(concat!("frigate-mobile/", env!("CARGO_PKG_VERSION")))
        .no_proxy()
        .build()?;
    Ok(Endpoint { base, http })
}

fn remote_headers(s: &ServerSettings, sec: &ServerSecrets) -> Result<HeaderMap, Error> {
    let mut map = HeaderMap::new();
    for (k, v) in &sec.remote_headers {
        let name = HeaderName::from_bytes(k.trim().as_bytes())
            .map_err(|_| Error::Config(format!("nom d'en-tête invalide : {k}")))?;
        if RESERVED_HEADERS.contains(&name.as_str()) {
            return Err(Error::Config(format!("en-tête réservé : {name}")));
        }
        let mut value = HeaderValue::from_str(v.trim())
            .map_err(|_| Error::Config(format!("valeur invalide pour l'en-tête {name}")))?;
        value.set_sensitive(true);
        map.insert(name, value);
    }
    if s.auth_kind == AuthKind::Basic {
        let raw = format!(
            "{}:{}",
            s.username.as_deref().unwrap_or_default(),
            sec.password.as_deref().unwrap_or_default()
        );
        let mut value = HeaderValue::from_str(&format!(
            "Basic {}",
            base64::engine::general_purpose::STANDARD.encode(raw)
        ))
        .map_err(|_| Error::Config("identifiants Basic invalides".into()))?;
        value.set_sensitive(true);
        map.insert(AUTHORIZATION, value);
    }
    Ok(map)
}

fn validate(s: &ServerSettings, sec: &ServerSecrets) -> Result<(), Error> {
    if s.local_url.is_none() && s.remote_url.is_none() {
        return Err(Error::Config("au moins une URL est requise".into()));
    }
    let check = |u: &str| -> Result<Url, Error> {
        let url = Url::parse(u).map_err(|_| Error::Config(format!("URL invalide : {u}")))?;
        if url.scheme() != "https" {
            return Err(Error::Config(format!("{u} doit être en https")));
        }
        if !url.username().is_empty() || url.password().is_some() || url.query().is_some() || url.fragment().is_some() {
            return Err(Error::Config("l'URL ne doit contenir ni identifiants, ni paramètres".into()));
        }
        Ok(url)
    };
    for u in [&s.local_url, &s.remote_url].into_iter().flatten() {
        check(u)?;
    }
    if s.auth_kind != AuthKind::None
        && (s.username.as_deref().unwrap_or("").is_empty() || sec.password.as_deref().unwrap_or("").is_empty())
    {
        return Err(Error::Config("identifiant et mot de passe requis".into()));
    }
    if s.auth_kind == AuthKind::Basic && s.remote_url.is_none() {
        return Err(Error::Config("l'auth Basic n'est envoyée qu'à l'URL distante".into()));
    }
    Ok(())
}

/// Concatène `base` et `path` en refusant tout ce qui sortirait de l'hôte ou du préfixe.
pub(crate) fn join(base: &Url, path: &str) -> Result<Url, Error> {
    // Les échappements ne sont vérifiés que dans le chemin : la requête porte des valeurs comme « Europe/Paris ».
    let lower = path.split('?').next().unwrap_or_default().to_ascii_lowercase();
    if !path.starts_with('/')
        || path.starts_with("//")
        || lower.contains("..")
        || lower.contains("%2e")
        || lower.contains("%2f")
        || path.contains('\\')
        || path.contains('#')
        || path.chars().any(char::is_control)
    {
        return Err(Error::BadPath);
    }
    let prefix = base.as_str().trim_end_matches('/');
    let url = Url::parse(&format!("{prefix}{path}")).map_err(|_| Error::BadPath)?;
    let same_origin = url.scheme() == base.scheme()
        && url.host_str() == base.host_str()
        && url.port_or_known_default() == base.port_or_known_default()
        && url.username().is_empty()
        && url.path().starts_with(base.path().trim_end_matches('/'));
    if same_origin { Ok(url) } else { Err(Error::BadPath) }
}

async fn reachable(ep: &Endpoint, route: Route, timeout: Duration) -> Result<(), Error> {
    let resp = ep.http.get(join(&ep.base, "/api/version")?).timeout(timeout).send().await?;
    match classify(route, resp) {
        // Frigate répond 401 sans session : le serveur est bien joignable.
        Ok(_) | Err(Error::Unauthorized { .. }) => Ok(()),
        Err(e) => Err(e),
    }
}

/// Interprète une réponse. Une redirection, ou une page HTML à la place d'une réponse
/// d'API, signifie qu'un proxy SSO (Pangolin) demande une connexion.
fn classify(route: Route, resp: Response) -> Result<Response, Error> {
    let status = resp.status();
    let html = resp
        .headers()
        .get(CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .is_some_and(|ct| ct.trim_start().to_ascii_lowercase().starts_with("text/html"));
    if status.is_redirection() || (status.is_success() && html) {
        return Err(match route {
            Route::Remote => Error::AuthRequired,
            Route::Local => Error::Http(status.as_u16()),
        });
    }
    if status == StatusCode::UNAUTHORIZED || (status == StatusCode::FORBIDDEN && html) {
        return Err(Error::Unauthorized { html });
    }
    if !status.is_success() {
        return Err(Error::Http(status.as_u16()));
    }
    Ok(resp)
}

/// Message d'un refus 400 de Frigate (`message` ou `error`), tronqué ; sinon `Http(400)`.
async fn rejected(resp: Response) -> Error {
    let body = read_limited(resp, 64 << 10).await.unwrap_or_default();
    let v: serde_json::Value = serde_json::from_slice(&body).unwrap_or_default();
    match v["message"].as_str().or(v["error"].as_str()) {
        Some(m) if !m.trim().is_empty() => Error::Rejected(m.trim().chars().take(2000).collect()),
        _ => Error::Http(400),
    }
}

pub(crate) async fn read_limited(mut resp: Response, max: usize) -> Result<Vec<u8>, Error> {
    if resp.content_length().is_some_and(|l| l > max as u64) {
        return Err(Error::TooLarge);
    }
    let mut out = Vec::new();
    while let Some(chunk) = resp.chunk().await? {
        if out.len() + chunk.len() > max {
            return Err(Error::TooLarge);
        }
        out.extend_from_slice(&chunk);
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn settings() -> ServerSettings {
        ServerSettings {
            id: 1,
            name: "maison".into(),
            local_url: Some("https://192.168.1.10:8971".into()),
            remote_url: Some("https://frigate.exemple.tld".into()),
            auth_kind: AuthKind::Frigate,
            username: Some("admin".into()),
            local_tls_pin: None,
        }
    }

    fn secrets() -> ServerSecrets {
        ServerSecrets { password: Some("x".into()), ..Default::default() }
    }

    #[test]
    fn join_stays_on_host_and_prefix() {
        let base = Url::parse("https://h.tld/frigate").unwrap();
        assert_eq!(join(&base, "/api/review?after=1").unwrap().as_str(), "https://h.tld/frigate/api/review?after=1");
        let tz = join(&base, "/api/a/recordings/summary?timezone=Europe%2FParis").unwrap();
        assert_eq!(tz.path(), "/frigate/api/a/recordings/summary");
        for bad in [
            "api/x", "//evil.tld/x", "/../x", "/%2e%2e/x", "/a%2F..", "/x\\y", "/x#y", "@evil.tld", "/x\ny",
        ] {
            assert!(join(&base, bad).is_err(), "{bad} doit être refusé");
        }
        let root = Url::parse("https://h.tld:8971/").unwrap();
        assert_eq!(join(&root, "/vod/a/master.m3u8").unwrap().as_str(), "https://h.tld:8971/vod/a/master.m3u8");
        assert!(join(&root, "@evil.tld/").is_err());
    }

    #[test]
    fn validation_rules() {
        assert!(validate(&settings(), &secrets()).is_ok());

        let mut s = settings();
        s.remote_url = Some("http://frigate.exemple.tld".into());
        assert!(validate(&s, &secrets()).is_err(), "distant en http refusé");

        let mut s = settings();
        s.local_url = Some("http://192.168.1.10:5000".into());
        assert!(validate(&s, &secrets()).is_err(), "mot de passe Frigate en http refusé");
        s.auth_kind = AuthKind::None;
        assert!(validate(&s, &secrets()).is_err(), "local en http refusé, même sans compte");

        let mut s = settings();
        s.remote_url = Some("https://user:pw@frigate.exemple.tld".into());
        assert!(validate(&s, &secrets()).is_err(), "identifiants dans l'URL refusés");

        assert!(validate(&settings(), &ServerSecrets::default()).is_err(), "mot de passe requis");
    }

    #[test]
    fn reserved_and_invalid_headers_are_refused() {
        let mut sec = secrets();
        sec.remote_headers = vec![("Cookie".into(), "a=b".into())];
        assert!(remote_headers(&settings(), &sec).is_err());
        sec.remote_headers = vec![("bad header".into(), "x".into())];
        assert!(remote_headers(&settings(), &sec).is_err());
        sec.remote_headers = vec![("X-Token".into(), "a\nb".into())];
        assert!(remote_headers(&settings(), &sec).is_err());
        sec.remote_headers = vec![("P-Access-Token".into(), "abc".into())];
        let map = remote_headers(&settings(), &sec).unwrap();
        assert!(map.get("p-access-token").unwrap().is_sensitive());
    }

    #[test]
    fn secrets_are_not_printed() {
        let mut sec = secrets();
        sec.password = Some("motdepasse".into());
        assert!(!format!("{sec:?}").contains("motdepasse"));
    }
}
