//! Entrées JNI du service de notifications Android (`NativeCore.kt`).
//! Le service tourne sans moteur Flutter : il appelle le core directement.

use crate::api::core::{core, open_core, RUNTIME};
use frigate_core::notify::NotificationRequest;
use frigate_core::realtime::Sink;
use jni::objects::{GlobalRef, JByteArray, JClass, JObject, JString, JValue};
use jni::sys::jstring;
use jni::{JNIEnv, JavaVM};
use std::sync::Arc;

/// Transmet les notifications à l'objet Kotlin `Notifier`.
struct JavaSink {
    vm: JavaVM,
    notifier: GlobalRef,
}

impl Sink for JavaSink {
    fn notify(&self, n: NotificationRequest) {
        self.with_env("notify", |env, notifier| {
            let camera = env.new_string(&n.camera)?;
            let title = env.new_string(&n.title)?;
            let body = env.new_string(&n.body)?;
            let link = env.new_string(&n.deep_link)?;
            let image = match &n.image {
                Some(bytes) => JObject::from(env.byte_array_from_slice(bytes)?),
                None => JObject::null(),
            };
            env.call_method(
                notifier,
                "notify",
                "(ILjava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;[BZI)V",
                &[
                    JValue::Int(n.android_id),
                    JValue::Object(&camera),
                    JValue::Object(&title),
                    JValue::Object(&body),
                    JValue::Object(&link),
                    JValue::Object(&image),
                    JValue::Bool(n.update_only.into()),
                    JValue::Int(n.threat_level.map_or(-1, i32::from)),
                ],
            )?;
            Ok(())
        });
    }

    fn auth_required(&self, server_id: i64) {
        self.with_env("authRequired", |env, notifier| {
            env.call_method(notifier, "authRequired", "(J)V", &[JValue::Long(server_id)])?;
            Ok(())
        });
    }

    fn camera_offline(&self, server_id: i64, camera: &str) {
        self.with_env("cameraOffline", |env, notifier| {
            let camera = env.new_string(camera)?;
            env.call_method(
                notifier,
                "cameraOffline",
                "(JLjava/lang/String;)V",
                &[JValue::Long(server_id), JValue::Object(&camera)],
            )?;
            Ok(())
        });
    }
}

impl JavaSink {
    /// Appelle Kotlin depuis un thread tokio. Une exception Kotlin est journalisée puis effacée :
    /// elle ne doit pas arrêter la surveillance.
    fn with_env(&self, what: &str, f: impl FnOnce(&mut JNIEnv, &JObject) -> jni::errors::Result<()>) {
        // Threads du runtime : attachés une fois pour toutes.
        let mut env = match self.vm.attach_current_thread_permanently() {
            Ok(env) => env,
            Err(e) => return tracing::warn!(error = %e, "JNI : attache impossible"),
        };
        // Cadre local : libère les références créées, le thread restant attaché.
        let res = env.with_local_frame(16, |env| f(env, self.notifier.as_obj()));
        if let Err(e) = res {
            let _ = env.exception_describe();
            let _ = env.exception_clear();
            tracing::warn!(error = %e, call = what, "JNI : appel Kotlin en échec");
        }
    }
}

