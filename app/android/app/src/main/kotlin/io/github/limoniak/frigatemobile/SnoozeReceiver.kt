package io.github.limoniak.frigatemobile

import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.widget.Toast
import kotlin.concurrent.thread

/** Boutons d'une notification d'alerte : « Silence 1 h », « Marquer vue », « Ce n'était rien ». */
class SnoozeReceiver : BroadcastReceiver() {
    companion object {
        /** [action] : `snooze` ([target] = caméra), `reviewed` ou `false` ([target] = review). */
        fun intent(ctx: Context, action: String, serverId: Long, target: String, notificationId: Int): PendingIntent =
            PendingIntent.getBroadcast(
                ctx,
                notificationId,
                Intent(ctx, SnoozeReceiver::class.java)
                    .setAction(action) // distingue les boutons d'une même notification
                    .putExtra("server", serverId)
                    .putExtra("target", target)
                    .putExtra("id", notificationId),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
    }

    override fun onReceive(ctx: Context, intent: Intent) {
        val action = intent.action ?: return
        val target = intent.getStringExtra("target") ?: return
        val pending = goAsync()
        val app = ctx.applicationContext
        thread(name = "frigate-alert-action") {
            val err = try {
                NativeCore.alertAction(NativeCore.dbPath(app), KeyVault.dataKey(app), intent.getLongExtra("server", -1), action, target)
            } catch (e: Exception) {
                e.toString()
            }
            if (err == null) {
                app.getSystemService(NotificationManager::class.java).cancel(intent.getIntExtra("id", 0))
            } else {
                Log.w("frigate", "action non enregistrée : $err")
                Handler(Looper.getMainLooper()).post { Toast.makeText(app, "Action impossible : $err", Toast.LENGTH_LONG).show() }
            }
            pending.finish()
        }
    }
}
