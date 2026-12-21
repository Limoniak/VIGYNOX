//! Conseils contre les faux positifs : compare les objets signalés « Ce n'était rien » aux vraies
//! détections récentes, et propose un réglage de Frigate (seuil, masque d'objet, zones).

use crate::model::Event;
use crate::store::FalseAlarm;
use std::collections::BTreeMap;

/// Deux points du même endroit : distance maximale entre les pieds des objets, en part d'image.
const SAME_SPOT: f64 = 0.06;
/// Marge du masque autour des faux positifs.
const SPOT_MARGIN: f64 = 0.03;
/// Au-delà, Frigate raterait trop de vrais objets.
const MAX_THRESHOLD: f64 = 0.95;

#[derive(Debug, Clone, PartialEq)]
pub struct Advice {
    pub camera: String,
    pub label: String,
    pub false_count: usize,
    /// Meilleur score des faux positifs.
    pub false_max: Option<f64>,
    /// Vraies détections récentes comparées.
    pub real_count: usize,
    /// Seuil proposé, et part des vraies détections qu'il aurait fait perdre (0 à 1).
    pub threshold: Option<(f64, f64)>,
    /// Zone où les faux positifs se répètent `[x1, y1, x2, y2]`, et part des vraies détections qui y passent.
    pub spot: Option<([f64; 4], f64)>,
}

/// Point qu'un masque d'objet teste : milieu du bas du cadre.
fn foot(b: &[f64; 4]) -> (f64, f64) {
    (b[0] + b[2] / 2.0, b[1] + b[3])
}

/// Un conseil par caméra et objet signalés, les plus gênants d'abord. `recent` : détections récentes
/// de ces caméras ; celles signalées fausses en sont retirées. `current` : seuil actuel.
pub fn advise(alarms: &[FalseAlarm], recent: &[Event], current: impl Fn(&str, &str) -> f64) -> Vec<Advice> {
    let mut groups: BTreeMap<(&str, &str), Vec<&FalseAlarm>> = BTreeMap::new();
    for a in alarms {
        groups.entry((&a.camera, &a.label)).or_default().push(a);
    }
    let mut out: Vec<Advice> = groups
        .into_iter()
        .map(|((camera, label), list)| {
            let real: Vec<&Event> = recent
                .iter()
                .filter(|e| e.camera == camera && e.label == label && !alarms.iter().any(|a| a.event_id == e.id))
                .collect();
            let share = |n: usize| if real.is_empty() { 0.0 } else { n as f64 / real.len() as f64 };
            let false_max = list.iter().filter_map(|a| a.score).reduce(f64::max);
            let threshold = false_max.and_then(|max| {
                // Au-dessus du pire faux positif, arrondi au centième supérieur.
                let t = ((max * 100.0).floor() + 1.0) / 100.0;
                let lost = share(real.iter().filter(|e| e.threshold_score().is_some_and(|s| s < t)).count());
                (t <= MAX_THRESHOLD && t > current(camera, label) && lost <= 0.2).then_some((t, lost))
            });
            Advice {
                camera: camera.into(),
                label: label.into(),
                false_count: list.len(),
                false_max,
                real_count: real.len(),
                threshold,
                spot: spot(&list, &real),
            }
        })
        .collect();
    out.sort_by_key(|a| std::cmp::Reverse(a.false_count));
    out
}

/// Endroit où au moins la moitié des faux positifs se répètent (deux au minimum).
fn spot(list: &[&FalseAlarm], real: &[&Event]) -> Option<([f64; 4], f64)> {
    let feet: Vec<_> = list.iter().filter_map(|a| a.bbox.as_ref().map(foot)).collect();
    let near = |c: &(f64, f64)| -> Vec<(f64, f64)> {
        feet.iter().copied().filter(|p| (p.0 - c.0).hypot(p.1 - c.1) <= SAME_SPOT).collect()
    };
    let cluster = feet.iter().map(near).max_by_key(Vec::len)?;
    if cluster.len() < 2 || cluster.len() * 2 < list.len() {
        return None;
    }
    let edge = |f: fn(f64, f64) -> f64, y: bool| cluster.iter().map(|p| if y { p.1 } else { p.0 }).reduce(f).unwrap_or(0.0);
    let round = |v: f64| (v.clamp(0.0, 1.0) * 1000.0).round() / 1000.0;
    let r = [
        round(edge(f64::min, false) - SPOT_MARGIN),
        round(edge(f64::min, true) - SPOT_MARGIN),
        round(edge(f64::max, false) + SPOT_MARGIN),
        round(edge(f64::max, true) + SPOT_MARGIN),
    ];
    let feet_real: Vec<_> = real.iter().filter_map(|e| e.data.bbox.as_ref().map(foot)).collect();
    let inside = feet_real.iter().filter(|p| p.0 >= r[0] && p.0 <= r[2] && p.1 >= r[1] && p.1 <= r[3]).count();
    Some((r, if feet_real.is_empty() { 0.0 } else { inside as f64 / feet_real.len() as f64 }))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn alarm(id: &str, score: f64, x: f64) -> FalseAlarm {
        FalseAlarm { event_id: id.into(), camera: "allee".into(), label: "person".into(), score: Some(score), bbox: Some([x, 0.4, 0.1, 0.2]) }
    }

    fn event(id: &str, score: f64, x: f64) -> Event {
        serde_json::from_value(serde_json::json!({
            "id": id, "label": "person", "camera": "allee",
            "data": { "top_score": score, "score": 0.99, "box": [x, 0.6, 0.1, 0.3] }
        }))
        .unwrap()
    }

    #[test]
    fn proposes_a_threshold_that_keeps_real_people() {
        let alarms = [alarm("f1", 0.74, 0.1), alarm("f2", 0.71, 0.8)];
        let mut recent: Vec<_> = (0..9).map(|i| event(&format!("r{i}"), 0.85, 0.5)).collect();
        recent.push(event("faible", 0.72, 0.5));
        recent.push(event("f1", 0.74, 0.1)); // déjà signalé : ne compte pas comme vrai
        let a = &advise(&alarms, &recent, |_, _| 0.7)[0];
        assert_eq!((a.false_count, a.real_count), (2, 10));
        assert_eq!(a.threshold, Some((0.75, 0.1)));
        assert_eq!(a.spot, None, "deux endroits différents");
        assert_eq!(advise(&alarms, &recent, |_, _| 0.8)[0].threshold, None, "seuil déjà plus haut");
    }

    #[test]
    fn overlapping_scores_point_to_the_place_instead() {
        let alarms = [alarm("f1", 0.88, 0.30), alarm("f2", 0.90, 0.31), alarm("f3", 0.80, 0.9)];
        let recent: Vec<_> = (0..5).map(|i| event(&format!("r{i}"), 0.82, 0.7)).collect();
        let a = &advise(&alarms, &recent, |_, _| 0.7)[0];
        assert_eq!(a.threshold, None, "le seuil ferait perdre les vraies personnes");
        assert_eq!(a.spot, Some(([0.32, 0.57, 0.39, 0.63], 0.0)));
    }
}
