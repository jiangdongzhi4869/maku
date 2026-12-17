package io.github.jiangdongzhi4869.maku

import android.content.Context
import android.util.Log
import android.view.Surface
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
        // Bundled MiSans fonts (MiSans Font Intellectual Property License Agreement, Xiaomi).
        runCatching {
            lib.setOptionString("sub-fonts-dir", prepareSubtitleFonts().absolutePath)
        }
        lib.init()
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
     * Copies the bundled MiSans font files (and their license) from Flutter
     * assets into app-private storage so mpv can load them via sub-fonts-dir.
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
        val license = File(context.filesDir, "licenses/MiSans_LICENSE.pdf")
        if (!license.exists() || license.length() == 0L) {
            license.parentFile?.mkdirs()
            context.assets.open("flutter_assets/assets/licenses/MiSans_LICENSE.pdf").use { input ->
                license.outputStream().use { output -> input.copyTo(output) }
            }
        }
        return dir
    }

    fun attachSurface(s: Surface) {
        surface = s
        val lib = mpv ?: return
        lib.attachSurface(s)
        pendingPath?.let { startLoad(it) }
    }

    fun detachSurface() {
        val lib = mpv ?: return
        try {
            lib.detachSurface()
        } catch (_: Exception) {
        }
        surface = null
    }

    fun load(path: String) {
        pendingPath = path
        if (surface != null) startLoad(path)
    }

    private fun startLoad(path: String) {
        val lib = mpv ?: return
        lib.command(arrayOf("loadfile", path))
        lib.setPropertyBoolean("pause", false)
    }

    fun setPause(pause: Boolean) {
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
        if (width > 0 && height > 0) mpv?.setPropertyString("android-surface-size", "${width}x${height}")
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
