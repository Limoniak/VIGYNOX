//! Alertes : mode Maison / Absent / Nuit, simulation, et conseils contre les faux positifs.

use super::control::{check_camera, write};
use super::core::{core, run, CoreError};
use frigate_core::advice::{advise, Advice};
use frigate_core::control::Method;
use frigate_core::model::{Event, FrigateConfig};
use frigate_core::notify::{self, NotificationRequest};
use frigate_core::{query_string, realtime::now_ts, Error};
use serde_json::{json, Value};

fn local_time() -> chrono::NaiveTime {
    chrono::Local::now().time()
}

/// Mode en cours, heures de nuit comprises : 0 maison, 1 absent, 2 nuit.
pub async fn alert_mode() -> Result<u8, CoreError> {
    let core = core()?;
    run(async move { core.store.mode(local_time()).await }).await
}

pub async fn set_alert_mode(mode: u8) -> Result<(), CoreError> {
    let core = core()?;
    run(async move { core.store.set_mode(mode, local_time()).await }).await
}

/// Heures (`HH:MM`) où « maison » devient « nuit » tout seul ; absent : à la main.
pub async fn night_hours() -> Result<Option<(String, String)>, CoreError> {
    let core = core()?;
    run(async move { core.store.night_hours().await }).await
}

pub async fn set_night_hours(hours: Option<(String, String)>) -> Result<(), CoreError> {
    let core = core()?;
    run(async move { core.store.set_night_hours(hours).await }).await
}

/// Texte attendu par `Notifier.kt` ; l'image voyage à part.
pub(crate) fn notification_json(n: &NotificationRequest) -> String {
    json!({
        "id": n.android_id, "server": n.server_id, "review": n.review_id, "camera": n.camera, "title": n.title,
        "body": n.body, "link": n.deep_link, "update": n.update_only, "threat": n.threat_level.unwrap_or(0),
        "rule": n.rule_id, "ruleName": n.rule_name, "style": n.style, "start": n.start_time,
    })
    .to_string()
}

pub struct SimulatedAlert {
    /// À passer tel quel à la plateforme (`showAlert`).
    pub json: String,
    pub image: Option<Vec<u8>>,
    /// Pourquoi une vraie alerte n'aurait rien affiché ; absent si elle serait passée.
    pub muted: Option<String>,
}

/// Fabrique une alerte d'essai : mêmes règles, même présentation qu'une vraie.
pub async fn simulate_alert(server_id: i64, camera: String, label: String) -> Result<SimulatedAlert, CoreError> {
    check_camera(&camera)?;
    let core = core()?;
    run(async move {
        let conn = core.conn(server_id)?;
        let (n, muted) =
            notify::simulate(&conn, &core.store, &camera, &label, now_ts(), chrono::Local::now().naive_local()).await?;
        Ok(SimulatedAlert { json: notification_json(&n), image: n.image, muted })
    })
    .await
}

/// « Ce n'était rien » : marque la review vue et retient ses objets pour les conseils.
pub async fn mark_false_alarm(server_id: i64, review_id: String) -> Result<(), CoreError> {
    let core = core()?;
    run(async move { core.mark_false_alarm(server_id, &review_id).await }).await
}

/// Conseil pour un objet d'une caméra, d'après les alertes signalées (voir `frigate_core::advice`).
pub struct AdviceView {
    pub camera: String,
    pub label: String,
    pub false_count: u32,
    pub real_count: u32,
    /// Meilleur score des faux positifs, de 0 à 1.
    pub false_max: Option<f64>,
    pub current_threshold: f64,
    /// Seuil proposé et part des vraies détections qu'il aurait écartées.
    pub threshold: Option<f64>,
    pub threshold_loss: f64,
    /// Endroit où ils se répètent `[x1, y1, x2, y2]`, de 0 à 1, et part des vraies détections qui y passent.
    pub spot: Option<Vec<f64>>,
    pub spot_loss: f64,
}

/// Caméra qui a des zones, mais dont les alertes ne les exigent pas.
pub struct ZonelessCamera {
    pub camera: String,
    pub zones: Vec<String>,
}

pub struct FalseAlarmAdvice {
    pub items: Vec<AdviceView>,
    pub zoneless: Vec<ZonelessCamera>,
}

/// Seuil par défaut de Frigate (médiane des scores de l'objet).
const DEFAULT_THRESHOLD: f64 = 0.7;

fn threshold_of(config: &FrigateConfig, camera: &str, label: &str) -> f64 {
    let filter = config.cameras.get(camera).and_then(|c| c.objects.filters.get(label));
    filter.and_then(|f| f.threshold).unwrap_or(DEFAULT_THRESHOLD)
}

fn zoneless(config: &FrigateConfig) -> Vec<ZonelessCamera> {
    // Frigate accepte une liste ou un nom seul.
    let required = |v: &Value| v.as_array().is_some_and(|a| !a.is_empty()) || v.as_str().is_some_and(|s| !s.is_empty());
    config
        .cameras
        .iter()
        .filter(|(_, c)| c.enabled && !c.zones.is_empty() && !required(&c.review.alerts.required_zones))
        .map(|(name, c)| ZonelessCamera { camera: name.clone(), zones: c.zones.keys().cloned().collect() })
        .collect()
}

