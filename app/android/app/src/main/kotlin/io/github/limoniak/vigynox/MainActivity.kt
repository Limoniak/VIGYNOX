package io.github.limoniak.vigynox

import android.Manifest
import android.app.KeyguardManager
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.CancellationSignal
import android.app.PictureInPictureParams
import android.content.res.Configuration
import android.util.Rational
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.provider.Settings
import android.webkit.CookieManager
import android.view.WindowManager
import com.google.zxing.client.android.Intents
import com.journeyapps.barcodescanner.ScanIntentResult
import com.journeyapps.barcodescanner.ScanOptions
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        /** Préférences écrites par Dart (`savePref`). */
        const val UI_PREFS = "ui"
        private const val REQ_NOTIFICATIONS = 1
        private const val REQ_PICK_IMAGE = 2
        private const val REQ_UNLOCK = 3
        private const val REQ_SCAN = 4
        private const val PREFS = "frigate"
        private const val KEY_LOCK = "lock"
        private const val AUTHENTICATORS =
            BiometricManager.Authenticators.BIOMETRIC_STRONG or BiometricManager.Authenticators.DEVICE_CREDENTIAL
        private const val MAX_IMAGE = 20 * 1024 * 1024
    }

    private var channel: MethodChannel? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var pendingWatch: MethodChannel.Result? = null
    private var pendingPick: MethodChannel.Result? = null
    private var pendingScan: MethodChannel.Result? = null
    private var pendingUnlock: MethodChannel.Result? = null
    /** Direct à l'écran : on passe en image dans l'image en quittant l'app. */
    private var pipAllowed = false

    private fun pipParams(): PictureInPictureParams.Builder {
        val b = PictureInPictureParams.Builder().setAspectRatio(Rational(16, 9))
        if (Build.VERSION.SDK_INT >= 31) b.setAutoEnterEnabled(pipAllowed).setSeamlessResizeEnabled(true)
        return b
    }

    private fun hasPip() = packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private fun setPip(on: Boolean) {
        pipAllowed = on && hasPip()
        if (hasPip()) setPictureInPictureParams(pipParams().build())
    }

    private fun enterPip(): Boolean = hasPip() && try {
        enterPictureInPictureMode(pipParams().build())
    } catch (e: IllegalStateException) {
        false // désactivé par l'utilisateur dans les réglages Android
    }

    // Avant Android 12, pas d'entrée automatique : on la déclenche au bouton Accueil.
    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (pipAllowed && Build.VERSION.SDK_INT < 31) enterPip()
    }

    override fun onPictureInPictureModeChanged(inPip: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(inPip, newConfig)
        channel?.invokeMethod("pip", inPip)
    }

    private fun lockOn() = getSharedPreferences(PREFS, MODE_PRIVATE).getBoolean(KEY_LOCK, false)

    /** Le téléphone a-t-il une empreinte, un visage ou un code ? Sinon le verrou serait inutile. */
    private fun canLock(): Boolean =
        if (Build.VERSION.SDK_INT >= 30) {
            getSystemService(BiometricManager::class.java).canAuthenticate(AUTHENTICATORS) == BiometricManager.BIOMETRIC_SUCCESS
        } else {
            getSystemService(KeyguardManager::class.java).isDeviceSecure
        }

    /** Verrou actif : pas d'aperçu des caméras dans les apps récentes. */
    private fun applyPrivacy() {
        if (Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(!lockOn())
    }

    private fun setLock(on: Boolean): Boolean {
        if (on && !canLock()) return false
        getSharedPreferences(PREFS, MODE_PRIVATE).edit().putBoolean(KEY_LOCK, on).commit()
        applyPrivacy()
        CameraWidget.refreshAll(this) // image masquée ou réaffichée
        RecentAlertsWidget.refreshAll(this)
        return true
    }

    /** Empreinte, visage ou code du téléphone. Rend vrai si l'utilisateur est reconnu. */
    private fun authenticate(result: MethodChannel.Result) {
        // Code du téléphone retiré depuis : plus rien à demander, l'app resterait fermée pour toujours.
        if (!getSystemService(KeyguardManager::class.java).isDeviceSecure) return result.success(true)
        pendingUnlock?.success(false)
        pendingUnlock = result
        if (Build.VERSION.SDK_INT >= 30) {
            val prompt = BiometricPrompt.Builder(this)
                .setTitle("VIGYNOX")
                .setSubtitle("Déverrouiller l'application")
                .setAllowedAuthenticators(AUTHENTICATORS)
                .build()
            prompt.authenticate(CancellationSignal(), mainExecutor, object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(r: BiometricPrompt.AuthenticationResult) = unlocked(true)
                override fun onAuthenticationError(code: Int, msg: CharSequence) = unlocked(false)
                // Échec d'une tentative : la fenêtre reste ouverte pour réessayer.
            })
        } else {
            val km = getSystemService(KeyguardManager::class.java)
            @Suppress("DEPRECATION")
            val intent = km.createConfirmDeviceCredentialIntent("VIGYNOX", "Déverrouiller l'application")
                ?: return unlocked(true) // aucun verrou sur le téléphone
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_UNLOCK)
        }
    }

    private fun unlocked(ok: Boolean) {
        pendingUnlock?.success(ok)
        pendingUnlock = null
    }

    private fun scanQr(result: MethodChannel.Result) {
        pendingScan?.success(null)
        pendingScan = result
        val options = ScanOptions()
            .setDesiredBarcodeFormats(ScanOptions.QR_CODE)
            .setPrompt("Visez le code affiché sur la télé")
            .setBeepEnabled(false)
            .setOrientationLocked(false)
            .addExtra(Intents.Scan.SHOW_MISSING_CAMERA_PERMISSION_DIALOG, false) // l'app l'explique elle-même
        startActivityForResult(options.createScanIntent(this), REQ_SCAN)
    }

    private fun scanned(resultCode: Int, data: Intent?) {
        val result = pendingScan ?: return
        pendingScan = null
        val scan = ScanIntentResult.parseActivityResult(resultCode, data)
        if (data?.getBooleanExtra(Intents.Scan.MISSING_CAMERA_PERMISSION, false) == true) {
            result.error("camera", null, null)
        } else {
            result.success(scan.contents)
        }
    }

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
        if (requestCode == REQ_UNLOCK) return unlocked(resultCode == RESULT_OK)
        if (requestCode == REQ_SCAN) return scanned(resultCode, data)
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
                        // Rouverte depuis les apps récentes : l'ancien lien de notification ne doit pas rejouer.
                        "link" to intent?.takeIf { it.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0 }?.dataString,
                        "lock" to lockOn(),
                        "tv" to packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK),
                        "version" to packageManager.getPackageInfo(packageName, 0).versionName,
                        "ui" to getSharedPreferences(UI_PREFS, MODE_PRIVATE).all.mapValues { it.value.toString() },
                    )
                )
                // Choix d'affichage (serveur, groupe de caméras) gardés entre deux lancements.
                "setPref" -> {
                    val key = call.argument<String>("key")!!
                    val value = call.argument<String>("value")
                    getSharedPreferences(UI_PREFS, MODE_PRIVATE).edit().apply {
                        if (value == null) remove(key) else putString(key, value)
                    }.apply()
                    result.success(null)
                }
                "watching" -> result.success(WatchService.isOn(this))
                // Réveil par Google. Faux sans les services Google Play.
                "pushAvailable" -> result.success(PushReceiver.available(this))
                "pushSync" -> { PushReceiver.sync(this); result.success(null) }
                "pushForget" -> { PushReceiver.forget(this); result.success(null) }
                // Données mobiles (ou partage de connexion) : la grille du direct ralentit.
                "metered" -> result.success(
                    getSystemService(android.net.ConnectivityManager::class.java).isActiveNetworkMetered,
                )
                // Hors optimisation de batterie : certains constructeurs coupent sinon le service.
                "batteryFree" -> result.success(
                    getSystemService(android.os.PowerManager::class.java).isIgnoringBatteryOptimizations(packageName),
                )
                "requestBatteryFree" -> {
                    @android.annotation.SuppressLint("BatteryLife") // APK direct, hors Play Store
                    val ask = Intent(
                        android.provider.Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                        android.net.Uri.parse("package:$packageName"),
                    )
                    runCatching { startActivity(ask) }
                        .onFailure { startActivity(Intent(android.provider.Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)) }
                    result.success(null)
                }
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
                // Notifications coupées dans Android : la surveillance tourne, mais rien ne s'affiche.
                "notificationsAllowed" -> result.success(
                    getSystemService(android.app.NotificationManager::class.java).areNotificationsEnabled(),
                )
                "openNotificationSettings" -> result.success(runCatching {
                    startActivity(
                        Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName),
                    )
                }.isSuccess)
                "setWatching" -> setWatching(call.arguments as Boolean, result)
                // Alerte d'essai (voir simulate_alert), par le même chemin qu'une vraie. Rend ce qui l'empêche de s'afficher, ou null.
                "showAlert" -> {
                    val json = call.argument<String>("json")!!
                    Notifier(this).notify(json, call.argument<ByteArray>("image"))
                    val n = org.json.JSONObject(json)
                    val style = n.getString("style")
                    if (!TvPopup.isTv(this)) {
                        val on = getSystemService(android.app.NotificationManager::class.java).areNotificationsEnabled()
                        result.success(if (on) null else "notifications")
                    } else if (style == "silent") result.success("silent")
                    else window.decorView.post { // après l'ouverture de la fenêtre, elle aussi mise en file
                        result.success(TvPopup.blocked(this, n.getLong("server"), n.getString("camera"), style == "urgent") ?: TvPopup.failure)
                    }
                }
                // Réglages de la fenêtre TV : aperçu immédiat.
                "previewPopup" -> {
                    val n = org.json.JSONObject(call.argument<String>("json")!!)
                    TvPopup.show(this, n.getLong("server"), n.getString("camera"), n.getString("title"), n.getString("body"),
                        n.getString("link"), null, 0, n.getBoolean("urgent"), preview = true)
                    result.success(null)
                }
                "ruleChannels" -> { Notifier.syncRuleChannels(this, call.arguments()!!); result.success(null) }
                // Son, vibration et bandeau d'une règle : l'écran d'Android.
                "openRuleChannel" -> {
                    val id = Notifier.ruleChannel(
                        this, call.argument<Number>("id")!!.toLong(), call.argument("name"), call.argument<String>("style")!!,
                    )
                    result.success(runCatching {
                        startActivity(
                            Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                                .putExtra(Settings.EXTRA_CHANNEL_ID, id),
                        )
                    }.isSuccess)
                }
                // Télés du réseau local, puis APK à leur installer.
                "findTvs" -> TvFinder.find(this) { runOnUiThread { result.success(it) } }
                "tvApk" -> kotlin.concurrent.thread(name = "frigate-tv-apk") {
                    try {
                        val path = Updater.download(applicationContext, call.arguments()!!)
                        runOnUiThread { result.success(path) }
                    } catch (e: Exception) {
                        runOnUiThread { result.error("apk", e.message, null) }
                    }
                }
                "setLock" -> result.success(setLock(call.arguments as Boolean))
                "authenticate" -> authenticate(result)
                "setPip" -> { setPip(call.arguments as Boolean); result.success(null) }
                "enterPip" -> result.success(enterPip())
                // Capture ou vidéo : partage, ou enregistrement dans la galerie (rend faux avant Android 10).
                "media" -> {
                    val url = call.argument<String>("url")!!
                    val name = call.argument<String>("name")!!
                    val mime = call.argument<String>("mime")!!
                    val save = call.argument<Boolean>("save") == true
                    kotlin.concurrent.thread(name = "frigate-media") {
                        try {
                            val file = MediaShare.download(this, url, name)
                            val done = if (save) MediaShare.saveToGallery(this, file, mime) else {
                                MediaShare.share(this, file, mime)
                                true
                            }
                            runOnUiThread { result.success(done) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("media", e.message, null) }
                        }
                    }
                }
                "pinWidget" -> result.success(
                    CameraWidget.pin(this, (call.argument<Number>("server") ?: -1).toLong(), call.argument<String>("camera") ?: ""),
                )
                "overlayAllowed" -> result.success(TvPopup.allowed(this))
                // Autorisation « par-dessus d'autres apps » ; faux si la TV n'a pas cet écran (adb seulement).
                "requestOverlay" -> result.success(openAppSetting(Settings.ACTION_MANAGE_OVERLAY_PERMISSION))
                "updateState" -> result.success(mapOf("allowed" to Updater.allowed(this), "silent" to (Build.VERSION.SDK_INT >= 31)))
                "allowUpdates" -> result.success(openAppSetting(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES))
                "updateNow" -> kotlin.concurrent.thread(name = "frigate-update") {
                    try {
                        val state = Updater.run(applicationContext)
                        runOnUiThread { result.success(state) }
                    } catch (e: Exception) {
                        runOnUiThread { result.error("update", e.message, null) }
                    }
                }
                // QR code d'une TV à configurer ; null si l'utilisateur annule.
                "scanQr" -> scanQr(result)
                "pinShortcut" -> result.success(
                    pinShortcut(
                        (call.argument<Number>("server") ?: -1).toLong(),
                        call.argument<String>("camera") ?: "",
                        call.argument<String>("label") ?: "",
                    ),
                )
                else -> result.notImplemented()
            }
        }
        channel = ch
        applyPrivacy()
        watchNetwork()
        Updater.schedule(this)
        // Passé à l'arrière-plan entre-temps, Android refuse : pas de plantage, relancé à la prochaine ouverture.
        runCatching { WatchService.sync(this) } // relance le service s'il a été arrêté
    }

    /** Raccourci épinglé `frigate://live/<serveur>/<caméra>` ; Android demande confirmation. */
    private fun pinShortcut(server: Long, camera: String, label: String): Boolean {
        val mgr = getSystemService(android.content.pm.ShortcutManager::class.java)
        if (mgr == null || !mgr.isRequestPinShortcutSupported || camera.isEmpty()) return false
        val link = Intent(Intent.ACTION_VIEW, android.net.Uri.parse("frigate://live/$server/${android.net.Uri.encode(camera)}"))
            .setClass(this, MainActivity::class.java)
        val info = android.content.pm.ShortcutInfo.Builder(this, "live-$server-$camera")
            .setShortLabel(label.ifEmpty { camera }.take(25))
            .setLongLabel("Direct : ${label.ifEmpty { camera }}")
            .setIcon(android.graphics.drawable.Icon.createWithResource(this, R.mipmap.ic_launcher))
            .setIntent(link)
            .build()
        return mgr.requestPinShortcut(info, null)
    }

    /** Écran d'autorisation d'Android pour cette app ; faux si la TV ne l'a pas (adb seulement). */
    private fun openAppSetting(action: String): Boolean = try {
        startActivity(Intent(action, android.net.Uri.parse("package:$packageName")))
        true
    } catch (e: android.content.ActivityNotFoundException) {
        false
    }

    override fun onStart() {
        super.onStart()
        Updater.visible = true
    }

    override fun onStop() {
        Updater.visible = false
        super.onStop()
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
