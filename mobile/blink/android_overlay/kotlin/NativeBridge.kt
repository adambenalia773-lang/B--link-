package com.blink.blink

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.util.concurrent.atomic.AtomicInteger

/**
 * Glue between Dart and the native pipelines.
 * Channels: "blink/native" (calls) and event streams "blink/native/video",
 * "blink/native/audio", "blink/native/events".
 *
 * Wire format on the event streams:
 *   video: [key:1][ptsUs:8 big-endian][H.264 Annex-B]
 *   audio: [ptsUs:8 big-endian][AAC frame]
 */
class NativeBridge(private val activity: Activity, engine: FlutterEngine) : MethodChannel.MethodCallHandler {

    companion object {
        private const val REQ_CAPTURE = 7001
        private const val REQ_PERM = 7002
    }

    private val main = Handler(Looper.getMainLooper())
    private val textures: TextureRegistry = engine.renderer

    private var videoSink: EventChannel.EventSink? = null
    private var audioSink: EventChannel.EventSink? = null
    private var eventSink: EventChannel.EventSink? = null

    private var pendingResult: MethodChannel.Result? = null
    private var pendingParams: Map<*, *>? = null

    private var textureEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var decoder: VideoDecoder? = null
    private var player: AudioPlayer? = null

    private val pendingVideo = AtomicInteger(0)
    @Volatile private var waitKey = true

    init {
        val msgr = engine.dartExecutor.binaryMessenger
        MethodChannel(msgr, "blink/native").setMethodCallHandler(this)
        EventChannel(msgr, "blink/native/video").setStreamHandler(sink { videoSink = it })
        EventChannel(msgr, "blink/native/audio").setStreamHandler(sink { audioSink = it })
        EventChannel(msgr, "blink/native/events").setStreamHandler(sink { eventSink = it })

        CaptureService.listener = object : CaptureService.Listener {
            override fun onVideo(data: ByteArray, key: Boolean, ptsUs: Long) {
                // Never let frames pile up between native and Dart: if Dart is
                // behind, drop and wait for the next key frame (P-frames after a
                // gap would not decode).
                if (key) {
                    waitKey = false
                } else if (waitKey || pendingVideo.get() > 3) {
                    if (!waitKey) {
                        waitKey = true
                        CaptureService.instance?.requestKeyFrame()
                    }
                    return
                }
                val msg = ByteArray(9 + data.size)
                msg[0] = if (key) 1 else 0
                for (i in 0 until 8) msg[1 + i] = (ptsUs shr (56 - 8 * i)).toByte()
                System.arraycopy(data, 0, msg, 9, data.size)
                pendingVideo.incrementAndGet()
                main.post {
                    pendingVideo.decrementAndGet()
                    videoSink?.success(msg)
                }
            }

            override fun onAudio(data: ByteArray, ptsUs: Long) {
                val msg = ByteArray(8 + data.size)
                for (i in 0 until 8) msg[i] = (ptsUs shr (56 - 8 * i)).toByte()
                System.arraycopy(data, 0, msg, 8, data.size)
                main.post { audioSink?.success(msg) }
            }

            override fun onAudioConfig(csd: ByteArray) {
                main.post { eventSink?.success(mapOf("type" to "audioConfig", "csd" to csd)) }
            }

            override fun onFormat(w: Int, h: Int, screenW: Int, screenH: Int) {
                waitKey = true
                main.post {
                    eventSink?.success(mapOf("type" to "format", "w" to w, "h" to h, "sw" to screenW, "sh" to screenH))
                }
            }

            override fun onStopped() {
                main.post { eventSink?.success(mapOf("type" to "stopped")) }
            }

            override fun onError(msg: String) {
                main.post { eventSink?.success(mapOf("type" to "error", "msg" to msg)) }
            }
        }
    }

    private fun sink(set: (EventChannel.EventSink?) -> Unit) = object : EventChannel.StreamHandler {
        override fun onListen(arguments: Any?, events: EventChannel.EventSink?) = set(events)
        override fun onCancel(arguments: Any?) = set(null)
    }

