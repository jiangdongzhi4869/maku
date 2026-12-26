package io.github.jiangdongzhi4869.maku

import android.Manifest
import android.app.AppOpsManager
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.drawable.Icon
import android.hardware.display.DisplayManager
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Log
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
import java.util.concurrent.Executors
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {

    private var channel: MethodChannel? = null
    private var mpvEngine: MpvEngine? = null
    private var playerSession: PlayerSession? = null

    // All mpv / Vulkan renderer calls run on one serial worker thread so the
    // UI thread never blocks (subtitle extraction, renderer rebuild) and the
    // renderer lifecycle stays ordered with mpv calls (FIFO per page).
    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "maku-session").apply { isDaemon = true }
    }
    private val screenshotExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "maku-screenshot").apply { isDaemon = true }
    }
    private var textureGeneration = 0
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingSubtitleResult: MethodChannel.Result? = null
    private var subtitlePickerOrientation: Int? = null
    private var pendingFontResult: MethodChannel.Result? = null
    private var pendingDeleteResult: MethodChannel.Result? = null
    private var pendingDeleteUri: Uri? = null
    private var pendingDeletePath: String? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val prefs by lazy { getSharedPreferences("maku", MODE_PRIVATE) }

    /** Network source credentials and network history URLs are encrypted at rest. */
    private fun isEncryptedPrefKey(key: String): Boolean =
        key == "network" || key == "networkHistory"

    /** Preference keys the Flutter side is allowed to read/write via the channel. */
    private val allowedPrefKeys = setOf(
        "settings", "history", "networkHistory", "library", "network", "featureBannerDismissed",
    )

    // Brightness: a window-level override on the player window only, as a
    // user-facing percentage (0..100). System brightness, auto-brightness mode
    // and WRITE_SETTINGS are never touched; the override disappears with the
    // window automatically.
    private var windowBrightnessPercent: Double? = null

    // Fractional accumulator for smooth system media volume dragging.
    private var volumeAccum: Float = Float.NaN

    // Video is rendered into a Flutter texture (SurfaceTexture) rather than a
    // platform SurfaceView, like Reex: the Flutter compositor scales it during
    // rotations and PiP resizes without recreating native surfaces.
    private var textureRegistry: TextureRegistry? = null
    private var videoTextureEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var videoTextureSurface: Surface? = null

    // System PiP state: whether the activity is currently in PiP, and whether
    // the user closed the PiP window with its X button.
    private var pipActive = false
    // Set by the player page while a video is actually playing; leaving the
    // app (Home / recents gesture, or dismissing an OEM floating window)
    // pauses playback instead of continuing in the background.
    private var playbackActive = false
    private var pipCloseHandling = false
    private var pipPlaybackStopped = false
    private var pipCloseReceiverRegistered = false
    private var activityResumed = false
    private var pipExitCheckPending = false
    private val pipCloseReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == ACTION_PIP_CLOSE) handlePipCloseRequest()
        }
    }
    private val pipCloseFinishTask = Runnable {
        stopPlaybackForPipClose()
        finishFromPip()
    }
    private val pipExitCheckTask = Runnable { checkPipExitWithoutResume() }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MakuLog.init(applicationContext)
        val engine = MpvEngine(applicationContext)
        mpvEngine = engine
        val session = PlayerSession(applicationContext, engine)
        playerSession = session

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "maku/mpv")
        this.channel = channel
        textureRegistry = flutterEngine.renderer

        engine.onProperty = { name, value ->
            // Subtitle layer clock: mpv media time drives libass rendering.
            if (name == "time-pos" && value is Number) session.setMediaTime(value.toDouble())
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
                "init" -> runOnWorker(result, "mpv_init_failed") {
                    engine.ensureInit()
                    null
                }
                "load" -> {
                    val path = call.argument<String>("path")!!
                    val userAgent = call.argument<String>("userAgent") ?: ""
                    val referrer = call.argument<String>("referrer") ?: ""
                    runOnWorker(result, "load_failed") {
                        engine.load(path, userAgent, referrer)
                        null
                    }
                }
                "setPause" -> {
                    val pause = call.argument<Boolean>("pause")!!
                    runOnWorker(result, "pause_failed") {
                        engine.setPause(pause)
                        null
                    }
                }
                "seek" -> {
                    val position = call.argument<Double>("position")!!
                    runOnWorker(result, "seek_failed") {
                        engine.seek(position)
                        null
                    }
                }
                "command" -> {
                    val args = call.argument<List<String>>("args")!!
                    runOnWorker(result, "command_failed") {
                        engine.command(args)
                        null
                    }
                }
                "setProperty" -> {
                    val name = call.argument<String>("name")!!
                    val value = call.argument<String>("value")!!
                    runOnWorker(result, "set_property_failed") {
                        engine.setProperty(name, value)
                        null
                    }
                }
                "getTracks" -> runOnWorker(result, "tracks_failed") { engine.getTracks() }
                "getVideoInfo" -> runOnWorker(result, "video_info_failed") { engine.getVideoInfo() }
                "mirrorShader" -> runOnWorker(result, "mirror_shader_failed") {
                    engine.mirrorShaderPath()
                }
                "anime4kShaders" -> runOnWorker(result, "anime4k_shaders_failed") {
                    engine.anime4kShaderPaths()
                }
                "setInterpolation" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    runOnWorker(result, "interp_failed") { session.setInterpolation(enabled) }
                }
                "setInterpolationFullSize" -> {
                    val fullSize = call.argument<Boolean>("fullSize") ?: false
                    runOnWorker(result, "interp_size_failed") {
                        session.setInterpolationFullSize(fullSize)
                    }
                }
                "setSubtitleSource" -> {
                    val videoPath = call.argument<String>("videoPath")
                    val externalPath = call.argument<String>("externalPath")
                    val trackTitle = call.argument<String>("trackTitle")
                    val trackLang = call.argument<String>("trackLang")
                    val codec = call.argument<String>("codec")
                    val assIndex = call.argument<Int>("assIndex") ?: -1
                    runOnWorker(result, "subtitle_source_failed") {
                        session.setSubtitleSource(
                            videoPath, externalPath, trackTitle, trackLang, codec, assIndex,
                        )
                    }
                }
                "setSubtitleDelay" -> {
                    val seconds = call.argument<Double>("seconds") ?: 0.0
                    runOnWorker(result, "subtitle_delay_failed") {
                        session.setSubtitleDelay(seconds)
                        null
                    }
                }
                "getStats" -> runOnWorker(result, "stats_failed") {
                    // Piggyback on the 500 ms stats poll to pull the native
                    // renderer / subtitle log ring into the in-app log store.
                    MakuLog.drainNativeLogs()
                    session.getStats()
                }
                "getLogs" -> {
                    MakuLog.drainNativeLogs()
                    result.success(MakuLog.snapshot())
                }
                "clearLogs" -> {
                    VulkanBridge.drainNativeLogs() // discard buffered native lines
                    MakuLog.clear()
                    result.success(null)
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
                            Log.w("maku-smb", "list failed: $url", e)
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
                        Log.w("maku-smb", "playUrl failed", e)
                        result.error("smb_error", e.message ?: "$e", null)
                    }
                }
                "smbClear" -> {
                    SmbSupport.clearTargets()
                    result.success(null)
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
                "permissionStatus" -> {
                    val status = mapOf(
                        "video" to hasVideoPermission(),
                        "pip" to hasPipPermission(),
                        "allFiles" to hasAllFilesAccess(),
                        "localNetwork" to hasLocalNetworkPermission(),
                    )
                    android.util.Log.i("maku", "permissionStatus $status")
                    result.success(status)
                }
                "openPermissionSetting" -> openPermissionSetting(
                    call.argument<String>("which") ?: "",
                    result,
                )
                "hasLocalNetworkPermission" -> result.success(hasLocalNetworkPermission())
                "requestLocalNetworkPermission" -> requestLocalNetworkPermission(result)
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
                    playbackActive = false
                    teardownPlaybackAsync()
                    result.success(null)
                }
                "setPlaybackActive" -> {
                    playbackActive = call.argument<Boolean>("active") ?: false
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
                            if (!ok) {
                                val mediaUri = VideoStore.findMediaUri(applicationContext, path)
                                if (mediaUri != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                                    mainHandler.post { requestMediaDelete(mediaUri, path, result) }
                                    return@Thread
                                }
                            }
                            mainHandler.post { result.success(ok) }
                        } catch (e: Exception) {
                            mainHandler.post { result.error("delete_failed", e.message ?: "$e", null) }
                        }
                    }.start()
                }
                "hasAllFilesAccess" -> result.success(hasAllFilesAccess())
                "requestAllFilesAccess" -> {
                    requestAllFilesAccessSetting()
                    result.success(null)
                }
                "pickSubtitle" -> pickSubtitle(result)
                "pickFontFile" -> pickFontFile(result)
                "openUrl" -> {
                    val url = call.argument<String>("url") ?: ""
                    val uri = Uri.parse(url)
                    val scheme = uri.scheme?.lowercase()
                    if (scheme != "http" && scheme != "https") {
                        result.error("open_url_failed", "Unsupported URL scheme", null)
                    } else {
                        try {
                            startActivity(Intent(Intent.ACTION_VIEW, uri))
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("open_url_failed", e.message, null)
                        }
                    }
                }
                "enterPip" -> enterPip(
                    call.argument<Int>("width") ?: 16,
                    call.argument<Int>("height") ?: 9,
                    result,
                )
                "screenshot" -> takeScreenshot(result)
                "screenshotDir" -> result.success(Screenshots.dir(this).absolutePath)
                "listScreenshots" -> Screenshots.listAsync(applicationContext, result)
                "deleteScreenshots" -> {
                    val raw = call.argument<List<*>>("items") ?: emptyList<Any>()
                    val specs = raw.mapNotNull { item ->
                        val m = item as? Map<*, *> ?: return@mapNotNull null
                        mapOf(
                            "uri" to (m["uri"] as? String ?: ""),
                            "path" to (m["path"] as? String ?: ""),
                            "name" to (m["name"] as? String ?: ""),
                        )
                    }
                    Screenshots.deleteAsync(applicationContext, specs, result)
                }
                "captureCover" -> captureCover(result)
                "saveHistoryThumbnail" -> saveHistoryThumbnail(
                    call.argument<String>("key") ?: "",
                    result,
                )
                "storageGet" -> {
                    val key = call.argument<String>("key") ?: ""
                    if (key !in allowedPrefKeys) {
                        Log.w("maku", "storageGet: rejected unknown key '$key'")
                        result.error("bad_key", "unknown storage key", null)
                    } else {
                        val raw = prefs.getString(key, null)
                        if (isEncryptedPrefKey(key) && raw != null) {
                            if (SecretStore.isEncrypted(raw)) {
                                result.success(SecretStore.decrypt(raw) ?: raw)
                            } else {
                                // Migrate legacy plaintext network/history JSON to encrypted-at-rest.
                                if (raw.isNotEmpty()) {
                                    SecretStore.encrypt(raw)?.let { enc ->
                                        prefs.edit().putString(key, enc).apply()
                                    }
                                }
                                result.success(raw)
                            }
                        } else {
                            result.success(raw)
                        }
                    }
                }
                "storageSet" -> {
                    val key = call.argument<String>("key") ?: ""
                    if (key !in allowedPrefKeys) {
                        Log.w("maku", "storageSet: rejected unknown key '$key'")
                        result.error("bad_key", "unknown storage key", null)
                    } else {
                        val value = call.argument<String>("value")
                        val stored = if (isEncryptedPrefKey(key) && value != null) {
                            SecretStore.encrypt(value) ?: value
                        } else {
                            value
                        }
                        prefs.edit().putString(key, stored).apply()
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        flutterEngine.platformViewsController.registry.registerViewFactory(
            "maku/mpv_view",
            MpvViewFactory(engine),
        )
    }

    /**
     * Asks the system to confirm deleting a media item this app does not own
     * (Android 11+); the result comes back through onActivityResult.
     */
    private fun requestMediaDelete(uri: Uri, path: String, result: MethodChannel.Result) {
        if (pendingDeleteResult != null) {
            result.error("busy", "A delete request is already open", null)
            return
        }
        try {
            val sender = MediaStore.createDeleteRequest(contentResolver, listOf(uri)).intentSender
            pendingDeleteResult = result
            pendingDeleteUri = uri
            pendingDeletePath = path
            @Suppress("DEPRECATION")
            startIntentSenderForResult(sender, REQUEST_DELETE_VIDEO, null, 0, 0, 0)
        } catch (e: Exception) {
            pendingDeleteResult = null
            pendingDeleteUri = null
            pendingDeletePath = null
            result.error("delete_failed", e.message ?: "$e", null)
        }
    }

    /** Runs [block] on the serial session worker and replies to Flutter on the main thread. */
    private fun runOnWorker(
        result: MethodChannel.Result,
        errorCode: String,
        block: () -> Any?,
    ) {
        worker.execute {
            try {
                val value = block()
                mainHandler.post { result.success(value) }
            } catch (t: Throwable) {
                android.util.Log.e("maku", "$errorCode: $t")
                mainHandler.post { result.error(errorCode, t.message ?: "$t", null) }
            }
        }
    }

    // minSdk 35: READ_MEDIA_VIDEO is always available.
    private fun videoPermission(): String = Manifest.permission.READ_MEDIA_VIDEO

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
        } else if (requestCode == REQUEST_BANNER_VIDEO_PERMISSION) {
            pendingBannerPermResults.remove(REQUEST_BANNER_VIDEO_PERMISSION)?.success(null)
        } else if (requestCode == REQUEST_LOCAL_NETWORK_PERMISSION) {
            val result = pendingLocalNetworkResult
            pendingLocalNetworkResult = null
            result?.success(hasLocalNetworkPermission())
        } else if (requestCode == REQUEST_BANNER_LOCAL_NETWORK) {
            pendingBannerPermResults.remove(REQUEST_BANNER_LOCAL_NETWORK)?.success(null)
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
        if (requestCode == REQUEST_DELETE_VIDEO) {
            val result = pendingDeleteResult
            val uri = pendingDeleteUri
            val path = pendingDeletePath
            pendingDeleteResult = null
            pendingDeleteUri = null
            pendingDeletePath = null
            if (result == null) return
            if (resultCode == RESULT_OK && uri != null && path != null) {
                Thread {
                    val ok = try {
                        VideoStore.deleteMediaUri(applicationContext, uri, path)
                    } catch (_: Exception) {
                        false
                    }
                    mainHandler.post { result.success(ok) }
                }.start()
            } else {
                result.success(false)
            }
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
        if (name.isBlank() || name == "." || name == "..") name = "subtitle"
        val dir = File(cacheDir, "subs").apply { mkdirs() }
        val out = File(dir, name)
        val input = contentResolver.openInputStream(uri)
            ?: throw IllegalStateException("Cannot open selected file")
        input.use { ins -> out.outputStream().use { outs -> ins.copyTo(outs) } }
        return out.absolutePath
    }

    // ---- window brightness & media volume ----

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

    /**
     * Current brightness percentage (0..100): the active window override, or
     * the current system brightness (read-only) as the player's starting value.
     */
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
     * Applies a window-level brightness override to the current (player)
     * window only. System brightness and auto-brightness mode are untouched;
     * the override disappears automatically when this window leaves.
     */
    private fun setBrightnessPercent(percent: Double): Map<String, Any> {
        val p = percent.coerceIn(0.0, 100.0)
        applyWindowBrightness(p)
        windowBrightnessPercent = p
        return mapOf("system" to false, "percent" to p)
    }

    /**
     * Window brightness override. Uses the percentage unit where the platform
     * supports it, otherwise converts the gamma percentage to linear raw
     * window brightness.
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

    /** Clears the window override so system brightness applies again. */
    private fun resetBrightness() {
        windowBrightnessPercent = null
        clearWindowBrightnessOverride()
    }

    private fun hasVideoPermission(): Boolean =
        checkSelfPermission(videoPermission()) == PackageManager.PERMISSION_GRANTED

    private fun hasAllFilesAccess(): Boolean = Environment.isExternalStorageManager()

    private fun requestAllFilesAccessSetting() {
        try {
            startActivity(
                Intent(
                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                    Uri.parse("package:$packageName"),
                )
            )
        } catch (_: Exception) {
            try {
                startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
            } catch (_: Exception) {
            }
        }
    }

    /** Picture-in-picture app-op (allowed by default; some ROMs let users switch it off). */
    private fun hasPipPermission(): Boolean {
        return try {
            val appOps = getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
            @Suppress("DEPRECATION")
            val mode = appOps.checkOpNoThrow(
                AppOpsManager.OPSTR_PICTURE_IN_PICTURE,
                android.os.Process.myUid(),
                packageName,
            )
            mode == AppOpsManager.MODE_ALLOWED || mode == AppOpsManager.MODE_DEFAULT
        } catch (_: Exception) {
            true
        }
    }

    private val pendingBannerPermResults = HashMap<Int, MethodChannel.Result>()
    private var pendingLocalNetworkResult: MethodChannel.Result? = null

    /** Android 17 (API 37) gates LAN traffic behind ACCESS_LOCAL_NETWORK. */
    private fun hasLocalNetworkPermission(): Boolean {
        if (Build.VERSION.SDK_INT < 37) return true
        return checkSelfPermission(Manifest.permission.ACCESS_LOCAL_NETWORK) ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun requestLocalNetworkPermission(result: MethodChannel.Result) {
        if (hasLocalNetworkPermission()) {
            result.success(true)
            return
        }
        if (pendingLocalNetworkResult != null) {
            result.error("busy", "A local network permission request is already open", null)
            return
        }
        pendingLocalNetworkResult = result
        requestPermissions(
            arrayOf(Manifest.permission.ACCESS_LOCAL_NETWORK),
            REQUEST_LOCAL_NETWORK_PERMISSION,
        )
    }

    /** "去开启" buttons of the pending-permissions dialog on the Settings page. */
    private fun openPermissionSetting(which: String, result: MethodChannel.Result) {
        when (which) {
            "video" -> {
                if (hasVideoPermission()) {
                    result.success(null)
                    return
                }
                if (shouldShowRequestPermissionRationale(videoPermission())) {
                    pendingBannerPermResults[REQUEST_BANNER_VIDEO_PERMISSION] = result
                    requestPermissions(arrayOf(videoPermission()), REQUEST_BANNER_VIDEO_PERMISSION)
                } else {
                    // Permanently denied (or never asked): system app settings page.
                    openAppDetailsSettings()
                    result.success(null)
                }
            }
            "allFiles" -> {
                requestAllFilesAccessSetting()
                result.success(null)
            }
            "pip" -> {
                try {
                    // Framework action (not in the public SDK): per-app PiP switch.
                    startActivity(
                        Intent(
                            "android.settings.PICTURE_IN_PICTURE_SETTINGS",
                            Uri.parse("package:$packageName"),
                        )
                    )
                } catch (_: Exception) {
                    openAppDetailsSettings()
                }
                result.success(null)
            }
            "localNetwork" -> {
                if (hasLocalNetworkPermission()) {
                    result.success(null)
                    return
                }
                pendingBannerPermResults[REQUEST_BANNER_LOCAL_NETWORK] = result
                requestPermissions(
                    arrayOf(Manifest.permission.ACCESS_LOCAL_NETWORK),
                    REQUEST_BANNER_LOCAL_NETWORK,
                )
            }
            else -> result.success(null)
        }
    }

    private fun openAppDetailsSettings() {
        try {
            startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
            )
        } catch (_: Exception) {
        }
    }

    private fun audioManager(): AudioManager =
        getSystemService(Context.AUDIO_SERVICE) as AudioManager

    private fun streamMinVolume(am: AudioManager): Int =
        am.getStreamMinVolume(AudioManager.STREAM_MUSIC)

    /** Media stream volume state: index in min..max. */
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

    /** Enters Android picture-in-picture mode with the video's aspect ratio. */
    private fun enterPip(width: Int, height: Int, result: MethodChannel.Result) {
        if (!packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) {
            result.success(false)
            return
        }
        if (isInPictureInPictureMode) {
            result.success(true)
            return
        }
        try {
            val w = if (width > 0) width else 16
            val h = if (height > 0) height else 9
            // Android only accepts aspect ratios roughly within 0.42 .. 2.39.
            val ratio = (w.toDouble() / h.toDouble()).coerceIn(0.42, 2.39)
            val builder = PictureInPictureParams.Builder()
                .setAspectRatio(Rational((ratio * 1000).toInt(), 1000))
            // Custom close action so tapping X goes through us: Flutter can
            // save the exact playback position before playback stops.
            try {
                val closeAction = RemoteAction(
                    Icon.createWithResource(this, R.drawable.ic_pip_close),
                    "关闭",
                    "关闭画中画",
                    pipClosePendingIntent(),
                )
                builder.setCloseAction(closeAction)
            } catch (e: Exception) {
                android.util.Log.i("maku", "setCloseAction failed: $e")
            }
            result.success(enterPictureInPictureMode(builder.build()))
        } catch (e: Exception) {
            result.error("pip_failed", e.message, null)
        }
    }

    private fun pipClosePendingIntent(): PendingIntent {
        val intent = Intent(ACTION_PIP_CLOSE).setPackage(packageName)
        return PendingIntent.getBroadcast(
            this,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun registerPipCloseReceiver() {
        if (pipCloseReceiverRegistered) return
        try {
            val filter = IntentFilter(ACTION_PIP_CLOSE)
            // The close action is delivered through our own PendingIntent, so
            // it arrives with Maku's identity; keep the receiver app-private.
            registerReceiver(pipCloseReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            pipCloseReceiverRegistered = true
        } catch (e: Exception) {
            android.util.Log.i("maku", "registerPipCloseReceiver failed: $e")
        }
    }

    /**
     * The PiP close (X) button was tapped: let Flutter persist the current
     * playback position, then stop playback and close the PiP task.
     */
    private fun handlePipCloseRequest() {
        if (pipCloseHandling) return
        pipCloseHandling = true
        android.util.Log.i("maku", "PiP close requested")
        try {
            channel?.invokeMethod("pipCloseRequested", null)
        } catch (e: Exception) {
            android.util.Log.i("maku", "pipCloseRequested invoke failed: $e")
        }
        // Give Dart a moment to write the playback history before we finish.
        mainHandler.removeCallbacks(pipCloseFinishTask)
        mainHandler.postDelayed(pipCloseFinishTask, 300)
    }

    /**
     * Fallback for ROMs (like HyperOS here) where the PiP close button exits
     * PiP mode without sending our close action: if the activity left PiP and
     * did not come back to the foreground, it was closed from the PiP window.
     */
    private fun checkPipExitWithoutResume() {
        if (!pipExitCheckPending) return
        pipExitCheckPending = false
        if (activityResumed || pipCloseHandling) return
        android.util.Log.i("maku", "PiP closed without returning to foreground")
        handlePipCloseRequest()
    }

    override fun onResume() {
        super.onResume()
        activityResumed = true
        pipExitCheckPending = false
        mainHandler.removeCallbacks(pipExitCheckTask)
    }

    override fun onPause() {
        activityResumed = false
        super.onPause()
    }

    override fun onStop() {
        super.onStop()
        // In Android PiP, onStop with no resume means the PiP window was
        // swiped away / dismissed without our close action: stop playback.
        if (pipActive && !activityResumed && !pipCloseHandling) {
            android.util.Log.i("maku", "PiP dismissed without resume, stopping playback")
            handlePipCloseRequest()
            return
        }
        // Leaving the app while a video is playing (Home / recents gesture,
        // or swiping away an OEM floating window) pauses it. Returning keeps
        // it paused; the user resumes manually.
        if (playbackActive && !pipActive && !pipCloseHandling &&
            !isInPictureInPictureMode &&
            pendingSubtitleResult == null && pendingFontResult == null) {
            android.util.Log.i("maku", "left app while playing: pausing")
            worker.execute {
                try {
                    mpvEngine?.setPause(true)
                } catch (_: Exception) {
                }
            }
            playbackActive = false
        }
    }

    /** Stops mpv / releases the video texture / restores brightness after a PiP close. */
    private fun stopPlaybackForPipClose() {
        if (pipPlaybackStopped) return
        pipPlaybackStopped = true
        android.util.Log.i("maku", "stopping playback after PiP close")
        teardownPlaybackAsync()
        try {
            resetBrightness()
        } catch (_: Exception) {
        }
    }

    private fun finishFromPip() {
        try {
            // Remove the PiP task without bringing the app back to the foreground.
            finishAndRemoveTask()
        } catch (e: Exception) {
            android.util.Log.i("maku", "finishFromPip failed: $e")
        }
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        registerPipCloseReceiver()
    }

    override fun onDestroy() {
        mainHandler.removeCallbacks(pipCloseFinishTask)
        mainHandler.removeCallbacks(pipExitCheckTask)
        if (pipCloseHandling || (pipActive && isFinishing)) {
            // PiP was dismissed without our close action (older Android, swipe
            // away, ...): make sure playback stops as well.
            stopPlaybackForPipClose()
        }
        if (pipCloseReceiverRegistered) {
            try {
                unregisterReceiver(pipCloseReceiver)
            } catch (_: Exception) {
            }
            pipCloseReceiverRegistered = false
        }
        super.onDestroy()
    }

    // ---- texture based video surface (ZeroFG renderer / PiP / rotation stability) ----

    /**
     * Creates the Flutter SurfaceTexture on the main thread, then hands the
     * Surface to the session worker: the native Vulkan renderer (swapchain on
     * this Surface) and the ImageReader feeding mpv are created there, and the
     * reply is only sent once the render path is attached. This keeps
     * createVideoTexture -> init -> load strictly ordered.
     */
    private fun createVideoTexture(width: Int, height: Int, result: MethodChannel.Result) {
        val registry = textureRegistry
        if (registry == null) {
            result.error("no_registry", "Flutter texture registry unavailable", null)
            return
        }
        val w = width.coerceIn(64, 4096)
        val h = height.coerceIn(64, 4096)
        val prevEntry = videoTextureEntry
        val prevSurface = videoTextureSurface
        videoTextureEntry = null
        videoTextureSurface = null
        try {
            val entry = registry.createSurfaceTexture()
            entry.surfaceTexture().setDefaultBufferSize(w, h)
            val surface = Surface(entry.surfaceTexture())
            videoTextureEntry = entry
            videoTextureSurface = surface
            val gen = ++textureGeneration
            val session = playerSession
            worker.execute {
                // Tear down whatever the previous page left attached.
                try {
                    session?.resetSession()
                } catch (t: Throwable) {
                    MakuLog.warn("session", "resetSession: $t")
                }
                if (prevSurface != null || prevEntry != null) {
                    mainHandler.post { releaseTextureObjects(prevSurface, prevEntry) }
                }
                if (gen == textureGeneration && session != null) {
                    try {
                        session.onSurfaceChanged(surface, w, h)
                    } catch (t: Throwable) {
                        MakuLog.error("session", "onSurfaceChanged failed: $t")
                    }
                }
                mainHandler.post { result.success(entry.id()) }
            }
            android.util.Log.i("maku", "createVideoTexture id=${entry.id()} ${w}x$h")
        } catch (e: Exception) {
            releaseTextureObjects(videoTextureSurface, videoTextureEntry)
            videoTextureSurface = null
            videoTextureEntry = null
            result.error("texture_failed", e.message ?: "$e", null)
        }
    }

    private fun resizeVideoTexture(width: Int, height: Int) {
        val entry = videoTextureEntry ?: return
        val surface = videoTextureSurface ?: return
        if (width <= 0 || height <= 0) return
        val w = width.coerceIn(64, 4096)
        val h = height.coerceIn(64, 4096)
        try {
            entry.surfaceTexture().setDefaultBufferSize(w, h)
            val session = playerSession
            worker.execute {
                try {
                    // Rebuilds the renderer / ImageReader at the new video domain size.
                    session?.onSurfaceChanged(surface, w, h)
                    android.util.Log.i("maku", "resizeVideoTexture ${w}x$h applied")
                } catch (t: Throwable) {
                    MakuLog.error("session", "resizeVideoTexture apply failed: $t")
                }
            }
            android.util.Log.i("maku", "resizeVideoTexture ${w}x$h")
        } catch (e: Exception) {
            android.util.Log.i("maku", "resizeVideoTexture failed: $e")
        }
    }

    /** Tears down renderer + mpv on the worker, then frees Surface/Texture on the main thread. */
    private fun teardownPlaybackAsync() {
        val entry = videoTextureEntry
        val surface = videoTextureSurface
        videoTextureEntry = null
        videoTextureSurface = null
        textureGeneration++
        val session = playerSession
        val engine = mpvEngine
        worker.execute {
            // Silence mpv / release audio focus immediately, before the
            // renderer teardown that can take a while.
            try {
                engine?.setPause(true)
            } catch (t: Throwable) {
                MakuLog.warn("session", "mpv pause before teardown: $t")
            }
            try {
                session?.teardown()
            } catch (t: Throwable) {
                MakuLog.warn("session", "session teardown: $t")
            }
            try {
                engine?.release()
            } catch (t: Throwable) {
                MakuLog.warn("session", "mpv release: $t")
            }
            mainHandler.post { releaseTextureObjects(surface, entry) }
        }
    }

    private fun releaseTextureObjects(
        surface: Surface?,
        entry: TextureRegistry.SurfaceTextureEntry?,
    ) {
        try {
            surface?.release()
        } catch (_: Exception) {
        }
        try {
            entry?.release()
        } catch (_: Exception) {
        }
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
        screenshotExecutor.execute {
            var bitmap: Bitmap? = null
            try {
                val bmp = engine.captureRawScreenshot("subtitles")
                bitmap = bmp
                if (bmp != null) {
                    val ok = out.outputStream().use { o ->
                        bmp.compress(Bitmap.CompressFormat.JPEG, 90, o)
                    }
                    if (!ok) throw IllegalStateException("JPEG encode failed")
                    dir.listFiles()?.forEach { if (it != out) runCatching { it.delete() } }
                    mainHandler.post { result.success(out.absolutePath) }
                } else {
                    mainHandler.post { result.success(null) }
                }
            } catch (_: Throwable) {
                runCatching { out.delete() }
                mainHandler.post { result.success(null) }
            } finally {
                bitmap?.let { if (!it.isRecycled) runCatching { it.recycle() } }
            }
        }
    }

    /**
     * Captures the current video frame (without subtitles) into a persistent
     * small JPEG under filesDir/history_thumbs so network playback history can
     * show a real thumbnail. Returns the absolute path, or null on failure.
     */
    private fun saveHistoryThumbnail(key: String, result: MethodChannel.Result) {
        val engine = mpvEngine
        if (engine == null || key.isEmpty()) {
            result.success(null)
            return
        }
        val dir = File(filesDir, "history_thumbs").apply { mkdirs() }
        val digest = java.security.MessageDigest.getInstance("SHA-1")
            .digest(key.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
        val out = File(dir, "$digest.jpg")
        val tmp = File(dir, "$digest.tmp")
        screenshotExecutor.execute {
            var bitmap: Bitmap? = null
            try {
                val bmp = engine.captureRawScreenshot("video")
                bitmap = bmp
                if (bmp == null) {
                    mainHandler.post { result.success(null) }
                    return@execute
                }
                val longest = maxOf(bmp.width, bmp.height)
                val scaled = if (longest > 480) {
                    val s = 480f / longest
                    Bitmap.createScaledBitmap(
                        bmp,
                        (bmp.width * s).roundToInt().coerceAtLeast(1),
                        (bmp.height * s).roundToInt().coerceAtLeast(1),
                        true,
                    )
                } else {
                    bmp
                }
                val ok = try {
                    tmp.outputStream().use { o ->
                        scaled.compress(Bitmap.CompressFormat.JPEG, 82, o)
                    }
                } catch (_: Exception) {
                    false
                }
                if (scaled !== bmp) scaled.recycle()
                if (ok && tmp.length() > 0) {
                    runCatching { if (out.exists()) out.delete() }
                    if (tmp.renameTo(out)) {
                        mainHandler.post { result.success(out.absolutePath) }
                    } else {
                        runCatching { tmp.delete() }
                        mainHandler.post { result.success(null) }
                    }
                } else {
                    runCatching { tmp.delete() }
                    mainHandler.post { result.success(null) }
                }
            } catch (_: Throwable) {
                runCatching { tmp.delete() }
                mainHandler.post { result.success(null) }
            } finally {
                bitmap?.let { if (!it.isRecycled) runCatching { it.recycle() } }
            }
        }
    }

    /** Saves the current video frame (subtitles included) as PNG into Pictures/Maku. */
    private fun takeScreenshot(result: MethodChannel.Result) {
        val engine = mpvEngine
        if (engine == null) {
            result.error("no_engine", "Player is not ready", null)
            return
        }
        screenshotExecutor.execute {
            var bitmap: Bitmap? = null
            try {
                val bmp = engine.captureRawScreenshot("subtitles")
                    ?: throw IllegalStateException("mpv screenshot failed")
                bitmap = bmp
                val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
                val name = "Maku_$stamp.png"
                val saved = saveBitmapToGallery(bmp, name)
                val preview = saveScreenshotPreview(bmp)
                mainHandler.post {
                    result.success(
                        mapOf(
                            "path" to saved.first,
                            "name" to saved.second,
                            "uri" to saved.third,
                            "preview" to (preview?.absolutePath ?: saved.first),
                        )
                    )
                }
            } catch (e: OutOfMemoryError) {
                mainHandler.post { result.error("screenshot_failed", "内存不足，截图失败", null) }
            } catch (e: Exception) {
                mainHandler.post { result.error("screenshot_failed", e.message ?: "$e", null) }
            } finally {
                bitmap?.let { if (!it.isRecycled) runCatching { it.recycle() } }
            }
        }
    }

    /** Small cache JPEG of the shot for the player's thumbnail popup. */
    private fun saveScreenshotPreview(bitmap: Bitmap): File? {
        return try {
            val dir = File(cacheDir, "shot_preview").apply { mkdirs() }
            val out = File(dir, "preview_${System.currentTimeMillis()}.jpg")
            val longest = maxOf(bitmap.width, bitmap.height)
            val scaled = if (longest > 960) {
                val s = 960f / longest
                Bitmap.createScaledBitmap(
                    bitmap,
                    (bitmap.width * s).roundToInt().coerceAtLeast(1),
                    (bitmap.height * s).roundToInt().coerceAtLeast(1),
                    true,
                )
            } else {
                bitmap
            }
            val ok = out.outputStream().use { o ->
                scaled.compress(Bitmap.CompressFormat.JPEG, 88, o)
            }
            if (scaled !== bitmap) scaled.recycle()
            if (!ok) {
                runCatching { out.delete() }
                null
            } else {
                dir.listFiles()?.forEach { if (it != out) runCatching { it.delete() } }
                out
            }
        } catch (_: Exception) {
            null
        }
    }

    /** Saves PNG into Pictures/Maku; returns (absolute path, actual display name, content URI). */
    private fun saveBitmapToGallery(bitmap: Bitmap, name: String): Triple<String, String, String> {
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
        } catch (t: Throwable) {
            runCatching { resolver.delete(uri, null, null) }
            throw t
        }
        // MediaStore may rename on a name collision: read back the actual name.
        var actual = name
        runCatching {
            resolver.query(uri, arrayOf(MediaStore.Images.Media.DISPLAY_NAME), null, null, null)
                ?.use { c -> if (c.moveToFirst()) c.getString(0)?.let { actual = it } }
        }
        val abs = File(Screenshots.dir(this), actual).absolutePath
        return Triple(abs, actual, uri.toString())
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        pipActive = isInPictureInPictureMode
        android.util.Log.i("maku", "onPictureInPictureModeChanged inPip=$isInPictureInPictureMode")
        mainHandler.post {
            channel?.invokeMethod("pipChanged", mapOf("inPip" to isInPictureInPictureMode))
        }
        mainHandler.removeCallbacks(pipExitCheckTask)
        if (isInPictureInPictureMode) {
            pipExitCheckPending = false
        } else {
            // Leaving PiP either expands the player (onResume follows) or
            // closes the PiP window with X (stays in the background).
            pipExitCheckPending = true
            mainHandler.postDelayed(pipExitCheckTask, 300)
        }
    }

    companion object {
        private const val REQUEST_VIDEO_PERMISSION = 4201
        private const val REQUEST_SUBTITLE_PICK = 4202
        private const val REQUEST_FONT_PICK = 4203
        private const val REQUEST_BANNER_VIDEO_PERMISSION = 4204
        private const val REQUEST_LOCAL_NETWORK_PERMISSION = 4205
        private const val REQUEST_BANNER_LOCAL_NETWORK = 4206
        private const val REQUEST_DELETE_VIDEO = 4207
        private const val ACTION_PIP_CLOSE = "io.github.jiangdongzhi4869.maku.action.PIP_CLOSE"
    }
}
