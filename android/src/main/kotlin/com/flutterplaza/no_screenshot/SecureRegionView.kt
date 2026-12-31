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
import android.view.ViewGroup
import android.view.ViewTreeObserver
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

/** Largest number of pixels accepted for a copy (64 MiB of RGBA). */
private const val MAXIMUM_PIXELS = 16_777_216L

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
 *
 * The view also tells Dart when Flutter starts and stops drawing it. Dart
 * makes no copy in between: see `_composited` in `secure_region.dart`. What
 * Dart is told has to err on one side only. "Drawn" while Flutter has stopped
 * drawing the view can stop the app. "Not drawn" while it is drawn leaves a
 * region whose child is painted again empty until the next frame Flutter
 * draws with the view in it.
 */
internal class SecureRegionView(
    context: Context,
    viewId: Int,
    messenger: BinaryMessenger,
    private var background: Int,
) : PlatformView, MethodChannel.MethodCallHandler, SurfaceHolder.Callback {

    private val channel = MethodChannel(messenger, "$SECURE_REGION_VIEW_TYPE/$viewId")
    private val surfaceView: SurfaceView = SecureSurface(context)
    private var bitmap: Bitmap? = null

    /** What Dart was last told about Flutter drawing this view. */
    private var composited = false
    private var disposed = false

    /** The view Flutter draws its frames into, and the size it last had. */
    private var flutterView: View? = null
    private var flutterViewWidth = 0
    private var flutterViewHeight = 0

    private val onFlutterViewLayout = View.OnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
        checkFlutterViewSize()
    }
    private val onPreDraw = ViewTreeObserver.OnPreDrawListener {
        checkFlutterViewSize()
        true
    }

    /**
     * The surface, listening for what Flutter does with it.
     *
     * Flutter places every Hybrid Composition view again for each frame it
     * draws with the view in it, from the thread it draws that frame on, and
     * hides the views that a frame leaves out.
     */
    private inner class SecureSurface(context: Context) : SurfaceView(context) {
        override fun setLayoutParams(params: ViewGroup.LayoutParams?) {
            super.setLayoutParams(params)
            placed()
        }

        override fun bringToFront() {
            super.bringToFront()
            placed()
        }

        /**
         * Flutter placed the view for the frame it is drawing.
         *
         * A view outside a window is not told when it is hidden, so it could
         * not take this back for a frame that leaves it out.
         */
        private fun placed() {
            if (isAttachedToWindow) setComposited(true)
        }

        override fun onVisibilityChanged(changedView: View, visibility: Int) {
            super.onVisibilityChanged(changedView, visibility)
            if (visibility != View.VISIBLE) setComposited(false)
        }

        override fun onWindowVisibilityChanged(visibility: Int) {
            super.onWindowVisibilityChanged(visibility)
            if (visibility != View.VISIBLE) setComposited(false)
        }

        override fun onAttachedToWindow() {
            super.onAttachedToWindow()
            viewTreeObserver.addOnPreDrawListener(onPreDraw)
        }

        override fun onDetachedFromWindow() {
            // While the view still knows the window it is leaving.
            viewTreeObserver.removeOnPreDrawListener(onPreDraw)
            super.onDetachedFromWindow()
            setComposited(false)
        }
    }

    private fun setComposited(value: Boolean) {
        if (disposed || composited == value) return
        composited = value
        channel.invokeMethod("composited", value)
    }

    /**
     * Counts a change of size of the Flutter view as Flutter no longer
     * drawing this view, until the next frame places it again.
     *
     * Flutter throws away a frame that was built for a size its view has
     * since lost. Nothing is placed or hidden for such a frame, but it counts
     * like one without this view toward the frames after which Flutter draws
     * on its own thread again. A window that keeps changing size while frames
     * are slow (the edge of a freeform window or a split screen being
     * dragged) can undo the hand-over that way without a frame leaving the
     * view out.
     *
     * Looked at when the Flutter view is laid out, which is how a window
     * changes its size, and in every traversal of the window this view is
     * attached to, for a size that was set in some other way (an animation of
     * the view's bounds does not lay it out).
     */
    private fun checkFlutterViewSize() {
        val view = flutterView ?: return
        if (view.width == flutterViewWidth && view.height == flutterViewHeight) return
        flutterViewWidth = view.width
        flutterViewHeight = view.height
        setComposited(false)
    }

    override fun onFlutterViewAttached(flutterView: View) {
        this.flutterView?.removeOnLayoutChangeListener(onFlutterViewLayout)
        this.flutterView = flutterView
        flutterViewWidth = flutterView.width
        flutterViewHeight = flutterView.height
        flutterView.addOnLayoutChangeListener(onFlutterViewLayout)
    }

    override fun onFlutterViewDetached() {
        flutterView?.removeOnLayoutChangeListener(onFlutterViewLayout)
        flutterView = null
        setComposited(false)
    }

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
        disposed = true
        flutterView?.removeOnLayoutChangeListener(onFlutterViewLayout)
        flutterView = null
        if (surfaceView.isAttachedToWindow) {
            surfaceView.viewTreeObserver.removeOnPreDrawListener(onPreDraw)
        }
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
                finish(result)
            }
            else -> result.notImplemented()
        }
    }

    /** Draws what the view now holds, and tells Dart whether that worked. */
    private fun finish(result: MethodChannel.Result) {
        if (draw()) {
            result.success(null)
        } else {
            result.error(
                "draw_failed",
                "The secure surface could not be drawn on, and shows what it showed before",
                null,
            )
        }
    }

    private fun setBackground(call: MethodCall) {
        call.argument<Number>("background")?.let { background = it.toInt() }
    }

    private fun update(call: MethodCall, result: MethodChannel.Result) {
        val width = call.argument<Int>("width") ?: 0
        val height = call.argument<Int>("height") ?: 0
        val pixels = call.argument<ByteArray>("pixels")
        val pixelCount = width.toLong() * height.toLong()
        val byteCount = pixelCount * 4L
        if (width !in 1..MAXIMUM_DIMENSION ||
            height !in 1..MAXIMUM_DIMENSION ||
            pixelCount > MAXIMUM_PIXELS ||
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
            bitmap = null
            target = try {
                Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            } catch (e: OutOfMemoryError) {
                // The picture from before is gone, and must not stay on screen.
                draw()
                result.error("out_of_memory", "No memory for $width x $height pixels", null)
                return
            }
            bitmap = target
        }
        // Dart sends premultiplied RGBA, which is how ARGB_8888 is stored.
        target.copyPixelsFromBuffer(ByteBuffer.wrap(pixels, 0, byteCount.toInt()))
        finish(result)
    }

    /**
     * Fills the surface with the background and draws the picture, if there
     * is one, over it.
     *
     * Returns false when there is a surface and it could not be drawn on: it
     * still shows what it showed before. Without a surface nothing is showing,
     * and the next one is drawn as soon as it is created.
     */
    private fun draw(): Boolean {
        val holder = surfaceView.holder
        if (!holder.surface.isValid) return true
        val canvas = try {
            holder.lockCanvas()
        } catch (e: RuntimeException) {
            Log.w("NoScreenshot", "Could not draw the secure region", e)
            null
        } ?: return false
        try {
            canvas.drawColor(background, PorterDuff.Mode.SRC)
            bitmap?.let { canvas.drawBitmap(it, 0f, 0f, null) }
        } finally {
            holder.unlockCanvasAndPost(canvas)
        }
        return true
    }

    // The surface is recreated whenever the app comes back to the foreground.
    override fun surfaceCreated(holder: SurfaceHolder) {
        draw()
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        draw()
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {}
}
