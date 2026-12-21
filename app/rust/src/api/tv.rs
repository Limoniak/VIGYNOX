//! Installation de l'app sur une Android TV depuis le téléphone (voir frigate_core::adb).

use super::core::{private_dir, CoreError, RUNTIME};
use frigate_core::adb::{self, Tv};
use frigate_core::Error;
use std::path::PathBuf;

pub struct TvView {
    pub model: String,
    /// Architectures, la préférée d'abord.
    pub abis: Vec<String>,
    /// Version de VIGYNOX déjà installée.
    pub installed: Option<String>,
}

/// Clé ADB de l'app : dossier privé, hors des sauvegardes.
fn key_path() -> Result<PathBuf, CoreError> {
    Ok(private_dir()?.join("adb_key"))
}

/// ADB est bloquant : hors des threads du runtime.
async fn blocking<T: Send + 'static>(f: impl FnOnce() -> Result<T, Error> + Send + 'static) -> Result<T, CoreError> {
    match RUNTIME.spawn_blocking(f).await {
        Ok(r) => r.map_err(CoreError::from),
        Err(e) => Err(CoreError::other(format!("connexion à la télé interrompue : {e}"))),
    }
}

/// Associe le téléphone avec le code à 6 chiffres du débogage sans fil.
pub async fn tv_pair(host: String, port: u16, code: String) -> Result<(), CoreError> {
    let key = key_path()?;
    blocking(move || adb::pair(&host, port, &code, &key)).await
}

/// `badCredentials` : demande à accepter sur la télé, ou association à faire.
pub async fn tv_connect(host: String, port: u16) -> Result<TvView, CoreError> {
    let key = key_path()?;
    blocking(move || {
        let tv = Tv::connect(&host, port, &key)?;
        Ok(TvView { model: tv.model, abis: tv.abis, installed: tv.installed })
    })
    .await
}

/// Installe l'APK, donne les autorisations utiles et ouvre l'app sur la télé.
pub async fn tv_install(host: String, port: u16, apk_path: String) -> Result<(), CoreError> {
    let key = key_path()?;
    blocking(move || Tv::connect(&host, port, &key)?.install(apk_path.as_ref())).await
}
