//! Administration de Frigate, toujours à la demande de l'utilisateur : descriptions IA et sous-libellés,
//! dossiers d'exports, groupes de caméras, fichier de configuration, chat avec l'IA de Frigate.

use super::control::{check_camera, write, write_value};
use super::core::{CoreError, core, run};
use frigate_core::Error;
use frigate_core::control::{Method, valid_id};
use serde_json::{Value, json};
use std::time::Duration;

fn invalid(what: &str) -> CoreError {
    Error::Config(format!("{what} invalide")).into()
}

fn check_id(id: &str) -> Result<(), CoreError> {
    if valid_id(id) {
        Ok(())
    } else {
        Err(invalid("identifiant"))
    }
}

/// Texte saisi : sans espaces autour, `max` caractères au plus.
fn clean(s: &str, max: usize) -> String {
    s.trim().chars().take(max).collect()
}

// --- Objets suivis -------------------------------------------------------------------------------

/// Remplace la description IA d'un objet suivi (vide : l'efface).
pub async fn set_description(
    server_id: i64,
    event_id: String,
    description: String,
) -> Result<(), CoreError> {
    check_id(&event_id)?;
    let d = clean(&description, 10_000);
    write(
        server_id,
        Method::POST,
        format!("/api/events/{event_id}/description"),
        json!({ "description": d }),
    )
    .await
}

/// Redemande une description à l'IA de Frigate, depuis la capture ou les miniatures.
pub async fn regenerate_description(
    server_id: i64,
    event_id: String,
    from_snapshot: bool,
) -> Result<(), CoreError> {
    check_id(&event_id)?;
    let source = if from_snapshot {
        "snapshot"
    } else {
        "thumbnails"
    };
    write(
        server_id,
        Method::PUT,
        format!("/api/events/{event_id}/description/regenerate?source={source}"),
        json!({}),
    )
    .await
}

/// Change le sous-libellé (nom, plaque…) d'un objet suivi ; vide : l'efface.
pub async fn set_sub_label(
    server_id: i64,
    event_id: String,
    sub_label: String,
) -> Result<(), CoreError> {
    check_id(&event_id)?;
    let s = clean(&sub_label, 100);
    write(
        server_id,
        Method::POST,
        format!("/api/events/{event_id}/sub_label"),
        json!({ "subLabel": s }),
    )
    .await
}

// --- Dossiers d'exports (« cases ») -----------------------------------------------------------------

pub struct ExportCaseView {
    pub id: String,
    pub name: String,
    pub description: Option<String>,
}

/// Dossiers d'exports, les plus récents d'abord.
pub async fn list_export_cases(server_id: i64) -> Result<Vec<ExportCaseView>, CoreError> {
    let core = core()?;
    run(async move {
        let cases: Vec<Value> = core.conn(server_id)?.get_json("/api/cases").await?;
        Ok(cases
            .into_iter()
            .filter_map(|c| {
                Some(ExportCaseView {
                    id: c["id"].as_str()?.to_owned(),
                    name: c["name"].as_str().unwrap_or_default().to_owned(),
                    description: c["description"]
                        .as_str()
                        .filter(|d| !d.is_empty())
                        .map(str::to_owned),
                })
            })
            .collect())
    })
    .await
}

fn case_name(name: &str) -> Result<String, CoreError> {
    let n = clean(name, 100);
    if n.is_empty() {
        Err(invalid("nom du dossier"))
    } else {
        Ok(n)
    }
}

/// Crée un dossier et rend son identifiant.
pub async fn create_export_case(
    server_id: i64,
    name: String,
    description: String,
) -> Result<String, CoreError> {
    let body = json!({ "name": case_name(&name)?, "description": clean(&description, 2000) });
    let resp = write_value(server_id, Method::POST, "/api/cases".into(), body).await?;
    resp["id"]
        .as_str()
        .map(str::to_owned)
        .ok_or_else(|| invalid("réponse de Frigate"))
}

