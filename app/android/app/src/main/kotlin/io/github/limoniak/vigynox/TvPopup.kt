package io.github.limoniak.vigynox

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Outline
import android.graphics.PixelFormat
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.StateListDrawable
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
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.view.WindowManager
import android.widget.Button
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
import kotlin.math.roundToInt
import kotlin.math.sqrt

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
    /** La télécommande agit sur la fenêtre : boutons Caméra, Revoir et Silence ; Retour ferme. */
    val remote: Boolean = false,
) {
    fun blocked(server: Long, camera: String) = when {
        !on -> "off"
        cams != null && "$server/$camera" !in cams -> "camera"
        else -> null
    }

    companion object {
        /**
         * Largeur et hauteur de l'image dans la fenêtre : la forme de l'image, donc sans bande noire (Reolink Duo, sonnette),
         * et la même surface qu'en 16/9 pour la largeur choisie [width], dans la limite de la place disponible.
         */
        fun frame(ratio: Float, width: Int, maxWidth: Int, maxHeight: Int): Pair<Int, Int> {
            val wanted = width * sqrt(ratio * 9 / 16)
            val w = minOf(wanted, maxWidth.toFloat(), maxHeight * ratio)
            return w.roundToInt() to (w / ratio).roundToInt()
        }

        /** [urgent] : les réglages propres aux alertes urgentes (`urgent`), s'il y en a, remplacent les autres. */
        fun parse(json: String?, urgent: Boolean = false): PopupPrefs {
            val d = PopupPrefs()
            val o = try { JSONObject(json ?: return d) } catch (e: org.json.JSONException) { return d }
            if (urgent) o.optJSONObject("urgent")?.let { u -> u.keys().forEach { o.put(it, u.get(it)) } }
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

    /** Échec de la dernière ouverture ; null si elle a réussi. */
    var failure: String? = null
        private set

    private fun prefs(ctx: Context, urgent: Boolean) =
        PopupPrefs.parse(ctx.getSharedPreferences(MainActivity.UI_PREFS, Context.MODE_PRIVATE).getString("popup", null), urgent)

    /** Ce qui empêche la fenêtre de s'afficher (clé lue par rules.dart) ; null : rien. */
    fun blocked(ctx: Context, server: Long, camera: String, urgent: Boolean): String? =
        if (!allowed(ctx)) "overlay" else prefs(ctx, urgent).blocked(server, camera)

    /**
     * [id] : celui de la notification. [preview] : aperçu demandé dans les réglages, quels que soient les caméras
     * choisies et l'interrupteur ; « Revoir » et « Silence » n'y font rien.
     */
    fun show(
        ctx: Context, server: Long, camera: String, title: String, body: String, link: String, thumb: Bitmap?,
        id: Int, urgent: Boolean, preview: Boolean = false,
    ) {
        if (!isTv(ctx) || !allowed(ctx)) return
        val app = ctx.applicationContext
        val prefs = prefs(app, urgent)
        if (!preview && prefs.blocked(server, camera) != null) return
        val power = app.getSystemService(PowerManager::class.java)
        if (!power.isInteractive) {
            if (!prefs.wake) return // écran éteint : personne ne la verrait
            @Suppress("DEPRECATION") // seul moyen d'allumer l'écran depuis un service
            power.newWakeLock(PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP, "vigynox:popup")
                .acquire(prefs.secs * 1000L)
        }
        main.post {
            if (current?.urgent == true && !urgent && !preview) return@post // une alerte normale ne chasse pas une urgence
            current?.close()
            val buttons = buildList {
                add("Caméra" to { open(app, "frigate://live/$server/${Uri.encode(camera)}") })
                // Alerte d'essai : aucun enregistrement à revoir.
                if (preview || Uri.parse(link).host == "review") add("Revoir" to { if (!preview) open(app, "$link?clip=1") })
                add("Silence 30 min" to { if (!preview) SnoozeReceiver.intent(app, "snooze30", server, camera, id).send() })
            }
            try {
                current = Window(app, prefs, title, body, buttons, thumb, urgent).also { it.open(server, camera) }
                failure = null
            } catch (e: Exception) {
                failure = "error:$e"
                Log.w("frigate", "fenêtre d'alerte TV : $e") // autorisation retirée entre-temps
            }
        }
    }

    private fun open(ctx: Context, link: String) = ctx.startActivity(
        Intent(Intent.ACTION_VIEW, Uri.parse(link), ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
    )

    private class Window(
        private val ctx: Context,
        private val prefs: PopupPrefs,
        title: String,
        body: String,
        buttons: List<Pair<String, () -> Unit>>,
        private val thumb: Bitmap?,
        val urgent: Boolean,
    ) {
        private val wm = ctx.getSystemService(WindowManager::class.java)
        // Pas « width » : dans un « View.apply », ce serait la largeur de la vue, soit 0.
        private val popupWidth = ctx.resources.displayMetrics.widthPixels * prefs.size / 100
        private val media = prefs.media != "none"
        private val photo = ImageView(ctx)
        // Sous l'image, jamais masquée : Android ne donne pas de surface à une TextureView invisible.
        private val video = TextureView(ctx)
        private var player: ExoPlayer? = null
        @Volatile private var closed = false
        private val timeout = Runnable(::close)
        private val row = LinearLayout(ctx).apply {
            setPadding(dp(6), dp(6), dp(6), dp(6))
            buttons.forEach { (label, run) -> addView(button(label, run)) }
        }
        private val caption = caption(title, body)
        private val picture = FrameLayout(ctx)
        private val root = object : LinearLayout(ctx) {
            override fun dispatchKeyEvent(event: KeyEvent): Boolean {
                postClose() // on s'en sert : elle ne se ferme pas entre-temps
                if (event.keyCode != KeyEvent.KEYCODE_BACK) return super.dispatchKeyEvent(event)
                if (event.action == KeyEvent.ACTION_UP) close()
                return true
            }
        }.apply {
            orientation = LinearLayout.VERTICAL
            val radius = if (prefs.size == 100) 0f else dp(20).toFloat()
            setBackgroundColor(0xFF101827.toInt())
            outlineProvider = object : ViewOutlineProvider() {
                override fun getOutline(v: View, o: Outline) = o.setRoundRect(0, 0, v.width, v.height, radius)
            }
            clipToOutline = true
            alpha = prefs.opacity / 100f
            if (media) {
                picture.addView(video)
                picture.addView(photo)
                addView(picture)
            }
            if (prefs.remote) addView(row)
        }

        private var shape = 0f

        /** Donne à la fenêtre la forme de l'image, [ratio] : largeur sur hauteur. */
        private fun shape(ratio: Float) {
            if (ratio == shape) return
            shape = ratio
            val screen = ctx.resources.displayMetrics
            // Image très large, donc basse : le texte passe dessous au lieu d'en couvrir la moitié.
            val under = ratio > 2
            val rest = (if (prefs.remote) dp(52) else 0) + (if (under && prefs.text) dp(90) else 0)
            val margin = if (prefs.size > 90) 0 else dp(56)
            val (w, h) = if (media) PopupPrefs.frame(ratio, popupWidth, screen.widthPixels - margin, screen.heightPixels - margin - rest) else popupWidth to 0
            if (media) picture.layoutParams = LinearLayout.LayoutParams(w, h)
            if (prefs.text || !media) {
                (caption.parent as? ViewGroup)?.removeView(caption)
                if (media && !under) picture.addView(caption, FrameLayout.LayoutParams(w, -2, Gravity.BOTTOM))
                else root.addView(caption, if (media) 1 else 0, LinearLayout.LayoutParams(w, -2))
            }
            // Fenêtre étroite : les boutons s'empilent.
            val stacked = w < dp(320)
            row.orientation = if (stacked) LinearLayout.VERTICAL else LinearLayout.HORIZONTAL
            for (i in 0 until row.childCount) row.getChildAt(i).layoutParams =
                if (stacked) LinearLayout.LayoutParams(-1, dp(40)) else LinearLayout.LayoutParams(-2, dp(40), 1f)
            if (prefs.remote) row.layoutParams = LinearLayout.LayoutParams(w, -2)
        }

        private fun show(image: Bitmap) {
            photo.setImageBitmap(image)
            shape(image.width.toFloat() / image.height)
        }

        /** Blanc quand la télécommande est dessus. */
        private fun button(label: String, run: () -> Unit) = Button(ctx).apply {
            text = label
            isAllCaps = false
            maxLines = 1
            stateListAnimator = null
            isFocusableInTouchMode = true
            setPadding(dp(6), 0, dp(6), 0)
            setTextSize(TypedValue.COMPLEX_UNIT_DIP, 14f)
            val focused = intArrayOf(android.R.attr.state_focused)
            setTextColor(ColorStateList(arrayOf(focused, intArrayOf()), intArrayOf(0xFF101827.toInt(), Color.WHITE)))
            background = StateListDrawable().apply {
                addState(focused, GradientDrawable().apply { setColor(Color.WHITE); cornerRadius = dp(20).toFloat() })
                addState(intArrayOf(), ColorDrawable(Color.TRANSPARENT))
            }
            setOnClickListener { close(); run() }
        }

        private fun postClose() {
            main.removeCallbacks(timeout)
            main.postDelayed(timeout, prefs.secs * 1000L)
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
            if (thumb != null) show(thumb) else shape(16f / 9)
            wm.addView(root, params)
            if (prefs.remote) row.getChildAt(0).requestFocus()
            if (prefs.sound) beep()
            postClose()
            // « Image fixe » : celle de l'alerte, choisie par la règle ; la caméra ne montre peut-être déjà plus rien.
            if (prefs.media == "live" || media && thumb == null) load(server, camera)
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
                    if (image != null) main.post { if (!closed && photo.visibility == View.VISIBLE) show(image) }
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
                    override fun onVideoSizeChanged(size: VideoSize) { if (photo.visibility != View.VISIBLE) fit(size) }
                    override fun onRenderedFirstFrame() {
                        photo.visibility = View.INVISIBLE
                        player?.let { fit(it.videoSize) }
                    }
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

        /** Une TextureView étire la vidéo à sa taille : la fenêtre en prend la forme. */
        private fun fit(size: VideoSize) {
            if (size.width == 0 || size.height == 0) return
            shape(size.width * size.pixelWidthHeightRatio / size.height)
        }

        fun close() {
            if (closed) return
            closed = true
            main.removeCallbacks(timeout)
            player?.release()
            runCatching { wm.removeView(root) }
            if (current === this) current = null
        }
    }
}
