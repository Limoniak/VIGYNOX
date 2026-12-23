package io.github.limoniak.vigynox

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

    /** Téléphone en veille : lectures espacées (voir [PollReceiver]) au lieu de la connexion permanente. */
    external fun setPolling(on: Boolean)

    /** Une lecture. Bloquant, 55 s au plus. */
    external fun poll()

    /** Réveil par Google (voir [PushReceiver]). JSON `[[serveur, clé], …]` des Frigate prêts à notifier. Bloquant. */
    external fun pushKeys(): String
    external fun pushForget(): String

    /** Jeton donné par Google, transmis à Frigate. Bloquant. */
    external fun pushRegistered(serverId: Long, token: String)
    external fun pushFailed(serverId: Long, reason: String)
    external fun pushReceived(serverId: Long, key: String)

    /** Tous les serveurs réveillent bien ce téléphone. */
    external fun pushReady(): Boolean

    /** Bouton d'une notification (voir SnoozeReceiver). Renvoie null, ou le message d'erreur. */
    external fun alertAction(dbPath: String, dataKey: ByteArray, serverId: Long, action: String, target: String): String?

    /** Fenêtre d'alerte TV : JSON `{image, live}` d'URL locales, ou null. Bloquant. */
    external fun popupMedia(serverId: Long, camera: String): String?

    /** Données d'un widget (JSON) ; l'image est écrite dans [imagePath]. */
    external fun widget(dbPath: String, dataKey: ByteArray, serverId: Long, camera: String, since: Double, imagePath: String): String

    /** Widget « Alertes récentes » : JSON `{server_id, items}` ou `{error}` ; miniatures dans `dir/recent_<i>.webp`. */
    external fun recentAlerts(dbPath: String, dataKey: ByteArray, count: Int, dir: String): String
}
