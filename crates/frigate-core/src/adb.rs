//! Installation de l'app sur une Android TV depuis le téléphone, par ADB sur le réseau local.
//!
//! - Débogage « USB / réseau » (port 5555) : la TV affiche une demande d'autorisation à accepter.
//! - Débogage « sans fil » (Android 11+) : association une fois avec le code affiché par la TV
//!   (`pair`), puis connexion TLS avec notre clé.
//!
//! La clé ADB est propre à cette app et reste dans son dossier privé. Le protocole courant vient
//! d'`adb_client` ; l'association (pairing_auth d'AOSP, SPAKE2 de BoringSSL) est écrite ici.

use crate::{tls, Error};
use adb_client::tcp::ADBTcpDevice;
use adb_client::{ADBDeviceExt, RustADBError};
use curve25519_dalek::constants::ED25519_BASEPOINT_POINT;
use curve25519_dalek::edwards::CompressedEdwardsY;
use curve25519_dalek::{EdwardsPoint, Scalar};
use num_bigint::BigUint;
use ring::aead::{Aad, LessSafeKey, Nonce, UnboundKey, AES_128_GCM};
use ring::digest::{Context, SHA512};
use rsa::pkcs8::{DecodePrivateKey, EncodePrivateKey, LineEnding};
use rsa::traits::PublicKeyParts;
use rustls_pki_types::{PrivateKeyDer, PrivatePkcs8KeyDer, ServerName};
use std::io::{Read, Write};
use std::net::{IpAddr, SocketAddr, TcpStream};
use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

const PACKAGE: &str = "io.github.limoniak.frigatemobile";
const CONNECT_TIMEOUT: Duration = Duration::from_secs(4);
/// Le code expire vite sur la TV ; au-delà, elle ne répondra plus.
const PAIR_TIMEOUT: Duration = Duration::from_secs(15);

/// `struct PeerInfo` d'adb : un octet de type (0 = clé publique RSA), puis la clé.
const PEER_INFO_LEN: usize = 8192;
/// Noms des deux rôles, zéro final compris (`sizeof` en C).
const CLIENT: &[u8] = b"adb pair client\0";
const SERVER: &[u8] = b"adb pair server\0";
/// Points M et N de BoringSSL (spake25519.cc).
const M: [u8; 32] = [
    0x5a, 0xda, 0x7e, 0x4b, 0xf6, 0xdd, 0xd9, 0xad, 0xb6, 0x62, 0x6d, 0x32, 0x13, 0x1c, 0x6b, 0x5c, 0x51, 0xa1, 0xe3, 0x47,
    0xa3, 0x47, 0x8f, 0x53, 0xcf, 0xcf, 0x44, 0x1b, 0x88, 0xee, 0xd1, 0x2e,
];
const N: [u8; 32] = [
    0x10, 0xe3, 0xdf, 0x0a, 0xe3, 0x7d, 0x8e, 0x7a, 0x99, 0xb5, 0xfe, 0x74, 0xb4, 0x46, 0x72, 0x10, 0x3d, 0xbd, 0xdc, 0xbd,
    0x06, 0xaf, 0x68, 0x0d, 0x71, 0x32, 0x9a, 0x11, 0x69, 0x3b, 0xc7, 0x78,
];

#[derive(Clone, Copy, PartialEq)]
enum Role {
    Client,
    #[cfg(test)]
    Server,
}

fn failed(what: impl std::fmt::Display) -> Error {
    Error::Rejected(format!("{what}"))
}

/// Seulement une adresse du réseau local : ce module donne la main sur l'appareil joint.
fn check_addr(host: &str, port: u16) -> Result<SocketAddr, Error> {
    let ip: IpAddr = host.trim().parse().map_err(|_| Error::Config("adresse IP invalide".into()))?;
    if !crate::pair::is_local(ip) {
        return Err(Error::Config("adresse hors du réseau local".into()));
    }
    Ok(SocketAddr::new(ip, port))
}

/// Clé ADB de l'app (RSA 2048, PKCS#8 PEM), créée au premier usage.
fn load_key(path: &Path) -> Result<rsa::PrivateKey, Error> {
    if let Ok(pem) = std::fs::read_to_string(path)
        && let Ok(key) = rsa::PrivateKey::from_pkcs8_pem(&pem)
    {
        return Ok(key);
    }
    let key = rsa::PrivateKey::new(&mut rsa::rand_core::UnwrapErr(getrandom::SysRng), 2048).map_err(failed)?;
    let pem = key.to_pkcs8_pem(LineEnding::LF).map_err(failed)?;
    std::fs::write(path, pem.as_bytes()).map_err(failed)?;
    Ok(key)
}

