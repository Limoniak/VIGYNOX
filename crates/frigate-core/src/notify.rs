//! Moteur de notifications : règles, snooze local, dédoublonnage, mise à jour GenAI.
//! Le téléphone ne fait qu'afficher : aucune action n'est envoyée à Frigate.

use crate::model::{Event, Review, ReviewMsg, ReviewMsgKind, Severity};
use crate::net::ServerConn;
use crate::store::Store;
use crate::Error;
use chrono::{Datelike, NaiveDateTime, NaiveTime};

const MAX_THUMB_BYTES: usize = 2 << 20;
/// Nombre maximal d'événements interrogés pour connaître le score d'une review.
const MAX_SCORE_LOOKUPS: usize = 5;

#[derive(Debug, Clone)]
pub struct Rule {
    pub id: i64,
    pub server_id: Option<i64>,
    pub camera: Option<String>,
    pub labels: Option<Vec<String>>,
    pub zones: Option<Vec<String>>,
    /// `alert`, `detection` ou `any`.
    pub severity: String,
    pub min_score: f64,
    /// `HH:MM`, heure locale. Pendant la plage, la règle ne notifie pas.
    pub quiet_from: Option<String>,
    pub quiet_to: Option<String>,
    /// Bit 0 = lundi … bit 6 = dimanche.
    pub days_mask: i64,
    /// Désactivée : gardée mais ignorée.
    pub enabled: bool,
    pub name: Option<String>,
    /// `urgent`, `normal` ou `silent`.
    pub style: String,
    /// `scene` (cadrage de Frigate autour de l'action), `zoom` (l'objet), `full` (image entière),
    /// `boxed` (image entière, objet encadré) ou `none`.
    pub image: String,
    /// Minutes sans nouvelle alerte de la même caméra ; 0 = pas de limite.
    pub cooldown_min: i64,
    /// L'objet doit être resté au moins ce temps ; 0 = alerte immédiate.
    pub confirm_secs: i64,
    /// Pas d'alerte si toutes les personnes présentes sont reconnues.
    pub skip_known: bool,
    /// Modes où la règle est active : bit 0 maison, 1 absent, 2 nuit.
    pub modes: i64,
}

/// Le temps laissé à Frigate pour reconnaître un visage avant d'alerter.
const KNOWN_WAIT_SECS: f64 = 10.0;
/// Attente maximale : au-delà, une alerte n'a plus d'intérêt (et le rattrapage relit 60 s).
const MAX_CONFIRM_SECS: i64 = 45;
/// Alerte finie depuis plus longtemps (rattrapage après une coupure) : affichée sans sonner.
const LATE_SECS: f64 = 600.0;

impl Default for Rule {
    fn default() -> Self {
        Self {
            id: 0,
            server_id: None,
            camera: None,
            labels: None,
            zones: None,
            severity: "alert".into(),
            min_score: 0.0,
            quiet_from: None,
            quiet_to: None,
            days_mask: 127,
            enabled: true,
            name: None,
            style: "normal".into(),
            image: "scene".into(),
            cooldown_min: 0,
            confirm_secs: 0,
            skip_known: false,
            modes: 7,
        }
    }
}

impl Rule {
    /// Tous les critères sauf le score, qui demande un appel réseau.
    pub fn matches(&self, server_id: i64, review: &Review, now: NaiveDateTime) -> bool {
        let severity_ok = match self.severity.as_str() {
            "any" => true,
            "alert" => review.severity == Severity::Alert,
            "detection" => review.severity == Severity::Detection,
            _ => false,
        };
        let labels = review.labels();
        severity_ok
            && self.server_id.is_none_or(|s| s == server_id)
            && self.camera.as_ref().is_none_or(|c| *c == review.camera)
            && self.labels.as_ref().is_none_or(|want| want.iter().any(|l| labels.contains(&l.as_str())))
            && self.zones.as_ref().is_none_or(|want| want.iter().any(|z| review.data.zones.contains(z)))
            && self.days_mask & (1 << now.weekday().num_days_from_monday()) != 0
            && !self.in_quiet_hours(now.time())
    }

