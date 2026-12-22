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

/// Silence après lequel la connexion des commandes est fermée.
#[cfg(not(test))]
const CONTROL_IDLE: Duration = Duration::from_secs(30);
#[cfg(test)]
const CONTROL_IDLE: Duration = Duration::from_millis(300);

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
        let mut guard = self.control.lock().await;
        let (slot, sent) = &mut *guard;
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
                Ok(Ok(())) => {
                    *sent += 1;
                    let (last, control) = (*sent, self.control.clone());
                    // Gardée le temps d'une suite de commandes (PTZ) : oubliée ouverte, elle recevrait tout, écran éteint compris.
                    tokio::spawn(async move {
                        tokio::time::sleep(CONTROL_IDLE).await;
                        let mut guard = control.lock().await;
                        if guard.1 == last {
                            guard.0 = None;
                        }
                    });
                    return Ok(());
                }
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

    /// Requête JSON d'écriture. Renvoie le corps JSON de la réponse (`null` s'il est vide ou non JSON).
    pub async fn write_json(&self, method: Method, path: &str, body: &serde_json::Value) -> Result<serde_json::Value, Error> {
        self.write_json_within(method, path, body, Duration::from_secs(20)).await
    }

    /// Comme `write_json`, pour une action longue côté Frigate (génération d'exemples).
    pub async fn write_json_within(
        &self,
        method: Method,
        path: &str,
        body: &serde_json::Value,
        timeout: Duration,
    ) -> Result<serde_json::Value, Error> {
        let bytes = serde_json::to_vec(body)?;
        let resp = self
            .send(method, path, move |r| {
                r.header(reqwest::header::CONTENT_TYPE, "application/json")
                    .body(bytes.clone())
                    .timeout(timeout)
            })
            .await?;
        let raw = crate::net::read_limited(resp, 4 << 20).await?;
        Ok(serde_json::from_slice(&raw).unwrap_or(serde_json::Value::Null))
    }

    /// Enregistre le fichier de configuration YAML (Frigate le valide avant d'écrire), puis redémarre si demandé.
    pub async fn save_config(&self, yaml: &str, restart: bool) -> Result<(), Error> {
        let path = format!("/api/config/save?save_option={}", if restart { "restart" } else { "saveonly" });
        let body = yaml.as_bytes().to_vec();
        let resp = self
            .send(Method::POST, &path, move |r| {
                r.header(reqwest::header::CONTENT_TYPE, "text/plain").body(body.clone()).timeout(Duration::from_secs(30))
            })
            .await?;
        crate::net::read_limited(resp, 1 << 20).await.map(drop)
    }

    /// Envoi d'un fichier en `multipart/form-data` (champ `file`), ex. photo d'un visage.
    pub async fn upload(&self, path: &str, file_name: &str, mime: &str, data: Vec<u8>) -> Result<(), Error> {
        let (file_name, mime) = (file_name.to_owned(), mime.to_owned());
        self.send(Method::POST, path, move |r| {
            // Un formulaire ne se clone pas : on le refait à chaque tentative.
            let part = reqwest::multipart::Part::bytes(data.clone()).file_name(file_name.clone());
            let part = part.mime_str(&mime).unwrap_or_else(|_| reqwest::multipart::Part::bytes(data.clone()));
            r.multipart(reqwest::multipart::Form::new().part("file", part)).timeout(Duration::from_secs(60))
        })
        .await?;
        Ok(())
    }
}

/// Segment de chemin sûr pour un nom venu de Frigate ou de l'utilisateur (visage, modèle, fichier) :
/// refuse `.`, `..`, `/`, `\\` et les caractères de contrôle, puis encode le reste en pourcentage.
pub fn segment(s: &str) -> Result<String, Error> {
    if s.is_empty() || s == "." || s == ".." || s.len() > 255 || s.chars().any(|c| c == '/' || c == '\\' || c.is_control()) {
        return Err(bad("nom"));
    }
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || b"-._~".contains(&b) {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    Ok(out)
}

/// `camera_activity[camera].config` → état de chaque bascule connue (absent si Frigate ne la donne pas).
pub fn switch_states(activity: &serde_json::Map<String, serde_json::Value>, camera: &str) -> BTreeMap<String, bool> {
    let config = activity.get(camera).and_then(|c| c.get("config"));
    SWITCHES
        .iter()
        .filter_map(|(cmd, key)| Some((cmd.to_string(), config?.get(*key)?.as_bool()?)))
        .collect()
}

/// Objets en mouvement de chaque caméra (`camera_activity[camera].objects`), sans les immobiles,
/// comme l'interface de Frigate. Libellés triés, sans doublon ni suffixe `-verified`.
pub fn active_labels(activity: &serde_json::Map<String, serde_json::Value>) -> BTreeMap<String, Vec<String>> {
    activity
        .iter()
        .map(|(camera, status)| {
            let mut labels: Vec<String> = status
                .get("objects")
                .and_then(|o| o.as_array())
                .into_iter()
                .flatten()
                .filter(|o| !o.get("stationary").and_then(|s| s.as_bool()).unwrap_or(false))
                .filter_map(|o| o.get("label")?.as_str())
                .map(|l| l.trim_end_matches("-verified").to_owned())
                .collect();
            labels.sort();
            labels.dedup();
            (camera.clone(), labels)
        })
        .filter(|(_, labels)| !labels.is_empty())
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn active_labels_skip_stationary_objects() {
        let activity = serde_json::json!({
            "porte": {"objects": [
                {"label": "person", "stationary": false},
                {"label": "person-verified", "stationary": false},
                {"label": "car", "stationary": true},
                {"label": "dog"}
            ]},
            "cour": {"objects": [{"label": "car", "stationary": true}]},
            "garage": {"config": {}}
        });
        let out = active_labels(activity.as_object().unwrap());
        assert_eq!(out.len(), 1);
        assert_eq!(out["porte"], ["dog", "person"]);
    }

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
    fn segments_are_encoded_and_cannot_escape() {
        assert_eq!(segment("Alice_B").unwrap(), "Alice_B");
        assert_eq!(segment("Jean Pierre").unwrap(), "Jean%20Pierre");
        assert_eq!(segment("é").unwrap(), "%C3%A9");
        assert_eq!(segment("a%2F").unwrap(), "a%252F");
        for bad in ["", ".", "..", "a/b", "a\\b", "a\nb"] {
            assert!(segment(bad).is_err(), "{bad:?}");
        }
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