    private fun granted(p: String) =
        activity.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            handle(call, result)
        } catch (e: Exception) {
            result.error("native", e.toString(), null)
        }
    }

    private fun num(m: Map<*, *>, k: String): Long = (m[k] as Number).toLong()

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            // ---------------- sender ----------------
            "startCapture" -> {
                if (pendingResult != null) {
                    result.error("busy", "capture request already pending", null)
                    return
                }
                pendingResult = result
                pendingParams = call.arguments as Map<*, *>
                val need = ArrayList<String>()
                if (Build.VERSION.SDK_INT >= 33 && !granted(Manifest.permission.POST_NOTIFICATIONS))
                    need += Manifest.permission.POST_NOTIFICATIONS
                if (pendingParams!!["audio"] == true && !granted(Manifest.permission.RECORD_AUDIO))
                    need += Manifest.permission.RECORD_AUDIO
                if (need.isNotEmpty()) activity.requestPermissions(need.toTypedArray(), REQ_PERM)
                else askConsent()
            }
            "stopCapture" -> { CaptureService.instance?.stop(); result.success(null) }
            "setBitrate" -> {
                CaptureService.instance?.setBitrate((call.arguments as Number).toInt())
                result.success(null)
            }
            "reconfigure" -> {
                val m = call.arguments as Map<*, *>
                CaptureService.instance?.reconfigure(num(m, "maxSide").toInt(), num(m, "fps").toInt(), num(m, "kbps").toInt())
                result.success(null)
            }
            "requestKeyFrame" -> { CaptureService.instance?.requestKeyFrame(); result.success(null) }
            "setAudio" -> { CaptureService.instance?.setAudio(call.arguments == true); result.success(null) }

            // ---------------- accessibility / input ----------------
            "isAccessibilityEnabled" -> result.success(InputAccessibilityService.instance != null)
            "openAccessibilitySettings" -> {
                activity.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                result.success(null)
            }
            "injectInput" -> {
                val list = call.arguments as List<*>
                val arr = IntArray(list.size) { (list[it] as Number).toInt() }
                InputAccessibilityService.instance?.inject(arr)
                result.success(null)
            }

            // ---------------- background reliability ----------------
            "isBatteryUnrestricted" -> {
                val pm = activity.getSystemService(PowerManager::class.java)
                result.success(pm.isIgnoringBatteryOptimizations(activity.packageName))
            }
            "openBatterySettings" -> {
                // Opens the system list; needs no special permission.
                activity.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                result.success(null)
            }

            // ---------------- viewer ----------------
            "createDecoder" -> {
                val e = textureEntry ?: textures.createSurfaceTexture().also { textureEntry = it }
                activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                result.success(e.id())
            }
            "configureVideo" -> {
                val m = call.arguments as Map<*, *>
                val e = textureEntry ?: run { result.error("state", "no texture", null); return }
                decoder?.release()
                decoder = VideoDecoder(e.surfaceTexture()).also { it.configure(num(m, "w").toInt(), num(m, "h").toInt()) }
                result.success(null)
            }
            "feedVideo" -> {
                val m = call.arguments as Map<*, *>
                val ok = decoder?.feed(m["data"] as ByteArray, num(m, "pts")) ?: false
                result.success(ok)
            }
            "configureAudio" -> {
                val m = call.arguments as Map<*, *>
                player?.release()
                player = AudioPlayer().also {
                    it.start(num(m, "sampleRate").toInt(), num(m, "channels").toInt(), m["csd"] as ByteArray)
                }
                result.success(null)
            }
            "feedAudio" -> { player?.feed(call.arguments as ByteArray); result.success(null) }
            "askStorage" -> {
                val p = Manifest.permission.WRITE_EXTERNAL_STORAGE
                if (Build.VERSION.SDK_INT == 29 && !granted(p)) activity.requestPermissions(arrayOf(p), 77)
                result.success(null)
            }
            "releaseDecoder" -> {
                activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                releaseViewer(); result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun askConsent() {
        val mpm = activity.getSystemService(MediaProjectionManager::class.java)
        @Suppress("DEPRECATION")
        activity.startActivityForResult(mpm.createScreenCaptureIntent(), REQ_CAPTURE)
    }

    fun onPermissionResult(requestCode: Int) {
        if (requestCode == REQ_PERM && pendingResult != null) askConsent()
    }

    /** Returns true if the result was ours. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQ_CAPTURE) return false
        val res = pendingResult
        val p = pendingParams
        pendingResult = null
        pendingParams = null
        if (res == null || p == null) return true
        if (resultCode != Activity.RESULT_OK || data == null) {
            res.success(false)
            return true
        }
        val i = Intent(activity, CaptureService::class.java)
            .putExtra(CaptureService.EXTRA_CODE, resultCode)
            .putExtra(CaptureService.EXTRA_DATA, data)
            .putExtra(CaptureService.EXTRA_MAX_SIDE, num(p, "maxSide").toInt())
            .putExtra(CaptureService.EXTRA_FPS, num(p, "fps").toInt())
            .putExtra(CaptureService.EXTRA_KBPS, num(p, "kbps").toInt())
        waitKey = true
        activity.startForegroundService(i)
        res.success(true)
        return true
    }

    private fun releaseViewer() {
        decoder?.release(); decoder = null
        player?.release(); player = null
        textureEntry?.release(); textureEntry = null
    }

    fun dispose() {
        CaptureService.listener = null
        releaseViewer()
    }
}
