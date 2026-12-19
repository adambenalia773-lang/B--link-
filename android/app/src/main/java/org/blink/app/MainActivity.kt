package org.blink.app

import android.app.Activity
import android.app.AlertDialog
import android.Manifest
import android.content.pm.PackageManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.media.projection.MediaProjectionManager
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.text.InputFilter
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.InputMethodManager
import android.animation.ObjectAnimator
import android.widget.AdapterView
import android.widget.ArrayAdapter
import android.widget.ProgressBar
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ImageView
import android.widget.ScrollView
import android.widget.Spinner
import android.widget.Switch
import android.widget.TextView
import org.blink.app.capture.CaptureService
import org.blink.app.capture.VideoQualityProfile
import org.blink.app.capture.AudioStreamProfile
import com.google.zxing.integration.android.IntentIntegrator
import java.net.Inet4Address
import java.util.ArrayDeque
import java.util.LinkedHashMap

/** B-Link Nova home screen: guided sender setup, capture quality and explicit remote-control consent. */
class MainActivity : Activity() {
    private lateinit var status: TextView
    private lateinit var statusDetails: TextView
    private lateinit var stopButton: Button
    private lateinit var homeView: View
    private lateinit var settingsView: View
    private var onSettings = false
    private var settingsTab = 0
    private var selectSettingsTab: (Int) -> Unit = {}
    private lateinit var homeRoot: LinearLayout
    private lateinit var statusCardView: LinearLayout
    private lateinit var statusDot: View
    private lateinit var statusChip: TextView
    private lateinit var statusProgress: ProgressBar
    private lateinit var summaryVideo: TextView
    private lateinit var summaryAudio: TextView
    private lateinit var summaryControl: TextView
    private lateinit var controlServiceStatus: TextView
    private lateinit var controlKeyboardStatus: TextView
    private var pulseAnimator: ObjectAnimator? = null
    private var uiState = UiState.IDLE
    private lateinit var projectionManager: MediaProjectionManager
    private lateinit var receiverHost: EditText
    private lateinit var receiverPort: EditText
    private lateinit var pairingCode: EditText
    private lateinit var qualitySpinner: Spinner
    private lateinit var remoteControlSwitch: Switch
    private lateinit var soundSwitch: Switch
    private lateinit var systemAudioSwitch: Switch
    private lateinit var audioQualitySpinner: Spinner
    private lateinit var audioEnhancementSwitch: Switch
    private lateinit var recordSwitch: Switch
    private lateinit var discoveryStatus: TextView
    private lateinit var discoveredDevices: LinearLayout
    private var discoveryButton: Button? = null
    private var discoveryGeneration = 0
    private val resolvingServiceNames = HashSet<String>()
    private val activeNsdServiceNames = HashSet<String>()
    private val pendingNsdResolves = ArrayDeque<NsdServiceInfo>()
    private var resolvingNsdServiceName: String? = null
    private var statusReceiverRegistered = false
    private var capturePermissionPending = false
    private var nsdManager: NsdManager? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private var multicastLock: WifiManager.MulticastLock? = null
    private data class DiscoveredReceiver(val name: String, val host: String, val port: Int)
    private val discoveredReceivers = LinkedHashMap<String, DiscoveredReceiver>()
    private var updatingRemoteSwitch = false
    private val prefs by lazy { getSharedPreferences(PREFS, Context.MODE_PRIVATE) }
    private val sounds by lazy { SoundFeedback() }

