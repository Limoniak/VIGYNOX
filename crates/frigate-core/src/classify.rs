//! Assistant de création d'un modèle de classification personnalisé, comme l'interface web de
//! Frigate (ClassificationModelWizardDialog) : exemples générés par Frigate, tri par l'utilisateur,
//! ajout du modèle à la config, rangement des images, entraînement.

use crate::control::{segment, valid_camera, Method};
use crate::net::ServerConn;
use crate::Error;
use serde_json::{json, Value};
use std::time::Duration;

/// Ce que le modèle classe.
#[derive(Debug, Clone)]
pub enum ModelKind {
    /// État d'une zone d'image (porte ouverte / fermée…) : un cadre par caméra, `[x1, y1, x2, y2]` de 0 à 1.
    State { cameras: Vec<(String, [f64; 4])> },
    /// Objet suivi (`label`) : le résultat devient un sous-libellé ou un attribut.
    Object { label: String, attribute: bool },
}

#[derive(Debug, Clone)]
pub struct NewModel {
    pub name: String,
    pub kind: ModelKind,
    pub classes: Vec<String>,
}

/// Catégorie réservée aux objets qui ne sont dans aucune classe.
pub const NONE: &str = "none";

fn bad(msg: &str) -> Error {
    Error::Config(msg.to_owned())
}

impl NewModel {
    pub fn validate(&self) -> Result<(), Error> {
        let n = &self.name;
        if n.is_empty() || n.len() > 64 || !valid_camera(n) {
            return Err(bad("nom du modèle : 1 à 64 caractères parmi lettres, chiffres, _ et -"));
        }
        if n.chars().all(|c| c.is_ascii_digit()) {
            return Err(bad("nom du modèle : pas uniquement des chiffres"));
        }
        let mut seen = std::collections::BTreeSet::new();
        for c in &self.classes {
            if c.trim() != c || c.is_empty() {
                return Err(bad("classe vide ou entourée d'espaces"));
            }
            if c.eq_ignore_ascii_case(NONE) {
                return Err(bad("« none » est réservé"));
            }
            segment(c)?;
            if !seen.insert(c.to_lowercase()) {
                return Err(bad("classe en double"));
            }
        }
        match &self.kind {
            ModelKind::State { cameras } => {
                if self.classes.len() < 2 {
                    return Err(bad("un modèle d'état a besoin d'au moins 2 classes"));
                }
                if cameras.is_empty() {
                    return Err(bad("choisissez au moins une caméra"));
                }
                for (cam, [x1, y1, x2, y2]) in cameras {
                    let inside = [x1, y1, x2, y2].iter().all(|v| (0.0..=1.0).contains(*v));
                    if !valid_camera(cam) || !inside || x1 >= x2 || y1 >= y2 {
                        return Err(bad("zone de caméra invalide"));
                    }
                }
            }
            ModelKind::Object { label, .. } => {
                if self.classes.is_empty() {
                    return Err(bad("ajoutez au moins une classe"));
                }
                if !valid_camera(label) {
                    return Err(bad("objet invalide"));
                }
            }
        }
        Ok(())
    }

    /// Entrée `classification.custom.<nom>` de la config Frigate.
    pub fn config(&self) -> Value {
        let mut c = json!({ "enabled": true, "name": self.name, "threshold": 0.8 });
        match &self.kind {
            ModelKind::State { cameras } => {
                let cams: serde_json::Map<String, Value> =
                    cameras.iter().map(|(name, crop)| (name.clone(), json!({ "crop": crop }))).collect();
                c["state_config"] = json!({ "cameras": cams, "motion": true });
            }
            ModelKind::Object { label, attribute } => {
                c["object_config"] =
                    json!({ "objects": [label], "classification_type": if *attribute { "attribute" } else { "sub_label" } });
            }
        }
        c
    }

    fn is_state(&self) -> bool {
        matches!(self.kind, ModelKind::State { .. })
    }
}

/// Demande à Frigate des images d'exemple (dossier `train` du modèle). Peut prendre une minute.
pub async fn generate_examples(conn: &ServerConn, model: &NewModel) -> Result<(), Error> {
    model.validate()?;
    let body = match &model.kind {
        ModelKind::State { cameras } => {
            let cams: serde_json::Map<String, Value> = cameras.iter().map(|(n, c)| (n.clone(), json!(c))).collect();
            ("/api/classification/generate_examples/state", json!({ "model_name": model.name, "cameras": cams }))
        }
        ModelKind::Object { label, .. } => {
            ("/api/classification/generate_examples/object", json!({ "model_name": model.name, "label": label }))
        }
    };
    conn.write_json_within(Method::POST, body.0, &body.1, Duration::from_secs(300)).await?;
    Ok(())
}

