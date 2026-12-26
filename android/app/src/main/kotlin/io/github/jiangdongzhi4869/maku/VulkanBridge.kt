package io.github.jiangdongzhi4869.maku

import android.hardware.HardwareBuffer
import android.media.Image
import android.view.Surface

/**
 * JNI bridge to the native Vulkan renderer (libmakuplayer.so, player_renderer.cpp).
 *
 * One instance owns a Vulkan device, a swapchain on the Flutter SurfaceTexture's
 * Surface, the ZeroFG interpolator and the libass subtitle layer.
 */
class VulkanBridge private constructor() {
    @Volatile
    private var handle: Long = 0L

    private fun openInternal(surface: Surface, width: Int, height: Int): Boolean {
        handle = nativeCreate(surface, width, height)
        return handle != 0L
    }

    /**
     * Returns true when the native renderer took ownership of [image] (zero-copy
     * path: it keeps the Image alive until the real frame has been presented and
     * then closes it). Returns false when the caller must close it right away.
     */
    fun onFrame(image: Image, tsNanos: Long): Boolean {
        val h = handle
        if (h == 0L) return false
        val buffer = image.hardwareBuffer ?: return false
        return nativeOnFrame(h, buffer, tsNanos, image)
    }

    fun setInterpolation(enabled: Boolean): Boolean {
        val h = handle
        if (h == 0L) return false
        return nativeSetInterpolation(h, enabled)
    }

    fun setInterpolationSize(fullSize: Boolean): Boolean {
        val h = handle
        if (h == 0L) return false
        return nativeSetInterpolationSize(h, fullSize)
    }

    /**
     * Selects the independent subtitle layer source (empty strings clear it):
     * either [externalPath] (ASS/SSA/SRT file) or the embedded MKV ASS/SSA track
     * of [videoPath] matching the mpv track ([trackTitle], [trackLang], [codec],
     * [assIndex] among ASS/SSA subtitle tracks, -1 = unknown). [fontsDir] holds
     * MiSans / user-imported fonts used as fallback.
     */
    fun setSubtitleSource(
        videoPath: String,
        externalPath: String,
        trackTitle: String,
        trackLang: String,
        codec: String,
        assIndex: Int,
        fontsDir: String,
    ): Boolean {
        val h = handle
        if (h == 0L) return false
        return nativeSetSubtitleSource(
            h, videoPath, externalPath, trackTitle, trackLang, codec, assIndex, fontsDir,
        )
    }

    fun setMediaTime(seconds: Double) {
        val h = handle
        if (h != 0L) nativeSetMediaTime(h, seconds)
    }

    /** Returns [sourceFps, outputFps, flags, latencyMs]; see nativeGetStats. */
    fun readStats(out: FloatArray): Boolean {
        val h = handle
        if (h == 0L) return false
        return nativeGetStats(h, out)
    }

    fun destroy() {
        val h = handle
        handle = 0L
        if (h != 0L) nativeDestroy(h)
    }

    private external fun nativeCreate(surface: Surface, width: Int, height: Int): Long
    private external fun nativeOnFrame(
        handle: Long, buffer: HardwareBuffer, tsNanos: Long, image: Image,
    ): Boolean
    private external fun nativeSetInterpolation(handle: Long, enabled: Boolean): Boolean
    private external fun nativeSetInterpolationSize(handle: Long, fullSize: Boolean): Boolean
    private external fun nativeSetSubtitleSource(
        handle: Long,
        videoPath: String,
        externalPath: String,
        trackTitle: String,
        trackLang: String,
        codec: String,
        assIndex: Int,
        fontsDir: String,
    ): Boolean
    private external fun nativeSetMediaTime(handle: Long, seconds: Double)
    private external fun nativeGetStats(handle: Long, out: FloatArray): Boolean
    private external fun nativeDestroy(handle: Long)
    private external fun nativeDrainLogs(): Array<String>

    companion object {
        private const val TAG = "MakuVulkan"
        private var loaded = false

        private fun ensureLoaded() {
            if (loaded) return
            System.loadLibrary("makuplayer")
            loaded = true
        }

        /** Returns null when Vulkan / the native library is unavailable. */
        fun create(surface: Surface, width: Int, height: Int): VulkanBridge? {
            return try {
                ensureLoaded()
                val bridge = VulkanBridge()
                if (bridge.openInternal(surface, width, height)) bridge else null
            } catch (t: Throwable) {
                MakuLog.error("vulkan", "Vulkan renderer unavailable: $t")
                null
            }
        }

        /**
         * Pulls the warning/error lines buffered by the native renderer and
         * subtitle layer ("ts<TAB>level<TAB>tag<TAB>message"). Returns an empty
         * list until the native library has been loaded by a playback session.
         */
        fun drainNativeLogs(): List<String> {
            if (!loaded) return emptyList()
            return try {
                lazyDrainer.nativeDrainLogs().toList()
            } catch (t: Throwable) {
                emptyList()
            }
        }

        private val lazyDrainer: VulkanBridge by lazy { VulkanBridge() }
    }
}
