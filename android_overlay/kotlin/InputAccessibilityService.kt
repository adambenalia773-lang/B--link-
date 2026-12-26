package com.blink.blink

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Intent
import android.graphics.Path
import android.hardware.display.DisplayManager
import android.os.SystemClock
import android.util.DisplayMetrics
import android.view.Display
import android.view.accessibility.AccessibilityEvent

/**
 * Injects the viewer's touch events into this phone using gestures.
 *
 * Limits (be aware): one finger only (pointer 0), no pinch; a drag is built
 * from many short continued strokes, so it is smooth but not pixel-perfect.
 * Events arrive on the main thread (posted by NativeBridge).
 *
 * Event layout (IntArray, 5 ints each): kind, pointer, x, y, a
 * kind: 0 down, 1 move, 2 up, 3 scroll, 4 key. x,y are 0..65535 of the screen.
 * key codes in `a`: 1 back, 2 home, 3 recents, 4 notifications.
 */
class InputAccessibilityService : AccessibilityService() {

    companion object {
        @Volatile var instance: InputAccessibilityService? = null
        private const val STRIDE = 5
    }

    private var screenW = 1
    private var screenH = 1

    private var active = false
    private var busy = false
    private var lastX = 0f
    private var lastY = 0f
    private var pendingX = 0f
    private var pendingY = 0f
    private var hasPending = false
    private var upPending = false
    private var lastStroke: GestureDescription.StrokeDescription? = null
    private var lastSegmentAt = 0L

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    override fun onUnbind(intent: Intent?): Boolean {
        instance = null
        return super.onUnbind(intent)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}
    override fun onInterrupt() { resetTouch() }

    @Suppress("DEPRECATION")
    private fun refreshSize() {
        val dm = getSystemService(DisplayManager::class.java)
        val m = DisplayMetrics()
        dm.getDisplay(Display.DEFAULT_DISPLAY).getRealMetrics(m)
        screenW = m.widthPixels
        screenH = m.heightPixels
    }

    fun inject(ev: IntArray) {
        refreshSize()
        var i = 0
        while (i + STRIDE <= ev.size) {
            val kind = ev[i]
            val pointer = ev[i + 1]
            // 0..65535 spans pixel 0..(size-1): the last pixel is size-1, not size.
            val x = ev[i + 2] / 65535f * (screenW - 1)
            val y = ev[i + 3] / 65535f * (screenH - 1)
            val a = ev[i + 4]
            i += STRIDE
            when (kind) {
                0 -> if (pointer == 0) down(x, y) else if (pointer == 1) performGlobalAction(GLOBAL_ACTION_BACK)
                1 -> if (pointer == 0) move(x, y)
                2 -> if (pointer == 0) up(x, y)
                3 -> scroll(x, y, a)
                4 -> key(a)
            }
        }
    }

    private fun resetTouch() {
        active = false
        busy = false
        hasPending = false
        upPending = false
        lastStroke = null
    }

    private fun down(x: Float, y: Float) {
        resetTouch()
        active = true
        lastX = x
        lastY = y
        val stroke = GestureDescription.StrokeDescription(Path().apply { moveTo(x, y) }, 0, 1, true)
        lastStroke = stroke
        lastSegmentAt = SystemClock.uptimeMillis()
        dispatch(stroke)
    }

    private fun move(x: Float, y: Float) {
        if (!active) return
        pendingX = x
        pendingY = y
        hasPending = true
        pump()
    }

    private fun up(x: Float, y: Float) {
        if (!active) return
        pendingX = x
        pendingY = y
        hasPending = true
        upPending = true
        pump()
    }

    /** Sends the newest pending point as the next continued stroke; latest wins. */
    private fun pump() {
        if (busy || !hasPending) return
        val prev = lastStroke ?: return
        val now = SystemClock.uptimeMillis()
        val dur = (now - lastSegmentAt).coerceIn(8L, 80L)
        val finishing = upPending
        val path = Path().apply {
            moveTo(lastX, lastY)
            lineTo(pendingX, pendingY)
        }
        val stroke = prev.continueStroke(path, 0, dur, !finishing)
        lastX = pendingX
        lastY = pendingY
        hasPending = false
        lastSegmentAt = now
        lastStroke = stroke
        if (finishing) {
            active = false
            upPending = false
        }
        dispatch(stroke)
    }

    private fun dispatch(stroke: GestureDescription.StrokeDescription) {
        busy = true
        val g = GestureDescription.Builder().addStroke(stroke).build()
        val ok = dispatchGesture(g, object : GestureResultCallback() {
            override fun onCompleted(gestureDescription: GestureDescription?) {
                busy = false
                pump()
            }

            override fun onCancelled(gestureDescription: GestureDescription?) {
                resetTouch()
            }
        }, null)
        if (!ok) resetTouch()
    }

    /** Wheel / two-finger scroll from the viewer: a short swipe. a > 0 scrolls content down. */
    private fun scroll(x: Float, y: Float, a: Int) {
        if (busy) return
        val dist = (a * 3f).coerceIn(-screenH / 2f, screenH / 2f)
        val ey = (y - dist).coerceIn(1f, screenH - 1f)
        val path = Path().apply {
            moveTo(x, y)
            lineTo(x, ey)
        }
        busy = true
        val g = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0, 150))
            .build()
        val ok = dispatchGesture(g, object : GestureResultCallback() {
            override fun onCompleted(gestureDescription: GestureDescription?) { busy = false }
            override fun onCancelled(gestureDescription: GestureDescription?) { busy = false }
        }, null)
        if (!ok) busy = false
    }

    private fun key(code: Int) {
        when (code) {
            1 -> performGlobalAction(GLOBAL_ACTION_BACK)
            2 -> performGlobalAction(GLOBAL_ACTION_HOME)
            3 -> performGlobalAction(GLOBAL_ACTION_RECENTS)
            4 -> performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
        }
    }
}
