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
 * Limits (be aware): up to 10 fingers (0 = mouse, 10+ = game keys); a drag is built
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

    private class Finger(var x: Float, var y: Float) {
        var tx = x
        var ty = y
        var up = false
        var stroke: GestureDescription.StrokeDescription? = null
    }

    // A gesture must continue every finger that is down, or Android cancels it.
    private val fingers = LinkedHashMap<Int, Finger>()
    private var busy = false
    private var lifting = 0 // negative keys for fingers on their way up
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
        try {
            injectAll(ev)
        } catch (e: Exception) {
            android.util.Log.e("BlinkInput", "inject", e)
            resetTouch()
        }
    }

    // A late callback from a replaced gesture must not reset the new one.
    private var generation = 0

    private fun injectAll(ev: IntArray) {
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
                0 -> if (pointer == 1) performGlobalAction(GLOBAL_ACTION_BACK)
                     else if (pointer == 0 || pointer >= 10) down(pointer, x, y)
                1 -> move(pointer, x, y, false)
                2 -> move(pointer, x, y, true)
                3 -> scroll(x, y, a)
                4 -> key(a)
            }
        }
    }

    private fun resetTouch() {
        generation++
        fingers.clear()
        busy = false
    }

    private fun down(id: Int, x: Float, y: Float) {
        val old = fingers[id]
        if (old != null) {
            if (!old.up) return
            fingers.remove(id)
            fingers[--lifting] = old // park it so its lift still goes out
        }
        if (fingers.size >= 10) return
        fingers[id] = Finger(x, y)
        pump()
    }

    private fun move(id: Int, x: Float, y: Float, lift: Boolean) {
        val f = fingers[id] ?: return
        if (f.up) return
        f.tx = x
        f.ty = y
        f.up = lift
        pump()
    }

    /** One gesture holding the next segment of every finger; latest point wins. */
    private fun pump() {
        if (busy || fingers.values.none { it.stroke == null || it.up || it.tx != it.x || it.ty != it.y }) return
        val now = SystemClock.uptimeMillis()
        val dur = (now - lastSegmentAt).coerceIn(8L, 24L)
        lastSegmentAt = now
        val g = GestureDescription.Builder()
        val all = fingers.values.iterator()
        while (all.hasNext()) {
            val f = all.next()
            val path = Path()
            path.moveTo(f.x, f.y)
            if (f.tx != f.x || f.ty != f.y) path.lineTo(f.tx, f.ty)
            val s = f.stroke?.continueStroke(path, 0, dur, !f.up)
                ?: GestureDescription.StrokeDescription(path, 0, dur, !f.up)
            g.addStroke(s)
            f.stroke = s
            f.x = f.tx
            f.y = f.ty
            if (f.up) all.remove()
        }
        val mine = generation
        busy = true
        val ok = dispatchGesture(g.build(), object : GestureResultCallback() {
            override fun onCompleted(gestureDescription: GestureDescription?) {
                if (mine != generation) return
                busy = false
                try {
                    pump()
                } catch (e: Exception) {
                    android.util.Log.e("BlinkInput", "continue", e)
                    resetTouch()
                }
            }

            override fun onCancelled(gestureDescription: GestureDescription?) {
                if (mine == generation) resetTouch()
            }
        }, null)
        if (!ok) resetTouch()
    }

    /** Wheel / two-finger scroll from the viewer: a short swipe. a > 0 scrolls content down. */
    private fun scroll(x: Float, y: Float, a: Int) {
        if (busy || fingers.isNotEmpty()) return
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
            override fun onCompleted(gestureDescription: GestureDescription?) { busy = false; pump() }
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
