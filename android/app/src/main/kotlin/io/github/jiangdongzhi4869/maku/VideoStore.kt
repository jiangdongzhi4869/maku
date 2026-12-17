package io.github.jiangdongzhi4869.maku

import android.content.ContentUris
import android.content.Context
import android.provider.MediaStore

object VideoStore {
    fun listVideos(context: Context): List<Map<String, Any>> {
        val out = ArrayList<Map<String, Any>>()
        val projection = arrayOf(
            MediaStore.Video.Media._ID,
            MediaStore.Video.Media.DISPLAY_NAME,
            MediaStore.Video.Media.DURATION,
            MediaStore.Video.Media.SIZE,
            MediaStore.Video.Media.WIDTH,
            MediaStore.Video.Media.HEIGHT,
            MediaStore.Video.Media.DATA,
        )
        val cursor = context.contentResolver.query(
            MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
            projection,
            null,
            null,
            "${MediaStore.Video.Media.DATE_MODIFIED} DESC",
        ) ?: return out

        cursor.use { c ->
            val idCol = c.getColumnIndexOrThrow(MediaStore.Video.Media._ID)
            val nameCol = c.getColumnIndexOrThrow(MediaStore.Video.Media.DISPLAY_NAME)
            val durCol = c.getColumnIndexOrThrow(MediaStore.Video.Media.DURATION)
            val sizeCol = c.getColumnIndexOrThrow(MediaStore.Video.Media.SIZE)
            val wCol = c.getColumnIndex(MediaStore.Video.Media.WIDTH)
            val hCol = c.getColumnIndex(MediaStore.Video.Media.HEIGHT)
            val dataCol = c.getColumnIndex(MediaStore.Video.Media.DATA)
            while (c.moveToNext()) {
                val id = c.getLong(idCol)
                val data = if (dataCol >= 0) c.getString(dataCol) else null
                val path = data
                    ?: ContentUris.withAppendedId(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, id).toString()
                out.add(
                    mapOf(
                        "path" to path,
                        "name" to (c.getString(nameCol) ?: ""),
                        "durationMs" to c.getLong(durCol),
                        "size" to c.getLong(sizeCol),
                        "width" to (if (wCol >= 0) c.getInt(wCol) else 0),
                        "height" to (if (hCol >= 0) c.getInt(hCol) else 0),
                    )
                )
            }
        }
        return out
    }
}
