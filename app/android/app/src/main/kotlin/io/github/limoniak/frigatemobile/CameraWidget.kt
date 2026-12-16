package io.github.limoniak.frigatemobile

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.util.Log
import android.widget.RemoteViews
import org.json.JSONObject
import java.io.File
import java.util.Calendar
import kotlin.concurrent.thread

/**
 * Widget d'écran d'accueil : dernière image d'une caméra et nombre d'alertes du jour.
 * Toucher l'image ouvre le direct ; le bouton rafraîchit. La caméra se choisit depuis le direct
 * (« Ajouter à l'écran d'accueil ») ; sinon, première caméra du premier serveur.
 */
class CameraWidget : AppWidgetProvider() {
    companion object {
        private const val PREFS = "widgets"
        private const val ACTION_PINNED = "io.github.limoniak.frigatemobile.WIDGET_PINNED"
        private const val EXTRA_SERVER = "server"
        private const val EXTRA_CAMERA = "camera"

        private fun ids(ctx: Context): IntArray =
            AppWidgetManager.getInstance(ctx).getAppWidgetIds(ComponentName(ctx, CameraWidget::class.java))

        /** Rafraîchit tous les widgets (nouvelle alerte…). Sans widget, ne fait rien. */
        fun refreshAll(ctx: Context) {
            val ids = ids(ctx)
            if (ids.isEmpty()) return
            ctx.sendBroadcast(updateIntent(ctx, ids))
        }

        private fun updateIntent(ctx: Context, ids: IntArray) =
            Intent(ctx, CameraWidget::class.java)
                .setAction(AppWidgetManager.ACTION_APPWIDGET_UPDATE)
                .putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids)

        /** Propose d'ajouter un widget de cette caméra (Android demande confirmation). */
        fun pin(ctx: Context, serverId: Long, camera: String): Boolean {
            val mgr = AppWidgetManager.getInstance(ctx)
            if (!mgr.isRequestPinAppWidgetSupported) return false
            val done = Intent(ctx, CameraWidget::class.java)
                .setAction(ACTION_PINNED)
                .putExtra(EXTRA_SERVER, serverId)
                .putExtra(EXTRA_CAMERA, camera)
            // Modifiable : Android y ajoute l'identifiant du widget créé.
            val callback = PendingIntent.getBroadcast(
                ctx, camera.hashCode(), done,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
            )
            return mgr.requestPinAppWidget(ComponentName(ctx, CameraWidget::class.java), null, callback)
        }

        /** Minuit local, en secondes Unix : les alertes « du jour ». */
        private fun midnight(): Double {
            val c = Calendar.getInstance()
            c.set(Calendar.HOUR_OF_DAY, 0); c.set(Calendar.MINUTE, 0); c.set(Calendar.SECOND, 0); c.set(Calendar.MILLISECOND, 0)
            return c.timeInMillis / 1000.0
        }
    }

    override fun onReceive(ctx: Context, intent: Intent) {
        if (intent.action == ACTION_PINNED) {
            val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
            if (id == AppWidgetManager.INVALID_APPWIDGET_ID) return
            ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                .putLong("server_$id", intent.getLongExtra(EXTRA_SERVER, -1))
                .putString("camera_$id", intent.getStringExtra(EXTRA_CAMERA) ?: "")
                .apply()
            return onUpdate(ctx, AppWidgetManager.getInstance(ctx), intArrayOf(id))
        }
        super.onReceive(ctx, intent)
    }

    override fun onDeleted(ctx: Context, ids: IntArray) {
        val edit = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
        for (id in ids) {
            edit.remove("server_$id").remove("camera_$id")
            File(ctx.cacheDir, "widget_$id.webp").delete()
        }
        edit.apply()
    }

    override fun onUpdate(ctx: Context, mgr: AppWidgetManager, ids: IntArray) {
        val pending = goAsync()
        val app = ctx.applicationContext
        thread(name = "frigate-widget") {
            try {
                for (id in ids) update(app, mgr, id)
            } finally {
                pending.finish()
            }
        }
    }

    private fun update(ctx: Context, mgr: AppWidgetManager, id: Int) {
        val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val image = File(ctx.cacheDir, "widget_$id.webp")
        val views = RemoteViews(ctx.packageName, R.layout.widget_camera)
        val json = try {
            JSONObject(
                NativeCore.widget(
                    NativeCore.dbPath(ctx), KeyVault.dataKey(ctx),
                    prefs.getLong("server_$id", -1), prefs.getString("camera_$id", "") ?: "",
                    midnight(), image.path,
                ),
            )
        } catch (e: Exception) {
            JSONObject().put("error", e.toString())
        }
        val error = json.optString("error")
        if (error.isNotEmpty()) {
            Log.w("frigate", "widget $id : $error")
            views.setTextViewText(R.id.widget_alerts, "Hors ligne")
        } else {
            val server = json.getLong("server_id")
            val camera = json.getString("camera")
            prefs.edit().putLong("server_$id", server).putString("camera_$id", camera).apply()
            val alerts = json.getInt("alerts")
            views.setTextViewText(R.id.widget_camera, camera)
            views.setTextViewText(
                R.id.widget_alerts,
                when (alerts) { 0 -> "Aucune alerte"; 1 -> "1 alerte"; 100 -> "100+ alertes"; else -> "$alerts alertes" },
            )
            val open = Intent(Intent.ACTION_VIEW, Uri.parse("frigate://live/$server/${Uri.encode(camera)}"))
                .setClass(ctx, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            views.setOnClickPendingIntent(
                R.id.widget_image,
                PendingIntent.getActivity(ctx, id, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE),
            )
        }
        // Verrou de l'app actif : pas d'image des caméras sur l'écran d'accueil.
        val locked = ctx.getSharedPreferences("frigate", Context.MODE_PRIVATE).getBoolean("lock", false)
        if (locked) {
            views.setImageViewBitmap(R.id.widget_image, null)
            views.setTextViewText(R.id.widget_camera, "Image masquée (verrou)")
        } else {
            // Image demandée en 270 px de haut : assez légère pour un widget.
            BitmapFactory.decodeFile(image.path)?.let { views.setImageViewBitmap(R.id.widget_image, it) }
        }
        val refresh = PendingIntent.getBroadcast(
            ctx, id, updateIntent(ctx, intArrayOf(id)),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        views.setOnClickPendingIntent(R.id.widget_refresh, refresh)
        mgr.updateAppWidget(id, views)
    }
}
