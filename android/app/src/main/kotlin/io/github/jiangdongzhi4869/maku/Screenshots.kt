package io.github.jiangdongzhi4869.maku

import android.content.ContentUris
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Player screenshots: PNG files saved under Pictures/Maku (the app's own album
 * folder, written through MediaStore on Android 10+). Lists them with cached
 * JPEG thumbnails under cacheDir/screenshot_thumbs and deletes selected ones.
 */
object Screenshots {
    private const val TAG = "maku"
    private const val DIR_NAME = "Maku"
    private const val NAME_PREFIX = "Maku_"
    private const val THUMB_SIDE = 480
    private const val JPEG_QUALITY = 85

    private val pool = Executors.newFixedThreadPool(2)
    private val mainHandler = Handler(Looper.getMainLooper())

    /** Absolute directory shown at the top of the screenshot settings page. */
    fun dir(context: Context): File =
        File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES), DIR_NAME)

    fun listAsync(context: Context, result: MethodChannel.Result) {
        val appContext = context.applicationContext
        pool.execute {
            val items = try {
                list(appContext)
            } catch (e: Exception) {
                Log.i(TAG, "list screenshots failed: $e")
                emptyList<Map<String, Any>>()
            }
            mainHandler.post { result.success(items) }
        }
    }

    private fun list(context: Context): List<Map<String, Any>> {
        val dir = dir(context)
        val byPath = LinkedHashMap<String, Map<String, Any>>()
        val resolver = context.contentResolver

        // 1) MediaStore entries (authoritative: proper date/size and content URI).
        try {
            val projection = arrayOf(
                MediaStore.Images.Media._ID,
                MediaStore.Images.Media.DISPLAY_NAME,
                MediaStore.Images.Media.SIZE,
                MediaStore.Images.Media.DATE_MODIFIED,
                MediaStore.Images.Media.WIDTH,
                MediaStore.Images.Media.HEIGHT,
                MediaStore.Images.Media.DATA,
            )
            resolver.query(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                projection,
                "${MediaStore.Images.Media.RELATIVE_PATH} LIKE ?",
                arrayOf("${Environment.DIRECTORY_PICTURES}/$DIR_NAME/%"),
                "${MediaStore.Images.Media.DATE_MODIFIED} DESC, ${MediaStore.Images.Media._ID} DESC",
            )?.use { c ->
                val idCol = c.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
                val nameCol = c.getColumnIndexOrThrow(MediaStore.Images.Media.DISPLAY_NAME)
                val sizeCol = c.getColumnIndexOrThrow(MediaStore.Images.Media.SIZE)
                val modCol = c.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_MODIFIED)
                val wCol = c.getColumnIndex(MediaStore.Images.Media.WIDTH)
                val hCol = c.getColumnIndex(MediaStore.Images.Media.HEIGHT)
                val dataCol = c.getColumnIndex(MediaStore.Images.Media.DATA)
                while (c.moveToNext()) {
                    val name = c.getString(nameCol) ?: continue
                    if (!name.startsWith(NAME_PREFIX)) continue
                    val id = c.getLong(idCol)
                    val data = if (dataCol >= 0) c.getString(dataCol) else null
                    val path = data ?: File(dir, name).absolutePath
                    val uri = ContentUris.withAppendedId(
                        MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id
                    ).toString()
                    val dateSec = c.getLong(modCol)
                    val thumb = ensureThumb(context, uri, path, name, dateSec)
                    byPath[path] = mapOf(
                        "uri" to uri,
                        "path" to path,
                        "name" to name,
                        "size" to c.getLong(sizeCol),
                        "dateMs" to dateSec * 1000L,
                        "width" to (if (wCol >= 0) c.getInt(wCol) else 0),
                        "height" to (if (hCol >= 0) c.getInt(hCol) else 0),
                        "thumb" to (thumb?.absolutePath ?: ""),
                    )
                }
            }
        } catch (e: Exception) {
            Log.i(TAG, "MediaStore screenshots query failed: $e")
        }
        val fromMediaStore = byPath.size

        // 2) Plain directory scan (catches files not indexed by MediaStore yet).
        try {
            dir.listFiles()?.forEach { f ->
                if (!f.isFile || !f.name.startsWith(NAME_PREFIX)) return@forEach
                val path = f.absolutePath
                if (byPath.containsKey(path)) return@forEach
                val stampSec = f.lastModified() / 1000
                val thumb = ensureThumb(context, null, path, f.name, stampSec)
                byPath[path] = mapOf(
                    "uri" to "",
                    "path" to path,
                    "name" to f.name,
                    "size" to f.length(),
                    "dateMs" to f.lastModified(),
                    "width" to 0,
                    "height" to 0,
                    "thumb" to (thumb?.absolutePath ?: ""),
                )
            }
        } catch (e: Exception) {
            Log.i(TAG, "screenshot dir scan failed: $e")
        }

        val out = byPath.values.sortedByDescending { (it["dateMs"] as? Long) ?: 0L }
        val readable = out.count { (it["path"] as? String)?.let { p -> File(p).canRead() } == true }
        Log.i(
            TAG,
            "screenshots listed: ${out.size} (mediaStore=$fromMediaStore, readable=$readable) in ${dir.absolutePath}",
        )
        return out
    }

    /** Cached JPEG thumbnail (longest side <= 480) for one screenshot, or null. */
    private fun ensureThumb(
        context: Context,
        uri: String?,
        path: String,
        name: String,
        stampSec: Long,
    ): File? {
        val dir = File(context.cacheDir, "screenshot_thumbs").apply { mkdirs() }
        val out = File(dir, "$name-$stampSec.jpg")
        if (out.isFile && out.length() > 0) return out

        val bitmap = try {
            decodeSampled(context, uri, path)
        } catch (e: Exception) {
            Log.i(TAG, "thumbnail decode failed: $name: $e")
            null
        } ?: return null
        return try {
            val scaled = scaleToFit(bitmap, THUMB_SIDE)
            val tmp = File(dir, out.name + ".tmp")
            val ok = try {
                FileOutputStream(tmp).use { fos ->
                    scaled.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, fos)
                }
            } finally {
                if (scaled !== bitmap) scaled.recycle()
                bitmap.recycle()
            }
            if (!ok || tmp.length() == 0L) {
                tmp.delete()
                null
            } else if (!tmp.renameTo(out)) {
                tmp.delete()
                null
            } else {
                out
            }
        } catch (e: Exception) {
            Log.i(TAG, "thumbnail save failed: $name: $e")
            null
        }
    }

    private fun openStream(context: Context, uri: String?, path: String): InputStream? {
        if (!uri.isNullOrEmpty()) {
            try {
                context.contentResolver.openInputStream(Uri.parse(uri))?.let { return it }
            } catch (_: Exception) {
            }
        }
        return try {
            File(path).inputStream()
        } catch (_: Exception) {
            null
        }
    }

    private fun decodeSampled(context: Context, uri: String?, path: String): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        openStream(context, uri, path)?.use { BitmapFactory.decodeStream(it, null, bounds) }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        val longest = max(bounds.outWidth, bounds.outHeight)
        while (longest / (sample * 2) >= THUMB_SIDE) sample *= 2
        val opts = BitmapFactory.Options().apply { inSampleSize = sample }
        return openStream(context, uri, path)?.use { BitmapFactory.decodeStream(it, null, opts) }
    }

    private fun scaleToFit(src: Bitmap, maxSide: Int): Bitmap {
        val longest = max(src.width, src.height)
        if (longest <= maxSide) return src
        val s = maxSide.toFloat() / longest
        val w = (src.width * s).roundToInt().coerceAtLeast(1)
        val h = (src.height * s).roundToInt().coerceAtLeast(1)
        return Bitmap.createScaledBitmap(src, w, h, true)
    }

    fun deleteAsync(
        context: Context,
        specs: List<Map<String, String>>,
        result: MethodChannel.Result,
    ) {
        val appContext = context.applicationContext
        pool.execute {
            val resolver = appContext.contentResolver
            val thumbDir = File(appContext.cacheDir, "screenshot_thumbs")
            // Only files inside the app's own screenshot album may be removed
            // through the raw-path fallback.
            val shotsDir = dir(appContext)
            val shotsPrefix = try {
                shotsDir.canonicalPath + File.separator
            } catch (_: Exception) {
                shotsDir.absolutePath + File.separator
            }
            var deleted = 0
            val failed = ArrayList<String>()
            for (spec in specs) {
                val uri = spec["uri"] ?: ""
                val path = spec["path"] ?: ""
                val name = spec["name"]?.ifEmpty { null } ?: File(path).name
                var ok = false
                if (uri.isNotEmpty()) {
                    try {
                        ok = resolver.delete(Uri.parse(uri), null, null) > 0
                    } catch (e: Exception) {
                        Log.i(TAG, "delete screenshot via MediaStore failed: $name: $e")
                    }
                }
                val file = if (path.isNotEmpty()) File(path) else null
                val insideShotsDir = try {
                    file != null && file.canonicalPath.startsWith(shotsPrefix)
                } catch (_: Exception) {
                    false
                }
                if (!ok && insideShotsDir && file != null && file.exists()) {
                    ok = try {
                        file.delete()
                    } catch (_: Exception) {
                        false
                    }
                    if (ok) {
                        runCatching {
                            MediaScannerConnection.scanFile(appContext, arrayOf(path), null, null)
                        }
                    }
                }
                // Already gone (e.g. removed from the gallery) counts as deleted.
                // A path outside the screenshot album is never counted.
                if (!ok && (file == null || (insideShotsDir && !file.exists()))) ok = true
                if (ok) {
                    deleted++
                    runCatching {
                        thumbDir.listFiles()?.forEach { t ->
                            if (t.name.startsWith("$name-")) t.delete()
                        }
                    }
                } else {
                    failed.add(name)
                }
            }
            Log.i(TAG, "screenshots deleted: $deleted failed=${failed.size}")
            mainHandler.post { result.success(mapOf("deleted" to deleted, "failed" to failed)) }
        }
    }
}
