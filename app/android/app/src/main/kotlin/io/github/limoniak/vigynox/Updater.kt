package io.github.limoniak.vigynox

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import android.util.Log
import android.widget.Toast
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/**
 * L'app se met à jour elle-même depuis les releases GitHub du projet. Android n'accepte qu'un APK signé avec
 * la même clé et de version supérieure : un fichier altéré ou tronqué est refusé, rien d'autre à contrôler ici.
 * Demande une fois « Installer des applis inconnues ». Android 12+ : installation sans confirmation.
 */
object Updater {
    private const val LATEST = "https://api.github.com/repos/Limoniak/VIGYNOX/releases/latest"
    private const val JOB_ID = 1

    /** L'app est à l'écran (image dans l'image comprise) : installer la fermerait. */
    @Volatile var visible = false

    fun allowed(ctx: Context) = ctx.packageManager.canRequestPackageInstalls()

    /** Recherche deux fois par jour, hors données mobiles. */
    fun schedule(ctx: Context) {
        val jobs = ctx.getSystemService(JobScheduler::class.java)
        if (jobs.getPendingJob(JOB_ID) != null) return
        jobs.schedule(
            JobInfo.Builder(JOB_ID, ComponentName(ctx, UpdateJob::class.java))
                .setPeriodic(TimeUnit.HOURS.toMillis(12))
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_UNMETERED)
                .setPersisted(true)
                .build(),
        )
    }

    /** « v0.1.12 » est-elle plus récente que « 0.1.9 » ? Une version illisible n'est jamais installée. */
    fun isNewer(tag: String, current: String): Boolean {
        fun parts(v: String): List<Int>? =
            v.removePrefix("v").split(".").map { it.toIntOrNull() }.let { p -> p.filterNotNull().takeIf { it.size == p.size } }
        val a = parts(tag) ?: return false
        val b = parts(current) ?: return false
        for (i in 0 until maxOf(a.size, b.size)) {
            val d = a.getOrElse(i) { 0 }.compareTo(b.getOrElse(i) { 0 })
            if (d != 0) return d > 0
        }
        return false
    }

    /** APK de la release pour cet appareil, dans l'ordre de préférence d'Android. */
    fun pickApk(names: List<String>, abis: List<String>): String? =
        abis.firstNotNullOfOrNull { abi -> names.firstOrNull { it.endsWith("-$abi.apk") } }

    private fun open(url: String) = (URL(url).openConnection() as HttpURLConnection).apply {
        connectTimeout = 15_000
        readTimeout = 30_000
        if (responseCode == 404) throw IOException("aucune version publiée pour l'instant")
        if (responseCode != 200) throw IOException("GitHub répond $responseCode")
    }

    /** Dernière version publiée : son nom, et l'adresse de chacun de ses fichiers. */
    private fun latest(): Pair<String, Map<String, String>> {
        val release = JSONObject(open(LATEST).inputStream.bufferedReader().use { it.readText() })
        val assets = release.getJSONArray("assets")
        return release.getString("tag_name") to (0 until assets.length()).map { assets.getJSONObject(it) }
            .associate { it.getString("name") to it.getString("browser_download_url") }
    }

    /** Télécharge l'APK d'un autre appareil (une TV) dans le cache et rend son chemin. Bloquant. */
    fun download(ctx: Context, abis: List<String>): String {
        val (_, urls) = latest()
        val apk = pickApk(urls.keys.toList(), abis) ?: throw IOException("pas d'APK pour cette télé (${abis.joinToString()})")
        val file = File(ctx.cacheDir, "tv.apk")
        open(urls.getValue(apk)).inputStream.use { input -> file.outputStream().use { input.copyTo(it) } }
        return file.path
    }

    /**
     * Cherche une version plus récente et lance son installation. Bloquant : hors du fil principal.
     * Rend « denied » (autorisation à donner), « latest » (à jour) ou « installing » (Android prend la suite).
     */
    @Synchronized
    fun run(ctx: Context, background: Boolean = false): String {
        if (!allowed(ctx)) return "denied"
        val (tag, urls) = latest()
        val current = ctx.packageManager.getPackageInfo(ctx.packageName, 0).versionName ?: ""
        if (!isNewer(tag, current)) return "latest"
        val apk = pickApk(urls.keys.toList(), Build.SUPPORTED_ABIS.toList())
            ?: throw IOException("pas d'APK pour cet appareil")

        val installer = ctx.packageManager.packageInstaller
        installer.mySessions.forEach { runCatching { installer.abandonSession(it.sessionId) } } // essais interrompus
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(ctx.packageName)
        if (Build.VERSION.SDK_INT >= 31) {
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        val id = installer.createSession(params)
        try {
            installer.openSession(id).use { session ->
                val http = open(urls.getValue(apk))
                http.inputStream.use { input ->
                    session.openWrite("app", 0, http.contentLengthLong).use { out ->
                        input.copyTo(out)
                        session.fsync(out)
                    }
                }
                if (background && visible) throw IOException("app ouverte pendant le téléchargement")
                val done = PendingIntent.getBroadcast(
                    ctx, id, Intent(ctx, UpdateReceiver::class.java),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE, // Android y ajoute le résultat
                )
                session.commit(done.intentSender)
            }
        } catch (e: Exception) {
            runCatching { installer.abandonSession(id) }
            throw e
        }
        return "installing"
    }
}

class UpdateJob : JobService() {
    override fun onStartJob(params: JobParameters): Boolean {
        if (!Updater.allowed(this)) return false
        thread(name = "frigate-update") {
            // App à l'écran ou réseau en échec : nouvel essai plus tard.
            val retry = Updater.visible || runCatching { Updater.run(applicationContext, background = true) }
                .onFailure { Log.w("frigate", "mise à jour : $it") }.isFailure
            jobFinished(params, retry)
        }
        return true
    }

    override fun onStopJob(params: JobParameters) = true
}

/** Résultat de l'installation. En cas de succès, Android a déjà remplacé l'app (voir BootReceiver). */
class UpdateReceiver : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
        val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
        when (val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT) ?: return
                confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                if (Updater.visible) ctx.startActivity(confirm) else askLater(ctx, confirm)
            }
            PackageInstaller.STATUS_SUCCESS, PackageInstaller.STATUS_FAILURE_ABORTED -> Unit
            else -> {
                Log.w("frigate", "mise à jour refusée ($status) : $message")
                if (Updater.visible) Toast.makeText(ctx, "Mise à jour refusée par Android : $message", Toast.LENGTH_LONG).show()
            }
        }
    }

    /** Avant Android 12 : Android veut une confirmation, impossible à ouvrir depuis l'arrière-plan. */
    private fun askLater(ctx: Context, confirm: Intent) {
        Notifier.createChannels(ctx)
        val n = Notification.Builder(ctx, Notifier.CH_UPDATES)
            .setSmallIcon(R.drawable.ic_stat_vigynox)
            .setContentTitle("Nouvelle version de VIGYNOX")
            .setContentText("Touchez pour l'installer.")
            .setLocalOnly(true) // rien à faire depuis une montre
            .setAutoCancel(true)
            .setContentIntent(
                PendingIntent.getActivity(ctx, 0, confirm, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE),
            )
            .build()
        ctx.getSystemService(NotificationManager::class.java).notify("update", 0, n)
    }
}
