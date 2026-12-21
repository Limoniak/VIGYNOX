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
    pub has_been_reviewed: bool,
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
    /// Noms reconnus (visages, plaques), sans les attributs comme « amazon ».
    #[serde(default)]
    pub sub_labels: Vec<String>,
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
        media_url_path(&self.thumb_path, "/clips/")
    }
}

/// Nom français d'un objet ou d'un son de Frigate, pour l'affichage seulement
/// (filtres et règles gardent le nom de Frigate). Inconnu : le nom, `_` en espaces.
pub fn label_name(label: &str) -> String {
    let label = label.trim_end_matches("-verified");
    let fr = match label {
        "person" => "personne",
        "face" => "visage",
        "license_plate" => "plaque",
        "car" => "voiture",
        "motorcycle" => "moto",
        "bicycle" => "vélo",
        "truck" => "camion",
        "boat" => "bateau",
        "package" => "colis",
        "dog" => "chien",
        "cat" => "chat",
        "bird" => "oiseau",
        "horse" => "cheval",
        "sheep" => "mouton",
        "cow" => "vache",
        "bear" => "ours",
        "deer" => "cerf",
        "fox" => "renard",
        "rabbit" => "lapin",
        "raccoon" => "raton laveur",
        "squirrel" => "écureuil",
        "umbrella" => "parapluie",
        "waste_bin" => "poubelle",
        "robot_lawnmower" => "robot tondeuse",
        "manual" => "enregistrement manuel",
        "speech" => "parole",
        "bark" => "aboiement",
        "scream" | "yell" => "cri",
        "crying" | "baby_cry" => "pleurs",
        "fire_alarm" => "alarme incendie",
        "smoke_detector" => "détecteur de fumée",
        "glass" => "verre brisé",
        "doorbell" => "sonnette",
        "car_alarm" => "alarme de voiture",
        other => return other.replace('_', " "),
    };
    fr.to_owned()
}

/// Chemin disque Frigate → chemin servi par nginx, s'il est sous `prefix` (`/clips/`, `/exports/`).
pub fn media_url_path<'a>(disk_path: &'a str, prefix: &str) -> Option<&'a str> {
    disk_path
        .strip_prefix(MEDIA_BASE_DIR)
        .filter(|p| p.starts_with(prefix) && !p.contains(".."))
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

/// `/api/events/{id}`, `/api/events`, `/api/event_ids`, `/api/events/search`.
#[derive(Debug, Clone, Deserialize)]
pub struct Event {
    pub id: String,
    pub label: String,
    pub camera: String,
    #[serde(default)]
    pub sub_label: Option<String>,
    #[serde(default)]
    pub start_time: f64,
    #[serde(default)]
    pub end_time: Option<f64>,
    #[serde(default)]
    pub zones: Vec<String>,
    #[serde(default)]
    pub has_snapshot: bool,
    #[serde(default)]
    pub has_clip: bool,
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
    /// `[x, y, largeur, hauteur]`, de 0 à 1.
    #[serde(default, rename = "box")]
    pub bbox: Option<[f64; 4]>,
}

impl Event {
    /// Score que Frigate compare à `threshold` : la médiane suivie, pas celle de la meilleure image.
    pub fn threshold_score(&self) -> Option<f64> {
        self.data.top_score.or(self.top_score).or(self.data.score)
    }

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
    #[serde(default)]
    pub camera_groups: BTreeMap<String, CameraGroup>,
    #[serde(default)]
    pub classification: ClassificationConfig,
    #[serde(default)]
    pub face_recognition: Toggle,
}

/// `classification.custom` : modèles de classification personnalisés (nom → réglages).
#[derive(Debug, Clone, Default, Deserialize)]
pub struct ClassificationConfig {
    #[serde(default)]
    pub custom: BTreeMap<String, serde_json::Value>,
}

#[derive(Debug, Clone, Default, Deserialize)]
pub struct Toggle {
    #[serde(default)]
    pub enabled: bool,
}

/// Groupe de caméras de l'interface Frigate. `cameras` : liste, ou chaîne seule.
#[derive(Debug, Clone, Default, Deserialize)]
pub struct CameraGroup {
    #[serde(default)]
    pub cameras: serde_json::Value,
    #[serde(default)]
    pub icon: String,
    #[serde(default)]
    pub order: i64,
}

impl CameraGroup {
    pub fn camera_names(&self) -> Vec<String> {
        match &self.cameras {
            serde_json::Value::String(s) => s.split(',').map(|c| c.trim().to_owned()).filter(|c| !c.is_empty()).collect(),
            serde_json::Value::Array(a) => a.iter().filter_map(|v| v.as_str().map(str::to_owned)).collect(),
            _ => Vec::new(),
        }
    }
}

