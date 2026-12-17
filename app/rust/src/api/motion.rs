//! Vue Mouvement (activité, images à un instant, recherche de mouvement) et vue debug.

use super::control::{check_camera, write_value};
use super::core::{core, run, CoreError};
use frigate_core::control::{segment, Method};
use frigate_core::{query_string, Error};
use serde_json::json;

pub struct MotionPoint {
    pub camera: String,
    /// Secondes Unix (début du pas).
    pub time: f64,
    /// 0–100, normalisé par Frigate heure par heure.
    pub motion: f64,
}

/// Activité de mouvement de toutes les caméras entre `after` et `before`, par pas de `scale` secondes.
/// `camera` : une seule caméra (Frigate filtre), sinon toutes.
pub async fn motion_activity(
    server_id: i64,
    after: f64,
    before: f64,
    scale: u32,
    camera: Option<String>,
) -> Result<Vec<MotionPoint>, CoreError> {
    if let Some(c) = &camera {
        super::control::check_camera(c)?;
    }
    let core = core()?;
    run(async move {
        let q = query_string(&[
            ("after", after.to_string()),
            ("before", before.to_string()),
            ("scale", scale.clamp(1, 3600).to_string()),
            ("cameras", camera.unwrap_or_else(|| "all".into())),
        ]);
        let rows: Vec<serde_json::Value> = core.conn(server_id)?.get_json(&format!("/api/review/activity/motion?{q}")).await?;
        Ok(motion_points(&rows))
    })
    .await
}

/// `{start_time, motion, camera}` ; `camera` peut lister plusieurs caméras séparées par des virgules.
fn motion_points(rows: &[serde_json::Value]) -> Vec<MotionPoint> {
    let mut out = Vec::new();
    for r in rows {
        let (Some(t), Some(m)) = (r["start_time"].as_f64(), r["motion"].as_f64()) else { continue };
        for cam in r["camera"].as_str().unwrap_or("").split(',').filter(|c| !c.is_empty()) {
            out.push(MotionPoint { camera: cam.to_owned(), time: t, motion: m });
        }
    }
    out
}

/// Image enregistrée d'une caméra à un instant (vue Mouvement).
#[flutter_rust_bridge::frb(sync)]
pub fn recording_frame_url(server_id: i64, camera: String, time: f64, height: u32) -> Result<String, CoreError> {
    check_camera(&camera)?;
    Ok(core()?.proxy.url(server_id, &format!("/api/{camera}/recordings/{time:.1}/snapshot.jpg?height={height}")))
}

/// Calques de la vue debug (paramètres de `/api/<cam>/latest`).
const DEBUG_LAYERS: &[&str] = &["bbox", "timestamp", "zones", "mask", "motion", "regions", "paths"];

/// Dernière image avec les calques demandés. `tick` change l'URL pour forcer le rafraîchissement.
#[flutter_rust_bridge::frb(sync)]
pub fn debug_frame_url(server_id: i64, camera: String, layers: Vec<String>, height: u32, tick: u32) -> Result<String, CoreError> {
    check_camera(&camera)?;
    let mut q = vec![("height", height.to_string()), ("t", tick.to_string())];
    for l in &layers {
        let key = DEBUG_LAYERS.iter().find(|k| **k == l).ok_or(Error::Config("calque inconnu".into()))?;
        q.push((key, "1".to_owned()));
    }
    Ok(core()?.proxy.url(server_id, &format!("/api/{camera}/latest.webp?{}", query_string(&q))))
}

pub struct LiveObject {
    pub label: String,
    pub sub_label: Option<String>,
    pub score: Option<f64>,
    pub stationary: bool,
    pub zones: Vec<String>,
}

/// Objets suivis en ce moment par une caméra (`camera_activity`), et si du mouvement est en cours.
pub struct CameraActivityView {
    pub motion: bool,
    pub objects: Vec<LiveObject>,
}

pub async fn camera_activity(server_id: i64, camera: String) -> Result<CameraActivityView, CoreError> {
    check_camera(&camera)?;
    let core = core()?;
    run(async move {
        let all = core.conn(server_id)?.camera_activity().await?;
        Ok(activity_view(all.get(&camera)))
    })
    .await
}

fn activity_view(cam: Option<&serde_json::Value>) -> CameraActivityView {
    let Some(cam) = cam else { return CameraActivityView { motion: false, objects: Vec::new() } };
    let strings = |v: &serde_json::Value| -> Vec<String> {
        v.as_array().map(|a| a.iter().filter_map(|s| s.as_str().map(str::to_owned)).collect()).unwrap_or_default()
    };
    let objects = cam["objects"]
        .as_array()
        .map(|a| {
            a.iter()
                .filter_map(|o| {
                    let label = o["label"].as_str()?;
                    Some(LiveObject {
                        label: label.strip_suffix("-verified").unwrap_or(label).to_owned(),
                        // sub_label : chaîne, ou [nom, score] selon la version (à vérifier).
                        sub_label: o["sub_label"]
                            .as_str()
                            .or_else(|| o["sub_label"][0].as_str())
                            .filter(|s| !s.is_empty())
                            .map(str::to_owned),
                        score: o["score"].as_f64(),
                        stationary: o["stationary"].as_bool().unwrap_or(false),
                        zones: strings(&o["current_zones"]),
                    })
                })
                .collect()
        })
        .unwrap_or_default();
    CameraActivityView { motion: cam["motion"].as_bool().unwrap_or(false), objects }
}

