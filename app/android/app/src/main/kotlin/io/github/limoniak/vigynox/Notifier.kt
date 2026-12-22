package io.github.limoniak.vigynox

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.drawable.Icon
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import androidx.annotation.Keep
import org.json.JSONObject

/** Reçoit les notifications du core Rust (via JNI) et les affiche. */
@Keep
class Notifier(private val ctx: Context) {
    companion object {
        const val CH_AUTH = "auth"
        const val CH_SERVICE = "service"
        const val CH_OFFLINE = "offline"
        const val CH_UPDATES = "updates"

        /** Boutons d'une alerte, dans l'ordre par défaut ; Android en affiche trois au plus. */
        private const val DEFAULT_ACTIONS = "clip,false,snooze"

        /** Sur la montre, d'abord ce qui agit sans sortir le téléphone. */
        private const val DEFAULT_WATCH_ACTIONS = "seen,false,snooze"

        /** Une montre Wear OS reçoit-elle cette alerte ? [choice] : `none`, `urgent`, sinon toutes. */
        fun onWatch(choice: String?, style: String) = when (choice) {
            "none" -> false
            "urgent" -> style == "urgent"
            else -> true
        }

        fun createChannels(ctx: Context) {
            val nm = ctx.getSystemService(NotificationManager::class.java)
            nm.createNotificationChannels(listOf(
                NotificationChannel(CH_AUTH, "Reconnexion requise", NotificationManager.IMPORTANCE_DEFAULT),
                NotificationChannel(CH_OFFLINE, "Caméras et serveurs hors ligne", NotificationManager.IMPORTANCE_DEFAULT),
                NotificationChannel(CH_UPDATES, "Mises à jour de l'app", NotificationManager.IMPORTANCE_LOW),
                NotificationChannel(CH_SERVICE, "Surveillance en arrière-plan", NotificationManager.IMPORTANCE_MIN),
            ))
        }

        /**
         * Canal d'une règle : Android laisse choisir son, vibration et bandeau pour chacune. L'importance d'un
         * canal est figée à sa création, donc un canal par style.
         */
        fun ruleChannel(ctx: Context, rule: Long, name: String?, style: String): String {
            val id = "rule_${rule}_$style"
            val label = name ?: if (rule == 0L) "Alertes" else "Règle $rule"
            val channel = NotificationChannel(
                id,
                when (style) { "urgent" -> "$label (urgent)"; "silent" -> "$label (silencieux)"; else -> label },
                if (style == "silent") NotificationManager.IMPORTANCE_LOW else NotificationManager.IMPORTANCE_HIGH,
            )
            if (style == "urgent") {
                // Son d'alarme : passe le mode « Ne pas déranger » tant que les alarmes y sont autorisées.
                channel.setSound(
                    RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION),
                    AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).build(),
                )
                channel.vibrationPattern = longArrayOf(0, 500, 250, 500, 250, 500)
            }
            ctx.getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
            return id
        }

        /** Un canal par règle existante ; ceux des règles supprimées disparaissent des réglages Android. */
        fun syncRuleChannels(ctx: Context, rules: List<Map<String, Any?>>) {
            val keep = rules.map {
                ruleChannel(ctx, (it["id"] as Number).toLong(), it["name"] as String?, it["style"] as String)
            }
            val nm = ctx.getSystemService(NotificationManager::class.java)
            nm.notificationChannels.map { it.id }
                .filter { it == "alerts" || it.startsWith("rule_") && it !in keep }
                .forEach(nm::deleteNotificationChannel)
        }

        /**
         * Largeur sur hauteur de la place laissée à la grande image. Une notification dépliée ne dépasse pas 294 dp
         * (358 depuis Android 12), dont 158 pour le texte et les boutons.
         */
        fun pictureRatio(ctx: Context): Float =
            if (Build.VERSION.SDK_INT >= 31) 1.6f
            else (ctx.resources.configuration.screenWidthDp.coerceAtMost(552) - 48) / 136f

        /** Android rogne le haut et le bas d'une image trop haute, donc la tête d'une personne : côtés remplis par l'image, floue. */
        fun widened(image: Bitmap, ratio: Float): Bitmap {
            val width = (image.height * ratio).toInt()
            if (image.width >= width) return image
            return Bitmap.createBitmap(width, image.height, Bitmap.Config.ARGB_8888).also {
                val canvas = Canvas(it)
                // Réduite à quelques points puis agrandie : un flou sans calcul. Rognée au centre pour remplir la largeur.
                val part = (image.width / ratio).toInt().coerceIn(1, image.height)
                val top = (image.height - part) / 2
                val tiny = Bitmap.createScaledBitmap(Bitmap.createBitmap(image, 0, top, image.width, part), 16, 9, true)
                canvas.drawBitmap(tiny, null, Rect(0, 0, width, image.height), Paint(Paint.FILTER_BITMAP_FLAG))
                canvas.drawColor(0x66000000) // l'image nette doit ressortir
                canvas.drawBitmap(image, (width - image.width) / 2f, 0f, null)
            }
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
    private val prefs get() = ctx.getSharedPreferences(MainActivity.UI_PREFS, Context.MODE_PRIVATE)

    /** [json] : voir `notification_json` (app/rust/src/api/alerts.rs). */
    @Keep
    fun notify(json: String, image: ByteArray?) {
        val n = JSONObject(json)
        val id = n.getInt("id")
        val update = n.getBoolean("update")
        // Mise à jour GenAI d'une notification déjà balayée : on ne la fait pas revenir.
        val shown = if (update) nm.activeNotifications.firstOrNull { it.id == id }?.notification ?: return else null
        val server = n.getLong("server")
        val camera = n.getString("camera")
        val title = n.getString("title")
        val body = n.getString("body")
        val link = n.getString("link")
        val style = n.getString("style")
        // Règle « sans image » : la mise à jour n'en ajoute pas.
        val wantsImage = shown == null || shown.getLargeIcon() != null
        val bitmap = image?.takeIf { wantsImage }?.let { BitmapFactory.decodeByteArray(it, 0, it.size) }
        val name = if (n.isNull("ruleName")) null else n.getString("ruleName")
        val builder = Notification.Builder(ctx, shown?.channelId ?: ruleChannel(ctx, n.getLong("rule"), name, style))
            .setSmallIcon(R.drawable.ic_stat_vigynox)
            .setContentTitle(title)
            .setContentText(body)
            .setWhen((n.getDouble("start") * 1000).toLong()) // heure de l'alerte, pas de sa réception
            .setShowWhen(true)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true) // la mise à jour GenAI ne resonne pas
            .setCategory(if (style == "urgent") Notification.CATEGORY_ALARM else Notification.CATEGORY_EVENT)
            .setContentIntent(linkIntent(ctx, link, id))
        fun actions(chosen: String) = actions(chosen, server, camera, n.getString("review"), link, id)
        actions(prefs.getString("notifActions", null) ?: DEFAULT_ACTIONS).take(3).forEach { builder.addAction(it) }
        // Android recopie la notification, image comprise, sur la montre ; aucun bouton choisi : ceux du téléphone.
        builder.setLocalOnly(!onWatch(prefs.getString("watch", null), style))
            .extend(Notification.WearableExtender().addActions(
                actions(prefs.getString("watchActions", null) ?: DEFAULT_WATCH_ACTIONS)))
        if (n.getInt("threat") >= 2) builder.setColor(0xFFB3261E.toInt())
        if (bitmap != null) {
            builder.setLargeIcon(bitmap)
                .setStyle(Notification.BigPictureStyle().bigPicture(widened(bitmap, pictureRatio(ctx))).bigLargeIcon(null as Icon?).setSummaryText(body))
        } else {
            builder.setStyle(Notification.BigTextStyle().bigText(body))
        }
        nm.notify(id, builder.build())
        if (!update) {
            // Alerte silencieuse (ou très en retard) : pas de fenêtre par-dessus l'image non plus.
            if (style != "silent") TvPopup.show(ctx, server, camera, title, body, link, bitmap, id, style == "urgent")
            CameraWidget.refreshAll(ctx) // compteur d'alertes et image à jour
            RecentAlertsWidget.refreshAll(ctx)
        }
    }

    /** Boutons [chosen] (clés séparées par des virgules). Une alerte d'essai n'a que ceux qui ne touchent pas à Frigate. */
    private fun actions(chosen: String, server: Long, camera: String, review: String, link: String, id: Int): List<Notification.Action> {
        val real = Uri.parse(link).host == "review"
        // Icônes : la montre les affiche, le téléphone non.
        fun open(icon: Int, label: String, to: String, code: Int) =
            Notification.Action.Builder(Icon.createWithResource(ctx, icon), label, linkIntent(ctx, to, code)).build()
        fun act(icon: Int, label: String, action: String, target: String) =
            Notification.Action.Builder(Icon.createWithResource(ctx, icon), label, SnoozeReceiver.intent(ctx, action, server, target, id)).build()
        return chosen.split(",").mapNotNull {
            when (it) {
                "live" -> open(R.drawable.ic_action_live, "Voir le direct", "frigate://live/$server/${Uri.encode(camera)}", id.inv() xor 1)
                "clip" -> if (real) open(R.drawable.ic_action_clip, "Ouvrir le clip", "$link?clip=1", id.inv()) else null
                "seen" -> if (real) act(R.drawable.ic_action_seen, "Marquer vue", "reviewed", review) else null
                "false" -> if (real) act(R.drawable.ic_action_false, "Ce n'était rien", "false", review) else null
                "snooze" -> act(R.drawable.ic_action_snooze, "Silence 1 h", "snooze", camera)
                else -> null
            }
        }
    }

    @Keep
    fun authRequired(serverId: Long, sso: Boolean) {
        val n = Notification.Builder(ctx, CH_AUTH)
            .setSmallIcon(R.drawable.ic_stat_vigynox)
            .setContentTitle("Reconnexion requise")
            .setContentText(
                if (sso) "La session d'accès distant a expiré : plus d'alertes. Touchez pour vous reconnecter."
                else "Frigate refuse le mot de passe : plus d'alertes. Touchez pour le corriger.",
            )
            .setAutoCancel(true)
            .setLocalOnly(!onWatch(prefs.getString("watch", null), "normal"))
            .setContentIntent(linkIntent(ctx, "frigate://server/$serverId", serverId.toInt()))
            .build()
        // Plage d'identifiants séparée de celle des reviews (FNV positif côté core).
        nm.notify(-1 - serverId.toInt(), n)
    }

    @Keep
    fun cameraOffline(serverId: Long, camera: String, label: String) {
        // Identifiants négatifs sous ceux de « Reconnexion requise » (-1 - serverId).
        val id = Int.MIN_VALUE / 2 - ("$serverId/$camera".hashCode() and 0x3FFFFFFF)
        nm.notify(id, offline("$label hors ligne", "Frigate ne reçoit plus d'image de cette caméra.",
            linkIntent(ctx, "frigate://live/$serverId/${Uri.encode(camera)}", id)))
    }

    /**
     * Frigate injoignable depuis 10 min (ou de retour). Rend faux si le téléphone lui-même est sans réseau ou en
     * veille profonde : la coupure ne viendrait pas du serveur, le core redemandera.
     */
    @Keep
    fun serverDown(serverId: Long, name: String, down: Boolean): Boolean {
        if (!down) {
            nm.cancel("down", serverId.toInt())
            nm.cancel(-1 - serverId.toInt()) // « Reconnexion requise »
            return true
        }
        val cm = ctx.getSystemService(ConnectivityManager::class.java)
        val online = cm.getNetworkCapabilities(cm.activeNetwork)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true
        if (!online || ctx.getSystemService(PowerManager::class.java).isDeviceIdleMode) return false
        nm.notify("down", serverId.toInt(), offline("$name injoignable depuis 10 min",
            "Vous ne recevez plus ses alertes. L'app continue d'essayer.", linkIntent(ctx, "frigate://health", serverId.toInt())))
        return true
    }

    private fun offline(title: String, text: String, open: PendingIntent) =
        Notification.Builder(ctx, CH_OFFLINE)
            .setSmallIcon(R.drawable.ic_stat_vigynox)
            .setContentTitle(title)
            .setContentText(text)
            .setShowWhen(true)
            .setAutoCancel(true)
            .setCategory(Notification.CATEGORY_STATUS)
            .setLocalOnly(!onWatch(prefs.getString("watch", null), "normal"))
            .setContentIntent(open)
            .build()
}
