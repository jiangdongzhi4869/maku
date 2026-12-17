package io.github.jiangdongzhi4869.maku

import android.content.Context
import android.util.Log
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

class MpvViewFactory(private val engine: MpvEngine) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        MpvPlatformView(context, engine)
}

private class MpvPlatformView(context: Context, private val engine: MpvEngine) :
    PlatformView, SurfaceHolder.Callback {

    private val surfaceView = SurfaceView(context)

    init {
        surfaceView.holder.addCallback(this)
        engine.surfaceView = surfaceView
    }

    override fun getView(): View = surfaceView

    override fun dispose() {
        surfaceView.holder.removeCallback(this)
        if (engine.surfaceView === surfaceView) engine.surfaceView = null
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        Log.i("maku", "surfaceCreated view=${surfaceView.width}x${surfaceView.height}")
        engine.attachSurface(holder.surface)
        engine.setSurfaceSize(surfaceView.width, surfaceView.height)
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        Log.i("maku", "surfaceChanged ${width}x${height}")
        engine.setSurfaceSize(width, height)
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        engine.detachSurface()
    }
}