    /// Refuse une règle incohérente avant écriture (elle viendrait de l'interface).
    pub fn validate(&self) -> Result<(), Error> {
        let bad = |m: &str| Err(Error::Config(m.into()));
        if !matches!(self.severity.as_str(), "alert" | "detection" | "any") {
            return bad("sévérité inconnue");
        }
        if !matches!(self.style.as_str(), "urgent" | "normal" | "silent") {
            return bad("style inconnu");
        }
        if !matches!(self.image.as_str(), "scene" | "zoom" | "full" | "boxed" | "none") {
            return bad("image inconnue");
        }
        if !(0..=1440).contains(&self.cooldown_min) || !(0..=MAX_CONFIRM_SECS).contains(&self.confirm_secs) {
            return bad("délai hors limites");
        }
        if !(1..=7).contains(&self.modes) {
            return bad("au moins un mode");
        }
        if !(0.0..=1.0).contains(&self.min_score) {
            return bad("score minimum entre 0 et 1");
        }
        if !(1..=127).contains(&self.days_mask) {
            return bad("au moins un jour");
        }
        // Une liste vide ne correspondrait à rien : « tous » s'écrit None.
        if self.labels.as_ref().is_some_and(Vec::is_empty) || self.zones.as_ref().is_some_and(Vec::is_empty) {
            return bad("liste vide");
        }
        let time_ok = |t: &Option<String>| t.as_deref().is_none_or(|v| NaiveTime::parse_from_str(v, "%H:%M").is_ok());
        if self.quiet_from.is_some() != self.quiet_to.is_some() || !time_ok(&self.quiet_from) || !time_ok(&self.quiet_to) {
            return bad("plage silencieuse : deux heures HH:MM");
        }
        Ok(())
    }

    pub fn accepts_score(&self, score: Option<f64>) -> bool {
        self.min_score <= 0.0 || score.is_some_and(|s| s >= self.min_score)
    }

    /// Faut-il lire les objets suivis pour décider ?
    fn needs_facts(&self) -> bool {
        self.min_score > 0.0 || self.confirm_secs > 0 || self.skip_known
    }

    fn accepts(&self, f: &Facts) -> bool {
        self.accepts_score(f.score)
            // Une seconde de marge : le suivi de l'objet commence un peu après la review.
            && (self.confirm_secs == 0 || f.longest_secs + 1.0 >= self.confirm_secs as f64)
            && !(self.skip_known && f.all_known)
    }

    /// Secondes à attendre depuis le début de la review avant de décider.
    fn wait_secs(&self) -> f64 {
        (self.confirm_secs as f64).max(if self.skip_known { KNOWN_WAIT_SECS } else { 0.0 })
    }

    fn style_rank(&self) -> u8 {
        match self.style.as_str() {
            "urgent" => 2,
            "silent" => 0,
            _ => 1,
        }
    }

    fn in_quiet_hours(&self, t: NaiveTime) -> bool {
        in_hours(self.quiet_from.as_deref(), self.quiet_to.as_deref(), t)
    }
}

/// `t` est-elle dans la plage `HH:MM` à `HH:MM` ? Elle peut passer minuit ; vide ou illisible : non.
pub(crate) fn in_hours(from: Option<&str>, to: Option<&str>, t: NaiveTime) -> bool {
    let parse = |s: Option<&str>| s.and_then(|v| NaiveTime::parse_from_str(v, "%H:%M").ok());
    match (parse(from), parse(to)) {
        (Some(from), Some(to)) if from < to => t >= from && t < to,
        (Some(from), Some(to)) if from > to => t >= from || t < to,
        _ => false,
    }
}

