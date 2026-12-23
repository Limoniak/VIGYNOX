//! Entrées JNI du service de notifications Android (`NativeCore.kt`).
//! Le service tourne sans moteur Flutter : il appelle le core directement.

use crate::api::alerts::notification_json;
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
            let json = env.new_string(notification_json(&n))?;
            let image = match &n.image {
                Some(bytes) => JObject::from(env.byte_array_from_slice(bytes)?),
                None => JObject::null(),
            };
            env.call_method(notifier, "notify", "(Ljava/lang/String;[B)V", &[JValue::Object(&json), JValue::Object(&image)])?;
            Ok(())
        });
    }

    fn auth_required(&self, server_id: i64, sso: bool) {
        self.with_env("authRequired", |env, notifier| {
            env.call_method(notifier, "authRequired", "(JZ)V", &[JValue::Long(server_id), JValue::Bool(sso.into())])?;
            Ok(())
        });
    }

    fn camera_offline(&self, server_id: i64, camera: &str, label: &str) {
        self.with_env("cameraOffline", |env, notifier| {
            let (camera, label) = (env.new_string(camera)?, env.new_string(label)?);
            env.call_method(
                notifier,
                "cameraOffline",
                "(JLjava/lang/String;Ljava/lang/String;)V",
                &[JValue::Long(server_id), JValue::Object(&camera), JValue::Object(&label)],
            )?;
            Ok(())
        });
    }

    fn server_down(&self, server_id: i64, name: &str, down: bool) -> bool {
        self.with_env("serverDown", |env, notifier| {
            let name = env.new_string(name)?;
            env.call_method(
                notifier,
                "serverDown",
                "(JLjava/lang/String;Z)Z",
                &[JValue::Long(server_id), JValue::Object(&name), JValue::Bool(down.into())],
            )?
            .z()
        })
        .unwrap_or(true)
    }
}

impl JavaSink {
    /// Appelle Kotlin depuis un thread tokio. Une exception Kotlin est journalisée puis effacée :
    /// elle ne doit pas arrêter la surveillance.
    fn with_env<T>(&self, what: &str, f: impl FnOnce(&mut JNIEnv, &JObject) -> jni::errors::Result<T>) -> Option<T> {
        // Threads du runtime : attachés une fois pour toutes.
        let mut env = match self.vm.attach_current_thread_permanently() {
            Ok(env) => env,
            Err(e) => {
                tracing::warn!(error = %e, "JNI : attache impossible");
                return None;
            }
        };
        // Cadre local : libère les références créées, le thread restant attaché.
        let res = env.with_local_frame(16, |env| f(env, self.notifier.as_obj()));
        res.inspect_err(|e| {
            let _ = env.exception_describe();
            let _ = env.exception_clear();
            tracing::warn!(error = %e, call = what, "JNI : appel Kotlin en échec");
        })
        .ok()
    }
}

/// Démarre le core (si l'interface ne l'a pas déjà fait) et la surveillance.
/// Renvoie `null`, ou le message d'erreur.
#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_vigynox_NativeCore_start<'l>(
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
pub extern "system" fn Java_io_github_limoniak_vigynox_NativeCore_stop(_env: JNIEnv, _class: JClass) {
    if let Ok(core) = core() {
        core.stop_watchers();
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_vigynox_NativeCore_networkChanged(_env: JNIEnv, _class: JClass) {
    if let Ok(core) = core() {
        core.network_changed();
    }
}

/// Téléphone en veille : lectures espacées au lieu de la connexion permanente.
#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_vigynox_NativeCore_setPolling(_env: JNIEnv, _class: JClass, on: jni::sys::jboolean) {
    if let Ok(core) = core() {
        core.set_polling(on != 0);
    }
}

/// Une lecture. Bloquant, 55 s au plus.
#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_vigynox_NativeCore_poll(_env: JNIEnv, _class: JClass) {
    if let Ok(core) = core() {
        RUNTIME.block_on(core.poll());
    }
}

/// Serveurs et clés en JSON : `[[id, clé], …]`.
fn keys_json(env: JNIEnv, keys: Result<Vec<(i64, String)>, frigate_core::Error>) -> jstring {
    let json = serde_json::json!(keys.unwrap_or_default()).to_string();
    env.new_string(json).map_or(std::ptr::null_mut(), |s| s.into_raw())
}

/// Réveil par Google : clé de chaque Frigate prêt à notifier. Bloquant (réseau).
#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_vigynox_NativeCore_pushKeys(env: JNIEnv, _class: JClass) -> jstring {
    let keys = core().map(|c| RUNTIME.block_on(c.push_keys())).unwrap_or(Ok(Vec::new()));
    keys_json(env, keys)
}

/// Google abandonné ; rend les clés dont annuler l'inscription.
#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_vigynox_NativeCore_pushForget(env: JNIEnv, _class: JClass) -> jstring {
    let keys = core().map(|c| RUNTIME.block_on(c.push_forget())).unwrap_or(Ok(Vec::new()));
    keys_json(env, keys)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_vigynox_NativeCore_pushReady(_env: JNIEnv, _class: JClass) -> jni::sys::jboolean {
    core().is_ok_and(|c| RUNTIME.block_on(c.push_ready())).into()
}

