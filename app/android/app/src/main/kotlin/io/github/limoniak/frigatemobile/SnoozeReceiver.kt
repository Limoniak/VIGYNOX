package io.github.limoniak.frigatemobile

import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import kotlin.concurrent.thread

/** Action « Silence 1 h » d'une notification : plus d'alerte de cette caméra pendant une heure. */
class SnoozeReceiver : BroadcastReceiver() {
    companion object {
        private const val EXTRA_SERVER = "server"
        private const val EXTRA_CAMERA = "camera"
        private const val EXTRA_ID = "id"
        const val MINUTES = 60

        fun intent(ctx: Context, serverId: Long, camera: String, notificationId: Int): PendingIntent =
            PendingIntent.getBroadcast(
                ctx,
                notificationId,
                Intent(ctx, SnoozeReceiver::class.java)
                    .putExtra(EXTRA_SERVER, serverId)
                    .putExtra(EXTRA_CAMERA, camera)
                    .putExtra(EXTRA_ID, notificationId),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
    }

    override fun onReceive(ctx: Context, intent: Intent) {
        val server = intent.getLongExtra(EXTRA_SERVER, -1)
        val camera = intent.getStringExtra(EXTRA_CAMERA) ?: return
        val id = intent.getIntExtra(EXTRA_ID, 0)
        val pending = goAsync()
        val app = ctx.applicationContext
        thread(name = "frigate-snooze") {
            try {
                val err = NativeCore.snooze(NativeCore.dbPath(app), KeyVault.dataKey(app), server, camera, MINUTES)
                if (err == null) {
                    app.getSystemService(NotificationManager::class.java).cancel(id)
                } else {
                    Log.w("frigate", "silence non enregistré : $err")
                }
            } catch (e: Exception) {
                Log.w("frigate", "silence non enregistré : $e")
            } finally {
                pending.finish()
            }
        }
    }
}
