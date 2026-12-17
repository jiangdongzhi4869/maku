package io.github.jiangdongzhi4869.maku

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    private var channel: MethodChannel? = null
    private var mpvEngine: MpvEngine? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private val prefs by lazy { getSharedPreferences("maku", MODE_PRIVATE) }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val engine = MpvEngine(applicationContext)
        mpvEngine = engine

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "maku/mpv")
        this.channel = channel

        val mainHandler = Handler(Looper.getMainLooper())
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
                    engine.load(call.argument<String>("path")!!)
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
                "listVideos" -> listVideos(result)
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

    private fun listVideos(result: MethodChannel.Result) {
        val perm = videoPermission()
        if (checkSelfPermission(perm) != PackageManager.PERMISSION_GRANTED) {
            pendingPermissionResult?.success(emptyList<Any>())
            pendingPermissionResult = result
            requestPermissions(arrayOf(perm), REQUEST_VIDEO_PERMISSION)
            return
        }
        result.success(VideoStore.listVideos(this))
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
            result?.success(VideoStore.listVideos(this))
        }
    }

    companion object {
        private const val REQUEST_VIDEO_PERMISSION = 4201
    }
}