fn advice_view(a: Advice, config: &FrigateConfig) -> AdviceView {
    AdviceView {
        current_threshold: threshold_of(config, &a.camera, &a.label),
        false_count: a.false_count as u32,
        real_count: a.real_count as u32,
        false_max: a.false_max,
        threshold: a.threshold.map(|t| t.0),
        threshold_loss: a.threshold.map_or(0.0, |t| t.1),
        spot: a.spot.map(|s| s.0.to_vec()),
        spot_loss: a.spot.map_or(0.0, |s| s.1),
        camera: a.camera,
        label: a.label,
    }
}

/// Conseils d'après les alertes signalées et les 30 derniers jours de détections.
pub async fn false_alarm_advice(server_id: i64) -> Result<FalseAlarmAdvice, CoreError> {
    let core = core()?;
    run(async move {
        let alarms = core.store.false_alarms(server_id).await?;
        let config = core.config(server_id).await?;
        let mut pairs: Vec<_> = alarms.iter().map(|a| (a.camera.clone(), a.label.clone())).collect();
        pairs.sort();
        pairs.dedup();
        let mut recent = Vec::new();
        for (camera, label) in pairs {
            let query = query_string(&[
                ("cameras", camera),
                ("labels", label),
                ("after", format!("{:.0}", now_ts() - 30.0 * 86400.0)),
                ("limit", "200".to_owned()),
                ("include_thumbnails", "0".to_owned()),
            ]);
            recent.extend(core.conn(server_id)?.get_json::<Vec<Event>>(&format!("/api/events?{query}")).await?);
        }
        let items = advise(&alarms, &recent, |c, l| threshold_of(&config, c, l));
        Ok(FalseAlarmAdvice {
            items: items.into_iter().map(|a| advice_view(a, &config)).collect(),
            zoneless: zoneless(&config),
        })
    })
    .await
}

/// Oublie les alertes signalées pour cet objet et cette caméra.
pub async fn forget_false_alarms(server_id: i64, camera: String, label: String) -> Result<(), CoreError> {
    let core = core()?;
    run(async move { core.store.clear_false_alarms(server_id, &camera, &label).await }).await
}

fn check_label(label: &str) -> Result<(), CoreError> {
    let ok = !label.is_empty() && label.chars().all(|c| c.is_ascii_alphanumeric() || "_- ".contains(c));
    if ok { Ok(()) } else { Err(Error::Config("objet invalide".into()).into()) }
}

/// Écrit dans la config de Frigate et l'applique sans redémarrage (administrateurs).
async fn set_camera_config(server_id: i64, camera: &str, section: &str, value: Value) -> Result<(), CoreError> {
    let body = json!({
        "requires_restart": 0,
        "update_topic": format!("config/cameras/{camera}/{section}"),
        "config_data": { "cameras": { camera: { section: value } } },
    });
    write(server_id, Method::PUT, "/api/config/set".into(), body).await
}

/// Relève le seuil de détection d'un objet, puis oublie les alertes corrigées.
pub async fn set_object_threshold(server_id: i64, camera: String, label: String, threshold: f64) -> Result<(), CoreError> {
    check_camera(&camera)?;
    check_label(&label)?;
    if !(0.5..=0.99).contains(&threshold) {
        return Err(Error::Config("seuil entre 50 et 99 %".into()).into());
    }
    let value = json!({ "filters": { label.as_str(): { "threshold": threshold } } });
    set_camera_config(server_id, &camera, "objects", value).await?;
    forget_false_alarms(server_id, camera, label).await
}

/// Masque un endroit pour un seul type d'objet : Frigate l'ignore quand ses pieds sont dedans.
pub async fn add_object_mask(server_id: i64, camera: String, label: String, spot: Vec<f64>) -> Result<(), CoreError> {
    check_camera(&camera)?;
    check_label(&label)?;
    let [x1, y1, x2, y2] = spot[..] else {
        return Err(Error::Config("zone invalide".into()).into());
    };
    if !(spot.iter().all(|v| (0.0..=1.0).contains(v)) && x1 < x2 && y1 < y2) {
        return Err(Error::Config("zone invalide".into()).into());
    }
    let mask = json!({
        "friendly_name": "Fausses alertes (VIGYNOX)", "enabled": true,
        "coordinates": format!("{x1},{y1},{x2},{y1},{x2},{y2},{x1},{y2}"),
    });
    let id = format!("vigynox_{:.0}", now_ts());
    let value = json!({ "filters": { label.as_str(): { "mask": { id: mask } } } });
    set_camera_config(server_id, &camera, "objects", value).await?;
    forget_false_alarms(server_id, camera, label).await
}

/// N'alerte plus que pour les objets entrés dans ces zones.
pub async fn set_alert_zones(server_id: i64, camera: String, zones: Vec<String>) -> Result<(), CoreError> {
    check_camera(&camera)?;
    if zones.is_empty() || !zones.iter().all(|z| frigate_core::control::valid_id(z)) {
        return Err(Error::Config("zone invalide".into()).into());
    }
    set_camera_config(server_id, &camera, "review", json!({ "alerts": { "required_zones": zones } })).await
}

#[cfg(test)]
mod tests {
    #[test]
    fn zoneless_cameras_only() {
        let config = serde_json::from_value(serde_json::json!({ "cameras": {
            "a": { "zones": { "allee": {} } },
            "b": { "zones": { "allee": {} }, "review": { "alerts": { "required_zones": ["allee"] } } },
            "c": { "zones": { "allee": {} }, "review": { "alerts": { "required_zones": "allee" } } },
            "d": {},
        }}))
        .unwrap();
        assert_eq!(super::zoneless(&config).iter().map(|z| z.camera.as_str()).collect::<Vec<_>>(), ["a"]);
        assert_eq!(super::threshold_of(&config, "a", "person"), 0.7);
    }
}
