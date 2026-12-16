package io.github.limoniak.frigatemobile

import android.app.Notification
import android.app.Service
import android.content.Context
import android.content.Intent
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

        fun isOn(ctx: Context) = ctx.getSharedPreferences(PREFS, MODE_PRIVATE).getBoolean(KEY_ON, false)

        fun setOn(ctx: Context, on: Boolean) {
            ctx.getSharedPreferences(PREFS, MODE_PRIVATE).edit().putBoolean(KEY_ON, on).apply()
            sync(ctx)
        }

        /** Démarre ou arrête le service selon le réglage. */
        fun sync(ctx: Context) {
            val intent = Intent(ctx, WatchService::class.java)
            if (isOn(ctx)) ctx.startForegroundService(intent) else ctx.stopService(intent)
        }
    }

    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    override fun onCreate() {
        super.onCreate()
        Notifier.createChannels(this)
        val ongoing = Notification.Builder(this, Notifier.CH_SERVICE)
            .setSmallIcon(R.drawable.ic_stat_camera)
            .setContentTitle("Surveillance active")
            .setContentText("Les alertes Frigate arrivent en direct.")
            .setContentIntent(Notifier.linkIntent(this, "frigate://review", 0))
            .build()
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(1, ongoing, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(1, ongoing)
        }
        val app = applicationContext
        // Ouverture de la base hors du thread principal.
        thread(name = "frigate-start") {
            val err = NativeCore.start(NativeCore.dbPath(app), KeyVault.dataKey(app), Notifier(app))
            if (err != null) Log.w("frigate", "surveillance non démarrée : $err")
        }
        val cm = getSystemService(ConnectivityManager::class.java)
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = NativeCore.networkChanged()
            override fun onLost(network: Network) = NativeCore.networkChanged()
        }
        cm.registerDefaultNetworkCallback(cb)
        networkCallback = cb
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int) = START_STICKY

    override fun onDestroy() {
        networkCallback?.let { getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(it) }
        NativeCore.stop()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
