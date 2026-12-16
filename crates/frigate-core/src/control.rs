//! Pilotage de Frigate, à la demande de l'utilisateur uniquement (jamais automatique) :
//! commandes WebSocket (bascules, PTZ, redémarrage) et écritures REST.
//!
//! Les commandes WebSocket passent par une connexion gardée ouverte par serveur, sous verrou :
//! l'ordre est garanti (un « STOP » PTZ ne doublera jamais le mouvement qu'il arrête).

use crate::net::ServerConn;
use crate::Error;
use futures_util::{FutureExt, SinkExt, StreamExt};
pub use reqwest::Method;
use reqwest_websocket::Message;
use std::collections::BTreeMap;
use std::time::Duration;

/// Bascules d'une caméra : nom de commande Frigate (`<cam>/<cmd>/set`) → clé d'état
/// dans `camera_activity[cam].config` (frigate/comms/dispatcher.py).
pub const SWITCHES: &[(&str, &str)] = &[
    ("enabled", "enabled"),
    ("detect", "detect"),
    ("recordings", "record"),
    ("snapshots", "snapshots"),
    ("audio", "audio"),
    ("review_alerts", "alerts"),
    ("review_detections", "detections"),
    ("ptz_autotracker", "autotracking"),
];

/// Commandes PTZ sans paramètre (frigate/ptz/onvif.py: OnvifCommandEnum).
pub const PTZ_MOVES: &[&str] = &["MOVE_UP", "MOVE_DOWN", "MOVE_LEFT", "MOVE_RIGHT", "ZOOM_IN", "ZOOM_OUT", "STOP"];

/// Noms de caméra Frigate : `[a-zA-Z0-9_-]`. Ils entrent dans des chemins et des topics.
pub fn valid_camera(s: &str) -> bool {
    !s.is_empty() && s.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
}

/// Ids Frigate (`1718000000.5-abc123`) : rien qui puisse changer un chemin.
pub fn valid_id(s: &str) -> bool {
    !s.is_empty() && s != "." && s != ".." && s.chars().all(|c| c.is_ascii_alphanumeric() || "._-".contains(c))
}

fn bad(what: &str) -> Error {
    Error::Config(format!("{what} invalide"))
}

/// Topic et payload d'une bascule, validés.
pub fn switch_command(camera: &str, command: &str, on: bool) -> Result<(String, String), Error> {
    if !valid_camera(camera) {
        return Err(bad("nom de caméra"));
    }
    if !SWITCHES.iter().any(|(c, _)| *c == command) {
        return Err(bad("commande"));
    }
    Ok((format!("{camera}/{command}/set"), if on { "ON" } else { "OFF" }.to_owned()))
}

/// Payload PTZ : un mouvement connu, ou `preset_<nom>` d'un preset annoncé par la caméra.
pub fn ptz_command(camera: &str, command: &str) -> Result<(String, String), Error> {
    if !valid_camera(camera) {
        return Err(bad("nom de caméra"));
    }
    let ok = PTZ_MOVES.contains(&command)
        || command
            .strip_prefix("preset_")
            .is_some_and(|p| !p.is_empty() && p.len() <= 64 && !p.chars().any(char::is_control));
    if !ok {
        return Err(bad("commande PTZ"));
    }
    Ok((format!("{camera}/ptz"), command.to_owned()))
}

impl ServerConn {
    /// `/ws`, avec un login Frigate puis un seul nouvel essai si la session a expiré.
    async fn open_ws(&self) -> Result<reqwest_websocket::WebSocket, Error> {
        match self.websocket("/ws").await {
            Err(Error::Unauthorized { .. }) => {
                self.ensure_session().await?;
                self.websocket("/ws").await
            }
            other => other,
        }
    }

