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
}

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

    fn in_quiet_hours(&self, t: NaiveTime) -> bool {
        let parse = |s: &Option<String>| s.as_deref().and_then(|v| NaiveTime::parse_from_str(v, "%H:%M").ok());
        match (parse(&self.quiet_from), parse(&self.quiet_to)) {
            (Some(from), Some(to)) if from < to => t >= from && t < to,
            (Some(from), Some(to)) if from > to => t >= from || t < to, // passe minuit
            _ => false,
        }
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
}

/// Traite un message `reviews` (WebSocket) ou une review issue du polling.
pub async fn handle(
    conn: &ServerConn,
    store: &Store,
    msg: &ReviewMsg,
    now_ts: f64,
    now_local: NaiveDateTime,
) -> Result<Option<NotificationRequest>, Error> {
    let review = &msg.after;
    let sid = conn.id;
    if store.is_snoozed(sid, &review.camera, now_ts).await? {
        return Ok(None);
    }
    let has_summary = review
        .data
        .metadata
        .as_ref()
        .is_some_and(|m| m.title.is_some() || m.short_summary.is_some());

    // Résumé GenAI arrivé après coup : on met à jour la notification existante.
    if has_summary && store.mark_summary_sent(sid, &review.id).await? {
        return Ok(Some(build(conn, review, true).await));
    }
    if msg.kind == ReviewMsgKind::Unknown {
        return Ok(None);
    }

    let candidates: Vec<_> = store
        .rules_for(sid)
        .await?
        .into_iter()
        .filter(|r| r.matches(sid, review, now_local))
        .collect();
    if candidates.is_empty() {
        return Ok(None);
    }
    if !candidates.iter().any(|r| r.accepts_score(None)) {
        let score = review_score(conn, review).await;
        if !candidates.iter().any(|r| r.accepts_score(score)) {
            return Ok(None);
        }
    }
    if !store.mark_notified(sid, &review.id, now_ts).await? {
        return Ok(None); // déjà notifiée
    }
    if has_summary {
        store.mark_summary_sent(sid, &review.id).await?;
    }
    Ok(Some(build(conn, review, false).await))
}

/// Meilleur score parmi les objets de la review (`None` si indisponible).
async fn review_score(conn: &ServerConn, review: &Review) -> Option<f64> {
    let mut best = None;
    for id in review.data.detections.iter().take(MAX_SCORE_LOOKUPS) {
        match conn.get_json::<Event>(&format!("/api/events/{id}")).await {
            Ok(ev) => best = [best, ev.best_score()].into_iter().flatten().reduce(f64::max),
            Err(e) => tracing::warn!(error = %e, "score indisponible"),
        }
    }
    best
}

async fn build(conn: &ServerConn, review: &Review, update_only: bool) -> NotificationRequest {
    let meta = review.data.metadata.clone().unwrap_or_default();
    let camera = review.camera.replace('_', " ");
    // shortcut: libellés en français codés en dur, à passer par l'i18n de l'app à l'étape 4.
    let title = meta.title.unwrap_or_else(|| format!("{camera} : {}", review.labels().join(", ")));
    let body = meta.short_summary.unwrap_or_else(|| match (review.data.zones.is_empty(), review.severity) {
        (false, _) => format!("Zones : {}", review.data.zones.join(", ")),
        (true, Severity::Alert) => "Alerte".into(),
        (true, _) => "Détection".into(),
    });
    let image = match review.thumb_url_path() {
        Some(path) => conn
            .get_bytes(path, MAX_THUMB_BYTES)
            .await
            .inspect_err(|e| tracing::warn!(error = %e, "miniature indisponible"))
            .ok(),
        None => None,
    };
    NotificationRequest {
        android_id: android_id(conn.id, &review.id),
        server_id: conn.id,
        review_id: review.id.clone(),
        camera: review.camera.clone(),
        title,
        body,
        image,
        deep_link: format!("frigate://review/{}/{}", conn.id, review.id),
        update_only,
        threat_level: meta.potential_threat_level,
    }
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
    fn android_id_is_stable_and_positive() {
        assert_eq!(android_id(1, "a"), android_id(1, "a"));
        assert_ne!(android_id(1, "a"), android_id(2, "a"));
        assert!(android_id(7, "x") >= 0);
    }
}
