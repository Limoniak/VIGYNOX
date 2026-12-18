//! Configuration d'une TV depuis le téléphone par QR code (voir frigate_core::pair).

use super::core::{core, run, CoreError};
use frigate_core::pair;
use std::sync::Mutex;

type Pending = tokio::task::JoinHandle<Result<i64, frigate_core::Error>>;
/// Écoute en cours sur la TV, et de quoi l'arrêter pendant qu'on l'attend.
static PENDING: Mutex<Option<Pending>> = Mutex::new(None);
static ABORT: Mutex<Option<tokio::task::AbortHandle>> = Mutex::new(None);

/// TV : commence l'écoute (5 min au plus) et rend le texte du QR code. Remplace une écoute en cours.
pub async fn pair_start() -> Result<String, CoreError> {
    pair_cancel();
    let core = core()?;
    let (qr, task) = run(async move { pair::listen(core, pair::LISTEN_TIMEOUT).await }).await?;
    *ABORT.lock().unwrap() = Some(task.abort_handle());
    *PENDING.lock().unwrap() = Some(task);
    Ok(qr)
}

/// TV : attend le serveur envoyé par le téléphone et rend son id.
pub async fn pair_wait() -> Result<i64, CoreError> {
    let task = PENDING.lock().unwrap().take().ok_or_else(|| CoreError::other("aucune configuration en cours"))?;
    match task.await {
        Ok(saved) => saved.map_err(CoreError::from),
        Err(_) => Err(CoreError::other("configuration annulée")),
    }
}

/// TV : arrête l'écoute (écran fermé).
#[flutter_rust_bridge::frb(sync)]
pub fn pair_cancel() {
    if let Some(abort) = ABORT.lock().unwrap().take() {
        abort.abort();
    }
    PENDING.lock().unwrap().take();
}

/// Téléphone : vérifie le QR code et rend l'adresse de la TV, à faire confirmer.
#[flutter_rust_bridge::frb(sync)]
pub fn pair_check(qr: String) -> Result<String, CoreError> {
    Ok(pair::parse_qr(&qr)?.addr.ip().to_string())
}

/// Téléphone : envoie le serveur, secrets compris (chiffrés), à la TV du QR code.
pub async fn pair_send(server_id: i64, qr: String) -> Result<(), CoreError> {
    let core = core()?;
    run(async move { pair::send(&core, server_id, &pair::parse_qr(&qr)?).await }).await
}
