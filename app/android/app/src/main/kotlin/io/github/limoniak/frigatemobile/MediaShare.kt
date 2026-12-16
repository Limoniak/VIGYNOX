package io.github.limoniak.frigatemobile

import android.app.Activity
import android.content.ContentValues
import android.content.Intent
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.core.content.FileProvider
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

/**
 * Capture ou vidéo Frigate vers le téléphone : téléchargée depuis le proxy local du core
 * (127.0.0.1, déjà authentifié), puis partagée ou enregistrée dans la galerie.
 */
object MediaShare {
    /** Bloquant : à appeler hors du thread principal. Rend le fichier téléchargé. */
    fun download(activity: Activity, url: String, name: String): File {
        // Seul le proxy local est accepté : jamais une adresse venue d'ailleurs.
        require(url.startsWith("http://127.0.0.1:")) { "adresse refusée" }
        val safe = name.replace(Regex("[^A-Za-z0-9._-]"), "_").take(100).ifEmpty { "frigate" }
        val dir = File(activity.cacheDir, "share")
        dir.deleteRecursively() // un seul partage à la fois : on ne garde pas les précédents
        dir.mkdirs()
        val file = File(dir, safe)
        val conn = URL(url).openConnection() as HttpURLConnection
        try {
            conn.connectTimeout = 10_000
            conn.readTimeout = 60_000
            if (conn.responseCode != 200) throw java.io.IOException("Frigate a répondu ${conn.responseCode}")
            conn.inputStream.use { input -> file.outputStream().use { input.copyTo(it) } }
        } finally {
            conn.disconnect()
        }
        return file
    }

    fun share(activity: Activity, file: File, mime: String) {
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.share", file)
        val send = Intent(Intent.ACTION_SEND)
            .setType(mime)
            .putExtra(Intent.EXTRA_STREAM, uri)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        activity.startActivity(Intent.createChooser(send, null))
    }

    /** Galerie (dossier Frigate des Images ou des Vidéos). Android 10+ : sans permission. */
    fun saveToGallery(activity: Activity, file: File, mime: String): Boolean {
        if (Build.VERSION.SDK_INT < 29) return false
        val video = mime.startsWith("video/")
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, file.name)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
            put(
                MediaStore.MediaColumns.RELATIVE_PATH,
                (if (video) Environment.DIRECTORY_MOVIES else Environment.DIRECTORY_PICTURES) + "/Frigate",
            )
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val collection = if (video) {
            MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        } else {
            MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        }
        val resolver = activity.contentResolver
        val uri = resolver.insert(collection, values) ?: return false
        try {
            resolver.openOutputStream(uri)?.use { out -> file.inputStream().use { it.copyTo(out) } }
                ?: throw java.io.IOException("galerie inaccessible")
            resolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
        } catch (e: Exception) {
            resolver.delete(uri, null, null) // pas de fichier à moitié écrit dans la galerie
            throw e
        } finally {
            file.delete()
        }
        return true
    }
}