#[derive(Debug, Clone)]
pub struct NotificationRequest {
    /// Identifiant Android stable : la mise à jour GenAI remplace la notification d'origine.
    pub android_id: i32,
    pub server_id: i64,
    pub review_id: String,
    pub camera: String,
    pub title: String,
    pub body: String,
    pub image: Option<Vec<u8>>,
    pub deep_link: String,
    /// `true` : mise à jour silencieuse d'une notification déjà affichée.
    pub update_only: bool,
    pub threat_level: Option<u8>,
    /// Règle qui a accepté l'alerte et sa présentation ; vides pour une mise à jour.
    pub rule_id: i64,
    pub rule_name: Option<String>,
    pub style: String,
    /// Secondes Unix du début de l'alerte.
    pub start_time: f64,
}

/// Décision pour une review.
#[derive(Debug)]
pub enum Outcome {
    /// Rien à afficher.
    Ignore,
    /// À réévaluer dans ce nombre de secondes (présence à confirmer, visage à reconnaître).
    Later(f64),
    Notify(Box<NotificationRequest>),
}

/// Traite un message `reviews` (WebSocket) ou une review issue du polling.
pub async fn handle(
    conn: &ServerConn,
    store: &Store,
    msg: &ReviewMsg,
    now_ts: f64,
    now_local: NaiveDateTime,
) -> Result<Outcome, Error> {
    let review = &msg.after;
    let sid = conn.id;
    if store.is_snoozed(sid, &review.camera, now_ts).await? {
        return Ok(Outcome::Ignore);
    }
    let has_summary = review
        .data
        .metadata
        .as_ref()
        .is_some_and(|m| m.title.is_some() || m.short_summary.is_some());

    // Résumé GenAI arrivé après coup : on met à jour la notification existante.
    if has_summary && store.mark_summary_sent(sid, &review.id).await? {
        let image = store.notified_image(sid, &review.id).await?;
        let image = image.or_else(|| review.thumb_url_path().map(str::to_owned)).unwrap_or_default();
        return Ok(Outcome::Notify(Box::new(build(conn, store, review, None, &image, now_ts).await)));
    }
    if msg.kind == ReviewMsgKind::Unknown || store.was_notified(sid, &review.id).await? {
        return Ok(Outcome::Ignore);
    }

    // Jours et heures jugés au début de l'alerte : après une coupure, celles de la nuit restent
    // soumises aux heures silencieuses. L'heure actuelle compte aussi, pour ne pas sonner la nuit.
    let elapsed = (now_ts - review.start_time).max(0.0);
    let started = now_local - chrono::Duration::milliseconds((elapsed * 1000.0) as i64);
    let mode = 1 << store.mode(now_local.time()).await?;
    let last = store.last_notified(sid, &review.camera).await?;
    let candidates: Vec<_> = store
        .rules_for(sid)
        .await?
        .into_iter()
        .filter(|r| r.modes & mode != 0 && r.matches(sid, review, started) && !r.in_quiet_hours(now_local.time()))
        .filter(|r| r.cooldown_min == 0 || last.is_none_or(|t| now_ts - t >= r.cooldown_min as f64 * 60.0))
        .collect();
    let (ready, waiting): (Vec<_>, Vec<_>) = candidates.into_iter().partition(|r| r.wait_secs() <= elapsed);
    let facts = match ready.iter().any(Rule::needs_facts) {
        true => facts(conn, review, now_ts).await,
        false => Facts::default(),
    };
    // Plusieurs règles d'accord : la plus insistante l'emporte.
    let Some(rule) = ready.into_iter().filter(|r| r.accepts(&facts)).max_by_key(Rule::style_rank) else {
        let wait = waiting.iter().map(|r| r.wait_secs() - elapsed).reduce(f64::min);
        return Ok(wait.map_or(Outcome::Ignore, Outcome::Later));
    };
    let image = image_path(conn, review, &rule).await;
    if !store.mark_notified(sid, &review.id, &review.camera, &image, now_ts).await? {
        return Ok(Outcome::Ignore); // déjà notifiée
    }
    if has_summary {
        store.mark_summary_sent(sid, &review.id).await?;
    }
    Ok(Outcome::Notify(Box::new(build(conn, store, review, Some(&rule), &image, now_ts).await)))
}