/// Démarre le core (si l'interface ne l'a pas déjà fait) et la surveillance.
/// Renvoie `null`, ou le message d'erreur.
#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_frigatemobile_NativeCore_start<'l>(
    mut env: JNIEnv<'l>,
    _class: JClass<'l>,
    db_path: JString<'l>,
    data_key: JByteArray<'l>,
    notifier: JObject<'l>,
) -> jstring {
    let result = (|| -> Result<(), String> {
        let db_path: String = env.get_string(&db_path).map_err(|e| e.to_string())?.into();
        let key = env.convert_byte_array(&data_key).map_err(|e| e.to_string())?;
        let sink = JavaSink {
            vm: env.get_java_vm().map_err(|e| e.to_string())?,
            notifier: env.new_global_ref(notifier).map_err(|e| e.to_string())?,
        };
        let core = RUNTIME.block_on(open_core(db_path, key)).map_err(|e| e.message)?;
        let _rt = RUNTIME.enter(); // start_watchers lance des tâches tokio
        core.start_watchers(Arc::new(sink));
        Ok(())
    })();
    match result {
        Ok(()) => std::ptr::null_mut(),
        Err(msg) => env.new_string(msg).map_or(std::ptr::null_mut(), |s| s.into_raw()),
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_frigatemobile_NativeCore_stop(_env: JNIEnv, _class: JClass) {
    if let Ok(core) = core() {
        core.stop_watchers();
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_frigatemobile_NativeCore_networkChanged(_env: JNIEnv, _class: JClass) {
    if let Ok(core) = core() {
        core.network_changed();
    }
}

/// Données d'un widget d'écran d'accueil : choisit le serveur et la caméra (ceux demandés s'ils
/// existent encore, sinon les premiers), compte les alertes depuis `since` et écrit la dernière
/// image dans `image_path`. Renvoie un JSON `{server_id, server, camera, alerts}` ou `{error}`.
#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_frigatemobile_NativeCore_widget<'l>(
    mut env: JNIEnv<'l>,
    _class: JClass<'l>,
    db_path: JString<'l>,
    data_key: JByteArray<'l>,
    server_id: jni::sys::jlong,
    camera: JString<'l>,
    since: jni::sys::jdouble,
    image_path: JString<'l>,
) -> jstring {
    let out = (|| -> Result<serde_json::Value, String> {
        let db_path: String = env.get_string(&db_path).map_err(|e| e.to_string())?.into();
        let key = env.convert_byte_array(&data_key).map_err(|e| e.to_string())?;
        let camera: String = env.get_string(&camera).map_err(|e| e.to_string())?.into();
        let image_path: String = env.get_string(&image_path).map_err(|e| e.to_string())?.into();
        let core = RUNTIME.block_on(open_core(db_path, key)).map_err(|e| e.message)?;
        let fut = widget_data(core, server_id, camera, since, image_path);
        RUNTIME
            .block_on(async { tokio::time::timeout(std::time::Duration::from_secs(8), RUNTIME.spawn(fut)).await })
            .map_err(|_| "délai dépassé".to_owned())?
            .map_err(|e| e.to_string())?
    })();
    let json = out.unwrap_or_else(|e| serde_json::json!({ "error": e }));
    env.new_string(json.to_string()).map_or(std::ptr::null_mut(), |s| s.into_raw())
}

async fn widget_data(
    core: Arc<frigate_core::Core>,
    server_id: i64,
    camera: String,
    since: f64,
    image_path: String,
) -> Result<serde_json::Value, String> {
    let servers = core.servers().await.map_err(|e| e.to_string())?;
    let active: Vec<_> = servers.into_iter().filter(|s| core.conn(s.id).is_ok()).collect();
    let server = active.iter().find(|s| s.id == server_id).or(active.first()).ok_or("aucun serveur")?;
    let config = core.config(server.id).await.map_err(|e| e.to_string())?;
    let cams = crate::api::core::dashboard_cameras(&config);
    let cam = cams.iter().find(|c| c.name == camera).or(cams.first()).ok_or("aucune caméra")?;
    if !frigate_core::control::valid_camera(&cam.name) {
        return Err("caméra invalide".into());
    }
    let conn = core.conn(server.id).map_err(|e| e.to_string())?;
    let query = [("severity", "alert".to_owned()), ("after", format!("{since:.0}")), ("limit", "100".to_owned())];
    let alerts = core.reviews(server.id, &query).await.map(|r| r.len()).unwrap_or(0);
    let image = conn.get_bytes(&format!("/api/{}/latest.webp?height=270", cam.name), 2 << 20).await;
    match image {
        Ok(bytes) => std::fs::write(&image_path, bytes).map_err(|e| e.to_string())?,
        Err(_) => {
            let _ = std::fs::remove_file(&image_path); // pas d'image périmée affichée comme actuelle
        }
    }
    Ok(serde_json::json!({ "server_id": server.id, "server": server.name, "camera": cam.name, "alerts": alerts }))
}

/// Action « Silence 1 h » d'une notification : plus d'alerte de cette caméra pendant `minutes`.
/// Renvoie `null`, ou le message d'erreur.
#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_frigatemobile_NativeCore_snooze<'l>(
    mut env: JNIEnv<'l>,
    _class: JClass<'l>,
    db_path: JString<'l>,
    data_key: JByteArray<'l>,
    server_id: jni::sys::jlong,
    camera: JString<'l>,
    minutes: jni::sys::jint,
) -> jstring {
    let result = (|| -> Result<(), String> {
        let db_path: String = env.get_string(&db_path).map_err(|e| e.to_string())?.into();
        let key = env.convert_byte_array(&data_key).map_err(|e| e.to_string())?;
        let camera: String = env.get_string(&camera).map_err(|e| e.to_string())?.into();
        RUNTIME.block_on(open_core(db_path, key)).map_err(|e| e.message)?;
        let minutes = u32::try_from(minutes).map_err(|e| e.to_string())?;
        RUNTIME
            .block_on(crate::api::core::silence_camera(server_id, camera, minutes))
            .map_err(|e| e.message)
    })();
    match result {
        Ok(()) => std::ptr::null_mut(),
        Err(msg) => env.new_string(msg).map_or(std::ptr::null_mut(), |s| s.into_raw()),
    }
}

/// Action « Marquer vue » d'une notification : marque la review vue dans Frigate.
/// Renvoie `null`, ou le message d'erreur.
#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_frigatemobile_NativeCore_markReviewed<'l>(
    mut env: JNIEnv<'l>,
    _class: JClass<'l>,
    db_path: JString<'l>,
    data_key: JByteArray<'l>,
    server_id: jni::sys::jlong,
    review_id: JString<'l>,
) -> jstring {
    let result = (|| -> Result<(), String> {
        let db_path: String = env.get_string(&db_path).map_err(|e| e.to_string())?.into();
        let key = env.convert_byte_array(&data_key).map_err(|e| e.to_string())?;
        let review_id: String = env.get_string(&review_id).map_err(|e| e.to_string())?.into();
        RUNTIME.block_on(open_core(db_path, key)).map_err(|e| e.message)?;
        // Android coupe un récepteur de notification vers 10 s : on rend la main avant.
        // La notification reste alors affichée, l'utilisateur peut réessayer (marquer vue est idempotent).
        let write = crate::api::control::set_reviewed(server_id, vec![review_id], true);
        RUNTIME
            .block_on(tokio::time::timeout(std::time::Duration::from_secs(8), write))
            .map_err(|_| "délai dépassé".to_owned())?
            .map_err(|e| e.message)
    })();
    match result {
        Ok(()) => std::ptr::null_mut(),
        Err(msg) => env.new_string(msg).map_or(std::ptr::null_mut(), |s| s.into_raw()),
    }
}

/// Widget « Alertes récentes » : les `count` dernières alertes du premier serveur joignable, miniatures
/// écrites dans `dir/recent_<i>.webp`. Renvoie `{server_id, items: [{id, camera, label, start}]}` ou `{error}`.
#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_frigatemobile_NativeCore_recentAlerts<'l>(
    mut env: JNIEnv<'l>,
    _class: JClass<'l>,
    db_path: JString<'l>,
    data_key: JByteArray<'l>,
    count: jni::sys::jint,
    dir: JString<'l>,
) -> jstring {
    let out = (|| -> Result<serde_json::Value, String> {
        let db_path: String = env.get_string(&db_path).map_err(|e| e.to_string())?.into();
        let key = env.convert_byte_array(&data_key).map_err(|e| e.to_string())?;
        let dir: String = env.get_string(&dir).map_err(|e| e.to_string())?.into();
        let core = RUNTIME.block_on(open_core(db_path, key)).map_err(|e| e.message)?;
        let fut = recent_alerts(core, count.clamp(1, 5) as usize, dir);
        RUNTIME
            .block_on(async { tokio::time::timeout(std::time::Duration::from_secs(10), RUNTIME.spawn(fut)).await })
            .map_err(|_| "délai dépassé".to_owned())?
            .map_err(|e| e.to_string())?
    })();
    let json = out.unwrap_or_else(|e| serde_json::json!({ "error": e }));
    env.new_string(json.to_string()).map_or(std::ptr::null_mut(), |s| s.into_raw())
}

