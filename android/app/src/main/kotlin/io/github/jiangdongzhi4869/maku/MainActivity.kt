package io.github.jiangdongzhi4869.maku

import android.Manifest
import android.app.PictureInPictureParams
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Bitmap
import android.hardware.display.DisplayManager
import android.media.AudioManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Rational
import android.view.Display
import android.view.Surface
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {

    private var channel: MethodChannel? = null
    private var mpvEngine: MpvEngine? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingSubtitleResult: MethodChannel.Result? = null
    private var subtitlePickerOrientation: Int? = null
    private var pendingFontResult: MethodChannel.Result? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val prefs by lazy { getSharedPreferences("maku", MODE_PRIVATE) }

    // Brightness: only used when we cannot write system settings. The value is
    // a user-facing percentage (0..100).
    private var windowBrightnessPercent: Double? = null

    // System brightness state saved before the player switches auto-brightness
    // to manual; restored when leaving the player.
    private var savedBrightnessMode: Int? = null
    private var savedBrightnessRaw: Int? = null

    // Fractional accumulator for smooth system media volume dragging.
    private var volumeAccum: Float = Float.NaN

    // Video is rendered into a Flutter texture (SurfaceTexture) rather than a
    // platform SurfaceView, like Reex: the Flutter compositor scales it during
    // rotations and PiP resizes without recreating native surfaces.
    private var textureRegistry: TextureRegistry? = null
    private var videoTextureEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var videoTextureSurface: Surface? = null
    private var videoTextureWidth = 0
    private var videoTextureHeight = 0

    // Custom floating PiP window (TYPE_APPLICATION_OVERLAY), shown instead of
    // the system PiP mode so the controls match the app's own design.
    private var pipOverlay: PipOverlay? = null
    private var pendingPipWidth = 0
    private var pendingPipHeight = 0
    private var pendingPipExitNotify = false
    private val pipExitNotifyTask = Runnable { notifyPipExited() }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val engine = MpvEngine(applicationContext)
        mpvEngine = engine

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "maku/mpv")
        this.channel = channel
        textureRegistry = flutterEngine.renderer

        engine.onProperty = { name, value ->
            mainHandler.post {
                channel.invokeMethod("property", mapOf("name" to name, "value" to value))
                pipOverlay?.onMpvProperty(name, value)
            }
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
                    val percent = call.argument<Double>("percent") ?: 50.0
                    result.success(setBrightnessPercent(percent))
                }
                "resetBrightness" -> {
                    resetBrightness()
                    result.success(null)
                }
                "getBrightness" -> {
                    result.success(getBrightnessPercent())
                }
                "hasWriteSettings" -> {
                    result.success(Settings.System.canWrite(this))
                }
                "requestWriteSettings" -> {
                    requestWriteSettings()
                    result.success(null)
                }
                "getVolume" -> {
                    result.success(volumeState())
                }
                "beginVolumeAdjust" -> {
                    volumeAccum = Float.NaN
                    result.success(null)
                }
                "adjustVolume" -> {
                    result.success(adjustVolume(call.argument<Double>("delta") ?: 0.0))
                }
                "setVolumePercent" -> {
                    result.success(setVolumePercent(call.argument<Double>("percent") ?: 100.0))
                }
                "release" -> {
                    dismissPipOverlay()
                    engine.release()
                    releaseVideoTexture()
                    result.success(null)
                }
                "hasOverlayPermission" -> {
                    result.success(Settings.canDrawOverlays(this))
                }
                "requestOverlayPermission" -> {
                    requestOverlayPermission()
                    result.success(null)
                }
                "createVideoTexture" -> createVideoTexture(
                    call.argument<Int>("width") ?: 1280,
                    call.argument<Int>("height") ?: 720,
                    result,
                )
                "resizeVideoTexture" -> {
                    resizeVideoTexture(
                        call.argument<Int>("width") ?: 0,
                        call.argument<Int>("height") ?: 0,
                    )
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

    // ---- system brightness & media volume ----

    private fun brightnessSettingMin(): Int {
        val sys = android.content.res.Resources.getSystem()
        val id = sys.getIdentifier("config_screenBrightnessSettingMinimum", "integer", "android")
        return if (id != 0) sys.getInteger(id) else 1
    }

    private fun brightnessSettingMax(): Int {
        val sys = android.content.res.Resources.getSystem()
        val id = sys.getIdentifier("config_screenBrightnessSettingMaximum", "integer", "android")
        return if (id != 0) sys.getInteger(id) else 255
    }

    // Same HLG transfer as android.util.BrightnessUtils: the brightness
    // setting is power-linear while the system slider / percent is
    // user-perception (gamma) scaled.
    private fun linearToGammaPercent(linear: Double): Double {
        val l = linear.coerceIn(0.0, 1.0)
        val gamma = if (l <= 0.0) 0.0
        else if (l <= 1.0 / 12.0) kotlin.math.sqrt(l * 3.0)
        else 0.17883277 * kotlin.math.ln(12.0 * l - 0.28466892) + 0.55991073
        return (gamma * 100.0).coerceIn(0.0, 100.0)
    }

    private fun gammaPercentToLinear(percent: Double): Double {
        val g = (percent / 100.0).coerceIn(0.0, 1.0)
        return if (g <= 0.0) 0.0
        else if (g <= 0.5) g * g / 3.0
        else (kotlin.math.exp((g - 0.55991073) / 0.17883277) + 0.28466892) / 12.0
    }

    /** Current user-facing screen brightness percentage (0..100). */
    private fun getBrightnessPercent(): Double {
        windowBrightnessPercent?.let { return it }
        if (Build.VERSION.SDK_INT >= 37) {
            try {
                val dm = applicationContext.getSystemService(DisplayManager::class.java)
                val p = dm?.getBrightness(Display.DEFAULT_DISPLAY, DisplayManager.BRIGHTNESS_UNIT_PERCENTAGE)
                if (p != null && p >= 0f && p <= 100f) return p.toDouble()
            } catch (e: Exception) {
                android.util.Log.i("maku", "getBrightness percent failed: $e")
            }
        }
        return try {
            val raw = Settings.System.getInt(contentResolver, Settings.System.SCREEN_BRIGHTNESS, 128)
            val min = brightnessSettingMin()
            val max = brightnessSettingMax()
            val linear = (raw - min).toDouble() / (max - min).coerceAtLeast(1)
            linearToGammaPercent(linear)
        } catch (_: Exception) {
            50.0
        }
    }

    /**
     * Sets the real screen brightness. With WRITE_SETTINGS granted this changes
     * the system brightness (percentage unit on Android 17+, raw setting on
     * older releases) and temporarily switches auto-brightness to manual so
     * the value sticks. Returns {system, percent}: whether system brightness
     * was applied, and the resulting actual brightness percentage.
     */
    private fun setBrightnessPercent(percent: Double): Map<String, Any> {
        val p = percent.coerceIn(0.0, 100.0)
        if (Settings.System.canWrite(this)) {
            try {
                rememberBrightnessMode()
                if (Build.VERSION.SDK_INT >= 37) {
                    val dm = applicationContext.getSystemService(DisplayManager::class.java)
                        ?: throw IllegalStateException("no DisplayManager")
                    dm.setBrightness(
                        Display.DEFAULT_DISPLAY,
                        p.toFloat(),
                        DisplayManager.BRIGHTNESS_UNIT_PERCENTAGE,
                    )
                } else {
                    val min = brightnessSettingMin()
                    val max = brightnessSettingMax()
                    val linear = gammaPercentToLinear(p)
                    val raw = (min + linear * (max - min)).roundToInt().coerceIn(min, max)
                    Settings.System.putInt(contentResolver, Settings.System.SCREEN_BRIGHTNESS, raw)
                }
                windowBrightnessPercent = null
                clearWindowBrightnessOverride()
                return mapOf("system" to true, "percent" to getBrightnessPercent())
            } catch (e: Exception) {
                android.util.Log.i("maku", "setBrightness system failed: $e")
            }
        }
        applyWindowBrightness(p)
        windowBrightnessPercent = p
        return mapOf("system" to false, "percent" to p)
    }

    /** Saves the original brightness mode/value on first adjustment of a session. */
    private fun rememberBrightnessMode() {
        if (savedBrightnessMode != null) return
        val mode = Settings.System.getInt(
            contentResolver,
            Settings.System.SCREEN_BRIGHTNESS_MODE,
            Settings.System.SCREEN_BRIGHTNESS_MODE_MANUAL,
        )
        val raw = Settings.System.getInt(contentResolver, Settings.System.SCREEN_BRIGHTNESS, 128)
        savedBrightnessMode = mode
        savedBrightnessRaw = raw
        if (mode == Settings.System.SCREEN_BRIGHTNESS_MODE_AUTOMATIC) {
            Settings.System.putInt(
                contentResolver,
                Settings.System.SCREEN_BRIGHTNESS_MODE,
                Settings.System.SCREEN_BRIGHTNESS_MODE_MANUAL,
            )
        }
    }

    /**
     * Window brightness override fallback when WRITE_SETTINGS is not granted.
     * Uses the percentage unit where the platform supports it (API 37.2+), so
     * the system brightness slider shows the same value.
     */
    private fun applyWindowBrightness(percent: Double) {
        val lp = window.attributes
        var applied = false
        try {
            val unitField = WindowManager.LayoutParams::class.java.getField("screenBrightnessUnit")
            val percentageUnit = DisplayManager::class.java
                .getField("BRIGHTNESS_UNIT_PERCENTAGE").getInt(null)
            unitField.setInt(lp, percentageUnit)
            lp.screenBrightness = percent.toFloat().coerceIn(0f, 100f)
            applied = true
        } catch (_: Throwable) {
        }
        if (!applied) {
            // Raw window brightness is power-linear while the percentage is
            // user-perception gamma; convert so the screen actually matches.
            lp.screenBrightness = gammaPercentToLinear(percent).toFloat().coerceIn(0.0f, 1f)
        }
        window.attributes = lp
    }

    private fun clearWindowBrightnessOverride() {
        try {
            val lp = window.attributes
            if (lp.screenBrightness != WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE) {
                lp.screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                window.attributes = lp
            }
        } catch (_: Exception) {
        }
    }

    /**
     * Releases the brightness override when leaving the player and restores
     * auto-brightness if it was on before the session started.
     */
    private fun resetBrightness() {
        windowBrightnessPercent = null
        clearWindowBrightnessOverride()
        val mode = savedBrightnessMode
        val raw = savedBrightnessRaw
        savedBrightnessMode = null
        savedBrightnessRaw = null
        if (mode == Settings.System.SCREEN_BRIGHTNESS_MODE_AUTOMATIC) {
            try {
                if (Settings.System.canWrite(this)) {
                    if (raw != null) {
                        Settings.System.putInt(contentResolver, Settings.System.SCREEN_BRIGHTNESS, raw)
                    }
                    Settings.System.putInt(
                        contentResolver,
                        Settings.System.SCREEN_BRIGHTNESS_MODE,
                        Settings.System.SCREEN_BRIGHTNESS_MODE_AUTOMATIC,
                    )
                }
            } catch (e: Exception) {
                android.util.Log.i("maku", "restore auto brightness failed: $e")
            }
        }
    }

    private fun requestWriteSettings() {
        try {
            startActivity(
                Intent(
                    Settings.ACTION_MANAGE_WRITE_SETTINGS,
                    Uri.parse("package:$packageName"),
                )
            )
        } catch (_: Exception) {
            try {
                startActivity(Intent(Settings.ACTION_MANAGE_WRITE_SETTINGS))
            } catch (_: Exception) {
            }
        }
    }

    private fun audioManager(): AudioManager =
        getSystemService(Context.AUDIO_SERVICE) as AudioManager

    private fun streamMinVolume(am: AudioManager): Int =
        if (Build.VERSION.SDK_INT >= 28) am.getStreamMinVolume(AudioManager.STREAM_MUSIC) else 0

    /** Media stream volume state: index in [min..max]. */
    private fun volumeState(): Map<String, Any> {
        val am = audioManager()
        return mapOf(
            "index" to am.getStreamVolume(AudioManager.STREAM_MUSIC),
            "max" to am.getStreamMaxVolume(AudioManager.STREAM_MUSIC),
            "min" to streamMinVolume(am),
        )
    }

    /** Drags media volume by a fraction of the full range, accumulating sub-step movement. */
    private fun adjustVolume(deltaFraction: Double): Map<String, Any> {
        val am = audioManager()
        val max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        val min = streamMinVolume(am)
        if (volumeAccum.isNaN()) {
            volumeAccum = am.getStreamVolume(AudioManager.STREAM_MUSIC).toFloat()
        }
        val span = (max - min).coerceAtLeast(1)
        volumeAccum = (volumeAccum + (deltaFraction * span).toFloat())
            .coerceIn(min.toFloat(), max.toFloat())
        val target = volumeAccum.roundToInt().coerceIn(min, max)
        try {
            if (target != am.getStreamVolume(AudioManager.STREAM_MUSIC)) {
                am.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
            }
        } catch (e: Exception) {
            android.util.Log.i("maku", "setStreamVolume failed: $e")
        }
        return volumeState()
    }

    private fun setVolumePercent(percent: Double): Map<String, Any> {
        val am = audioManager()
        val max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        val min = streamMinVolume(am)
        val span = (max - min).coerceAtLeast(1)
        val target = (min + percent.coerceIn(0.0, 100.0) / 100.0 * span)
            .roundToInt().coerceIn(min, max)
        try {
            am.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
        } catch (e: Exception) {
            android.util.Log.i("maku", "setStreamVolume failed: $e")
        }
        volumeAccum = Float.NaN
        return volumeState()
    }

    /**
     * Enters picture-in-picture with the video's aspect ratio.
     *
     * Prefers a custom floating overlay window (own controls, no system PiP
     * menu/scrim). It needs the "display over other apps" permission; when it
     * is missing the system permission page is opened and the pending request
     * is resumed automatically in [onResume] after the user grants it.
     *
     * Returns "started", "need_permission" or "failed".
     */
    private fun enterPip(width: Int, height: Int, result: MethodChannel.Result) {
        if (pipOverlay != null) {
            result.success("started")
            return
        }
        if (!Settings.canDrawOverlays(this)) {
            pendingPipWidth = width
            pendingPipHeight = height
            if (requestOverlayPermission()) {
                result.success("need_permission")
            } else {
                pendingPipWidth = 0
                pendingPipHeight = 0
                result.success(enterSystemPip(width, height))
            }
            return
        }
        if (startCustomPip(width, height)) {
            result.success("started")
        } else {
            result.success(enterSystemPip(width, height))
        }
    }

    private fun requestOverlayPermission(): Boolean {
        return try {
            startActivity(
                Intent(
                    Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                    Uri.parse("package:$packageName"),
                )
            )
            true
        } catch (e: Exception) {
            try {
                startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION))
                true
            } catch (e2: Exception) {
                android.util.Log.i("maku", "overlay permission settings unavailable: $e2")
                false
            }
        }
    }

    /** Shows the custom floating PiP window and moves the app to the home screen. */
    private fun startCustomPip(width: Int, height: Int): Boolean {
        val engine = mpvEngine ?: return false
        if (pipOverlay != null) return true
        val w = if (width > 0) width else 16
        val h = if (height > 0) height else 9
        return try {
            val overlay = PipOverlay(this, engine, object : PipOverlay.Listener {
                override fun onRequestFullscreen(overlay: PipOverlay) = returnFromPip()
                override fun onRequestClose(overlay: PipOverlay) = closePipOverlay()
            })
            val pos = engine.getDoubleProperty("time-pos") ?: 0.0
            val dur = engine.getDoubleProperty("duration") ?: 0.0
            overlay.show(
                w,
                h,
                (pos * 1000).toLong().coerceAtLeast(0L),
                (dur * 1000).toLong().coerceAtLeast(0L),
            )
            pipOverlay = overlay
            channel?.invokeMethod("pipChanged", mapOf("inPip" to true, "custom" to true))
            goHome()
            android.util.Log.i("maku", "custom PiP started ${w}x$h")
            true
        } catch (e: Exception) {
            android.util.Log.i("maku", "startCustomPip failed: $e")
            pipOverlay?.let { it.dismiss() }
            pipOverlay = null
            false
        }
    }

    private fun goHome() {
        try {
            startActivity(
                Intent(Intent.ACTION_MAIN).apply {
                    addCategory(Intent.CATEGORY_HOME)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
            )
        } catch (e: Exception) {
            android.util.Log.i("maku", "goHome failed: $e")
        }
    }

    /** PiP "back to fullscreen": move mpv back to the Flutter texture, dismiss overlay. */
    private fun returnFromPip() {
        val overlay = pipOverlay ?: return
        val engine = mpvEngine
        val tex = videoTextureSurface
        if (engine != null && tex != null) {
            if (videoTextureWidth > 0 && videoTextureHeight > 0) {
                engine.setSurfaceSize(videoTextureWidth, videoTextureHeight)
            }
            engine.attachSurface(tex)
        } else {
            engine?.detachSurface()
        }
        // Bring the activity back while the overlay window is still visible:
        // MIUI only allows starting activities from the background (and the
        // system only grants the SYSTEM_ALERT_WINDOW exemption) while the
        // overlay is actually showing.
        bringAppToFront()
        pipOverlay = null
        overlay.dismiss()
        // Tell Flutter after the activity is back in front so its layout (and
        // the texture size) has settled on the fullscreen size.
        pendingPipExitNotify = true
        mainHandler.removeCallbacks(pipExitNotifyTask)
        mainHandler.postDelayed(pipExitNotifyTask, 900)
        android.util.Log.i("maku", "returned from custom PiP")
    }

    private fun notifyPipExited() {
        if (!pendingPipExitNotify) return
        pendingPipExitNotify = false
        mainHandler.removeCallbacks(pipExitNotifyTask)
        channel?.invokeMethod("pipChanged", mapOf("inPip" to false, "custom" to true))
    }

    private fun bringAppToFront() {
        try {
            val intent = Intent(this, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            startActivity(intent)
        } catch (e: Exception) {
            android.util.Log.i("maku", "bringAppToFront failed: $e")
        }
    }

    /** PiP close button: remove the overlay, stop playback and close the player. */
    private fun closePipOverlay() {
        val overlay = pipOverlay ?: return
        pipOverlay = null
        overlay.dismiss()
        val engine = mpvEngine
        engine?.detachSurface()
        engine?.release()
        releaseVideoTexture()
        channel?.invokeMethod("pipClosed", null)
        android.util.Log.i("maku", "closed custom PiP")
    }

    private fun dismissPipOverlay() {
        val overlay = pipOverlay ?: return
        pipOverlay = null
        overlay.dismiss()
    }

    /** System PiP fallback (used only when the overlay permission page cannot be opened). */
    private fun enterSystemPip(width: Int, height: Int): String {
        if (!packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) {
            return "failed"
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && isInPictureInPictureMode) {
            return "started"
        }
        return try {
            val w = if (width > 0) width else 16
            val h = if (height > 0) height else 9
            // Android only accepts aspect ratios roughly within 0.42 .. 2.39.
            val ratio = (w.toDouble() / h.toDouble()).coerceIn(0.42, 2.39)
            val params = PictureInPictureParams.Builder()
                .setAspectRatio(Rational((ratio * 1000).toInt(), 1000))
                .build()
            if (enterPictureInPictureMode(params)) "started" else "failed"
        } catch (e: Exception) {
            android.util.Log.i("maku", "enterSystemPip failed: $e")
            "failed"
        }
    }

    override fun onResume() {
        super.onResume()
        if (pendingPipExitNotify) {
            mainHandler.removeCallbacks(pipExitNotifyTask)
            mainHandler.postDelayed(pipExitNotifyTask, 150)
        }
        val pw = pendingPipWidth
        val ph = pendingPipHeight
        if (pw > 0 && ph > 0) {
            pendingPipWidth = 0
            pendingPipHeight = 0
            if (pipOverlay == null && Settings.canDrawOverlays(this)) {
                // Returning from the overlay permission page with the permission granted.
                mainHandler.postDelayed({
                    if (pipOverlay == null && Settings.canDrawOverlays(this)) {
                        if (!startCustomPip(pw, ph)) {
                            channel?.invokeMethod("pipFailed", null)
                        }
                    }
                }, 150)
            } else if (pipOverlay == null) {
                channel?.invokeMethod("pipPermissionDenied", null)
            }
        }
    }

    override fun onDestroy() {
        pipOverlay?.let {
            pipOverlay = null
            it.dismiss()
        }
        mainHandler.removeCallbacks(pipExitNotifyTask)
        super.onDestroy()
    }

    // ---- texture based video surface (for PiP / rotation stability) ----

    private fun createVideoTexture(width: Int, height: Int, result: MethodChannel.Result) {
        val registry = textureRegistry
        if (registry == null) {
            result.error("no_registry", "Flutter texture registry unavailable", null)
            return
        }
        releaseVideoTexture()
        try {
            val w = width.coerceIn(64, 4096)
            val h = height.coerceIn(64, 4096)
            val entry = registry.createSurfaceTexture()
            entry.surfaceTexture().setDefaultBufferSize(w, h)
            val surface = Surface(entry.surfaceTexture())
            videoTextureEntry = entry
            videoTextureSurface = surface
            videoTextureWidth = w
            videoTextureHeight = h
            mpvEngine?.setSurfaceSize(w, h)
            mpvEngine?.attachSurface(surface)
            android.util.Log.i("maku", "createVideoTexture id=${entry.id()} ${w}x$h")
            result.success(entry.id())
        } catch (e: Exception) {
            releaseVideoTexture()
            result.error("texture_failed", e.message ?: "$e", null)
        }
    }

    private fun resizeVideoTexture(width: Int, height: Int) {
        val entry = videoTextureEntry ?: return
        if (width <= 0 || height <= 0) return
        val w = width.coerceIn(64, 4096)
        val h = height.coerceIn(64, 4096)
        try {
            entry.surfaceTexture().setDefaultBufferSize(w, h)
            videoTextureWidth = w
            videoTextureHeight = h
            // While the custom PiP overlay is active mpv renders into the
            // overlay SurfaceView, whose own size is managed by PipOverlay.
            if (pipOverlay == null) mpvEngine?.setSurfaceSize(w, h)
            android.util.Log.i("maku", "resizeVideoTexture ${w}x$h")
        } catch (e: Exception) {
            android.util.Log.i("maku", "resizeVideoTexture failed: $e")
        }
    }

    private fun releaseVideoTexture() {
        try {
            videoTextureSurface?.release()
        } catch (_: Exception) {
        }
        try {
            videoTextureEntry?.release()
        } catch (_: Exception) {
        }
        videoTextureSurface = null
        videoTextureEntry = null
        videoTextureWidth = 0
        videoTextureHeight = 0
    }

    /**
     * Captures the current frame to a cache JPEG so Flutter can keep showing
     * it while the activity rotates around the external subtitle picker.
     */
    private fun captureCover(result: MethodChannel.Result) {
        val engine = mpvEngine
        if (engine == null) {
            result.success(null)
            return
        }
        val dir = File(cacheDir, "cover").apply { mkdirs() }
        val out = File(dir, "cover_${System.currentTimeMillis()}.jpg")
        Thread {
            try {
                val bitmap = engine.captureRawScreenshot("subtitles")
                if (bitmap != null) {
                    out.outputStream().use { o ->
                        bitmap.compress(Bitmap.CompressFormat.JPEG, 90, o)
                    }
                    bitmap.recycle()
                    dir.listFiles()?.forEach { if (it != out) runCatching { it.delete() } }
                    mainHandler.post { result.success(out.absolutePath) }
                } else {
                    mainHandler.post { result.success(null) }
                }
            } catch (_: Exception) {
                runCatching { out.delete() }
                mainHandler.post { result.success(null) }
            }
        }.start()
    }

    /** Saves the current video frame (subtitles included) as PNG into Pictures/Maku. */
    private fun takeScreenshot(result: MethodChannel.Result) {
        val engine = mpvEngine
        if (engine == null) {
            result.error("no_engine", "Player is not ready", null)
            return
        }
        Thread {
            try {
                val bitmap = engine.captureRawScreenshot("subtitles")
                    ?: throw IllegalStateException("mpv screenshot failed")
                val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
                val name = "Maku_$stamp.png"
                val saved = saveBitmapToGallery(bitmap, name)
                bitmap.recycle()
                mainHandler.post { result.success(saved) }
            } catch (e: Exception) {
                mainHandler.post { result.error("screenshot_failed", e.message ?: "$e", null) }
            }
        }.start()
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
