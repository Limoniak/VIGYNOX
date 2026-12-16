package io.github.limoniak.frigatemobile

import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        val ch = MethodChannel(engine.dartExecutor.binaryMessenger, "frigate/platform")
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                // Clé des secrets et dossier de la base (exclu des sauvegardes).
                "bootstrap" -> result.success(
                    mapOf("dataKey" to KeyVault.dataKey(this), "dir" to noBackupFilesDir.absolutePath)
                )
                else -> result.notImplemented()
            }
        }
        channel = ch
        watchNetwork()
    }

    /** Prévient le core à chaque changement de réseau : il refait le choix local/distant. */
    private fun watchNetwork() {
        val cm = getSystemService(ConnectivityManager::class.java)
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = notifyChange()
            override fun onLost(network: Network) = notifyChange()
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) = notifyChange()
        }
        cm.registerDefaultNetworkCallback(cb)
        networkCallback = cb
    }

    private fun notifyChange() = runOnUiThread { channel?.invokeMethod("networkChanged", null) }

    override fun onDestroy() {
        networkCallback?.let { getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(it) }
        super.onDestroy()
    }
}
