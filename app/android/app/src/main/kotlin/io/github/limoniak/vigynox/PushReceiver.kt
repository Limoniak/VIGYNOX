package io.github.limoniak.vigynox

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.PowerManager
import android.util.Log
import org.json.JSONArray
import kotlin.concurrent.thread

/**
 * Réveil par Google, au choix de l'utilisateur. Frigate envoie ses notifications Web Push à l'adresse que Google donne ici ;
 * les services Google Play, seuls connectés en permanence, réveillent l'app, qui lit l'alerte dans Frigate.
 * Mêmes échanges qu'un navigateur : ni compte Firebase, ni serveur intermédiaire. Le contenu du message est ignoré.
 */
class PushReceiver : BroadcastReceiver() {
    companion object {
        const val MODE = "google"
        private const val GMS = "com.google.android.gms"

        fun available(ctx: Context) = runCatching { ctx.packageManager.getApplicationInfo(GMS, 0).enabled }.getOrDefault(false)

        fun isOn(ctx: Context) =
            ctx.getSharedPreferences(MainActivity.UI_PREFS, Context.MODE_PRIVATE).getString("pollMinutes", null) == MODE

        /** Inscrit chaque serveur, ou vérifie son inscription : Google rend la même adresse tant qu'elle est valable. */
        fun sync(ctx: Context) {
            val app = ctx.applicationContext
            if (!isOn(app) || !available(app)) return
            thread(name = "frigate-push") { each(NativeCore.pushKeys()) { id, key -> request(app, id, key, delete = false) } }
        }

        fun forget(ctx: Context) {
            val app = ctx.applicationContext
            thread(name = "frigate-push") { each(NativeCore.pushForget()) { id, key -> request(app, id, key, delete = true) } }
        }

        private fun each(json: String, act: (Long, String) -> Unit) {
            val keys = JSONArray(json)
            for (i in 0 until keys.length()) keys.getJSONArray(i).let { act(it.getLong(0), it.getString(1)) }
        }

        private fun request(ctx: Context, id: Long, key: String, delete: Boolean) {
            val subtype = "wp:$id:${key.take(16)}"
            ctx.sendBroadcast(Intent("com.google.iid.TOKEN_REQUEST").apply {
                setPackage(GMS)
                putExtra("scope", "GCM")
                putExtra("sender", key)
                putExtra("subscription", key)
                putExtra("X-subscription", key)
                putExtra("subtype", subtype)
                putExtra("X-subtype", subtype)
                putExtra("kid", "0:$id") // rendu devant le jeton
                if (delete) putExtra("delete", "1")
                // Prouve à Google quelle app demande.
                putExtra("app", PendingIntent.getBroadcast(ctx, 0, Intent(), PendingIntent.FLAG_IMMUTABLE))
            })
        }

        /** `0:<serveur>:<jeton>` ; le jeton contient lui-même des « : ». */
        fun registration(value: String?): Pair<Long, String>? {
            val parts = value?.split(":", limit = 3) ?: return null
            val id = parts.getOrNull(1)?.toLongOrNull() ?: return null
            return parts.getOrNull(2)?.takeIf { it.isNotEmpty() }?.let { id to it }
        }

        /** `wp:<serveur>:<début de la clé>`. */
        fun wakeup(subtype: String?): Pair<Long, String>? {
            val parts = subtype?.split(":", limit = 3) ?: return null
            if (parts.size != 3 || parts[0] != "wp") return null
            return parts[1].toLongOrNull()?.let { it to parts[2] }
        }
    }

    override fun onReceive(ctx: Context, intent: Intent) {
        if (!isOn(ctx) || !WatchService.isOn(ctx)) return
        val app = ctx.applicationContext
        when (intent.action) {
            "com.google.android.c2dm.intent.REGISTRATION" -> {
                val (id, token) = registration(intent.getStringExtra("registration_id"))
                    ?: return Unit.also { Log.w("frigate", "inscription Google refusée : ${intent.getStringExtra("error")}") }
                thread(name = "frigate-push") { NativeCore.pushRegistered(id, token) }
            }
            "com.google.android.c2dm.intent.RECEIVE" -> {
                val (id, key) = wakeup(intent.getStringExtra("subtype")) ?: return
                if (!WatchService.isRunning()) {
                    // Android a coupé le service : ce réveil donne le droit de le relancer, et il lira l'alerte. 60 s d'éveil au plus.
                    ctx.getSystemService(PowerManager::class.java)
                        .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "vigynox:push").acquire(60_000)
                    runCatching { WatchService.sync(app) }.onFailure { Log.w("frigate", "surveillance non relancée : $it") }
                    return
                }
                PollReceiver.read(app) { NativeCore.pushReceived(id, key) }
            }
        }
    }
}
