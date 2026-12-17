//! Consultation (lecture seule) : objets suivis, recherche, enregistrements, exports, groupes.

use super::core::{core, run, valid_review_id, CoreError, CoreErrorKind};
use frigate_core::model::{media_url_path, Event, Export, FrigateConfig, RecordingDay};
use frigate_core::{query_string, Core};

pub struct EventView {
    pub id: String,
    pub label: String,
    pub sub_label: Option<String>,
    pub camera: String,
    pub start_time: f64,
    pub end_time: Option<f64>,
    pub zones: Vec<String>,
    /// 0–1.
    pub score: Option<f64>,
    /// Description GenAI.
    pub description: Option<String>,
    pub has_clip: bool,
    pub has_snapshot: bool,
    /// Image : capture si elle existe, sinon miniature.
    pub image_url: String,
}

fn event_view(core: &Core, server_id: i64, e: Event) -> EventView {
    let image = if e.has_snapshot {
        format!("/api/events/{}/snapshot.jpg?bbox=1", e.id)
    } else {
        format!("/api/events/{}/thumbnail.webp", e.id)
    };
    EventView {
        image_url: core.proxy.url(server_id, &image),
        score: e.best_score(),
        description: e.data.description.clone().filter(|d| !d.is_empty()),
        id: e.id,
        label: e.label,
        sub_label: e.sub_label.filter(|s| !s.is_empty()),
        camera: e.camera,
        start_time: e.start_time,
        end_time: e.end_time,
        zones: e.zones,
        has_clip: e.has_clip,
        has_snapshot: e.has_snapshot,
    }
}

fn invalid(what: &str) -> CoreError {
    CoreError { kind: CoreErrorKind::Invalid, message: format!("{what} invalide") }
}

async fn events_at(server_id: i64, path: String) -> Result<Vec<EventView>, CoreError> {
    let core = core()?;
    run(async move {
        let events: Vec<Event> = core.conn(server_id)?.get_json(&path).await?;
        Ok(events.into_iter().map(|e| event_view(&core, server_id, e)).collect())
    })
    .await
}

/// Objets suivis d'une review (ses `detections`).
pub async fn review_events(server_id: i64, ids: Vec<String>) -> Result<Vec<EventView>, CoreError> {
    if ids.is_empty() {
        return Ok(Vec::new());
    }
    if !ids.iter().all(|i| valid_review_id(i)) {
        return Err(invalid("identifiant d'objet"));
    }
    events_at(server_id, format!("/api/event_ids?{}", query_string(&[("ids", ids.join(","))]))).await
}

/// Objets suivis, les plus récents d'abord. `before` : `start_time` du dernier reçu.
pub async fn list_events(
    server_id: i64,
    camera: Option<String>,
    label: Option<String>,
    zone: Option<String>,
    before: Option<f64>,
    limit: u32,
) -> Result<Vec<EventView>, CoreError> {
    let mut q = vec![("limit", limit.to_string())];
    for (key, value) in [("cameras", camera), ("labels", label), ("zones", zone)] {
        if let Some(v) = value {
            q.push((key, v));
        }
    }
    if let Some(b) = before {
        q.push(("before", b.to_string()));
    }
    events_at(server_id, format!("/api/events?{}", query_string(&q))).await
}

/// Nom français d'un objet de Frigate (« person » → « personne »), pour l'affichage.
#[flutter_rust_bridge::frb(sync)]
pub fn label_name(label: String) -> String {
    frigate_core::model::label_name(&label)
}

/// Étape du parcours d'un objet suivi (`/api/timeline`).
pub struct TimelineStep {
    /// Secondes Unix.
    pub time: f64,
    /// `visible`, `entered_zone`, `active`, `stationary`, `attribute`, `gone`, `heard`, `external`.
    pub kind: String,
    /// Phrase en français (« Entre dans allée »).
    pub text: String,
}

/// Parcours d'un objet suivi, dans l'ordre.
pub async fn event_timeline(server_id: i64, event_id: String) -> Result<Vec<TimelineStep>, CoreError> {
    if !valid_review_id(&event_id) {
        return Err(invalid("identifiant d'objet"));
    }
    let core = core()?;
    run(async move {
        let path = format!("/api/timeline?{}", query_string(&[("source_id", event_id), ("limit", "200".into())]));
        let rows: Vec<serde_json::Value> = core.conn(server_id)?.get_json(&path).await?;
        Ok(timeline_steps(&rows))
    })
    .await
}

