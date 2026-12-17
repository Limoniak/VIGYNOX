//! Pilotage de Frigate, toujours à la demande de l'utilisateur : bascules, PTZ,
//! reviews vues, suppressions, exports, redémarrage.

use super::core::{core, run, CoreError};
use frigate_core::control::{self as ctl, valid_camera, valid_id, Method};
use frigate_core::Error;
use serde_json::json;

pub struct SwitchView {
    /// Commande Frigate (`detect`, `recordings`, `snapshots`…).
    pub command: String,
    pub enabled: bool,
}

/// État des bascules d'une caméra, dans l'ordre d'affichage. Absentes : non gérées par ce Frigate.
pub async fn camera_switches(server_id: i64, camera: String) -> Result<Vec<SwitchView>, CoreError> {
    let core = core()?;
    run(async move {
        let activity = core.conn(server_id)?.camera_activity().await?;
        let states = ctl::switch_states(&activity, &camera);
        Ok(ctl::SWITCHES
            .iter()
            .filter_map(|(cmd, _)| states.get(*cmd).map(|on| SwitchView { command: cmd.to_string(), enabled: *on }))
            .collect())
    })
    .await
}

/// Objets en mouvement d'une caméra, à l'instant.
pub struct CameraActivity {
    pub camera: String,
    pub labels: Vec<String>,
}

/// Objets en mouvement de chaque caméra (seules celles qui en ont).
pub async fn active_objects(server_id: i64) -> Result<Vec<CameraActivity>, CoreError> {
    let core = core()?;
    run(async move {
        let activity = core.conn(server_id)?.camera_activity().await?;
        Ok(ctl::active_labels(&activity).into_iter().map(|(camera, labels)| CameraActivity { camera, labels }).collect())
    })
    .await
}

pub async fn set_switch(server_id: i64, camera: String, command: String, enabled: bool) -> Result<(), CoreError> {
    let (topic, payload) = ctl::switch_command(&camera, &command, enabled)?;
    ws(server_id, topic, payload).await
}

pub struct PtzInfo {
    /// `pt`, `zoom`, `pt-r`, `zoom-r`, `zoom-a`, `pt-r-fov`, `focus`.
    pub features: Vec<String>,
    pub presets: Vec<String>,
}

/// Capacités PTZ (ONVIF). Vide si la caméra n'en a pas.
pub async fn ptz_info(server_id: i64, camera: String) -> Result<PtzInfo, CoreError> {
    check_camera(&camera)?;
    let core = core()?;
    run(async move {
        let v: serde_json::Value = core.conn(server_id)?.get_json(&format!("/api/{camera}/ptz/info")).await?;
        let strings = |k: &str| -> Vec<String> {
            v.get(k)
                .and_then(|a| a.as_array())
                .map(|a| a.iter().filter_map(|s| s.as_str().map(str::to_owned)).collect())
                .unwrap_or_default()
        };
        Ok(PtzInfo { features: strings("features"), presets: strings("presets") })
    })
    .await
}

/// `MOVE_UP`… `STOP`, ou `preset_<nom>`.
pub async fn ptz(server_id: i64, camera: String, command: String) -> Result<(), CoreError> {
    let (topic, payload) = ctl::ptz_command(&camera, &command)?;
    ws(server_id, topic, payload).await
}

/// Redémarre Frigate (réservé aux administrateurs Frigate).
pub async fn restart_frigate(server_id: i64) -> Result<(), CoreError> {
    ws(server_id, "restart".to_owned(), String::new()).await
}

async fn ws(server_id: i64, topic: String, payload: String) -> Result<(), CoreError> {
    let core = core()?;
    run(async move { core.conn(server_id)?.ws_send(&topic, &payload).await }).await
}

pub(crate) async fn write(server_id: i64, method: Method, path: String, body: serde_json::Value) -> Result<(), CoreError> {
    write_value(server_id, method, path, body).await.map(drop)
}

/// Comme `write`, en rendant la réponse JSON de Frigate.
pub(crate) async fn write_value(
    server_id: i64,
    method: Method,
    path: String,
    body: serde_json::Value,
) -> Result<serde_json::Value, CoreError> {
    let core = core()?;
    run(async move { core.conn(server_id)?.write_json(method, &path, &body).await }).await
}

