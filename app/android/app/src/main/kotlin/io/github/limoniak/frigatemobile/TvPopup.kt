package io.github.limoniak.frigatemobile

import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.PixelFormat
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView

/**
 * Android TV : petite fenêtre d'alerte (image, titre) en haut à droite, par-dessus ce que l'on regarde,
 * pendant 8 s. Les TV n'affichent pas les notifications en bandeau. Demande « Afficher par-dessus
 * d'autres apps » ; sans cette autorisation, rien ne s'affiche (la notification reste).
 */
object TvPopup {
    private const val SHOW_MS = 8_000L
    private val main = Handler(Looper.getMainLooper())
    private var current: View? = null

    fun isTv(ctx: Context) = ctx.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)

    fun allowed(ctx: Context) = Settings.canDrawOverlays(ctx)

    fun show(ctx: Context, title: String, body: String, image: Bitmap?) {
        if (!isTv(ctx) || !allowed(ctx)) return
        val app = ctx.applicationContext
        main.post {
            val wm = app.getSystemService(WindowManager::class.java)
            dismiss(wm)
            val view = build(app, title, body, image)
            val params = WindowManager.LayoutParams(
                WindowManager.LayoutParams.WRAP_CONTENT,
                WindowManager.LayoutParams.WRAP_CONTENT,
                WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                // Ni focus ni toucher : la télécommande continue de piloter l'app regardée.
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE,
                PixelFormat.TRANSLUCENT,
            ).apply {
                gravity = Gravity.TOP or Gravity.END
                x = dp(app, 32); y = dp(app, 32)
                windowAnimations = android.R.style.Animation_Toast
            }
            try {
                wm.addView(view, params)
                current = view
                main.postDelayed({ if (current === view) dismiss(wm) }, SHOW_MS)
            } catch (e: Exception) {
                Log.w("frigate", "fenêtre d'alerte TV : $e") // autorisation retirée entre-temps
            }
        }
    }

    private fun dismiss(wm: WindowManager) {
        current?.let { runCatching { wm.removeView(it) } }
        current = null
    }

    private fun dp(ctx: Context, v: Int) =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), ctx.resources.displayMetrics).toInt()

    private fun build(ctx: Context, title: String, body: String, image: Bitmap?): View =
        LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundResource(R.drawable.widget_background)
            val pad = dp(ctx, 12)
            setPadding(pad, pad, pad, pad)
            val width = dp(ctx, 320)
            if (image != null) {
                addView(
                    ImageView(ctx).apply {
                        setImageBitmap(image)
                        scaleType = ImageView.ScaleType.CENTER_CROP
                        outlineProvider = object : android.view.ViewOutlineProvider() {
                            override fun getOutline(v: View, o: android.graphics.Outline) =
                                o.setRoundRect(0, 0, v.width, v.height, dp(ctx, 12).toFloat())
                        }
                        clipToOutline = true
                    },
                    LinearLayout.LayoutParams(width, width * 9 / 16),
                )
            }
            fun text(s: String, size: Float, color: Int) = TextView(ctx).apply {
                text = s
                textSize = size
                setTextColor(color)
                maxLines = 2
                maxWidth = width
            }
            addView(text(title, 18f, Color.WHITE).apply { setPadding(0, if (image != null) pad else 0, 0, 0) })
            if (body.isNotEmpty()) addView(text(body, 14f, 0xFFC8CDD8.toInt()))
        }
}
