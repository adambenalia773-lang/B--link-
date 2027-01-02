package com.blink.blink

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.content.res.Configuration
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.PowerManager
import android.util.DisplayMetrics
import android.util.Log
import android.view.Display

/**
 * Foreground service that owns the capture pipeline. Running as a foreground
 * service (type mediaProjection) with a partial wake lock and a low-latency
 * Wi-Fi lock is what keeps the stream alive when the app is in the background
 * or the screen turns off.
 */
class CaptureService : Service() {

    interface Listener {
        fun onVideo(data: ByteArray, key: Boolean, ptsUs: Long)
        fun onAudio(data: ByteArray, ptsUs: Long)
        fun onAudioConfig(csd: ByteArray)
        fun onFormat(w: Int, h: Int, screenW: Int, screenH: Int)
        fun onStopped()
        fun onError(msg: String)
    }

    companion object {
        const val EXTRA_CODE = "code"
        const val EXTRA_DATA = "data"
        const val EXTRA_MAX_SIDE = "maxSide"
        const val EXTRA_FPS = "fps"
        const val EXTRA_KBPS = "kbps"
        private const val CHANNEL_ID = "blink_capture"
        private const val NOTIF_ID = 42
        private const val TAG = "BlinkCapture"

        @Volatile var instance: CaptureService? = null
        @Volatile var listener: Listener? = null
    }

    private val thread = HandlerThread("blink-svc").also { it.start() }
    private val handler = Handler(thread.looper)

    private var projection: MediaProjection? = null
    private var vdisplay: VirtualDisplay? = null
    private var venc: VideoEncoder? = null
    private var audio: AudioCapture? = null
    private var wake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null
    private var stopping = false

    private var maxSide = 1280
    private var fps = 30
    private var kbps = 4000
    private var curW = 0
    private var curH = 0

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null) {
            stopSelf()
            return START_NOT_STICKY
        }
        startAsForeground()
        stopping = false
        val code = intent.getIntExtra(EXTRA_CODE, 0)
        val data = readData(intent)
        maxSide = intent.getIntExtra(EXTRA_MAX_SIDE, maxSide)
        fps = intent.getIntExtra(EXTRA_FPS, fps)
        kbps = intent.getIntExtra(EXTRA_KBPS, kbps)
        if (data == null) {
            listener?.onError("no projection data")
            stopSelf()
            return START_NOT_STICKY
        }
        instance = this
        acquireLocks()
        handler.post { startPipeline(code, data) }
        return START_NOT_STICKY
    }

    @Suppress("DEPRECATION")
    private fun readData(intent: Intent): Intent? =
        if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(EXTRA_DATA, Intent::class.java)
        else intent.getParcelableExtra(EXTRA_DATA)

    private fun startAsForeground() {
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, getString(R.string.blink_capture_channel), NotificationManager.IMPORTANCE_LOW)
        )
        val n = Notification.Builder(this, CHANNEL_ID)
            .setContentTitle("B-Link")
            .setContentText(getString(R.string.blink_capture_text))
            .setSmallIcon(android.R.drawable.ic_menu_share)
            .setOngoing(true)
            .build()
        startForeground(NOTIF_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
    }

    private fun acquireLocks() {
        val pm = getSystemService(PowerManager::class.java)
        wake = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "blink:capture").apply {
            setReferenceCounted(false)
            acquire(4 * 60 * 60 * 1000L)
        }
        val wm = applicationContext.getSystemService(WifiManager::class.java)
        wifi = wm.createWifiLock(WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "blink:wifi").apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    private fun startPipeline(code: Int, data: Intent) {
        try {
            val mpm = getSystemService(MediaProjectionManager::class.java)
            val p = mpm.getMediaProjection(code, data)
                ?: error("MediaProjection permission was not granted")
            // Required before createVirtualDisplay on Android 14+.
            p.registerCallback(object : MediaProjection.Callback() {
                override fun onStop() {
                    handler.post { shutdown(true) }
                }
            }, handler)
            projection = p
            buildVideo(force = true)
        } catch (e: Exception) {
            Log.e(TAG, "start", e)
            listener?.onError(e.toString())
            shutdown(true)
        }
    }

    @Suppress("DEPRECATION")
    private fun realMetrics(): DisplayMetrics {
        val dm = getSystemService(DisplayManager::class.java)
        val d = dm.getDisplay(Display.DEFAULT_DISPLAY)
        val m = DisplayMetrics()
        d.getRealMetrics(m)
        return m
    }

    /** (Re)creates the encoder at the current screen size and points the virtual display at it. */
    private fun buildVideo(force: Boolean) {
        val p = projection ?: return
        val m = realMetrics()
        val (w, h) = VideoEncoder.fitSize(m.widthPixels, m.heightPixels, maxSide)
        if (!force && w == curW && h == curH) return
        val enc = VideoEncoder { d, k, t -> listener?.onVideo(d, k, t) }
        enc.start(w, h, fps, kbps)
        val surface = enc.inputSurface!!
        val vd = vdisplay
        if (vd == null) {
            vdisplay = p.createVirtualDisplay(
                "blink", w, h, m.densityDpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, surface, null, handler
            )
        } else {
            vd.resize(w, h, m.densityDpi)
            vd.surface = surface
        }
        val old = venc
        venc = enc
        old?.stop()
        curW = w
        curH = h
        listener?.onFormat(w, h, m.widthPixels, m.heightPixels)
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        handler.post { if (projection != null) buildVideo(force = false) } // rotation
    }

    // ---- calls from NativeBridge (any thread) ----

    fun requestKeyFrame() = handler.post { venc?.requestKeyFrame() }

    fun setBitrate(newKbps: Int) = handler.post {
        kbps = newKbps
        venc?.setBitrate(newKbps)
    }

    fun reconfigure(newMaxSide: Int, newFps: Int, newKbps: Int) = handler.post {
        maxSide = newMaxSide
        fps = newFps
        kbps = newKbps
        try {
            buildVideo(force = true)
        } catch (e: Exception) {
            listener?.onError(e.toString())
        }
    }

    fun setAudio(on: Boolean) = handler.post {
        val p = projection ?: return@post
        if (on && audio == null) {
            if (checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                listener?.onError("audio permission not granted")
                return@post
            }
            try {
                audio = AudioCapture(p, { d, t -> listener?.onAudio(d, t) }, { c -> listener?.onAudioConfig(c) })
                    .also { it.start() }
            } catch (e: Exception) {
                audio = null
                listener?.onError("audio: $e")
            }
        } else if (!on && audio != null) {
            audio?.stop()
            audio = null
        }
    }

    fun stop() = handler.post { shutdown(false) }

    private fun shutdown(notify: Boolean) {
        if (stopping) return
        stopping = true
        try { audio?.stop() } catch (_: Exception) {}
        audio = null
        try { venc?.stop() } catch (_: Exception) {}
        venc = null
        try { vdisplay?.release() } catch (_: Exception) {}
        vdisplay = null
        try { projection?.stop() } catch (_: Exception) {}
        projection = null
        try { wake?.takeIf { it.isHeld }?.release() } catch (_: Exception) {}
        try { wifi?.takeIf { it.isHeld }?.release() } catch (_: Exception) {}
        instance = null
        if (notify) listener?.onStopped()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        if (!stopping) shutdown(true)
        thread.quitSafely()
        super.onDestroy()
    }
}