/// Ce que disent les objets suivis d'une review.
#[derive(Debug, Default)]
struct Facts {
    /// Meilleur score (`None` si indisponible).
    score: Option<f64>,
    /// Présence la plus longue, en secondes.
    longest_secs: f64,
    /// Toutes les personnes (à défaut, tous les objets) portent un nom reconnu.
    all_known: bool,
}

async fn facts(conn: &ServerConn, review: &Review, now: f64) -> Facts {
    let mut events = Vec::new();
    for id in review.data.detections.iter().take(MAX_SCORE_LOOKUPS) {
        match conn.get_json::<Event>(&format!("/api/events/{id}")).await {
            Ok(ev) => events.push(ev),
            Err(e) => tracing::warn!(error = %e, "objet suivi indisponible"),
        }
    }
    let all_read = events.len() == review.data.detections.len();
    facts_of(&events, all_read, &review.data.sub_labels, now)
}

fn facts_of(events: &[Event], all_read: bool, names: &[String], now: f64) -> Facts {
    let persons: Vec<_> = events.iter().filter(|e| e.label == "person").collect();
    let watched = if persons.is_empty() { events.iter().collect() } else { persons };
    Facts {
        score: events.iter().filter_map(Event::best_score).reduce(f64::max),
        longest_secs: events.iter().map(|e| e.end_time.unwrap_or(now) - e.start_time).fold(0.0, f64::max),
        // Un objet illisible pourrait être un inconnu : dans le doute, on alerte.
        all_known: all_read
            && !watched.is_empty()
            && watched.iter().all(|e| e.sub_label.as_ref().is_some_and(|s| names.contains(s))),
    }
}

/// Image d'un objet suivi, pendant comme après son passage : recadrée, entière ou encadrée par Frigate.
fn object_image(event_id: &str, choice: &str) -> String {
    let (crop, bbox) = ((choice == "zoom") as u8, (choice == "boxed") as u8);
    format!("/api/events/{event_id}/snapshot.jpg?crop={crop}&bbox={bbox}&timestamp=0&height=480&quality=80")
}

/// Chemin de l'image voulue par la règle ; vide sans image.
async fn image_path(conn: &ServerConn, review: &Review, rule: &Rule) -> String {
    let ids = &review.data.detections;
    if rule.image == "none" {
        return String::new();
    }
    if rule.image == "scene" || ids.is_empty() {
        return review.thumb_url_path().unwrap_or_default().to_owned();
    }
    // Plusieurs objets : celui que la règle surveille, puis le plus sûr. Un serveur lent ne retarde pas l'alerte.
    let mut best: Option<((bool, f64), &String)> = None;
    if ids.len() > 1 {
        let choose = async {
            for id in ids.iter().take(MAX_SCORE_LOOKUPS) {
                let Ok(ev) = conn.get_json::<Event>(&format!("/api/events/{id}")).await else { continue };
                let wanted = rule.labels.as_ref().is_none_or(|l| l.contains(&ev.label));
                let rank = (wanted, ev.best_score().unwrap_or(0.0));
                if best.is_none_or(|(b, _)| rank > b) {
                    best = Some((rank, id));
                }
            }
        };
        let _ = tokio::time::timeout(std::time::Duration::from_secs(3), choose).await;
    }
    object_image(best.map_or(&ids[0], |(_, id)| id), &rule.image)
}

async fn fetch_image(conn: &ServerConn, path: &str) -> Option<Vec<u8>> {
    if path.is_empty() {
        return None;
    }
    conn.get_bytes(path, MAX_THUMB_BYTES).await.inspect_err(|e| tracing::warn!(error = %e, "image indisponible")).ok()
}

