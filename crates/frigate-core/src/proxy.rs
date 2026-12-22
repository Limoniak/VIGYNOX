//! Proxy local pour les lecteurs (ExoPlayer, images Flutter) qui ne savent gérer ni mTLS,
//! ni cookies SSO, ni en-têtes Pangolin. Toute l'authentification reste dans le core.
//!
//! URL : `http://127.0.0.1:<port>/<jeton>/<server_id>/<chemin Frigate>`.
//! - écoute sur 127.0.0.1 uniquement, port aléatoire ;
//! - jeton aléatoire de 256 bits, renouvelé à chaque démarrage, comparé en temps constant ;
//! - GET/HEAD uniquement, sur une liste blanche de chemins Frigate en lecture.
//!
//! `/live/<flux>.mp4` convertit le flux MSE de go2rtc (WebSocket `/live/mse/api/ws`) en
//! MP4 fragmenté HTTP lisible par ExoPlayer : c'est le repli quand WebRTC est impossible.

use crate::net::ServerConn;
use crate::{ct_eq, Error};
use bytes::Bytes;
use futures_util::{SinkExt, StreamExt};
use http_body_util::{combinators::BoxBody, BodyExt, Empty, StreamBody};
use hyper::body::{Frame, Incoming};
use hyper::header::{HeaderValue, ACCEPT_RANGES, CACHE_CONTROL, CONTENT_LENGTH, CONTENT_RANGE, CONTENT_TYPE, RANGE};
use hyper::{Method, Request, Response, StatusCode};
use hyper_util::rt::TokioIo;
use reqwest_websocket::Message;
use std::collections::HashMap;
use std::convert::Infallible;
use std::sync::{Arc, RwLock};
use std::time::Duration;

type BoxError = Box<dyn std::error::Error + Send + Sync>;
type Body = BoxBody<Bytes, BoxError>;
pub(crate) type Servers = Arc<RwLock<HashMap<i64, Arc<ServerConn>>>>;

/// Chemins Frigate accessibles via le proxy (lecture seule).
const ALLOWED_PREFIXES: &[&str] = &["/api/", "/vod/", "/clips/", "/exports/"];
/// Codecs annoncés à go2rtc. hvc1 dépend du décodeur matériel du téléphone (à vérifier).
const MSE_CODECS: &str = "avc1.640029,avc1.64002A,avc1.640033,hvc1.1.6.L153.B0,mp4a.40.2,mp4a.40.5,opus";

pub struct MediaProxy {
    pub port: u16,
    token: String,
    /// Boucle d'écoute ; elle possède aussi les connexions en cours.
    task: tokio::task::JoinHandle<()>,
}

impl Drop for MediaProxy {
    fn drop(&mut self) {
        // Ferme le port et toutes les connexions en cours avec lui.
        self.task.abort();
    }
}

impl MediaProxy {
    pub(crate) async fn start(servers: Servers) -> Result<Self, Error> {
        let listener = tokio::net::TcpListener::bind(("127.0.0.1", 0))
            .await
            .map_err(|e| Error::Config(format!("proxy local : {e}")))?;
        let port = listener.local_addr().map_err(|e| Error::Config(e.to_string()))?.port();
        let mut raw = [0u8; 32];
        getrandom::fill(&mut raw).map_err(|e| Error::Config(format!("aléa indisponible : {e}")))?;
        let token = hex::encode(raw);
        let state = Arc::new((servers, token.clone()));
        let task = tokio::spawn(async move {
            // Les connexions vivent dans ce JoinSet : annuler la boucle les annule toutes.
            let mut conns = tokio::task::JoinSet::new();
            loop {
                tokio::select! {
                    accepted = listener.accept() => {
                        let Ok((stream, _)) = accepted else {
                            // Erreur durable (trop de fichiers ouverts…) : ne pas tourner à vide.
                            tokio::time::sleep(std::time::Duration::from_millis(100)).await;
                            continue;
                        };
                        let state = state.clone();
                        conns.spawn(async move {
                            let svc = hyper::service::service_fn(move |req| {
                                let state = state.clone();
                                async move { Ok::<_, Infallible>(handle(req, &state.0, &state.1).await) }
                            });
                            let _ = hyper::server::conn::http1::Builder::new()
                                .serve_connection(TokioIo::new(stream), svc)
                                .await;
                        });
                    }
                    // Libère les connexions terminées.
                    Some(_) = conns.join_next(), if !conns.is_empty() => {}
                }
            }
        });
        Ok(Self { port, token, task })
    }

    /// URL locale d'un média Frigate (`path` commence par `/`).
    pub fn url(&self, server_id: i64, path: &str) -> String {
        format!("http://127.0.0.1:{}/{}/{}{}", self.port, self.token, server_id, path)
    }
}

