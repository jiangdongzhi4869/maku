package io.github.jiangdongzhi4869.maku

import android.content.ContentUris
import android.content.Context
import android.media.MediaMetadataRetriever
import android.media.MediaScannerConnection
import android.os.Environment
import android.provider.MediaStore
import android.util.Log
import java.io.File

object VideoStore {
    private val kVideoExts = setOf(
        "mp4", "m4v", "mkv", "mov", "avi", "wmv", "flv", "webm", "ts", "m2ts",
        "mts", "mpg", "mpeg", "3gp", "rmvb", "rm", "vob", "ogv", "asf", "f4v", "divx",
    )

    fun listVideos(context: Context, includeNoMedia: Boolean = false): List<Map<String, Any>> {
        val out = ArrayList<Map<String, Any>>()
        val projection = arrayOf(
            MediaStore.Video.Media._ID,
            MediaStore.Video.Media.DISPLAY_NAME,
            MediaStore.Video.Media.DURATION,
            MediaStore.Video.Media.SIZE,
            MediaStore.Video.Media.WIDTH,
            MediaStore.Video.Media.HEIGHT,
            MediaStore.Video.Media.ORIENTATION,
            MediaStore.Video.Media.DATA,
        )
        val cursor = context.contentResolver.query(
            MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
            projection,
            null,
            null,
            "${MediaStore.Video.Media.DATE_MODIFIED} DESC",
        )

        if (cursor != null) cursor.use { c ->
            val idCol = c.getColumnIndexOrThrow(MediaStore.Video.Media._ID)
            val nameCol = c.getColumnIndexOrThrow(MediaStore.Video.Media.DISPLAY_NAME)
            val durCol = c.getColumnIndexOrThrow(MediaStore.Video.Media.DURATION)
            val sizeCol = c.getColumnIndexOrThrow(MediaStore.Video.Media.SIZE)
            val wCol = c.getColumnIndex(MediaStore.Video.Media.WIDTH)
            val hCol = c.getColumnIndex(MediaStore.Video.Media.HEIGHT)
            val oCol = c.getColumnIndex(MediaStore.Video.Media.ORIENTATION)
            val dataCol = c.getColumnIndex(MediaStore.Video.Media.DATA)
            while (c.moveToNext()) {
                val id = c.getLong(idCol)
                val data = if (dataCol >= 0) c.getString(dataCol) else null
                val path = data
                    ?: ContentUris.withAppendedId(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, id).toString()
                // MediaStore reports raw stored dimensions; videos recorded in
                // portrait are stored landscape + an orientation of 90/270, so
                // swap width/height to match how the video is displayed.
                val rawW = if (wCol >= 0) c.getInt(wCol) else 0
                val rawH = if (hCol >= 0) c.getInt(hCol) else 0
                val orientation = if (oCol >= 0 && !c.isNull(oCol)) c.getInt(oCol) else 0
                val rotated = orientation % 180 != 0
                out.add(
                    mapOf(
                        "path" to path,
                        "name" to (c.getString(nameCol) ?: ""),
                        "durationMs" to c.getLong(durCol),
                        "size" to c.getLong(sizeCol),
                        "width" to (if (rotated) rawH else rawW),
                        "height" to (if (rotated) rawW else rawH),
                    )
                )
            }
        }
        if (includeNoMedia) {
            val known = HashSet<String>()
            for (m in out) (m["path"] as? String)?.let { known.add(it) }
            out.addAll(scanNoMediaDirs(known))
        }
        return out
    }

