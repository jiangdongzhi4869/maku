package io.github.jiangdongzhi4869.maku

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Surface
import android.view.SurfaceView
import dev.jdtech.mpv.MPVLib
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
    private var pendingPath: String? = null
    private var pendingUserAgent: String = ""
    private var pendingReferrer: String = ""
    private var defaultUserAgent: String? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var redrawRunnable: Runnable? = null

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
        runCatching {
            val ca = prepareCaBundle()
            if (ca != null) {
                lib.setOptionString("tls-ca-file", ca.absolutePath)
            } else {
                lib.setOptionString("tls-verify", "no")
            }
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
                Log.i("maku-mpv", "$prefix: $text")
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

        mpv = lib
        surface?.let { lib.attachSurface(it) }
        if (surface != null) pendingPath?.let { startLoad(it) }
    }

    /**
     * Builds a single PEM CA bundle from Android's system trust store
     * (`/apex/com.android.conscrypt/cacerts` on Android 14+, falling back to
     * `/system/etc/security/cacerts`). Returns null when no certificates could
     * be read.
     */
    private fun prepareCaBundle(): File? {
        val out = File(context.filesDir, "cacerts.pem")
        if (out.exists() && out.length() > 1024) return out
        val dirs = listOf(
            File("/apex/com.android.conscrypt/cacerts"),
            File("/system/etc/security/cacerts"),
        )
        val sb = StringBuilder()
        var count = 0
        for (dir in dirs) {
            val files = dir.listFiles() ?: continue
            if (files.isEmpty()) continue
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
            if (count > 0) break
        }
        if (count == 0) return null
        out.writeText(sb.toString())
        return out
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
        val pending = pendingPath
        if (pending != null) {
            startLoad(pending)
        } else {
            // The SurfaceView was recreated (e.g. back from the file picker)
            // while a file is already loaded: keep playing where we are instead
            // of reloading the file. Re-selecting the video track makes mpv
            // rebuild its video output on the new surface.
            lib.setPropertyString("vid", "no")
            lib.setPropertyString("vid", "auto")
        }
    }

    fun detachSurface() {
        val lib = mpv ?: return
        try {
            lib.detachSurface()
        } catch (_: Exception) {
        }
        surface = null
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
        lib.command(arrayOf("loadfile", path))
        paused = false
        lib.setPropertyBoolean("pause", false)
    }

    fun setPause(pause: Boolean) {
        paused = pause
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
            mpv?.setPropertyString("android-surface-size", "${width}x${height}")
            // While playing mpv keeps painting new frames, but when paused the
            // resized surface would show a stale, torn frame after a rotation
            // (portrait <-> landscape). Force a redraw of the paused frame once
            // the new surface size has been applied.
            if (paused) schedulePausedRedraw()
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

    fun release() {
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
    }
}
