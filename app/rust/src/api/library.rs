//! Bibliothèque de visages et modèles de classification personnalisés de Frigate.
//! Les noms (visages, modèles, catégories, fichiers) viennent de Frigate ou de l'utilisateur :
//! chacun passe par `segment` avant d'entrer dans un chemin.

use super::control::{write, write_value};
use super::core::{core, run, CoreError};
use frigate_core::classify::{self, ModelKind, NewModel};
use frigate_core::control::{segment, Method};
use frigate_core::Error;
use serde_json::json;
use std::collections::BTreeMap;

pub struct LibraryImage {
    /// Nom du fichier chez Frigate (identifiant pour les actions).
    pub file: String,
    pub url: String,
}

pub struct FaceGroup {
    pub name: String,
    pub images: Vec<LibraryImage>,
}

/// Reconnaissance récente à trier : `<event>-<horodatage>-<nom>-<score>.webp`.
pub struct RecentFace {
    pub file: String,
    pub url: String,
    pub event_id: Option<String>,
    pub time: Option<f64>,
    /// Nom proposé par Frigate (« unknown » si inconnu).
    pub name: Option<String>,
    pub score: Option<f64>,
}

pub struct FaceLibrary {
    pub enabled: bool,
    pub faces: Vec<FaceGroup>,
    /// Plus récentes d'abord.
    pub recent: Vec<RecentFace>,
}

fn image_url(core: &frigate_core::Core, server_id: i64, dir: &[&str], file: &str) -> Option<String> {
    let mut path = String::from("/clips");
    for part in dir.iter().copied().chain([file]) {
        path.push('/');
        path.push_str(&segment(part).ok()?);
    }
    Some(core.proxy.url(server_id, &path))
}

pub async fn face_library(server_id: i64) -> Result<FaceLibrary, CoreError> {
    let core = core()?;
    run(async move {
        let conn = core.conn(server_id)?;
        let enabled = core.config(server_id).await?.face_recognition.enabled;
        let all: BTreeMap<String, Vec<String>> = conn.get_json("/api/faces").await?;
        let mut faces = Vec::new();
        let mut recent = Vec::new();
        for (name, files) in all {
            if name == "train" {
                recent = files
                    .into_iter()
                    .filter_map(|f| {
                        let url = image_url(&core, server_id, &["faces", "train"], &f)?;
                        Some(recent_face(f, url))
                    })
                    .collect();
            } else {
                let images = files
                    .into_iter()
                    .filter_map(|f| Some(LibraryImage { url: image_url(&core, server_id, &["faces", &name], &f)?, file: f }))
                    .collect();
                faces.push(FaceGroup { name, images });
            }
        }
        recent.sort_by(|a, b| b.time.unwrap_or(0.0).total_cmp(&a.time.unwrap_or(0.0)));
        Ok(FaceLibrary { enabled, faces, recent })
    })
    .await
}

fn recent_face(file: String, url: String) -> RecentFace {
    // Même découpage que l'interface web de Frigate (FaceLibrary.tsx).
    let stem = file.rsplit_once('.').map_or(file.as_str(), |(s, _)| s);
    let parts: Vec<&str> = stem.split('-').collect();
    let (event_id, time, name, score) = if parts.len() == 5 {
        (
            Some(format!("{}-{}", parts[0], parts[1])),
            parts[2].parse().ok(),
            Some(parts[3].to_owned()),
            parts[4].parse().ok(),
        )
    } else {
        (None, None, None, None)
    };
    RecentFace { file, url, event_id, time, name, score }
}

fn path(parts: &[&str]) -> Result<String, CoreError> {
    let mut out = String::from("/api");
    for p in parts {
        out.push('/');
        out.push_str(&segment(p)?);
    }
    Ok(out)
}

fn not_empty(name: &str) -> Result<String, CoreError> {
    let n = name.trim();
    if n.is_empty() { Err(Error::Config("nom vide".into()).into()) } else { Ok(n.replace(' ', "_")) }
}

/// Range une reconnaissance récente sous un nom (entraîne la reconnaissance).
pub async fn train_face(server_id: i64, name: String, training_file: String) -> Result<(), CoreError> {
    let name = not_empty(&name)?;
    segment(&training_file)?;
    write(server_id, Method::POST, path(&["faces", "train", &name, "classify"])?, json!({ "training_file": training_file })).await
}

/// Supprime des images d'un visage (`name` = « train » pour les reconnaissances récentes).
pub async fn delete_face_images(server_id: i64, name: String, files: Vec<String>) -> Result<(), CoreError> {
    for f in &files {
        segment(f)?;
    }
    write(server_id, Method::POST, path(&["faces", &name, "delete"])?, json!({ "ids": files })).await
}

/// Déplace une image vers un autre nom.
pub async fn reclassify_face(server_id: i64, name: String, file: String, new_name: String) -> Result<(), CoreError> {
    let new_name = not_empty(&new_name)?;
    segment(&file)?;
    write(server_id, Method::POST, path(&["faces", &name, "reclassify"])?, json!({ "id": file, "new_name": new_name })).await
}