pub(crate) fn check_camera(c: &str) -> Result<(), CoreError> {
    if valid_camera(c) { Ok(()) } else { Err(Error::Config("nom de caméra invalide".into()).into()) }
}

fn check_ids(ids: &[String]) -> Result<(), CoreError> {
    if !ids.is_empty() && ids.iter().all(|i| valid_id(i)) {
        Ok(())
    } else {
        Err(Error::Config("identifiant invalide".into()).into())
    }
}

/// Marque des reviews comme vues (ou non vues).
pub async fn set_reviewed(server_id: i64, ids: Vec<String>, reviewed: bool) -> Result<(), CoreError> {
    check_ids(&ids)?;
    write(server_id, Method::POST, "/api/reviews/viewed".into(), json!({ "ids": ids, "reviewed": reviewed })).await
}

/// Supprime des reviews et leurs médias (administrateurs Frigate).
pub async fn delete_reviews(server_id: i64, ids: Vec<String>) -> Result<(), CoreError> {
    check_ids(&ids)?;
    write(server_id, Method::POST, "/api/reviews/delete".into(), json!({ "ids": ids })).await
}

/// Supprime un objet suivi, sa capture et son clip (administrateurs Frigate).
pub async fn delete_event(server_id: i64, id: String) -> Result<(), CoreError> {
    check_ids(std::slice::from_ref(&id))?;
    write(server_id, Method::DELETE, format!("/api/events/{id}"), json!({})).await
}

/// Lance un export Frigate d'une plage d'enregistrement.
pub async fn create_export(server_id: i64, camera: String, start: f64, end: f64, name: String) -> Result<(), CoreError> {
    check_camera(&camera)?;
    if !(start.is_finite() && end.is_finite() && start < end) {
        return Err(Error::Config("plage invalide".into()).into());
    }
    let name = name.trim().chars().take(256).collect::<String>();
    let body = if name.is_empty() { json!({}) } else { json!({ "name": name }) };
    write(server_id, Method::POST, format!("/api/export/{camera}/start/{start:.0}/end/{end:.0}"), body).await
}

/// Enregistrement à la demande (bouton « Enregistrer » du direct) : événement manuel de Frigate, arrêté par
/// `end_manual_event` ou, faute de quoi, au bout de `max_seconds`. Rend l'identifiant de l'événement.
pub async fn start_manual_event(server_id: i64, camera: String, max_seconds: u32) -> Result<String, CoreError> {
    check_camera(&camera)?;
    let body = json!({ "duration": max_seconds.clamp(10, 3600), "include_recording": true });
    let v = write_value(server_id, Method::POST, format!("/api/events/{camera}/manual/create"), body).await?;
    v.get("event_id")
        .and_then(|i| i.as_str())
        .filter(|i| valid_id(i))
        .map(str::to_owned)
        .ok_or_else(|| Error::Config("Frigate n'a pas renvoyé l'identifiant de l'enregistrement".into()).into())
}

/// Arrête un enregistrement lancé par `start_manual_event`.
pub async fn end_manual_event(server_id: i64, event_id: String) -> Result<(), CoreError> {
    check_ids(std::slice::from_ref(&event_id))?;
    write(server_id, Method::PUT, format!("/api/events/{event_id}/end"), json!({})).await
}

pub async fn rename_export(server_id: i64, id: String, name: String) -> Result<(), CoreError> {
    check_ids(std::slice::from_ref(&id))?;
    let name = name.trim().chars().take(256).collect::<String>();
    if name.is_empty() {
        return Err(Error::Config("nom vide".into()).into());
    }
    write(server_id, Method::PATCH, format!("/api/export/{id}/rename"), json!({ "name": name })).await
}

pub async fn delete_exports(server_id: i64, ids: Vec<String>) -> Result<(), CoreError> {
    check_ids(&ids)?;
    write(server_id, Method::POST, "/api/exports/delete".into(), json!({ "ids": ids })).await
}
