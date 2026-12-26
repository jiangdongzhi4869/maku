package io.github.jiangdongzhi4869.maku

import android.content.Context
import android.graphics.PixelFormat
import android.hardware.HardwareBuffer
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.view.Surface
import java.io.File

/**
 * Owns the video output path of the player page.
 *
 * Preferred path:
 *   mpv -> ImageReader Surface -> AHardwareBuffer -> native Vulkan renderer
 *         (ZeroFG interpolation + independent subtitle layer) -> SurfaceTexture
 *         (shown by Flutter's Texture widget)
 *
 * Fallback (no Vulkan 1.3 / native init failed):
 *   mpv -> SurfaceTexture directly. Frame interpolation is unavailable then.
 *
 * All methods run on MainActivity's single "maku-session" worker thread except
 * [setMediaTime], which is called from mpv's property observer thread and only
 * takes the lightweight bridgeLock.
 */
class PlayerSession(private val context: Context, private val engine: MpvEngine) {
    @Volatile
    private var bridge: VulkanBridge? = null
    private val bridgeLock = Any()
    @Volatile
    private var directMode = false
    private var reader: ImageReader? = null
    private var frameThread: HandlerThread? = null
    private var currentSurface: Surface? = null
    private var width = 0
    private var height = 0
    private var initialized = false
    // false = half-size interpolation work canvas (default); true = full-size.
    private var fullSize = false
    private var interpEnabled = false

    // Subtitle layer source (last requested by Dart; re-applied on rebuild).
    // subSourceExplicit stays false until Dart selects a source, so a renderer
    // rebuild before that never extracts subtitles on its own.
    private var subVideoPath: String? = null
    private var subExternalPath: String? = null
    private var subTrackTitle: String? = null
    private var subTrackLang: String? = null
    private var subCodec: String? = null
    private var subAssIndex = -1
    private var subSourceExplicit = false

    // Subtitle clock: mpv media time minus the user's subtitle delay.
    @Volatile
    private var rawMediaTimeSec = -1.0
    @Volatile
    private var subDelaySec = 0.0
    @Volatile
    private var subtitleTimeSec = -1.0

    /** Reset per-page state and tear down any previous renderer (new texture). */
    @Synchronized
    fun resetSession() {
        teardownRenderer()
        subVideoPath = null
        subExternalPath = null
        subTrackTitle = null
        subTrackLang = null
        subCodec = null
        subAssIndex = -1
        subSourceExplicit = false
        fullSize = false
        interpEnabled = false
        rawMediaTimeSec = -1.0
        subDelaySec = 0.0
        subtitleTimeSec = -1.0
    }