pub async fn rename_face(server_id: i64, name: String, new_name: String) -> Result<(), CoreError> {
    let new_name = not_empty(&new_name)?;
    segment(&new_name)?;
    write(server_id, Method::PUT, path(&["faces", &name, "rename"])?, json!({ "new_name": new_name })).await
}

pub async fn create_face(server_id: i64, name: String) -> Result<(), CoreError> {
    let name = not_empty(&name)?;
    write(server_id, Method::POST, path(&["faces", &name, "create"])?, json!({})).await
}

/// Relance la reconnaissance sur une image récente.
pub async fn reprocess_face(server_id: i64, training_file: String) -> Result<(), CoreError> {
    segment(&training_file)?;
    write(server_id, Method::POST, "/api/faces/reprocess".into(), json!({ "training_file": training_file })).await
}

/// Ajoute une photo (JPEG, PNG ou WebP) à un visage.
pub async fn upload_face(server_id: i64, name: String, data: Vec<u8>) -> Result<(), CoreError> {
    let name = not_empty(&name)?;
    let mime = image_mime(&data).ok_or(Error::Config("image JPEG, PNG ou WebP attendue".into()))?;
    if data.len() > 20 << 20 {
        return Err(Error::TooLarge.into());
    }
    let p = path(&["faces", &name, "register"])?;
    let core = core()?;
    run(async move { core.conn(server_id)?.upload(&p, "face", mime, data).await }).await
}

fn image_mime(data: &[u8]) -> Option<&'static str> {
    match data {
        [0xFF, 0xD8, 0xFF, ..] => Some("image/jpeg"),
        [0x89, b'P', b'N', b'G', ..] => Some("image/png"),
        [b'R', b'I', b'F', b'F', _, _, _, _, b'W', b'E', b'B', b'P', ..] => Some("image/webp"),
        _ => None,
    }
}

/// Modèles de classification personnalisés déclarés dans la config Frigate.
pub async fn classification_models(server_id: i64) -> Result<Vec<String>, CoreError> {
    let core = core()?;
    run(async move { Ok(core.config(server_id).await?.classification.custom.into_keys().collect()) }).await
}

pub struct ClassCategory {
    pub name: String,
    pub images: Vec<LibraryImage>,
}

pub struct ClassificationModel {
    pub categories: Vec<ClassCategory>,
    /// Images récentes à classer.
    pub recent: Vec<LibraryImage>,
    pub has_trained: bool,
    pub last_training: Option<String>,
    pub new_images: u32,
    pub dataset_changed: bool,
}

pub async fn classification_model(server_id: i64, model: String) -> Result<ClassificationModel, CoreError> {
    let base = path(&["classification", &model])?;
    let core = core()?;
    run(async move {
        let conn = core.conn(server_id)?;
        let ds: serde_json::Value = conn.get_json(&format!("{base}/dataset")).await?;
        let recent_files: Vec<String> = conn.get_json(&format!("{base}/train")).await?;
        let categories = ds["categories"]
            .as_object()
            .map(|cats| {
                cats.iter()
                    .map(|(name, files)| ClassCategory {
                        name: name.clone(),
                        images: files
                            .as_array()
                            .into_iter()
                            .flatten()
                            .filter_map(|f| {
                                let f = f.as_str()?;
                                Some(LibraryImage { url: image_url(&core, server_id, &[&model, "dataset", name], f)?, file: f.to_owned() })
                            })
                            .collect(),
                    })
                    .collect()
            })
            .unwrap_or_default();
        let mut recent: Vec<LibraryImage> = recent_files
            .into_iter()
            .filter_map(|f| Some(LibraryImage { url: image_url(&core, server_id, &[&model, "train"], &f)?, file: f }))
            .collect();
        recent.sort_by(|a, b| b.file.cmp(&a.file)); // noms préfixés par l'horodatage (à vérifier)
        let meta = &ds["training_metadata"];
        Ok(ClassificationModel {
            categories,
            recent,
            has_trained: meta["has_trained"].as_bool().unwrap_or(false),
            last_training: meta["last_training_date"].as_str().map(str::to_owned),
            new_images: meta["new_images_count"].as_u64().unwrap_or(0) as u32,
            dataset_changed: meta["dataset_changed"].as_bool().unwrap_or(false),
        })
    })
    .await
}

/// Range une image récente dans une catégorie (créée au besoin par Frigate).
pub async fn categorize_image(server_id: i64, model: String, category: String, file: String) -> Result<(), CoreError> {
    let category = not_empty(&category)?;
    segment(&category)?;
    segment(&file)?;
    write(
        server_id,
        Method::POST,
        path(&["classification", &model, "dataset", "categorize"])?,
        json!({ "category": category, "training_file": file }),
    )
    .await
}