pub async fn update_export_case(
    server_id: i64,
    id: String,
    name: String,
    description: String,
) -> Result<(), CoreError> {
    check_id(&id)?;
    let body = json!({ "name": case_name(&name)?, "description": clean(&description, 2000) });
    write(server_id, Method::PATCH, format!("/api/cases/{id}"), body).await
}

/// Supprime un dossier ; ses exports sont supprimés avec lui ou seulement sortis du dossier.
pub async fn delete_export_case(
    server_id: i64,
    id: String,
    delete_exports: bool,
) -> Result<(), CoreError> {
    check_id(&id)?;
    write(
        server_id,
        Method::DELETE,
        format!("/api/cases/{id}?delete_exports={delete_exports}"),
        json!({}),
    )
    .await
}

/// Range des exports dans un dossier (`None` : hors dossier).
pub async fn move_exports(
    server_id: i64,
    ids: Vec<String>,
    case_id: Option<String>,
) -> Result<(), CoreError> {
    if ids.is_empty() {
        return Err(invalid("liste d'exports"));
    }
    ids.iter().chain(&case_id).try_for_each(|i| check_id(i))?;
    write(
        server_id,
        Method::POST,
        "/api/exports/reassign".into(),
        json!({ "ids": ids, "export_case_id": case_id }),
    )
    .await
}

// --- Groupes de caméras ---------------------------------------------------------------------------

/// Nom de groupe comme l'interface Frigate (espaces → `_`, pas de point, pas « default »),
/// limité aux lettres, chiffres, `_` et `-` : c'est une clé de la config YAML.
fn group_name(name: &str) -> Result<String, CoreError> {
    let n = name.split_whitespace().collect::<Vec<_>>().join("_");
    let ok = (2..=64).contains(&n.chars().count())
        && !n.eq_ignore_ascii_case("default")
        && n.chars()
            .all(|c| c.is_alphanumeric() || c == '_' || c == '-');
    if ok {
        Ok(n)
    } else {
        Err(invalid("nom de groupe"))
    }
}

fn group_update(
    old_name: Option<&str>,
    name: &str,
    cameras: &[String],
    icon: &str,
    order: i64,
) -> Value {
    let mut groups = serde_json::Map::new();
    // Renommage : l'ancienne clé est supprimée (valeur nulle) avant d'écrire la nouvelle.
    if let Some(old) = old_name.filter(|o| *o != name) {
        groups.insert(old.to_owned(), Value::Null);
    }
    groups.insert(
        name.to_owned(),
        json!({ "cameras": cameras, "icon": icon, "order": order }),
    );
    json!({ "requires_restart": 0, "config_data": { "camera_groups": groups } })
}

/// Crée ou modifie un groupe (`old_name` : nom actuel en cas de modification). Rend le nom enregistré.
pub async fn save_camera_group(
    server_id: i64,
    old_name: Option<String>,
    name: String,
    cameras: Vec<String>,
    icon: String,
    order: i64,
) -> Result<String, CoreError> {
    let name = group_name(&name)?;
    if let Some(o) = &old_name {
        group_name(o)?;
    }
    cameras.iter().try_for_each(|c| check_camera(c))?;
    if !icon.starts_with("Lu") || !icon.chars().all(|c| c.is_ascii_alphanumeric()) {
        return Err(invalid("icône"));
    }
    let body = group_update(old_name.as_deref(), &name, &cameras, &icon, order);
    write(server_id, Method::PUT, "/api/config/set".into(), body).await?;
    Ok(name)
}

pub async fn delete_camera_group(server_id: i64, name: String) -> Result<(), CoreError> {
    let name = group_name(&name)?;
    let body = json!({ "requires_restart": 0, "config_data": { "camera_groups": { name: null } } });
    write(server_id, Method::PUT, "/api/config/set".into(), body).await
}

// --- Journaux -------------------------------------------------------------------------------------

