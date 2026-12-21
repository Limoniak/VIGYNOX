package io.github.limoniak.frigatemobile

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Outline
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.media.AudioManager
import android.media.ToneGenerator
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.TextureView
import android.view.View
import android.view.ViewOutlineProvider
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.exoplayer.ExoPlayer
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import kotlin.concurrent.thread

/** Réglages de la fenêtre d'alerte, écrits par l'app (préférence `popup`, voir tv_popup.dart). */
data class PopupPrefs(
    val on: Boolean = true,
    /** `<serveur>/<caméra>` ; null : toutes. */
    val cams: Set<String>? = null,
    /** Largeur, en % de l'écran. */
    val size: Int = 35,
    /** Ligne (t, c, b) puis colonne (l, c, r). */
    val pos: String = "tr",
    val secs: Int = 12,
    /** `live`, `photo` ou `none`. */
    val media: String = "live",
    val text: Boolean = true,
    val sound: Boolean = false,
    val opacity: Int = 100,
    /** Allume l'écran s'il est éteint. */
    val wake: Boolean = false,
    /** La télécommande agit sur la fenêtre : OK ouvre la caméra, Retour ferme. */
    val remote: Boolean = false,
) {
    fun accepts(server: Long, camera: String) = on && (cams == null || "$server/$camera" in cams)

    companion object {
        fun parse(json: String?): PopupPrefs {
            val d = PopupPrefs()
            val o = try { JSONObject(json ?: return d) } catch (e: org.json.JSONException) { return d }
            return PopupPrefs(
                on = o.optBoolean("on", d.on),
                cams = o.optJSONArray("cams")?.let { a -> (0 until a.length()).map(a::getString).toSet() },
                size = o.optInt("size", d.size).coerceIn(15, 100),
                pos = o.optString("pos", d.pos).takeIf { Regex("[tcb][lcr]").matches(it) } ?: d.pos,
                secs = o.optInt("secs", d.secs).coerceIn(3, 120),
                media = o.optString("media", d.media),
                text = o.optBoolean("text", d.text),
                sound = o.optBoolean("sound", d.sound),
                opacity = o.optInt("opacity", d.opacity).coerceIn(20, 100),
                wake = o.optBoolean("wake", d.wake),
                remote = o.optBoolean("remote", d.remote),
            )
        }
    }
}

/**
 * Android TV : fenêtre d'alerte (direct ou image, titre) par-dessus ce que l'on regarde. Les TV n'affichent pas les
 * notifications en bandeau. Demande « Afficher par-dessus d'autres apps » ; sans cette autorisation, rien ne s'affiche.
 */
object TvPopup {
    /** Rythme des images en attendant la vidéo, ou si elle est illisible. */
    private const val PHOTO_MS = 1_000L
    private val main = Handler(Looper.getMainLooper())
    private var current: Window? = null

