package org.blink.app.capture

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.res.Configuration
import android.content.pm.ServiceInfo
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.graphics.drawable.Icon
import android.util.Log
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.os.IBinder
import android.util.DisplayMetrics
import android.view.Surface
import android.view.WindowManager
import org.blink.app.MainActivity
import org.blink.app.RemoteControlAccessibilityService
import java.nio.ByteBuffer
import java.io.File
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

/** Captures Android display frames, encodes H.264, and optionally streams over authenticated BLP. */
class CaptureService : Service() {
    private var projection: MediaProjection? = null
    private var wakeLock: PowerManager.WakeLock? = null
    @Volatile private var virtualDisplay: VirtualDisplay? = null
    @Volatile private var encoder: MediaCodec? = null
    private var inputSurface: Surface? = null
    @Volatile private var activeCaptureWidth = 0
    @Volatile private var activeCaptureHeight = 0
    private var codecThread: HandlerThread? = null
    @Volatile private var codecHandler: Handler? = null
    private var sink: EncodedFrameSink? = null
    private var setupThread: HandlerThread? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val starting = AtomicBoolean(false)
    private val stopping = AtomicBoolean(false)
    private val finalized = AtomicBoolean(false)
    private var encodedFrames = 0L
    private var encodeWindowStartMs = 0L
    private var encodeWindowFrames = 0L
    private var encodeWindowBytes = 0L
    private var adaptiveBitrateController: AdaptiveBitrateController? = null
    private var currentEncoderBitrate = 0
    private var qualityProfile = VideoQualityProfile.BALANCED
    private var audioStreamEnabled = false
    private var audioStreamBitrate = AudioStreamProfile.BALANCED.bitrate
    private var audioEnhancementEnabled = true
    private var recordingEnabled = false
    @Volatile private var audioStreamer: AudioPlaybackStreamer? = null
    @Volatile private var remoteControlEnabled = false
    private var remoteControlThread: HandlerThread? = null
    private var remoteControlHandler: Handler? = null
    @Volatile private var controlWarningShown = false
    private var controlWasAllowed = false
    private val pollRemoteControl = object : Runnable {
        override fun run() {
            val remoteStillAllowed = getSharedPreferences(REMOTE_PREFS, MODE_PRIVATE)
                .getBoolean(REMOTE_PREF_KEY, false)
            val allowed = remoteControlEnabled && remoteStillAllowed
            if (!allowed && controlWasAllowed) {
                RemoteControlAccessibilityService.cancelPendingGesture()
            }
            controlWasAllowed = allowed

            val streaming = sink as? NativeBLinkVideoSink
            // Drain a small bounded batch each tick. This preserves order while
            // allowing 60 Hz mouse movement and keyboard down/up pairs without
            // leaving stale pointer movement queued behind a burst of key events.
            var drained = 0
            while (drained < 8) {
                val command = streaming?.pollControl() ?: break
                drained++
                try {
                    if (allowed && RemoteControlAccessibilityService.isAvailable()) {
                        val touch = RemoteTouchProtocol.decode(command)
                        if (touch != null) {
                            RemoteControlAccessibilityService.dispatchNormalizedTouch(touch)
                        } else {
                            val keyboard = RemoteKeyboardProtocol.decode(command)
                            if (keyboard != null) RemoteControlAccessibilityService.dispatchKeyboard(keyboard)
                        }
                    } else if (allowed && !controlWarningShown) {
                        controlWarningShown = true
                        RemoteControlAccessibilityService.cancelPendingGesture()
                        publishStatus("وصل طلب تحكم، لكن خدمة إمكانية الوصول في B-Link غير مفعّلة على هذا الهاتف.")
                    }
                } finally { command.fill(0) }
            }
            remoteControlHandler?.postDelayed(this, 20L)
        }
    }

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                stopCapture()
                return START_NOT_STICKY
            }
            ACTION_START ->
                if (stopping.get()) publishStatus("جارٍ إنهاء الجلسة السابقة. انتظر لحظة ثم أعد المحاولة.")
                else startCapture(intent)
            else -> stopSelf()
        }
        return START_NOT_STICKY
    }

    private fun startCapture(intent: Intent) {
        if (encoder != null || !starting.compareAndSet(false, true)) return
        val resultCode = intent.getIntExtra(EXTRA_RESULT_CODE, 0)
        @Suppress("DEPRECATION")
        val resultData = if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra(EXTRA_RESULT_DATA, Intent::class.java)
        } else {
            intent.getParcelableExtra(EXTRA_RESULT_DATA)
        }
        if (resultCode != Activity.RESULT_OK || resultData == null) {
            stopSelf()
            return
        }

        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        isActive = true
        // Keep the CPU awake so a long session is not cut when the screen turns off; released on teardown.
        runCatching {
            val power = getSystemService(POWER_SERVICE) as PowerManager
            wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "BLink:capture").apply {
                setReferenceCounted(false)
                acquire(4 * 60 * 60 * 1000L)
            }
        }

        try {
            val manager = getSystemService(MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            projection = manager.getMediaProjection(resultCode, resultData)
            val metrics = DisplayMetrics()
            @Suppress("DEPRECATION")
            (getSystemService(WINDOW_SERVICE) as WindowManager).defaultDisplay.getRealMetrics(metrics)
            qualityProfile = VideoQualityProfile.fromName(intent.getStringExtra(EXTRA_QUALITY_PROFILE))
            remoteControlEnabled = intent.getBooleanExtra(EXTRA_REMOTE_CONTROL_ENABLED, false)
            audioStreamEnabled = intent.getBooleanExtra(EXTRA_AUDIO_STREAM_ENABLED, false)
            audioStreamBitrate = intent.getIntExtra(EXTRA_AUDIO_STREAM_BITRATE, AudioStreamProfile.BALANCED.bitrate)
                .coerceIn(48_000, 256_000)
            audioEnhancementEnabled = intent.getBooleanExtra(EXTRA_AUDIO_ENHANCEMENT_ENABLED, true)
            recordingEnabled = intent.getBooleanExtra(EXTRA_RECORD_ENABLED, false)
            val dimensions = qualityProfile.dimensions(metrics.widthPixels, metrics.heightPixels)
            val width = dimensions.width
            val height = dimensions.height
            val density = metrics.densityDpi

            val receiverHost = intent.getStringExtra(EXTRA_RECEIVER_HOST)?.trim().orEmpty()
            val receiverPort = intent.getIntExtra(EXTRA_RECEIVER_PORT, 0)
            val pairingCode = intent.getStringExtra(EXTRA_PAIRING_CODE).orEmpty()
            intent.removeExtra(EXTRA_PAIRING_CODE)
            if (receiverHost.isEmpty() && receiverPort == 0 && pairingCode.isEmpty()) {
                require(recordingEnabled) { "فعّل تسجيل MP4 أو أدخل بيانات الهاتف المستقبل لبدء البث." }
                val recorder = RecordingMuxerSink(this)
                sink = CompositeEncodedFrameSink(null, recorder)
                publishStatus("جارٍ بدء تسجيل MP4 محلياً.")
                startEncoder(width, height, density)
            } else {
                require(receiverHost.isNotEmpty() && receiverPort in 1..65535 && pairingCode.isNotEmpty()) {
                    "لبدء الإرسال امسح رمز QR صالحاً أو أدخل عنوان IP والمنفذ ورمز الربط (20 خانة)، أو اترك الحقول الثلاثة فارغة للتسجيل المحلي."
                }
                val streamingSink = NativeBLinkVideoSink(receiverHost, receiverPort, pairingCode) {
                    requestSyncFrame("transport recovery")
                }
                val recorder = if (recordingEnabled) RecordingMuxerSink(this) else null
                sink = CompositeEncodedFrameSink(streamingSink, recorder)
                publishStatus(if (recordingEnabled) "جارٍ إنشاء الاتصال المشفّر وتهيئة تسجيل MP4…" else "جارٍ إنشاء اتصال مشفّر مع مستقبل B-Link…")

                // Pairing waits on a worker, never on the Android service/main thread.
                val worker = HandlerThread("BLink-Connection-Setup").also { it.start() }
                setupThread = worker
                val setupHandler = Handler(worker.looper)
                val posted = setupHandler.post {
                    val connection = runCatching {
                        streamingSink.awaitConnected(55, java.util.concurrent.TimeUnit.SECONDS)
                    }
                    mainHandler.post mainThread@{
                        setupThread?.quitSafely()
                        setupThread = null
                        if (stopping.get() || finalized.get()) return@mainThread
                        connection.onSuccess {
                            publishStatus("تم إنشاء الاتصال المشفّر. جارٍ بدء الفيديو والصوت…")
                            if (remoteControlEnabled) startRemoteControlPolling()
                            if (audioStreamEnabled && projection != null) {
                                audioStreamer = AudioPlaybackStreamer(projection!!, streamingSink, audioStreamBitrate, audioEnhancementEnabled) { message ->
                                    publishStatus(message)
                                }
                            }
                            startEncoder(width, height, density)
                        }.onFailure { error ->
                            publishStatus("فشل الاتصال الآمن: ${error.message ?: "خطأ غير معروف"}")
                            stopCapture()
                        }
                    }
                }
                if (!posted) throw IllegalStateException("تعذر تشغيل مسار الاتصال")
            }
        } catch (error: Exception) {
            publishStatus("تعذر بدء مشاركة الشاشة: ${error.message ?: "خطأ غير معروف"}")
            Log.e("B-Link", "Could not start screen capture", error)
            stopCapture()
        }
    }

    private data class EncoderSelection(
        val width: Int,
        val height: Int,
        val fps: Int,
        val codec: MediaCodecInfo
    )

    private fun selectEncoder(width: Int, height: Int): EncoderSelection? {
        // Query each device codec's alignment. Some hardware accepts only 16x16
        // aligned dimensions; checking only even sizes caused avoidable fallbacks.
        val encoders = avcEncoders()
        for (fps in qualityProfile.frameRateCandidates()) {
            for (candidate in qualityProfile.resolutionCandidates(width, height)) {
                val supported = encoders.mapNotNull { info -> runCatching {
                    val caps = info.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_AVC).videoCapabilities
                    val wa = caps.widthAlignment.coerceAtLeast(1)
                    val ha = caps.heightAlignment.coerceAtLeast(1)
                    val alignedWidth = (candidate.width / wa) * wa
                    val alignedHeight = (candidate.height / ha) * ha
                    if (alignedWidth < 2 || alignedHeight < 2 ||
                        !caps.areSizeAndRateSupported(alignedWidth, alignedHeight, fps.toDouble())) null
                    else EncoderSelection(alignedWidth, alignedHeight, fps, info)
                }.getOrNull() }
                val hardware = if (Build.VERSION.SDK_INT >= 29) {
                    supported.firstOrNull { runCatching { it.codec.isHardwareAccelerated }.getOrDefault(false) }
                } else null
                (hardware ?: supported.firstOrNull())?.let { return it }
            }
        }
        return null
    }

    private fun startEncoder(width: Int, height: Int, density: Int) {
        if (stopping.get() || finalized.get()) return
        try {
            // MediaCodec discovery/configuration can be slow on OEM devices. Keep the
            // Android main thread free and serialize the codec lifecycle on this looper.
            val worker = HandlerThread("BLink-H264-encoder").also { it.start() }
            val handler = Handler(worker.looper)
            codecThread = worker
            codecHandler = handler
            val posted = handler.post { configureAndStartEncoder(width, height, density, handler) }
            if (!posted) throw IllegalStateException("تعذر تشغيل عامل ترميز الفيديو")
        } catch (error: Exception) {
            publishStatus("فشل بدء عامل ترميز الفيديو: ${error.message ?: "خطأ غير معروف"}")
            Log.e("B-Link", "Could not start H.264 encoder worker", error)
            stopping.set(true)
            finalizeCapture()
        }
    }

    /** Runs only on BLink-H264-encoder; every MediaCodec operation is serialized here. */
    private fun configureAndStartEncoder(width: Int, height: Int, density: Int, callbackHandler: Handler) {
        if (stopping.get() || finalized.get()) return
        try {
            val selection = selectEncoder(width, height)
                ?: throw IllegalStateException("لا يوجد مرمّز H.264 متوافق على هذا الجهاز حتى بعد خفض الدقة ومعدل الإطارات")
            if (stopping.get() || finalized.get()) return
            val captureWidth = selection.width
            val captureHeight = selection.height
            activeCaptureWidth = captureWidth
            activeCaptureHeight = captureHeight
            val fps = selection.fps
            val selectedEncoder = selection.codec
            val targetBitrate = qualityProfile.initialBitrate(captureWidth, captureHeight, fps)
            currentEncoderBitrate = targetBitrate
            adaptiveBitrateController = if (sink is NativeBLinkVideoSink) {
                AdaptiveBitrateController(targetBitrate, qualityProfile.bitrateCeiling, qualityProfile.bitrateFloor)
            } else null
            val format = videoFormatFor(selection, targetBitrate)
            if (stopping.get() || finalized.get()) return

            // Publish ownership before configure/start: either operation can throw.
            // Teardown is queued on this same handler, so it cannot race these calls.
            val createdEncoder = MediaCodec.createByCodecName(selectedEncoder.name)
            encoder = createdEncoder
            createdEncoder.setCallback(encoderCallback(callbackHandler), callbackHandler)
            createdEncoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            if (stopping.get() || finalized.get()) return
            inputSurface = createdEncoder.createInputSurface()
            createdEncoder.start()
            if (stopping.get() || finalized.get()) return

            projection?.registerCallback(object : MediaProjection.Callback() {
                override fun onStop() { stopCapture() }
            }, Handler(mainLooper))
            if (stopping.get() || finalized.get()) return
            val display = projection?.createVirtualDisplay(
                "B-Link screen capture", captureWidth, captureHeight, density,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                inputSurface, null, null
            )
            if (display == null) throw IllegalStateException("تعذر إنشاء شاشة الالتقاط")
            if (stopping.get() || finalized.get()) {
                runCatching { display.release() }
                return
            }
            virtualDisplay = display
            val encoderKind = if (Build.VERSION.SDK_INT >= 29 && selectedEncoder.isHardwareAccelerated) "عتاد" else "برمجي/متوافق"
            publishStatus("بدأ التقاط الشاشة · ${captureWidth}×${captureHeight} · $fps إطار/ث · ترميز $encoderKind · ${qualityProfile.title}")
        } catch (error: Exception) {
            publishStatus("فشل إعداد الفيديو: ${error.message ?: "خطأ غير معروف"}")
            Log.e("B-Link", "Could not start H.264 encoder", error)
            // stopCapture queues release behind this task on the same codec looper.
            if (!stopping.get()) stopCapture()
        }
    }

    private fun videoFormatFor(selection: EncoderSelection, targetBitrate: Int): MediaFormat {
        val fps = selection.fps
        return MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, selection.width, selection.height).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                setInteger(MediaFormat.KEY_BIT_RATE, targetBitrate)
                setInteger(MediaFormat.KEY_FRAME_RATE, fps)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
                if (Build.VERSION.SDK_INT >= 29) setInteger(MediaFormat.KEY_LATENCY, 1)
                if (Build.VERSION.SDK_INT >= 30) setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                // Real-time hints (all ignored by encoders that do not know them).
                setInteger(MediaFormat.KEY_PRIORITY, 0)
                setInteger(MediaFormat.KEY_OPERATING_RATE, fps)
                if (Build.VERSION.SDK_INT >= 29) setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
                // A static screen produces no frames; repeat the last one so the receiver stays fresh.
                setLong(MediaFormat.KEY_REPEAT_PREVIOUS_FRAME_AFTER, 500_000L)
        }
    }

    /** Output/format/error handling for one encoder instance. Stale callbacks from a replaced encoder are ignored. */
    private fun encoderCallback(callbackHandler: Handler): MediaCodec.Callback = object : MediaCodec.Callback() {
                    override fun onInputBufferAvailable(codec: MediaCodec, index: Int) = Unit

                    override fun onOutputBufferAvailable(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
                        if (codec !== encoder) { runCatching { codec.releaseOutputBuffer(index, false) }; return }
                        try {
                            val buffer: ByteBuffer? = codec.getOutputBuffer(index)
                            if (buffer != null && info.size > 0) {
                                buffer.position(info.offset)
                                buffer.limit(info.offset + info.size)
                                val bytes = ByteArray(info.size)
                                buffer.get(bytes)
                                try {
                                    sink?.onFrame(bytes, info.presentationTimeUs, info.flags)
                                    encodedFrames++
                                    recordEncodedFrame(bytes.size)
                                } finally { bytes.fill(0) }
                            }
                            if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                                // MediaCodec callbacks and stop/release are serialized on
                                // the same HandlerThread to avoid racing a live callback.
                                callbackHandler.post { finalizeCapture() }
                            }
                        } catch (error: Exception) {
                            Log.e("B-Link", "Failed to consume H.264 output", error)
                            stopCapture()
                        } finally {
                            runCatching { codec.releaseOutputBuffer(index, false) }
                        }
                    }

                    override fun onOutputFormatChanged(codec: MediaCodec, format: MediaFormat) {
                        if (codec !== encoder) return
                        sink?.onFormat(format)
                    }

                    override fun onError(codec: MediaCodec, error: MediaCodec.CodecException) {
                        if (codec !== encoder) return
                        Log.e("B-Link", "H.264 encoder failed", error)
                        stopCapture()
                    }
    }

    /** Phone rotated: rebuild the encoder at the new aspect ratio and re-point the existing virtual display. */
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (!isActive) return
        rotationHandler.removeCallbacks(rotationTask)
        rotationHandler.postDelayed(rotationTask, 500L)
    }

    private val rotationHandler = Handler(Looper.getMainLooper())
    private val rotationTask: Runnable = Runnable {
        if (stopping.get() || finalized.get()) return@Runnable
        if (recordingEnabled) {
            publishStatus("لا يُطبَّق تدوير الشاشة أثناء تسجيل MP4 لأن الملف لا يقبل تغيير الأبعاد.")
            return@Runnable
        }
        val handler = codecHandler ?: return@Runnable
        val display = virtualDisplay
        if (display == null) {
            // Encoder setup now runs asynchronously; retry rather than losing a
            // rotation that happens while MediaCodec / VirtualDisplay is starting.
            if (!stopping.get() && !finalized.get()) rotationHandler.postDelayed(rotationTask, 250L)
            return@Runnable
        }
        handler.post { rotateEncoder(display, handler) }
    }

    /** Runs on the codec thread, so it never races an encoder callback. On failure the session ends cleanly. */
    private fun rotateEncoder(display: VirtualDisplay, callbackHandler: Handler) {
        if (stopping.get() || finalized.get()) return
        val old = encoder ?: return
        try {
            val metrics = DisplayMetrics()
            @Suppress("DEPRECATION")
            (getSystemService(WINDOW_SERVICE) as WindowManager).defaultDisplay.getRealMetrics(metrics)
            val selection = selectEncoder(metrics.widthPixels, metrics.heightPixels) ?: return
            if (selection.width == activeCaptureWidth && selection.height == activeCaptureHeight) return
            val targetBitrate = qualityProfile.initialBitrate(selection.width, selection.height, selection.fps)
            // Retire the old encoder first so no frame of the old size can follow the new configuration.
            display.setSurface(null)
            encoder = null
            runCatching { old.stop() }
            runCatching { old.release() }
            runCatching { inputSurface?.release() }
            val created = MediaCodec.createByCodecName(selection.codec.name)
            if (stopping.get() || finalized.get()) { // the session ended while we were rebuilding
                runCatching { created.release() }
                return
            }
            encoder = created
            created.setCallback(encoderCallback(callbackHandler), callbackHandler)
            created.configure(videoFormatFor(selection, targetBitrate), null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            val surface = created.createInputSurface()
            inputSurface = surface
            created.start()
            currentEncoderBitrate = targetBitrate
            adaptiveBitrateController = if (sink is NativeBLinkVideoSink) {
                AdaptiveBitrateController(targetBitrate, qualityProfile.bitrateCeiling, qualityProfile.bitrateFloor)
            } else null
            display.resize(selection.width, selection.height, metrics.densityDpi)
            display.setSurface(surface)
            activeCaptureWidth = selection.width
            activeCaptureHeight = selection.height
            publishStatus("تم تكييف البث مع اتجاه الشاشة · ${selection.width}×${selection.height}")
        } catch (error: Exception) {
            Log.e("B-Link", "Could not adapt the encoder to the new screen orientation", error)
            publishStatus("تعذر تكييف البث مع تدوير الشاشة: ${error.message ?: "خطأ غير معروف"}")
            stopCapture()
        }
    }

    private fun avcEncoders(): List<MediaCodecInfo> = runCatching {
        MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
            .filter { info -> info.isEncoder && info.supportedTypes.any { it.equals(MediaFormat.MIMETYPE_VIDEO_AVC, true) } }
    }.getOrDefault(emptyList())

    private fun startRemoteControlPolling() {
        if (!remoteControlEnabled || remoteControlThread != null) return
        RemoteControlAccessibilityService.resetControlSequence()
        controlWarningShown = false
        controlWasAllowed = getSharedPreferences(REMOTE_PREFS, MODE_PRIVATE)
            .getBoolean(REMOTE_PREF_KEY, false) && remoteControlEnabled
        if (!RemoteControlAccessibilityService.isAvailable()) {
            publishStatus("الفيديو جاهز. فعّل B-Link من إعدادات إمكانية الوصول في هاتف المصدر للسماح بالتحكم باللمس.")
        }
        val thread = HandlerThread("B-Link-Remote-Control").also { it.start() }
        remoteControlThread = thread
        remoteControlHandler = Handler(thread.looper).also { it.post(pollRemoteControl) }
    }

    private fun stopRemoteControlPolling() {
        remoteControlHandler?.removeCallbacksAndMessages(null)
        if (controlWasAllowed) RemoteControlAccessibilityService.cancelPendingGesture()
        controlWasAllowed = false
        remoteControlHandler = null
        remoteControlThread?.quitSafely()
        remoteControlThread = null
        remoteControlEnabled = false
    }

    /** Ask MediaCodec for an IDR immediately when transport recovery starts. */
    private fun requestSyncFrame(reason: String) {
        val handler = codecHandler ?: return // The sink is created before the encoder.
        if (!handler.post {
                val activeEncoder = encoder ?: return@post
                try {
                    val parameters = Bundle().apply {
                        putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0)
                    }
                    activeEncoder.setParameters(parameters)
                    Log.i("B-Link", "Requested H.264 keyframe: $reason")
                } catch (error: Exception) {
                    Log.w("B-Link", "Encoder rejected an immediate keyframe request: $reason", error)
                }
            }) {
            Log.w("B-Link", "Could not schedule an immediate keyframe request: $reason")
        }
    }

    private fun recordEncodedFrame(byteCount: Int) {
        val now = SystemClock.elapsedRealtime()
        if (encodeWindowStartMs == 0L) encodeWindowStartMs = now
        encodeWindowFrames++
        encodeWindowBytes += byteCount.toLong()
        val elapsedMs = now - encodeWindowStartMs
        if (elapsedMs < 2000L) return

        val fps = encodeWindowFrames * 1000.0 / elapsedMs
        val mbps = encodeWindowBytes * 8.0 / elapsedMs / 1000.0
        val transport = sink as? NativeBLinkVideoSink
        val snapshot = transport?.snapshot()
        val controller = adaptiveBitrateController
        var adaptation = ""
        if (snapshot != null && controller != null) {
            val decision = controller.update(snapshot, now)
            if (decision.changed || decision.requestKeyFrame) {
                val previousBitrate = currentEncoderBitrate
                try {
                    val parameters = Bundle().apply {
                        if (decision.changed) putInt(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, decision.bitrate)
                        if (decision.requestKeyFrame) putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0)
                    }
                    encoder?.setParameters(parameters)
                    currentEncoderBitrate = decision.bitrate
                } catch (error: Exception) {
                    controller.onApplyFailed(decision.bitrate, previousBitrate)
                    Log.w("B-Link", "Adaptive encoder update rejected; keeping $previousBitrate bps", error)
                }
            }
            adaptation = String.format(
                Locale.US,
                " · target %d kbps · queue %d/%d · sent %d · dropped %d · errors %d",
                currentEncoderBitrate / 1000,
                snapshot.queueDepth,
                snapshot.queueCapacity,
                snapshot.sentFrames,
                snapshot.droppedFrames,
                snapshot.sendFailures
            ) + if (snapshot.reconnectCount > 0) " · إعادات اتصال ناجحة ${snapshot.reconnectCount}" else ""
            if (decision.reason != "stable") Log.i("B-Link", "Adaptive bitrate: ${decision.reason}; target=${decision.bitrate}")
        } else if (currentEncoderBitrate > 0) {
            adaptation = " · ${currentEncoderBitrate / 1000} kbps · local capture"
        }
        publishStatus(String.format(Locale.US, "الترميز: %.1f إطار/ث · %.2f ميغابت/ث%s", fps, mbps, adaptation))
        encodeWindowStartMs = now
        encodeWindowFrames = 0L
        encodeWindowBytes = 0L
    }

    private fun publishStatus(message: String) {
        Log.i("B-Link", message)
        lastStatus = message
        sendBroadcast(
            Intent(ACTION_STATUS)
                .setPackage(packageName)
                .putExtra(EXTRA_STATUS, message)
        )
    }

    private fun stopCapture() {
        if (!stopping.compareAndSet(false, true)) return
        // Display and codec teardown are serialized behind any in-progress setup task.
        // This prevents stop/start races while MediaCodec is being configured.
        val handler = codecHandler
        if (handler == null) {
            runCatching { virtualDisplay?.release() }
            virtualDisplay = null
            finalizeCapture()
            return
        }
        val posted = handler.post {
            runCatching { virtualDisplay?.release() }
            virtualDisplay = null
            val activeEncoder = encoder
            if (activeEncoder != null) {
                runCatching { activeEncoder.signalEndOfInputStream() }
                // Give MediaCodec time to deliver its final access unit and EOS callback.
                if (!handler.postDelayed({ finalizeCapture() }, 1200)) finalizeCapture()
            } else {
                finalizeCapture()
            }
        }
        if (!posted) {
            Log.w("B-Link", "Codec looper rejected stop task; attempting best-effort finalization")
            codecHandler = null
            runCatching { virtualDisplay?.release() }
            virtualDisplay = null
            finalizeCapture()
        }
    }

    private fun finalizeCapture() {
        val handler = codecHandler
        if (handler != null && Looper.myLooper() != handler.looper) {
            if (handler.post { finalizeCapture() }) return
            Log.w("B-Link", "Codec looper rejected finalization; performing best-effort cleanup on caller thread")
        }
        if (!finalized.compareAndSet(false, true)) return
        runCatching { virtualDisplay?.release() }
        virtualDisplay = null
        setupThread?.let { worker ->
            worker.interrupt()
            worker.quitSafely()
        }
        setupThread = null
        stopRemoteControlPolling()
        runCatching { audioStreamer?.close() }
        audioStreamer = null
        runCatching { encoder?.stop() }
        runCatching { encoder?.release() }
        encoder = null
        runCatching { inputSurface?.release() }
        inputSurface = null
        runCatching { projection?.stop() }
        projection = null
        val closingSink = sink
        closingSink?.close()
        val completedRecording = (closingSink as? CompositeEncodedFrameSink)?.completedRecordingPath()
        sink = null
        adaptiveBitrateController = null
        currentEncoderBitrate = 0
        codecHandler = null
        codecThread?.quitSafely()
        codecThread = null
        Log.i("B-Link", "Capture stopped; encoded frames=$encodedFrames")
        rotationHandler.removeCallbacks(rotationTask)
        runCatching { wakeLock?.takeIf { it.isHeld }?.release() }
        wakeLock = null
        isActive = false
        publishStatus(when {
            completedRecording != null && File(completedRecording).isFile && File(completedRecording).length() > 0L ->
                "توقفت المشاركة. الإطارات: $encodedFrames · اكتمل حفظ MP4: $completedRecording"
            closingSink is CompositeEncodedFrameSink && closingSink.recordingPath() != null ->
                "توقفت المشاركة، لكن تعذر تأكيد اكتمال ملف MP4. راجع سجل التطبيق قبل مشاركة الملف."
            else -> "توقفت المشاركة. الإطارات المرمّزة: $encodedFrames"
        })
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(CHANNEL_ID, "مشاركة الشاشة", NotificationManager.IMPORTANCE_LOW)
            (getSystemService(NOTIFICATION_SERVICE) as NotificationManager).createNotificationChannel(channel)
        }
    }

    private fun buildNotification(): Notification {
        val stopIntent = PendingIntent.getService(
            this, 1, Intent(this, CaptureService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        @Suppress("DEPRECATION")
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) Notification.Builder(this, CHANNEL_ID)
        else Notification.Builder(this)
        val openIntent = PendingIntent.getActivity(
            this, 2, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return builder.setContentTitle("B-Link Nova يشارك شاشتك")
            .setContentText("اضغط لفتح التطبيق، أو أوقف المشاركة من الزر أدناه.")
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentIntent(openIntent)
            .setOngoing(true)
            .addAction(Notification.Action.Builder(Icon.createWithResource(this, android.R.drawable.ic_media_pause), "إيقاف", stopIntent).build())
            .build()
    }

    override fun onDestroy() {
        if (!stopping.get()) stopCapture()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    companion object {
        /** True from the moment the foreground session starts until it is fully torn down. */
        @Volatile var isActive = false
            private set
        /** Last status line, so a re-opened UI can show what the running session is doing. */
        @Volatile var lastStatus: String? = null
            private set
        const val ACTION_START = "org.blink.app.action.START_CAPTURE"
        const val ACTION_STOP = "org.blink.app.action.STOP_CAPTURE"
        const val ACTION_STATUS = "org.blink.app.action.CAPTURE_STATUS"
        const val EXTRA_STATUS = "status_message"
        const val EXTRA_RESULT_CODE = "result_code"
        const val EXTRA_RESULT_DATA = "result_data"
        const val EXTRA_RECEIVER_HOST = "receiver_host"
        const val EXTRA_RECEIVER_PORT = "receiver_port"
        const val EXTRA_PAIRING_CODE = "pairing_code"
        const val EXTRA_QUALITY_PROFILE = "quality_profile"
        const val EXTRA_REMOTE_CONTROL_ENABLED = "remote_control_enabled"
        const val EXTRA_AUDIO_STREAM_ENABLED = "audio_stream_enabled"
        const val EXTRA_AUDIO_STREAM_BITRATE = "audio_stream_bitrate"
        const val EXTRA_AUDIO_ENHANCEMENT_ENABLED = "audio_enhancement_enabled"
        const val EXTRA_RECORD_ENABLED = "record_mp4_enabled"
        private const val REMOTE_PREFS = "blink_settings"
        private const val REMOTE_PREF_KEY = "remote_control_enabled"
        private const val CHANNEL_ID = "blink_capture"
        private const val NOTIFICATION_ID = 4201
    }
}
