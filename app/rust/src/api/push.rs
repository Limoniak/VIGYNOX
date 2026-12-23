//! Réveil par Google (voir `frigate_core::push`). L'inscription elle-même passe par Kotlin.

use super::core::{core, run, CoreError};

pub struct PushView {
    pub server_id: i64,
    /// Google réveille bien ce téléphone.
    pub ok: bool,
    /// Frigate connaît ce téléphone, mais ne l'utilise qu'après un redémarrage.
    pub registered: bool,
    /// Dernier réveil, secondes Unix ; 0 : jamais.
    pub last: f64,
    pub error: Option<String>,
}

pub async fn push_states() -> Result<Vec<PushView>, CoreError> {
    let core = core()?;
    run(async move {
        let view = |(server_id, st): (i64, frigate_core::push::PushState)| PushView {
            server_id,
            ok: st.ok,
            registered: st.endpoint.is_some(),
            last: st.last,
            error: st.error,
        };
        Ok(core.push_states().await?.into_iter().map(view).collect())
    })
    .await
}

/// Notification d'essai, envoyée par Frigate à tous ses appareils inscrits.
pub async fn push_test(server_id: i64) -> Result<(), CoreError> {
    let core = core()?;
    run(async move { core.push_test(server_id).await }).await
}

/// Essai sans réveil : cherche la cause, rendue par `push_states`.
pub async fn push_diagnose(server_id: i64) -> Result<(), CoreError> {
    let core = core()?;
    run(async move { core.push_diagnose(server_id).await }).await
}

pub async fn restart_frigate(server_id: i64) -> Result<(), CoreError> {
    let core = core()?;
    run(async move { core.restart_frigate(server_id).await }).await
}
