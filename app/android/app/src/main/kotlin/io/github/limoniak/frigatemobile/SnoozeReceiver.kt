package io.github.limoniak.frigatemobile

import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import kotlin.concurrent.thread

/**
 * Actions d'une notification d'alerte : « Silence 1 h » (plus d'alerte de cette caméra pendant une heure)
 * et « Marquer vue » (la review est marquée vue dans Frigate).
 */
class SnoozeReceiver : BroadcastReceiver() {
    companion object {
        private const val EXTRA_SERVER = "server"
        private const val EXTRA_CAMERA = "camera"
        private const val EXTRA_ID = "id"
        private const val EXTRA_REVIEW = "review"
        private const val ACTION_REVIEWED = "io.github.limoniak.frigatemobile.REVIEWED"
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

        fun reviewedIntent(ctx: Context, serverId: Long, reviewId: String, notificationId: Int): PendingIntent =
            PendingIntent.getBroadcast(
                ctx,
                notificationId,
                Intent(ctx, SnoozeReceiver::class.java)
                    .setAction(ACTION_REVIEWED) // distinct de l'intent « Silence » au même requestCode
                    .putExtra(EXTRA_SERVER, serverId)
                    .putExtra(EXTRA_REVIEW, reviewId)
                    .putExtra(EXTRA_ID, notificationId),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
    }

    override fun onReceive(ctx: Context, intent: Intent) {
        val server = intent.getLongExtra(EXTRA_SERVER, -1)
        val review = intent.getStringExtra(EXTRA_REVIEW)
        val camera = intent.getStringExtra(EXTRA_CAMERA)
        if (intent.action == ACTION_REVIEWED && review == null || intent.action != ACTION_REVIEWED && camera == null) return
        val id = intent.getIntExtra(EXTRA_ID, 0)
        val pending = goAsync()
        val app = ctx.applicationContext
        thread(name = "frigate-alert-action") {
            try {
                val db = NativeCore.dbPath(app)
                val key = KeyVault.dataKey(app)
                val err = if (intent.action == ACTION_REVIEWED) {
                    NativeCore.markReviewed(db, key, server, review!!)
                } else {
                    NativeCore.snooze(db, key, server, camera!!, MINUTES)
                }
                if (err == null) {
                    app.getSystemService(NotificationManager::class.java).cancel(id)
                } else {
                    Log.w("frigate", "action non enregistrée : $err")
                }
            } catch (e: Exception) {
                Log.w("frigate", "action non enregistrée : $e")
            } finally {
                pending.finish()
            }
        }
    }
}
