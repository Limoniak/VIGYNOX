//! Structures Frigate (0.18 / 0.19), vérifiées contre le code source Frigate (branche dev, déc. 2026).
//! Tout champ inconnu est ignoré et tout champ optionnel a une valeur par défaut :
//! une nouvelle version de Frigate ne doit pas casser le parsing.

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

/// Chemin disque des médias dans le conteneur Frigate (frigate/const.py: BASE_DIR).
const MEDIA_BASE_DIR: &str = "/media/frigate";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Severity {
    Alert,
    Detection,
    #[serde(other)]
    Unknown,
}

/// Élément de `/api/review` et `after` des messages du topic `reviews`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Review {
    pub id: String,
    pub camera: String,
    pub start_time: f64,
    #[serde(default)]
    pub end_time: Option<f64>,
    pub severity: Severity,
    #[serde(default)]
    pub thumb_path: String,
    #[serde(default)]
    pub data: ReviewData,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct ReviewData {
    /// Identifiants des événements (tracked objects) de la review.
    #[serde(default)]
    pub detections: Vec<String>,
    /// Labels, éventuellement suffixés `-verified`.
    #[serde(default)]
    pub objects: Vec<String>,
    #[serde(default)]
    pub zones: Vec<String>,
    #[serde(default)]
    pub audio: Vec<String>,
    /// Résumé GenAI, publié plus tard avec `type: "genai"`.
    #[serde(default)]
    pub metadata: Option<GenAiMetadata>,
}

/// frigate/data_processing/post/types.py: ReviewMetadata.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct GenAiMetadata {
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default, rename = "shortSummary")]
    pub short_summary: Option<String>,
    #[serde(default)]
    pub scene: Option<String>,
    /// 0 normal, 1 suspect, 2 menace.
    #[serde(default)]
    pub potential_threat_level: Option<u8>,
}

impl Review {
    /// Labels objets et audio, sans le suffixe `-verified`, sans doublon.
    pub fn labels(&self) -> Vec<&str> {
        let mut out: Vec<&str> = self
            .data
            .objects
            .iter()
            .chain(&self.data.audio)
            .map(|o| o.strip_suffix("-verified").unwrap_or(o))
            .collect();
        out.sort_unstable();
        out.dedup();
        out
    }