pub async fn delete_recent_images(server_id: i64, model: String, files: Vec<String>) -> Result<(), CoreError> {
    for f in &files {
        segment(f)?;
    }
    write(server_id, Method::POST, path(&["classification", &model, "train", "delete"])?, json!({ "ids": files })).await
}

pub async fn delete_dataset_images(server_id: i64, model: String, category: String, files: Vec<String>) -> Result<(), CoreError> {
    for f in &files {
        segment(f)?;
    }
    write(server_id, Method::POST, path(&["classification", &model, "dataset", &category, "delete"])?, json!({ "ids": files })).await
}

pub async fn reclassify_dataset_image(
    server_id: i64,
    model: String,
    category: String,
    file: String,
    new_category: String,
) -> Result<(), CoreError> {
    let new_category = not_empty(&new_category)?;
    segment(&file)?;
    write(
        server_id,
        Method::POST,
        path(&["classification", &model, "dataset", &category, "reclassify"])?,
        json!({ "id": file, "new_category": new_category }),
    )
    .await
}

/// Lance l'entraînement du modèle sur le jeu de données actuel.
pub async fn train_model(server_id: i64, model: String) -> Result<String, CoreError> {
    let resp = write_value(server_id, Method::POST, path(&["classification", &model, "train"])?, json!({})).await?;
    Ok(resp["message"].as_str().unwrap_or("Entraînement lancé").to_owned())
}

/// Zone d'une caméra pour un modèle d'état, de 0 à 1.
pub struct CameraCrop {
    pub camera: String,
    pub x1: f64,
    pub y1: f64,
    pub x2: f64,
    pub y2: f64,
}

/// Nouveau modèle : d'état si `object_label` est vide, d'objet sinon.
pub struct ModelSpec {
    pub name: String,
    pub classes: Vec<String>,
    pub crops: Vec<CameraCrop>,
    pub object_label: Option<String>,
    /// Modèle d'objet : attribut plutôt que sous-libellé.
    pub attribute: bool,
}

pub struct ImageClass {
    pub file: String,
    /// Classe du modèle, ou « none » (modèle d'objet).
    pub category: String,
}

fn new_model(spec: ModelSpec) -> NewModel {
    let kind = match spec.object_label {
        Some(label) => ModelKind::Object { label, attribute: spec.attribute },
        None => ModelKind::State { cameras: spec.crops.into_iter().map(|c| (c.camera, [c.x1, c.y1, c.x2, c.y2])).collect() },
    };
    NewModel { name: spec.name, kind, classes: spec.classes }
}

/// Valide le modèle sans rien envoyer (étape 1 de l'assistant).
pub fn check_model(spec: ModelSpec) -> Result<(), CoreError> {
    Ok(new_model(spec).validate()?)
}

/// Fait générer des images d'exemple par Frigate. Long : jusqu'à quelques minutes.
pub async fn generate_examples(server_id: i64, spec: ModelSpec) -> Result<(), CoreError> {
    let core = core()?;
    let model = new_model(spec);
    run(async move { classify::generate_examples(&*core.conn(server_id)?, &model).await }).await
}

/// Crée le modèle et range les images. Vrai si l'entraînement est lancé.
pub async fn create_classification_model(server_id: i64, spec: ModelSpec, images: Vec<ImageClass>) -> Result<bool, CoreError> {
    let core = core()?;
    let model = new_model(spec);
    let assigned: Vec<(String, String)> = images.into_iter().map(|i| (i.file, i.category)).collect();
    run(async move { classify::create_model(&*core.conn(server_id)?, &model, &assigned).await }).await
}

/// Supprime les images d'un modèle chez Frigate (abandon de l'assistant).
pub async fn delete_classification_data(server_id: i64, name: String) -> Result<(), CoreError> {
    let core = core()?;
    run(async move { classify::delete_model(&*core.conn(server_id)?, &name).await }).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recent_face_file_name_is_parsed_like_frigate() {
        let r = recent_face("1718000000.5-abc123-1718000010.25-alice-0.87.webp".into(), String::new());
        assert_eq!(r.event_id.as_deref(), Some("1718000000.5-abc123"));
        assert_eq!(r.time, Some(1718000010.25));
        assert_eq!(r.name.as_deref(), Some("alice"));
        assert_eq!(r.score, Some(0.87));
        let odd = recent_face("autre.webp".into(), String::new());
        assert!(odd.name.is_none() && odd.time.is_none());
    }

    #[test]
    fn paths_encode_every_name() {
        assert_eq!(path(&["faces", "Jean Pierre", "rename"]).unwrap(), "/api/faces/Jean%20Pierre/rename");
        assert!(path(&["faces", "../config", "delete"]).is_err());
    }

    #[test]
    fn only_images_are_uploaded() {
        assert_eq!(image_mime(&[0xFF, 0xD8, 0xFF, 0xE0]), Some("image/jpeg"));
        assert_eq!(image_mime(b"RIFF\0\0\0\0WEBPVP8 "), Some("image/webp"));
        assert_eq!(image_mime(b"<svg"), None);
    }
}