async fn recent_alerts(core: Arc<frigate_core::Core>, count: usize, dir: String) -> Result<serde_json::Value, String> {
    let servers = core.servers().await.map_err(|e| e.to_string())?;
    let server = servers.into_iter().find(|s| core.conn(s.id).is_ok()).ok_or("aucun serveur")?;
    let conn = core.conn(server.id).map_err(|e| e.to_string())?;
    let query = [("severity", "alert".to_owned()), ("limit", count.to_string())];
    let reviews = core.reviews(server.id, &query).await.map_err(|e| e.to_string())?;
    let mut items = Vec::new();
    for (i, r) in reviews.iter().take(count).enumerate() {
        let file = format!("{dir}/recent_{i}.webp");
        // Miniature absente ou en échec : pas d'image périmée d'une autre alerte.
        let thumb = match r.thumb_url_path() {
            Some(p) => conn.get_bytes(p, 1 << 20).await.ok(),
            None => None,
        };
        match thumb {
            Some(bytes) => std::fs::write(&file, bytes).map_err(|e| e.to_string())?,
            None => drop(std::fs::remove_file(&file)),
        }
        let label = r.labels().first().map(|l| frigate_core::model::label_name(l)).unwrap_or_default();
        items.push(serde_json::json!({ "id": r.id, "camera": r.camera, "label": label, "start": r.start_time }));
    }
    Ok(serde_json::json!({ "server_id": server.id, "items": items }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::core::{save_server, tls_fingerprint, AuthKindDto, ServerInput};

    /// Widget « Alertes récentes » sur le Frigate de démo (tools/frigate-demo) : ignoré sans FRIGATE_DEMO.
    #[test]
    fn recent_alerts_from_demo_frigate() {
        let (Ok(url), Ok(dir)) = (std::env::var("FRIGATE_DEMO"), std::env::var("FRIGATE_DEMO_DIR")) else {
            return;
        };
        let tmp = std::env::temp_dir().join(format!("recent-{}", std::process::id()));
        std::fs::create_dir_all(&tmp).unwrap();
        let out = RUNTIME.block_on(async {
            let core = open_core(tmp.join("t.db").display().to_string(), vec![7; 32]).await.unwrap();
            let password = std::fs::read_to_string(format!("{dir}/viewer.pw")).unwrap().trim().to_owned();
            save_server(ServerInput {
                id: 0,
                name: "Démo".into(),
                local_url: Some(url.clone()),
                remote_url: None,
                auth_kind: AuthKindDto::Frigate,
                username: Some("lecteur".into()),
                local_tls_pin: Some(tls_fingerprint(url).await.unwrap()),
                password: Some(password),
                remote_headers: vec![],
                client_identity_pem: None,
            })
            .await
            .unwrap();
            recent_alerts(core, 3, tmp.display().to_string()).await.unwrap()
        });
        let items = out["items"].as_array().unwrap();
        assert!(!items.is_empty(), "aucune alerte sur la démo : {out}");
        for (i, item) in items.iter().enumerate() {
            assert!(item["camera"].is_string() && item["start"].as_f64().unwrap() > 0.0);
            let image = std::fs::read(tmp.join(format!("recent_{i}.webp"))).unwrap();
            assert!(image.starts_with(b"RIFF") || image.starts_with(&[0xFF, 0xD8]), "miniature {i} illisible");
        }
        std::fs::remove_dir_all(&tmp).ok();
    }
}