    private val captureStatusReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != CaptureService.ACTION_STATUS) return
            val message = intent.getStringExtra(CaptureService.EXTRA_STATUS) ?: return
            showServiceStatus(message)
            val enabled = prefs.getBoolean(KEY_SOUND, true)
            when {
                message.contains("Secure connection established", true) ||
                    message.contains("CONNECTED", true) || message.contains("تم إنشاء الاتصال المشفّر") -> sounds.connected(enabled)
                message.contains("disconnected", true) || message.contains("failed", true) ||
                    message.contains("stopped", true) || message.contains("انقطع") ||
                    message.contains("فشل") || message.contains("توقفت") -> sounds.disconnected(enabled)
            }
        }
    }

    override fun onStart() {
        super.onStart()
        val filter = IntentFilter(CaptureService.ACTION_STATUS)
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(captureStatusReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            registerReceiver(captureStatusReceiver, filter)
        }
        statusReceiverRegistered = true
        // Re-opened or rotated while a session runs: show the real state, not "ready".
        if (CaptureService.isActive) {
            stopButton.visibility = View.VISIBLE
            CaptureService.lastStatus?.let { showServiceStatus(it) } ?: renderState(UiState.LIVE)
        } else {
            renderState(uiState)
        }
    }

    override fun onStop() {
        if (statusReceiverRegistered) {
            unregisterReceiver(captureStatusReceiver)
            statusReceiverRegistered = false
        }
        stopDiscovery()
        pulseAnimator?.cancel()
        pulseAnimator = null
        super.onStop()
    }

    override fun onDestroy() {
        pulseAnimator?.cancel()
        sounds.close()
        super.onDestroy()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        projectionManager = getSystemService(MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        window.statusBarColor = Color.rgb(11, 18, 32)
        window.navigationBarColor = Color.rgb(11, 18, 32)
        // Both screens are built once so every control keeps its value while the user navigates.
        settingsView = buildSettingsScreen()
        homeView = buildHomeScreen()
        showHome()
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED &&
            !prefs.getBoolean(KEY_ASKED_NOTIFICATIONS, false)) {
            // Without this, Android 13+ hides the "stop sharing" notification during a session.
            prefs.edit().putBoolean(KEY_ASKED_NOTIFICATIONS, true).apply()
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFICATION_PERMISSION)
        }
        handleLaunchIntent(intent)
    }

    override fun onNewIntent(intent: Intent?) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleLaunchIntent(intent)
    }

    /** The Quick Settings tile asks for the QR scanner directly. */
    private fun handleLaunchIntent(launch: Intent?) {
        if (launch?.action != ACTION_QUICK_SEND) return
        launch.action = null // do not repeat after a rotation
        showHome()
        startQrScan()
    }

    private enum class UiState(val label: String, val color: Int) {
        IDLE("جاهز", 0xFF8FA3BA.toInt()),
        CONNECTING("جارٍ الاتصال", 0xFFFFC16B.toInt()),
        LIVE("البث يعمل", 0xFF3DDC97.toInt()),
        ERROR("تنبيه", 0xFFFF7A7A.toInt())
    }

    private fun newScreen(): Pair<ScrollView, LinearLayout> {
        val scroll = ScrollView(this).apply {
            setBackgroundColor(Color.rgb(11, 18, 32))
            isFillViewport = true
        }
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutDirection = View.LAYOUT_DIRECTION_RTL
            setPadding(dp(20), dp(20), dp(20), dp(28))
        }
        scroll.addView(root)
        UiKit.applyInsets(root, scroll, dp(20), dp(20), dp(20), dp(28))
        return scroll to root
    }

    private fun showHome() {
        onSettings = false
        setContentView(homeView)
        refreshSummary()
        UiKit.enterChildren(homeRoot)
    }

    private fun showSettings(tab: Int = settingsTab) {
        onSettings = true
        setContentView(settingsView)
        selectSettingsTab(tab)
        refreshControlStatus()
    }

    @Deprecated("Back navigation for API 26 compatibility")
    override fun onBackPressed() {
        if (onSettings) showHome() else super.onBackPressed()
    }

    override fun onResume() {
        super.onResume()
        // The user may have just returned from Android's accessibility / keyboard settings.
        refreshControlStatus()
        refreshSummary()
    }

    /** Home: only what most people need. Everything else lives in Settings. */
    private fun buildHomeScreen(): View {
        val (scroll, root) = newScreen()
        homeRoot = root

        val brandRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val mark = ImageView(this).apply {
            setImageResource(R.drawable.b_link_nova_logo)
            scaleType = ImageView.ScaleType.FIT_CENTER
            contentDescription = "شعار B-Link Nova"
            layoutParams = LinearLayout.LayoutParams(dp(58), dp(58))
        }
        val brandText = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_VERTICAL
            setPaddingRelative(dp(12), 0, 0, 0)
        }
        brandText.addView(text("B-LINK NOVA", 21f, Color.WHITE, true))
        brandText.addView(text("شاشة هاتفك على أي جهاز", 13f, MUTED))
        brandRow.addView(mark)
        brandRow.addView(brandText)
        brandRow.addView(View(this), LinearLayout.LayoutParams(0, 1, 1f))
        brandRow.addView(actionButton("مساعدة", Color.rgb(37, 53, 75)) {
            showQuickGuide()
        }.apply {
            textSize = 14f
            minHeight = dp(48)
            contentDescription = "فتح دليل استخدام B-Link Nova"
            startIcon(R.drawable.ic_help)
        })
        root.addView(brandRow)
        root.addView(text("اعرض شاشة هاتفك على جهاز آخر عبر الواي فاي. الاتصال مشفّر ولا يحتاج إنترنت أو حساباً.", 14f, MUTED).apply {
            setPadding(0, dp(12), 0, dp(16))
        })

        // Live status: coloured dot + label, progress bar while connecting, details line while streaming.
        statusCardView = card()
        val stateRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        statusDot = View(this).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(UiState.IDLE.color)
            }
        }
        stateRow.addView(statusDot, LinearLayout.LayoutParams(dp(10), dp(10)))
        statusChip = text(UiState.IDLE.label, 13f, UiState.IDLE.color, true).apply {
            setPaddingRelative(dp(8), 0, 0, 0)
        }
        stateRow.addView(statusChip)
        statusCardView.addView(stateRow)
        status = text("جاهز. اختر ما تريد فعله.", 16f, Color.WHITE)
        status.setPadding(0, dp(8), 0, 0)
        statusCardView.addView(status)
        statusProgress = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply {
            isIndeterminate = true
            indeterminateTintList = ColorStateList.valueOf(WARNING)
            visibility = View.GONE
        }
        statusCardView.addView(statusProgress, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, dp(4)).apply { topMargin = dp(10) })
        statusDetails = text("", 12f, MUTED).apply {
            setPadding(0, dp(6), 0, 0)
            visibility = View.GONE
        }
        statusCardView.addView(statusDetails)
        root.addView(statusCardView, matchWrap())
        renderState(UiState.IDLE)

        root.addView(bigAction(R.drawable.ic_screen_send, "إرسال شاشة هذا الهاتف", "امسح الرمز الظاهر على الجهاز المستقبل",
            Color.rgb(10, 98, 120), Color.rgb(14, 124, 144)) { startQrScan() }, matchWrap(14))
        root.addView(bigAction(R.drawable.ic_screen_receive, "استقبال شاشة على هذا الهاتف", "سيظهر رمز ليمسحه الجهاز المرسل",
            Color.rgb(43, 63, 94), Color.rgb(58, 85, 128)) {
            startActivity(Intent(this@MainActivity, ReceiverActivity::class.java))
        }, matchWrap(10))

        // Hidden until a session is starting or running, so it never competes with the main actions.
        stopButton = actionButton("إيقاف البث الحالي", Color.rgb(94, 43, 54)) {
            startService(Intent(this, CaptureService::class.java).setAction(CaptureService.ACTION_STOP))
            setStatus("تم إرسال طلب إيقاف البث والتسجيل.", UiState.IDLE)
            stopButton.visibility = View.GONE
        }.apply { visibility = View.GONE }
        root.addView(stopButton, matchWrap(10))

        val summaryCard = card()
        summaryCard.addView(text("إعداداتك الحالية · اضغط أي خيار لتعديله", 13f, MUTED, true))
        val chips = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        summaryVideo = summaryChip(0, R.drawable.ic_video)
        summaryAudio = summaryChip(1, R.drawable.ic_audio)
        summaryControl = summaryChip(2, R.drawable.ic_control)
        listOf(summaryVideo, summaryAudio, summaryControl).forEach {
            chips.addView(it, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginStart = dp(3); marginEnd = dp(3)
            })
        }
        summaryCard.addView(chips, matchWrap(10))
        root.addView(summaryCard, matchWrap(14))

        val stepsCard = card()
        stepsCard.addView(text("كيف أبدأ؟", 15f, Color.WHITE, true))
        stepsCard.addView(stepRow("١", "على الجهاز المستقبل: افتح B-Link Nova واضغط «استقبال»."))
        stepsCard.addView(stepRow("٢", "على هذا الهاتف: اضغط «إرسال» وامسح الرمز."))
        stepsCard.addView(stepRow("٣", "وافق على مشاركة الشاشة عندما يسألك Android."))
        stepsCard.addView(text("يجب أن يكون الجهازان على شبكة واي فاي واحدة.", 13f, WARNING).apply {
            setPadding(0, dp(6), 0, 0)
        })
        root.addView(stepsCard, matchWrap(14))

        root.addView(actionButton("الإعدادات", Color.rgb(37, 53, 75)) { showSettings() }.apply {
            startIcon(R.drawable.ic_sliders)
            contentDescription = "فتح الإعدادات: الفيديو والصوت والتحكم عن بُعد وطرق الاتصال"
        }, matchWrap(14))
        return scroll
    }

    /** Settings: four tabs so each screen is short and focused. */
    private fun buildSettingsScreen(): View {
        val (scroll, root) = newScreen()

        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        header.addView(actionButton("رجوع", Color.rgb(37, 53, 75)) { showHome() }.apply {
            startIcon(R.drawable.ic_back)
            textSize = 14f
            minHeight = dp(48)
            contentDescription = "الرجوع إلى الشاشة الرئيسية"
        })
        header.addView(text("الإعدادات", 22f, Color.WHITE, true).apply { setPaddingRelative(dp(14), 0, 0, 0) })
        root.addView(header)

        val tabTitles = listOf("الفيديو", "الصوت", "التحكم", "الاتصال")
        val tabIcons = listOf(R.drawable.ic_video, R.drawable.ic_audio, R.drawable.ic_control, R.drawable.ic_qr)
        val sections = tabTitles.map { LinearLayout(this).apply { orientation = LinearLayout.VERTICAL } }
        val tabRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(dp(4), dp(4), dp(4), dp(4))
            background = rounded(CARD, 16)
        }
        val tabViews = tabTitles.mapIndexed { index, title ->
            TextView(this).apply {
                text = title
                textSize = 14f
                setTypeface(typeface, Typeface.BOLD)
                gravity = Gravity.CENTER
                textAlignment = View.TEXT_ALIGNMENT_CENTER
                setPadding(dp(4), dp(9), dp(4), dp(9))
                setCompoundDrawablesRelativeWithIntrinsicBounds(null, icon(tabIcons[index], MUTED), null, null)
                compoundDrawablePadding = dp(2)
                isClickable = true
                isFocusable = true
                contentDescription = "قسم $title"
                setOnClickListener { selectSettingsTab(index) }
                UiKit.pressable(this)
            }
        }
        tabViews.forEach { tabRow.addView(it, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)) }
        root.addView(tabRow, matchWrap(14))
        sections.forEach { root.addView(it, matchWrap(14)) }
        selectSettingsTab = { index ->
            settingsTab = index
            tabViews.forEachIndexed { i, tab ->
                tab.background = rounded(if (i == index) SEND_COLOR else Color.TRANSPARENT, 12)
                tab.setTextColor(if (i == index) Color.WHITE else MUTED)
                tab.compoundDrawablesRelative[1]?.setTint(if (i == index) Color.WHITE else MUTED)
            }
            sections.forEachIndexed { i, section -> section.visibility = if (i == index) View.VISIBLE else View.GONE }
            UiKit.fadeIn(sections[index])
        }

        // ---- Tab 1: video ----
        val qualityCard = card()
        qualityCard.addView(cardTitle("جودة الفيديو"))
        qualityCard.addView(text("الجودة الأعلى تحتاج واي فاي أقوى. إذا تقطّع البث اختر «توفير».", 14f, MUTED).apply {
            setPadding(0, dp(7), 0, dp(8))
        })
        qualitySpinner = Spinner(this).apply {
            adapter = ArrayAdapter(this@MainActivity, android.R.layout.simple_spinner_dropdown_item,
                VideoQualityProfile.values().map { it.title })
            val saved = VideoQualityProfile.fromName(prefs.getString(KEY_QUALITY, VideoQualityProfile.BALANCED.name))
            setSelection(VideoQualityProfile.values().indexOf(saved))
            onItemSelectedListener = object : AdapterView.OnItemSelectedListener {
                override fun onItemSelected(parent: AdapterView<*>?, view: View?, position: Int, id: Long) {
                    val profile = VideoQualityProfile.values().getOrNull(position) ?: return
                    prefs.edit().putString(KEY_QUALITY, profile.name).apply()
                }
                override fun onNothingSelected(parent: AdapterView<*>?) = Unit
            }
        }
        qualityCard.addView(qualitySpinner, matchWrap())
        sections[0].addView(qualityCard, matchWrap())

        val recordCard = card()
        recordCard.addView(cardTitle("التسجيل"))
        recordSwitch = Switch(this).apply {
            text = "حفظ نسخة من البث كفيديو MP4"
            textSize = 15f
            setTextColor(Color.WHITE)
            isChecked = prefs.getBoolean(KEY_RECORD, false)
            setOnCheckedChangeListener { _, checked -> prefs.edit().putBoolean(KEY_RECORD, checked).apply() }
        }
        recordCard.addView(recordSwitch, matchWrap(10))
        recordCard.addView(text("تُحفظ الملفات داخل مجلد Movies الخاص بالتطبيق.", 12f, MUTED).apply {
            setPadding(0, dp(4), 0, 0)
        })
        recordCard.addView(actionButton("تسجيل الشاشة على هذا الهاتف فقط", Color.rgb(37, 53, 75)) {
            startLocalRecording()
        }.apply { textSize = 14f }, matchWrap(12))
        recordCard.addView(text("بدون إرسال إلى أي جهاز. فعّل خيار حفظ نسخة MP4 أولاً.", 12f, MUTED).apply {
            setPadding(0, dp(4), 0, 0)
        })
        sections[0].addView(recordCard, matchWrap(14))

        // ---- Tab 2: audio ----
        val audioCard = card()
        audioCard.addView(cardTitle("نقل صوت الهاتف"))
        audioCard.addView(text("يرسل صوت الألعاب والفيديو من هاتفك إلى الجهاز الآخر. بعض التطبيقات المحمية لا تسمح بنقل صوتها.", 14f, MUTED).apply {
            setPadding(0, dp(7), 0, dp(8))
        })
        systemAudioSwitch = Switch(this).apply {
            text = "إرسال صوت الهاتف"
            textSize = 15f
            setTextColor(Color.WHITE)
            isChecked = prefs.getBoolean(KEY_AUDIO_STREAM, false)
            setOnCheckedChangeListener { _, checked ->
                prefs.edit().putBoolean(KEY_AUDIO_STREAM, checked).apply()
                refreshSummary()
            }
        }
        audioCard.addView(systemAudioSwitch, matchWrap())
        audioCard.addView(text("جودة الصوت", 13f, ACCENT, true).apply { setPadding(0, dp(12), 0, dp(4)) })
        audioQualitySpinner = Spinner(this).apply {
            adapter = ArrayAdapter(this@MainActivity, android.R.layout.simple_spinner_dropdown_item,
                AudioStreamProfile.values().map { it.title })
            val saved = AudioStreamProfile.fromName(prefs.getString(KEY_AUDIO_PROFILE, AudioStreamProfile.BALANCED.name))
            setSelection(AudioStreamProfile.values().indexOf(saved))
            onItemSelectedListener = object : AdapterView.OnItemSelectedListener {
                override fun onItemSelected(parent: AdapterView<*>?, view: View?, position: Int, id: Long) {
                    val profile = AudioStreamProfile.values().getOrNull(position) ?: return
                    prefs.edit().putString(KEY_AUDIO_PROFILE, profile.name).apply()
                }
                override fun onNothingSelected(parent: AdapterView<*>?) = Unit
            }
        }
        audioCard.addView(audioQualitySpinner, matchWrap())
        audioEnhancementSwitch = Switch(this).apply {
            text = "تحسين وضوح الصوت تلقائياً"
            textSize = 15f
            setTextColor(Color.WHITE)
            isChecked = prefs.getBoolean(KEY_AUDIO_ENHANCEMENT, true)
            setOnCheckedChangeListener { _, checked ->
                prefs.edit().putBoolean(KEY_AUDIO_ENHANCEMENT, checked).apply()
            }
        }
        audioCard.addView(audioEnhancementSwitch, matchWrap(14))
        audioCard.addView(text("يرفع الأصوات الهادئة ويخفف الأصوات العالية جداً.", 12f, MUTED).apply {
            setPadding(0, dp(5), 0, 0)
        })
        sections[1].addView(audioCard, matchWrap())

        val alertsCard = card()
        alertsCard.addView(cardTitle("تنبيهات التطبيق"))
        soundSwitch = Switch(this).apply {
            text = "أصوات تنبيه الاتصال والانقطاع"
            textSize = 15f
            setTextColor(Color.WHITE)
            isChecked = prefs.getBoolean(KEY_SOUND, true)
            setOnCheckedChangeListener { _, checked -> prefs.edit().putBoolean(KEY_SOUND, checked).apply() }
        }
        alertsCard.addView(soundSwitch, matchWrap(10))
        sections[1].addView(alertsCard, matchWrap(14))

        // ---- Tab 3: remote control ----
        val remoteCard = card()
        remoteCard.addView(cardTitle("التحكم بهذا الهاتف من الحاسوب"))
        remoteCard.addView(text("يسمح للحاسوب الذي ربطته بالنقر والسحب والكتابة على هذا الهاتف أثناء البث.", 14f, MUTED).apply {
            setPadding(0, dp(7), 0, dp(6))
        })
        remoteControlSwitch = Switch(this).apply {
            text = "السماح بالتحكم بهذا الهاتف"
            textSize = 15f
            setTextColor(Color.WHITE)
            isChecked = prefs.getBoolean(KEY_REMOTE, false)
            setOnCheckedChangeListener { _, checked ->
                if (updatingRemoteSwitch) return@setOnCheckedChangeListener
                if (checked) {
                    // Do not persist permission until the owner explicitly accepts the dialog.
                    updatingRemoteSwitch = true
                    remoteControlSwitch.isChecked = false
                    updatingRemoteSwitch = false
                    showRemoteControlConsent()
                } else {
                    prefs.edit().putBoolean(KEY_REMOTE, false).apply()
                    refreshSummary()
                }
            }
        }
        remoteCard.addView(remoteControlSwitch, matchWrap(4))
        remoteCard.addView(text("متوقف افتراضياً. فعّله فقط لجهاز وشخص تثق بهما.", 13f, WARNING).apply {
            setPadding(0, dp(6), 0, 0)
        })
        sections[2].addView(remoteCard, matchWrap())

        val accessibilityCard = card()
        accessibilityCard.addView(cardTitle("١. خدمة إمكانية الوصول"))
        controlServiceStatus = text("", 14f, MUTED, true).apply { setPadding(0, dp(8), 0, dp(4)) }
        accessibilityCard.addView(controlServiceStatus)
        accessibilityCard.addView(text("مطلوبة للنقر والسحب. في الصفحة التي ستُفتح فعّل «B-Link Nova».", 13f, MUTED))
        accessibilityCard.addView(actionButton("فتح إعدادات إمكانية الوصول", Color.rgb(42, 91, 145)) {
            runCatching { startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)) }
        }.apply { textSize = 14f }, matchWrap(10))
        sections[2].addView(accessibilityCard, matchWrap(14))

        val keyboardCard = card()
        keyboardCard.addView(cardTitle("٢. الكتابة من الحاسوب (اختياري)"))
        controlKeyboardStatus = text("", 14f, MUTED, true).apply { setPadding(0, dp(8), 0, dp(4)) }
        keyboardCard.addView(controlKeyboardStatus)
        keyboardCard.addView(text("فعّل لوحة مفاتيح B-Link Nova ثم اخترها. اللوحة لا تحفظ أي نص.", 13f, MUTED))
        keyboardCard.addView(actionButton("إعداد لوحة مفاتيح B-Link Nova", Color.rgb(42, 91, 145)) {
            runCatching { startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS)) }
        }.apply { textSize = 14f }, matchWrap(10))
        keyboardCard.addView(actionButton("اختيار لوحة المفاتيح", Color.rgb(35, 72, 110)) {
            val manager = getSystemService(INPUT_METHOD_SERVICE) as InputMethodManager
            runCatching { manager.showInputMethodPicker() }
        }.apply { textSize = 14f }, matchWrap(8))
        sections[2].addView(keyboardCard, matchWrap(14))

        // ---- Tab 4: connection methods ----
        sections[3].addView(text("الطريقة المعتادة هي مسح الرمز من الشاشة الرئيسية. استخدم هذه الخيارات عند الحاجة فقط.", 14f, MUTED).apply {
            setPadding(dp(2), 0, 0, dp(4))
        })
        val discoveryCard = card()
        discoveryCard.addView(cardTitle("البحث عن أجهزة قريبة"))
        discoveryStatus = text("لم يبدأ البحث بعد.", 13f, MUTED).apply { setPadding(0, dp(5), 0, dp(7)) }
        discoveryCard.addView(discoveryStatus)
        val searchDevicesButton = actionButton("البحث عن أجهزة B-Link Nova", Color.rgb(37, 53, 75)) { startDiscovery() }
        discoveryButton = searchDevicesButton
        discoveryCard.addView(searchDevicesButton, matchWrap())
        discoveredDevices = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        discoveryCard.addView(discoveredDevices, matchWrap(6))
        discoveryCard.addView(text("بعد اختيار الجهاز ستحتاج إلى مسح الرمز الظاهر عليه لإتمام الربط بأمان.", 12f, MUTED).apply {
            setPadding(0, dp(8), 0, 0)
        })
        sections[3].addView(discoveryCard, matchWrap(10))

        val connectCard = card()
        connectCard.addView(cardTitle("إدخال بيانات الاتصال يدوياً"))
        connectCard.addView(text("استخدمه فقط إذا تعذّر مسح الرمز.", 13f, MUTED).apply {
            setPadding(0, dp(7), 0, dp(10))
        })
        receiverHost = input("عنوان IP للجهاز المستقبل · مثال 192.168.1.20", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI).apply {
            textDirection = View.TEXT_DIRECTION_LTR
            setText(prefs.getString(KEY_RECEIVER_HOST, ""))
        }
        receiverPort = input("المنفذ · الافتراضي 47000", InputType.TYPE_CLASS_NUMBER).apply {
            textDirection = View.TEXT_DIRECTION_LTR
            setText(prefs.getString(KEY_RECEIVER_PORT, ""))
        }
        pairingCode = input("رمز الربط المكوّن من 20 خانة", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD).apply {
            filters = arrayOf(InputFilter.LengthFilter(24))
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
        }
        connectCard.addView(receiverHost, matchWrap(8))
        connectCard.addView(receiverPort, matchWrap(8))
        connectCard.addView(pairingCode, matchWrap(8))
        connectCard.addView(actionButton("بدء الإرسال", SEND_COLOR) {
            showHome()
            requestCapture()
        }, matchWrap(12))
        makeCollapsible(connectCard, initiallyExpanded = false)
        sections[3].addView(connectCard, matchWrap(10))

        selectSettingsTab(0)
        return scroll
    }

    /** Local MP4 recording without any network peer: clears the peer fields, then reuses the normal capture path. */
    private fun startLocalRecording() {
        showHome()
        if (!recordSwitch.isChecked) {
            setStatus("فعّل أولاً خيار «حفظ نسخة من البث كفيديو MP4» من الإعدادات.", UiState.ERROR)
            return
        }
        receiverHost.setText("")
        receiverPort.setText("")
        pairingCode.setText("")
        requestCapture()
    }

    private fun refreshSummary() {
        if (!::summaryVideo.isInitialized || !::qualitySpinner.isInitialized) return
        summaryVideo.text = selectedProfile().title.substringBefore(" ·")
        tintChip(summaryVideo, Color.WHITE)
        val audioOn = systemAudioSwitch.isChecked
        summaryAudio.text = if (audioOn) "الصوت: يعمل" else "الصوت: متوقف"
        tintChip(summaryAudio, if (audioOn) UiState.LIVE.color else Color.WHITE)
        val controlOn = prefs.getBoolean(KEY_REMOTE, false)
        summaryControl.text = if (controlOn) "التحكم: مفعّل" else "التحكم: متوقف"
        tintChip(summaryControl, if (controlOn) UiState.LIVE.color else Color.WHITE)
    }

    private fun refreshControlStatus() {
        if (!::controlServiceStatus.isInitialized) return
        val serviceOn = RemoteControlAccessibilityService.isAvailable()
        val keyboardOn = runCatching {
            Settings.Secure.getString(contentResolver, Settings.Secure.ENABLED_INPUT_METHODS).orEmpty().contains(packageName)
        }.getOrDefault(false)
        showIndicator(controlServiceStatus, "الخدمة", serviceOn)
        showIndicator(controlKeyboardStatus, "لوحة المفاتيح", keyboardOn)
    }

    private fun showIndicator(view: TextView, label: String, on: Boolean) {
        view.text = (if (on) "✓ " else "✗ ") + label + ": " + if (on) "مفعّلة" else "غير مفعّلة"
        view.setTextColor(if (on) UiState.LIVE.color else WARNING)
    }

    /** Sets the status message; the state (colour/animation) is inferred from the wording unless forced. */
    private fun setStatus(message: String, forced: UiState? = null) {
        status.text = message
        statusDetails.visibility = View.GONE
        renderState(forced ?: classify(message))
    }

    private fun classify(message: String): UiState = when {
        message.contains("توقفت") || message.contains("طلب إيقاف") -> UiState.IDLE
        listOf("فشل", "تعذر", "لم تتم", "غير صح", "غير صالح", "لم تُدخل", "لم تمنح", "فعّل", "اسمح", "يحتاج")
            .any { message.contains(it) } -> UiState.ERROR
        listOf("جارٍ", "في انتظار", "تم إنشاء", "تم التحقق", "بدأ تجهيز").any { message.contains(it) } -> UiState.CONNECTING
        else -> uiState
    }

    private fun renderState(state: UiState) {
        uiState = state
        statusChip.text = state.label
        statusChip.setTextColor(state.color)
        (statusDot.background as? GradientDrawable)?.setColor(state.color)
        statusProgress.visibility = if (state == UiState.CONNECTING) View.VISIBLE else View.GONE
        statusCardView.background = GradientDrawable().apply {
            setColor(CARD)
            cornerRadius = dp(20).toFloat()
            setStroke(dp(1), if (state == UiState.IDLE) Color.argb(28, 255, 255, 255)
                else Color.argb(130, Color.red(state.color), Color.green(state.color), Color.blue(state.color)))
        }
        pulseAnimator?.cancel()
        statusDot.alpha = 1f
        pulseAnimator = if (state == UiState.LIVE || state == UiState.CONNECTING) UiKit.pulse(statusDot) else null
    }

    /** Shows service messages in plain language; encoder statistics go in a small secondary line. */
    private fun showServiceStatus(message: String) {
        val technical = message.startsWith("الترميز:") || message.startsWith("بدأ التقاط الشاشة")
        if (technical) {
            status.text = "البث يعمل بشكل طبيعي"
            statusDetails.text = message
            statusDetails.visibility = View.VISIBLE
            renderState(UiState.LIVE)
        } else {
            setStatus(message)
        }
        val ended = message.contains("stopped", true) || message.contains("disconnected", true) ||
            message.contains("failed", true) || message.contains("انقطع") ||
            message.contains("فشل") || message.contains("توقفت") || message.contains("تعذر")
        stopButton.visibility = if (ended) View.GONE else View.VISIBLE
    }

    private fun showQuickGuide() {
        AlertDialog.Builder(this)
            .setTitle("كيف أستخدم B-Link Nova؟")
            .setMessage(
                "لإرسال شاشة هذا الهاتف:\n" +
                "١. على الجهاز المستقبل افتح B-Link Nova واضغط «استقبال».\n" +
                "٢. هنا اضغط «إرسال شاشة هذا الهاتف» وامسح الرمز الظاهر.\n" +
                "٣. وافق على مشاركة الشاشة عندما يسألك Android.\n\n" +
                "للتحكم من الحاسوب: افتح «الإعدادات» ثم «التحكم بهذا الهاتف من الحاسوب».\n\n" +
                "يجب أن يكون الجهازان على شبكة واي فاي واحدة. لا تشارك الرمز مع جهاز لا تثق به."
            )
            .setPositiveButton("فهمت", null)
            .setNeutralButton("إعدادات التحكم") { _, _ ->
                runCatching { startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)) }
            }
            .show()
    }

    private fun showRemoteControlConsent() {
        AlertDialog.Builder(this)
            .setTitle("تفعيل التحكم عن بُعد؟")
            .setMessage("سيتمكن الحاسوب الذي ربطته من النقر والسحب على هذا الهاتف أثناء البث فقط. لن يقرأ التطبيق محتوى شاشتك أو نصوصك، ويمكنك إيقاف هذا الخيار في أي وقت.\n\nسيطلب Android منك تفعيل «B-Link Nova» يدوياً في إعدادات إمكانية الوصول.")
            .setNegativeButton("لاحقاً", null)
            .setPositiveButton("موافقة وفتح الإعدادات") { _, _ ->
                prefs.edit().putBoolean(KEY_REMOTE, true).apply()
                updatingRemoteSwitch = true
                remoteControlSwitch.isChecked = true
                updatingRemoteSwitch = false
                runCatching { startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)) }
            }
            .show()
    }

    private fun requestCapture() {
        if (capturePermissionPending) {
            setStatus("Android يعالج طلب مشاركة الشاشة الحالي. أكمل الطلب أو ألغِه قبل إعادة المحاولة.")
            return
        }
        val host = receiverHost.text.toString().trim()
        val rawPort = receiverPort.text.toString().trim()
        val rawCode = pairingCode.text.toString().trim()
        val allBlank = host.isEmpty() && rawPort.isEmpty() && rawCode.isEmpty()
        val anySet = host.isNotEmpty() || rawPort.isNotEmpty() || rawCode.isNotEmpty()
        val port = if (rawPort.isEmpty() && host.isNotEmpty() && rawCode.isNotEmpty()) DEFAULT_PORT else rawPort.toIntOrNull()
        val code = normalizePairingCode(rawCode)
        if (allBlank && !recordSwitch.isChecked) {
            setStatus("لم تُدخل بيانات اتصال. اضغط «إرسال شاشة» لمسح الرمز، أو املأ الحقول يدوياً من الإعدادات.")
            return
        }
        if (anySet && (!host.isNotEmpty() || port == null || port !in 1..65535 || code == null || !isIpv4Address(host))) {
            setStatus("بيانات الاتصال غير صحيحة. تحقق من عنوان IP والمنفذ ورمز الربط (20 خانة).")
            return
        }
        prefs.edit().putString(KEY_QUALITY, selectedProfile().name)
            .putString(KEY_AUDIO_PROFILE, selectedAudioProfile().name)
            .putBoolean(KEY_AUDIO_ENHANCEMENT, audioEnhancementSwitch.isChecked)
            .apply()
        if (!allBlank) {
            prefs.edit()
                .putString(KEY_RECEIVER_HOST, host)
                .putString(KEY_RECEIVER_PORT, if (rawPort.isEmpty()) DEFAULT_PORT.toString() else port.toString())
                .apply()
        }
        if (systemAudioSwitch.isChecked) {
            if (allBlank) {
                setStatus("إرسال الصوت يحتاج الاتصال بجهاز مستقبل. امسح الرمز أولاً.")
                return
            }
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                setStatus("التقاط صوت التطبيقات يحتاج Android 10 أو أحدث.")
                return
            }
            if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                setStatus("اسمح بإذن الصوت حتى يتمكن التطبيق من نقل صوت الهاتف.")
                capturePermissionPending = true
                try {
                    requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQUEST_AUDIO_PERMISSION)
                } catch (error: Exception) {
                    capturePermissionPending = false
                    setStatus("تعذر طلب إذن الصوت: ${error.message ?: "خطأ غير معروف"}")
                }
                return
            }
        }
        requestProjectionPermission()
    }

    private fun requestProjectionPermission() {
        if (capturePermissionPending) return
        capturePermissionPending = true
        setStatus("في انتظار إذن مشاركة الشاشة من Android…")
        try {
            startActivityForResult(projectionManager.createScreenCaptureIntent(), REQUEST_CAPTURE)
        } catch (error: Exception) {
            capturePermissionPending = false
            setStatus("تعذر فتح نافذة مشاركة الشاشة: ${error.message ?: "خطأ غير معروف"}")
        }
    }

    @Deprecated("Uses the platform permission result contract for API 26 compatibility")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_AUDIO_PERMISSION) return
        capturePermissionPending = false
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) requestProjectionPermission()
        else setStatus("لم تمنح إذن الصوت، لذلك سيُرسل الفيديو فقط. يمكنك إعادة المحاولة بعد السماح بالإذن.")
    }

    @Deprecated("Uses the platform screen-capture result contract for API 26 compatibility")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == IntentIntegrator.REQUEST_CODE) {
            val scan = IntentIntegrator.parseActivityResult(requestCode, resultCode, data)
            val contents = scan?.contents
            if (contents.isNullOrBlank()) {
                setStatus("تم إلغاء مسح QR. لم يبدأ أي اتصال.")
                return
            }
            val pairing = runCatching { PairingQrCodec.decode(contents) }
            pairing.onSuccess { parsed ->
                receiverHost.setText(parsed.host)
                receiverPort.setText(parsed.port.toString())
                pairingCode.setText(parsed.code)
                setStatus("تم التحقق من QR. في انتظار موافقتك على مشاركة الشاشة…")
                requestCapture()
            }.onFailure { error ->
                setStatus("QR غير صالح: ${error.message ?: "تعذر قراءة بيانات الاقتران"}")
            }
            return
        }
        if (requestCode != REQUEST_CAPTURE) return
        capturePermissionPending = false
        if (resultCode != RESULT_OK || data == null) {
            setStatus("لم تتم الموافقة على مشاركة الشاشة، لذلك لم يبدأ البث.")
            return
        }
        val host = receiverHost.text.toString().trim()
        val rawPort = receiverPort.text.toString().trim()
        val rawCode = pairingCode.text.toString().trim()
        val allBlank = host.isEmpty() && rawPort.isEmpty() && rawCode.isEmpty()
        val port = if (rawPort.isEmpty() && host.isNotEmpty() && rawCode.isNotEmpty()) DEFAULT_PORT else rawPort.toIntOrNull()
        val code = normalizePairingCode(rawCode)
        if (!allBlank && (host.isEmpty() || port == null || port !in 1..65535 || code == null || !isIpv4Address(host))) {
            setStatus("تغيّرت إعدادات المستقبل أثناء طلب الإذن. تحقق من بيانات الاتصال وأعد المحاولة.")
            return
        }
        val remoteEnabled = prefs.getBoolean(KEY_REMOTE, false)
        val service = Intent(this, CaptureService::class.java).apply {
            action = CaptureService.ACTION_START
            putExtra(CaptureService.EXTRA_RESULT_CODE, resultCode)
            putExtra(CaptureService.EXTRA_RESULT_DATA, data)
            putExtra(CaptureService.EXTRA_QUALITY_PROFILE, selectedProfile().name)
            putExtra(CaptureService.EXTRA_REMOTE_CONTROL_ENABLED, remoteEnabled && !allBlank)
            val sendAudio = systemAudioSwitch.isChecked && !allBlank && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q
            putExtra(CaptureService.EXTRA_AUDIO_STREAM_ENABLED, sendAudio)
            putExtra(CaptureService.EXTRA_AUDIO_STREAM_BITRATE, selectedAudioProfile().bitrate)
            putExtra(CaptureService.EXTRA_AUDIO_ENHANCEMENT_ENABLED, audioEnhancementSwitch.isChecked)
            putExtra(CaptureService.EXTRA_RECORD_ENABLED, recordSwitch.isChecked)
            if (!allBlank && code != null && port != null) {
                putExtra(CaptureService.EXTRA_RECEIVER_HOST, host)
                putExtra(CaptureService.EXTRA_RECEIVER_PORT, port)
                putExtra(CaptureService.EXTRA_PAIRING_CODE, code)
            }
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(service) else startService(service)
        } catch (error: Exception) {
            setStatus("تعذر تشغيل خدمة مشاركة الشاشة: ${error.message ?: "خطأ غير معروف"}")
            stopButton.visibility = View.GONE
            return
        }
        pairingCode.text.clear()
        stopButton.visibility = View.VISIBLE
        setStatus(if (allBlank) "بدأ تجهيز تسجيل MP4 محلياً. لا يتم إرسال أي شيء عبر الشبكة."
        else if (recordSwitch.isChecked) "جارٍ الاتصال بالمستقبل وبدء تسجيل MP4 محلي…"
        else "جارٍ الاتصال بالمستقبل عبر قناة مشفّرة…")
    }

    private fun startQrScan() {
        runCatching {
            IntentIntegrator(this).apply {
                setDesiredBarcodeFormats(IntentIntegrator.QR_CODE)
                setPrompt("وجّه الكاميرا نحو رمز B-Link Nova الظاهر على الهاتف المستقبل")
                setBeepEnabled(false)
                setOrientationLocked(false)
                initiateScan()
            }
        }.onFailure { error ->
            setStatus("تعذر تشغيل ماسح QR: ${error.message ?: "خطأ في الكاميرا"}")
        }
    }

    @Suppress("DEPRECATION")
    private fun startDiscovery() {
        if (discoveryListener != null) {
            stopDiscovery()
            // Do not label cached discoveries as currently available after the
            // scanner has been stopped; a device may already have left the LAN.
            discoveryStatus.text = "توقف البحث. أعد البحث للتحقق من الأجهزة المتاحة أو استخدم QR."
            return
        }
        val manager = getSystemService(NSD_SERVICE) as? NsdManager
        if (manager == null) {
            discoveryStatus.text = "خدمة اكتشاف الأجهزة غير متاحة على هذا الهاتف. استخدم QR بدلاً منها."
            return
        }
        nsdManager = manager
        clearDiscoveredReceivers()
        resolvingServiceNames.clear()
        activeNsdServiceNames.clear()
        pendingNsdResolves.clear()
        resolvingNsdServiceName = null
        discoveryStatus.text = "جارٍ البحث عن مستقبلات B-Link Nova على الشبكة المحلية…"
        discoveryButton?.text = "إيقاف البحث"
        val generation = ++discoveryGeneration
        runCatching {
            val wifi = getSystemService(WIFI_SERVICE) as? WifiManager
            multicastLock = wifi?.createMulticastLock("BLink-Nsd-Discovery")?.apply {
                setReferenceCounted(false)
                acquire()
            }
        }.onFailure {
            discoveryStatus.text = "تعذر تفعيل استقبال multicast؛ قد لا تظهر الأجهزة. جرّب QR."
        }

        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {
                runOnUiThread {
                    if (generation == discoveryGeneration && discoveryListener === this) {
                        discoveryStatus.text = "البحث نشط. تأكد أن الهاتفين على الشبكة نفسها."
                    }
                }
            }

            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                if (generation != discoveryGeneration || discoveryListener !== this) return
                val foundType = serviceInfo.serviceType?.trim()?.trimEnd('.') ?: return
                if (!foundType.equals(NSD_SERVICE_TYPE.trimEnd('.'), ignoreCase = true)) return
                // Service names originate on the LAN; strip control characters and
                // cap their display size before they reach dynamic Android views.
                val name = safeNsdServiceName(serviceInfo.serviceName)
                if (name.isBlank()) return
                runOnUiThread {
                    if (generation != discoveryGeneration || discoveryListener !== this) return@runOnUiThread
                    activeNsdServiceNames.add(name)
                    if (resolvingNsdServiceName == name) {
                        // If a service disappears and reappears while its old
                        // resolve is in flight, retain a fresh resolve request.
                        if (pendingNsdResolves.none { it.serviceName == name }) {
                            pendingNsdResolves.addLast(serviceInfo)
                        }
                    } else if (resolvingServiceNames.add(name)) {
                        pendingNsdResolves.addLast(serviceInfo)
                        resolveNextDiscoveredService(manager, generation)
                    }
                }
            }

            override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                if (generation != discoveryGeneration) return
                val lostName = safeNsdServiceName(serviceInfo.serviceName)
                runOnUiThread {
                    if (generation != discoveryGeneration || discoveryListener !== this) return@runOnUiThread
                    activeNsdServiceNames.remove(lostName)
                    pendingNsdResolves.removeAll { it.serviceName == lostName }
                    if (resolvingNsdServiceName != lostName) resolvingServiceNames.remove(lostName)
                    val expired = discoveredReceivers.filterValues { it.name == lostName }.keys.toList()
                    expired.forEach(discoveredReceivers::remove)
                    renderDiscoveredDevices()
                }
            }

            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                runOnUiThread {
                    if (generation == discoveryGeneration) {
                        discoveryStatus.text = "فشل بدء البحث (رمز $errorCode). تحقق من Wi-Fi ثم أعد المحاولة."
                        stopDiscovery()
                    }
                }
            }

            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
                runOnUiThread {
                    if (generation == discoveryGeneration) {
                        discoveryStatus.text = "تعذر إيقاف البحث (رمز $errorCode). أعد فتح الشاشة لإعادة ضبط الخدمة."
                        discoveryListener = null
                        nsdManager = null
                        discoveryGeneration++
                        resolvingServiceNames.clear()
                        activeNsdServiceNames.clear()
                        pendingNsdResolves.clear()
                        resolvingNsdServiceName = null
                        clearDiscoveredReceivers()
                        releaseMulticastLock()
                        discoveryButton?.text = "البحث عن أجهزة B-Link Nova"
                    }
                }
            }

            override fun onDiscoveryStopped(serviceType: String) {
                runOnUiThread {
                    if (generation == discoveryGeneration && discoveryListener === this) {
                        // A platform-initiated stop is terminal for this listener.
                        // Reset it so the button really starts a new discovery session.
                        discoveryListener = null
                        nsdManager = null
                        discoveryGeneration++
                        resolvingServiceNames.clear()
                        activeNsdServiceNames.clear()
                        pendingNsdResolves.clear()
                        resolvingNsdServiceName = null
                        clearDiscoveredReceivers()
                        releaseMulticastLock()
                        discoveryStatus.text = "انتهى البحث. اضغط لإعادة البحث أو استخدم QR."
                        discoveryButton?.text = "إعادة البحث عن أجهزة B-Link Nova"
                    }
                }
            }
        }
        discoveryListener = listener
        runCatching { manager.discoverServices(NSD_SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener) }
            .onFailure { error ->
                discoveryStatus.text = "تعذر بدء اكتشاف الأجهزة: ${error.message ?: "خطأ شبكة"}"
                stopDiscovery()
            }
    }

    /** Android NSD resolution is serialized to avoid overlapping resolver requests. */
    @Suppress("DEPRECATION")
    private fun resolveNextDiscoveredService(manager: NsdManager, generation: Int) {
        if (generation != discoveryGeneration || resolvingNsdServiceName != null) return
        val service = pendingNsdResolves.pollFirst() ?: return
        val name = safeNsdServiceName(service.serviceName)
        if (name.isBlank()) {
            resolveNextDiscoveredService(manager, generation)
            return
        }
        resolvingNsdServiceName = name
        val listener = object : NsdManager.ResolveListener {
            private fun complete() {
                runOnUiThread {
                    if (generation != discoveryGeneration || resolvingNsdServiceName != name) return@runOnUiThread
                    resolvingNsdServiceName = null
                    resolvingServiceNames.remove(name)
                    resolveNextDiscoveredService(manager, generation)
                }
            }

            override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {
                runOnUiThread {
                    if (generation == discoveryGeneration && activeNsdServiceNames.contains(name)) {
                        discoveryStatus.text = "تعذر حل عنوان $name (رمز $errorCode)."
                    }
                }
                complete()
            }

            override fun onServiceResolved(info: NsdServiceInfo) {
                val ip = (info.host as? Inet4Address)?.hostAddress
                val resolvedPort = info.port
                runOnUiThread {
                    if (generation != discoveryGeneration || resolvingNsdServiceName != name) return@runOnUiThread
                    val reappearedWhileResolving = pendingNsdResolves.any { it.serviceName == name }
                    if (activeNsdServiceNames.contains(name) && !reappearedWhileResolving &&
                        !ip.isNullOrBlank() && isPrivateIpv4Address(ip) && resolvedPort in 1..65535) {
                        // One row per advertised service. Replace its endpoint if
                        // DHCP/network routing changed instead of showing duplicates.
                        discoveredReceivers[name] = DiscoveredReceiver(name, ip, resolvedPort)
                        renderDiscoveredDevices()
                    }
                    resolvingNsdServiceName = null
                    resolvingServiceNames.remove(name)
                    resolveNextDiscoveredService(manager, generation)
                }
            }
        }
        runCatching { manager.resolveService(service, listener) }.onFailure {
            if (generation == discoveryGeneration && resolvingNsdServiceName == name) {
                resolvingNsdServiceName = null
                resolvingServiceNames.remove(name)
                discoveryStatus.text = "تعذر الاستعلام عن جهاز مكتشف. ما زال الاقتران عبر QR متاحاً."
                resolveNextDiscoveredService(manager, generation)
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun stopDiscovery() {
        // Invalidate pending resolve callbacks before stopping the platform listener.
        discoveryGeneration++
        val manager = nsdManager
        val listener = discoveryListener
        discoveryListener = null
        nsdManager = null
        resolvingServiceNames.clear()
        activeNsdServiceNames.clear()
        pendingNsdResolves.clear()
        resolvingNsdServiceName = null
        clearDiscoveredReceivers()
        if (manager != null && listener != null) runCatching { manager.stopServiceDiscovery(listener) }
        releaseMulticastLock()
        discoveryButton?.text = "البحث عن أجهزة B-Link Nova"
    }

    private fun clearDiscoveredReceivers() {
        discoveredReceivers.clear()
        if (::discoveredDevices.isInitialized) discoveredDevices.removeAllViews()
    }

    private fun safeNsdServiceName(value: String?): String =
        value?.filterNot { it.isISOControl() }?.trim()?.take(64).orEmpty()

    private fun releaseMulticastLock() {
        runCatching { multicastLock?.let { if (it.isHeld) it.release() } }
        multicastLock = null
    }

    private fun addDiscoveredDevice(device: DiscoveredReceiver) {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(10), dp(9), dp(10), dp(9))
            background = rounded(Color.rgb(25, 42, 62), 12)
        }
        val titleRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        titleRow.addView(text(device.name, 13f, Color.WHITE, true),
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        titleRow.addView(text(if (device.name.startsWith("B-Link-PC-", true)) "COMPUTER" else "ANDROID", 9f, ACCENT, true))
        row.addView(titleRow)
        row.addView(text("${device.host}:${device.port}", 12f, MUTED).apply {
            textDirection = View.TEXT_DIRECTION_LTR
            setPadding(0, dp(3), 0, dp(2))
        })
        row.addView(actionButton("اختيار الجهاز ثم مسح QR", ACCENT) {
            receiverHost.setText(device.host)
            receiverPort.setText(device.port.toString())
            setStatus("تم اختيار ${device.name}. امسح QR الظاهر على هذا المستقبل لإثبات رمز الاقتران.")
            startQrScan()
        }, matchWrap(5))
        discoveredDevices.addView(row, matchWrap(7))
    }

    private fun renderDiscoveredDevices() {
        discoveredDevices.removeAllViews()
        if (discoveredReceivers.isEmpty()) {
            discoveryStatus.text = "لا توجد أجهزة B-Link ظاهرة حالياً. يمكن استخدام QR أو الاتصال اليدوي."
            return
        }
        discoveryStatus.text = "تم العثور على ${discoveredReceivers.size} جهاز (هاتف أو حاسوب). اختر المستقبل ثم امسح QR الخاص به."
        discoveredReceivers.values.sortedBy { it.name.lowercase() }.forEach(::addDiscoveredDevice)
    }

    private fun isPrivateIpv4Address(value: String): Boolean {
        if (!isIpv4Address(value)) return false
        val octets = value.split('.').map { it.toInt() }
        return octets[0] == 10 ||
            (octets[0] == 172 && octets[1] in 16..31) ||
            (octets[0] == 192 && octets[1] == 168)
    }

    private fun selectedProfile(): VideoQualityProfile =
        VideoQualityProfile.values().getOrElse(qualitySpinner.selectedItemPosition) { VideoQualityProfile.BALANCED }

    private fun selectedAudioProfile(): AudioStreamProfile =
        AudioStreamProfile.values().getOrElse(audioQualitySpinner.selectedItemPosition) { AudioStreamProfile.BALANCED }

    private fun normalizePairingCode(value: String): String? {
        val normalized = value.filterNot { it == ' ' || it == '-' }.lowercase()
        return normalized.takeIf { it.length == 20 && it.all { ch -> ch in '0'..'9' || ch in 'a'..'f' } }
    }

    private fun isIpv4Address(value: String): Boolean {
        val parts = value.split('.')
        if (parts.size != 4) return false
        return parts.all { part ->
            if (part.isEmpty() || part.length > 3 || (part.length > 1 && part[0] == '0') || !part.all { it in '0'..'9' }) false
            else part.toIntOrNull()?.let { it in 0..255 } == true
        }
    }

    /** Make optional settings cards expandable so the first-run screen stays compact. */
    private fun makeCollapsible(card: LinearLayout, initiallyExpanded: Boolean) {
        val header = card.getChildAt(0) as? TextView ?: return
        val title = header.text.toString()
        val body = (1 until card.childCount).map { card.getChildAt(it) }
        var expanded = initiallyExpanded
        fun render() {
            header.text = "$title   ${if (expanded) "⌃" else "⌄"}"
            header.contentDescription = if (expanded) "$title، إخفاء الإعدادات" else "$title، إظهار الإعدادات"
            body.forEach { it.visibility = if (expanded) View.VISIBLE else View.GONE }
        }
        header.isClickable = true
        header.isFocusable = true
        header.setPadding(dp(2), dp(6), dp(2), dp(10))
        header.setOnClickListener {
            expanded = !expanded
            render()
        }
        render()
    }

    /** Tinted copy of a vector icon (mutate() so tint changes never leak between uses). */
    private fun icon(resId: Int, tint: Int = Color.WHITE): Drawable? = getDrawable(resId)?.mutate()?.also { it.setTint(tint) }

    private fun Button.startIcon(resId: Int): Button = apply {
        setCompoundDrawablesRelativeWithIntrinsicBounds(icon(resId), null, null, null)
        compoundDrawablePadding = dp(8)
    }

    private fun tintChip(chip: TextView, color: Int) {
        chip.setTextColor(color)
        chip.compoundDrawablesRelative[1]?.setTint(color)
    }

    private fun cardTitle(value: String): TextView = text(value, 16f, Color.WHITE, true)

    /** Large tappable task card: emoji badge, title, subtitle and a forward chevron on a gradient. */
    private fun bigAction(iconRes: Int, title: String, subtitle: String, from: Int, to: Int, action: () -> Unit): LinearLayout =
        LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(16), dp(16), dp(16), dp(16))
            background = gradientRipple(from, to, 18)
            isClickable = true
            isFocusable = true
            contentDescription = "$title. $subtitle"
            addView(ImageView(this@MainActivity).apply {
                setImageDrawable(icon(iconRes))
                contentDescription = null
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                setPadding(dp(13), dp(13), dp(13), dp(13))
                background = rounded(Color.argb(51, 255, 255, 255), 26)
            }, LinearLayout.LayoutParams(dp(52), dp(52)))
            val copy = LinearLayout(this@MainActivity).apply {
                orientation = LinearLayout.VERTICAL
                setPaddingRelative(dp(14), 0, dp(8), 0)
            }
            copy.addView(text(title, 18f, Color.WHITE, true))
            copy.addView(text(subtitle, 13f, Color.argb(225, 255, 255, 255)).apply { setPadding(0, dp(3), 0, 0) })
            addView(copy, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            addView(ImageView(this@MainActivity).apply {
                setImageDrawable(icon(R.drawable.ic_chevron_forward, Color.argb(210, 255, 255, 255)))
                contentDescription = null
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            }, LinearLayout.LayoutParams(dp(24), dp(24)))
            setOnClickListener { action() }
            UiKit.pressable(this, haptic = true)
        }

    private fun gradientRipple(from: Int, to: Int, radius: Int): RippleDrawable {
        val gradient = GradientDrawable(GradientDrawable.Orientation.RIGHT_LEFT, intArrayOf(from, to)).apply {
            cornerRadius = dp(radius).toFloat()
        }
        return RippleDrawable(ColorStateList.valueOf(0x33FFFFFF), gradient, rounded(Color.WHITE, radius))
    }

    private fun summaryChip(tab: Int, iconRes: Int): TextView = text("", 12f, Color.WHITE, true).apply {
        setCompoundDrawablesRelativeWithIntrinsicBounds(null, icon(iconRes), null, null)
        compoundDrawablePadding = dp(6)
        gravity = Gravity.CENTER
        textAlignment = View.TEXT_ALIGNMENT_CENTER
        setPadding(dp(6), dp(10), dp(6), dp(10))
        background = ripple(Color.rgb(28, 45, 68), 12)
        isClickable = true
        isFocusable = true
        setOnClickListener { showSettings(tab) }
        UiKit.pressable(this)
    }

    private fun stepRow(number: String, body: String): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(0, dp(7), 0, dp(3))
        addView(text(number, 14f, Color.WHITE, true).apply {
            gravity = Gravity.CENTER
            textAlignment = View.TEXT_ALIGNMENT_CENTER
            background = rounded(SEND_COLOR, 14)
        }, LinearLayout.LayoutParams(dp(28), dp(28)))
        addView(text(body, 14f, MUTED).apply {
            setPaddingRelative(dp(12), 0, 0, 0)
            setLineSpacing(0f, 1.2f)
        }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
    }

    private fun ripple(color: Int, radius: Int): RippleDrawable =
        RippleDrawable(ColorStateList.valueOf(0x33FFFFFF), rounded(color, radius), rounded(Color.WHITE, radius))

    private fun card(): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(16), dp(15), dp(16), dp(15))
        background = rounded(CARD, 20).apply { setStroke(dp(1), Color.argb(28, 255, 255, 255)) }
    }

    private fun input(hintText: String, type: Int): EditText = EditText(this).apply {
        hint = hintText
        setHintTextColor(MUTED)
        setTextColor(Color.WHITE)
        textSize = 14f
        inputType = type
        setSingleLine(true)
        setPadding(dp(12), dp(8), dp(12), dp(8))
        background = rounded(Color.rgb(24, 36, 54), 10)
    }

    private fun text(value: String, size: Float, color: Int, bold: Boolean = false): TextView = TextView(this).apply {
        text = value
        textSize = size
        setTextColor(color)
        textAlignment = View.TEXT_ALIGNMENT_VIEW_START
        if (bold) setTypeface(typeface, Typeface.BOLD)
    }

    private fun actionButton(label: String, color: Int, action: () -> Unit): Button = Button(this).apply {
        text = label
        isAllCaps = false
        textSize = 15f
        setTextColor(Color.WHITE)
        background = ripple(color, 14)
        minHeight = dp(52)
        setPadding(dp(14), dp(9), dp(14), dp(9))
        setOnClickListener { action() }
        UiKit.pressable(this)
    }

    private fun rounded(color: Int, radius: Int): GradientDrawable = GradientDrawable().apply {
        setColor(color)
        cornerRadius = dp(radius).toFloat()
    }

    private fun matchWrap(top: Int = 0) = LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT
    ).apply { if (top > 0) topMargin = dp(top) }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()

    companion object {
        const val ACTION_QUICK_SEND = "org.blink.app.action.QUICK_SEND"
        private const val REQUEST_CAPTURE = 4107
        private const val REQUEST_AUDIO_PERMISSION = 4108
        private const val REQUEST_NOTIFICATION_PERMISSION = 4109
        private const val KEY_ASKED_NOTIFICATIONS = "asked_notification_permission"
        private const val DEFAULT_PORT = 47000
        private const val NSD_SERVICE_TYPE = "_blink._udp."
        private const val PREFS = "blink_settings"
        private const val KEY_QUALITY = "quality_profile"
        private const val KEY_REMOTE = "remote_control_enabled"
        private const val KEY_SOUND = "sound_alerts_enabled"
        private const val KEY_AUDIO_STREAM = "system_audio_stream_enabled"
        private const val KEY_AUDIO_PROFILE = "system_audio_stream_profile"
        private const val KEY_AUDIO_ENHANCEMENT = "system_audio_enhancement_enabled"
        private const val KEY_RECORD = "record_mp4_enabled"
        private const val KEY_RECEIVER_HOST = "last_receiver_host"
        private const val KEY_RECEIVER_PORT = "last_receiver_port"
        private const val CARD = 0xFF142236.toInt()
        private const val MUTED = 0xFFB4C3D6.toInt()
        private const val SEND_COLOR = 0xFF0E7C90.toInt()
        private const val ACCENT = 0xFF20BFD8.toInt()
        private const val WARNING = 0xFFFFC16B.toInt()
    }
}