/// `/api/exports` (frigate/api/defs/response/export_response.py).
#[derive(Debug, Clone, Deserialize)]
pub struct Export {
    pub id: String,
    pub camera: String,
    #[serde(default)]
    pub name: String,
    /// Secondes Unix (laissé brut : peewee peut aussi renvoyer une date texte, à vérifier).
    #[serde(default)]
    pub date: serde_json::Value,
    #[serde(default)]
    pub video_path: String,
    #[serde(default)]
    pub thumb_path: String,
    #[serde(default)]
    pub in_progress: bool,
    /// Dossier (« case ») de l'export ; clé selon la sérialisation peewee (à vérifier).
    #[serde(default, alias = "export_case_id")]
    pub export_case: Option<String>,
}

/// `/api/<camera>/recordings/summary` : jours les plus récents d'abord.
#[derive(Debug, Clone, Deserialize)]
pub struct RecordingDay {
    /// `AAAA-MM-JJ` dans le fuseau demandé.
    pub day: String,
    #[serde(default)]
    pub events: u32,
    #[serde(default)]
    pub hours: Vec<RecordingHour>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct RecordingHour {
    /// `HH`.
    pub hour: String,
    #[serde(default)]
    pub events: Option<u32>,
    /// Secondes enregistrées dans l'heure.
    #[serde(default)]
    pub duration: f64,
}

#[derive(Debug, Clone, Deserialize)]
pub struct CameraConfig {
    #[serde(default = "yes")]
    pub enabled: bool,
    /// Nom d'affichage (Frigate récent) ; absent ou vide : le nom de la caméra.
    #[serde(default)]
    pub friendly_name: Option<String>,
    #[serde(default)]
    pub live: LiveConfig,
    #[serde(default)]
    pub zones: BTreeMap<String, serde_json::Value>,
    #[serde(default)]
    pub ui: UiConfig,
    #[serde(default)]
    pub objects: ObjectsConfig,
    #[serde(default)]
    pub review: ReviewSettings,
}

#[derive(Debug, Clone, Default, Deserialize)]
pub struct ReviewSettings {
    #[serde(default)]
    pub alerts: AlertSettings,
}

#[derive(Debug, Clone, Default, Deserialize)]
pub struct AlertSettings {
    /// Zones exigées pour une alerte : liste, ou nom seul.
    #[serde(default)]
    pub required_zones: serde_json::Value,
}

#[derive(Debug, Clone, Default, Deserialize)]
pub struct ObjectsConfig {
    /// Objets suivis (labels possibles des reviews).
    #[serde(default)]
    pub track: Vec<String>,
    /// Objet → réglages ; seul `threshold` est lu.
    #[serde(default)]
    pub filters: BTreeMap<String, ObjectFilter>,
}

#[derive(Debug, Clone, Default, Deserialize)]
pub struct ObjectFilter {
    #[serde(default)]
    pub threshold: Option<f64>,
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
    /// Images que la détection n'a pas pu traiter (détecteur saturé).
    #[serde(default)]
    pub skipped_fps: f64,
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

#[cfg(test)]
mod tests {
    #[test]
    fn labels_are_named_in_french() {
        assert_eq!(super::label_name("person"), "personne");
        assert_eq!(super::label_name("person-verified"), "personne");
        assert_eq!(super::label_name("license_plate"), "plaque");
        assert_eq!(super::label_name("ups"), "ups");
        assert_eq!(super::label_name("garden_gnome"), "garden gnome");
    }

    use super::*;

    #[test]
    fn camera_group_accepts_list_or_string() {
        let g: FrigateConfig = serde_json::from_value(serde_json::json!({
            "camera_groups": {
                "avant": { "cameras": ["porte", "allee"], "icon": "LuCar", "order": 1 },
                "seul": { "cameras": "jardin" }
            }
        }))
        .unwrap();
        assert_eq!(g.camera_groups["avant"].camera_names(), ["porte", "allee"]);
        assert_eq!(g.camera_groups["seul"].camera_names(), ["jardin"]);
    }

    #[test]
    fn media_paths_stay_under_their_prefix() {
        assert_eq!(media_url_path("/media/frigate/exports/a.mp4", "/exports/"), Some("/exports/a.mp4"));
        assert_eq!(media_url_path("/media/frigate/clips/a.webp", "/exports/"), None);
        assert_eq!(media_url_path("/media/frigate/exports/../config.yml", "/exports/"), None);
        assert_eq!(media_url_path("/etc/passwd", "/exports/"), None);
    }
}