/// Clé publique au format d'Android (`android_pubkey_encode`), en base64, suivie d'un nom.
fn android_pubkey(key: &rsa::PrivateKey) -> String {
    use base64::Engine;
    let n = BigUint::from_bytes_be(&key.n_bytes());
    let rr = (BigUint::from(1u8) << 4096usize) % &n;
    let n_le = n.to_bytes_le();
    let low = u32::from_le_bytes(n_le[..4].try_into().expect("module de 256 octets"));
    // Inverse de n modulo 2^32 (Newton : la précision double à chaque tour), au signe près.
    let mut inv = 1u32;
    for _ in 0..5 {
        inv = inv.wrapping_mul(2u32.wrapping_sub(low.wrapping_mul(inv)));
    }
    let mut out = 64u32.to_le_bytes().to_vec();
    out.extend(inv.wrapping_neg().to_le_bytes());
    for mut v in [n_le, rr.to_bytes_le()] {
        v.resize(256, 0);
        out.extend(v);
    }
    out.extend(65537u32.to_le_bytes());
    format!("{} vigynox@telephone", base64::engine::general_purpose::STANDARD.encode(out))
}

/// SPAKE2 tel que BoringSSL le fait, avec les rôles d'adb. Rend le message à envoyer et la suite.
struct Spake {
    role: Role,
    secret: Scalar,
    password: Scalar,
    password_hash: [u8; 64],
    msg: [u8; 32],
}

impl Spake {
    fn new(role: Role, password: &[u8]) -> Result<Self, Error> {
        let mut wide = [0u8; 64];
        getrandom::fill(&mut wide).map_err(failed)?;
        let secret = Scalar::from_bytes_mod_order_wide(&wide);
        let password_hash: [u8; 64] = ring::digest::digest(&SHA512, password).as_ref().try_into().expect("SHA-512");
        let password = Scalar::from_bytes_mod_order_wide(&password_hash);
        let mine = if role == Role::Client { &M } else { &N };
        let msg = (ED25519_BASEPOINT_POINT.mul_by_cofactor() * secret + mask(mine) * password).compress().0;
        Ok(Self { role, secret, password, password_hash, msg })
    }

    /// Clé commune, d'après le message de l'autre côté.
    fn finish(&self, theirs: &[u8]) -> Result<LessSafeKey, Error> {
        let theirs: [u8; 32] = theirs.try_into().map_err(|_| failed("réponse d'association invalide"))?;
        let other = if self.role == Role::Client { &N } else { &M };
        let point = CompressedEdwardsY(theirs).decompress().ok_or_else(|| failed("réponse d'association invalide"))?;
        let shared = ((point - mask(other) * self.password).mul_by_cofactor() * self.secret).compress().0;
        let (first, second) = if self.role == Role::Client { (&self.msg, &theirs) } else { (&theirs, &self.msg) };
        let mut sha = Context::new(&SHA512);
        for part in [CLIENT, SERVER, first, second, &shared, &self.password_hash] {
            sha.update(&(part.len() as u64).to_le_bytes());
            sha.update(part);
        }
        let mut key = [0u8; 16];
        ring::hkdf::Salt::new(ring::hkdf::HKDF_SHA256, &[])
            .extract(sha.finish().as_ref())
            .expand(&[b"adb pairing_auth aes-128-gcm key"], &AES_128_GCM)
            .and_then(|okm| okm.fill(&mut key))
            .and_then(|()| UnboundKey::new(&AES_128_GCM, &key))
            .map(LessSafeKey::new)
            .map_err(|_| failed("clé d'association"))
    }
}

/// M ou N réduit à sa composante d'ordre premier : ses points de petit ordre s'annulent de toute façon
/// dans le secret commun, et laissés dans le message ils trahiraient 3 bits du condensé du code.
fn mask(point: &[u8; 32]) -> EdwardsPoint {
    CompressedEdwardsY(*point).decompress().expect("constante").mul_by_cofactor() * Scalar::from(8u8).invert()
}

