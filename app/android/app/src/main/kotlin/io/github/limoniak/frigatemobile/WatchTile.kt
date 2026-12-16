package io.github.limoniak.frigatemobile

import android.Manifest
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.Log

/** Tuile des Réglages rapides : met en pause ou reprend la surveillance (les notifications). */
class WatchTile : TileService() {
    companion object {
        /** Redessine la tuile après un changement fait dans l'app. */
        fun refresh(ctx: Context) {
            try {
                requestListeningState(ctx, ComponentName(ctx, WatchTile::class.java))
            } catch (e: Exception) {
                Log.d("frigate", "tuile non rafraîchie : $e") // tuile absente du volet
            }
        }
    }

    override fun onStartListening() = update()

    override fun onClick() {
        val on = !WatchService.isOn(this)
        val allowed = Build.VERSION.SDK_INT < 33 ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        if (on && !allowed) return openApp() // la permission se demande dans l'app
        try {
            WatchService.setOn(this, on)
        } catch (e: IllegalStateException) {
            // Android peut refuser de lancer le service depuis le volet : l'app le relance à l'ouverture.
            Log.w("frigate", "service non démarré depuis la tuile : $e")
            openApp()
        }
        update()
    }

    private fun openApp() {
        val intent = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_IMMUTABLE))
        } else {
            @Suppress("DEPRECATION", "StartActivityAndCollapseDeprecated")
            startActivityAndCollapse(intent)
        }
    }

    private fun update() {
        val tile = qsTile ?: return
        val on = WatchService.isOn(this)
        tile.state = if (on) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = "Alertes Frigate"
        if (Build.VERSION.SDK_INT >= 29) tile.subtitle = if (on) "Actives" else "En pause"
        tile.updateTile()
    }
}