async fn handle(req: Request<Incoming>, servers: &Servers, token: &str) -> Response<Body> {
    if req.method() != Method::GET && req.method() != Method::HEAD {
        return status(StatusCode::METHOD_NOT_ALLOWED);
    }
    // /<jeton>/<server_id>/<chemin>
    let mut parts = req.uri().path().splitn(4, '/').skip(1);
    let (Some(tok), Some(sid), Some(rest)) = (parts.next(), parts.next(), parts.next()) else {
        return status(StatusCode::NOT_FOUND);
    };
    if !ct_eq(tok.as_bytes(), token.as_bytes()) {
        return status(StatusCode::NOT_FOUND);
    }
    let Some(conn) = sid.parse::<i64>().ok().and_then(|id| servers.read().unwrap().get(&id).cloned()) else {
        return status(StatusCode::NOT_FOUND);
    };
    let path = format!("/{rest}");

    if let Some(stream) = path.strip_prefix("/live/").and_then(|s| s.strip_suffix(".mp4")) {
        return live_mp4(conn, stream).await.unwrap_or_else(error_status);
    }
    if !ALLOWED_PREFIXES.iter().any(|p| path.starts_with(p)) {
        return status(StatusCode::FORBIDDEN);
    }
    let path_q = match req.uri().query() {
        Some(q) => format!("{path}?{q}"),
        None => path,
    };
    let range = req.headers().get(RANGE).cloned();
    let method = req.method().clone();
    let resp = conn
        .send(method, &path_q, |r| match &range {
            Some(v) => r.header(RANGE, v.clone()),
            None => r,
        })
        .await;
    match resp {
        Ok(upstream) => {
            let mut out = Response::builder().status(upstream.status());
            for h in [CONTENT_TYPE, CONTENT_LENGTH, CONTENT_RANGE, ACCEPT_RANGES, CACHE_CONTROL] {
                if let Some(v) = upstream.headers().get(&h) {
                    out = out.header(h, v.clone());
                }
            }
            let body = StreamBody::new(upstream.bytes_stream().map(|c| c.map(Frame::data).map_err(BoxError::from)));
            out.body(BodyExt::boxed(body)).unwrap_or_else(|_| status(StatusCode::BAD_GATEWAY))
        }
        Err(e) => error_status(e),
    }
}

/// Une caméra envoie des images en continu : au-delà, le flux est mort et le lecteur doit le savoir.
/// Tests : 1 s, sauf contre un vrai Frigate.
fn live_idle() -> Duration {
    Duration::from_secs(if cfg!(test) && std::env::var_os("FRIGATE_DEMO").is_none() { 1 } else { 15 })
}

async fn live_mp4(conn: Arc<ServerConn>, stream: &str) -> Result<Response<Body>, Error> {
    let valid = !stream.is_empty() && stream.chars().all(|c| c.is_ascii_alphanumeric() || "_-.".contains(c));
    if !valid || stream.contains("..") {
        return Err(Error::BadPath);
    }
    let mut ws = conn.websocket(&format!("/live/mse/api/ws?src={stream}")).await?;
    let hello = serde_json::json!({ "type": "mse", "value": MSE_CODECS }).to_string();
    ws.send(Message::Text(hello)).await?;

    // go2rtc répond d'abord {"type":"mse","value":"video/mp4; codecs=..."} puis envoie du binaire.
    let mime = loop {
        match tokio::time::timeout(Duration::from_secs(10), ws.next()).await {
            Ok(Some(Ok(Message::Text(t)))) => {
                let v: serde_json::Value = serde_json::from_str(&t)?;
                match v["type"].as_str() {
                    Some("mse") => break v["value"].as_str().unwrap_or("video/mp4").to_owned(),
                    Some("error") => return Err(Error::Http(502)),
                    _ => {}
                }
            }
            Ok(Some(Ok(_))) => {}
            Ok(Some(Err(e))) => return Err(e.into()),
            Ok(None) | Err(_) => return Err(Error::Offline),
        }
    };

    let (tx, rx) = tokio::sync::mpsc::channel::<Result<Frame<Bytes>, BoxError>>(64);
    tokio::spawn(async move {
        loop {
            // Le lecteur ferme (ou le proxy s'arrête) : on ferme le WebSocket tout de suite,
            // même si la caméra n'envoie plus rien.
            let msg = tokio::select! {
                m = tokio::time::timeout(live_idle(), ws.next()) => m.unwrap_or(None),
                _ = tx.closed() => break,
            };
            match msg {
                Some(Ok(Message::Binary(b))) => {
                    if tx.send(Ok(Frame::data(b))).await.is_err() {
                        break;
                    }
                }
                Some(Ok(_)) => {}
                _ => break,
            }
        }
    });
    let body = StreamBody::new(futures_util::stream::unfold(rx, |mut rx| async {
        rx.recv().await.map(|item| (item, rx))
    }));
    let content_type = HeaderValue::from_str(&mime).unwrap_or(HeaderValue::from_static("video/mp4"));
    Ok(Response::builder()
        .header(CONTENT_TYPE, content_type)
        .header(CACHE_CONTROL, "no-store")
        .body(BodyExt::boxed(body))
        .expect("en-têtes valides"))
}

fn status(code: StatusCode) -> Response<Body> {
    let mut r = Response::new(BodyExt::boxed(Empty::new().map_err(|e: Infallible| match e {})));
    *r.status_mut() = code;
    r
}

fn error_status(e: Error) -> Response<Body> {
    status(match e {
        Error::AuthRequired | Error::Unauthorized { .. } | Error::BadCredentials => StatusCode::UNAUTHORIZED,
        Error::BadPath => StatusCode::BAD_REQUEST,
        Error::Http(code) => StatusCode::from_u16(code).unwrap_or(StatusCode::BAD_GATEWAY),
        _ => StatusCode::BAD_GATEWAY,
    })
}