/// Fin d'un journal de Frigate.
pub struct LogTail {
    /// Lignes dans le journal (après regroupement des répétitions par Frigate).
    pub total: u32,
    /// Dernières lignes, la plus récente à la fin.
    pub lines: Vec<String>,
}

/// Dernières lignes du journal d'un service : `frigate`, `go2rtc` ou `nginx` (administrateurs).
pub async fn service_logs(server_id: i64, service: String, lines: u32) -> Result<LogTail, CoreError> {
    if !["frigate", "go2rtc", "nginx"].contains(&service.as_str()) {
        return Err(invalid("service"));
    }
    // Frigate découpe la liste en Python : `start` négatif = les N dernières.
    let path = format!("/api/logs/{service}?start=-{}", lines.clamp(1, 5000));
    let core = core()?;
    run(async move {
        let v: Value = core.conn(server_id)?.get_json(&path).await?;
        Ok(log_tail(&v))
    })
    .await
}

fn log_tail(v: &Value) -> LogTail {
    let lines: Vec<String> = v
        .get("lines")
        .and_then(Value::as_array)
        .map(|a| a.iter().filter_map(|l| l.as_str().map(str::to_owned)).collect())
        .unwrap_or_default();
    let total = v.get("totalLines").and_then(Value::as_u64).map_or(lines.len() as u32, |t| t as u32);
    LogTail { total, lines }
}

// --- Fichier de configuration ---------------------------------------------------------------------

/// Fichier de configuration YAML de Frigate (administrateurs).
pub async fn config_raw(server_id: i64) -> Result<String, CoreError> {
    let core = core()?;
    run(async move {
        core.conn(server_id)?
            .get_json::<String>("/api/config/raw")
            .await
    })
    .await
}

/// Enregistre la configuration (Frigate la valide d'abord et renvoie la ligne fautive sinon).
pub async fn save_config(server_id: i64, yaml: String, restart: bool) -> Result<(), CoreError> {
    if yaml.trim().is_empty() {
        return Err(invalid("configuration"));
    }
    let core = core()?;
    run(async move { core.conn(server_id)?.save_config(&yaml, restart).await }).await
}

// --- Chat avec l'IA de Frigate ----------------------------------------------------------------------

/// Action d'écriture que l'IA veut faire : Frigate attend l'accord de l'utilisateur.
pub struct PendingTool {
    pub id: String,
    pub name: String,
    /// Arguments en JSON, pour affichage.
    pub arguments: String,
}

pub struct ToolDecision {
    pub id: String,
    pub approve: bool,
}

pub struct ChatReply {
    pub text: Option<String>,
    /// Conversation complète, à renvoyer telle quelle au tour suivant (JSON).
    pub chain: String,
    pub pending: Vec<PendingTool>,
}

fn chat_body(
    chain: &str,
    text: Option<String>,
    decisions: &[ToolDecision],
) -> Result<Value, CoreError> {
    let mut messages: Vec<Value> = if chain.is_empty() {
        Vec::new()
    } else {
        serde_json::from_str(chain).map_err(|_| invalid("conversation"))?
    };
    if let Some(t) = text.map(|t| clean(&t, 4000)).filter(|t| !t.is_empty()) {
        messages.push(json!({ "role": "user", "content": t }));
    }
    let decisions: serde_json::Map<String, Value> = decisions
        .iter()
        .map(|d| {
            (
                d.id.clone(),
                json!(if d.approve { "approve" } else { "reject" }),
            )
        })
        .collect();
    if messages.is_empty() {
        return Err(invalid("message"));
    }
    Ok(json!({ "messages": messages, "stream": false, "tool_decisions": decisions }))
}