/// Paquet : version 1, type (0 = message SPAKE2, 1 = informations), taille grand-boutiste.
fn send_packet(s: &mut impl Write, kind: u8, data: &[u8]) -> std::io::Result<()> {
    let mut out = vec![1, kind];
    out.extend((data.len() as u32).to_be_bytes());
    out.extend(data);
    s.write_all(&out)?;
    s.flush()
}

fn read_packet(s: &mut impl Read, kind: u8) -> Result<Vec<u8>, Error> {
    // Un code faux se voit ici : la TV ferme la connexion sans répondre.
    let refused = |_| failed("la télé a refusé l'association : vérifiez le code affiché");
    let mut head = [0u8; 6];
    s.read_exact(&mut head).map_err(refused)?;
    let len = u32::from_be_bytes([head[2], head[3], head[4], head[5]]) as usize;
    if head[0] != 1 || head[1] != kind || len == 0 || len > 2 * PEER_INFO_LEN {
        return Err(failed("réponse d'association inattendue"));
    }
    let mut data = vec![0; len];
    s.read_exact(&mut data).map_err(refused)?;
    Ok(data)
}

/// Échange authentifié des clés publiques, dans le tunnel TLS. `exported` lie le code à cette session.
fn exchange(s: &mut (impl Read + Write), role: Role, code: &str, exported: &[u8; 64], public_key: &str) -> Result<Vec<u8>, Error> {
    let spake = Spake::new(role, &[code.as_bytes(), exported].concat())?;
    send_packet(s, 0, &spake.msg).map_err(failed)?;
    let key = spake.finish(&read_packet(s, 0)?)?;

    let mut info = vec![0u8]; // clé publique RSA
    info.extend(public_key.as_bytes());
    info.resize(PEER_INFO_LEN, 0);
    // Une clé par association et un seul message par sens : le compteur reste à zéro.
    let nonce = || Nonce::assume_unique_for_key([0; 12]);
    key.seal_in_place_append_tag(nonce(), Aad::empty(), &mut info).map_err(|_| failed("chiffrement impossible"))?;
    send_packet(s, 1, &info).map_err(failed)?;
    let mut theirs = read_packet(s, 1)?;
    let plain = key
        .open_in_place(nonce(), Aad::empty(), &mut theirs)
        .map_err(|_| failed("la télé a refusé l'association : vérifiez le code affiché"))?;
    Ok(plain.to_vec())
}

/// Associe ce téléphone à la TV (« Associer l'appareil avec un code d'association »). Bloquant.
pub fn pair(host: &str, port: u16, code: &str, key_path: &Path) -> Result<(), Error> {
    pair_at(check_addr(host, port)?, code, key_path)
}

fn pair_at(addr: SocketAddr, code: &str, key_path: &Path) -> Result<(), Error> {
    let code: String = code.chars().filter(|c| !c.is_whitespace()).collect();
    if code.len() != 6 || !code.bytes().all(|b| b.is_ascii_digit()) {
        return Err(Error::Config("le code affiché par la télé a 6 chiffres".into()));
    }
    let key = load_key(key_path)?;
    let der = key.to_pkcs8_der().map_err(failed)?;
    let der = PrivatePkcs8KeyDer::from(der.as_bytes().to_vec());
    let pair = rcgen::KeyPair::from_pkcs8_der_and_sign_algo(&der, &rcgen::PKCS_RSA_SHA256).map_err(failed)?;
    let cert = rcgen::CertificateParams::default().self_signed(&pair).map_err(failed)?;
    let config = tls::adb_pairing_config(cert.der().clone(), PrivateKeyDer::Pkcs8(der))?;

    let mut tcp = TcpStream::connect_timeout(&addr, CONNECT_TIMEOUT).map_err(|_| Error::Offline)?;
    tcp.set_read_timeout(Some(PAIR_TIMEOUT)).map_err(failed)?;
    tcp.set_write_timeout(Some(PAIR_TIMEOUT)).map_err(failed)?;
    let mut conn = rustls::ClientConnection::new(Arc::new(config), ServerName::IpAddress(addr.ip().into()))
        .map_err(|e| Error::Tls(e.to_string()))?;
    while conn.is_handshaking() {
        conn.complete_io(&mut tcp).map_err(|e| Error::Tls(e.to_string()))?;
    }
    let exported = conn.export_keying_material([0u8; 64], b"adb-label\0", None).map_err(|e| Error::Tls(e.to_string()))?;
    exchange(&mut rustls::Stream::new(&mut conn, &mut tcp), Role::Client, &code, &exported, &android_pubkey(&key)).map(drop)
}

