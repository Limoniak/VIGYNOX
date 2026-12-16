//! Entrées JNI du service de notifications Android (`NativeCore.kt`).
//! Le service tourne sans moteur Flutter : il appelle le core directement.
// shortcut: aucun abonné tracing sur Android, ces journaux ne vont nulle part ; brancher logcat
// (tracing-android ou équivalent) au premier besoin de diagnostic sur appareil.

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
