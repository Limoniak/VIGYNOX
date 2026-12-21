//! Configuration d'une TV depuis le téléphone, sans rien taper à la télécommande.
//!
//! 1. La TV écoute sur le réseau local (port aléatoire, 5 min au plus) et affiche un QR code
//!    `vigynox://pair?h=<ip>:<port>&k=<clé>` : la clé AES-256 (32 octets aléatoires) ne passe que par l'écran.
//! 2. Le téléphone scanne, demande confirmation, puis envoie le serveur choisi, secrets compris,
//!    chiffré et authentifié (AES-256-GCM) avec cette clé. Les cookies SSO ne sont pas envoyés.
//! 3. La TV déchiffre, enregistre le serveur et s'arrête. Un message altéré ou chiffré avec une autre clé
//!    est refusé sans rien enregistrer.
//!
//! Protocole sur TCP : longueur (u32 gros-boutiste), puis nonce (12 octets) et message chiffré ;
//! réponse d'un octet (1 : enregistré, 0 : refusé).
//! Un QR piégé pourrait viser une autre machine : le téléphone n'envoie qu'à une adresse du réseau local,
//! après confirmation.

use crate::net::{AuthKind, ServerSecrets, ServerSettings};
use crate::{Core, Error};
use base64::Engine;
use ring::aead::{Aad, LessSafeKey, Nonce, UnboundKey, AES_256_GCM, NONCE_LEN};
use std::net::{IpAddr, SocketAddr};
use std::sync::Arc;
use std::time::Duration;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

const AAD: &[u8] = b"vigynox-pair-1";
const MAX_LEN: usize = 256 * 1024;
const IO_TIMEOUT: Duration = Duration::from_secs(10);
pub const LISTEN_TIMEOUT: Duration = Duration::from_secs(300);

/// Ce que le téléphone envoie : un serveur, sans son identifiant local.
#[derive(serde::Serialize, serde::Deserialize)]
struct Payload {
    name: String,
    local_url: Option<String>,
    remote_url: Option<String>,
    auth_kind: String,
    username: Option<String>,
    local_tls_pin: Option<String>,
    secrets: ServerSecrets,
}

fn cipher(key: &[u8]) -> Result<LessSafeKey, Error> {
    let key = UnboundKey::new(&AES_256_GCM, key).map_err(|_| Error::Rejected("QR code invalide".into()))?;
    Ok(LessSafeKey::new(key))
}

fn seal(key: &[u8], plain: &[u8]) -> Result<Vec<u8>, Error> {
    let mut nonce = [0u8; NONCE_LEN];
    getrandom::fill(&mut nonce).map_err(|e| Error::Config(format!("aléa indisponible : {e}")))?;
    let mut data = plain.to_vec();
    cipher(key)?
        .seal_in_place_append_tag(Nonce::assume_unique_for_key(nonce), Aad::from(AAD), &mut data)
        .map_err(|_| Error::Config("chiffrement impossible".into()))?;
    Ok([nonce.as_slice(), &data].concat())
}

fn open(key: &[u8], sealed: &[u8]) -> Option<Vec<u8>> {
    if sealed.len() < NONCE_LEN {
        return None;
    }
    let (nonce, data) = sealed.split_at(NONCE_LEN);
    let mut data = data.to_vec();
    let nonce = Nonce::try_assume_unique_for_key(nonce).ok()?;
    cipher(key).ok()?.open_in_place(nonce, Aad::from(AAD), &mut data).ok().map(|p| p.to_vec())
}

/// Adresse de la TV sur le réseau local : celle de la route par défaut (aucun paquet envoyé).
fn lan_ip() -> Result<IpAddr, Error> {
    let none = || Error::Rejected("pas de réseau local : branchez la télé au Wi-Fi ou au câble".into());
    let socket = std::net::UdpSocket::bind("0.0.0.0:0").map_err(|_| none())?;
    socket.connect("192.0.2.1:9").map_err(|_| none())?;
    let ip = socket.local_addr().map_err(|_| none())?.ip();
    if ip.is_unspecified() { Err(none()) } else { Ok(ip) }
}

/// Seules les adresses jamais routées sur Internet sont acceptées comme destination : réseau local,
/// 100.64.0.0/10 (Tailscale, opérateurs) et plages de documentation (réseaux de test).
pub(crate) fn is_local(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => {
            let [a, b, c, _] = v4.octets();
            v4.is_private()
                || v4.is_link_local()
                || v4.is_loopback()
                || (a == 100 && (64..128).contains(&b))
                || matches!((a, b, c), (192, 0, 2) | (198, 51, 100) | (203, 0, 113))
        }
        IpAddr::V6(v6) => v6.is_loopback() || (v6.segments()[0] & 0xfe00) == 0xfc00,
    }
}

/// Destination et clé lues dans le QR code.
pub struct PairTarget {
    pub addr: SocketAddr,
    key: Vec<u8>,
}

