#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d blink-accessibility-stubs.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/android/accessibilityservice" "$TMP/android/graphics" "$TMP/android/os" "$TMP/android/util" "$TMP/android/view/accessibility" "$TMP/android/view" "$TMP/android/view/inputmethod" "$TMP/android/inputmethodservice" "$TMP/android/widget" "$TMP/android/content" "$TMP/test"
cat > "$TMP/android/content/Intent.kt" <<'KOTLIN'
package android.content
class Intent
KOTLIN
cat > "$TMP/android/view/accessibility/AccessibilityEvent.kt" <<'KOTLIN'
package android.view.accessibility
class AccessibilityEvent
KOTLIN
cat > "$TMP/android/content/Context.kt" <<'KOTLIN'
package android.content
open class Context
KOTLIN
cat > "$TMP/android/view/View.kt" <<'KOTLIN'
package android.view
open class View
class KeyEvent(
    val downTime: Long, val eventTime: Long, val action: Int, val keyCode: Int,
    val repeat: Int, val metaState: Int, val deviceId: Int, val scanCode: Int, val flags: Int
) {
    companion object { const val FLAG_FROM_SYSTEM = 8 }
}
object KeyCharacterMap { const val VIRTUAL_KEYBOARD = -1 }
KOTLIN
cat > "$TMP/android/view/inputmethod/EditorInfo.kt" <<'KOTLIN'
package android.view.inputmethod
class EditorInfo
interface InputConnection {
    fun sendKeyEvent(event: android.view.KeyEvent): Boolean
    fun commitText(text: CharSequence, newCursorPosition: Int): Boolean
}
KOTLIN
cat > "$TMP/android/inputmethodservice/InputMethodService.kt" <<'KOTLIN'
package android.inputmethodservice
import android.content.Context
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
open class InputMethodService : Context() {
    var currentInputConnection: InputConnection? = null
    open fun onCreateInputView(): View = View()
    open fun onEvaluateInputViewShown(): Boolean = true
    open fun onStartInput(attribute: EditorInfo?, restarting: Boolean) {}
    open fun onFinishInput() {}
    open fun onDestroy() {}
}
KOTLIN
cat > "$TMP/android/widget/TextView.kt" <<'KOTLIN'
package android.widget
import android.content.Context
import android.view.View
open class TextView(context: Context) : View() {
    var text: CharSequence = ""
    var textSize: Float = 0f
    var alpha: Float = 1f
    fun setPadding(left: Int, top: Int, right: Int, bottom: Int) {}
}
KOTLIN
cat > "$TMP/android/graphics/Path.kt" <<'KOTLIN'
package android.graphics
class Path {
    var startX = 0f; private set
    var startY = 0f; private set
    var endX = 0f; private set
    var endY = 0f; private set
    fun moveTo(x: Float, y: Float) { startX = x; startY = y; endX = x; endY = y }
    fun lineTo(x: Float, y: Float) { endX = x; endY = y }
}
KOTLIN
cat > "$TMP/android/util/DisplayMetrics.kt" <<'KOTLIN'
package android.util
class DisplayMetrics { var widthPixels = 1080; var heightPixels = 2400 }
KOTLIN
cat > "$TMP/android/os/Looper.kt" <<'KOTLIN'
package android.os
class Looper { companion object { @JvmStatic fun getMainLooper() = Looper() } }
KOTLIN
cat > "$TMP/android/os/Handler.kt" <<'KOTLIN'
package android.os
class Handler(looper: Looper) {
    fun post(r: Runnable): Boolean { r.run(); return true }
    fun postDelayed(r: Runnable, delayMillis: Long): Boolean = true
    fun removeCallbacks(r: Runnable): Boolean = true
}
KOTLIN
cat > "$TMP/android/os/SystemClock.kt" <<'KOTLIN'
package android.os
object SystemClock { private var time = 100L; @JvmStatic @Synchronized fun elapsedRealtime(): Long = ++time; @JvmStatic @Synchronized fun uptimeMillis(): Long = ++time }
KOTLIN
cat > "$TMP/android/view/WindowManager.kt" <<'KOTLIN'
package android.view
import android.util.DisplayMetrics
class WindowManager {
    val defaultDisplay = Display()
    class Display { fun getRealMetrics(out: DisplayMetrics) { out.widthPixels = 1080; out.heightPixels = 2400 } }
}
KOTLIN
cat > "$TMP/android/accessibilityservice/GestureDescription.kt" <<'KOTLIN'
package android.accessibilityservice
import android.graphics.Path
import java.util.concurrent.atomic.AtomicInteger
class GestureDescription(val strokes: List<StrokeDescription>) {
    class Builder {
        private val strokes = ArrayList<StrokeDescription>()
        fun addStroke(stroke: StrokeDescription): Builder { strokes += stroke; return this }
        fun build(): GestureDescription = GestureDescription(strokes.toList())
    }
    class StrokeDescription(
        val path: Path, val startTime: Long, val duration: Long, val willContinue: Boolean,
        val strokeId: Int = nextId.getAndIncrement(), val continuation: Boolean = false
    ) {
        fun continueStroke(path: Path, startTime: Long, duration: Long, willContinue: Boolean): StrokeDescription {
            check(this.willContinue) { "A completed pointer cannot continue" }
            return StrokeDescription(path, startTime, duration, willContinue, strokeId, true)
        }
        companion object { private val nextId = AtomicInteger(1) }
    }
}
KOTLIN
cat > "$TMP/android/accessibilityservice/AccessibilityService.kt" <<'KOTLIN'
package android.accessibilityservice
import android.content.Intent
import android.view.accessibility.AccessibilityEvent
import android.view.WindowManager
object GestureHarness { val dispatched = ArrayList<GestureDescription>() }
open class AccessibilityService {
    companion object {
        const val WINDOW_SERVICE = "window"
        const val GLOBAL_ACTION_BACK = 1
        const val GLOBAL_ACTION_HOME = 2
        const val GLOBAL_ACTION_RECENTS = 3
        const val GLOBAL_ACTION_NOTIFICATIONS = 4
        const val GLOBAL_ACTION_QUICK_SETTINGS = 5
    }
    val performedGlobalActions = ArrayList<Int>()
    fun performGlobalAction(action: Int): Boolean { performedGlobalActions += action; return true }
    open fun onServiceConnected() {}
    open fun onAccessibilityEvent(event: AccessibilityEvent?) {}
    open fun onInterrupt() {}
    open fun onUnbind(intent: Intent?): Boolean = false
    open fun onDestroy() {}
    fun getSystemService(name: String): Any = WindowManager()
    fun dispatchGesture(gesture: GestureDescription, callback: GestureResultCallback?, handler: android.os.Handler?): Boolean {
        GestureHarness.dispatched += gesture
        callback?.onCompleted(gesture)
        return true
    }
    open class GestureResultCallback {
        open fun onCompleted(gestureDescription: GestureDescription?) {}
        open fun onCancelled(gestureDescription: GestureDescription?) {}
    }
}
KOTLIN
cat > "$TMP/test/RemoteTouchServiceStubTest.kt" <<'KOTLIN'
package test
import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureHarness
import android.view.KeyEvent
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import org.blink.app.RemoteControlAccessibilityService
import org.blink.app.RemoteKeyboardInputMethodService
import org.blink.app.capture.RemoteKeyboardProtocol as K
import org.blink.app.capture.RemoteTouchProtocol as P

