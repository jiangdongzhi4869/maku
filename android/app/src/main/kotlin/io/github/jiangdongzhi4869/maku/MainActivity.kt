package io.github.jiangdongzhi4869.maku

import android.Manifest
import android.app.PictureInPictureParams
import android.content.ContentValues
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Bitmap
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Rational
import android.view.PixelCopy
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class MainActivity : FlutterActivity() {

    private var channel: MethodChannel? = null
    private var mpvEngine: MpvEngine? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingSubtitleResult: MethodChannel.Result? = null
    private var subtitlePickerOrientation: Int? = null
    private var pendingFontResult: MethodChannel.Result? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val prefs by lazy { getSharedPreferences("maku", MODE_PRIVATE) }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val engine = MpvEngine(applicationContext)
        mpvEngine = engine

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "maku/mpv")
        this.channel = channel

        engine.onProperty = { name, value ->
            mainHandler.post { channel.invokeMethod("property", mapOf("name" to name, "value" to value)) }
        }
        engine.onFileLoaded = {
            mainHandler.post { channel.invokeMethod("fileLoaded", null) }
        }
        engine.onEndFile = { reason, error ->
            mainHandler.post { channel.invokeMethod("endFile", mapOf("reason" to reason, "error" to error)) }
        }

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "init" -> {
                    try {
                        engine.ensureInit()
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("mpv_init_failed", e.message, null)
                    }
                }
                "load" -> {
                    engine.load(
                        call.argument<String>("path")!!,
                        call.argument<String>("userAgent") ?: "",
                        call.argument<String>("referrer") ?: "",
                    )
                    result.success(null)
                }
                "setPause" -> {
                    engine.setPause(call.argument<Boolean>("pause")!!)
                    result.success(null)
                }
                "seek" -> {
                    engine.seek(call.argument<Double>("position")!!)
                    result.success(null)
                }
                "command" -> {
                    engine.command(call.argument<List<String>>("args")!!)
                    result.success(null)
                }
                "setProperty" -> {
                    engine.setProperty(
                        call.argument<String>("name")!!,
                        call.argument<String>("value")!!,
                    )
                    result.success(null)
                }
                "getTracks" -> {
                    result.success(engine.getTracks())
                }
                "getVideoInfo" -> {
                    result.success(engine.getVideoInfo())
                }
                "mirrorShader" -> {
                    result.success(engine.mirrorShaderPath())
                }
                "smbList" -> {
                    val url = call.argument<String>("url") ?: ""
                    val username = call.argument<String>("username") ?: ""
                    val password = call.argument<String>("password") ?: ""
                    val path = call.argument<String>("path") ?: ""
                    Thread {
                        try {
                            val entries = SmbSupport.list(url, username, password, path)
                            mainHandler.post { result.success(entries) }
                        } catch (e: Exception) {
                            mainHandler.post { result.error("smb_error", e.message ?: "$e", null) }
                        }
                    }.start()
                }
                "smbPlayUrl" -> {
                    try {
                        result.success(
                            SmbSupport.playUrl(
                                call.argument<String>("url") ?: "",
                                call.argument<String>("username") ?: "",
                                call.argument<String>("password") ?: "",
                                call.argument<String>("path") ?: "",
                            )
                        )
                    } catch (e: Exception) {
                        result.error("smb_error", e.message ?: "$e", null)
                    }
                }
                "setKeepScreenOn" -> {
                    val on = call.argument<Boolean>("on") ?: false
                    runOnUiThread {
                        if (on) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                    }
                    result.success(null)
                }
                "setBrightness" -> {
                    val value = call.argument<Double>("value") ?: 1.0
                    runOnUiThread {
                        val lp = window.attributes
                        lp.screenBrightness = value.toFloat().coerceIn(0.01f, 1f)
                        window.attributes = lp
                    }
                    result.success(null)
                }
                "resetBrightness" -> {
                    runOnUiThread {
                        val lp = window.attributes
                        lp.screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                        window.attributes = lp
                    }
                    result.success(null)
                }
                "getBrightness" -> {
                    val current = window.attributes.screenBrightness
                    val value = if (current >= 0f) {
                        current.toDouble()
                    } else {
                        android.provider.Settings.System.getInt(
                            contentResolver,
                            android.provider.Settings.System.SCREEN_BRIGHTNESS,
                            128,
                        ) / 255.0
                    }
                    result.success(value)
                }
                "release" -> {
                    engine.release()
                    result.success(null)
                }
                "listVideos" -> listVideos(result, call.argument<Boolean>("includeNoMedia") ?: false)
                "thumbnail" -> Thumbnails.request(
                    applicationContext,
                    call.argument<String>("path") ?: "",
                    call.argument<String>("strategy") ?: "position",
                    call.argument<Double>("position") ?: 0.5,
                    result,
                )
                "deleteVideo" -> {
                    val path = call.argument<String>("path") ?: ""
                    Thread {
                        try {
                            val ok = VideoStore.deleteVideo(applicationContext, path)
                            mainHandler.post { result.success(ok) }
                        } catch (e: Exception) {
                            mainHandler.post { result.error("delete_failed", e.message ?: "$e", null) }
                        }
                    }.start()
                }
                "hasAllFilesAccess" -> {
                    result.success(
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            Environment.isExternalStorageManager()
                        } else {
                            true
                        }
                    )
                }
                "requestAllFilesAccess" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        try {
                            startActivity(
                                Intent(
                                    android.provider.Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                                    Uri.parse("package:$packageName"),
                                )
                            )
                        } catch (e: Exception) {
                            try {
                                startActivity(Intent(android.provider.Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
                            } catch (_: Exception) {
                            }
                        }
                    }
                    result.success(null)
                }
                "pickSubtitle" -> pickSubtitle(result)
                "pickFontFile" -> pickFontFile(result)
                "openUrl" -> {
                    val url = call.argument<String>("url") ?: ""
                    try {
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("open_url_failed", e.message, null)
                    }
                }
                "enterPip" -> enterPip(
                    call.argument<Int>("width") ?: 16,
                    call.argument<Int>("height") ?: 9,
                    result,
                )
                "screenshot" -> takeScreenshot(result)
                "captureCover" -> captureCover(result)
                "storageGet" -> {
                    result.success(prefs.getString(call.argument<String>("key"), null))
                }
                "storageSet" -> {
                    prefs.edit()
                        .putString(call.argument<String>("key"), call.argument<String>("value"))
                        .apply()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        flutterEngine.platformViewsController.registry.registerViewFactory(
            "maku/mpv_view",
            MpvViewFactory(engine),
        )
    }

    private fun videoPermission(): String =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) Manifest.permission.READ_MEDIA_VIDEO
        else Manifest.permission.READ_EXTERNAL_STORAGE

    private var pendingListNoMedia = false

    private fun listVideos(result: MethodChannel.Result, includeNoMedia: Boolean) {
        val perm = videoPermission()
        if (checkSelfPermission(perm) != PackageManager.PERMISSION_GRANTED) {
            pendingPermissionResult?.success(emptyList<Any>())
            pendingPermissionResult = result
            pendingListNoMedia = includeNoMedia
            requestPermissions(arrayOf(perm), REQUEST_VIDEO_PERMISSION)
            return
        }
        // The .nomedia directory walk can take a while: keep it off the UI thread.
        val appContext = applicationContext
        Thread {
            try {
                val list = VideoStore.listVideos(appContext, includeNoMedia)
                mainHandler.post { result.success(list) }
            } catch (e: Exception) {
                mainHandler.post { result.error("list_videos_error", e.message ?: "$e", null) }
            }
        }.start()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_VIDEO_PERMISSION) {
            val result = pendingPermissionResult
            pendingPermissionResult = null
            val includeNoMedia = pendingListNoMedia
            Thread {
                try {
                    val list = VideoStore.listVideos(applicationContext, includeNoMedia)
                    mainHandler.post { result?.success(list) }
                } catch (e: Exception) {
                    mainHandler.post { result?.error("list_videos_error", e.message ?: "$e", null) }
                }
            }.start()
        }
    }

    /** System document picker for an external subtitle file; copies it into cacheDir/subs. */
    private fun pickSubtitle(result: MethodChannel.Result) {
        if (pendingSubtitleResult != null) {
            result.error("busy", "A subtitle picker is already open", null)
            return
        }
        pendingSubtitleResult = result
        // The system picker is laid out for portrait; show it upright and
        // restore the player's orientation (including reverse landscape)
        // when it returns.
        subtitlePickerOrientation = requestedOrientation
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            // Open the picker directly in the Download folder when the provider supports it.
            putExtra(
                "android.provider.extra.INITIAL_URI",
                Uri.parse("content://com.android.externalstorage.documents/document/primary%3ADownload"),
            )
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQUEST_SUBTITLE_PICK)
        } catch (e: Exception) {
            pendingSubtitleResult = null
            result.error("pick_failed", e.message, null)
        }
    }

    /** System document picker for a third-party .ttf / .otf subtitle font. */
    private fun pickFontFile(result: MethodChannel.Result) {
        if (pendingFontResult != null) {
            result.error("busy", "A font picker is already open", null)
            return
        }
        pendingFontResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            putExtra(
                "android.provider.extra.INITIAL_URI",
                Uri.parse("content://com.android.externalstorage.documents/document/primary%3ADownload"),
            )
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQUEST_FONT_PICK)
        } catch (e: Exception) {
            pendingFontResult = null
            result.error("pick_failed", e.message ?: "$e", null)
        }
    }

    /** URI carried by a picker result: `data` first, then the first clip item. */
    private fun pickResultUri(data: Intent?): Uri? =
        data?.data ?: data?.clipData?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.uri

    private fun handleFontPickerResult(resultCode: Int, data: Intent?) {
        val result = pendingFontResult ?: return
        pendingFontResult = null
        val uri = pickResultUri(data)
        if (resultCode != RESULT_OK || uri == null) {
            result.success(null)
            return
        }
        var name = "font.ttf"
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) c.getString(idx)?.let { if (it.isNotBlank()) name = it }
                }
            }
        } catch (_: Exception) {
        }
        name = name.substringAfterLast('/').substringAfterLast('\\')
        val displayName = name
        Thread {
            try {
                val info = FontSupport.copyAndReadFamily(applicationContext, uri, displayName)
                mainHandler.post { result.success(info) }
            } catch (e: Exception) {
                mainHandler.post { result.error("font_failed", e.message ?: "$e", null) }
            }
        }.start()
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        try {
            super.onActivityResult(requestCode, resultCode, data)
        } catch (e: Exception) {
            android.util.Log.i("maku", "super.onActivityResult failed: $e")
        }
        if (requestCode == REQUEST_FONT_PICK) {
            handleFontPickerResult(resultCode, data)
            return
        }
        if (requestCode != REQUEST_SUBTITLE_PICK) return
        requestedOrientation =
            subtitlePickerOrientation ?: ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        subtitlePickerOrientation = null
        val result = pendingSubtitleResult
        pendingSubtitleResult = null
        val uri = pickResultUri(data)
        if (resultCode != RESULT_OK || uri == null) {
            result?.success(null)
            return
        }
        Thread {
            try {
                val path = copySubtitleToCache(uri)
                mainHandler.post { result?.success(path) }
            } catch (e: Exception) {
                mainHandler.post { result?.error("pick_failed", e.message, null) }
            }
        }.start()
    }

    private fun copySubtitleToCache(uri: Uri): String {
        var name = "subtitle"
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) {
                val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0) c.getString(idx)?.let { if (it.isNotBlank()) name = it }
            }
        }
        name = name.substringAfterLast('/').substringAfterLast('\\')
            .replace(Regex("[/\\\\:*?\"<>|]"), "_")
        if (name.isBlank()) name = "subtitle"
        val dir = File(cacheDir, "subs").apply { mkdirs() }
        val out = File(dir, name)
        val input = contentResolver.openInputStream(uri)
            ?: throw IllegalStateException("Cannot open selected file")
        input.use { ins -> out.outputStream().use { outs -> ins.copyTo(outs) } }
        return out.absolutePath
    }

    /** Enters Android picture-in-picture mode with the video's aspect ratio. */
    private fun enterPip(width: Int, height: Int, result: MethodChannel.Result) {
        if (!packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) {
            result.success(false)
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && isInPictureInPictureMode) {
            result.success(true)
            return
        }
        try {
            val w = if (width > 0) width else 16
            val h = if (height > 0) height else 9
            // Android only accepts aspect ratios roughly within 0.42 .. 2.39.
            val ratio = (w.toDouble() / h.toDouble()).coerceIn(0.42, 2.39)
            val params = PictureInPictureParams.Builder()
                .setAspectRatio(Rational((ratio * 1000).toInt(), 1000))
                .build()
            result.success(enterPictureInPictureMode(params))
        } catch (e: Exception) {
            result.error("pip_failed", e.message, null)
        }
    }

    /**
     * Captures the current video surface to a cache JPEG so Flutter can keep
     * showing the last frame while the SurfaceView is destroyed/recreated
     * around the external subtitle picker.
     */
    private fun captureCover(result: MethodChannel.Result) {
        val view = mpvEngine?.surfaceView
        if (view == null || view.width <= 0 || view.height <= 0) {
            result.success(null)
            return
        }
        val bitmap = try {
            Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        } catch (_: Exception) {
            result.success(null)
            return
        }
        try {
            PixelCopy.request(view, bitmap, { copyResult ->
                if (copyResult != PixelCopy.SUCCESS) {
                    bitmap.recycle()
                    result.success(null)
                    return@request
                }
                Thread {
                    try {
                        val dir = File(cacheDir, "cover").apply { mkdirs() }
                        val old = dir.listFiles()
                        val out = File(dir, "cover_${System.currentTimeMillis()}.jpg")
                        out.outputStream().use { o ->
                            bitmap.compress(Bitmap.CompressFormat.JPEG, 90, o)
                        }
                        bitmap.recycle()
                        old?.forEach { if (it != out) runCatching { it.delete() } }
                        mainHandler.post { result.success(out.absolutePath) }
                    } catch (_: Exception) {
                        runCatching { bitmap.recycle() }
                        mainHandler.post { result.success(null) }
                    }
                }.start()
            }, mainHandler)
        } catch (_: Exception) {
            bitmap.recycle()
            result.success(null)
        }
    }

    /** Saves the current video frame (as shown, subtitles included) as PNG into Pictures/Maku. */
    private fun takeScreenshot(result: MethodChannel.Result) {
        val view = mpvEngine?.surfaceView
        if (view == null || view.width <= 0 || view.height <= 0) {
            result.error("no_engine", "Player is not ready", null)
            return
        }
        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        try {
            PixelCopy.request(view, bitmap, { copyResult ->
                if (copyResult != PixelCopy.SUCCESS) {
                    bitmap.recycle()
                    result.error("screenshot_failed", "PixelCopy error $copyResult", null)
                    return@request
                }
                val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
                val name = "Maku_$stamp.png"
                Thread {
                    try {
                        val saved = saveBitmapToGallery(bitmap, name)
                        bitmap.recycle()
                        mainHandler.post { result.success(saved) }
                    } catch (e: Exception) {
                        bitmap.recycle()
                        mainHandler.post { result.error("screenshot_failed", e.message, null) }
                    }
                }.start()
            }, mainHandler)
        } catch (e: Exception) {
            bitmap.recycle()
            result.error("screenshot_failed", e.message, null)
        }
    }

    private fun saveBitmapToGallery(bitmap: Bitmap, name: String): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, name)
                put(MediaStore.Images.Media.MIME_TYPE, "image/png")
                put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/Maku")
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
            val resolver = contentResolver
            val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("MediaStore insert failed")
            try {
                val out = resolver.openOutputStream(uri)
                    ?: throw IllegalStateException("Cannot open MediaStore output")
                out.use { o ->
                    if (!bitmap.compress(Bitmap.CompressFormat.PNG, 100, o)) {
                        throw IllegalStateException("PNG encode failed")
                    }
                }
                val done = ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }
                resolver.update(uri, done, null, null)
            } catch (e: Exception) {
                runCatching { resolver.delete(uri, null, null) }
                throw e
            }
            return "Pictures/Maku/$name"
        }
        @Suppress("DEPRECATION")
        val dir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES), "Maku")
        if (!dir.exists() && !dir.mkdirs()) throw IllegalStateException("Cannot create Pictures/Maku")
        val out = File(dir, name)
        out.outputStream().use { o ->
            if (!bitmap.compress(Bitmap.CompressFormat.PNG, 100, o)) {
                throw IllegalStateException("PNG encode failed")
            }
        }
        MediaScannerConnection.scanFile(this, arrayOf(out.absolutePath), arrayOf("image/png"), null)
        return "Pictures/Maku/$name"
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        mainHandler.post {
            channel?.invokeMethod("pipChanged", mapOf("inPip" to isInPictureInPictureMode))
        }
    }

    companion object {
        private const val REQUEST_VIDEO_PERMISSION = 4201
        private const val REQUEST_SUBTITLE_PICK = 4202
        private const val REQUEST_FONT_PICK = 4203
    }
}