    /// Envoie `{"topic","payload"}` sur la connexion de commande (ouverte au besoin).
    pub async fn ws_send(&self, topic: &str, payload: &str) -> Result<(), Error> {
        let text = serde_json::json!({ "topic": topic, "payload": payload }).to_string();
        let mut slot = self.control.lock().await;
        for attempt in 0..2 {
            if slot.is_none() {
                *slot = Some(self.open_ws().await?);
            }
            let ws = slot.as_mut().expect("ouverte ci-dessus");
            // Frigate diffuse tout à chaque client : vider ce qui attend, sans bloquer.
            while let Some(Some(msg)) = ws.next().now_or_never() {
                if msg.is_err() {
                    break;
                }
            }
            match tokio::time::timeout(Duration::from_secs(10), ws.send(Message::Text(text.clone()))).await {
                Ok(Ok(())) => return Ok(()),
                // Connexion fermée entre-temps : une seule reconnexion.
                Ok(Err(e)) if attempt == 0 => {
                    tracing::debug!("connexion de commande perdue : {e}");
                    *slot = None;
                }
                Ok(Err(e)) => return Err(e.into()),
                Err(_) => {
                    *slot = None;
                    return Err(Error::Offline);
                }
            }
        }
        Err(Error::Offline)
    }

    /// État des bascules de chaque caméra (`camera_activity`, envoyé en réponse à `onConnect`).
    pub async fn camera_activity(&self) -> Result<serde_json::Map<String, serde_json::Value>, Error> {
        let mut ws = self.open_ws().await?;
        ws.send(Message::Text(r#"{"topic":"onConnect","payload":""}"#.to_owned())).await?;
        let read = async {
            while let Some(msg) = ws.next().await {
                if let Message::Text(t) = msg? {
                    let env: crate::model::WsEnvelope = serde_json::from_str(&t)?;
                    if env.topic == "camera_activity" {
                        return env.decode().ok_or(Error::Config("camera_activity illisible".into()));
                    }
                }
            }
            Err(Error::Offline)
        };
        let out = tokio::time::timeout(Duration::from_secs(8), read).await.unwrap_or(Err(Error::Offline));
        let _ = ws.close(reqwest_websocket::CloseCode::Normal, None).await;
        out
    }

    /// POST/PATCH JSON. Un 2xx suffit : la réponse n'est pas lue.
    pub async fn write_json(&self, method: Method, path: &str, body: &serde_json::Value) -> Result<(), Error> {
        let bytes = serde_json::to_vec(body)?;
        self.send(method, path, move |r| {
            r.header(reqwest::header::CONTENT_TYPE, "application/json")
                .body(bytes.clone())
                .timeout(Duration::from_secs(20))
        })
        .await?;
        Ok(())
    }
}

/// `camera_activity[camera].config` → état de chaque bascule connue (absent si Frigate ne la donne pas).
pub fn switch_states(activity: &serde_json::Map<String, serde_json::Value>, camera: &str) -> BTreeMap<String, bool> {
    let config = activity.get(camera).and_then(|c| c.get("config"));
    SWITCHES
        .iter()
        .filter_map(|(cmd, key)| Some((cmd.to_string(), config?.get(*key)?.as_bool()?)))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn switch_commands_are_validated() {
        assert_eq!(switch_command("jardin", "detect", false).unwrap(), ("jardin/detect/set".into(), "OFF".into()));
        assert!(switch_command("../x", "detect", true).is_err());
        assert!(switch_command("jardin", "restart", true).is_err());
        assert!(switch_command("jardin", "motion_mask", true).is_err());
    }

    #[test]
    fn ptz_commands_are_validated() {
        assert_eq!(ptz_command("porte", "MOVE_UP").unwrap().0, "porte/ptz");
        assert!(ptz_command("porte", "preset_entrée").is_ok());
        assert!(ptz_command("porte", "preset_").is_err());
        assert!(ptz_command("porte", "move_relative_0.1_0.1").is_err());
        assert!(ptz_command("porte", "preset_a\nb").is_err());
    }

    #[test]
    fn switch_states_reads_frigate_keys() {
        let a: serde_json::Map<_, _> = serde_json::from_value(serde_json::json!({
            "jardin": { "config": { "detect": true, "record": false, "notifications_suspended": 0 } }
        }))
        .unwrap();
        let s = switch_states(&a, "jardin");
        assert_eq!(s.get("detect"), Some(&true));
        assert_eq!(s.get("recordings"), Some(&false));
        assert!(!s.contains_key("snapshots"));
        assert!(switch_states(&a, "autre").is_empty());
    }
}