private class RecordingInputConnection : InputConnection {
    val keys = ArrayList<KeyEvent>()
    val texts = ArrayList<String>()
    override fun sendKeyEvent(event: KeyEvent): Boolean { keys += event; return true }
    override fun commitText(text: CharSequence, newCursorPosition: Int): Boolean { texts += text.toString(); return true }
}

private fun send(action: Int, seq: Int, elapsed: Int, points: List<P.Pointer>, actionId: Int = P.ACTION_POINTER_NONE) {
    RemoteControlAccessibilityService.dispatchNormalizedTouch(P.TouchEvent(action, actionId, seq, elapsed, points))
}

fun main() {
    val service = RemoteControlAccessibilityService()
    service.onServiceConnected()
    RemoteControlAccessibilityService.resetControlSequence()
    val ime = RemoteKeyboardInputMethodService()
    val inputConnection = RecordingInputConnection()
    ime.currentInputConnection = inputConnection
    ime.onStartInput(EditorInfo(), false)
    val p0 = P.Pointer(0, 0.15f, 0.2f)
    val p1 = P.Pointer(1, 0.65f, 0.7f)

    send(P.ACTION_DOWN, 1, 0, listOf(p0), 0)
    check(GestureHarness.dispatched.size == 1)
    check(GestureHarness.dispatched.last().strokes.single().willContinue)

    send(P.ACTION_POINTER_DOWN, 2, 20, listOf(p0, p1), 1)
    val second = GestureHarness.dispatched.last().strokes
    check(second.size == 2 && second.count { it.continuation } == 1 && second.all { it.willContinue })

    send(P.ACTION_MOVE, 3, 40, listOf(P.Pointer(0, 0.2f, 0.25f), P.Pointer(1, 0.7f, 0.75f)))
    val third = GestureHarness.dispatched.last().strokes
    check(third.size == 2 && third.all { it.continuation && it.willContinue })
    check(third.map { it.strokeId }.toSet().size == 2) { "Two finger IDs must remain independent" }

    send(P.ACTION_POINTER_UP, 4, 60, listOf(P.Pointer(0, 0.22f, 0.27f), P.Pointer(1, 0.7f, 0.75f)), 1)
    val fourth = GestureHarness.dispatched.last().strokes
    check(fourth.size == 2 && fourth.count { it.willContinue } == 1 && fourth.count { !it.willContinue } == 1)

    send(P.ACTION_MOVE, 5, 80, listOf(P.Pointer(0, 0.25f, 0.3f)))
    check(GestureHarness.dispatched.last().strokes.single().continuation)
    send(P.ACTION_UP, 6, 100, listOf(P.Pointer(0, 0.25f, 0.3f)), 0)
    check(GestureHarness.dispatched.last().strokes.single().let { it.continuation && !it.willContinue })

    // A new gesture resets its elapsed-time origin, even after a previous gesture.
    send(P.ACTION_DOWN, 7, 0, listOf(p0), 0)
    send(P.ACTION_CANCEL, 8, 20, emptyList())
    check(GestureHarness.dispatched.last().strokes.single().let { it.continuation && !it.willContinue })

    send(P.ACTION_DOWN, 9, 0, listOf(p0), 0)
    val beforeRevocation = GestureHarness.dispatched.size
    RemoteControlAccessibilityService.cancelPendingGesture()
    send(P.ACTION_DOWN, 10, 0, listOf(p0), 0)
    check(GestureHarness.dispatched.size == beforeRevocation + 1) { "Revocation must release held pointers, then reject new input" }

    // Keyboard delivery is restricted to the selected IME's active editor connection.
    RemoteControlAccessibilityService.resetControlSequence()
    RemoteControlAccessibilityService.dispatchKeyboard(K.Command.Key(1, K.ACTION_DOWN, 29, 0))
    RemoteControlAccessibilityService.dispatchKeyboard(K.Command.Text(2, "B-Link"))
    check(inputConnection.keys.size == 1 && inputConnection.keys.single().keyCode == 29)
    check(inputConnection.texts == listOf("B-Link"))
    RemoteControlAccessibilityService.dispatchKeyboard(K.Command.System(3, K.SYSTEM_HOME))
    check(service.performedGlobalActions.last() == AccessibilityService.GLOBAL_ACTION_HOME)

    ime.onDestroy()
    service.onDestroy()
    println("ACCESSIBILITY_TOUCH_KEYBOARD: PASS (continued multitouch, pointer cancel, revocation, IME key/text, system navigation)")
}
KOTLIN
kotlinc \
  "$TMP/android/content/Intent.kt" \
  "$TMP/android/content/Context.kt" \
  "$TMP/android/view/View.kt" \
  "$TMP/android/view/inputmethod/EditorInfo.kt" \
  "$TMP/android/inputmethodservice/InputMethodService.kt" \
  "$TMP/android/widget/TextView.kt" \
  "$TMP/android/view/accessibility/AccessibilityEvent.kt" \
  "$TMP/android/graphics/Path.kt" \
  "$TMP/android/util/DisplayMetrics.kt" \
  "$TMP/android/os/Looper.kt" \
  "$TMP/android/os/Handler.kt" \
  "$TMP/android/os/SystemClock.kt" \
  "$TMP/android/view/WindowManager.kt" \
  "$TMP/android/accessibilityservice/GestureDescription.kt" \
  "$TMP/android/accessibilityservice/AccessibilityService.kt" \
  "$ROOT/android/app/src/main/java/org/blink/app/capture/RemoteTouchProtocol.kt" \
  "$ROOT/android/app/src/main/java/org/blink/app/capture/RemoteKeyboardProtocol.kt" \
  "$ROOT/android/app/src/main/java/org/blink/app/RemoteKeyboardInputMethodService.kt" \
  "$ROOT/android/app/src/main/java/org/blink/app/RemoteControlAccessibilityService.kt" \
  "$TMP/test/RemoteTouchServiceStubTest.kt" \
  -include-runtime -d "$TMP/service-test.jar" >/dev/null
java -jar "$TMP/service-test.jar"
