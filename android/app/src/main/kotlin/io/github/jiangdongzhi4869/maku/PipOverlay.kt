package io.github.jiangdongzhi4869.maku

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Point
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Display
import android.view.GestureDetector
import android.view.Gravity
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageView
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Custom floating PiP window (like Reex's "自定义画中画").
 *
 * A `TYPE_APPLICATION_OVERLAY` window (requires the "display over other apps"
 * permission) with its own [SurfaceView] that the shared [MpvEngine] renders
 * into. Tapping the window toggles the controls: back-to-fullscreen at the
 * top-left, close at the top-right and a thin line progress bar at the bottom.
 * There is no system PiP scrim or menu. The window can be dragged and
 * pinch-resized.
 */
class PipOverlay(
    private val context: Context,
    private val engine: MpvEngine,
    private val listener: Listener,
) {
    interface Listener {
        fun onRequestFullscreen(overlay: PipOverlay)
        fun onRequestClose(overlay: PipOverlay)
    }

    private val appContext: Context = context.applicationContext
    private val wm: WindowManager =
        appContext.getSystemService(Context.WINDOW_SERVICE) as WindowManager
    private val displayManager: DisplayManager =
        appContext.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val density: Float = appContext.resources.displayMetrics.density

    private fun dp(v: Float): Float = v * density
    private fun dpInt(v: Float): Int = (v * density).roundToInt()

    private val root = FrameLayout(context)
    private val surfaceView = SurfaceView(context)
    private val backButton = ImageView(context)
    private val closeButton = ImageView(context)
    private val seekBar = PipSeekBar(context, density)

    private var params: WindowManager.LayoutParams? = null
    private var shown = false
    private var controlsVisible = false
    private var userMoved = false
    private var aspect = 16.0 / 9.0
    private var durationMs = 0L
    private var positionMs = 0L
    private var seeking = false
    private var overlaySurface: Surface? = null

    // Drag state.
    private var dragStartRawX = 0f
    private var dragStartRawY = 0f
    private var dragStartX = 0
    private var dragStartY = 0
    private var movedDuringGesture = false

    private val gestureDetector = GestureDetector(
        context,
        object : GestureDetector.SimpleOnGestureListener() {
            override fun onSingleTapConfirmed(e: MotionEvent): Boolean {
                if (movedDuringGesture) return false
                toggleControls()
                return true
            }
        },
    )

    private val scaleDetector = ScaleGestureDetector(
        context,
        object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
            override fun onScale(detector: ScaleGestureDetector): Boolean = scaleWindow(detector.scaleFactor)
        },
    )

    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) {}
        override fun onDisplayRemoved(displayId: Int) {}
        override fun onDisplayChanged(displayId: Int) {
            if (displayId == Display.DEFAULT_DISPLAY) {
                mainHandler.post { layoutWindow() }
            }
        }
    }

    private val holderCallback = object : SurfaceHolder.Callback {
        override fun surfaceCreated(holder: SurfaceHolder) {
            val surface = holder.surface
            val p = params
            val w = root.width.takeIf { it > 0 } ?: p?.width ?: 0
            val h = root.height.takeIf { it > 0 } ?: p?.height ?: 0
            overlaySurface = surface
            if (w > 0 && h > 0) {
                engine.attachSurface(surface, w, h)
            } else {
                engine.attachSurface(surface)
            }
            Log.i("maku", "PipOverlay surfaceCreated ${w}x$h")
        }

        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
            if (width > 0 && height > 0) engine.setSurfaceSize(width, height)
        }

        override fun surfaceDestroyed(holder: SurfaceHolder) {
            val s = overlaySurface
            overlaySurface = null
            if (s != null) engine.detachSurfaceIfCurrent(s)
        }
    }

    init {
        root.setBackgroundColor(Color.TRANSPARENT)
        root.keepScreenOn = true

        root.addView(surfaceView, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
        ))
        surfaceView.holder.addCallback(holderCallback)

        val btnSize = dpInt(44f)
        setupIconButton(backButton, R.drawable.ic_pip_back, "返回全屏")
        backButton.setOnClickListener { listener.onRequestFullscreen(this) }
        root.addView(backButton, FrameLayout.LayoutParams(btnSize, btnSize, Gravity.TOP or Gravity.START).apply {
            leftMargin = dpInt(2f)
            topMargin = dpInt(2f)
        })

        setupIconButton(closeButton, R.drawable.ic_pip_close, "关闭")
        closeButton.setOnClickListener { listener.onRequestClose(this) }
        root.addView(closeButton, FrameLayout.LayoutParams(btnSize, btnSize, Gravity.TOP or Gravity.END).apply {
            rightMargin = dpInt(2f)
            topMargin = dpInt(2f)
        })

        seekBar.onSeekStart = { seeking = true }
        seekBar.onSeekEnd = { ms ->
            seeking = false
            positionMs = ms
            engine.seek(ms / 1000.0)
        }
        root.addView(seekBar, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            dpInt(34f),
            Gravity.BOTTOM,
        ).apply {
            leftMargin = dpInt(6f)
            rightMargin = dpInt(6f)
            bottomMargin = 0
        })

        // Tapping the video toggles the controls; dragging moves the window;
        // pinching resizes it. Children (buttons / seek bar) consume their
        // own touches first.
        root.setOnTouchListener { _, event ->
            scaleDetector.onTouchEvent(event)
            gestureDetector.onTouchEvent(event)
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    val p = params
                    if (p != null) {
                        dragStartRawX = event.rawX
                        dragStartRawY = event.rawY
                        dragStartX = p.x
                        dragStartY = p.y
                        movedDuringGesture = false
                    }
                }
                MotionEvent.ACTION_MOVE -> {
                    val p = params
                    if (p != null && !scaleDetector.isInProgress) {
                        val dx = event.rawX - dragStartRawX
                        val dy = event.rawY - dragStartRawY
                        val slop = dp(8f)
                        if (!movedDuringGesture && (kotlin.math.abs(dx) > slop || kotlin.math.abs(dy) > slop)) {
                            movedDuringGesture = true
                        }
                        if (movedDuringGesture) {
                            val disp = displaySize()
                            val nx = (dragStartX + dx).roundToInt()
                                .coerceIn(0, max(0, disp.x - p.width))
                            val ny = (dragStartY + dy).roundToInt()
                                .coerceIn(0, max(0, disp.y - p.height))
                            if (nx != p.x || ny != p.y) {
                                p.x = nx
                                p.y = ny
                                userMoved = true
                                runCatching { wm.updateViewLayout(root, p) }
                            }
                        }
                    }
                }
            }
            true
        }

        updateControlsVisibility()
    }

    private fun setupIconButton(button: ImageView, resId: Int, description: String) {
        button.setImageResource(resId)
        button.scaleType = ImageView.ScaleType.FIT_CENTER
        button.setColorFilter(Color.WHITE)
        val pad = dpInt(10f)
        button.setPadding(pad, pad, pad, pad)
        button.contentDescription = description
        button.setOnTouchListener { v, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> v.alpha = 0.55f
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> v.alpha = 1f
            }
            false
        }
    }

    private fun displaySize(): Point {
        val p = Point()
        val display = displayManager.getDisplay(Display.DEFAULT_DISPLAY)
        if (display != null) {
            @Suppress("DEPRECATION")
            display.getRealSize(p)
        }
        if (p.x <= 0 || p.y <= 0) {
            val dm = appContext.resources.displayMetrics
            p.x = dm.widthPixels
            p.y = dm.heightPixels
        }
        return p
    }

    private fun initialSize(disp: Point): Pair<Int, Int> {
        val shortSide = min(disp.x, disp.y).toFloat()
        val targetShort = shortSide * 0.465f
        var ow: Float
        var oh: Float
        if (disp.x >= disp.y) {
            oh = targetShort
            ow = (oh * aspect).toFloat()
        } else {
            ow = targetShort
            oh = (ow / aspect).toFloat()
        }
        val margin = dp(12f)
        val maxW = max(1f, disp.x - margin * 2)
        val maxH = max(1f, disp.y - margin * 2)
        if (ow > maxW) {
            ow = maxW
            oh = (ow / aspect).toFloat()
        }
        if (oh > maxH) {
            oh = maxH
            ow = (oh * aspect).toFloat()
        }
        return Pair(ow.roundToInt().coerceAtLeast(1), oh.roundToInt().coerceAtLeast(1))
    }

    /** Shows the floating window. Sizes/positions are in physical pixels. */
    fun show(width: Int, height: Int, startPositionMs: Long, startDurationMs: Long) {
        if (shown) return
        val w = max(1, width)
        val h = max(1, height)
        aspect = (w.toDouble() / h.toDouble()).coerceIn(0.42, 2.39)
        positionMs = max(0L, startPositionMs)
        durationMs = max(0L, startDurationMs)
        seekBar.maxMs = durationMs
        seekBar.positionMs = positionMs

        val disp = displaySize()
        val (ow, oh) = initialSize(disp)
        val margin = dpInt(12f)
        val p = WindowManager.LayoutParams(
            ow,
            oh,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT,
        )
        // Let LayoutParams x/y map directly to real display pixels (no
        // status-bar / cutout inset offset) so positioning and clamping match
        // displaySize() and touch coordinates in every rotation.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            p.fitInsetsTypes = 0
            p.layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            p.layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
        p.gravity = Gravity.TOP or Gravity.START
        p.x = (disp.x - ow - margin).coerceAtLeast(0)
        p.y = (disp.y - oh - margin).coerceAtLeast(0)
        params = p
        userMoved = false
        controlsVisible = false
        updateControlsVisibility()
        wm.addView(root, p)
        shown = true
        displayManager.registerDisplayListener(displayListener, mainHandler)
        Log.i("maku", "PipOverlay shown ${ow}x$oh at ${p.x},${p.y} aspect=$aspect")
    }

    /** Re-anchors (if the user has not dragged it) or clamps after a rotation. */
    private fun layoutWindow() {
        if (!shown) return
        val p = params ?: return
        val disp = displaySize()
        val margin = dpInt(12f)
        if (p.width > disp.x) p.width = disp.x
        if (p.height > disp.y) p.height = disp.y
        if (!userMoved) {
            p.x = (disp.x - p.width - margin).coerceAtLeast(0)
            p.y = (disp.y - p.height - margin).coerceAtLeast(0)
        } else {
            p.x = p.x.coerceIn(0, max(0, disp.x - p.width))
            p.y = p.y.coerceIn(0, max(0, disp.y - p.height))
        }
        runCatching { wm.updateViewLayout(root, p) }
    }

    private fun scaleWindow(scaleFactor: Float): Boolean {
        if (!shown) return false
        val p = params ?: return false
        val disp = displaySize()
        val maxW = disp.x.coerceAtLeast(1)
        val maxH = disp.y.coerceAtLeast(1)
        var nw = p.width * scaleFactor
        var nh = nw / aspect.toFloat()
        if (nh > maxH) {
            nh = maxH.toFloat()
            nw = nh * aspect.toFloat()
        }
        if (nw > maxW) {
            nw = maxW.toFloat()
            nh = nw / aspect.toFloat()
        }
        val minShort = dp(110f)
        val shortSide = min(nw, nh)
        if (shortSide < minShort) {
            val k = minShort / shortSide
            nw *= k
            nh *= k
            if (nw > maxW) {
                nw = maxW.toFloat()
                nh = nw / aspect.toFloat()
            }
            if (nh > maxH) {
                nh = maxH.toFloat()
                nw = nh * aspect.toFloat()
            }
        }
        val w = nw.roundToInt().coerceIn(1, maxW)
        val h = nh.roundToInt().coerceIn(1, maxH)
        if (w == p.width && h == p.height) return true
        val cx = p.x + p.width / 2f
        val cy = p.y + p.height / 2f
        p.width = w
        p.height = h
        p.x = (cx - w / 2f).roundToInt().coerceIn(0, max(0, maxW - w))
        p.y = (cy - h / 2f).roundToInt().coerceIn(0, max(0, maxH - h))
        userMoved = true
        runCatching { wm.updateViewLayout(root, p) }
        return true
    }

    private fun toggleControls() {
        controlsVisible = !controlsVisible
        updateControlsVisibility()
    }

    private fun updateControlsVisibility() {
        val v = if (controlsVisible) View.VISIBLE else View.GONE
        backButton.visibility = v
        closeButton.visibility = v
        seekBar.visibility = v
    }

    /** Called on the main thread for every mpv property change. */
    fun onMpvProperty(name: String, value: Any?) {
        if (!shown) return
        when (name) {
            "time-pos" -> {
                val sec = (value as? Number)?.toDouble() ?: return
                if (!seeking) {
                    positionMs = (sec * 1000).toLong().coerceAtLeast(0L)
                    seekBar.positionMs = positionMs
                }
            }
            "duration" -> {
                val sec = (value as? Number)?.toDouble() ?: return
                if (sec > 0) {
                    durationMs = (sec * 1000).toLong()
                    seekBar.maxMs = durationMs
                    seekBar.positionMs = positionMs
                }
            }
        }
    }

    fun dismiss() {
        if (!shown) return
        shown = false
        runCatching { displayManager.unregisterDisplayListener(displayListener) }
        runCatching { root.keepScreenOn = false }
        runCatching { wm.removeViewImmediate(root) }
        overlaySurface = null
        Log.i("maku", "PipOverlay dismissed")
    }
}

