//! Configuration TLS par serveur.
//! - Sans épinglage : racines publiques Mozilla (webpki-roots), vérification complète.
//! - Avec épinglage (URL locale uniquement) : seul le certificat dont le SHA-256 correspond
//!   est accepté, pour le certificat auto-signé de Frigate. Remplace toute option « accepter
//!   un certificat invalide », qui n'existe pas dans cette application.
//!   L'URL distante n'est jamais épinglée : son certificat (Let's Encrypt via Pangolin)
//!   change à chaque renouvellement et l'épingle couperait l'accès tous les 60 à 90 jours.

use crate::{Error, ct_eq};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::crypto::{CryptoProvider, verify_tls12_signature, verify_tls13_signature};
use rustls::{ClientConfig, DigitallySignedStruct, RootCertStore, SignatureScheme};
use rustls_pki_types::pem::PemObject;
use rustls_pki_types::{CertificateDer, PrivateKeyDer, ServerName, UnixTime};
use sha2::{Digest, Sha256};
use std::sync::{Arc, Mutex};

pub type Pin = [u8; 32];

// shortcut: ring n'a pas l'échange de clés post-quantique ; aws-lc-rs l'a mais demande
// cmake + NDK pour Android. À basculer quand la chaîne de build Android sera en place.
#[allow(deprecated)]
fn provider() -> Arc<CryptoProvider> {
    Arc::new(rustls::crypto::ring::default_provider())
}

/// `pin` : empreinte attendue. `identity_pem` : certificat client + clé privée (mTLS), en PEM.
pub fn client_config(pin: Option<Pin>, identity_pem: Option<&str>) -> Result<ClientConfig, Error> {
    let provider = provider();
    let builder = ClientConfig::builder_with_provider(provider.clone())
        .with_safe_default_protocol_versions()
        .map_err(|e| Error::Tls(e.to_string()))?;
    let builder = match pin {
        Some(pin) => builder
            .dangerous()
            .with_custom_certificate_verifier(Arc::new(PinnedVerifier { pin: Some(pin), seen: None, provider })),
        None => builder.with_root_certificates(RootCertStore {
            roots: webpki_roots::TLS_SERVER_ROOTS.to_vec(),
        }),
    };
    let Some(pem) = identity_pem else {
        return Ok(builder.with_no_client_auth());
    };
    let certs = CertificateDer::pem_slice_iter(pem.as_bytes())
        .collect::<Result<Vec<_>, _>>()
        .map_err(|e| Error::Tls(format!("certificat client illisible : {e}")))?;
    if certs.is_empty() {
        return Err(Error::Tls("aucun certificat client dans le PEM".into()));
    }
    let key = PrivateKeyDer::from_pem_slice(pem.as_bytes())
        .map_err(|e| Error::Tls(format!("clé privée client illisible : {e}")))?;
    builder
        .with_client_auth_cert(certs, key)
        .map_err(|e| Error::Tls(e.to_string()))
}

/// Configuration qui accepte n'importe quel certificat et note son empreinte.
/// Sert uniquement à afficher l'empreinte à l'utilisateur avant qu'il ne l'épingle :
/// aucun secret n'est envoyé avec ce client.
pub(crate) fn recording_config() -> (ClientConfig, Arc<Mutex<Option<Pin>>>) {
    let provider = provider();
    let seen = Arc::new(Mutex::new(None));
    let verifier = PinnedVerifier { pin: None, seen: Some(seen.clone()), provider: provider.clone() };
    let cfg = ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .expect("versions TLS par défaut")
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(verifier))
        .with_no_client_auth();
    (cfg, seen)
}

/// Association ADB (`adb.rs`) : aucun des deux côtés n'a de certificat connu d'avance. C'est l'échange
/// SPAKE2, lié à cette session TLS, qui prouve que la TV connaît le code affiché.
pub(crate) fn adb_pairing_config(cert: CertificateDer<'static>, key: PrivateKeyDer<'static>) -> Result<ClientConfig, Error> {
    let provider = provider();
    let verifier = PinnedVerifier { pin: None, seen: Some(Arc::default()), provider: provider.clone() };
    ClientConfig::builder_with_provider(provider)
        .with_protocol_versions(&[&rustls::version::TLS13])
        .map_err(|e| Error::Tls(e.to_string()))?
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(verifier))
        .with_client_auth_cert(vec![cert], key)
        .map_err(|e| Error::Tls(e.to_string()))
}

pub fn parse_pin(hex_pin: &str) -> Result<Pin, Error> {
    let cleaned: String = hex_pin.chars().filter(|c| *c != ':').collect();
    hex::decode(cleaned)
        .ok()
        .and_then(|v| v.try_into().ok())
        .ok_or_else(|| Error::Tls("empreinte SHA-256 invalide".into()))
}

#[derive(Debug)]
struct PinnedVerifier {
    pin: Option<Pin>,
    seen: Option<Arc<Mutex<Option<Pin>>>>,
    provider: Arc<CryptoProvider>,
}

impl ServerCertVerifier for PinnedVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp: &[u8],
        _now: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        let got: Pin = Sha256::digest(end_entity.as_ref()).into();
        if let Some(seen) = &self.seen {
            *seen.lock().unwrap() = Some(got);
            return Ok(ServerCertVerified::assertion());
        }
        match self.pin {
            Some(pin) if ct_eq(&pin, &got) => Ok(ServerCertVerified::assertion()),
            _ => Err(rustls::Error::InvalidCertificate(
                rustls::CertificateError::ApplicationVerificationFailure,
            )),
        }
    }

    // La signature de la poignée de main reste vérifiée : le serveur prouve qu'il détient
    // la clé privée du certificat épinglé.
    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        verify_tls12_signature(message, cert, dss, &self.provider.signature_verification_algorithms)
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        verify_tls13_signature(message, cert, dss, &self.provider.signature_verification_algorithms)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.provider.signature_verification_algorithms.supported_schemes()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pin_parsing() {
        let hex64 = "ab".repeat(32);
        assert_eq!(parse_pin(&hex64).unwrap(), [0xab; 32]);
        let colons = vec!["AB"; 32].join(":");
        assert_eq!(parse_pin(&colons).unwrap(), [0xab; 32]);
        assert!(parse_pin("abcd").is_err());
        assert!(parse_pin(&"zz".repeat(32)).is_err());
    }

    #[test]
    fn bad_identity_is_rejected() {
        assert!(client_config(None, Some("pas un pem")).is_err());
        assert!(client_config(None, None).is_ok());
        assert!(client_config(Some([0; 32]), None).is_ok());
    }
}
