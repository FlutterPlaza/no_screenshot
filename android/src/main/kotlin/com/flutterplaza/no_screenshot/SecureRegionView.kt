package com.flutterplaza.no_screenshot

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.PorterDuff
import android.util.Log
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.nio.ByteBuffer

const val SECURE_REGION_VIEW_TYPE = "com.flutterplaza.no_screenshot/secure_region"

/** Largest width or height accepted for a copy, in pixels. */
private const val MAXIMUM_DIMENSION = 16_384

/** Creates the native views behind the Dart `SecureRegion` widget. */
internal class SecureRegionViewFactory(private val messenger: BinaryMessenger) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val background = ((args as? Map<*, *>)?.get("background") as? Number)?.toInt()
        return SecureRegionView(context, viewId, messenger, background ?: Color.TRANSPARENT)
    }
}

/**
 * Shows the pixels Dart sends for one `SecureRegion` on a secure surface.
 *
 * A `SurfaceView` is the only view Android lets an app mark secure on its own:
 * it owns a separate compositor layer, so the rest of the window stays
 * capturable. The surface sits behind the window, which punches a hole for it,
 * so Flutter content drawn above the region still covers it.
 *
 * The hole goes through everything Flutter draws behind the region as well.
 * What would show through a transparent surface is not that, but whatever lies
 * behind the window (typically a stale Flutter frame), so the surface is
 * always filled with [background] first.
 */
internal class SecureRegionView(
    context: Context,
    viewId: Int,
    messenger: BinaryMessenger,
    private var background: Int,
) : PlatformView, MethodChannel.MethodCallHandler, SurfaceHolder.Callback {

    private val surfaceView = SurfaceView(context)
    private val channel = MethodChannel(messenger, "$SECURE_REGION_VIEW_TYPE/$viewId")
    private var bitmap: Bitmap? = null

    init {
        // Nothing in the view takes input: touches and the keyboard focus
        // belong to the Flutter widget underneath.
        surfaceView.isFocusable = false
        surfaceView.isFocusableInTouchMode = false
        surfaceView.isClickable = false
        surfaceView.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        // Must be set before the surface is created.
        surfaceView.setSecure(true)
        surfaceView.holder.setFormat(PixelFormat.TRANSLUCENT)
        surfaceView.holder.addCallback(this)
        channel.setMethodCallHandler(this)
    }

    override fun getView(): View = surfaceView

    override fun dispose() {
        channel.setMethodCallHandler(null)
        surfaceView.holder.removeCallback(this)
        bitmap?.recycle()
        bitmap = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "update" -> update(call, result)
            "clear" -> {
                setBackground(call)
                bitmap?.recycle()
                bitmap = null
                draw()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun setBackground(call: MethodCall) {
        call.argument<Number>("background")?.let { background = it.toInt() }
    }

    private fun update(call: MethodCall, result: MethodChannel.Result) {
        val width = call.argument<Int>("width") ?: 0
        val height = call.argument<Int>("height") ?: 0
        val pixels = call.argument<ByteArray>("pixels")
        val byteCount = width.toLong() * height.toLong() * 4L
        if (width !in 1..MAXIMUM_DIMENSION ||
            height !in 1..MAXIMUM_DIMENSION ||
            pixels == null ||
            pixels.size.toLong() < byteCount
        ) {
            result.error("invalid_arguments", "update needs width, height and RGBA pixels", null)
            return
        }
        setBackground(call)
        var target = bitmap
        if (target == null || target.width != width || target.height != height) {
            target?.recycle()
            target = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            bitmap = target
        }
        // Dart sends premultiplied RGBA, which is how ARGB_8888 is stored.
        target!!.copyPixelsFromBuffer(ByteBuffer.wrap(pixels, 0, byteCount.toInt()))
        draw()
        result.success(null)
    }

    private fun draw() {
        val holder = surfaceView.holder
        if (!holder.surface.isValid) return
        val canvas = try {
            holder.lockCanvas()
        } catch (e: RuntimeException) {
            Log.w("NoScreenshot", "Could not draw the secure region", e)
            null
        } ?: return
        try {
            canvas.drawColor(background, PorterDuff.Mode.SRC)
            bitmap?.let { canvas.drawBitmap(it, 0f, 0f, null) }
        } finally {
            holder.unlockCanvasAndPost(canvas)
        }
    }

    // The surface is recreated whenever the app comes back to the foreground.
    override fun surfaceCreated(holder: SurfaceHolder) = draw()

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) =
        draw()

    override fun surfaceDestroyed(holder: SurfaceHolder) {}
}
