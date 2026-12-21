package io.github.limoniak.frigatemobile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.graphics.drawable.Icon
import android.net.Uri
import androidx.annotation.Keep

/** Reçoit les notifications du core Rust (via JNI) et les affiche. */
@Keep
class Notifier(private val ctx: Context) {
    companion object {
        const val CH_ALERTS = "alerts"
        const val CH_AUTH = "auth"
        const val CH_SERVICE = "service"
        const val CH_OFFLINE = "offline"
        const val CH_UPDATES = "updates"

        fun createChannels(ctx: Context) {
            val nm = ctx.getSystemService(NotificationManager::class.java)
            nm.createNotificationChannels(listOf(
                NotificationChannel(CH_ALERTS, "Alertes Frigate", NotificationManager.IMPORTANCE_HIGH),
                NotificationChannel(CH_AUTH, "Reconnexion requise", NotificationManager.IMPORTANCE_DEFAULT),
                NotificationChannel(CH_OFFLINE, "Caméras hors ligne", NotificationManager.IMPORTANCE_DEFAULT),
                NotificationChannel(CH_UPDATES, "Mises à jour de l'app", NotificationManager.IMPORTANCE_LOW),
                NotificationChannel(CH_SERVICE, "Surveillance en arrière-plan", NotificationManager.IMPORTANCE_MIN),
            ))
        }

        /** Ouvre l'app sur un lien frigate://… (traité par Flutter). */
        fun linkIntent(ctx: Context, link: String, requestCode: Int): PendingIntent =
            PendingIntent.getActivity(
                ctx,
                requestCode,
                Intent(Intent.ACTION_VIEW, Uri.parse(link), ctx, MainActivity::class.java),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
    }

    private val nm = ctx.getSystemService(NotificationManager::class.java)

    @Keep
    fun notify(
        id: Int,
        camera: String,
        title: String,
        body: String,
        link: String,
        image: ByteArray?,
        updateOnly: Boolean,
        threatLevel: Int,
    ) {
        // Mise à jour GenAI d'une notification déjà balayée : on ne la fait pas revenir.
        if (updateOnly && nm.activeNotifications.none { it.id == id }) return
        val bitmap = image?.let { BitmapFactory.decodeByteArray(it, 0, it.size) }
        val builder = Notification.Builder(ctx, CH_ALERTS)
            .setSmallIcon(R.drawable.ic_stat_vigynox)
            .setContentTitle(title)
            .setContentText(body)
            .setSubText(camera)
            .setShowWhen(true)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true) // la mise à jour GenAI ne resonne pas
            .setCategory(Notification.CATEGORY_EVENT)
            .setContentIntent(linkIntent(ctx, link, id))
            .addAction(Notification.Action.Builder(null as Icon?, "Ouvrir le clip", linkIntent(ctx, "$link?clip=1", id.inv())).build())
        // Lien frigate://review/<serveur>/<review> : le serveur de la caméra à mettre en silence.
        val segments = Uri.parse(link).pathSegments
        segments.firstOrNull()?.toLongOrNull()?.let { server ->
            segments.getOrNull(1)?.let { review ->
                builder.addAction(
                    Notification.Action.Builder(null as Icon?, "Marquer vue", SnoozeReceiver.reviewedIntent(ctx, server, review, id)).build(),
                )
            }
            builder.addAction(
                Notification.Action.Builder(null as Icon?, "Silence 1 h", SnoozeReceiver.intent(ctx, server, camera, id)).build(),
            )
        }
        if (threatLevel >= 2) builder.setColor(0xFFB3261E.toInt())
        if (bitmap != null) {
            builder.setLargeIcon(bitmap)
                .setStyle(Notification.BigPictureStyle().bigPicture(bitmap).bigLargeIcon(null as Icon?).setSummaryText(body))
        } else {
            builder.setStyle(Notification.BigTextStyle().bigText(body))
        }
        nm.notify(id, builder.build())
        if (!updateOnly) {
            TvPopup.show(ctx, title, body, bitmap)
            CameraWidget.refreshAll(ctx) // compteur d'alertes et image à jour
            RecentAlertsWidget.refreshAll(ctx)
        }
    }

    @Keep
    fun authRequired(serverId: Long) {
        val n = Notification.Builder(ctx, CH_AUTH)
            .setSmallIcon(R.drawable.ic_stat_vigynox)
            .setContentTitle("Reconnexion requise")
            .setContentText("La session d'accès distant a expiré. Touchez pour vous reconnecter.")
            .setAutoCancel(true)
            .setContentIntent(linkIntent(ctx, "frigate://server/$serverId", serverId.toInt()))
            .build()
        // Plage d'identifiants séparée de celle des reviews (FNV positif côté core).
        nm.notify(-1 - serverId.toInt(), n)
    }

    @Keep
    fun cameraOffline(serverId: Long, camera: String) {
        // Identifiants négatifs sous ceux de « Reconnexion requise » (-1 - serverId).
        val id = Int.MIN_VALUE / 2 - ("$serverId/$camera".hashCode() and 0x3FFFFFFF)
        val n = Notification.Builder(ctx, CH_OFFLINE)
            .setSmallIcon(R.drawable.ic_stat_vigynox)
            .setContentTitle("$camera hors ligne")
            .setContentText("Frigate ne reçoit plus d'image de cette caméra.")
            .setShowWhen(true)
            .setAutoCancel(true)
            .setCategory(Notification.CATEGORY_STATUS)
            .setContentIntent(linkIntent(ctx, "frigate://live/$serverId/${Uri.encode(camera)}", id))
            .build()
        nm.notify(id, n)
    }
}
