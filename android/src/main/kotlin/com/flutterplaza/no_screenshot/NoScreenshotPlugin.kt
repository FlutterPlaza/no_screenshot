package com.flutterplaza.no_screenshot

import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.SharedPreferences
import android.database.ContentObserver
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.RenderEffect
import android.graphics.Shader
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.renderscript.Allocation
import android.renderscript.Element
import android.renderscript.RenderScript
import android.renderscript.ScriptIntrinsicBlur
import android.util.Log
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.WindowManager.LayoutParams
import android.widget.FrameLayout
import android.widget.ImageView
import androidx.annotation.NonNull
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import org.json.JSONObject

const val SCREENSHOT_ON_CONST = "screenshotOn"
const val SCREENSHOT_OFF_CONST = "screenshotOff"
const val TOGGLE_SCREENSHOT_CONST = "toggleScreenshot"
const val PREF_NAME = "screenshot_pref"
const val START_SCREENSHOT_LISTENING_CONST = "startScreenshotListening"
const val STOP_SCREENSHOT_LISTENING_CONST = "stopScreenshotListening"
const val SCREENSHOT_PATH = "screenshot_path"
const val PREF_KEY_SCREENSHOT = "is_screenshot_on"
const val SCREENSHOT_TAKEN = "was_screenshot_taken"
const val SET_IMAGE_CONST = "toggleScreenshotWithImage"
const val SET_BLUR_CONST = "toggleScreenshotWithBlur"
const val SET_COLOR_CONST = "toggleScreenshotWithColor"
const val ENABLE_IMAGE_CONST = "screenshotWithImage"
const val ENABLE_BLUR_CONST = "screenshotWithBlur"
const val ENABLE_COLOR_CONST = "screenshotWithColor"
const val OVERLAY_OFF_CONST = "overlayOff"
const val PREF_KEY_IMAGE_OVERLAY = "is_image_overlay_mode_enabled"
const val PREF_KEY_BLUR_OVERLAY = "is_blur_overlay_mode_enabled"
const val PREF_KEY_COLOR_OVERLAY = "is_color_overlay_mode_enabled"
const val PREF_KEY_BLUR_RADIUS = "blur_radius"
const val PREF_KEY_COLOR_VALUE = "color_value"
const val PREF_KEY_INDEPENDENT_PREVENTION = "independent_prevention"
const val IS_SCREEN_RECORDING = "is_screen_recording"
const val START_SCREEN_RECORDING_LISTENING_CONST = "startScreenRecordingListening"
const val STOP_SCREEN_RECORDING_LISTENING_CONST = "stopScreenRecordingListening"
const val SCREENSHOT_METHOD_CHANNEL = "com.flutterplaza.no_screenshot_methods"
const val SCREENSHOT_EVENT_CHANNEL = "com.flutterplaza.no_screenshot_streams"

class NoScreenshotPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware,
    EventChannel.StreamHandler {
    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private lateinit var context: Context
    private var activity: Activity? = null
    private val preferences: SharedPreferences by lazy {
        context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
    }
    private var screenshotObserver: ContentObserver? = null
    private val handler = Handler(Looper.getMainLooper())
    private var eventSink: EventChannel.EventSink? = null
    private var lastSharedPreferencesState: String = ""
    private var hasSharedPreferencesChanged: Boolean = false
    private var isImageOverlayModeEnabled: Boolean = false
    private var isBlurOverlayModeEnabled: Boolean = false
    private var isColorOverlayModeEnabled: Boolean = false
    private var overlayImageView: ImageView? = null
    private var overlayBlurView: View? = null
    private var overlayColorView: View? = null
    private var blurRadius: Float = 30f
    private var colorValue: Int = 0xFF000000.toInt()
    private var independentPrevention: Boolean = false
    private var lifecycleCallbacks: Application.ActivityLifecycleCallbacks? = null
    private var isScreenRecording: Boolean = false
    private var isRecordingListening: Boolean = false
    private var screenCaptureCallback: Any? = null
    private var screenRecordingCallback: Any? = null

    override fun onAttachedToEngine(@NonNull flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        context = flutterPluginBinding.applicationContext

        methodChannel =
            MethodChannel(flutterPluginBinding.binaryMessenger, SCREENSHOT_METHOD_CHANNEL)
        methodChannel.setMethodCallHandler(this)

        eventChannel = EventChannel(flutterPluginBinding.binaryMessenger, SCREENSHOT_EVENT_CHANNEL)
        eventChannel.setStreamHandler(this)

        flutterPluginBinding.platformViewRegistry.registerViewFactory(
            SECURE_REGION_VIEW_TYPE,
            SecureRegionViewFactory(flutterPluginBinding.binaryMessenger)
        )

        initScreenshotObserver()
        registerLifecycleCallbacks()
    }

    override fun onDetachedFromEngine(@NonNull binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel.setMethodCallHandler(null)
        screenshotObserver?.let { context.contentResolver.unregisterContentObserver(it) }
        unregisterLifecycleCallbacks()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        restoreScreenshotState()
        if (isRecordingListening) {
            registerScreenRecordingCallbacks()
        }
    }

    override fun onDetachedFromActivityForConfigChanges() {
        unregisterScreenRecordingCallbacks()
        removeImageOverlay()
        removeBlurOverlay()
        removeColorOverlay()
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
        restoreScreenshotState()
        if (isRecordingListening) {
            registerScreenRecordingCallbacks()
        }
    }

    override fun onDetachedFromActivity() {
        unregisterScreenRecordingCallbacks()
        removeImageOverlay()
        removeBlurOverlay()
        removeColorOverlay()
        activity = null
    }

    override fun onMethodCall(@NonNull call: MethodCall, @NonNull result: MethodChannel.Result) {
        when (call.method) {
            SCREENSHOT_ON_CONST -> {
                result.success(screenshotOn().also { updateSharedPreferencesState("") })
            }

            SCREENSHOT_OFF_CONST -> {
                result.success(screenshotOff().also { updateSharedPreferencesState("") })
            }

            TOGGLE_SCREENSHOT_CONST -> {
                toggleScreenshot()
                result.success(true.also { updateSharedPreferencesState("") })
            }

            START_SCREENSHOT_LISTENING_CONST -> {
                startListening()
                result.success("Listening started")
            }

            STOP_SCREENSHOT_LISTENING_CONST -> {
                stopListening()
                result.success("Listening stopped".also { updateSharedPreferencesState("") })
            }

            SET_IMAGE_CONST -> {
                result.success(toggleScreenshotWithImage())
            }

            SET_BLUR_CONST -> {
                val radius = (call.argument<Double>("radius") ?: 30.0).toFloat()
                result.success(toggleScreenshotWithBlur(radius))
            }

            SET_COLOR_CONST -> {
                val color = call.argument<Int>("color") ?: 0xFF000000.toInt()
                result.success(toggleScreenshotWithColor(color))
            }

            ENABLE_IMAGE_CONST -> {
                result.success(enableImageOverlay())
            }

            ENABLE_BLUR_CONST -> {
                val radius = (call.argument<Double>("radius") ?: 30.0).toFloat()
                result.success(enableBlurOverlay(radius))
            }

            ENABLE_COLOR_CONST -> {
                val color = call.argument<Int>("color") ?: 0xFF000000.toInt()
                result.success(enableColorOverlay(color))
            }

            OVERLAY_OFF_CONST -> {
                result.success(overlayOff())
            }

            START_SCREEN_RECORDING_LISTENING_CONST -> {
                startRecordingListening()
                result.success("Recording listening started")
            }

            STOP_SCREEN_RECORDING_LISTENING_CONST -> {
                stopRecordingListening()
                result.success("Recording listening stopped".also { updateSharedPreferencesState("") })
            }

            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        handler.postDelayed(screenshotStream, 1000)
    }

    override fun onCancel(arguments: Any?) {
        handler.removeCallbacks(screenshotStream)
        eventSink = null
    }

    private fun registerLifecycleCallbacks() {
        val app = context as? Application ?: return
        lifecycleCallbacks = object : Application.ActivityLifecycleCallbacks {
            override fun onActivityPaused(act: Activity) {
                if (act == activity && isImageOverlayModeEnabled) {
                    act.window?.clearFlags(LayoutParams.FLAG_SECURE)
                    showImageOverlay(act)
                } else if (act == activity && isBlurOverlayModeEnabled) {
                    act.window?.clearFlags(LayoutParams.FLAG_SECURE)
                    showBlurOverlay(act)
                } else if (act == activity && isColorOverlayModeEnabled) {
                    act.window?.clearFlags(LayoutParams.FLAG_SECURE)
                    showColorOverlay(act)
                }
            }

            override fun onActivityResumed(act: Activity) {
                if (act == activity && isImageOverlayModeEnabled) {
                    removeImageOverlay()
                    act.window?.addFlags(LayoutParams.FLAG_SECURE)
                } else if (act == activity && isBlurOverlayModeEnabled) {
                    removeBlurOverlay()
                    act.window?.addFlags(LayoutParams.FLAG_SECURE)
                } else if (act == activity && isColorOverlayModeEnabled) {
                    removeColorOverlay()
                    act.window?.addFlags(LayoutParams.FLAG_SECURE)
                }
            }

            override fun onActivityCreated(act: Activity, savedInstanceState: Bundle?) {}
            override fun onActivityStarted(act: Activity) {}
            override fun onActivityStopped(act: Activity) {}
            override fun onActivitySaveInstanceState(act: Activity, outState: Bundle) {
                if (act == activity && isImageOverlayModeEnabled) {
                    showImageOverlay(act)
                } else if (act == activity && isBlurOverlayModeEnabled) {
                    showBlurOverlay(act)
                } else if (act == activity && isColorOverlayModeEnabled) {
                    showColorOverlay(act)
                }
            }
            override fun onActivityDestroyed(act: Activity) {}
        }
        app.registerActivityLifecycleCallbacks(lifecycleCallbacks)
    }

    private fun unregisterLifecycleCallbacks() {
        val app = context as? Application ?: return
        lifecycleCallbacks?.let { app.unregisterActivityLifecycleCallbacks(it) }
        lifecycleCallbacks = null
    }

    private fun showImageOverlay(activity: Activity) {
        if (overlayImageView != null) return
        val resId = activity.resources.getIdentifier("no_screenshot_image", "drawable", activity.packageName)
        if (resId == 0) return
        activity.runOnUiThread {
            val imageView = ImageView(activity).apply {
                setImageResource(resId)
                scaleType = ImageView.ScaleType.CENTER_CROP
                layoutParams = FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT
                )
            }
            (activity.window.decorView as? ViewGroup)?.addView(imageView)
            overlayImageView = imageView
        }
    }

    private fun removeImageOverlay() {
        val imageView = overlayImageView ?: return
        val act = activity
        if (act != null) {
            act.runOnUiThread {
                (imageView.parent as? ViewGroup)?.removeView(imageView)
                overlayImageView = null
            }
        } else {
            (imageView.parent as? ViewGroup)?.removeView(imageView)
            overlayImageView = null
        }
    }

    private fun toggleScreenshotWithImage(): Boolean {
        isImageOverlayModeEnabled = !preferences.getBoolean(PREF_KEY_IMAGE_OVERLAY, false)
        saveImageOverlayState(isImageOverlayModeEnabled)

        if (isImageOverlayModeEnabled) {
            // Deactivate blur and color modes if active (mutual exclusivity)
            if (isBlurOverlayModeEnabled) {
                isBlurOverlayModeEnabled = false
                saveBlurOverlayState(false)
                removeBlurOverlay()
            }
            if (isColorOverlayModeEnabled) {
                isColorOverlayModeEnabled = false
                saveColorOverlayState(false)
                removeColorOverlay()
            }
            applyEffectivePrevention()
        } else {
            applyEffectivePrevention()
            removeImageOverlay()
        }
        updateSharedPreferencesState("")
        return isImageOverlayModeEnabled
    }

    private fun toggleScreenshotWithBlur(radius: Float): Boolean {
        isBlurOverlayModeEnabled = !preferences.getBoolean(PREF_KEY_BLUR_OVERLAY, false)
        blurRadius = radius
        saveBlurOverlayState(isBlurOverlayModeEnabled)
        saveBlurRadius(radius)

        if (isBlurOverlayModeEnabled) {
            // Deactivate image and color modes if active (mutual exclusivity)
            if (isImageOverlayModeEnabled) {
                isImageOverlayModeEnabled = false
                saveImageOverlayState(false)
                removeImageOverlay()
            }
            if (isColorOverlayModeEnabled) {
                isColorOverlayModeEnabled = false
                saveColorOverlayState(false)
                removeColorOverlay()
            }
            applyEffectivePrevention()
        } else {
            applyEffectivePrevention()
            removeBlurOverlay()
        }
        updateSharedPreferencesState("")
        return isBlurOverlayModeEnabled
    }

    @Suppress("DEPRECATION")
    private fun showBlurOverlay(activity: Activity) {
        if (overlayBlurView != null) return
        val decorView = activity.window?.decorView ?: return
        val radius = blurRadius.coerceAtLeast(0.1f)

        if (Build.VERSION.SDK_INT >= 31) {
            // API 31+: GPU blur via RenderEffect on decorView — supports any radius
            activity.runOnUiThread {
                decorView.setRenderEffect(
                    RenderEffect.createBlurEffect(radius, radius, Shader.TileMode.CLAMP)
                )
                overlayBlurView = decorView
            }
        } else if (Build.VERSION.SDK_INT >= 17) {
            // API 17–30: Capture bitmap, blur with RenderScript (max 25f)
            activity.runOnUiThread {
                val width = decorView.width
                val height = decorView.height
                if (width <= 0 || height <= 0) return@runOnUiThread

                val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                val canvas = Canvas(bitmap)
                decorView.draw(canvas)

                val rs = RenderScript.create(activity)
                val input = Allocation.createFromBitmap(rs, bitmap)
                val output = Allocation.createTyped(rs, input.type)
                val script = ScriptIntrinsicBlur.create(rs, Element.U8_4(rs))
                script.setRadius(radius.coerceAtMost(25f))
                script.setInput(input)
                script.forEach(output)
                output.copyTo(bitmap)
                script.destroy()
                input.destroy()
                output.destroy()
                rs.destroy()

                val imageView = ImageView(activity).apply {
                    setImageBitmap(bitmap)
                    scaleType = ImageView.ScaleType.FIT_XY
                    layoutParams = FrameLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.MATCH_PARENT
                    )
                }
                (decorView as? ViewGroup)?.addView(imageView)
                overlayBlurView = imageView
            }
        }
        // API <17: FLAG_SECURE alone prevents app switcher preview; no blur needed.
    }

    private fun removeBlurOverlay() {
        val blurView = overlayBlurView ?: return
        val act = activity
        if (act != null) {
            act.runOnUiThread {
                if (Build.VERSION.SDK_INT >= 31 && blurView === act.window?.decorView) {
                    blurView.setRenderEffect(null)
                } else {
                    (blurView.parent as? ViewGroup)?.removeView(blurView)
                }
                overlayBlurView = null
            }
        } else {
            if (Build.VERSION.SDK_INT >= 31) {
                blurView.setRenderEffect(null)
            } else {
                (blurView.parent as? ViewGroup)?.removeView(blurView)
            }
            overlayBlurView = null
        }
    }

    private fun toggleScreenshotWithColor(color: Int): Boolean {
        isColorOverlayModeEnabled = !preferences.getBoolean(PREF_KEY_COLOR_OVERLAY, false)
        colorValue = color
        saveColorOverlayState(isColorOverlayModeEnabled)
        saveColorValue(color)

        if (isColorOverlayModeEnabled) {
            // Deactivate image and blur modes if active (mutual exclusivity)
            if (isImageOverlayModeEnabled) {
                isImageOverlayModeEnabled = false
                saveImageOverlayState(false)
                removeImageOverlay()
            }
            if (isBlurOverlayModeEnabled) {
                isBlurOverlayModeEnabled = false
                saveBlurOverlayState(false)
                removeBlurOverlay()
            }
            applyEffectivePrevention()
        } else {
            applyEffectivePrevention()
            removeColorOverlay()
        }
        updateSharedPreferencesState("")
        return isColorOverlayModeEnabled
    }

    private fun enableImageOverlay(): Boolean {
        isImageOverlayModeEnabled = true
        saveImageOverlayState(true)
        if (isBlurOverlayModeEnabled) {
            isBlurOverlayModeEnabled = false
            saveBlurOverlayState(false)
            removeBlurOverlay()
        }
        if (isColorOverlayModeEnabled) {
            isColorOverlayModeEnabled = false
            saveColorOverlayState(false)
            removeColorOverlay()
        }
        applyEffectivePrevention()
        updateSharedPreferencesState("")
        return true
    }

    private fun enableBlurOverlay(radius: Float): Boolean {
        isBlurOverlayModeEnabled = true
        blurRadius = radius
        saveBlurOverlayState(true)
        saveBlurRadius(radius)
        if (isImageOverlayModeEnabled) {
            isImageOverlayModeEnabled = false
            saveImageOverlayState(false)
            removeImageOverlay()
        }
        if (isColorOverlayModeEnabled) {
            isColorOverlayModeEnabled = false
            saveColorOverlayState(false)
            removeColorOverlay()
        }
        applyEffectivePrevention()
        updateSharedPreferencesState("")
        return true
    }

    private fun enableColorOverlay(color: Int): Boolean {
        isColorOverlayModeEnabled = true
        colorValue = color
        saveColorOverlayState(true)
        saveColorValue(color)
        if (isImageOverlayModeEnabled) {
            isImageOverlayModeEnabled = false
            saveImageOverlayState(false)
            removeImageOverlay()
        }
        if (isBlurOverlayModeEnabled) {
            isBlurOverlayModeEnabled = false
            saveBlurOverlayState(false)
            removeBlurOverlay()
        }
        applyEffectivePrevention()
        updateSharedPreferencesState("")
        return true
    }

    // Idempotent counterpart to the enable methods: clears whichever
    // overlay mode is active (they are mutually exclusive) and restores
    // screenshot permission, mirroring the toggle-off branches.
    private fun overlayOff(): Boolean {
        // Pure no-op when no overlay mode is active. Clearing the overlay
        // releases only the overlay's prevention claim — an independent
        // claim held via screenshotOff() keeps FLAG_SECURE applied.
        val hadOverlay = isImageOverlayModeEnabled ||
            isBlurOverlayModeEnabled ||
            isColorOverlayModeEnabled
        if (!hadOverlay) return true

        if (isImageOverlayModeEnabled) {
            isImageOverlayModeEnabled = false
            saveImageOverlayState(false)
            removeImageOverlay()
        }
        if (isBlurOverlayModeEnabled) {
            isBlurOverlayModeEnabled = false
            saveBlurOverlayState(false)
            removeBlurOverlay()
        }
        if (isColorOverlayModeEnabled) {
            isColorOverlayModeEnabled = false
            saveColorOverlayState(false)
            removeColorOverlay()
        }
        applyEffectivePrevention()
        updateSharedPreferencesState("")
        return true
    }

    private fun showColorOverlay(activity: Activity) {
        if (overlayColorView != null) return
        val decorView = activity.window?.decorView ?: return
        activity.runOnUiThread {
            val colorView = View(activity).apply {
                setBackgroundColor(colorValue)
                layoutParams = FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT
                )
            }
            (decorView as? ViewGroup)?.addView(colorView)
            overlayColorView = colorView
        }
    }

    private fun removeColorOverlay() {
        val colorView = overlayColorView ?: return
        val act = activity
        if (act != null) {
            act.runOnUiThread {
                (colorView.parent as? ViewGroup)?.removeView(colorView)
                overlayColorView = null
            }
        } else {
            (colorView.parent as? ViewGroup)?.removeView(colorView)
            overlayColorView = null
        }
    }

    // ── Screen Recording Detection ─────────────────────────────────────
    //
    // API 35+ (Android 15): WindowManager.addScreenRecordingCallback
    //   → true start/stop detection via SCREEN_RECORDING_STATE_VISIBLE / _NOT_VISIBLE
    // API 34  (Android 14): Activity.ScreenCaptureCallback
    //   → fires on screen capture (start only, no stop event)
    // API <34: graceful no-op

    private fun startRecordingListening() {
        if (isRecordingListening) return
        isRecordingListening = true
        registerScreenRecordingCallbacks()
        updateSharedPreferencesState("")
    }

    private fun stopRecordingListening() {
        if (!isRecordingListening) return
        isRecordingListening = false
        unregisterScreenRecordingCallbacks()
        isScreenRecording = false
        updateSharedPreferencesState("")
    }

    private fun registerScreenRecordingCallbacks() {
        if (Build.VERSION.SDK_INT >= 35) {
            registerScreenRecordingCallback()
        } else if (Build.VERSION.SDK_INT >= 34) {
            registerScreenCaptureCallback()
        }
    }

    private fun unregisterScreenRecordingCallbacks() {
        if (Build.VERSION.SDK_INT >= 35) {
            unregisterScreenRecordingCallback()
        }
        if (Build.VERSION.SDK_INT >= 34) {
            unregisterScreenCaptureCallback()
        }
    }

    @Suppress("NewApi")
    private fun registerScreenRecordingCallback() {
        val act = activity ?: return
        if (screenRecordingCallback != null) return

        val callback = java.util.function.Consumer<Int> { state ->
            val wasRecording = isScreenRecording
            isScreenRecording = (state == WindowManager.SCREEN_RECORDING_STATE_VISIBLE)
            if (isScreenRecording != wasRecording) {
                updateSharedPreferencesState("", System.currentTimeMillis())
            }
        }
        val initialState = act.windowManager.addScreenRecordingCallback(act.mainExecutor, callback)
        screenRecordingCallback = callback
        // Process initial state
        val wasRecording = isScreenRecording
        isScreenRecording = (initialState == WindowManager.SCREEN_RECORDING_STATE_VISIBLE)
        if (isScreenRecording != wasRecording) {
            updateSharedPreferencesState("", System.currentTimeMillis())
        }
    }

    @Suppress("NewApi", "UNCHECKED_CAST")
    private fun unregisterScreenRecordingCallback() {
        val act = activity ?: return
        val callback = screenRecordingCallback as? java.util.function.Consumer<Int> ?: return
        act.windowManager.removeScreenRecordingCallback(callback)
        screenRecordingCallback = null
    }

    private fun registerScreenCaptureCallback() {
        if (Build.VERSION.SDK_INT >= 34) {
            val act = activity ?: return
            if (screenCaptureCallback != null) return

            val callback = Activity.ScreenCaptureCallback {
                isScreenRecording = true
                updateSharedPreferencesState("", System.currentTimeMillis())
            }
            act.registerScreenCaptureCallback(act.mainExecutor, callback)
            screenCaptureCallback = callback
        }
    }

    private fun unregisterScreenCaptureCallback() {
        if (Build.VERSION.SDK_INT >= 34) {
            val act = activity ?: return
            val callback = screenCaptureCallback as? Activity.ScreenCaptureCallback ?: return
            act.unregisterScreenCaptureCallback(callback)
            screenCaptureCallback = null
        }
    }

    private fun initScreenshotObserver() {
        screenshotObserver = object : ContentObserver(Handler()) {
            override fun onChange(selfChange: Boolean, uri: Uri?) {
                super.onChange(selfChange, uri)
                uri?.let {
                    if (it.toString()
                            .contains(MediaStore.Images.Media.EXTERNAL_CONTENT_URI.toString())
                    ) {
                        Log.d("ScreenshotProtection", "Screenshot detected")
                        var timestampMs = System.currentTimeMillis()
                        var displayName = ""
                        try {
                            val projection = arrayOf(
                                MediaStore.Images.Media.DATE_ADDED,
                                MediaStore.Images.Media.DISPLAY_NAME
                            )
                            context.contentResolver.query(it, projection, null, null, null)?.use { cursor ->
                                if (cursor.moveToFirst()) {
                                    val dateIdx = cursor.getColumnIndex(MediaStore.Images.Media.DATE_ADDED)
                                    if (dateIdx >= 0) {
                                        val dateAdded = cursor.getLong(dateIdx)
                                        if (dateAdded > 0) timestampMs = dateAdded * 1000
                                    }
                                    val nameIdx = cursor.getColumnIndex(MediaStore.Images.Media.DISPLAY_NAME)
                                    if (nameIdx >= 0) {
                                        displayName = cursor.getString(nameIdx) ?: ""
                                    }
                                }
                            }
                        } catch (_: Exception) {
                            // Query may fail due to permissions; fall back to defaults.
                        }
                        updateSharedPreferencesState(it.path ?: "", timestampMs, displayName)
                    }
                }
            }
        }
    }

    private fun startListening() {
        screenshotObserver?.let {
            context.contentResolver.registerContentObserver(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                true,
                it
            )
        }
    }

    private fun stopListening() {
        screenshotObserver?.let { context.contentResolver.unregisterContentObserver(it) }
    }

    // ── Prevention claims ───────────────────────────────────────────────
    // Prevention is tracked as two separate claims: the plain
    // screenshotOff()/screenshotOn() pair owns `independentPrevention`,
    // and an active overlay mode is its own claim. FLAG_SECURE is applied
    // while EITHER claim is held, so releasing one claim never drops
    // protection the other still demands.

    private fun overlayClaim(): Boolean =
        isImageOverlayModeEnabled || isBlurOverlayModeEnabled || isColorOverlayModeEnabled

    private fun applyEffectivePrevention(): Boolean = try {
        val effective = independentPrevention || overlayClaim()
        if (effective) {
            activity?.window?.addFlags(LayoutParams.FLAG_SECURE)
        } else {
            activity?.window?.clearFlags(LayoutParams.FLAG_SECURE)
        }
        saveScreenshotState(effective)
        true
    } catch (e: Exception) {
        false
    }

    private fun screenshotOff(): Boolean {
        independentPrevention = true
        saveIndependentPrevention(true)
        return applyEffectivePrevention()
    }

    private fun screenshotOn(): Boolean {
        independentPrevention = false
        saveIndependentPrevention(false)
        return applyEffectivePrevention()
    }

    private fun toggleScreenshot() {
        if (independentPrevention) screenshotOn() else screenshotOff()
    }

    private fun saveScreenshotState(isSecure: Boolean) {
        Executors.newSingleThreadExecutor().execute {
            preferences.edit().putBoolean(PREF_KEY_SCREENSHOT, isSecure).apply()
        }
    }

    private fun saveImageOverlayState(enabled: Boolean) {
        Executors.newSingleThreadExecutor().execute {
            preferences.edit().putBoolean(PREF_KEY_IMAGE_OVERLAY, enabled).apply()
        }
    }

    private fun saveBlurOverlayState(enabled: Boolean) {
        Executors.newSingleThreadExecutor().execute {
            preferences.edit().putBoolean(PREF_KEY_BLUR_OVERLAY, enabled).apply()
        }
    }

    private fun saveBlurRadius(radius: Float) {
        Executors.newSingleThreadExecutor().execute {
            preferences.edit().putFloat(PREF_KEY_BLUR_RADIUS, radius).apply()
        }
    }

    private fun saveColorOverlayState(enabled: Boolean) {
        Executors.newSingleThreadExecutor().execute {
            preferences.edit().putBoolean(PREF_KEY_COLOR_OVERLAY, enabled).apply()
        }
    }

    private fun saveColorValue(color: Int) {
        Executors.newSingleThreadExecutor().execute {
            preferences.edit().putInt(PREF_KEY_COLOR_VALUE, color).apply()
        }
    }

    private fun saveIndependentPrevention(enabled: Boolean) {
        Executors.newSingleThreadExecutor().execute {
            preferences.edit().putBoolean(PREF_KEY_INDEPENDENT_PREVENTION, enabled).apply()
        }
    }

    private fun restoreScreenshotState() {
        Executors.newSingleThreadExecutor().execute {
            val isSecure = preferences.getBoolean(PREF_KEY_SCREENSHOT, false)
            isImageOverlayModeEnabled = preferences.getBoolean(PREF_KEY_IMAGE_OVERLAY, false)
            isBlurOverlayModeEnabled = preferences.getBoolean(PREF_KEY_BLUR_OVERLAY, false)
            isColorOverlayModeEnabled = preferences.getBoolean(PREF_KEY_COLOR_OVERLAY, false)
            blurRadius = preferences.getFloat(PREF_KEY_BLUR_RADIUS, 30f)
            colorValue = preferences.getInt(PREF_KEY_COLOR_VALUE, 0xFF000000.toInt())
            independentPrevention = if (preferences.contains(PREF_KEY_INDEPENDENT_PREVENTION)) {
                preferences.getBoolean(PREF_KEY_INDEPENDENT_PREVENTION, false)
            } else {
                // Migrate from versions that persisted only the effective
                // state: prevention held without an overlay was independent.
                // Persist immediately so migration is one-shot — otherwise a
                // later overlay enable + re-attach would re-migrate against
                // the overlay flag and silently drop the claim (fail-open).
                val migrated = isSecure && !overlayClaim()
                preferences.edit().putBoolean(PREF_KEY_INDEPENDENT_PREVENTION, migrated).apply()
                migrated
            }

            activity?.runOnUiThread {
                applyEffectivePrevention()
            }
        }
    }

    private fun updateSharedPreferencesState(screenshotData: String, timestampMs: Long = 0L, sourceApp: String = "") {
        Handler(Looper.getMainLooper()).postDelayed({
            val isSecure =
                (activity?.window?.attributes?.flags ?: 0) and LayoutParams.FLAG_SECURE != 0
            val jsonString = convertMapToJsonString(
                mapOf(
                    PREF_KEY_SCREENSHOT to isSecure,
                    SCREENSHOT_PATH to screenshotData,
                    SCREENSHOT_TAKEN to screenshotData.isNotEmpty(),
                    IS_SCREEN_RECORDING to isScreenRecording,
                    "timestamp" to timestampMs,
                    "source_app" to sourceApp
                )
            )
            if (lastSharedPreferencesState != jsonString) {
                hasSharedPreferencesChanged = true
                lastSharedPreferencesState = jsonString
            }
        }, 100)
    }

    private fun convertMapToJsonString(map: Map<String, Any>): String {
        return JSONObject(map).toString()
    }

    private val screenshotStream = object : Runnable {
        override fun run() {
            if (hasSharedPreferencesChanged) {
                eventSink?.success(lastSharedPreferencesState)
                hasSharedPreferencesChanged = false
            }
            handler.postDelayed(this, 1000)
        }
    }
}