    /// URL relative de la miniature (`/clips/review/thumb-….webp`).
    pub fn thumb_url_path(&self) -> Option<&str> {
        self.thumb_path
            .strip_prefix(MEDIA_BASE_DIR)
            .filter(|p| p.starts_with("/clips/"))
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ReviewMsgKind {
    New,
    Update,
    End,
    Genai,
    #[serde(other)]
    Unknown,
}

/// Payload du topic `reviews` (frigate/review/maintainer.py).
#[derive(Debug, Clone, Deserialize)]
pub struct ReviewMsg {
    #[serde(rename = "type")]
    pub kind: ReviewMsgKind,
    pub after: Review,
}

/// Enveloppe du WebSocket `/ws` : `{"topic": "...", "payload": "<json encodé en chaîne>"}`.
#[derive(Debug, Deserialize)]
pub struct WsEnvelope {
    pub topic: String,
    #[serde(default)]
    pub payload: serde_json::Value,
}

impl WsEnvelope {
    /// Décode le payload, qu'il soit une chaîne JSON (cas Frigate) ou un objet.
    pub fn decode<T: serde::de::DeserializeOwned>(&self) -> Option<T> {
        match &self.payload {
            serde_json::Value::String(s) => serde_json::from_str(s).ok(),
            v => serde_json::from_value(v.clone()).ok(),
        }
    }
}

/// `/api/events/{id}`.
#[derive(Debug, Clone, Deserialize)]
pub struct Event {
    pub id: String,
    pub label: String,
    pub camera: String,
    #[serde(default)]
    pub top_score: Option<f64>,
    #[serde(default)]
    pub data: EventData,
}

#[derive(Debug, Clone, Default, Deserialize)]
pub struct EventData {
    #[serde(default)]
    pub score: Option<f64>,
    #[serde(default)]
    pub top_score: Option<f64>,
    #[serde(default)]
    pub description: Option<String>,
}

impl Event {
    /// Meilleur score connu : `data.score` (actuel) ou `top_score` (ancien emplacement).
    pub fn best_score(&self) -> Option<f64> {
        [self.data.score, self.data.top_score, self.top_score]
            .into_iter()
            .flatten()
            .reduce(f64::max)
    }
}

/// Sous-ensemble de `/api/config` utile au viewer.
#[derive(Debug, Clone, Default, Deserialize)]
pub struct FrigateConfig {
    #[serde(default)]
    pub cameras: BTreeMap<String, CameraConfig>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct CameraConfig {
    #[serde(default = "yes")]
    pub enabled: bool,
    #[serde(default)]
    pub live: LiveConfig,
    #[serde(default)]
    pub zones: BTreeMap<String, serde_json::Value>,
    #[serde(default)]
    pub ui: UiConfig,
    #[serde(default)]
    pub objects: ObjectsConfig,
}

#[derive(Debug, Clone, Default, Deserialize)]
pub struct ObjectsConfig {
    /// Objets suivis (labels possibles des reviews).
    #[serde(default)]
    pub track: Vec<String>,
}

#[derive(Debug, Clone, Default, Deserialize)]
pub struct LiveConfig {
    /// Libellé affiché → nom du flux go2rtc, dans l'ordre déclaré (le premier est celui par défaut).
    #[serde(default)]
    pub streams: serde_json::Map<String, serde_json::Value>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct UiConfig {
    #[serde(default)]
    pub order: i64,
    #[serde(default = "yes")]
    pub dashboard: bool,
}

impl Default for UiConfig {
    fn default() -> Self {
        Self { order: 0, dashboard: true }
    }
}

fn yes() -> bool {
    true
}

impl CameraConfig {
    /// Flux go2rtc à lire : le premier déclaré, sinon le nom de la caméra (comportement Frigate).
    pub fn default_stream<'a>(&'a self, camera: &'a str) -> &'a str {
        self.live.streams.values().next().and_then(serde_json::Value::as_str).unwrap_or(camera)
    }
}

/// Sous-ensemble de `/api/stats` (frigate/stats/util.py).
#[derive(Debug, Clone, Default, Deserialize)]
pub struct Stats {
    #[serde(default)]
    pub cameras: BTreeMap<String, CameraStats>,
    #[serde(default)]
    pub detectors: BTreeMap<String, DetectorStats>,
    #[serde(default)]
    pub service: ServiceStats,
    /// Formes variables selon le matériel : laissées brutes pour l'écran Santé.
    #[serde(default)]
    pub cpu_usages: serde_json::Value,
    #[serde(default)]
    pub gpu_usages: serde_json::Value,
}

#[derive(Debug, Clone, Default, Deserialize)]
pub struct CameraStats {
    #[serde(default)]
    pub camera_fps: f64,
    #[serde(default)]
    pub process_fps: f64,
    #[serde(default)]
    pub detection_fps: f64,
    #[serde(default)]
    pub detection_enabled: Option<bool>,
}

impl CameraStats {
    pub fn online(&self) -> bool {
        self.camera_fps > 0.0
    }
}

#[derive(Debug, Clone, Default, Deserialize)]
pub struct DetectorStats {
    /// Millisecondes.
    #[serde(default)]
    pub inference_speed: f64,
}

#[derive(Debug, Clone, Default, Deserialize)]
pub struct ServiceStats {
    #[serde(default)]
    pub uptime: u64,
    #[serde(default)]
    pub version: String,
    #[serde(default)]
    pub storage: BTreeMap<String, Storage>,
    /// Dernière version publiée (« disabled » ou absente si la vérification est coupée).
    #[serde(default)]
    pub latest_version: Option<String>,
    /// Le disque ne permet pas de garder les enregistrements aussi longtemps que configuré.
    #[serde(default)]
    pub retention_unmet: bool,
}

/// Mio. `/dev/shm` a une autre forme : tous les champs sont optionnels.
#[derive(Debug, Clone, Default, Deserialize)]
pub struct Storage {
    #[serde(default)]
    pub total: Option<f64>,
    #[serde(default)]
    pub used: Option<f64>,
    #[serde(default)]
    pub free: Option<f64>,
}