fn timeline_steps(rows: &[serde_json::Value]) -> Vec<TimelineStep> {
    rows.iter()
        .filter_map(|r| {
            let time = r["timestamp"].as_f64()?;
            let kind = r["class_type"].as_str()?.to_owned();
            let d = &r["data"];
            // Sous-libellé (nom d'une personne, plaque) tel quel ; sinon l'objet en français.
            let label = match d["sub_label"].as_str().filter(|s| !s.is_empty()) {
                Some(sub) => sub.to_owned(),
                None => d["label"].as_str().map_or_else(|| "objet".to_owned(), frigate_core::model::label_name),
            };
            let zones = d["zones"].as_array().map(|z| z.iter().filter_map(|z| z.as_str()).collect::<Vec<_>>().join(", "));
            let text = match kind.as_str() {
                "visible" => format!("Repéré : {label}"),
                "entered_zone" => format!("Entre dans {}", zones.filter(|z| !z.is_empty()).as_deref().unwrap_or("une zone")),
                "active" => "Se remet en mouvement".to_owned(),
                "stationary" => "Immobile".to_owned(),
                "attribute" => format!("Reconnu : {}", d["attribute"].as_str().map_or_else(|| "attribut".to_owned(), frigate_core::model::label_name)),
                "gone" => "Sort du champ".to_owned(),
                "heard" => format!("Entendu : {label}"),
                "external" => format!("{label} (signalé par une intégration)"),
                other => other.to_owned(),
            };
            Some(TimelineStep { time, kind, text })
        })
        .collect()
}

/// Recherche sémantique Frigate (texte libre), ou objets semblables à `similar_to`.
/// Exige `semantic_search` activé sur le serveur.
pub async fn search_events(
    server_id: i64,
    query: Option<String>,
    similar_to: Option<String>,
    limit: u32,
) -> Result<Vec<EventView>, CoreError> {
    let mut q = vec![("limit", limit.to_string())];
    match (query.filter(|s| !s.trim().is_empty()), similar_to) {
        (_, Some(id)) => {
            if !valid_review_id(&id) {
                return Err(invalid("identifiant d'objet"));
            }
            q.push(("search_type", "similarity".to_owned()));
            q.push(("event_id", id));
        }
        (Some(text), None) => {
            q.push(("search_type", "thumbnail,description".to_owned()));
            q.push(("query", text));
        }
        (None, None) => return Ok(Vec::new()),
    }
    events_at(server_id, format!("/api/events/search?{}", query_string(&q))).await
}

pub struct RecordingHourView {
    /// 0–23, heure locale du fuseau demandé.
    pub hour: u32,
    pub events: u32,
    /// Secondes enregistrées.
    pub duration: f64,
}

pub struct RecordingDayView {
    pub year: i32,
    pub month: u32,
    pub day: u32,
    pub events: u32,
    /// Heures les plus récentes d'abord.
    pub hours: Vec<RecordingHourView>,
}

/// Jours et heures enregistrés d'une caméra. `timezone` : nom IANA du téléphone.
pub async fn recording_days(server_id: i64, camera: String, timezone: String) -> Result<Vec<RecordingDayView>, CoreError> {
    if !valid_name(&camera) {
        return Err(invalid("nom de caméra"));
    }
    if timezone.is_empty() || !timezone.chars().all(|c| c.is_ascii_alphanumeric() || "/_+-".contains(c)) {
        return Err(invalid("fuseau horaire"));
    }
    let core = core()?;
    run(async move {
        let path = format!("/api/{camera}/recordings/summary?{}", query_string(&[("timezone", timezone)]));
        let days: Vec<RecordingDay> = core.conn(server_id)?.get_json(&path).await?;
        Ok(days.into_iter().filter_map(day_view).collect())
    })
    .await
}

fn day_view(d: RecordingDay) -> Option<RecordingDayView> {
    let mut parts = d.day.split('-').map(str::parse::<u32>);
    let (Some(Ok(y)), Some(Ok(m)), Some(Ok(day))) = (parts.next(), parts.next(), parts.next()) else {
        return None;
    };
    let mut hours: Vec<_> = d
        .hours
        .into_iter()
        .filter_map(|h| {
            let hour = h.hour.parse().ok().filter(|h| *h < 24)?;
            Some(RecordingHourView { hour, events: h.events.unwrap_or(0), duration: h.duration })
        })
        .collect();
    hours.sort_by_key(|h| std::cmp::Reverse(h.hour));
    Some(RecordingDayView { year: i32::try_from(y).ok()?, month: m, day, events: d.events, hours })
}

/// Noms de caméra Frigate : `[a-zA-Z0-9_-]` (validation de la config Frigate).
fn valid_name(s: &str) -> bool {
    !s.is_empty() && s.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
}

