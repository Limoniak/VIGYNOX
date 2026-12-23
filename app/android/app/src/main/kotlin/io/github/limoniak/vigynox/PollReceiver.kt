package io.github.limoniak.vigynox

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import kotlin.concurrent.thread

/**
 * Économie de batterie, au choix de l'utilisateur : écran éteint et non branché, le téléphone lit les alertes toutes les
 * quelques minutes. Frigate diffuse tout ce qu'il fait à chaque connexion ouverte : la radio ne dormirait jamais.
 */
class PollReceiver : BroadcastReceiver() {
    companion object {
        /** Réveil par Google : lecture de secours, pour ce que Frigate n'envoie pas (détections, alertes rapprochées). */
        private const val BACKUP = 15

        /** Minutes entre deux lectures ; 0 : connexion permanente, y compris tant que Google n'a pas fait ses preuves. */
        fun minutes(pref: String?, interactive: Boolean, plugged: Boolean, pushReady: () -> Boolean): Int = when {
            interactive || plugged -> 0
            pref == PushReceiver.MODE -> if (pushReady()) BACKUP else 0
            else -> pref?.toIntOrNull()?.coerceIn(0, 10) ?: 0
        }

        /** Lecture immédiate, écran éteint. [first] : à faire avant, hors du thread principal. */
        fun read(ctx: Context, first: () -> Unit = {}) {
            // Le téléphone reste éveillé le temps de la lecture, pas plus.
            val lock = ctx.getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "vigynox:poll")
            lock.acquire(60_000)
            thread(name = "frigate-poll") {
                try {
                    first()
                    // La prochaine lecture est prévue avant celle-ci, quoi qu'il arrive.
                    if (WatchService.isRunning() && apply(ctx)) {
                        NativeCore.poll()
                        // Alerte passée sans réveil de Google : retour à la connexion permanente.
                        if (WatchService.isRunning()) apply(ctx)
                    }
                } finally {
                    if (lock.isHeld) lock.release()
                }
            }
        }

        private fun minutes(ctx: Context): Int {
            val battery = ctx.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            return minutes(
                ctx.getSharedPreferences(MainActivity.UI_PREFS, Context.MODE_PRIVATE).getString("pollMinutes", null),
                ctx.getSystemService(PowerManager::class.java).isInteractive,
                (battery?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0) != 0,
                NativeCore::pushReady,
            )
        }

        /** À chaque changement d'écran ou d'alimentation, et à chaque lecture. */
        fun apply(ctx: Context): Boolean {
            val minutes = minutes(ctx)
            NativeCore.setPolling(minutes > 0)
            if (minutes > 0) schedule(ctx, minutes) else cancel(ctx)
            return minutes > 0
        }

        fun cancel(ctx: Context) = ctx.getSystemService(AlarmManager::class.java).cancel(pending(ctx))

        private fun schedule(ctx: Context, minutes: Int) {
            val alarms = ctx.getSystemService(AlarmManager::class.java)
            val at = SystemClock.elapsedRealtime() + minutes * 60_000L
            // App exclue de l'optimisation de batterie : l'heure exacte est permise. Sinon, Android peut retarder un peu.
            if (Build.VERSION.SDK_INT < 31 || alarms.canScheduleExactAlarms()) {
                alarms.setExactAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, at, pending(ctx))
            } else {
                alarms.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, at, pending(ctx))
            }
        }

        private fun pending(ctx: Context): PendingIntent = PendingIntent.getBroadcast(
            ctx, 0, Intent(ctx, PollReceiver::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
    }

    override fun onReceive(ctx: Context, intent: Intent) {
        if (WatchService.isRunning()) read(ctx.applicationContext) // service arrêté entre-temps : on ne relance rien
    }
}
