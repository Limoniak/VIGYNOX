//! Chiffrement des secrets des serveurs (AES-256-GCM).
//! La clé de 32 octets est générée et protégée par le Keystore Android, puis passée au
//! core au démarrage : elle n'est jamais écrite par le core.

use crate::Error;
use ring::aead::{Aad, LessSafeKey, Nonce, UnboundKey, AES_256_GCM, NONCE_LEN};

pub struct Vault {
    key: LessSafeKey,
}

impl Vault {
    pub fn new(raw_key: &[u8]) -> Result<Self, Error> {
        let key = UnboundKey::new(&AES_256_GCM, raw_key).map_err(|_| Error::Config("clé de chiffrement invalide".into()))?;
        Ok(Self { key: LessSafeKey::new(key) })
    }

    /// L'id du serveur sert de données associées : un bloc copié sur un autre serveur
    /// ne se déchiffre pas.
    pub fn seal(&self, server_id: i64, plain: &[u8]) -> Result<(Vec<u8>, Vec<u8>), Error> {
        let mut nonce = [0u8; NONCE_LEN];
        getrandom::fill(&mut nonce).map_err(|e| Error::Config(format!("aléa indisponible : {e}")))?;
        let mut data = plain.to_vec();
        self.key
            .seal_in_place_append_tag(Nonce::assume_unique_for_key(nonce), Aad::from(server_id.to_le_bytes()), &mut data)
            .map_err(|_| Error::Config("chiffrement impossible".into()))?;
        Ok((nonce.to_vec(), data))
    }

    pub fn open(&self, server_id: i64, nonce: &[u8], sealed: &[u8]) -> Result<Vec<u8>, Error> {
        let nonce = Nonce::try_assume_unique_for_key(nonce).map_err(|_| Error::Config("secret illisible".into()))?;
        let mut data = sealed.to_vec();
        let plain = self
            .key
            .open_in_place(nonce, Aad::from(server_id.to_le_bytes()), &mut data)
            .map_err(|_| Error::Config("secret illisible : clé différente ou données altérées".into()))?;
        Ok(plain.to_vec())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trip_and_tamper_detection() {
        let v = Vault::new(&[7u8; 32]).unwrap();
        let (nonce, sealed) = v.seal(1, b"motdepasse").unwrap();
        assert!(!sealed.windows(10).any(|w| w == b"motdepasse"), "en clair dans le bloc");
        assert_eq!(v.open(1, &nonce, &sealed).unwrap(), b"motdepasse");
        assert!(v.open(2, &nonce, &sealed).is_err(), "bloc déplacé sur un autre serveur");
        let mut bad = sealed.clone();
        bad[0] ^= 1;
        assert!(v.open(1, &nonce, &bad).is_err(), "bloc modifié");
        assert!(Vault::new(&[7u8; 32]).unwrap().open(1, &nonce, &sealed).is_ok());
        assert!(Vault::new(&[8u8; 32]).unwrap().open(1, &nonce, &sealed).is_err(), "autre clé");
        assert!(Vault::new(&[0u8; 16]).is_err(), "clé trop courte");
    }
}
