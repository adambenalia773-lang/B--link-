package org.blink.app

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.graphics.Path
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.DisplayMetrics
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import org.blink.app.capture.RemoteTouchProtocol
import org.blink.app.capture.RemoteKeyboardProtocol
import java.util.ArrayDeque

/**
 * Explicit opt-in remote touch bridge. It streams short, continued Android
 * gesture segments so fingers stay down between packets instead of replaying
 * the entire gesture only after the remote user lifts them. It does not inspect
 * visible text or application content. Keyboard text is delivered only through
 * the explicitly selected B-Link input method.
 */
class RemoteControlAccessibilityService : AccessibilityService() {
    private data class ActivePointer(
        val stroke: GestureDescription.StrokeDescription,
        val x: Float,
        val y: Float
    )

    private data class GestureBatch(
        val event: RemoteTouchProtocol.TouchEvent,
        val strokes: List<GestureDescription.StrokeDescription>,
        val nextPointers: LinkedHashMap<Int, ActivePointer>
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private val sequenceGate = RemoteTouchProtocol.SequenceGate()
    private val keyboardSequenceGate = RemoteKeyboardProtocol.SequenceGate()
    private val queuedEvents = ArrayDeque<RemoteTouchProtocol.TouchEvent>()
    private val activePointers = LinkedHashMap<Int, ActivePointer>()
    private var lastElapsedMs = -1L
    private var lastPacketAtMs = 0L
    private var dispatchInFlight = false
    @Volatile private var controlSessionEnabled = false

    private val gestureTimeout = Runnable {
        val timedOut = SystemClock.elapsedRealtime() - lastPacketAtMs >= GESTURE_TIMEOUT_MS
        if (timedOut && (activePointers.isNotEmpty() || queuedEvents.isNotEmpty() || dispatchInFlight)) {
            enqueueCancelAndDispatch()
        }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        activeService = this
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) = Unit

    override fun onInterrupt() {
        enqueueCancelAndDispatch()
    }

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        controlSessionEnabled = false
        enqueueCancelAndDispatch()
        if (activeService === this) activeService = null
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        controlSessionEnabled = false
        mainHandler.removeCallbacks(gestureTimeout)
        queuedEvents.clear()
        activePointers.clear()
        if (activeService === this) activeService = null
        super.onDestroy()
    }

    private fun acceptTouch(event: RemoteTouchProtocol.TouchEvent) {
        if (!controlSessionEnabled) return
        mainHandler.post {
            if (!controlSessionEnabled) return@post
            if (!sequenceGate.accept(event.sequence)) return@post

            if (event.action == RemoteTouchProtocol.ACTION_DOWN) {
                if (activePointers.isNotEmpty() || dispatchInFlight || queuedEvents.isNotEmpty()) {
                    queuedEvents.clear()
                    queuedEvents.addLast(internalCancel(event))
                }
                // A fresh gesture starts its own elapsed-time origin.
                lastElapsedMs = -1L
            } else if (event.action == RemoteTouchProtocol.ACTION_CANCEL) {
                queuedEvents.clear()
            }

            if (event.elapsedMs !in 0..RemoteTouchProtocol.MAX_GESTURE_DURATION_MS ||
                (lastElapsedMs >= 0L && event.elapsedMs.toLong() < lastElapsedMs)) {
                queuedEvents.clear()
                queuedEvents.addLast(internalCancel(event))
                lastElapsedMs = -1L
            } else {
                lastElapsedMs = event.elapsedMs.toLong()
                enqueueBounded(event)
            }

            lastPacketAtMs = SystemClock.elapsedRealtime()
            mainHandler.removeCallbacks(gestureTimeout)
            mainHandler.postDelayed(gestureTimeout, GESTURE_TIMEOUT_MS)
            dispatchNextSegment()
        }
    }