/// TV jointe par ADB.
pub struct Tv {
    device: ADBTcpDevice,
    pub model: String,
    /// Architectures acceptées, par ordre de préférence (« arm64-v8a,armeabi-v7a »).
    pub abis: Vec<String>,
    pub sdk: u32,
    /// Version de VIGYNOX déjà installée.
    pub installed: Option<String>,
}

fn adb_error(e: RustADBError) -> Error {
    match e {
        RustADBError::IOError(io) => match io.kind() {
            std::io::ErrorKind::ConnectionRefused | std::io::ErrorKind::NotConnected => Error::Offline,
            // Demande d'autorisation affichée sur la TV et pas encore acceptée.
            _ => Error::Unauthorized { html: false },
        },
        // TV en débogage sans fil qui ne connaît pas notre clé : à associer.
        RustADBError::TLSError(_) => Error::Unauthorized { html: false },
        e => failed(e),
    }
}

impl Tv {
    /// `Unauthorized` : à accepter sur la TV (port 5555) ou à associer (débogage sans fil). Bloquant.
    pub fn connect(host: &str, port: u16, key_path: &Path) -> Result<Self, Error> {
        let addr = check_addr(host, port)?;
        load_key(key_path)?; // adb_client en prendrait une au hasard, jamais reconnue ensuite
        // Sondage avec délai : la bibliothèque attendrait une adresse muette pendant des minutes.
        drop(TcpStream::connect_timeout(&addr, CONNECT_TIMEOUT).map_err(|_| Error::Offline)?);
        let device = ADBTcpDevice::new_with_custom_private_key(addr, key_path).map_err(adb_error)?;
        let mut tv = Self { device, model: String::new(), abis: Vec::new(), sdk: 0, installed: None };
        let info = tv.shell(&format!(
            "getprop ro.product.model; getprop ro.product.cpu.abilist; getprop ro.build.version.sdk; dumpsys package {PACKAGE} | grep -m1 versionName="
        ))?;
        let mut lines = info.lines().map(str::trim);
        tv.model = lines.next().unwrap_or_default().to_owned();
        tv.abis = lines.next().unwrap_or_default().split(',').map(str::to_owned).collect();
        tv.sdk = lines.next().and_then(|v| v.parse().ok()).unwrap_or(0);
        tv.installed = lines.next().and_then(|l| l.strip_prefix("versionName=")).map(str::to_owned);
        Ok(tv)
    }

    fn shell(&self, command: &str) -> Result<String, Error> {
        let mut out = Vec::new();
        self.device.shell_command(command, Some(&mut out), None).map_err(adb_error)?;
        Ok(String::from_utf8_lossy(&out).into_owned())
    }