/// Jeton donné par Google. Bloquant (réseau).
#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_vigynox_NativeCore_pushRegistered(mut env: JNIEnv, _class: JClass, id: jni::sys::jlong, token: JString) {
    if let (Ok(core), Ok(token)) = (core(), env.get_string(&token))
        && let Err(e) = RUNTIME.block_on(core.push_registered(id, &String::from(token)))
    {
        tracing::warn!(server = id, error = %e, "réveil par Google non inscrit");
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_vigynox_NativeCore_pushFailed(mut env: JNIEnv, _class: JClass, id: jni::sys::jlong, reason: JString) {
    if let (Ok(core), Ok(reason)) = (core(), env.get_string(&reason)) {
        let _ = RUNTIME.block_on(core.push_failed(id, &String::from(reason)));
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_vigynox_NativeCore_pushReceived(mut env: JNIEnv, _class: JClass, id: jni::sys::jlong, key: JString) {
    if let (Ok(core), Ok(key)) = (core(), env.get_string(&key)) {
        let _ = RUNTIME.block_on(core.push_received(id, &String::from(key)));
    }
}

/// Données d'un widget d'écran d'accueil : choisit le serveur et la caméra (ceux demandés s'ils
/// existent encore, sinon les premiers), compte les alertes depuis `since` et écrit la dernière
/// image dans `image_path`. Renvoie un JSON `{server_id, server, camera, alerts}` ou `{error}`.
#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_vigynox_NativeCore_widget<'l>(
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

/// Bouton d'une notification : `snooze` (`target` = caméra, silence d'une heure), `snooze30` (30 min), `reviewed` ou `false`
/// (`target` = review : marquée vue, ou signalée fausse). Renvoie `null`, ou le message d'erreur.
#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_vigynox_NativeCore_alertAction<'l>(
    mut env: JNIEnv<'l>,
    _class: JClass<'l>,
    db_path: JString<'l>,
    data_key: JByteArray<'l>,
    server_id: jni::sys::jlong,
    action: JString<'l>,
    target: JString<'l>,
) -> jstring {
    let result = (|| -> Result<(), String> {
        let db_path: String = env.get_string(&db_path).map_err(|e| e.to_string())?.into();
        let key = env.convert_byte_array(&data_key).map_err(|e| e.to_string())?;
        let action: String = env.get_string(&action).map_err(|e| e.to_string())?.into();
        let target: String = env.get_string(&target).map_err(|e| e.to_string())?.into();
        RUNTIME.block_on(open_core(db_path, key)).map_err(|e| e.message)?;
        alert_action(server_id, &action, target)
    })();
    match result {
        Ok(()) => std::ptr::null_mut(),
        Err(msg) => env.new_string(msg).map_or(std::ptr::null_mut(), |s| s.into_raw()),
    }
}

fn alert_action(server_id: i64, action: &str, target: String) -> Result<(), String> {
    // Android coupe un récepteur de notification vers 10 s : on rend la main avant.
    // La notification reste alors affichée, l'utilisateur peut réessayer.
    // `timeout` se crée dans le bloc async : hors du runtime, il panique et ferme l'app.
    RUNTIME
        .block_on(async {
            tokio::time::timeout(std::time::Duration::from_secs(8), async {
                match action {
                    "snooze" => crate::api::core::silence_camera(server_id, target, 60).await,
                    "snooze30" => crate::api::core::silence_camera(server_id, target, 30).await,
                    "false" => crate::api::alerts::mark_false_alarm(server_id, target).await,
                    _ => crate::api::control::set_reviewed(server_id, vec![target], true).await,
                }
            })
            .await
        })
        .map_err(|_| "délai dépassé".to_owned())?
        .map_err(|e| e.message)
}

/// Fenêtre d'alerte TV : URL locales de la caméra, `{image, live}` (`live` vide sans config lisible), ou `null`.
#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_vigynox_NativeCore_popupMedia<'l>(
    mut env: JNIEnv<'l>,
    _class: JClass<'l>,
    server_id: jni::sys::jlong,
    camera: JString<'l>,
) -> jstring {
    let media = (|| {
        let camera: String = env.get_string(&camera).ok()?.into();
        let core = core().ok()?;
        if !frigate_core::control::valid_camera(&camera) {
            return None;
        }
        let image = core.proxy.url(server_id, &format!("/api/{camera}/latest.jpg?bbox=1&height=720"));
        let config = RUNTIME.block_on(async {
            tokio::time::timeout(std::time::Duration::from_secs(4), core.config(server_id)).await.ok()?.ok()
        });
        let live = config
            .and_then(|c| c.cameras.get(&camera).map(|cam| core.live_mp4_url(server_id, cam.default_stream(&camera))))
            .unwrap_or_default();
        Some(serde_json::json!({ "image": image, "live": live }).to_string())
    })();
    media.and_then(|m| env.new_string(m).ok()).map_or(std::ptr::null_mut(), |s| s.into_raw())
}

/// Widget « Alertes récentes » : les `count` dernières alertes du premier serveur joignable, miniatures
/// écrites dans `dir/recent_<i>.webp`. Renvoie `{server_id, items: [{id, camera, label, start}]}` ou `{error}`.
#[unsafe(no_mangle)]
pub extern "system" fn Java_io_github_limoniak_vigynox_NativeCore_recentAlerts<'l>(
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

    #[test]
    fn notification_buttons_report_errors_instead_of_crashing() {
        for action in ["snooze", "snooze30", "false", "reviewed"] {
            assert!(alert_action(999, action, "../x".into()).is_err(), "{action}");
        }
    }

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