    private fun acceptKeyboard(event: RemoteKeyboardProtocol.Command) {
        if (!controlSessionEnabled) return
        mainHandler.post {
            if (!controlSessionEnabled || !keyboardSequenceGate.accept(event.sequence)) return@post
            when (event) {
                is RemoteKeyboardProtocol.Command.Key -> {
                    if (!RemoteKeyboardInputMethodService.dispatchRemoteKey(event.action, event.keyCode, event.metaState)) {
                        // Global navigation keys work without selecting the optional B-Link IME.
                        val global = when (event.keyCode) {
                            4, 111 -> GLOBAL_ACTION_BACK
                            else -> null
                        }
                        if (global != null && event.action == RemoteKeyboardProtocol.ACTION_DOWN) {
                            performGlobalAction(global)
                        }
                    }
                }
                is RemoteKeyboardProtocol.Command.Text -> {
                    // Never overwrite the phone clipboard as a hidden fallback.
                    // Text is delivered only when the user selected the B-Link IME
                    // and Android currently exposes a focused editor connection.
                    RemoteKeyboardInputMethodService.dispatchRemoteText(event.text)
                }
                is RemoteKeyboardProtocol.Command.System -> {
                    val action = when (event.action) {
                        RemoteKeyboardProtocol.SYSTEM_BACK -> GLOBAL_ACTION_BACK
                        RemoteKeyboardProtocol.SYSTEM_HOME -> GLOBAL_ACTION_HOME
                        RemoteKeyboardProtocol.SYSTEM_RECENTS -> GLOBAL_ACTION_RECENTS
                        RemoteKeyboardProtocol.SYSTEM_NOTIFICATIONS -> GLOBAL_ACTION_NOTIFICATIONS
                        RemoteKeyboardProtocol.SYSTEM_QUICK_SETTINGS -> GLOBAL_ACTION_QUICK_SETTINGS
                        else -> return@post
                    }
                    performGlobalAction(action)
                }
            }
        }
    }


    private fun enqueueBounded(event: RemoteTouchProtocol.TouchEvent) {
        if (queuedEvents.size >= MAX_QUEUED_EVENTS) {
            val iterator = queuedEvents.iterator()
            var removedMove = false
            while (iterator.hasNext()) {
                if (iterator.next().action == RemoteTouchProtocol.ACTION_MOVE) {
                    iterator.remove()
                    removedMove = true
                    break
                }
            }
            if (!removedMove) {
                queuedEvents.clear()
                queuedEvents.addLast(internalCancel(event))
                if (event.action == RemoteTouchProtocol.ACTION_DOWN) queuedEvents.addLast(event)
                return
            }
        }
        queuedEvents.addLast(event)
    }

    private fun internalCancel(source: RemoteTouchProtocol.TouchEvent): RemoteTouchProtocol.TouchEvent =
        RemoteTouchProtocol.TouchEvent(
            RemoteTouchProtocol.ACTION_CANCEL,
            RemoteTouchProtocol.ACTION_POINTER_NONE,
            source.sequence,
            source.elapsedMs.coerceIn(0, RemoteTouchProtocol.MAX_GESTURE_DURATION_MS),
            emptyList()
        )

    private fun enqueueCancelAndDispatch() {
        mainHandler.post {
            queuedEvents.clear()
            val cancel = RemoteTouchProtocol.TouchEvent(
                RemoteTouchProtocol.ACTION_CANCEL,
                RemoteTouchProtocol.ACTION_POINTER_NONE,
                1,
                lastElapsedMs.coerceAtLeast(0).coerceAtMost(RemoteTouchProtocol.MAX_GESTURE_DURATION_MS.toLong()).toInt(),
                emptyList()
            )
            queuedEvents.addLast(cancel)
            mainHandler.removeCallbacks(gestureTimeout)
            dispatchNextSegment()
        }
    }

    private fun dispatchNextSegment() {
        if (dispatchInFlight || queuedEvents.isEmpty()) return
        val event = queuedEvents.removeFirst()
        updateDisplayMetrics()
        val batch = buildBatch(event) ?: run {
            activePointers.clear()
            queuedEvents.clear()
            lastElapsedMs = -1L
            return
        }

        if (batch.strokes.isEmpty()) {
            activePointers.clear()
            if (event.action == RemoteTouchProtocol.ACTION_CANCEL || event.action == RemoteTouchProtocol.ACTION_UP) {
                lastElapsedMs = -1L
                mainHandler.removeCallbacks(gestureTimeout)
            }
            dispatchNextSegment()
            return
        }

        val builder = GestureDescription.Builder()
        val description = runCatching {
            batch.strokes.forEach(builder::addStroke)
            builder.build()
        }.getOrNull() ?: run {
            activePointers.clear()
            queuedEvents.clear()
            lastElapsedMs = -1L
            return
        }

        dispatchInFlight = true
        val accepted = runCatching {
            dispatchGesture(description, object : GestureResultCallback() {
                override fun onCompleted(gestureDescription: GestureDescription?) {
                    dispatchInFlight = false
                    activePointers.clear()
                    activePointers.putAll(batch.nextPointers)
                    if (activePointers.isEmpty() &&
                        (event.action == RemoteTouchProtocol.ACTION_CANCEL || event.action == RemoteTouchProtocol.ACTION_UP)) {
                        lastElapsedMs = -1L
                        mainHandler.removeCallbacks(gestureTimeout)
                    }
                    if (!controlSessionEnabled && activePointers.isNotEmpty() && queuedEvents.isEmpty()) {
                        queuedEvents.addLast(internalCancel(event))
                    }
                    dispatchNextSegment()
                }

                override fun onCancelled(gestureDescription: GestureDescription?) {
                    dispatchInFlight = false
                    activePointers.clear()
                    queuedEvents.clear()
                    lastElapsedMs = -1L
                    mainHandler.removeCallbacks(gestureTimeout)
                }
            }, null)
        }.getOrDefault(false)
        if (!accepted) {
            dispatchInFlight = false
            activePointers.clear()
            queuedEvents.clear()
            lastElapsedMs = -1L
        }
    }