    /// Installe ou met à jour l'app, puis donne les autorisations que beaucoup de TV n'affichent pas :
    /// fenêtre par-dessus l'image, notifications, mises à jour, pas de mise en veille.
    pub fn install(&self, apk: &Path) -> Result<(), Error> {
        self.device.install(&apk, None).map_err(|e| {
            let text = e.to_string();
            failed(if text.contains("UPDATE_INCOMPATIBLE") {
                "une version signée avec une autre clé est déjà installée sur la télé : désinstallez-la d'abord".to_owned()
            } else if text.contains("INSUFFICIENT_STORAGE") {
                "plus assez de place sur la télé".to_owned()
            } else {
                format!("la télé a refusé l'installation : {text}")
            })
        })?;
        for op in ["SYSTEM_ALERT_WINDOW", "REQUEST_INSTALL_PACKAGES"] {
            self.shell(&format!("appops set {PACKAGE} {op} allow"))?;
        }
        if self.sdk >= 33 {
            self.shell(&format!("pm grant {PACKAGE} android.permission.POST_NOTIFICATIONS"))?;
        }
        self.shell(&format!("cmd deviceidle whitelist +{PACKAGE}"))?;
        self.shell(&format!("am start -n {PACKAGE}/.MainActivity"))?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;

    #[test]
    fn spake_agrees_only_with_the_same_password() {
        let (a, b) = (Spake::new(Role::Client, b"123456x").unwrap(), Spake::new(Role::Server, b"123456x").unwrap());
        let seal = |k: &LessSafeKey| {
            let mut d = b"bonjour".to_vec();
            k.seal_in_place_append_tag(Nonce::assume_unique_for_key([0; 12]), Aad::empty(), &mut d).unwrap();
            d
        };
        assert_eq!(seal(&a.finish(&b.msg).unwrap()), seal(&b.finish(&a.msg).unwrap()));
        let c = Spake::new(Role::Server, b"654321x").unwrap();
        assert_ne!(seal(&a.finish(&c.msg).unwrap()), seal(&c.finish(&a.msg).unwrap()));
        assert!(a.finish(&[1; 5]).is_err());
    }

    #[test]
    fn only_local_addresses() {
        assert!(check_addr("192.168.1.20", 5555).is_ok());
        assert!(check_addr("8.8.8.8", 5555).is_err());
        assert!(check_addr("tele.local", 5555).is_err());
    }

    /// Côté TV d'une association : écoute, puis rend la clé publique reçue.
    fn tv_side(code: &'static str) -> (u16, std::thread::JoinHandle<Result<Vec<u8>, Error>>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let task = std::thread::spawn(move || {
            let cert = rcgen::generate_simple_self_signed(["tv".to_owned()]).unwrap();
            let key = PrivateKeyDer::Pkcs8(cert.signing_key.serialize_der().into());
            #[allow(deprecated)]
            let config = rustls::ServerConfig::builder_with_provider(Arc::new(rustls::crypto::ring::default_provider()))
                .with_protocol_versions(&[&rustls::version::TLS13])
                .unwrap()
                .with_no_client_auth()
                .with_single_cert(vec![cert.cert.der().clone()], key)
                .unwrap();
            let (mut tcp, _) = listener.accept().unwrap();
            let mut conn = rustls::ServerConnection::new(Arc::new(config)).unwrap();
            while conn.is_handshaking() {
                conn.complete_io(&mut tcp).map_err(failed)?;
            }
            let exported = conn.export_keying_material([0u8; 64], b"adb-label\0", None).unwrap();
            exchange(&mut rustls::Stream::new(&mut conn, &mut tcp), Role::Server, code, &exported, "tv")
        });
        (port, task)
    }

    #[test]
    fn pairs_with_the_right_code_only() {
        let dir = tempfile::tempdir().unwrap();
        let key = dir.path().join("adb_key");
        let (port, tv) = tv_side("123456");
        pair_at(SocketAddr::from(([127, 0, 0, 1], port)), "123 456", &key).unwrap();
        let received = tv.join().unwrap().unwrap();
        assert_eq!(received.len(), PEER_INFO_LEN);
        let sent = android_pubkey(&load_key(&key).unwrap());
        assert_eq!(received[0], 0);
        assert!(received[1..].starts_with(sent.as_bytes()), "clé relue identique après enregistrement");

        let (port, tv) = tv_side("123456");
        assert!(pair_at(SocketAddr::from(([127, 0, 0, 1], port)), "000000", &key).is_err());
        assert!(tv.join().unwrap().is_err());
    }

    /// Le vrai `adb pair` de Google contre notre côté TV : prouve que l'échange est celui d'Android.
    /// Ignoré sans `ADB=/chemin/adb`.
    #[test]
    fn google_adb_accepts_our_exchange() {
        let Ok(adb) = std::env::var("ADB") else { return };
        let (port, tv) = tv_side("424242");
        let out = std::process::Command::new(&adb).args(["pair", &format!("127.0.0.1:{port}"), "424242"]).output().unwrap();
        let received = tv.join().unwrap().unwrap();
        assert!(received[1..].starts_with(b"QAAAA"), "clé publique au format Android");
        println!("{}", String::from_utf8_lossy(&out.stdout));
    }

    /// Un vrai appareil Android en débogage réseau : `ADB_TV=ip:port`, et `ADB_APK` pour installer.
    #[test]
    fn real_device_connects_and_installs() {
        let Ok(addr) = std::env::var("ADB_TV") else { return };
        let addr: SocketAddr = addr.parse().unwrap();
        let key = std::path::PathBuf::from(std::env::var("ADB_KEY").unwrap());
        let tv = Tv::connect(&addr.ip().to_string(), addr.port(), &key).unwrap();
        println!("{} {:?} {} {:?}", tv.model, tv.abis, tv.sdk, tv.installed);
        assert!(tv.sdk >= 26);
        if let Ok(apk) = std::env::var("ADB_APK") {
            tv.install(Path::new(&apk)).unwrap();
            let again = Tv::connect(&addr.ip().to_string(), addr.port(), &key).unwrap();
            assert!(again.installed.is_some());
        }
    }
}