pub fn parse_qr(qr: &str) -> Result<PairTarget, Error> {
    let bad = || Error::Rejected("ce QR code ne vient pas de VIGYNOX sur une télé".into());
    let url = url::Url::parse(qr.trim()).map_err(|_| bad())?;
    if url.scheme() != "vigynox" || url.host_str() != Some("pair") {
        return Err(bad());
    }
    let param = |k: &str| url.query_pairs().find(|(n, _)| n == k).map(|(_, v)| v.into_owned());
    let addr: SocketAddr = param("h").and_then(|h| h.parse().ok()).ok_or_else(bad)?;
    let key = param("k")
        .and_then(|k| base64::engine::general_purpose::URL_SAFE_NO_PAD.decode(k).ok())
        .filter(|k| k.len() == 32)
        .ok_or_else(bad)?;
    if !is_local(addr.ip()) {
        return Err(Error::Rejected("la télé doit être sur le réseau local".into()));
    }
    Ok(PairTarget { addr, key })
}

/// Téléphone : envoie le serveur `server_id` à la TV du QR code.
pub async fn send(core: &Core, server_id: i64, target: &PairTarget) -> Result<(), Error> {
    let s = core.servers().await?.into_iter().find(|s| s.id == server_id).ok_or(Error::UnknownServer)?;
    let mut secrets = core.secrets(server_id).await?;
    secrets.sso_cookies = None; // session propre au téléphone : la TV se connecte elle-même
    let payload = Payload {
        name: s.name,
        local_url: s.local_url,
        remote_url: s.remote_url,
        auth_kind: match s.auth_kind {
            AuthKind::None => "none",
            AuthKind::Frigate => "frigate",
            AuthKind::Basic => "basic",
        }
        .into(),
        username: s.username,
        local_tls_pin: s.local_tls_pin,
        secrets,
    };
    let sealed = seal(&target.key, &serde_json::to_vec(&payload)?)?;
    let unreachable = || Error::Rejected("télé injoignable : même Wi-Fi, et l'écran du QR code encore ouvert ?".into());
    let exchange = async {
        let mut tcp = TcpStream::connect(target.addr).await.map_err(|_| unreachable())?;
        tcp.write_all(&(sealed.len() as u32).to_be_bytes()).await.map_err(|_| unreachable())?;
        tcp.write_all(&sealed).await.map_err(|_| unreachable())?;
        let mut ok = [0u8; 1];
        tcp.read_exact(&mut ok).await.map_err(|_| unreachable())?;
        Ok::<_, Error>(ok[0])
    };
    match tokio::time::timeout(IO_TIMEOUT, exchange).await.map_err(|_| unreachable())?? {
        1 => Ok(()),
        _ => Err(Error::Rejected("la télé a refusé : rescannez le QR code affiché".into())),
    }
}

/// Lit un message ; `None` s'il est mal formé, trop long ou trop lent.
async fn receive(tcp: &mut TcpStream) -> Option<Vec<u8>> {
    let read = async {
        let len = tcp.read_u32().await.ok()? as usize;
        if len > MAX_LEN {
            return None;
        }
        let mut buf = vec![0u8; len];
        tcp.read_exact(&mut buf).await.ok()?;
        Some(buf)
    };
    tokio::time::timeout(IO_TIMEOUT, read).await.ok().flatten()
}

/// TV : écoute et rend le texte du QR code, et la tâche qui rend l'id du serveur reçu.
/// La tâche s'arrête au premier serveur enregistré ou après `timeout`.
pub async fn listen(
    core: Arc<Core>,
    timeout: Duration,
) -> Result<(String, tokio::task::JoinHandle<Result<i64, Error>>), Error> {
    let ip = lan_ip()?;
    listen_on(core, ip, timeout).await
}