/// Lance une recherche de mouvement (Frigate 0.18+) dans une zone de l'image.
/// `polygon` : points `[x0, y0, x1, y1, …]` normalisés de 0 à 1. Renvoie l'identifiant de la recherche.
pub async fn start_motion_search(
    server_id: i64,
    camera: String,
    start: f64,
    end: f64,
    polygon: Vec<f64>,
    min_area: f64,
) -> Result<String, CoreError> {
    check_camera(&camera)?;
    let points = polygon_points(&polygon)?;
    if !(start.is_finite() && end.is_finite() && start < end) {
        return Err(Error::Config("plage invalide".into()).into());
    }
    let body = json!({
        "start_time": start, "end_time": end, "polygon_points": points,
        "min_area": min_area.clamp(0.1, 100.0), "max_results": 50, "parallel": true,
    });
    let resp = write_value(server_id, Method::POST, format!("/api/{camera}/search/motion"), body).await?;
    resp["job_id"]
        .as_str()
        .map(str::to_owned)
        .ok_or_else(|| Error::Config(resp["message"].as_str().unwrap_or("recherche refusée").to_owned()).into())
}

fn polygon_points(flat: &[f64]) -> Result<Vec<[f64; 2]>, CoreError> {
    if flat.len() < 6 || !flat.len().is_multiple_of(2) || flat.iter().any(|v| !(0.0..=1.0).contains(v)) {
        return Err(Error::Config("zone invalide : au moins 3 points dans l'image".into()).into());
    }
    Ok(flat.chunks(2).map(|p| [p[0], p[1]]).collect())
}

pub struct MotionHit {
    pub time: f64,
    /// Part de la zone qui a changé, en %.
    pub change: f64,
}

pub struct MotionSearchView {
    /// `queued`, `running`, `success`, `failed`, `cancelled`.
    pub status: String,
    /// 0–1, si Frigate le donne.
    pub progress: Option<f64>,
    pub hits: Vec<MotionHit>,
    pub message: Option<String>,
}

pub async fn motion_search_status(server_id: i64, camera: String, job_id: String) -> Result<MotionSearchView, CoreError> {
    check_camera(&camera)?;
    let job = segment(&job_id)?;
    let core = core()?;
    run(async move {
        let v: serde_json::Value = core.conn(server_id)?.get_json(&format!("/api/{camera}/search/motion/{job}")).await?;
        Ok(search_view(&v))
    })
    .await
}

fn search_view(v: &serde_json::Value) -> MotionSearchView {
    let hits = v["results"]
        .as_array()
        .map(|a| {
            a.iter()
                .filter_map(|r| Some(MotionHit { time: r["timestamp"].as_f64()?, change: r["change_percentage"].as_f64().unwrap_or(0.0) }))
                .collect()
        })
        .unwrap_or_default();
    MotionSearchView {
        status: v["status"].as_str().unwrap_or("failed").to_owned(),
        progress: v["progress"].as_f64(),
        hits,
        message: v["error_message"].as_str().or_else(|| v["message"].as_str()).map(str::to_owned),
    }
}

pub async fn cancel_motion_search(server_id: i64, camera: String, job_id: String) -> Result<(), CoreError> {
    check_camera(&camera)?;
    let job = segment(&job_id)?;
    write_value(server_id, Method::POST, format!("/api/{camera}/search/motion/{job}/cancel"), json!({})).await.map(drop)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn motion_rows_split_cameras() {
        let rows = vec![
            json!({ "start_time": 100, "motion": 42.5, "camera": "a,b" }),
            json!({ "start_time": 130, "motion": 0, "camera": "" }),
            json!({ "motion": 3, "camera": "a" }),
        ];
        let p = motion_points(&rows);
        assert_eq!(p.len(), 2);
        assert_eq!((p[1].camera.as_str(), p[1].time, p[1].motion), ("b", 100.0, 42.5));
    }

    #[test]
    fn polygon_needs_three_points_inside_the_image() {
        assert_eq!(polygon_points(&[0.1, 0.1, 0.9, 0.1, 0.5, 0.9]).unwrap().len(), 3);
        assert!(polygon_points(&[0.1, 0.1, 0.9, 0.1]).is_err());
        assert!(polygon_points(&[0.1, 0.1, 0.9, 0.1, 0.5, 1.5]).is_err());
        assert!(polygon_points(&[0.1, 0.1, 0.9, 0.1, 0.5]).is_err());
    }

    #[test]
    fn activity_reads_objects_and_motion() {
        let v = json!({ "motion": true, "objects": [
            { "label": "person-verified", "sub_label": ["Alice", 0.9], "score": 0.8, "stationary": false, "current_zones": ["allee"] },
            { "label": "car", "stationary": true }
        ]});
        let a = activity_view(Some(&v));
        assert!(a.motion);
        assert_eq!(a.objects[0].label, "person");
        assert_eq!(a.objects[0].sub_label.as_deref(), Some("Alice"));
        assert_eq!(a.objects[0].zones, ["allee"]);
        assert!(a.objects[1].stationary);
        assert!(activity_view(None).objects.is_empty());
    }

    #[test]
    fn search_status_parses_results() {
        let s = search_view(&json!({ "status": "success", "results": [{ "timestamp": 5.0, "change_percentage": 12.0 }] }));
        assert_eq!(s.status, "success");
        assert_eq!(s.hits[0].time, 5.0);
    }
}
