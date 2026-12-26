package io.github.jiangdongzhi4869.maku

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Surface
import android.view.SurfaceView
import dev.jdtech.mpv.MPVLib
import dev.jdtech.mpv.MpvNode
import dev.jdtech.mpv.commandNode
import dev.jdtech.mpv.getPropertyNode
import java.io.File

/**
 * Thin wrapper around libmpv's [MPVLib] for the Flutter side.
 *
 * Callbacks are delivered on mpv's event thread; the caller (MainActivity)
 * is responsible for hopping to the main thread before talking to Flutter.
 */
class MpvEngine(private val context: Context) {
    private var mpv: MPVLib? = null
    private var surface: Surface? = null
    private var surfaceWidth: Int = 0
    private var surfaceHeight: Int = 0
    private var pendingPath: String? = null
    private var pendingUserAgent: String = ""
    private var pendingReferrer: String = ""
    private var defaultUserAgent: String? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var redrawRunnable: Runnable? = null

    // Audio focus + becoming-noisy handling: pause when another app takes
    // audio focus or headphones are unplugged, and resume only after a
    // transient loss that we caused the pause for.
    private val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
    @Volatile
    private var hasAudioFocus = false
    @Volatile
    private var resumeOnFocusGain = false
    private val audioFocusRequest: AudioFocusRequest by lazy {
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                    .build()
            )
            .setOnAudioFocusChangeListener { change ->
                mainHandler.post { handleAudioFocusChange(change) }
            }
            .build()
    }
    private var noisyReceiverRegistered = false
    private val becomingNoisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(c: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY && !paused) {
                paused = true
                resumeOnFocusGain = false
                mpv?.setPropertyBoolean("pause", true)
            }
        }
    }

    /** Last pause state reported by mpv / set from the app. */
    @Volatile
    private var paused = false

    /** The SurfaceView currently showing the video (used for screenshots via PixelCopy). */
    @Volatile
    var surfaceView: SurfaceView? = null

    var onProperty: ((String, Any?) -> Unit)? = null
    var onFileLoaded: (() -> Unit)? = null
    var onEndFile: ((Int, Int) -> Unit)? = null

    fun ensureInit() {
        if (mpv != null) return
        val lib = MPVLib.create(context) ?: throw IllegalStateException("MPVLib.create() returned null")
        try {
            lib.setOptionString("vo", "gpu")
            lib.setOptionString("gpu-context", "android")
            lib.setOptionString("hwdec", "mediacodec")
            lib.setOptionString("keep-open", "yes")
            lib.setOptionString("force-window", "yes")
            lib.setOptionString("osc", "no")
            lib.setOptionString("terminal", "no")
            lib.setOptionString("ytdl", "no")
            // libcurl in this build uses mbedTLS, which does not pick up Android's
            // system trust store, so HTTPS downloads fail certificate verification.
            // Hand mpv a PEM bundle built from the system CA certificates instead.
            try {
                val ca = prepareCaBundle()
                if (ca != null) {
                    lib.setOptionString("tls-ca-file", ca.absolutePath)
                } else {
                    // Fail closed: never disable certificate verification silently.
                    MakuLog.warn("engine", "CA bundle unavailable; keeping TLS verification enabled")
                }
            } catch (e: Exception) {
                MakuLog.warn("engine", "CA bundle setup failed; keeping TLS verification enabled: $e")
            }
            // Bundled MiSans fonts (MiSans Font Intellectual Property License Agreement, Xiaomi).
            runCatching {
                lib.setOptionString("sub-fonts-dir", prepareSubtitleFonts().absolutePath)
            }
            lib.init()
            // Forward mpv warnings/errors to logcat (tag "maku-mpv") for diagnostics.
            lib.requestLogMessages("warn")
            lib.addLogObserver(object : MPVLib.LogObserver {
                override fun logMessage(prefix: String, level: Int, text: String) {
                    Log.i("maku-mpv", "$prefix: ${redactLogCredentials(text)}")
                    // MPVLib level constants: fatal=10, error=20, warn=30,
                    // info=40 (info and below are not requested). Only
                    // warnings / errors reach MakuLog.
                    if (level <= MPVLib.MpvLogLevel.MPV_LOG_LEVEL_WARN) {
                        MakuLog.record(
                            if (level <= MPVLib.MpvLogLevel.MPV_LOG_LEVEL_ERROR) 'E' else 'W',
                            "mpv",
                            "$prefix: $text",
                        )
                    }
                }
            })
            lib.addObserver(object : MPVLib.EventObserver {
                override fun event(eventId: Int) {
                    if (eventId == MPVLib.MpvEvent.MPV_EVENT_FILE_LOADED) onFileLoaded?.invoke()
                }

                override fun eventEndFile(reason: Int, error: Int) {
                    onEndFile?.invoke(reason, error)
                }

                override fun eventProperty(property: String, value: Double) {
                    onProperty?.invoke(property, value)
                }

                override fun eventProperty(property: String, value: Boolean) {
                    if (property == "pause") paused = value
                    onProperty?.invoke(property, value)
                }

                override fun eventProperty(property: String, value: String) {
                    onProperty?.invoke(property, value)
                }

                override fun eventProperty(property: String, value: Long) {
                    onProperty?.invoke(property, value)
                }

                override fun eventProperty(property: String) {
                    onProperty?.invoke(property, null)
                }
            })
            lib.observeProperty("time-pos", MPVLib.MpvFormat.MPV_FORMAT_DOUBLE)
            lib.observeProperty("duration", MPVLib.MpvFormat.MPV_FORMAT_DOUBLE)
            lib.observeProperty("pause", MPVLib.MpvFormat.MPV_FORMAT_FLAG)
            lib.observeProperty("eof-reached", MPVLib.MpvFormat.MPV_FORMAT_FLAG)
            lib.observeProperty("speed", MPVLib.MpvFormat.MPV_FORMAT_DOUBLE)
            lib.observeProperty("volume", MPVLib.MpvFormat.MPV_FORMAT_DOUBLE)
            lib.observeProperty("media-title", MPVLib.MpvFormat.MPV_FORMAT_STRING)
            lib.observeProperty("track-list", MPVLib.MpvFormat.MPV_FORMAT_NONE)

            registerBecomingNoisy()
            mpv = lib
            surface?.let {
                lib.attachSurface(it)
                applySurfaceSize(lib)
            }
            if (surface != null) pendingPath?.let { startLoad(it) }
        } catch (t: Throwable) {
            if (mpv === lib) mpv = null
            runCatching { lib.destroy() }
            throw t
        }
    }

    /**
     * Builds a single PEM CA bundle from Android's system trust store
     * (`/apex/com.android.conscrypt/cacerts` on Android 14+, falling back to
     * `/system/etc/security/cacerts`). Returns null when no certificates could
     * be read.
     */
    private fun prepareCaBundle(): File? {
        val out = File(context.filesDir, "cacerts.pem")
        val dirs = listOf(
            File("/apex/com.android.conscrypt/cacerts"),
            File("/system/etc/security/cacerts"),
        )
        for (dir in dirs) {
            val files = dir.listFiles() ?: continue
            if (files.isEmpty()) continue
            val newest = files.maxOfOrNull { it.lastModified() } ?: 0L
            if (out.exists() && out.length() > 1024 && out.lastModified() >= newest) return out
            val sb = StringBuilder()
            var count = 0
            for (f in files) {
                try {
                    val text = f.readText()
                    if (text.contains("BEGIN CERTIFICATE")) {
                        sb.append(text.trimEnd()).append('\n')
                        count++
                    }
                } catch (_: Exception) {
                }
            }
            if (count == 0) continue
            out.writeText(sb.toString())
            out.setLastModified(System.currentTimeMillis())
            return out
        }
        return null
    }

    /**
     * Copies the bundled MiSans font files from Flutter assets into
     * app-private storage so mpv can load them via sub-fonts-dir.
     */
    private fun prepareSubtitleFonts(): File {
        val dir = File(context.filesDir, "fonts").apply { mkdirs() }
        for (name in listOf("MiSans-Regular.ttf", "MiSans-Bold.ttf")) {
            val out = File(dir, name)
            if (out.exists() && out.length() > 0) continue
            context.assets.open("flutter_assets/assets/fonts/$name").use { input ->
                out.outputStream().use { output -> input.copyTo(output) }
            }
        }
        return dir
    }

    fun attachSurface(s: Surface) {
        surface = s
        val lib = mpv ?: return
        lib.attachSurface(s)
        applySurfaceSize(lib)
        val pending = pendingPath
        if (pending != null) {
            startLoad(pending)
        } else {
            // The surface was replaced while a file is already loaded: keep
            // playing where we are instead of reloading the file. Re-selecting
            // the video track makes mpv rebuild its video output on the new
            // surface.
            lib.setPropertyString("vid", "no")
            lib.setPropertyString("vid", "auto")
            if (paused) schedulePausedRedraw()
        }
    }

    private fun applySurfaceSize(lib: MPVLib) {
        if (surfaceWidth > 0 && surfaceHeight > 0) {
            lib.setPropertyString("android-surface-size", "${surfaceWidth}x${surfaceHeight}")
        }
    }

    fun detachSurface() {
        surface = null
        val lib = mpv ?: return
        try {
            lib.detachSurface()
        } catch (_: Exception) {
        }
    }

    /** Hides/shows mpv's own subtitle rendering (independent subtitle layer active). */
    fun setSubtitleVisibility(visible: Boolean) {
        mpv?.setPropertyString("sub-visibility", if (visible) "yes" else "no")
    }

    fun load(path: String, userAgent: String = "", referrer: String = "") {
        pendingPath = path
        pendingUserAgent = userAgent
        pendingReferrer = referrer
        if (surface != null) startLoad(path)
    }

    /**
     * Applies per-file HTTP options (User-Agent / Referer) requested by an
     * IPTV playlist entry, falling back to mpv's defaults when absent.
     */
    private fun applyHttpOptions(lib: MPVLib, userAgent: String, referrer: String) {
        try {
            if (defaultUserAgent == null) {
                defaultUserAgent = lib.getPropertyString("options/user-agent")
            }
            val ua = userAgent.ifEmpty { defaultUserAgent ?: "" }
            if (ua.isNotEmpty()) lib.setPropertyString("options/user-agent", ua)
            lib.setPropertyString("options/referrer", referrer)
        } catch (e: Exception) {
            Log.i("maku-mpv", "applyHttpOptions failed: $e")
        }
    }

    private fun startLoad(path: String) {
        val lib = mpv ?: return
        // The load is now handed to mpv: re-attaching a recreated SurfaceView
        // (e.g. returning from the subtitle file picker) must not reload the
        // current file from the start.
        pendingPath = null
        applyHttpOptions(lib, pendingUserAgent, pendingReferrer)
        ensureAudioFocus()
        lib.command(arrayOf("loadfile", path))
        paused = false
        lib.setPropertyBoolean("pause", false)
    }

    fun setPause(pause: Boolean) {
        paused = pause
        if (pause) {
            releaseAudioFocus()
        } else {
            ensureAudioFocus()
        }
        mpv?.setPropertyBoolean("pause", pause)
    }

    fun seek(positionSec: Double) {
        mpv?.command(arrayOf("seek", positionSec.toString(), "absolute"))
    }

    fun command(args: List<String>) {
        val lib = mpv ?: return
        val rc = lib.commandWithResult(args.toTypedArray())
        Log.i("maku", "command $args -> $rc")
    }

    fun setProperty(name: String, value: String) {
        mpv?.setPropertyString(name, value)
    }

    /** Tells mpv the current surface size (pixels); required for correct scaling and OSD/subtitle layout. */
    fun setSurfaceSize(width: Int, height: Int) {
        if (width > 0 && height > 0) {
            surfaceWidth = width
            surfaceHeight = height
            val lib = mpv ?: return
            applySurfaceSize(lib)
            // While playing mpv keeps painting new frames, but when paused the
            // resized surface would show a stale, torn frame after a rotation
            // (portrait <-> landscape). Force a redraw of the paused frame once
            // the new surface size has been applied.
            if (paused) schedulePausedRedraw()
        }
    }

    /**
     * Captures the current frame (video + subtitles) through mpv's raw
     * screenshot command and converts it to an ARGB Bitmap. This libmpv build
     * has no image encoders, so `screenshot-to-file` cannot be used.
     */
    fun captureRawScreenshot(mode: String = "subtitles"): android.graphics.Bitmap? {
        val lib = mpv ?: return null
        var bmp: android.graphics.Bitmap? = null
        return try {
            val node = lib.commandNode(MpvNode.command("screenshot-raw", mode))
            val map = node.map ?: return null
            val w = map["w"]?.long?.toInt() ?: 0
            val h = map["h"]?.long?.toInt() ?: 0
            val stride = map["stride"]?.long?.toInt() ?: 0
            val format = map["format"]?.string ?: ""
            val pixels = map["data"]?.bytes ?: map["pixels"]?.bytes
            Log.i("maku", "screenshot-raw ${w}x$h stride=$stride fmt=$format bytes=${pixels?.size}")
            if (w <= 0 || h <= 0 || stride <= 0 || pixels == null) return null
            val bpp = if (format == "bgr0" || format == "rgb0" || format == "rgba" || format == "bgra" || format == "argb") 4 else 0
            if (bpp == 0 || stride < w * 4) return null
            // Reject truncated data instead of reading past the end of the buffer.
            val minBytes = (h - 1).toLong() * stride + w.toLong() * 4
            if (pixels.size.toLong() < minBytes) {
                Log.w("maku", "screenshot-raw buffer too small: ${pixels.size} < $minBytes")
                return null
            }
            // Only one row of Ints is used (not a full-frame IntArray); the
            // source pixel ByteArray and this ARGB Bitmap are the two live
            // full-frame buffers while converting.
            val b = android.graphics.Bitmap.createBitmap(
                w, h, android.graphics.Bitmap.Config.ARGB_8888,
            )
            bmp = b
            val row = IntArray(w)
            for (y in 0 until h) {
                val base = y * stride
                for (x in 0 until w) {
                    val i = base + x * 4
                    val c0 = pixels[i].toInt() and 0xFF
                    val c1 = pixels[i + 1].toInt() and 0xFF
                    val c2 = pixels[i + 2].toInt() and 0xFF
                    val c3 = pixels[i + 3].toInt() and 0xFF
                    row[x] = when (format) {
                        "bgr0" -> (0xFF shl 24) or (c2 shl 16) or (c1 shl 8) or c0
                        "rgb0" -> (0xFF shl 24) or (c0 shl 16) or (c1 shl 8) or c2
                        "rgba" -> (c3 shl 24) or (c0 shl 16) or (c1 shl 8) or c2
                        "bgra" -> (c3 shl 24) or (c2 shl 16) or (c1 shl 8) or c0
                        "argb" -> (c0 shl 24) or (c1 shl 16) or (c2 shl 8) or c3
                        else -> 0xFF000000.toInt()
                    }
                }
                b.setPixels(row, 0, w, 0, y, w, 1)
            }
            bmp = null // ownership passed to the caller
            b
        } catch (e: OutOfMemoryError) {
            bmp?.let { runCatching { it.recycle() } }
            Log.w("maku", "captureRawScreenshot out of memory")
            null
        } catch (e: Exception) {
            bmp?.let { runCatching { it.recycle() } }
            Log.i("maku", "captureRawScreenshot failed: $e")
            null
        }
    }

    private fun schedulePausedRedraw() {
        redrawRunnable?.let { mainHandler.removeCallbacks(it) }
        val task = Runnable {
            redrawRunnable = null
            val lib = mpv ?: return@Runnable
            if (!paused) return@Runnable
            // An exact seek to the current position re-renders the paused frame
            // without changing position or playback state.
            lib.command(arrayOf("seek", "0", "relative+exact"))
        }
        redrawRunnable = task
        mainHandler.postDelayed(task, 120)
    }

    /** Current track list (audio / video / sub) as plain maps for Flutter. */
    fun getTracks(): List<Map<String, Any?>> {
        val lib = mpv ?: return emptyList()
        val list = lib.getPropertyNode("track-list").list ?: return emptyList()
        return list.map { t ->
            mapOf(
                "id" to (t["id"]?.long ?: -1L),
                "type" to (t["type"]?.string ?: ""),
                "title" to t["title"]?.string,
                "lang" to t["lang"]?.string,
                "codec" to t["codec"]?.string,
                "selected" to (t["selected"]?.boolean ?: false),
                "external" to (t["external"]?.boolean ?: false),
                "externalFilename" to t["external-filename"]?.string,
                "default" to (t["default"]?.boolean ?: false),
                "forced" to (t["forced"]?.boolean ?: false),
            )
        }
    }

    /**
     * Writes the left-right mirror hook shader to app-private storage and
     * returns its path for the `glsl-shaders` option.
     *
     * This libmpv build ships without libavfilter flip filters, so mirroring is
     * done with a tiny user shader on the MAIN hook. MAIN-hook coordinates are
     * display-oriented (rotation already applied), so an X flip mirrors the
     * screen horizontally at any rotation. Subtitles are not affected while
     * --blend-subtitles=no (the default).
     */
    fun mirrorShaderPath(): String {
        val dir = File(context.filesDir, "shaders").apply { mkdirs() }
        val out = File(dir, "mirror.glsl")
        val body = buildString {
            append("//!HOOK MAIN\n")
            append("//!BIND HOOKED\n")
            append("//!DESC Maku mirror\n")
            append("vec4 hook() {\n")
            append("    return HOOKED_tex(vec2(1.0 - HOOKED_pos.x, HOOKED_pos.y));\n")
            append("}\n")
        }
        if (!out.exists() || out.readText() != body) out.writeText(body)
        return out.absolutePath
    }

    /**
     * Copies the bundled Anime4K v4.0.1 fast chain shaders from Flutter assets
     * into app-private storage and returns their paths in mpv execution order.
     */
    fun anime4kShaderPaths(): List<String> {
        val names = listOf(
            "Anime4K_Clamp_Highlights.glsl",
            "Anime4K_Restore_CNN_M.glsl",
            "Anime4K_Upscale_CNN_x2_M.glsl",
            "Anime4K_AutoDownscalePre_x2.glsl",
            "Anime4K_AutoDownscalePre_x4.glsl",
            "Anime4K_Upscale_CNN_x2_S.glsl",
        )
        val dir = File(context.filesDir, "shaders/anime4k").apply { mkdirs() }
        val paths = ArrayList<String>(names.size)
        for (name in names) {
            val out = File(dir, name)
            if (!out.exists() || out.length() == 0L) {
                context.assets.open("flutter_assets/assets/shaders/anime4k/$name").use { input ->
                    out.outputStream().use { output -> input.copyTo(output) }
                }
            }
            paths.add(out.absolutePath)
        }
        return paths
    }

    /** Decoded video size + container rotation metadata (null until a video frame is decoded). */
    fun getVideoInfo(): Map<String, Any?>? {
        val lib = mpv ?: return null
        // getPropertyNode throws ("property unavailable") until a video is decoded.
        val params = try {
            lib.getPropertyNode("video-params")
        } catch (_: Exception) {
            return null
        } ?: return null
        val w = params["w"]?.long ?: 0L
        val h = params["h"]?.long ?: 0L
        if (w <= 0L || h <= 0L) return null
        val rotate = params["rotate"]?.long ?: params["rotate"]?.double?.toLong() ?: 0L
        return mapOf("width" to w, "height" to h, "rotate" to rotate)
    }

    private fun registerBecomingNoisy() {
        if (noisyReceiverRegistered) return
        try {
            context.registerReceiver(
                becomingNoisyReceiver,
                IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
                Context.RECEIVER_NOT_EXPORTED,
            )
            noisyReceiverRegistered = true
        } catch (e: Exception) {
            MakuLog.warn("engine", "register becoming-noisy failed: $e")
        }
    }

    @Synchronized
    private fun ensureAudioFocus() {
        if (hasAudioFocus) return
        val am = audioManager ?: return
        try {
            hasAudioFocus = am.requestAudioFocus(audioFocusRequest) ==
                AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        } catch (e: Exception) {
            MakuLog.warn("engine", "requestAudioFocus failed: $e")
        }
    }

    @Synchronized
    private fun releaseAudioFocus() {
        hasAudioFocus = false
        resumeOnFocusGain = false
        try {
            audioManager?.abandonAudioFocusRequest(audioFocusRequest)
        } catch (_: Exception) {
        }
    }

    /** Called on the main thread; pauses on focus loss, resumes after transient loss. */
    private fun handleAudioFocusChange(change: Int) {
        when (change) {
            AudioManager.AUDIOFOCUS_LOSS -> {
                if (!paused) {
                    paused = true
                    mpv?.setPropertyBoolean("pause", true)
                }
                releaseAudioFocus()
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT,
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                if (!paused) {
                    paused = true
                    resumeOnFocusGain = true
                    // Focus is only temporarily lost, but if the user resumes
                    // manually before GAIN arrives we must request it again.
                    hasAudioFocus = false
                    mpv?.setPropertyBoolean("pause", true)
                }
            }
            AudioManager.AUDIOFOCUS_GAIN -> {
                hasAudioFocus = true
                if (resumeOnFocusGain) {
                    resumeOnFocusGain = false
                    if (paused) {
                        paused = false
                        mpv?.setPropertyBoolean("pause", false)
                    }
                }
            }
        }
    }

    fun release() {
        releaseAudioFocus()
        if (noisyReceiverRegistered) {
            runCatching { context.unregisterReceiver(becomingNoisyReceiver) }
            noisyReceiverRegistered = false
        }
        val lib = mpv ?: return
        mpv = null
        try {
            lib.detachSurface()
        } catch (_: Exception) {
        }
        try {
            lib.destroy()
        } catch (_: Exception) {
        }
        surface = null
        pendingPath = null
        surfaceWidth = 0
        surfaceHeight = 0
    }
}
