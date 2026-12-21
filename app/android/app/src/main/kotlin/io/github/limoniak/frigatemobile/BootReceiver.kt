package io.github.limoniak.frigatemobile

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

/** Relance la surveillance après un redémarrage ou une mise à jour de l'app. */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED || intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            // Refus d'Android (constructeur, batterie) : l'app relancera le service à son ouverture.
            runCatching { WatchService.sync(ctx) }.onFailure { Log.w("frigate", "surveillance non relancée : $it") }
            Updater.schedule(ctx)
        }
    }
}