    /** Build one short continuation segment for every currently active finger. */
    private fun buildBatch(event: RemoteTouchProtocol.TouchEvent): GestureBatch? {
        if (event.pointers.size > RemoteTouchProtocol.MAX_POINTERS ||
            activePointers.size > RemoteTouchProtocol.MAX_POINTERS) return null
        val pointerById = event.pointers.associateBy { it.id }
        if (pointerById.size != event.pointers.size ||
            (activePointers.keys + pointerById.keys).size > RemoteTouchProtocol.MAX_POINTERS) return null
        val next = LinkedHashMap<Int, ActivePointer>()
        val strokes = ArrayList<GestureDescription.StrokeDescription>(RemoteTouchProtocol.MAX_POINTERS)
        val ids = LinkedHashSet<Int>().apply {
            addAll(activePointers.keys)
            addAll(pointerById.keys)
        }

        for (id in ids) {
            val previous = activePointers[id]
            val current = pointerById[id]
            val shouldContinue = current != null && when (event.action) {
                RemoteTouchProtocol.ACTION_CANCEL, RemoteTouchProtocol.ACTION_UP -> false
                RemoteTouchProtocol.ACTION_POINTER_UP -> id != event.actionPointerId
                else -> true
            }

            val width = cachedWidth.coerceAtLeast(1)
            val height = cachedHeight.coerceAtLeast(1)
            val endX = current?.let { (it.x * width).coerceIn(0f, (width - 1).coerceAtLeast(0).toFloat()) }
                ?: previous?.x ?: continue
            val endY = current?.let { (it.y * height).coerceIn(0f, (height - 1).coerceAtLeast(0).toFloat()) }
                ?: previous?.y ?: continue

            val path = Path().apply {
                moveTo(previous?.x ?: endX, previous?.y ?: endY)
                lineTo(endX, endY)
            }
            val stroke = runCatching {
                if (previous == null) {
                    GestureDescription.StrokeDescription(path, 0L, SEGMENT_DURATION_MS, shouldContinue)
                } else {
                    previous.stroke.continueStroke(path, 0L, SEGMENT_DURATION_MS, shouldContinue)
                }
            }.getOrNull() ?: return null
            strokes += stroke
            if (shouldContinue) next[id] = ActivePointer(stroke, endX, endY)
        }
        return GestureBatch(event, strokes, next)
    }

    private var cachedWidth: Int = 1
    private var cachedHeight: Int = 1

    private fun updateDisplayMetrics() {
        val metrics = DisplayMetrics()
        @Suppress("DEPRECATION")
        (getSystemService(WINDOW_SERVICE) as WindowManager).defaultDisplay.getRealMetrics(metrics)
        cachedWidth = metrics.widthPixels.coerceAtLeast(1)
        cachedHeight = metrics.heightPixels.coerceAtLeast(1)
    }

    companion object {
        private const val MAX_QUEUED_EVENTS = 24
        private const val SEGMENT_DURATION_MS = 20L
        private const val GESTURE_TIMEOUT_MS = 1_800L
        @Volatile private var activeService: RemoteControlAccessibilityService? = null

        fun isAvailable(): Boolean = activeService != null

        fun dispatchNormalizedTouch(event: RemoteTouchProtocol.TouchEvent) {
            activeService?.acceptTouch(event)
        }

        fun dispatchKeyboard(event: RemoteKeyboardProtocol.Command) {
            activeService?.acceptKeyboard(event)
        }

        /** Reset sequence and pending strokes when a new authenticated session starts. */
        fun resetControlSequence() {
            val service = activeService ?: return
            service.controlSessionEnabled = true
            service.mainHandler.post {
                service.sequenceGate.reset()
                service.keyboardSequenceGate.reset()
                service.queuedEvents.clear()
                service.activePointers.clear()
                service.lastElapsedMs = -1L
                service.lastPacketAtMs = SystemClock.elapsedRealtime()
            }
        }

        /** Disable acceptance synchronously, then send a short release segment for held pointers. */
        fun cancelPendingGesture() {
            val service = activeService ?: return
            service.controlSessionEnabled = false
            service.enqueueCancelAndDispatch()
        }
    }
}
