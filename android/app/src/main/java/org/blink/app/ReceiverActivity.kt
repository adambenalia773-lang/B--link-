package org.blink.app

import android.animation.ObjectAnimator
import android.app.Activity
import android.widget.Toast
import android.view.PixelCopy
import android.provider.MediaStore
import android.os.Environment
import android.graphics.Bitmap
import android.content.ContentValues
import android.app.AlertDialog
import android.content.pm.ActivityInfo
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.res.Configuration
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Gravity
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.widget.FrameLayout
import android.widget.Button
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.Switch
import android.widget.SeekBar
import android.widget.ScrollView
import android.widget.TextView
import org.blink.app.capture.DecoderStats
import org.blink.app.capture.H264SurfaceDecoder
import org.blink.app.capture.AacAudioDecoder
import org.blink.app.capture.NativeVideoReceiver
import org.blink.app.capture.RemoteTouchCoordinates
import org.blink.app.capture.RemoteTouchProtocol
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.concurrent.atomic.AtomicLong
import java.net.Inet4Address
import java.net.NetworkInterface
import java.security.SecureRandom
import java.util.Collections
import java.util.Locale
import kotlin.math.min
import kotlin.math.roundToInt

/** Receive mode: short-lived pairing code, low-latency preview and opt-in remote touch. */
class ReceiverActivity : Activity(), SurfaceHolder.Callback, NativeVideoReceiver.Listener {
    private lateinit var codeView: TextView
    private lateinit var stateView: TextView
    private lateinit var expiryView: TextView
    private lateinit var addressView: TextView
    private lateinit var qrImageView: ImageView
    private lateinit var qrStatusView: TextView
    private lateinit var surfaceView: SurfaceView
    private lateinit var rootLayout: LinearLayout
    private lateinit var settingsScroll: ScrollView
    private lateinit var previewLabel: TextView
    private lateinit var footerNote: TextView
    private lateinit var videoHost: FrameLayout
    private lateinit var viewerMenuButton: View
    private lateinit var viewerHint: TextView
    private var viewerMode = false
    private lateinit var statsOverlay: TextView
    private var showStats = false
    private val statsBytes = AtomicLong(0L)
    private var statsWindowStartMs = 0L
    @Volatile private var decoderStats: DecoderStats? = null
    private val statsHandler = Handler(Looper.getMainLooper())
    private val statsTick = object : Runnable {
        override fun run() {
            if (showStats && viewerMode) updateStatsOverlay()
            statsHandler.postDelayed(this, 1000L)
        }
    }
    private var userExitedViewer = false
    private val insetBox = intArrayOf(0, 0, 0, 0)
    private lateinit var remoteTouchSwitch: Switch
    private lateinit var audioOutputSwitch: Switch
    private lateinit var audioVolumeSeek: SeekBar
    private lateinit var audioVolumeLabel: TextView
    private lateinit var keepScreenAwakeSwitch: Switch
    private val pairingHandler = Handler(Looper.getMainLooper())
    private val prefs by lazy { getSharedPreferences(PREFS, Context.MODE_PRIVATE) }
    private val sounds by lazy { SoundFeedback() }
    private var pairingExpiresAt = 0L
    private var pairingQrExpiresAtEpochMs = 0L
    private var lastMoveSentAt = 0L
    private var controlEnabled = false
    private var receiverConnected = false
    private var touchGestureStartedAt = 0L
    private var touchGestureActive = false
    private var touchSequence = 0
    private val pairingExpiryTask = object : Runnable {
        override fun run() {
            val remaining = pairingExpiresAt - SystemClock.elapsedRealtime()
            if (remaining <= 0L) rotatePairingCode(automatic = true)
            else {
                updateExpiryText(remaining)
                pairingHandler.postDelayed(this, 1000L)
            }
        }
    }
    private var receiver: NativeVideoReceiver? = null
    @Volatile private var decoder: H264SurfaceDecoder? = null
    @Volatile private var audioDecoder: AacAudioDecoder? = null
    private val audioDecoderLock = Any()
    @Volatile private var audioOutputEnabled = true
    @Volatile private var audioOutputVolume = 0.85f
    private var pairingCode = ""
    private var nsdManager: NsdManager? = null
    private var nsdRegistered = false
    private var networkCallbackRegistered = false
    private var currentQrPayload = ""
    private val connectivity by lazy { getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager }
    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: android.net.Network) = refreshNetworkPresentation()
        override fun onLost(network: android.net.Network) = refreshNetworkPresentation()
        override fun onLinkPropertiesChanged(network: android.net.Network, linkProperties: android.net.LinkProperties) =
            refreshNetworkPresentation()
    }
    private val nsdRegistrationListener = object : NsdManager.RegistrationListener {
        override fun onServiceRegistered(serviceInfo: NsdServiceInfo) {
            nsdRegistered = true
            runOnUiThread {
                if (::stateView.isInitialized) stateView.text = "المستقبل جاهز. يمكن للهاتف الآخر اكتشاف هذا الجهاز تلقائياً أو مسح رمز QR."
            }
        }
        override fun onRegistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
            nsdRegistered = false
            runOnUiThread {
                if (::stateView.isInitialized) stateView.text = "المستقبل يعمل، لكن الإعلان التلقائي غير متاح حالياً (رمز $errorCode). يمكنك استخدام QR."
            }
        }
        override fun onServiceUnregistered(serviceInfo: NsdServiceInfo) { nsdRegistered = false }
        override fun onUnregistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) { nsdRegistered = false }
    }
    private val codecConfigLock = Any()
    private var lastWidth = 0
    private var lastHeight = 0
    private var lastCodecConfig: ByteArray? = null
    // Starts at the default port and moves up if it is busy; the QR code and discovery carry the real one.
    private var port = DEFAULT_PORT
    private lateinit var stateDot: View
    private var receiverPulse: ObjectAnimator? = null


    override fun onStart() {
        super.onStart()
        runCatching {
            connectivity.registerDefaultNetworkCallback(networkCallback)
            networkCallbackRegistered = true
        }
        refreshNetworkPresentation()
    }

    override fun onStop() {
        if (networkCallbackRegistered) {
            runCatching { connectivity.unregisterNetworkCallback(networkCallback) }
            networkCallbackRegistered = false
        }
        super.onStop()
    }

    private fun renderReceiverState(state: String) {
        if (!::stateDot.isInitialized) return
        val color = when (state) {
            "CONNECTED" -> 0xFF3DDC97.toInt()
            "RECONNECTING" -> 0xFFFFC16B.toInt()
            "DISCONNECTED" -> 0xFFFF7A7A.toInt()
            else -> MUTED
        }
        (stateDot.background as? GradientDrawable)?.setColor(color)
        receiverPulse?.cancel()
        stateDot.alpha = 1f
        receiverPulse = if (state == "LISTENING" || state == "CONNECTED" || state == "RECONNECTING") UiKit.pulse(stateDot) else null
    }

    private fun refreshNetworkPresentation() {
        runOnUiThread {
            if (isFinishing || isDestroyed) return@runOnUiThread
            if (::addressView.isInitialized) {
                addressView.text = "عنوان هذا الهاتف: ${localIpv4Addresses().ifEmpty { "تحقق من إعدادات Wi-Fi" }}\nمنفذ UDP: $port"
            }
            if (::qrImageView.isInitialized) refreshPairingQr()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.statusBarColor = Color.rgb(11, 18, 32)
        window.navigationBarColor = Color.rgb(11, 18, 32)
        pairingCode = createPairingCode()
        buildReceiverScreen()
        startReceiver()
    }

    private fun buildReceiverScreen() {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutDirection = View.LAYOUT_DIRECTION_RTL
            setPadding(dp(12), dp(10), dp(12), dp(8))
            setBackgroundColor(BACKGROUND)
        }

        // Keep pairing and advanced controls scrollable so the video preview
        // remains visible on smaller phones and in landscape orientation.
        val panel = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutDirection = View.LAYOUT_DIRECTION_RTL
            setPadding(dp(4), dp(4), dp(4), dp(8))
        }
        val brandRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        brandRow.addView(ImageView(this).apply {
            setImageResource(R.drawable.b_link_nova_logo)
            scaleType = ImageView.ScaleType.FIT_CENTER
            contentDescription = "شعار B-Link Nova"
        }, LinearLayout.LayoutParams(dp(46), dp(46)))
        val brandCopy = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_VERTICAL
            setPaddingRelative(dp(10), 0, 0, 0)
        }
        brandCopy.addView(text("B-LINK NOVA", 18f, Color.WHITE, true))
        brandCopy.addView(text("استقبال الشاشة والتحكم الآمن", 12f, MUTED))
        brandRow.addView(brandCopy)
        panel.addView(brandRow)
        panel.addView(text("اتصال محلي مشفّر · صوت وصورة · تحكم اختياري متعدد اللمس", 12f, MUTED).apply {
            setPadding(0, dp(4), 0, dp(10))
        })

        val addressCard = card()
        addressCard.addView(text("الشبكة المحلية", 12f, ACCENT, true))
        addressView = text("عنوان هذا الهاتف: ${localIpv4Addresses().ifEmpty { "تحقق من إعدادات Wi-Fi" }}\nمنفذ UDP: $port", 13f, Color.WHITE).apply {
            textDirection = View.TEXT_DIRECTION_LTR
            gravity = Gravity.CENTER
            setPadding(0, dp(6), 0, dp(4))
        }
        addressCard.addView(addressView)
        addressCard.addView(button("نسخ عنوان IP", SECONDARY) {
            val firstAddress = preferredLocalIpv4Address()
            if (firstAddress.isNotEmpty()) {
                val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                clipboard.setPrimaryClip(ClipData.newPlainText("B-Link Nova receiver IP", firstAddress))
                stateView.text = "تم نسخ عنوان الاستقبال."
            }
        }, matchWrap(5))

        val pairCard = card()
        pairCard.addView(text("رمز الاقتران المؤقت", 12f, ACCENT, true))
        codeView = text("جارٍ إنشاء رمز آمن…", 20f, Color.WHITE, true).apply {
            gravity = Gravity.CENTER
            setPadding(0, dp(8), 0, dp(4))
            typeface = Typeface.MONOSPACE
            setTextIsSelectable(true)
        }
        expiryView = text("", 12f, MUTED).apply { gravity = Gravity.CENTER }
        pairCard.addView(codeView)
        pairCard.addView(expiryView)
        qrImageView = ImageView(this).apply {
            contentDescription = "رمز QR مؤقت لاقتران B-Link Nova"
            scaleType = ImageView.ScaleType.FIT_CENTER
            setBackgroundColor(Color.WHITE)
            setPadding(dp(8), dp(8), dp(8), dp(8))
            visibility = View.GONE
        }
        val qrSizeDp = pairingQrSizeDp(resources.configuration.screenHeightDp)
        pairCard.addView(qrImageView, LinearLayout.LayoutParams(dp(qrSizeDp), dp(qrSizeDp)).apply {
            gravity = Gravity.CENTER
            topMargin = dp(8)
            bottomMargin = dp(4)
        })
        qrStatusView = text("جارٍ تجهيز رمز QR…", 12f, MUTED).apply {
            gravity = Gravity.CENTER
            setPadding(dp(10), dp(10), dp(10), dp(10))
            background = rounded(CARD, 12)
            visibility = View.GONE
        }
        pairCard.addView(qrStatusView, matchWrap(8))
        pairCard.addView(text("امسح الرمز من الهاتف المرسل لملء بيانات الاتصال وبدء الاقتران.", 12f, MUTED).apply {
            gravity = Gravity.CENTER
        })
        val pairActions = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        pairActions.addView(button("نسخ الرمز", ACCENT_BUTTON) {
            val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            clipboard.setPrimaryClip(ClipData.newPlainText("B-Link Nova pairing code", pairingCode))
            stateView.text = "نُسخ رمز الاقتران. شاركه فقط مع الجهاز الذي تثق به."
        }, LinearLayout.LayoutParams(0, dp(48), 1f))
        pairActions.addView(button("رمز جديد", SECONDARY) { rotatePairingCode(automatic = false) },
            LinearLayout.LayoutParams(0, dp(48), 1f).apply { leftMargin = dp(8) })
        pairCard.addView(pairActions, matchWrap(6))
        panel.addView(pairCard, matchWrap(8))
        panel.addView(addressCard, matchWrap(8))

        stateView = text("جارٍ تشغيل المستقبل المشفّر…", 14f, Color.WHITE).apply {
            setPaddingRelative(dp(10), 0, 0, 0)
        }
        val stateCard = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(14), dp(13), dp(14), dp(13))
            background = rounded(CARD, 20).apply { setStroke(dp(1), Color.argb(28, 255, 255, 255)) }
        }
        stateDot = View(this).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(MUTED)
            }
        }
        stateCard.addView(stateDot, LinearLayout.LayoutParams(dp(10), dp(10)))
        stateCard.addView(stateView, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        panel.addView(stateCard, matchWrap(8))

        val touchCard = card()
        touchCard.addView(text("التحكم عن بُعد", 12f, ACCENT, true))
        touchCard.addView(text("يمكن التحكم بخمسة أصابع: النقر، السحب، التكبير والتصغير بإصبعين. يجب تفعيل الموافقة وخدمة B-Link Nova في الهاتف المصدر أيضاً.", 12f, MUTED).apply {
            setPadding(0, dp(5), 0, dp(4))
        })
        remoteTouchSwitch = Switch(this).apply {
            text = "تفعيل التحكم المتعدد باللمس"
            setTextColor(Color.WHITE)
            isChecked = false
            setOnCheckedChangeListener { _, checked ->
                if (!checked) cancelRemoteGesture()
                controlEnabled = checked
                stateView.text = if (checked) {
                    "التحكم مفعّل في هذا الهاتف. تأكد من موافقة صاحب هاتف المصدر."
                } else "التحكم متوقف. يبقى عرض الشاشة والصوت متاحاً."
            }
        }
        touchCard.addView(remoteTouchSwitch, matchWrap())
        panel.addView(touchCard, matchWrap(8))

        val audioCard = card()
        audioCard.addView(text("الصوت المستلم", 12f, ACCENT, true))
        audioOutputSwitch = Switch(this).apply {
            text = "تشغيل صوت الهاتف المرسل"
            setTextColor(Color.WHITE)
            isChecked = true
            setOnCheckedChangeListener { _, enabled ->
                audioOutputEnabled = enabled
                audioDecoder?.setMuted(!enabled)
            }
        }
        audioCard.addView(audioOutputSwitch, matchWrap(2))
        audioVolumeLabel = text("مستوى الصوت: 85%", 12f, MUTED)
        audioCard.addView(audioVolumeLabel, matchWrap(4))
        audioVolumeSeek = SeekBar(this).apply {
            max = 100
            progress = 85
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(seekBar: SeekBar?, progress: Int, fromUser: Boolean) {
                    audioOutputVolume = progress / 100f
                    audioVolumeLabel.text = "مستوى الصوت: $progress%"
                    audioDecoder?.setVolume(audioOutputVolume)
                }
                override fun onStartTrackingTouch(seekBar: SeekBar?) = Unit
                override fun onStopTrackingTouch(seekBar: SeekBar?) = Unit
            })
        }
        audioCard.addView(audioVolumeSeek, matchWrap())
        panel.addView(audioCard, matchWrap(8))

        val displayCard = card()
        displayCard.addView(text("الشاشة والطاقة", 12f, ACCENT, true))
        keepScreenAwakeSwitch = Switch(this).apply {
            text = "إبقاء الشاشة مضاءة أثناء الاستقبال"
            setTextColor(Color.WHITE)
            isChecked = prefs.getBoolean(KEY_KEEP_SCREEN_AWAKE, true)
            setOnCheckedChangeListener { _, checked ->
                prefs.edit().putBoolean(KEY_KEEP_SCREEN_AWAKE, checked).apply()
                applyKeepScreenAwake()
            }
        }
        displayCard.addView(keepScreenAwakeSwitch, matchWrap(4))
        displayCard.addView(text("يُفعّل هذا الخيار عند اتصال هاتف مرسل فقط، ويمكن إيقافه لتوفير البطارية.", 12f, MUTED))
        panel.addView(displayCard, matchWrap(8))

        settingsScroll = ScrollView(this).apply {
            isFillViewport = false
            clipToPadding = false
            addView(panel)
        }
        // Before a stream exists, pairing uses the full display; advanced controls remain scrollable.
        root.addView(settingsScroll, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f
        ))
        previewLabel = text("معاينة الشاشة", 12f, MUTED, true).apply {
            setPadding(dp(4), dp(6), dp(4), dp(4))
            visibility = View.GONE
        }
        root.addView(previewLabel, matchWrap())
        surfaceView = SurfaceView(this).apply {
            setBackgroundColor(Color.BLACK)
            holder.addCallback(this@ReceiverActivity)
            setOnTouchListener { _, event -> handleRemoteTouch(event) }
        }
        // The surface is sized to the video's exact aspect ratio inside this host, so the picture is
        // never stretched and touch mapping has no letterbox bars to correct for.
        videoHost = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
            visibility = View.GONE
        }
        videoHost.addView(surfaceView, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT, Gravity.CENTER))
        videoHost.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> fitVideoSurface() }
        viewerMenuButton = ImageView(this).apply {
            setImageResource(R.drawable.ic_menu)
            setPadding(dp(11), dp(11), dp(11), dp(11))
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.argb(120, 0, 0, 0))
            }
            contentDescription = "قائمة العرض"
            isClickable = true
            isFocusable = true
            visibility = View.GONE
            setOnClickListener { showViewerMenu() }
        }
        videoHost.addView(viewerMenuButton, FrameLayout.LayoutParams(dp(48), dp(48), Gravity.TOP or Gravity.END).apply {
            topMargin = dp(10)
            marginEnd = dp(10)
        })
        statsOverlay = text("", 12f, Color.WHITE).apply {
            typeface = Typeface.MONOSPACE
            background = GradientDrawable().apply {
                cornerRadius = dp(12).toFloat()
                setColor(Color.argb(150, 0, 0, 0))
            }
            setPadding(dp(10), dp(8), dp(10), dp(8))
            visibility = View.GONE
        }
        videoHost.addView(statsOverlay, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.WRAP_CONTENT, FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.TOP or Gravity.START).apply { topMargin = dp(10); marginStart = dp(10) })
        viewerHint = text("", 13f, Color.WHITE).apply {
            background = GradientDrawable().apply {
                cornerRadius = dp(18).toFloat()
                setColor(Color.argb(160, 0, 0, 0))
            }
            setPadding(dp(14), dp(8), dp(14), dp(8))
            visibility = View.GONE
        }
        videoHost.addView(viewerHint, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.WRAP_CONTENT, FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL).apply { bottomMargin = dp(28) })
        root.addView(videoHost, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f
        ).apply { topMargin = dp(2) })
        footerNote = text("الفيديو والصوت عبر جلسة مشفّرة. اللمس متعدد الأصابع اختياري ومتوقف افتراضياً.", 12f, MUTED).apply {
            setPadding(dp(3), dp(5), dp(3), 0)
            visibility = View.GONE
        }
        root.addView(footerNote, matchWrap())
        rootLayout = root
        installInsets(root)
        showStats = prefs.getBoolean(KEY_SHOW_STATS, false)
        statsWindowStartMs = SystemClock.elapsedRealtime()
        statsHandler.postDelayed(statsTick, 1000L)
        setContentView(root)
    }

    @Suppress("DEPRECATION")
    private fun installInsets(root: View) {
        root.setOnApplyWindowInsetsListener { _, insets ->
            insetBox[0] = insets.systemWindowInsetLeft
            insetBox[1] = insets.systemWindowInsetTop
            insetBox[2] = insets.systemWindowInsetRight
            insetBox[3] = insets.systemWindowInsetBottom
            updateRootPadding()
            insets
        }
        root.requestApplyInsets()
    }

    private fun updateRootPadding() {
        if (!::rootLayout.isInitialized) return
        if (viewerMode) rootLayout.setPadding(0, 0, 0, 0)
        else rootLayout.setPadding(dp(12) + insetBox[0], dp(10) + insetBox[1], dp(12) + insetBox[2], dp(8) + insetBox[3])
    }

    /** Fit the whole phone screen inside the available area without cropping or stretching. */
    private fun fitVideoSurface() {
        if (!::videoHost.isInitialized || !::surfaceView.isInitialized) return
        val hostWidth = videoHost.width
        val hostHeight = videoHost.height
        if (hostWidth <= 0 || hostHeight <= 0) return
        val (videoWidth, videoHeight) = synchronized(codecConfigLock) { lastWidth to lastHeight }
        val width: Int
        val height: Int
        if (videoWidth > 0 && videoHeight > 0) {
            val scale = min(hostWidth.toFloat() / videoWidth, hostHeight.toFloat() / videoHeight)
            width = (videoWidth * scale).roundToInt().coerceAtLeast(1)
            height = (videoHeight * scale).roundToInt().coerceAtLeast(1)
        } else {
            width = hostWidth
            height = hostHeight
        }
        val params = surfaceView.layoutParams as FrameLayout.LayoutParams
        if (params.width != width || params.height != height) {
            params.width = width
            params.height = height
            params.gravity = Gravity.CENTER
            surfaceView.layoutParams = params
        }
    }

    /** Full-screen viewer: hides every panel and system bar so the phone screen fills the display. */
    private fun setViewerMode(enabled: Boolean) {
        if (viewerMode == enabled || !::videoHost.isInitialized) return
        viewerMode = enabled
        updateReceiverLayoutMode()
        updateRootPadding()
        applyImmersive(enabled)
        applyViewerOrientation()
        statsOverlay.visibility = if (enabled && showStats) View.VISIBLE else View.GONE
        if (enabled) showViewerHint("ملء الشاشة · اضغط زر القائمة أو زر الرجوع")
        else viewerHint.visibility = View.GONE
        videoHost.post { fitVideoSurface() }
    }

    /** Pairing owns the full display until video exists; a blank preview never wastes phone space. */
    private fun updateReceiverLayoutMode() {
        if (!::settingsScroll.isInitialized || !::videoHost.isInitialized) return
        val hasVideo = receiverConnected && synchronized(codecConfigLock) { lastWidth > 0 && lastHeight > 0 }
        val showPreview = hasVideo && !viewerMode
        settingsScroll.visibility = if (viewerMode) View.GONE else View.VISIBLE
        previewLabel.visibility = if (showPreview) View.VISIBLE else View.GONE
        footerNote.visibility = if (showPreview) View.VISIBLE else View.GONE
        videoHost.visibility = if (hasVideo) View.VISIBLE else View.GONE
        viewerMenuButton.visibility = if (viewerMode) View.VISIBLE else View.GONE

        val screenHeightDp = resources.configuration.screenHeightDp.coerceAtLeast(320)
        val panelParams = settingsScroll.layoutParams as LinearLayout.LayoutParams
        if (showPreview) {
            val panelHeightDp = if (screenHeightDp < 500) {
                (screenHeightDp * 0.42f).roundToInt().coerceIn(170, 240)
            } else {
                (screenHeightDp * 0.42f).roundToInt().coerceIn(240, 360)
            }
            panelParams.height = dp(panelHeightDp)
            panelParams.weight = 0f
        } else {
            panelParams.height = 0
            panelParams.weight = 1f
        }
        settingsScroll.layoutParams = panelParams

        val videoParams = videoHost.layoutParams as LinearLayout.LayoutParams
        videoParams.height = 0
        videoParams.weight = 1f
        videoHost.layoutParams = videoParams
    }

    private fun pairingQrSizeDp(screenHeightDp: Int): Int =
        if (screenHeightDp < 500) (screenHeightDp * 0.34f).roundToInt().coerceIn(136, 156)
        else (screenHeightDp * 0.22f).roundToInt().coerceIn(156, 184)

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (::qrImageView.isInitialized) {
            val size = dp(pairingQrSizeDp(newConfig.screenHeightDp))
            (qrImageView.layoutParams as? LinearLayout.LayoutParams)?.let { params ->
                params.width = size
                params.height = size
                qrImageView.layoutParams = params
            }
        }
        updateReceiverLayoutMode()
        if (::rootLayout.isInitialized) rootLayout.requestApplyInsets()
        videoHost.post { fitVideoSurface() }
    }

    private fun applyViewerOrientation() {
        val (width, height) = synchronized(codecConfigLock) { lastWidth to lastHeight }
        requestedOrientation = when {
            !viewerMode || width <= 0 || height <= 0 -> ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            width > height -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            else -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
        }
    }

    @Suppress("DEPRECATION")
    private fun applyImmersive(enabled: Boolean) {
        if (Build.VERSION.SDK_INT >= 30) {
            window.insetsController?.let { controller ->
                if (enabled) {
                    controller.hide(WindowInsets.Type.systemBars())
                    controller.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                } else {
                    controller.show(WindowInsets.Type.systemBars())
                }
            }
        } else {
            window.decorView.systemUiVisibility = if (enabled) {
                View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or View.SYSTEM_UI_FLAG_FULLSCREEN or
                    View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or View.SYSTEM_UI_FLAG_LAYOUT_STABLE or
                    View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
            } else View.SYSTEM_UI_FLAG_VISIBLE
        }
    }

    private fun showViewerHint(message: String) {
        if (!::viewerHint.isInitialized) return
        viewerHint.text = message
        viewerHint.visibility = View.VISIBLE
        viewerHint.removeCallbacks(hideViewerHint)
        viewerHint.postDelayed(hideViewerHint, 3500L)
    }

    private val hideViewerHint = Runnable { if (::viewerHint.isInitialized) viewerHint.visibility = View.GONE }

    private fun showViewerMenu() {
        val items = arrayOf(
            "الخروج من ملء الشاشة",
            if (controlEnabled) "إيقاف التحكم باللمس" else "تفعيل التحكم باللمس",
            if (audioOutputEnabled) "كتم الصوت" else "تشغيل الصوت",
            if (showStats) "إخفاء الإحصاءات" else "إظهار الإحصاءات",
            "حفظ لقطة شاشة",
            "قطع الاتصال وإغلاق"
        )
        AlertDialog.Builder(this)
            .setTitle("العرض بملء الشاشة")
            .setItems(items) { _, which ->
                when (which) {
                    0 -> { userExitedViewer = true; setViewerMode(false) }
                    1 -> remoteTouchSwitch.isChecked = !remoteTouchSwitch.isChecked
                    2 -> audioOutputSwitch.setChecked(!audioOutputEnabled) // UI thread only; callbacks read the volatile flag
                    3 -> toggleStats()
                    4 -> saveScreenshot()
                    5 -> finish()
                }
            }
            .setNegativeButton("إلغاء", null)
            .show()
    }

    private fun toggleStats() {
        showStats = !showStats
        prefs.edit().putBoolean(KEY_SHOW_STATS, showStats).apply()
        statsOverlay.visibility = if (showStats && viewerMode) View.VISIBLE else View.GONE
        if (showStats) { statsBytes.set(0L); statsWindowStartMs = SystemClock.elapsedRealtime(); updateStatsOverlay() }
    }

    private fun updateStatsOverlay() {
        val now = SystemClock.elapsedRealtime()
        val elapsedMs = (now - statsWindowStartMs).coerceAtLeast(1L)
        val megabits = statsBytes.getAndSet(0L) * 8.0 / elapsedMs / 1000.0
        statsWindowStartMs = now
        val (width, height) = synchronized(codecConfigLock) { lastWidth to lastHeight }
        val stats = decoderStats
        statsOverlay.text = String.format(
            Locale.US, "%d×%d\n%.1f إطار/ث\n%.1f ميغابت/ث\nفك: %.0f مللي\nمُسقطة: %d",
            width, height, stats?.fps ?: 0.0, megabits, stats?.decodeMs ?: 0.0, stats?.dropped ?: 0L
        )
    }

    /** Copies the visible video frame and stores it as a PNG (Pictures/B-Link on Android 10+). */
    private fun saveScreenshot() {
        if (!::surfaceView.isInitialized || surfaceView.width <= 0 || surfaceView.height <= 0 || !surfaceView.holder.surface.isValid) {
            Toast.makeText(this, "لا توجد صورة لحفظها بعد.", Toast.LENGTH_SHORT).show()
            return
        }
        val bitmap = Bitmap.createBitmap(surfaceView.width, surfaceView.height, Bitmap.Config.ARGB_8888)
        PixelCopy.request(surfaceView, bitmap, { result ->
            if (result == PixelCopy.SUCCESS) {
                Thread {
                    val saved = storeBitmap(bitmap)
                    bitmap.recycle()
                    runOnUiThread {
                        Toast.makeText(this, if (saved) "تم حفظ لقطة الشاشة." else "تعذر حفظ لقطة الشاشة.", Toast.LENGTH_SHORT).show()
                    }
                }.start()
            } else {
                bitmap.recycle()
                Toast.makeText(this, "تعذر التقاط الصورة الحالية.", Toast.LENGTH_SHORT).show()
            }
        }, Handler(Looper.getMainLooper()))
    }

    private fun storeBitmap(bitmap: Bitmap): Boolean = runCatching {
        val name = "B-Link-" + SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date()) + ".png"
        if (Build.VERSION.SDK_INT >= 29) {
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, name)
                put(MediaStore.Images.Media.MIME_TYPE, "image/png")
                put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/B-Link")
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
            val uri = contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
            if (uri == null) false else {
                val written = contentResolver.openOutputStream(uri)?.use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) } ?: false
                values.clear()
                values.put(MediaStore.Images.Media.IS_PENDING, 0)
                contentResolver.update(uri, values, null, null)
                written
            }
        } else {
            val directory = getExternalFilesDir(Environment.DIRECTORY_PICTURES)
            if (directory == null) false else File(directory, name).outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        }
    }.getOrDefault(false)

    @Deprecated("Back navigation for API 26 compatibility")
    override fun onBackPressed() {
        // In the viewer, Back opens the menu so a stray swipe never drops the live session.
        if (viewerMode) showViewerMenu() else super.onBackPressed()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && viewerMode) applyImmersive(true)
    }

    private fun handleRemoteTouch(event: MotionEvent): Boolean {
        if (!controlEnabled) return false
        val action = when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> RemoteTouchProtocol.ACTION_DOWN
            MotionEvent.ACTION_POINTER_DOWN -> RemoteTouchProtocol.ACTION_POINTER_DOWN
            MotionEvent.ACTION_MOVE -> RemoteTouchProtocol.ACTION_MOVE
            MotionEvent.ACTION_POINTER_UP -> RemoteTouchProtocol.ACTION_POINTER_UP
            MotionEvent.ACTION_UP -> RemoteTouchProtocol.ACTION_UP
            MotionEvent.ACTION_CANCEL -> RemoteTouchProtocol.ACTION_CANCEL
            else -> return true
        }
        val now = SystemClock.elapsedRealtime()
        if (action == RemoteTouchProtocol.ACTION_DOWN) {
            touchGestureStartedAt = now
            touchGestureActive = true
            lastMoveSentAt = 0L
        }
        if (!touchGestureActive && action != RemoteTouchProtocol.ACTION_CANCEL) {
            // Recover if the first DOWN was lost by the best-effort UDP path.
            touchGestureStartedAt = now
            touchGestureActive = true
        }
        val elapsed = (now - touchGestureStartedAt).coerceIn(0L, RemoteTouchProtocol.MAX_GESTURE_DURATION_MS.toLong()).toInt()
        if (now - touchGestureStartedAt > RemoteTouchProtocol.MAX_GESTURE_DURATION_MS) {
            cancelRemoteGesture()
            touchGestureActive = false
            return true
        }
        if (action == RemoteTouchProtocol.ACTION_MOVE && now - lastMoveSentAt < MOVE_INTERVAL_MS) return true
        if (action == RemoteTouchProtocol.ACTION_MOVE) lastMoveSentAt = now

        val actionPointerId = when (action) {
            RemoteTouchProtocol.ACTION_DOWN, RemoteTouchProtocol.ACTION_POINTER_DOWN,
            RemoteTouchProtocol.ACTION_POINTER_UP, RemoteTouchProtocol.ACTION_UP ->
                if (event.pointerCount > 0) event.getPointerId(event.actionIndex) else RemoteTouchProtocol.ACTION_POINTER_NONE
            else -> RemoteTouchProtocol.ACTION_POINTER_NONE
        }

        val pointers = if (action == RemoteTouchProtocol.ACTION_CANCEL) emptyList() else {
            if (event.pointerCount !in 1..RemoteTouchProtocol.MAX_POINTERS) {
                cancelRemoteGesture()
                touchGestureActive = false
                return true
            }
            val mapped = ArrayList<RemoteTouchProtocol.Pointer>(event.pointerCount)
            for (index in 0 until event.pointerCount) {
                val pointerId = event.getPointerId(index)
                val clamp = action == RemoteTouchProtocol.ACTION_MOVE ||
                    action == RemoteTouchProtocol.ACTION_UP || action == RemoteTouchProtocol.ACTION_POINTER_UP ||
                    (action == RemoteTouchProtocol.ACTION_POINTER_DOWN && pointerId != actionPointerId)
                val point = mapTouchToVideo(event.getX(index), event.getY(index), clamp = clamp)
                if (point == null) {
                    cancelRemoteGesture()
                    touchGestureActive = false
                    return true
                }
                mapped += RemoteTouchProtocol.Pointer(pointerId, point.first, point.second)
            }
            mapped
        }

        val sequence = nextTouchSequence()
        val payload = runCatching {
            RemoteTouchProtocol.encode(
                RemoteTouchProtocol.TouchEvent(action, actionPointerId, sequence, elapsed, pointers)
            )
        }.getOrNull() ?: return true
        try {
            val sent = receiver?.sendControl(payload) == true
            if (action != RemoteTouchProtocol.ACTION_MOVE && !sent) {
                stateView.text = "لا توجد شاشة مقترنة حالياً. اربط هاتف المصدر أولاً."
            }
        } finally {
            payload.fill(0)
            if (action == RemoteTouchProtocol.ACTION_UP || action == RemoteTouchProtocol.ACTION_CANCEL) {
                lastMoveSentAt = 0L
                touchGestureStartedAt = 0L
                touchGestureActive = false
            }
        }
        return true
    }

    private fun nextTouchSequence(): Int {
        touchSequence++
        if (touchSequence == 0) touchSequence++
        return touchSequence
    }

    private fun cancelRemoteGesture() {
        val now = SystemClock.elapsedRealtime()
        val elapsed = if (touchGestureStartedAt == 0L) 0 else
            (now - touchGestureStartedAt).coerceIn(0L, RemoteTouchProtocol.MAX_GESTURE_DURATION_MS.toLong()).toInt()
        val payload = runCatching {
            RemoteTouchProtocol.encode(RemoteTouchProtocol.TouchEvent(
                RemoteTouchProtocol.ACTION_CANCEL,
                RemoteTouchProtocol.ACTION_POINTER_NONE,
                nextTouchSequence(), elapsed, emptyList()
            ))
        }.getOrNull() ?: return
        try { receiver?.sendControl(payload) } finally { payload.fill(0) }
        lastMoveSentAt = 0L
        touchGestureStartedAt = 0L
        touchGestureActive = false
    }

    /** Remove letterboxing; terminal UP events clamp to the image edge to close a swipe. */
    private fun mapTouchToVideo(touchX: Float, touchY: Float, clamp: Boolean = false): Pair<Float, Float>? {
        val point = RemoteTouchCoordinates.map(
            touchX = touchX,
            touchY = touchY,
            viewWidth = surfaceView.width.toFloat(),
            viewHeight = surfaceView.height.toFloat(),
            videoWidth = lastWidth.toFloat(),
            videoHeight = lastHeight.toFloat(),
            clampToImage = clamp
        ) ?: return null
        return point.x to point.y
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        decoder?.close()
        decoder = H264SurfaceDecoder(holder.surface, onStats = { decoderStats = it }) { message -> runOnUiThread { stateView.text = message } }
        val cached = synchronized(codecConfigLock) {
            val config = lastCodecConfig?.copyOf()
            if (config != null && lastWidth > 0 && lastHeight > 0) Triple(lastWidth, lastHeight, config) else null
        }
        if (cached != null) {
            try { decoder?.configure(cached.first, cached.second, cached.third) }
            finally { cached.third.fill(0) }
        }
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) = Unit

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        decoder?.close()
        decoder = null
    }

    override fun onState(state: String) {
        // Tear down the previous audio session synchronously on the native callback
        // thread before a following CONNECTED/AAC-config callback can reuse it.
        // Only UI state is deferred to the main thread.
        if (state == "DISCONNECTED" || state == "STOPPED") stopAudioDecoder()
        runOnUiThread {
            receiverConnected = state == "CONNECTED" || state == "RECONNECTING"
            applyKeepScreenAwake()
            if (state == "CONNECTED") userExitedViewer = false
            if ((state == "DISCONNECTED" || state == "STOPPED") && viewerMode) setViewerMode(false)
            else updateReceiverLayoutMode()
            if (state == "RECONNECTING" && viewerMode) showViewerHint("انقطع التدفق مؤقتاً · جارٍ إعادة الاتصال…")
            renderReceiverState(state)
            stateView.text = when (state) {
                "LISTENING" -> "في انتظار هاتف مرسل موثوق…"
                "CONNECTED" -> "تم الاتصال المشفّر. في انتظار الفيديو…"
                "RECONNECTING" -> "انقطع تدفق البيانات مؤقتاً. جارٍ إعادة الاتصال المشفّر تلقائياً…"
                "DISCONNECTED" -> "انقطع اتصال المرسل. في انتظار إعادة الاتصال…"
                else -> state
            }
            val enabled = prefs.getBoolean(KEY_SOUND, true)
            when (state) {
                "CONNECTED" -> sounds.connected(enabled)
                "DISCONNECTED" -> sounds.disconnected(enabled)
            }
        }
    }

    override fun onVideoConfig(width: Int, height: Int, codecSpecificData: ByteArray) {
        val copy = codecSpecificData.copyOf()
        synchronized(codecConfigLock) {
            lastWidth = width
            lastHeight = height
            lastCodecConfig?.fill(0)
            lastCodecConfig = copy.copyOf()
        }
        decoder?.configure(width, height, copy)
        copy.fill(0)
        // First picture of a session: switch to the full-screen viewer (unless the owner left it).
        runOnUiThread {
            if (isFinishing || isDestroyed) return@runOnUiThread
            if (!userExitedViewer && !viewerMode) setViewerMode(true)
            else if (viewerMode) applyViewerOrientation()
            else updateReceiverLayoutMode()
            fitVideoSurface()
        }
    }

    override fun onVideoFrame(ptsUs: Long, keyFrame: Boolean, data: ByteArray) {
        statsBytes.addAndGet(data.size.toLong())
        try { decoder?.queueFrame(ptsUs, keyFrame, data) }
        finally { data.fill(0) }
    }

    override fun onAudioConfig(sampleRate: Int, channels: Int, codecSpecificData: ByteArray) {
        val configCopy = codecSpecificData.copyOf()
        codecSpecificData.fill(0)
        try {
            // JNI invokes this callback on its native worker, never read Android Views here.
            val active = synchronized(audioDecoderLock) {
                audioDecoder ?: AacAudioDecoder { message ->
                    runOnUiThread { stateView.text = message }
                }.also { audioDecoder = it }
            }
            active.configure(sampleRate, channels, configCopy)
            active.setMuted(!audioOutputEnabled)
            active.setVolume(audioOutputVolume)
        } finally { configCopy.fill(0) }
    }

    private fun stopAudioDecoder() {
        val active = synchronized(audioDecoderLock) {
            audioDecoder.also { audioDecoder = null }
        }
        active?.close()
    }

    private fun applyKeepScreenAwake() {
        val keepAwake = receiverConnected &&
            ::keepScreenAwakeSwitch.isInitialized && keepScreenAwakeSwitch.isChecked
        if (keepAwake) window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        else window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    override fun onAudioFrame(ptsUs: Long, data: ByteArray) {
        try { audioDecoder?.queueFrame(ptsUs, data) }
        finally { data.fill(0) }
    }

    override fun onDestroy() {
        statsHandler.removeCallbacks(statsTick)
        receiverPulse?.cancel()
        window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        pairingHandler.removeCallbacks(pairingExpiryTask)
        stopNsdAdvertisement()
        receiver?.close()
        receiver = null
        decoder?.close()
        decoder = null
        stopAudioDecoder()
        sounds.close()
        pairingCode = ""
        synchronized(codecConfigLock) {
            lastCodecConfig?.fill(0)
            lastCodecConfig = null
            lastWidth = 0
            lastHeight = 0
        }
        super.onDestroy()
    }

    private fun startReceiver() {
        var lastError: Exception? = null
        for (offset in 0 until PORT_ATTEMPTS) {
            val candidate = DEFAULT_PORT + offset
            try {
                receiver = NativeVideoReceiver(this, candidate, pairingCode)
                port = candidate
                lastError = null
                break
            } catch (error: Exception) {
                lastError = error
            }
        }
        if (receiver == null) {
            val message = "تعذر تشغيل المستقبل: ${lastError?.message ?: "المنافذ $DEFAULT_PORT–${DEFAULT_PORT + PORT_ATTEMPTS - 1} مشغولة"}"
            stateView.text = message
            expiryView.text = "الاقتران غير متاح"
            showQrUnavailable("لا يمكن إنشاء QR لأن مستقبل الشبكة لم يبدأ. $message")
            return
        }
        pairingExpiresAt = SystemClock.elapsedRealtime() + PAIRING_LIFETIME_MS
        pairingQrExpiresAtEpochMs = System.currentTimeMillis() + PAIRING_LIFETIME_MS
        codeView.text = pairingCode
        refreshNetworkPresentation()
        updateExpiryText(PAIRING_LIFETIME_MS)
        refreshPairingQr()
        startNsdAdvertisement()
        pairingHandler.removeCallbacks(pairingExpiryTask)
        pairingHandler.post(pairingExpiryTask)
    }

    private fun rotatePairingCode(automatic: Boolean) {
        val newCode = createPairingCode()
        val activeReceiver = receiver
        val rotated = if (activeReceiver == null) false else activeReceiver.rotatePairingCode(newCode)
        if (!rotated) {
            if (activeReceiver != null) {
                activeReceiver.close()
                receiver = null
            }
            pairingCode = newCode
            codeView.text = "جارٍ التحديث…"
            startReceiver()
            return
        }
        pairingCode = newCode
        pairingExpiresAt = SystemClock.elapsedRealtime() + PAIRING_LIFETIME_MS
        pairingQrExpiresAtEpochMs = System.currentTimeMillis() + PAIRING_LIFETIME_MS
        codeView.text = pairingCode
        updateExpiryText(PAIRING_LIFETIME_MS)
        refreshPairingQr()
        pairingHandler.removeCallbacks(pairingExpiryTask)
        pairingHandler.post(pairingExpiryTask)
        stateView.text = if (automatic) "تم تجديد رمز الاقتران تلقائياً. الجلسة المشفّرة الحالية مستمرة."
        else "تم إنشاء رمز جديد. الجلسة المشفّرة الحالية مستمرة."
    }

    private fun showQrUnavailable(message: String) {
        currentQrPayload = ""
        qrImageView.setImageDrawable(null)
        qrImageView.visibility = View.GONE
        qrImageView.contentDescription = message
        qrStatusView.text = message
        qrStatusView.visibility = View.VISIBLE
        if (::stateView.isInitialized) stateView.text = message
    }

    private fun refreshPairingQr() {
        if (!::qrImageView.isInitialized || !::qrStatusView.isInitialized) return
        val host = preferredLocalIpv4Address()
        if (host.isEmpty()) {
            showQrUnavailable("اتصل بشبكة Wi-Fi محلية على هذا الهاتف. سيظهر رمز QR تلقائياً عند توفر عنوان شبكة صالح.")
            return
        }
        val payloadResult = runCatching {
            PairingQrCodec.encode(host, port, pairingCode, pairingQrExpiresAtEpochMs)
        }
        val payload = payloadResult.getOrNull()
        if (payload == null) {
            showQrUnavailable("تعذر تجهيز بيانات QR: ${payloadResult.exceptionOrNull()?.message ?: "بيانات الاقتران غير صالحة"}")
            return
        }
        if (payload == currentQrPayload && qrImageView.drawable != null) {
            qrImageView.visibility = View.VISIBLE
            qrStatusView.visibility = View.GONE
            return
        }
        val bitmapResult = runCatching { PairingQrCodec.createBitmap(payload, 480) }
        val bitmap = bitmapResult.getOrNull()
        if (bitmap == null) {
            showQrUnavailable("تعذر إنشاء صورة QR: ${bitmapResult.exceptionOrNull()?.message ?: "خطأ في مكتبة الرمز"}")
            return
        }
        qrImageView.setImageBitmap(bitmap)
        qrImageView.visibility = View.VISIBLE
        qrStatusView.visibility = View.GONE
        qrImageView.contentDescription = "رمز QR صالح للاقتران مع $host والمنفذ $port وينتهي خلال عشر دقائق"
        currentQrPayload = payload
        if (::stateView.isInitialized && (stateView.text.startsWith("اتصل بشبكة Wi-Fi") ||
                stateView.text.startsWith("تعذر تجهيز بيانات QR") ||
                stateView.text.startsWith("تعذر إنشاء صورة QR"))) {
            stateView.text = "رمز QR جاهز. امسحه من الهاتف المرسل لإتمام الاقتران."
        }
    }


    @Suppress("DEPRECATION")
    private fun startNsdAdvertisement() {
        if (nsdRegistered || nsdManager != null) return
        val manager = getSystemService(NSD_SERVICE) as? NsdManager ?: return
        nsdManager = manager
        val model = Build.MODEL.replace(Regex("[^A-Za-z0-9_-]"), "-").take(18).ifBlank { "Android" }
        val info = NsdServiceInfo().apply {
            serviceName = "B-Link-Android-$model"
            serviceType = NSD_SERVICE_TYPE
            port = this@ReceiverActivity.port
        }
        runCatching {
            manager.registerService(info, NsdManager.PROTOCOL_DNS_SD, nsdRegistrationListener)
        }.onFailure {
            nsdManager = null
            stateView.text = "تعذر بدء اكتشاف الأجهزة: ${it.message ?: "خطأ شبكة"}. ما زال QR متاحاً."
        }
    }

    private fun stopNsdAdvertisement() {
        val manager = nsdManager ?: return
        runCatching { manager.unregisterService(nsdRegistrationListener) }
        nsdRegistered = false
        nsdManager = null
    }

    private fun updateExpiryText(remainingMs: Long) {
        val totalSeconds = (remainingMs + 999L) / 1000L
        expiryView.text = String.format(Locale.ROOT, "ينتهي الرمز خلال %02d:%02d", totalSeconds / 60L, totalSeconds % 60L)
    }

    private fun createPairingCode(): String {
        val bytes = ByteArray(10)
        SecureRandom().nextBytes(bytes)
        val alphabet = "0123456789abcdef"
        return buildString(20) {
            for (byte in bytes) {
                val value = byte.toInt() and 0xff
                append(alphabet[value ushr 4])
                append(alphabet[value and 0x0f])
            }
        }.also { bytes.fill(0) }
    }

    /**
     * Prefer the active Wi-Fi/Ethernet route from ConnectivityManager. Interface
     * name ordering remains a fallback for older/vendor hotspot implementations.
     * This avoids creating a QR that points at a VPN, cellular or stale adapter.
     */
    private fun preferredLocalIpv4Address(): String {
        return activeLocalIpv4Address() ?: localIpv4Addresses().split(',').firstOrNull()?.trim().orEmpty()
    }

    private fun activeLocalIpv4Address(): String? = runCatching {
        val connectivity = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val network = connectivity.activeNetwork ?: return@runCatching null
        val capabilities = connectivity.getNetworkCapabilities(network) ?: return@runCatching null
        if (capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return@runCatching null
        val localTransport = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
        if (!localTransport) return@runCatching null
        connectivity.getLinkProperties(network)?.linkAddresses
            ?.mapNotNull { it.address as? Inet4Address }
            ?.firstOrNull { isPrivateLanAddress(it) }
            ?.hostAddress
    }.getOrNull()

    private fun localIpv4Addresses(): String = try {
        val interfaceAddresses = Collections.list(NetworkInterface.getNetworkInterfaces())
            .filter { it.isUp && !it.isLoopback }
            .sortedBy { network ->
                val name = network.name.lowercase(Locale.ROOT)
                when {
                    name.startsWith("wlan") || name.startsWith("wifi") -> 0
                    name.startsWith("ap") || name.startsWith("swlan") -> 1
                    name.startsWith("p2p") -> 2
                    name.startsWith("tun") || name.startsWith("tap") -> 4
                    else -> 3
                }
            }
            .flatMap { Collections.list(it.inetAddresses) }
            .filterIsInstance<Inet4Address>()
            .filter { isPrivateLanAddress(it) }
            .mapNotNull { it.hostAddress }
            .filter { it.isNotBlank() }
            .distinct()
        val preferred = activeLocalIpv4Address()
        (if (preferred != null) listOf(preferred) + interfaceAddresses.filterNot { it == preferred }
            else interfaceAddresses).distinct().joinToString(", ")
    } catch (_: Exception) { "" }

    private fun isPrivateLanAddress(address: Inet4Address): Boolean {
        val octets = address.address.map { it.toInt() and 0xff }
        return octets.size == 4 && !address.isLoopbackAddress && !address.isLinkLocalAddress &&
            (octets[0] == 10 || (octets[0] == 172 && octets[1] in 16..31) ||
                (octets[0] == 192 && octets[1] == 168))
    }

    private fun card() = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(14), dp(13), dp(14), dp(13))
        background = rounded(CARD, 20).apply { setStroke(dp(1), Color.argb(28, 255, 255, 255)) }
    }

    private fun text(value: String, size: Float, color: Int, bold: Boolean = false) = TextView(this).apply {
        text = value
        textSize = size
        setTextColor(color)
        textAlignment = View.TEXT_ALIGNMENT_VIEW_START
        if (bold) setTypeface(typeface, Typeface.BOLD)
    }

    private fun button(label: String, color: Int, action: () -> Unit) = Button(this).apply {
        text = label
        isAllCaps = false
        textSize = 13f
        minHeight = dp(48)
        setTextColor(Color.WHITE)
        background = rounded(color, 11)
        setOnClickListener { action() }
    }

    private fun rounded(color: Int, radius: Int) = GradientDrawable().apply {
        setColor(color)
        cornerRadius = dp(radius).toFloat()
    }

    private fun matchWrap(top: Int = 0) = LinearLayout.LayoutParams(
        LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
    ).apply { if (top > 0) topMargin = dp(top) }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()

    companion object {
        private const val DEFAULT_PORT = 47000
        private const val KEY_SHOW_STATS = "show_stream_stats"
        private const val PORT_ATTEMPTS = 10
        private const val PAIRING_LIFETIME_MS = 10 * 60 * 1000L
        private const val NSD_SERVICE_TYPE = "_blink._udp."
        private const val MOVE_INTERVAL_MS = 20L
        private const val PREFS = "blink_settings"
        private const val KEY_SOUND = "sound_alerts_enabled"
        private const val KEY_KEEP_SCREEN_AWAKE = "keep_screen_awake_during_receive"
        private const val BACKGROUND = 0xFF0B1220.toInt()
        private const val CARD = 0xFF142236.toInt()
        private const val MUTED = 0xFFB4C3D6.toInt()
        private const val ACCENT = 0xFF20BFD8.toInt()
        private const val ACCENT_BUTTON = 0xFF0E7C90.toInt()
        private const val SECONDARY = 0xFF2A3D54.toInt()
    }
}
