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
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * On-demand video thumbnails. Decodes the exact frame at the middle of the
 * video (same frame Reex picks) with the system MediaMetadataRetriever and
 * caches it as a JPEG (longest side <= 480 px) under cacheDir/thumbnails.
 */
object Thumbnails {
    private const val TAG = "maku"
    private const val MAX_SIDE = 480
    private const val JPEG_QUALITY = 85
    private const val FRAME_FRACTION = 0.5

    private val pool = Executors.newFixedThreadPool(2)
    private val mainHandler = Handler(Looper.getMainLooper())

    /** Resolves asynchronously to the cached JPEG path, or null if decoding failed. */
    fun request(context: Context, path: String, result: MethodChannel.Result) {
        if (path.isEmpty()) {
            result.success(null)
            return
        }
        val appContext = context.applicationContext
        pool.execute {
            val thumb = try {
                ensureThumbnail(appContext, path)
            } catch (e: Exception) {
                Log.i(TAG, "thumbnail failed: $path: $e")
                null
            }
            mainHandler.post { result.success(thumb?.absolutePath) }
        }
    }

    private fun ensureThumbnail(context: Context, path: String): File? {
        val source = File(path)
        if (!source.isFile) return null
        val dir = File(context.cacheDir, "thumbnails").apply { mkdirs() }
        val key = sha1("$path|${source.length()}|${source.lastModified()}|$MAX_SIDE|v3")
        val out = File(dir, "$key.jpg")
        if (out.isFile && out.length() > 0) return out

        val started = System.currentTimeMillis()
        val mmr = MediaMetadataRetriever()
        try {
            mmr.setDataSource(path)
            val durationMs = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: 0L
            val timeUs = (durationMs * 1000.0 * FRAME_FRACTION).toLong()
            // Exact frame at the target time (falls back to the nearest keyframe).
            val frame = mmr.getFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST)
                ?: mmr.getFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: return null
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
            Log.i(TAG, "thumbnail ok in ${System.currentTimeMillis() - started}ms: $path")
            return out
        } finally {
            try {
                mmr.release()
            } catch (_: Exception) {
            }
        }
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