    fun isTv(ctx: Context) = ctx.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)

    fun allowed(ctx: Context) = Settings.canDrawOverlays(ctx)

    /** [preview] : aperçu demandé dans les réglages, quels que soient les caméras choisies et l'interrupteur. */
    fun show(ctx: Context, server: Long, camera: String, title: String, body: String, link: String, thumb: Bitmap?, preview: Boolean = false) {
        if (!isTv(ctx) || !allowed(ctx)) return
        val app = ctx.applicationContext
        val prefs = PopupPrefs.parse(app.getSharedPreferences(MainActivity.UI_PREFS, Context.MODE_PRIVATE).getString("popup", null))
        if (!preview && !prefs.accepts(server, camera)) return
        val power = app.getSystemService(PowerManager::class.java)
        if (!power.isInteractive) {
            if (!prefs.wake) return // écran éteint : personne ne la verrait
            @Suppress("DEPRECATION") // seul moyen d'allumer l'écran depuis un service
            power.newWakeLock(PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP, "vigynox:popup")
                .acquire(prefs.secs * 1000L)
        }
        main.post {
            current?.close()
            try {
                current = Window(app, prefs, title, body, link, thumb).also { it.open(server, camera) }
            } catch (e: Exception) {
                Log.w("frigate", "fenêtre d'alerte TV : $e") // autorisation retirée entre-temps
            }
        }
    }

    private class Window(
        private val ctx: Context,
        private val prefs: PopupPrefs,
        title: String,
        body: String,
        private val link: String,
        thumb: Bitmap?,
    ) {
        private val wm = ctx.getSystemService(WindowManager::class.java)
        // Pas « width » : dans un « View.apply », ce serait la largeur de la vue, soit 0.
        private val popupWidth = ctx.resources.displayMetrics.widthPixels * prefs.size / 100
        private val media = prefs.media != "none"
        private val photo = ImageView(ctx).apply { setImageBitmap(thumb) }
        // Sous l'image, jamais masquée : Android ne donne pas de surface à une TextureView invisible.
        private val video = TextureView(ctx)
        private var player: ExoPlayer? = null
        @Volatile private var closed = false
        private val root = FrameLayout(ctx).apply {
            val radius = if (prefs.size == 100) 0f else dp(20).toFloat()
            setBackgroundColor(0xFF101827.toInt())
            outlineProvider = object : ViewOutlineProvider() {
                override fun getOutline(v: View, o: Outline) = o.setRoundRect(0, 0, v.width, v.height, radius)
            }
            clipToOutline = true
            alpha = prefs.opacity / 100f
            if (media) {
                val fill = FrameLayout.LayoutParams(popupWidth, popupWidth * 9 / 16)
                addView(video, fill)
                addView(photo, fill)
            }
            if (prefs.text || !media) addView(caption(title, body), FrameLayout.LayoutParams(popupWidth, -2, Gravity.BOTTOM))
        }

        private fun dp(v: Int) =
            TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), ctx.resources.displayMetrics).toInt()

        /** Titre et détail en bas de l'image, sur un dégradé ; taille de texte liée à celle de la fenêtre. */
        private fun caption(title: String, body: String) = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            val pad = dp(14)
            setPadding(pad, if (media) pad * 2 else pad, pad, pad)
            if (media) background = GradientDrawable(GradientDrawable.Orientation.BOTTOM_TOP, intArrayOf(0xE6101827.toInt(), 0))
            fun text(s: String, share: Float, min: Int, color: Int) = TextView(ctx).apply {
                text = s
                setTextSize(TypedValue.COMPLEX_UNIT_PX, maxOf(popupWidth * share, dp(min).toFloat()))
                setTextColor(color)
                maxLines = 2
                ellipsize = android.text.TextUtils.TruncateAt.END
            }
            addView(text(title, 0.045f, 15, Color.WHITE).apply { typeface = android.graphics.Typeface.DEFAULT_BOLD })
            if (body.isNotEmpty()) addView(text(body, 0.034f, 12, 0xFFD5DAE4.toInt()))
        }

        fun open(server: Long, camera: String) {
            // Sans l'option « télécommande », ni focus ni toucher : elle continue de piloter l'app regardée.
            val flags = if (prefs.remote) 0 else
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
            val params = WindowManager.LayoutParams(
                WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT,
                WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                flags or WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED, PixelFormat.TRANSLUCENT,
            ).apply {
                gravity = when (prefs.pos[0]) { 't' -> Gravity.TOP; 'b' -> Gravity.BOTTOM; else -> Gravity.CENTER_VERTICAL } or
                    when (prefs.pos[1]) { 'l' -> Gravity.LEFT; 'r' -> Gravity.RIGHT; else -> Gravity.CENTER_HORIZONTAL }
                // Marge : beaucoup de TV rognent les bords de l'image.
                val margin = if (prefs.size > 90) 0 else dp(28)
                x = if (prefs.pos[1] == 'c') 0 else margin
                y = if (prefs.pos[0] == 'c') 0 else margin
                windowAnimations = android.R.style.Animation_Toast
            }
            if (prefs.remote) {
                root.isFocusableInTouchMode = true
                root.setOnKeyListener { _, code, event -> key(code, event) }
            }
            wm.addView(root, params)
            if (prefs.remote) root.requestFocus()
            if (prefs.sound) beep()
            main.postDelayed(::close, prefs.secs * 1000L)
            if (media) load(server, camera)
        }

        private fun key(code: Int, event: KeyEvent): Boolean {
            val ok = code == KeyEvent.KEYCODE_DPAD_CENTER || code == KeyEvent.KEYCODE_ENTER
            if (!ok && code != KeyEvent.KEYCODE_BACK) return false
            if (event.action == KeyEvent.ACTION_UP) {
                if (ok) ctx.startActivity(
                    Intent(Intent.ACTION_VIEW, Uri.parse(link), ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
                close()
            }
            return true
        }

        private fun beep() = try {
            val tone = ToneGenerator(AudioManager.STREAM_MUSIC, 80)
            tone.startTone(ToneGenerator.TONE_PROP_BEEP2, 400)
            main.postDelayed(tone::release, 1_000)
        } catch (e: RuntimeException) {
            Log.w("frigate", "son de la fenêtre : $e") // sortie audio occupée
        }

        /** Image actuelle d'abord, puis le direct dès sa première image. */
        private fun load(server: Long, camera: String) = thread(name = "frigate-popup") {
            val urls = NativeCore.popupMedia(server, camera)?.let(::JSONObject) ?: return@thread
            val live = urls.getString("live")
            if (prefs.media == "live" && live.isNotEmpty()) main.post { play(live) }
            do {
                if (photo.visibility == View.VISIBLE) {
                    val image = runCatching { fetch(urls.getString("image")) }.getOrNull()
                    if (image != null) main.post { if (!closed) photo.setImageBitmap(image) }
                }
                Thread.sleep(PHOTO_MS)
            } while (prefs.media == "live" && !closed)
        }

        private fun fetch(url: String): Bitmap? {
            val http = URL(url).openConnection() as HttpURLConnection
            http.connectTimeout = 4_000
            http.readTimeout = 4_000
            return try { http.inputStream.use(BitmapFactory::decodeStream) } finally { http.disconnect() }
        }

        @SuppressLint("UnsafeOptInUsageError")
        private fun play(url: String) {
            if (closed) return
            player = ExoPlayer.Builder(ctx).build().apply {
                // Aucune piste son : même muette, elle couperait le son du film sur certaines télés.
                trackSelectionParameters = trackSelectionParameters.buildUpon().setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, true).build()
                setVideoTextureView(video)
                addListener(object : Player.Listener {
                    override fun onVideoSizeChanged(size: VideoSize) = fit(size)
                    override fun onRenderedFirstFrame() { photo.visibility = View.INVISIBLE }
                    override fun onPlayerError(error: PlaybackException) {
                        Log.w("frigate", "direct de la fenêtre : ${error.errorCodeName}")
                        photo.visibility = View.VISIBLE // les images prennent la suite
                    }
                })
                setMediaItem(MediaItem.fromUri(url))
                playWhenReady = true
                prepare()
            }
        }

        /** Vidéo entière, sans déformation : une TextureView l'étirerait. */
        private fun fit(size: VideoSize) {
            if (size.width == 0 || size.height == 0) return
            val ratio = size.width * size.pixelWidthHeightRatio / size.height * 9 / 16
            val m = Matrix()
            m.setScale(minOf(1f, ratio), minOf(1f, 1 / ratio), video.width / 2f, video.height / 2f)
            video.setTransform(m)
        }

        fun close() {
            if (closed) return
            closed = true
            player?.release()
            runCatching { wm.removeView(root) }
            if (current === this) current = null
        }
    }
}