    @Synchronized
    fun onSurfaceChanged(surface: Surface, w: Int, h: Int) {
        if (w <= 0 || h <= 0) return
        if (initialized && surface === currentSurface && w == width && h == height) return
        teardownRenderer()
        currentSurface = surface
        width = w
        height = h
        engine.setSurfaceSize(w, h)

        // 1) Try the Vulkan + ImageReader path.
        val vk = VulkanBridge.create(surface, w, h)
        if (vk != null) {
            // Re-apply the page's choices in case the renderer was rebuilt.
            vk.setInterpolationSize(fullSize)
            vk.setMediaTime(subtitleTimeSec)
            val ir = try {
                ImageReader.newInstance(
                    w,
                    h,
                    // RGBX_8888: mpv's producer on some devices reports XRGB /
                    // RGBX buffers for an RGBA_8888-configured reader; Android 16
                    // then throws UnsupportedOperationException in
                    // acquireNextImage (black screen). RGBX matches the producer.
                    PixelFormat.RGBX_8888,
                    4,
                    HardwareBuffer.USAGE_GPU_SAMPLED_IMAGE or HardwareBuffer.USAGE_GPU_COLOR_OUTPUT,
                )
            } catch (t: Throwable) {
                MakuLog.error("session", "ImageReader create failed: $t")
                null
            }
            if (ir != null) {
                val thread = HandlerThread("maku-frames").also { it.start() }
                val handler = Handler(thread.looper)
                var acquireErrorLogged = false
                ir.setOnImageAvailableListener({ r ->
                    val image = try {
                        // Zero-copy keeps an Image alive until the real frame has
                        // been presented, so never use acquireLatestImage() (it
                        // would close queued images that native still holds).
                        r.acquireNextImage()
                    } catch (e: Exception) {
                        // Don't spam the in-app log at frame rate; the first
                        // error is enough to explain a black screen.
                        if (!acquireErrorLogged) {
                            acquireErrorLogged = true
                            MakuLog.warn("session", "acquire image failed: $e")
                        }
                        null
                    }
                    if (image == null) {
                        if (!acquireErrorLogged) {
                            acquireErrorLogged = true
                            MakuLog.warn("session", "acquire image returned null")
                        }
                        return@setOnImageAvailableListener
                    }
                    var keep = false
                    try {
                        keep = vk.onFrame(image, System.nanoTime())
                    } catch (e: Exception) {
                        MakuLog.warn("session", "frame forwarding failed: $e")
                    } finally {
                        if (!keep) {
                            try {
                                image.close()
                            } catch (_: Exception) {
                            }
                        }
                    }
                }, handler)
                reader = ir
                frameThread = thread
                synchronized(bridgeLock) { bridge = vk }
                engine.attachSurface(ir.surface)
                initialized = true
                directMode = false
                if (interpEnabled) {
                    if (!vk.setInterpolation(true)) {
                        MakuLog.warn("renderer", "interpolation requested but ZeroFG is unavailable")
                    }
                }
                if (subSourceExplicit) {
                    applySubtitleSource(vk)
                } else {
                    engine.setSubtitleVisibility(true)
                }
                Log.i(TAG, "Vulkan render path active (${w}x${h})")
                return
            }
            vk.destroy()
        }

        // 2) Fallback: mpv draws straight into the Flutter texture surface.
        engine.setSubtitleVisibility(true)
        engine.attachSurface(surface)
        initialized = true
        directMode = true
        MakuLog.warn("renderer", "falling back to direct mpv surface (no frame interpolation)")
    }

    /** True when a Vulkan or direct-mpv renderer is currently attached. */
    @Synchronized
    fun hasRenderer(): Boolean = initialized

    @Synchronized
    fun onSurfaceDestroyed() {
        teardownRenderer()
    }

    @Synchronized
    fun teardown() {
        teardownRenderer()
    }

    private fun teardownRenderer() {
        val ir = reader
        reader = null
        val thread = frameThread
        frameThread = null
        val b = synchronized(bridgeLock) {
            val cur = bridge
            bridge = null
            cur
        }

        if (ir != null) ir.setOnImageAvailableListener(null, null)
        // Let an in-flight listener callback finish before the native renderer dies.
        thread?.quitSafely()
        if (thread != null) {
            try {
                // Block until the handler thread is really dead: a timeout let
                // destroy() race with an in-flight onImageAvailable (native UAF).
                thread.join()
            } catch (_: InterruptedException) {
            }
        }
        engine.detachSurface()
        b?.destroy()
        if (ir != null) {
            try {
                ir.close()
            } catch (e: Exception) {
                MakuLog.warn("session", "ImageReader close: $e")
            }
        }
        initialized = false
        directMode = false
        currentSurface = null
    }

    /**
     * Selects the independent subtitle layer source. Returns true when the layer
     * is active (mpv's burned-in subtitles are then hidden); false keeps mpv's
     * normal subtitle rendering.
     */
    @Synchronized
    fun setSubtitleSource(
        videoPath: String?,
        externalPath: String?,
        trackTitle: String?,
        trackLang: String?,
        codec: String?,
        assIndex: Int,
    ): Boolean {
        subVideoPath = videoPath
        subExternalPath = externalPath
        subTrackTitle = trackTitle
        subTrackLang = trackLang
        subCodec = codec
        subAssIndex = assIndex
        subSourceExplicit = true
        val b = synchronized(bridgeLock) { bridge }
        if (b == null) {
            engine.setSubtitleVisibility(true)
            return false
        }
        return applySubtitleSource(b)
    }