/// `rule` absente : mise à jour silencieuse d'une notification déjà affichée. `image` : chemin, vide sans image.
async fn build(
    conn: &ServerConn,
    store: &Store,
    review: &Review,
    rule: Option<&Rule>,
    image: &str,
    now: f64,
) -> NotificationRequest {
    let meta = review.data.metadata.clone().unwrap_or_default();
    let camera = store.camera_label(conn.id, &review.camera).await;
    let title = meta.title.unwrap_or_else(|| format!("{camera} : {}", who(review)));
    let body = meta.short_summary.unwrap_or_else(|| match (review.data.zones.is_empty(), review.severity) {
        (false, _) => format!("Zones : {}", review.data.zones.join(", ").replace('_', " ")),
        (true, Severity::Alert) => "Alerte".into(),
        (true, _) => "Détection".into(),
    });
    // Image de l'objet indisponible : celle de la review, plutôt que rien.
    let thumb = review.thumb_url_path().filter(|t| !image.is_empty() && *t != image);
    let image = match (fetch_image(conn, image).await, thumb) {
        (None, Some(thumb)) => fetch_image(conn, thumb).await,
        (found, _) => found,
    };
    let late = review.end_time.is_some_and(|end| now - end > LATE_SECS);
    NotificationRequest {
        android_id: android_id(conn.id, &review.id),
        server_id: conn.id,
        review_id: review.id.clone(),
        camera: review.camera.clone(),
        title,
        body,
        image,
        deep_link: format!("frigate://review/{}/{}", conn.id, review.id),
        update_only: rule.is_none(),
        threat_level: meta.potential_threat_level,
        rule_id: rule.map_or(0, |r| r.id),
        rule_name: rule.and_then(|r| r.name.clone()),
        style: if late { "silent".into() } else { rule.map_or("normal", |r| &r.style).to_owned() },
        start_time: review.start_time,
    }
}

/// Alerte d'essai pour une caméra : ce qui s'afficherait maintenant, avec l'image actuelle, et pourquoi
/// elle serait restée muette le cas échéant.
pub async fn simulate(
    conn: &ServerConn,
    store: &Store,
    camera: &str,
    label: &str,
    now_ts: f64,
    now_local: NaiveDateTime,
) -> Result<(NotificationRequest, Option<String>), Error> {
    let review: Review = serde_json::from_value(serde_json::json!({
        "id": "essai", "camera": camera, "start_time": now_ts, "severity": "alert", "thumb_path": "",
        "data": { "objects": [label] }
    }))?;
    let mode = 1 << store.mode(now_local.time()).await?;
    let rules = store.rules_for(conn.id).await?;
    // Une zone ne se simule pas : une règle de zone compte comme acceptée.
    let accepted: Vec<_> =
        rules.iter().filter(|r| Rule { zones: None, ..(*r).clone() }.matches(conn.id, &review, now_local)).collect();
    let rule = accepted.iter().filter(|r| r.modes & mode != 0).max_by_key(|r| r.style_rank()).copied();
    let muted = if store.is_snoozed(conn.id, camera, now_ts).await? {
        Some("cette caméra est en silence")
    } else if rules.is_empty() {
        Some("aucune règle active")
    } else if accepted.is_empty() {
        Some("aucune règle active n'accepte cette caméra, cet objet, ce jour ou cette heure")
    } else if rule.is_none() {
        Some("les règles concernées sont coupées dans le mode actuel")
    } else {
        None
    };
    let mut n = build(conn, store, &review, rule.or(Some(&Rule::default())), "", now_ts).await;
    n.body = "Alerte d'essai".into();
    n.deep_link = format!("frigate://live/{}/{camera}", conn.id);
    let choice = rule.map_or("scene", |r| r.image.as_str());
    if matches!(choice, "zoom" | "full" | "boxed") {
        // Le dernier objet de ce type montre le cadrage choisi ; à défaut, la vue actuelle.
        let query = [("camera", camera), ("label", label), ("has_snapshot", "1"), ("limit", "1")].map(|(k, v)| (k, v.to_owned()));
        let last = conn.get_json::<Vec<Event>>(&format!("/api/events?{}", crate::query_string(&query))).await.unwrap_or_default();
        if let Some(ev) = last.first() {
            n.image = fetch_image(conn, &object_image(&ev.id, choice)).await;
        }
    }
    if choice != "none" && n.image.is_none() {
        n.image = fetch_image(conn, &format!("/api/{camera}/latest.webp?height=360")).await;
    }
    Ok((n, muted.map(str::to_owned)))
}