    /** Finds the MediaStore URI for a video file path (null when not indexed). */
    fun findMediaUri(context: Context, path: String): android.net.Uri? {
        if (path.isBlank()) return null
        val collection = MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        return try {
            context.contentResolver.query(
                collection,
                arrayOf(MediaStore.Video.Media._ID),
                "${MediaStore.Video.Media.DATA}=?",
                arrayOf(path),
                null,
            )?.use { c ->
                if (c.moveToFirst()) {
                    ContentUris.withAppendedId(collection, c.getLong(0))
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    /**
     * Deletes a media item after the user approved MediaStore.createDeleteRequest
     * (the system may already have removed it) and verifies the file is gone.
     */
    fun deleteMediaUri(context: Context, uri: android.net.Uri, path: String): Boolean {
        val file = File(path)
        if (file.exists()) {
            try {
                context.contentResolver.delete(uri, null, null)
            } catch (_: Exception) {
            }
        }
        if (file.exists()) {
            val ok = try {
                file.delete()
            } catch (_: Exception) {
                false
            }
            if (ok) {
                runCatching { MediaScannerConnection.scanFile(context, arrayOf(path), null, null) }
            }
        }
        return !file.exists()
    }

    /**
     * Deletes the video file at [path]. Tries the MediaStore entry first so
     * the media database stays in sync, then falls back to deleting the file
     * directly (works with "All files access") and rescanning. Returns true
     * only when the file is really gone afterwards.
     */
    fun deleteVideo(context: Context, path: String): Boolean {
        if (path.isBlank()) return false
        val resolver = context.contentResolver
        var deleted = false
        try {
            val uri = findMediaUri(context, path)
            if (uri != null) {
                deleted = try {
                    resolver.delete(uri, null, null) > 0
                } catch (_: SecurityException) {
                    false
                } catch (_: Exception) {
                    false
                }
            }
        } catch (_: Exception) {
        }
        val file = File(path)
        if (file.exists()) {
            val ok = try {
                file.delete()
            } catch (_: Exception) {
                false
            }
            if (ok) {
                deleted = true
                runCatching { MediaScannerConnection.scanFile(context, arrayOf(path), null, null) }
            }
        }
        return deleted && !file.exists()
    }

    /**
     * Walks shared storage looking for video files that MediaStore never
     * indexes: everything inside directories marked by a `.nomedia` file and
     * hidden files/directories (names starting with `.`, e.g. the `.trashed-*`
     * files MIUI's recycle bin leaves in place). With "all files access" the
     * raw file system listing is the only way to see them.
     */
    private fun scanNoMediaDirs(known: Set<String>): List<Map<String, Any>> {
        val out = ArrayList<Map<String, Any>>()
        val root = Environment.getExternalStorageDirectory() ?: return out
        val skipNames = setOf("Android", "LOST.DIR", "System Volume Information")
        val stack = ArrayDeque<Pair<File, Boolean>>()
        val top = try {
            root.listFiles()
        } catch (e: Exception) {
            Log.i("maku", "nomedia scan: root list failed: $e")
            null
        } ?: return out
        for (d in top) {
            if (!d.isDirectory || d.name in skipNames) continue
            stack.addLast(Pair(d, isHiddenName(d.name) || File(d, ".nomedia").exists()))
        }
        var visitedDirs = 0
        var found = 0
        while (stack.isNotEmpty()) {
            val (dir, hiddenAbove) = stack.removeLast()
            visitedDirs++
            val children = try {
                dir.listFiles()
            } catch (e: Exception) {
                null
            } ?: continue
            val hidden = hiddenAbove || File(dir, ".nomedia").exists()
            for (f in children) {
                if (f.isDirectory) {
                    if (f.name in skipNames || !f.canRead()) continue
                    stack.addLast(Pair(f, hidden || isHiddenName(f.name)))
                } else if (hidden || isHiddenName(f.name)) {
                    val ext = f.extension.lowercase()
                    if (ext !in kVideoExts) continue
                    val path = f.absolutePath
                    if (path in known) continue
                    val item = probeFile(f) ?: continue
                    out.add(item)
                    found++
                }
            }
        }
        Log.i("maku", "nomedia scan: dirs=$visitedDirs hiddenVideos=$found")
        return out
    }

    /** Files / directories whose name starts with `.` are hidden from MediaStore. */
    private fun isHiddenName(name: String): Boolean = name.startsWith(".")

    /** MIUI's recycle bin renames deleted files to `.trashed-<timestamp>-<name>`. */
    private val kTrashedPrefix = Regex("^\\.trashed-\\d+-")

    private fun displayName(fileName: String): String {
        val m = kTrashedPrefix.find(fileName) ?: return fileName
        return fileName.substring(m.range.last + 1)
    }

    /** Builds a library entry (duration / display size) for a file outside MediaStore. */
    private fun probeFile(f: File): Map<String, Any>? {
        val r = MediaMetadataRetriever()
        return try {
            r.setDataSource(f.absolutePath)
            val dur = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
            val w = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
            val h = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
            val rot = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
            val rotated = rot % 180 != 0
            mapOf(
                "path" to f.absolutePath,
                "name" to displayName(f.name),
                "durationMs" to dur,
                "size" to f.length(),
                "width" to (if (rotated) h else w),
                "height" to (if (rotated) w else h),
            )
        } catch (e: Exception) {
            Log.i("maku", "nomedia probe failed: ${f.absolutePath}: $e")
            null
        } finally {
            try {
                r.release()
            } catch (_: Exception) {
            }
        }
    }
}
