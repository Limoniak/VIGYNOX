package io.github.limoniak.frigatemobile

import android.content.Context
import androidx.annotation.Keep
import java.io.File

/** Appels directs au core Rust, pour le service (pas de moteur Flutter). */
@Keep
object NativeCore {
    init {
        System.loadLibrary("rust_lib_frigate_mobile")
    }

    fun dbPath(ctx: Context): String = File(ctx.noBackupFilesDir, "frigate.db").path

    /** Renvoie null si tout va bien, sinon le message d'erreur. */
    external fun start(dbPath: String, dataKey: ByteArray, notifier: Notifier): String?
    external fun stop()
    external fun networkChanged()

    /** Plus d'alerte de cette caméra pendant [minutes]. Renvoie null, ou le message d'erreur. */
    external fun snooze(dbPath: String, dataKey: ByteArray, serverId: Long, camera: String, minutes: Int): String?
    external fun markReviewed(dbPath: String, dataKey: ByteArray, serverId: Long, reviewId: String): String?

    /** Données d'un widget (JSON) ; l'image est écrite dans [imagePath]. */
    external fun widget(dbPath: String, dataKey: ByteArray, serverId: Long, camera: String, since: Double, imagePath: String): String

    /** Widget « Alertes récentes » : JSON `{server_id, items}` ou `{error}` ; miniatures dans `dir/recent_<i>.webp`. */
    external fun recentAlerts(dbPath: String, dataKey: ByteArray, count: Int, dir: String): String
}