fn chat_reply(resp: &Value) -> ChatReply {
    let msg = &resp["message"];
    let pending = if resp["finish_reason"] == "approval_required" {
        msg["tool_calls"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|t| {
                Some(PendingTool {
                    id: t["id"].as_str()?.to_owned(),
                    name: t["name"].as_str().unwrap_or_default().to_owned(),
                    arguments: t["arguments"].to_string(),
                })
            })
            .collect()
    } else {
        Vec::new()
    };
    ChatReply {
        text: msg["content"]
            .as_str()
            .filter(|t| !t.trim().is_empty())
            .map(str::to_owned),
        chain: resp["messages"].to_string(),
        pending,
    }
}

/// Un tour de conversation : `chain` vient du tour précédent (vide au début), `text` est le message
/// de l'utilisateur, `decisions` répond à une demande d'accord.
pub async fn chat(
    server_id: i64,
    chain: String,
    text: Option<String>,
    decisions: Vec<ToolDecision>,
) -> Result<ChatReply, CoreError> {
    let body = chat_body(&chain, text, &decisions)?;
    let core = core()?;
    run(async move {
        let conn = core.conn(server_id)?;
        let resp = conn
            .write_json_within(
                Method::POST,
                "/api/chat/completion",
                &body,
                Duration::from_secs(180),
            )
            .await?;
        Ok(chat_reply(&resp))
    })
    .await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn group_names_follow_frigate_rules() {
        assert_eq!(group_name(" Jardin  nord ").unwrap(), "Jardin_nord");
        for bad in ["a", "default", "a.b", "a/b", "x\u{0}y"] {
            assert!(group_name(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn renaming_a_group_deletes_the_old_key_first() {
        let v = group_update(Some("old"), "neuf", &["cour".into()], "LuCar", 2);
        let groups = v["config_data"]["camera_groups"].as_object().unwrap();
        assert_eq!(groups.keys().collect::<Vec<_>>(), ["old", "neuf"]);
        assert!(groups["old"].is_null());
        assert_eq!(
            groups["neuf"],
            json!({ "cameras": ["cour"], "icon": "LuCar", "order": 2 })
        );
        assert_eq!(
            group_update(Some("neuf"), "neuf", &[], "LuCar", 0)["config_data"]["camera_groups"]
                .as_object()
                .unwrap()
                .len(),
            1
        );
    }

    #[test]
    fn chat_turns_replay_the_chain_and_read_approvals() {
        let b = chat_body("", Some(" Qui est passé ? ".into()), &[]).unwrap();
        assert_eq!(
            b["messages"],
            json!([{ "role": "user", "content": "Qui est passé ?" }])
        );
        let chain = json!([{ "role": "system", "content": "s" }]).to_string();
        let b = chat_body(
            &chain,
            None,
            &[ToolDecision {
                id: "c1".into(),
                approve: false,
            }],
        )
        .unwrap();
        assert_eq!(b["messages"].as_array().unwrap().len(), 1);
        assert_eq!(b["tool_decisions"], json!({ "c1": "reject" }));
        assert!(chat_body("", None, &[]).is_err());
        assert!(chat_body("pas du json", Some("x".into()), &[]).is_err());

        let r = chat_reply(&json!({
            "message": { "role": "assistant", "content": null,
                         "tool_calls": [{ "id": "c1", "name": "set_camera_state", "arguments": { "camera": "cour" } }] },
            "finish_reason": "approval_required",
            "messages": [{ "role": "user", "content": "x" }],
        }));
        assert!(r.text.is_none());
        assert_eq!(r.pending.len(), 1);
        assert_eq!(r.pending[0].arguments, r#"{"camera":"cour"}"#);
        assert_eq!(r.chain, r#"[{"role":"user","content":"x"}]"#);
    }

    #[test]
    fn log_tail_reads_frigate_response() {
        let t = log_tail(&json!({"totalLines": 1200, "lines": ["a", "b", 3]}));
        assert_eq!(t.total, 1200);
        assert_eq!(t.lines, ["a", "b"]);
        let empty = log_tail(&json!({"success": false}));
        assert_eq!((empty.total, empty.lines.len()), (0, 0));
    }
}
