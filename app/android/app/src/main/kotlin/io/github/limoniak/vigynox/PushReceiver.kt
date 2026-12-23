package io.github.limoniak.vigynox

import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.PowerManager
import android.util.Log
import org.json.JSONArray
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ExecutionException
import java.util.concurrent.TimeUnit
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
            val data = Bundle().apply {
                putString("scope", "GCM")
                for (name in listOf("sender", "subscription", "X-subscription")) putString(name, key)
                for (name in listOf("subtype", "X-subtype")) putString(name, subtype)
                putString("kid", "0:$id") // rendu devant le jeton
                if (delete) putString("delete", "1")
            }
            val reply = runCatching { call(ctx, REGISTER, data, 30) }
            if (delete) return
            val answer = reply.getOrNull()?.getBundle("data")
            val token = token(id, answer?.getString("registration_id"))
            if (token != null) return NativeCore.pushRegistered(id, token)
            val reason = answer?.getString("error") ?: reply.exceptionOrNull()?.let { it.message ?: "pas de réponse en 30 s" } ?: "réponse vide"
            Log.w("frigate", "inscription Google : $reason")
            NativeCore.pushFailed(id, reason)
        }

        private const val REGISTER = 1
        private const val ACK = 2

        /** Une question aux services Google Play et leur réponse, par la liaison qu'emploie le code de Google. Bloquant. */
        private fun call(ctx: Context, what: Int, data: Bundle, seconds: Long): Bundle {
            val reply = CompletableFuture<Bundle>()
            val inbox = Messenger(Handler(Looper.getMainLooper()) { reply.complete(it.data) })
            val link = object : ServiceConnection {
                override fun onServiceConnected(name: ComponentName, binder: IBinder) {
                    val question = Message.obtain(null, what, 1, 0).apply {
                        replyTo = inbox
                        this.data = Bundle().apply {
                            putBoolean("oneWay", what == ACK)
                            putString("pkg", ctx.packageName)
                            putBundle("data", data)
                        }
                    }
                    runCatching { Messenger(binder).send(question) }.onFailure { reply.completeExceptionally(it) }
                }

                override fun onServiceDisconnected(name: ComponentName) {
                    reply.completeExceptionally(IllegalStateException("services Google Play arrêtés"))
                }

                override fun onNullBinding(name: ComponentName) {
                    reply.completeExceptionally(IllegalStateException("services Google Play fermés à cette app"))
                }
            }
            try {
                val service = Intent("com.google.android.c2dm.intent.REGISTER").setPackage(GMS)
                check(ctx.bindService(service, link, Context.BIND_AUTO_CREATE)) { "services Google Play introuvables" }
                return reply.get(seconds, TimeUnit.SECONDS)
            } catch (e: ExecutionException) {
                throw e.cause ?: e
            } finally {
                runCatching { ctx.unbindService(link) }
            }
        }

        /** Jeton seul, ou précédé de `0:<serveur>:`. Il contient lui-même des « : ». */
        fun token(id: Long, value: String?) = value?.removePrefix("0:$id:")?.takeIf { it.isNotEmpty() }

        /** `wp:<serveur>:<début de la clé>`. */
        fun wakeup(subtype: String?): Pair<Long, String>? {
            val parts = subtype?.split(":", limit = 3) ?: return null
            if (parts.size != 3 || parts[0] != "wp") return null
            return parts[1].toLongOrNull()?.let { it to parts[2] }
        }
    }

    override fun onReceive(ctx: Context, intent: Intent) {
        if (intent.action != "com.google.android.c2dm.intent.RECEIVE" || !isOn(ctx) || !WatchService.isOn(ctx)) return
        val app = ctx.applicationContext
        val (id, key) = wakeup(intent.getStringExtra("subtype")) ?: return
        intent.getStringExtra("google.message_id")?.let { message ->
            // Accusé de réception, comme le code de Google : sans lui, le message passe pour perdu.
            val pending = goAsync()
            thread(name = "frigate-push") {
                runCatching { call(app, ACK, Bundle().apply { putString("google.message_id", message) }, 5) }
                pending.finish()
            }
        }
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