/// Noms reconnus d'abord, puis les autres objets : « Alice, chien ».
fn who(review: &Review) -> String {
    let mut out = review.data.sub_labels.clone();
    let named = !out.is_empty();
    for raw in review.labels() {
        // « person-verified » : la personne est déjà citée par son nom.
        if named && review.data.objects.iter().any(|o| o.strip_suffix("-verified") == Some(raw)) {
            continue;
        }
        out.push(crate::model::label_name(raw));
    }
    out.dedup();
    out.join(", ")
}

/// FNV-1a 32 bits, positif.
fn android_id(server_id: i64, review_id: &str) -> i32 {
    let mut h: u32 = 0x811c9dc5;
    for b in format!("{server_id}/{review_id}").bytes() {
        h = (h ^ b as u32).wrapping_mul(0x01000193);
    }
    (h & 0x7fff_ffff) as i32
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::NaiveDate;

    #[test]
    fn validate_rejects_inconsistent_rules() {
        assert!(Rule::default().validate().is_ok());
        let ok_quiet = Rule { quiet_from: Some("22:00".into()), quiet_to: Some("07:00".into()), ..Rule::default() };
        assert!(ok_quiet.validate().is_ok());
        let bad = [
            Rule { severity: "toutes".into(), ..Rule::default() },
            Rule { style: "fort".into(), ..Rule::default() },
            Rule { image: "floue".into(), ..Rule::default() },
            Rule { confirm_secs: 600, ..Rule::default() },
            Rule { cooldown_min: -1, ..Rule::default() },
            Rule { modes: 0, ..Rule::default() },
            Rule { min_score: 1.5, ..Rule::default() },
            Rule { min_score: f64::NAN, ..Rule::default() },
            Rule { days_mask: 0, ..Rule::default() },
            Rule { days_mask: 128, ..Rule::default() },
            Rule { labels: Some(vec![]), ..Rule::default() },
            Rule { zones: Some(vec![]), ..Rule::default() },
            Rule { quiet_from: Some("22:00".into()), ..Rule::default() },
            Rule { quiet_from: Some("25:00".into()), quiet_to: Some("07:00".into()), ..Rule::default() },
        ];
        for r in bad {
            assert!(r.validate().is_err(), "{r:?}");
        }
    }

    fn review(severity: Severity, objects: &[&str], zones: &[&str]) -> Review {
        serde_json::from_value(serde_json::json!({
            "id": "1718000000.1-abc", "camera": "jardin", "start_time": 1.0,
            "severity": severity, "thumb_path": "",
            "data": { "objects": objects, "zones": zones }
        }))
        .unwrap()
    }

    // 2026-12-14 est un lundi.
    fn at(h: u32, m: u32) -> NaiveDateTime {
        NaiveDate::from_ymd_opt(2026, 12, 14).unwrap().and_hms_opt(h, m, 0).unwrap()
    }

    #[test]
    fn severity_labels_zones() {
        let r = review(Severity::Alert, &["person-verified", "car"], &["allee"]);
        let rule = Rule::default();
        assert!(rule.matches(1, &r, at(12, 0)));
        assert!(Rule { labels: Some(vec!["person".into()]), ..Rule::default() }.matches(1, &r, at(12, 0)));
        assert!(!Rule { labels: Some(vec!["cat".into()]), ..Rule::default() }.matches(1, &r, at(12, 0)));
        assert!(!Rule { zones: Some(vec!["rue".into()]), ..Rule::default() }.matches(1, &r, at(12, 0)));
        assert!(!Rule { camera: Some("garage".into()), ..Rule::default() }.matches(1, &r, at(12, 0)));
        assert!(!Rule { server_id: Some(2), ..Rule::default() }.matches(1, &r, at(12, 0)));
        let d = review(Severity::Detection, &["person"], &[]);
        assert!(!rule.matches(1, &d, at(12, 0)));
        assert!(Rule { severity: "any".into(), ..Rule::default() }.matches(1, &d, at(12, 0)));
    }

    #[test]
    fn quiet_hours_and_days() {
        let r = review(Severity::Alert, &["person"], &[]);
        let night = Rule { quiet_from: Some("22:00".into()), quiet_to: Some("07:00".into()), ..Rule::default() };
        assert!(!night.matches(1, &r, at(23, 30)));
        assert!(!night.matches(1, &r, at(6, 59)));
        assert!(night.matches(1, &r, at(7, 0)));
        let day = Rule { quiet_from: Some("09:00".into()), quiet_to: Some("17:00".into()), ..Rule::default() };
        assert!(!day.matches(1, &r, at(12, 0)));
        assert!(day.matches(1, &r, at(18, 0)));
        let weekend_only = Rule { days_mask: 0b110_0000, ..Rule::default() };
        assert!(!weekend_only.matches(1, &r, at(12, 0)), "lundi exclu");
    }

    #[test]
    fn score_threshold() {
        let rule = Rule { min_score: 0.8, ..Rule::default() };
        assert!(!rule.accepts_score(None));
        assert!(!rule.accepts_score(Some(0.7)));
        assert!(rule.accepts_score(Some(0.85)));
        assert!(Rule::default().accepts_score(None));
    }

    #[test]
    fn known_faces_and_short_visits() {
        let ev = |label: &str, name: Option<&str>, start: f64, end: Option<f64>| -> Event {
            serde_json::from_value(serde_json::json!({
                "id": "e", "label": label, "camera": "a", "sub_label": name, "start_time": start, "end_time": end
            }))
            .unwrap()
        };
        let names = ["alice".to_owned()];
        let rule = Rule { skip_known: true, ..Rule::default() };
        let known = facts_of(&[ev("person", Some("alice"), 0.0, None), ev("dog", None, 0.0, None)], true, &names, 20.0);
        assert!(!rule.accepts(&known), "seule personne : connue");
        let stranger = facts_of(&[ev("person", Some("alice"), 0.0, None), ev("person", None, 0.0, None)], true, &names, 20.0);
        assert!(rule.accepts(&stranger));
        // « amazon » est un attribut, pas un nom reconnu.
        assert!(rule.accepts(&facts_of(&[ev("person", Some("amazon"), 0.0, None)], true, &[], 20.0)));
        assert!(rule.accepts(&facts_of(&[ev("person", Some("alice"), 0.0, None)], false, &names, 20.0)), "lecture partielle");

        let rule = Rule { confirm_secs: 5, ..Rule::default() };
        assert!(!rule.accepts(&facts_of(&[ev("person", None, 0.0, Some(2.0))], true, &[], 20.0)));
        assert!(rule.accepts(&facts_of(&[ev("person", None, 0.5, None)], true, &[], 5.0)));
    }

    #[test]
    fn title_names_recognised_people() {
        let mut r = review(Severity::Alert, &["person-verified", "dog"], &[]);
        assert_eq!(who(&r), "chien, personne");
        r.data.sub_labels = vec!["Alice".into()];
        assert_eq!(who(&r), "Alice, chien");
    }

    #[test]
    fn android_id_is_stable_and_positive() {
        assert_eq!(android_id(1, "a"), android_id(1, "a"));
        assert_ne!(android_id(1, "a"), android_id(2, "a"));
        assert!(android_id(7, "x") >= 0);
    }
}
