package io.github.jiangdongzhi4869.maku

import android.content.Context
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * On-demand video thumbnails, decoded with the system MediaMetadataRetriever
 * and cached as JPEG (longest side <= 480 px) under cacheDir/thumbnails.
 *
 * Strategy (from the thumbnail settings page):
 *  - "first":    the first frame
 *  - "position": exact frame at `position` (0..1) of the duration
 *  - "hybrid":   first frame, unless it is mostly a flat colour, in which case
 *                the frame at `position` is used instead
 */
object Thumbnails {
    private const val TAG = "maku"
    private const val MAX_SIDE = 480
    private const val JPEG_QUALITY = 85

    private val pool = Executors.newFixedThreadPool(2)
    private val mainHandler = Handler(Looper.getMainLooper())

    /** Resolves asynchronously to the cached JPEG path, or null if decoding failed. */
    fun request(
        context: Context,
        path: String,
        strategy: String,
        position: Double,
        result: MethodChannel.Result,
    ) {
        if (path.isEmpty()) {
            result.success(null)
            return
        }
        val appContext = context.applicationContext
        pool.execute {
            val thumb = try {
                ensureThumbnail(appContext, path, strategy, position)
            } catch (e: Exception) {
                Log.i(TAG, "thumbnail failed: $path: $e")
                null
            }
            mainHandler.post { result.success(thumb?.absolutePath) }
        }
    }

    private fun ensureThumbnail(context: Context, path: String, strategy: String, position: Double): File? {
        val source = File(path)
        if (!source.isFile) return null
        val dir = File(context.cacheDir, "thumbnails").apply { mkdirs() }
        val frac = position.coerceIn(0.0, 1.0)
        val variant = "$strategy@${(frac * 1000).roundToInt()}"
        val key = sha1("$path|${source.length()}|${source.lastModified()}|$MAX_SIDE|v4|$variant")
        val out = File(dir, "$key.jpg")
        if (out.isFile && out.length() > 0) return out

        val started = System.currentTimeMillis()
        val mmr = MediaMetadataRetriever()
        try {
            mmr.setDataSource(path)
            val durationMs = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: 0L
            val frame = pickFrame(mmr, durationMs, strategy, frac) ?: return null
            // MediaMetadataRetriever already applies the container rotation metadata.
            val scaled = scaleToFit(frame, MAX_SIDE)
            val tmp = File(dir, "$key.tmp")
            val ok = try {
                FileOutputStream(tmp).use { fos ->
                    scaled.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, fos)
                }
            } catch (e: Exception) {
                Log.i(TAG, "thumbnail save failed: $path: $e")
                false
            } finally {
                if (scaled !== frame) scaled.recycle()
                frame.recycle()
            }
            if (!ok || tmp.length() == 0L) {
                tmp.delete()
                return null
            }
            if (!tmp.renameTo(out)) {
                tmp.delete()
                return null
            }
            Log.i(TAG, "thumbnail ok in ${System.currentTimeMillis() - started}ms ($variant): $path")
            return out
        } finally {
            try {
                mmr.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun pickFrame(
        mmr: MediaMetadataRetriever,
        durationMs: Long,
        strategy: String,
        fraction: Double,
    ): Bitmap? {
        // Exact frame at the target time (falls back to the nearest keyframe).
        fun frameAt(timeUs: Long): Bitmap? =
            mmr.getFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST)
                ?: mmr.getFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)

        val positionUs = (durationMs * 1000.0 * fraction).toLong()
        return when (strategy) {
            "first" -> frameAt(0)
            "hybrid" -> {
                val first = frameAt(0)
                if (first == null) {
                    frameAt(positionUs)
                } else if (durationMs > 0 && isSolidColor(first)) {
                    first.recycle()
                    frameAt(positionUs)
                } else {
                    first
                }
            }
            else -> frameAt(positionUs)
        }
    }

    /** True when most of the center area is one flat colour (like NextPlayer's hybrid check). */
    private fun isSolidColor(bitmap: Bitmap, threshold: Float = 0.7f, tolerance: Int = 30): Boolean {
        val w = bitmap.width
        val h = bitmap.height
        if (w <= 0 || h <= 0) return false
        val marginX = w / 10
        val marginY = h / 10
        val stepX = (w - 2 * marginX) / 10
        val stepY = (h - 2 * marginY) / 10
        if (stepX <= 0 || stepY <= 0) return false
        val samples = ArrayList<Int>(100)
        for (gx in 0 until 10) {
            for (gy in 0 until 10) {
                val x = (marginX + gx * stepX).coerceIn(0, w - 1)
                val y = (marginY + gy * stepY).coerceIn(0, h - 1)
                samples.add(bitmap.getPixel(x, y))
            }
        }
        val ref = samples[0]
        val rr = (ref shr 16) and 0xFF
        val rg = (ref shr 8) and 0xFF
        val rb = ref and 0xFF
        val similar = samples.count { c ->
            abs(((c shr 16) and 0xFF) - rr) <= tolerance &&
                abs(((c shr 8) and 0xFF) - rg) <= tolerance &&
                abs((c and 0xFF) - rb) <= tolerance
        }
        return similar.toFloat() / samples.size >= threshold
    }

    private fun scaleToFit(src: Bitmap, maxSide: Int): Bitmap {
        val longest = max(src.width, src.height)
        if (longest <= maxSide) return src
        val s = maxSide.toFloat() / longest
        val w = (src.width * s).roundToInt().coerceAtLeast(1)
        val h = (src.height * s).roundToInt().coerceAtLeast(1)
        return Bitmap.createScaledBitmap(src, w, h, true)
    }

    private fun sha1(text: String): String {
        val digest = MessageDigest.getInstance("SHA-1").digest(text.toByteArray())
        return digest.joinToString("") { "%02x".format(it) }
    }
}