/**
 * Thin line progress bar for the PiP overlay: a 2dp rounded track with a small
 * white dot thumb (similar to the playback line under thumbnails, not thick).
 */
private class PipSeekBar(context: Context, density: Float) : View(context) {
    var maxMs: Long = 0L
        set(value) {
            field = max(0L, value)
            invalidate()
        }

    var positionMs: Long = 0L
        set(value) {
            val limit = if (maxMs > 0L) maxMs else Long.MAX_VALUE
            field = value.coerceIn(0L, limit)
            invalidate()
        }

    var onSeekStart: (() -> Unit)? = null
    var onSeekEnd: ((Long) -> Unit)? = null

    private val trackPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(90, 255, 255, 255)
        strokeWidth = 2f * density
        strokeCap = Paint.Cap.ROUND
        style = Paint.Style.STROKE
    }
    private val progressPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        strokeWidth = 2f * density
        strokeCap = Paint.Cap.ROUND
        style = Paint.Style.STROKE
    }
    private val thumbPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        style = Paint.Style.FILL
    }
    private val padH = 10f * density
    private val thumbRadius = 4.5f * density
    private var dragging = false

    private fun trackLeft(): Float = padH + thumbRadius
    private fun trackRight(): Float = width - padH - thumbRadius

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val x0 = trackLeft()
        val x1 = trackRight()
        if (x1 <= x0) return
        val cy = height / 2f
        val frac = if (maxMs > 0L) (positionMs.toFloat() / maxMs.toFloat()).coerceIn(0f, 1f) else 0f
        val px = x0 + (x1 - x0) * frac
        canvas.drawLine(x0, cy, x1, cy, trackPaint)
        if (frac > 0f) canvas.drawLine(x0, cy, px, cy, progressPaint)
        canvas.drawCircle(px, cy, thumbRadius, thumbPaint)
    }

    private fun updateFromTouch(x: Float) {
        val x0 = trackLeft()
        val x1 = trackRight()
        if (maxMs <= 0L || x1 <= x0) return
        val frac = ((x - x0) / (x1 - x0)).coerceIn(0f, 1f)
        positionMs = (frac * maxMs.toFloat()).toLong()
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                parent?.requestDisallowInterceptTouchEvent(true)
                dragging = true
                onSeekStart?.invoke()
                updateFromTouch(event.x)
                return true
            }
            MotionEvent.ACTION_MOVE -> {
                if (dragging) {
                    updateFromTouch(event.x)
                    return true
                }
            }
            MotionEvent.ACTION_UP -> {
                if (dragging) {
                    dragging = false
                    updateFromTouch(event.x)
                    onSeekEnd?.invoke(positionMs)
                    performClick()
                    return true
                }
            }
            MotionEvent.ACTION_CANCEL -> {
                if (dragging) {
                    dragging = false
                    onSeekEnd?.invoke(positionMs)
                    return true
                }
            }
        }
        return super.onTouchEvent(event)
    }

    override fun performClick(): Boolean {
        super.performClick()
        return true
    }
}
