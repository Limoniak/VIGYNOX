package io.github.limoniak.vigynox

import android.app.Notification
import android.app.NotificationManager
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.IBinder
import android.util.Log
import kotlin.concurrent.thread

/**
 * Service au premier plan : garde la connexion WebSocket à Frigate ouverte et affiche
 * les notifications. Aucun serveur push : tout part du téléphone.
 */
class WatchService : Service() {
    companion object {
        private const val PREFS = "frigate"
        private const val KEY_ON = "watching"

        // Service vivant. Le démarrage du core se fait sur un autre thread : s'il finit alors
        // qu'aucun service ne vit plus, il arrête aussitôt la surveillance qu'il vient de lancer.
        private val lock = Any()
        private var alive: WatchService? = null

        fun isRunning() = synchronized(lock) { alive != null }

        fun isOn(ctx: Context) = ctx.getSharedPreferences(PREFS, MODE_PRIVATE).getBoolean(KEY_ON, false)

        fun setOn(ctx: Context, on: Boolean) {
            ctx.getSharedPreferences(PREFS, MODE_PRIVATE).edit().putBoolean(KEY_ON, on).apply()
            WatchTile.refresh(ctx)
            sync(ctx)
        }

        /** Démarre ou arrête le service selon le réglage. */
        fun sync(ctx: Context) {
            val intent = Intent(ctx, WatchService::class.java)
            if (isOn(ctx)) ctx.startForegroundService(intent) else ctx.stopService(intent)
        }
    }

    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    /** Écran allumé ou éteint, chargeur branché ou non : le rythme de lecture suit. */
    private val paceReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context, intent: Intent) {
            PollReceiver.apply(ctx)
        }
    }

    override fun onCreate() {
        super.onCreate()
        Notifier.createChannels(this)
        val ongoing = ongoing("Surveillance active", "Les alertes Frigate arrivent en direct.")
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(1, ongoing, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(1, ongoing)
        }
        synchronized(lock) { alive = this }
        val app = applicationContext
        // Ouverture de la base hors du thread principal.
        thread(name = "frigate-start") {
            val err = try {
                NativeCore.start(NativeCore.dbPath(app), KeyVault.dataKey(app), Notifier(app))
            } catch (e: Exception) {
                e.toString() // Keystore indisponible… : pas de plantage du service
            }
            if (err != null) {
                Log.w("frigate", "surveillance non démarrée : $err")
                // Sans cela, la notification dirait « active » alors qu'aucune alerte n'arrivera.
                synchronized(lock) {
                    if (alive != null) getSystemService(NotificationManager::class.java)
                        .notify(1, ongoing("Surveillance en panne", "Ouvrez l'app pour la relancer. $err"))
                }
            }
            synchronized(lock) { if (alive == null) NativeCore.stop() else PollReceiver.apply(app) }
            PushReceiver.sync(app) // l'adresse donnée par Google peut avoir changé
        }
        registerReceiver(paceReceiver, IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_POWER_CONNECTED)
            addAction(Intent.ACTION_POWER_DISCONNECTED)
        })
        val cm = getSystemService(ConnectivityManager::class.java)
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = NativeCore.networkChanged()
            override fun onLost(network: Network) = NativeCore.networkChanged()
        }
        cm.registerDefaultNetworkCallback(cb)
        networkCallback = cb
    }

    private fun ongoing(title: String, text: String) = Notification.Builder(this, Notifier.CH_SERVICE)
        .setSmallIcon(R.drawable.ic_stat_vigynox)
        .setContentTitle(title)
        .setContentText(text)
        .setContentIntent(Notifier.linkIntent(this, "frigate://review", 0))
        .build()

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int) = START_STICKY

    override fun onDestroy() {
        unregisterReceiver(paceReceiver)
        PollReceiver.cancel(this)
        networkCallback?.let { getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(it) }
        synchronized(lock) {
            if (alive === this) {
                alive = null
                NativeCore.stop()
            }
        }
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