pub struct ExportView {
    pub id: String,
    pub camera: String,
    pub name: String,
    /// Secondes Unix, si Frigate la donne sous cette forme.
    pub date: Option<f64>,
    pub in_progress: bool,
    pub video_url: Option<String>,
    pub thumb_url: Option<String>,
    /// Dossier d'exports, s'il est rangé.
    pub case_id: Option<String>,
}

/// Exports Frigate, les plus récents d'abord.
pub async fn list_exports(server_id: i64) -> Result<Vec<ExportView>, CoreError> {
    let core = core()?;
    run(async move {
        let exports: Vec<Export> = core.conn(server_id)?.get_json("/api/exports").await?;
        Ok(exports
            .into_iter()
            .map(|e| ExportView {
                video_url: media_url_path(&e.video_path, "/exports/").map(|p| core.proxy.url(server_id, p)),
                thumb_url: media_url_path(&e.thumb_path, "/clips/")
                    .or_else(|| media_url_path(&e.thumb_path, "/exports/"))
                    .map(|p| core.proxy.url(server_id, p)),
                date: e.date.as_f64(),
                id: e.id,
                camera: e.camera,
                name: e.name,
                in_progress: e.in_progress,
                case_id: e.export_case,
            })
            .collect())
    })
    .await
}

pub struct CameraGroupView {
    pub name: String,
    /// Nom d'icône Lucide de Frigate (« LuCar »…).
    pub icon: String,
    pub cameras: Vec<String>,
    pub order: i64,
}

/// Groupes de caméras définis dans Frigate, dans leur ordre.
pub async fn camera_groups(server_id: i64) -> Result<Vec<CameraGroupView>, CoreError> {
    let core = core()?;
    run(async move { Ok(groups(&core.config(server_id).await?)) }).await
}

fn groups(config: &FrigateConfig) -> Vec<CameraGroupView> {
    let mut g: Vec<_> = config.camera_groups.iter().collect();
    g.sort_by_key(|(name, g)| (g.order, *name));
    g.into_iter()
        .map(|(name, g)| CameraGroupView { name: name.clone(), icon: g.icon.clone(), cameras: g.camera_names(), order: g.order })
        .collect()
}

#[cfg(test)]
mod tests {
    #[test]
    fn timeline_steps_in_french() {
        let rows: Vec<serde_json::Value> = serde_json::from_value(serde_json::json!([
            {"timestamp": 10.0, "class_type": "visible", "data": {"label": "person", "sub_label": null}},
            {"timestamp": 12.5, "class_type": "entered_zone", "data": {"label": "person", "zones": ["allée", "porte"]}},
            {"timestamp": 13.0, "class_type": "attribute", "data": {"label": "person", "attribute": "face"}},
            {"timestamp": 20.0, "class_type": "gone", "data": {"label": "person", "sub_label": "Alice"}},
            {"timestamp": "illisible", "class_type": "gone"}
        ]))
        .unwrap();
        let steps = super::timeline_steps(&rows);
        let texts: Vec<_> = steps.iter().map(|s| s.text.as_str()).collect();
        assert_eq!(texts, ["Repéré : personne", "Entre dans allée, porte", "Reconnu : visage", "Sort du champ"]);
        assert_eq!(steps[1].time, 12.5);
    }

    use super::*;

    #[test]
    fn recording_day_parses_and_sorts_hours() {
        let d: RecordingDay = serde_json::from_value(serde_json::json!({
            "day": "2026-12-15", "events": 3,
            "hours": [
                { "hour": "08", "events": 1, "duration": 3600 },
                { "hour": "23", "duration": 1200.5 },
                { "hour": "xx", "duration": 1 }
            ]
        }))
        .unwrap();
        let v = day_view(d).unwrap();
        assert_eq!((v.year, v.month, v.day, v.events), (2026, 12, 15, 3));
        assert_eq!(v.hours.iter().map(|h| h.hour).collect::<Vec<_>>(), [23, 8]);
        assert_eq!(v.hours[1].events, 1);
    }

    #[test]
    fn groups_sorted_by_order_then_name() {
        let c: FrigateConfig = serde_json::from_value(serde_json::json!({
            "camera_groups": { "b": { "cameras": ["x"], "order": 0 }, "a": { "cameras": "y", "order": 2 } }
        }))
        .unwrap();
        assert_eq!(groups(&c).iter().map(|g| g.name.as_str()).collect::<Vec<_>>(), ["b", "a"]);
    }

    #[test]
    fn camera_names_cannot_change_the_path() {
        assert!(valid_name("jardin_2-est"));
        assert!(!valid_name("../config"));
        assert!(!valid_name("a/b"));
        assert!(!valid_name(""));
    }
}