/// Crée le modèle. `assigned` : image d'exemple → classe (ou `none` pour un modèle d'objet).
/// Renvoie vrai si l'entraînement a été lancé.
pub async fn create_model(conn: &ServerConn, model: &NewModel, assigned: &[(String, String)]) -> Result<bool, Error> {
    model.validate()?;
    for (file, class) in assigned {
        segment(file)?;
        let known = model.classes.contains(class) || (!model.is_state() && class == NONE);
        if !known {
            return Err(bad("image rangée dans une classe inconnue"));
        }
    }
    let name = &model.name;
    conn.write_json(
        Method::PUT,
        "/api/config/set",
        &json!({
            "requires_restart": 0,
            "update_topic": format!("config/classification/custom/{name}"),
            "config_data": { "classification": { "custom": { name.clone(): model.config() } } },
        }),
    )
    .await?;
    let base = format!("/api/classification/{}", segment(name)?);
    for (file, class) in assigned {
        conn.write_json(
            Method::POST,
            &format!("{base}/dataset/categorize"),
            &json!({ "training_file": file, "category": class }),
        )
        .await?;
    }
    if model.is_state() {
        // Toute image d'un modèle d'état doit être classée : le reste est jeté.
        let left: Vec<String> = conn.get_json(&format!("{base}/train")).await?;
        let left: Vec<&String> = left.iter().filter(|f| !assigned.iter().any(|(a, _)| a == *f)).collect();
        if !left.is_empty() {
            conn.write_json(Method::POST, &format!("{base}/train/delete"), &json!({ "ids": left })).await?;
        }
    }
    let used: std::collections::BTreeSet<&str> =
        assigned.iter().map(|(_, c)| c.as_str()).filter(|c| *c != NONE).collect();
    for class in model.classes.iter().filter(|c| !used.contains(c.as_str())) {
        conn.write_json(Method::POST, &format!("{base}/dataset/{}/create", segment(class)?), &json!({})).await?;
    }
    // Comme Frigate : un modèle d'état s'entraîne quand chaque classe a un exemple ; un modèle d'objet, dès une.
    let train = if model.is_state() { used.len() == model.classes.len() } else { !used.is_empty() };
    if train {
        conn.write_json(Method::POST, &format!("{base}/train"), &json!({})).await?;
    }
    Ok(train)
}

/// Supprime les données d'un modèle (abandon de l'assistant, ou modèle existant).
pub async fn delete_model(conn: &ServerConn, name: &str) -> Result<(), Error> {
    conn.write_json(Method::DELETE, &format!("/api/classification/{}", segment(name)?), &json!({})).await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn state(classes: &[&str]) -> NewModel {
        NewModel {
            name: "portail".into(),
            kind: ModelKind::State { cameras: vec![("allee".into(), [0.1, 0.2, 0.4, 0.5])] },
            classes: classes.iter().map(|c| c.to_string()).collect(),
        }
    }

    #[test]
    fn validation_rules_match_frigate_wizard() {
        assert!(state(&["ouvert", "fermé"]).validate().is_ok());
        assert!(state(&["ouvert"]).validate().is_err(), "état : 2 classes");
        assert!(state(&["ouvert", "None"]).validate().is_err());
        assert!(state(&["a", "A"]).validate().is_err());
        assert!(state(&["a", "b/c"]).validate().is_err());
        let mut m = state(&["a", "b"]);
        m.name = "123".into();
        assert!(m.validate().is_err());
        m.name = "../x".into();
        assert!(m.validate().is_err());
        let mut m = state(&["a", "b"]);
        m.kind = ModelKind::State { cameras: vec![("allee".into(), [0.5, 0.2, 0.4, 0.5])] };
        assert!(m.validate().is_err(), "x1 < x2");
        let o = NewModel {
            name: "livreur".into(),
            kind: ModelKind::Object { label: "person".into(), attribute: false },
            classes: vec!["dhl".into()],
        };
        assert!(o.validate().is_ok());
    }

    #[test]
    fn config_has_frigate_shape() {
        let c = state(&["a", "b"]).config();
        assert_eq!(c["state_config"]["cameras"]["allee"]["crop"], json!([0.1, 0.2, 0.4, 0.5]));
        assert_eq!(c["threshold"], json!(0.8));
        let o = NewModel {
            name: "x".into(),
            kind: ModelKind::Object { label: "car".into(), attribute: true },
            classes: vec!["taxi".into()],
        };
        assert_eq!(o.config()["object_config"], json!({ "objects": ["car"], "classification_type": "attribute" }));
    }
}