async fn listen_on(
    core: Arc<Core>,
    ip: IpAddr,
    timeout: Duration,
) -> Result<(String, tokio::task::JoinHandle<Result<i64, Error>>), Error> {
    let mut key = [0u8; 32];
    getrandom::fill(&mut key).map_err(|e| Error::Config(format!("aléa indisponible : {e}")))?;
    let listener = TcpListener::bind(SocketAddr::new(ip, 0))
        .await
        .map_err(|e| Error::Rejected(format!("écoute impossible : {e}")))?;
    let addr = listener.local_addr().map_err(|e| Error::Rejected(format!("écoute impossible : {e}")))?;
    let qr = format!("vigynox://pair?h={addr}&k={}", base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(key));
    let task = tokio::spawn(async move {
        let wait = async {
            loop {
                let Ok((mut tcp, _)) = listener.accept().await else { continue };
                let Some(plain) = receive(&mut tcp).await.and_then(|m| open(&key, &m)) else {
                    let _ = tcp.write_all(&[0]).await;
                    continue;
                };
                let saved = async {
                    let p: Payload = serde_json::from_slice(&plain)?;
                    let auth_kind = match p.auth_kind.as_str() {
                        "frigate" => AuthKind::Frigate,
                        "basic" => AuthKind::Basic,
                        _ => AuthKind::None,
                    };
                    let settings = ServerSettings {
                        id: 0,
                        name: p.name,
                        local_url: p.local_url,
                        remote_url: p.remote_url,
                        auth_kind,
                        username: p.username,
                        local_tls_pin: p.local_tls_pin,
                    };
                    core.save_server(&settings, Some(p.secrets)).await
                }
                .await;
                let _ = tcp.write_all(&[u8::from(saved.is_ok())]).await;
                // Message authentique mais serveur invalide : on rend l'erreur, la TV relance au besoin.
                return saved;
            }
        };
        tokio::time::timeout(timeout, wait)
            .await
            .map_err(|_| Error::Rejected("délai dépassé : relancez la configuration depuis la télé".into()))?
    });
    Ok((qr, task))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn qr_is_checked() {
        let k = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode([1u8; 32]);
        assert!(parse_qr(&format!("vigynox://pair?h=192.168.1.20:4000&k={k}")).is_ok());
        assert!(parse_qr(&format!("vigynox://pair?h=100.101.2.3:4000&k={k}")).is_ok(), "Tailscale");
        assert!(parse_qr(&format!("vigynox://pair?h=8.8.8.8:4000&k={k}")).is_err(), "hors réseau local");
        assert!(parse_qr(&format!("vigynox://pair?h=100.128.0.1:4000&k={k}")).is_err(), "hors 100.64.0.0/10");
        assert!(parse_qr(&format!("https://pair?h=192.168.1.20:4000&k={k}")).is_err(), "autre schéma");
        assert!(parse_qr("vigynox://pair?h=192.168.1.20:4000&k=AAAA").is_err(), "clé trop courte");
        assert!(parse_qr(&format!("vigynox://pair?k={k}")).is_err(), "sans adresse");
    }

    #[test]
    fn sealed_message_needs_the_key() {
        let sealed = seal(&[3u8; 32], b"secret").unwrap();
        assert!(!sealed.windows(6).any(|w| w == b"secret"), "en clair");
        assert_eq!(open(&[3u8; 32], &sealed).unwrap(), b"secret");
        assert!(open(&[4u8; 32], &sealed).is_none(), "autre clé");
        let mut bad = sealed.clone();
        bad[20] ^= 1;
        assert!(open(&[3u8; 32], &bad).is_none(), "message modifié");
        assert!(open(&[3u8; 32], &sealed[..5]).is_none(), "tronqué");
    }

    async fn core(name: &str) -> Arc<Core> {
        let dir = std::env::temp_dir().join(format!("pair-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        Core::open(&dir.join("t.db"), &[9u8; 32]).await.unwrap()
    }

    #[tokio::test]
    async fn phone_configures_tv() {
        let phone = core("phone").await;
        let settings = ServerSettings {
            id: 0,
            name: "Maison".into(),
            local_url: Some("https://192.168.1.10:8971".into()),
            remote_url: Some("https://nvr.example.org".into()),
            auth_kind: AuthKind::Frigate,
            username: Some("admin".into()),
            local_tls_pin: None,
        };
        let secrets = ServerSecrets {
            password: Some("pw-test".into()),
            remote_headers: vec![("P-Access-Token".into(), "jeton-test".into())],
            client_identity_pem: None,
            sso_cookies: Some("session=téléphone".into()),
        };
        let id = phone.save_server(&settings, Some(secrets)).await.unwrap();

        // Un intrus qui n'a pas la clé : refusé, la TV continue d'attendre.
        let tv = core("tv").await;
        let (qr, task) = listen_on(tv.clone(), "127.0.0.1".parse().unwrap(), Duration::from_secs(20)).await.unwrap();
        let target = parse_qr(&qr).unwrap();
        let intruder = PairTarget { addr: target.addr, key: vec![5u8; 32] };
        assert!(send(&phone, id, &intruder).await.is_err());

        send(&phone, id, &target).await.unwrap();
        let tv_id = task.await.unwrap().unwrap();
        let got = tv.servers().await.unwrap().into_iter().find(|s| s.id == tv_id).unwrap();
        assert_eq!(got.name, "Maison");
        assert_eq!(got.remote_url.as_deref(), Some("https://nvr.example.org"));
        assert_eq!(got.auth_kind, AuthKind::Frigate);
        let s = tv.secrets(tv_id).await.unwrap();
        assert_eq!(s.password.as_deref(), Some("pw-test"));
        assert_eq!(s.remote_headers, vec![("P-Access-Token".to_owned(), "jeton-test".to_owned())]);
        assert!(s.sso_cookies.is_none(), "cookies SSO jamais transmis");
        assert!(send(&phone, id, &target).await.is_err(), "usage unique");
    }
}