    private fun applySubtitleSource(b: VulkanBridge): Boolean {
        val ok = try {
            b.setSubtitleSource(
                subVideoPath ?: "",
                subExternalPath ?: "",
                subTrackTitle ?: "",
                subTrackLang ?: "",
                subCodec ?: "",
                subAssIndex,
                fontsDir(),
            )
        } catch (t: Throwable) {
            MakuLog.warn("subtitle", "setSubtitleSource failed: $t")
            false
        }
        engine.setSubtitleVisibility(!ok)
        return ok
    }

    private fun fontsDir(): String {
        val dir = File(context.filesDir, "fonts")
        if (!dir.exists()) {
            try {
                dir.mkdirs()
            } catch (_: Exception) {
            }
        }
        return if (dir.isDirectory) dir.absolutePath else ""
    }

    /** Called from mpv's time-pos property observer for subtitle timing. */
    fun setMediaTime(seconds: Double) {
        rawMediaTimeSec = seconds
        val t = seconds - subDelaySec
        subtitleTimeSec = t
        // Lightweight lock: this runs on mpv's observer thread and must not
        // wait for the worker's long surface/subtitle operations.
        synchronized(bridgeLock) {
            bridge?.setMediaTime(t)
        }
    }

    /** User subtitle delay in seconds (mpv `sub-delay`): positive shows subtitles later. */
    @Synchronized
    fun setSubtitleDelay(seconds: Double) {
        subDelaySec = seconds
        val raw = rawMediaTimeSec
        val t = if (raw >= 0.0) raw - seconds else -1.0
        subtitleTimeSec = t
        synchronized(bridgeLock) {
            bridge?.setMediaTime(t)
        }
    }

    /** Returns false when the Vulkan renderer (and therefore ZeroFG) is unavailable. */
    @Synchronized
    fun setInterpolation(enabled: Boolean): Boolean {
        interpEnabled = enabled
        val b = bridge
        if (b == null) {
            interpEnabled = false
            return false
        }
        val ok = b.setInterpolation(enabled)
        if (enabled && !ok) interpEnabled = false
        return ok
    }

    /** false = half-size work canvas (default), true = full-size. */
    @Synchronized
    fun setInterpolationFullSize(fullSize: Boolean): Boolean {
        this.fullSize = fullSize
        val b = bridge ?: return true
        return b.setInterpolationSize(fullSize)
    }

    /** Live renderer stats for the FPS / latency badge (measured, not estimated). */
    @Synchronized
    fun getStats(): Map<String, Any> {
        val b = bridge
        if (b == null) {
            return mapOf(
                "active" to false,
                "interpolating" to false,
                "interpolationAvailable" to false,
                "fullSize" to fullSize,
                "sourceFps" to 0.0,
                "outputFps" to 0.0,
                "latencyMs" to 0.0,
                "direct" to directMode,
            )
        }
        val out = FloatArray(4)
        val ok = b.readStats(out)
        if (!ok) {
            return mapOf(
                "active" to false,
                "interpolating" to false,
                "interpolationAvailable" to false,
                "fullSize" to fullSize,
                "sourceFps" to 0.0,
                "outputFps" to 0.0,
                "latencyMs" to 0.0,
                "direct" to false,
            )
        }
        val flags = out[2].toInt()
        return mapOf(
            "active" to ((flags and 1) != 0),
            "interpolating" to ((flags and 2) != 0),
            "interpolationAvailable" to ((flags and 4) != 0),
            "fullSize" to ((flags and 8) != 0),
            "sourceFps" to out[0].toDouble(),
            "outputFps" to out[1].toDouble(),
            "latencyMs" to out[3].toDouble(),
            "direct" to false,
        )
    }

    companion object {
        private const val TAG = "MakuSession"
    }
}
