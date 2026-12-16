package io.github.limoniak.frigatemobile

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.webkit.CookieManager
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private companion object {
        const val REQ_NOTIFICATIONS = 1
        const val REQ_PICK_IMAGE = 2
        const val MAX_IMAGE = 20 * 1024 * 1024
    }

    private var channel: MethodChannel? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var pendingWatch: MethodChannel.Result? = null
    private var pendingPick: MethodChannel.Result? = null

    private fun pickImage(result: MethodChannel.Result) {
        pendingPick?.success(null)
        pendingPick = result
        val intent = if (Build.VERSION.SDK_INT >= 33) {
            Intent(android.provider.MediaStore.ACTION_PICK_IMAGES).setType("image/*")
        } else {
            Intent(Intent.ACTION_GET_CONTENT).setType("image/*").addCategory(Intent.CATEGORY_OPENABLE)
        }
        startActivityForResult(intent, REQ_PICK_IMAGE)
    }

    @Deprecated("FlutterActivity n'est pas une ComponentActivity : pas d'API Activity Result.")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_PICK_IMAGE) return
        val result = pendingPick ?: return
        pendingPick = null
        val uri = data?.data.takeIf { resultCode == RESULT_OK } ?: return result.success(null)
        try {
            val bytes = contentResolver.openInputStream(uri)?.use { input ->
                val buf = java.io.ByteArrayOutputStream()
                val chunk = ByteArray(64 * 1024)
                while (true) {
                    val n = input.read(chunk)
                    if (n < 0) break
                    buf.write(chunk, 0, n)
                    if (buf.size() > MAX_IMAGE) throw java.io.IOException("image trop lourde (20 Mo max)")
                }
                buf.toByteArray()
            }
            result.success(bytes)
        } catch (e: Exception) {
            result.error("pick", e.message, null)
        }
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        val ch = MethodChannel(engine.dartExecutor.binaryMessenger, "frigate/platform")
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                // Clé des secrets, base (exclue des sauvegardes) et lien d'ouverture éventuel.
                "bootstrap" -> result.success(
                    mapOf(
                        "dataKey" to KeyVault.dataKey(this),
                        "dbPath" to NativeCore.dbPath(this),
                        "link" to intent?.dataString,
                    )
                )
                "watching" -> result.success(WatchService.isOn(this))
                // Connexion SSO : cookies posés par Pangolin pour l'adresse distante, puis effacés
                // de la WebView (ils ne vivent plus que chiffrés dans le core).
                "ssoCookies" -> result.success(CookieManager.getInstance().getCookie(call.arguments as String))
                "clearWebCookies" -> CookieManager.getInstance().removeAllCookies {
                    CookieManager.getInstance().flush()
                    result.success(null)
                }
                // Fuseau IANA, pour les jours et heures des enregistrements Frigate.
                "timezone" -> result.success(java.util.TimeZone.getDefault().id)
                // Photo d'un visage : sélecteur système, sans permission de stockage.
                "pickImage" -> pickImage(result)
                // Direct et clips : l'écran ne s'éteint pas pendant la lecture.
                "keepScreenOn" -> {
                    if (call.arguments as Boolean) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    result.success(null)
                }
                "setWatching" -> setWatching(call.arguments as Boolean, result)
                else -> result.notImplemented()
            }
        }
        channel = ch
        watchNetwork()
        WatchService.sync(this) // relance le service s'il a été arrêté
    }

    private fun setWatching(on: Boolean, result: MethodChannel.Result) {
        val needsPermission = on && Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        if (!needsPermission) {
            WatchService.setOn(this, on)
            return result.success(on)
        }
        pendingWatch?.success(false)
        pendingWatch = result
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQ_NOTIFICATIONS)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQ_NOTIFICATIONS) return
        val granted = grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED
        if (granted) WatchService.setOn(this, true)
        pendingWatch?.success(granted)
        pendingWatch = null
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        intent.dataString?.let { channel?.invokeMethod("openLink", it) }
    }

    /** Changement de réseau par défaut (Wi-Fi ↔ mobile) : le core refait le choix local/distant. */
    private fun watchNetwork() {
        val cm = getSystemService(ConnectivityManager::class.java)
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = NativeCore.networkChanged()
            override fun onLost(network: Network) = NativeCore.networkChanged()
        }
        cm.registerDefaultNetworkCallback(cb)
        networkCallback = cb
    }

    override fun onDestroy() {
        networkCallback?.let { getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(it) }
        super.onDestroy()
    }
}
