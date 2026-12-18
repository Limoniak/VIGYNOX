package io.github.limoniak.frigatemobile

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.text.format.DateUtils
import android.util.Log
import android.view.View
import android.widget.RemoteViews
import org.json.JSONObject
import java.io.File
import kotlin.concurrent.thread

/**
 * Widget « Alertes récentes » : les trois dernières alertes du premier serveur, avec leur image.
 * Toucher une ligne ouvre la review ; l'en-tête ouvre l'onglet Review ; le bouton rafraîchit.
 */
class RecentAlertsWidget : AppWidgetProvider() {
    companion object {
        private const val COUNT = 3
        private val ROWS = intArrayOf(R.id.recent_row_0, R.id.recent_row_1, R.id.recent_row_2)
        private val IMAGES = intArrayOf(R.id.recent_image_0, R.id.recent_image_1, R.id.recent_image_2)
        private val TITLES = intArrayOf(R.id.recent_title_0, R.id.recent_title_1, R.id.recent_title_2)
        private val TIMES = intArrayOf(R.id.recent_time_0, R.id.recent_time_1, R.id.recent_time_2)

        private fun ids(ctx: Context): IntArray =
            AppWidgetManager.getInstance(ctx).getAppWidgetIds(ComponentName(ctx, RecentAlertsWidget::class.java))

        /** Rafraîchit les widgets (nouvelle alerte, verrou). Sans widget, ne fait rien. */
        fun refreshAll(ctx: Context) {
            val ids = ids(ctx)
            if (ids.isNotEmpty()) ctx.sendBroadcast(updateIntent(ctx, ids))
        }

        private fun updateIntent(ctx: Context, ids: IntArray) =
            Intent(ctx, RecentAlertsWidget::class.java)
                .setAction(AppWidgetManager.ACTION_APPWIDGET_UPDATE)
                .putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids)

        private fun open(ctx: Context, link: String, code: Int): PendingIntent =
            PendingIntent.getActivity(
                ctx, code,
                Intent(Intent.ACTION_VIEW, Uri.parse(link)).setClass(ctx, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
    }

    override fun onUpdate(ctx: Context, mgr: AppWidgetManager, ids: IntArray) {
        val pending = goAsync()
        val app = ctx.applicationContext
        thread(name = "frigate-recent-widget") {
            try {
                // Mêmes données pour tous les widgets de ce type : un seul appel au serveur.
                val views = build(app, ids.firstOrNull() ?: 0)
                for (id in ids) {
                    views.setOnClickPendingIntent(
                        R.id.recent_refresh,
                        PendingIntent.getBroadcast(
                            app, id, updateIntent(app, intArrayOf(id)),
                            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                        ),
                    )
                    mgr.updateAppWidget(id, views)
                }
            } finally {
                pending.finish()
            }
        }
    }

    private fun build(ctx: Context, code: Int): RemoteViews {
        val views = RemoteViews(ctx.packageName, R.layout.widget_recent)
        views.setOnClickPendingIntent(R.id.recent_header, open(ctx, "frigate://review", code))
        val dir = File(ctx.cacheDir, "recent_widget").apply { mkdirs() }
        val json = try {
            JSONObject(NativeCore.recentAlerts(NativeCore.dbPath(ctx), KeyVault.dataKey(ctx), COUNT, dir.path))
        } catch (e: Exception) {
            JSONObject().put("error", e.toString())
        }
        val error = json.optString("error")
        val items = json.optJSONArray("items")
        if (error.isNotEmpty() || items == null) {
            Log.w("frigate", "widget alertes récentes : $error")
            views.setTextViewText(R.id.recent_empty, if (error == "aucun serveur") "Ajoutez un serveur dans l'app" else "Serveur injoignable")
            return views
        }
        views.setViewVisibility(R.id.recent_empty, if (items.length() == 0) View.VISIBLE else View.GONE)
        // Verrou de l'app actif : pas d'image des caméras sur l'écran d'accueil.
        val locked = ctx.getSharedPreferences("frigate", Context.MODE_PRIVATE).getBoolean("lock", false)
        val server = json.getLong("server_id")
        for (i in 0 until COUNT) {
            if (i >= items.length()) {
                views.setViewVisibility(ROWS[i], View.GONE)
                continue
            }
            val item = items.getJSONObject(i)
            views.setViewVisibility(ROWS[i], View.VISIBLE)
            val label = item.optString("label")
            views.setTextViewText(TITLES[i], if (label.isEmpty()) item.getString("camera") else "${item.getString("camera")} : $label")
            val start = (item.getDouble("start") * 1000).toLong()
            views.setTextViewText(
                TIMES[i],
                DateUtils.getRelativeTimeSpanString(start, System.currentTimeMillis(), DateUtils.MINUTE_IN_MILLIS),
            )
            val image = File(dir, "recent_$i.webp")
            views.setImageViewBitmap(IMAGES[i], if (locked) null else BitmapFactory.decodeFile(image.path))
            views.setOnClickPendingIntent(
                ROWS[i],
                open(ctx, "frigate://review/$server/${Uri.encode(item.getString("id"))}", code * COUNT + i + 1),
            )
        }
        return views
    }
}
