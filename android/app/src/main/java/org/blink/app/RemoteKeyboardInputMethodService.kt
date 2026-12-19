package org.blink.app

import android.inputmethodservice.InputMethodService
import android.os.SystemClock
import android.view.KeyEvent
import android.view.KeyCharacterMap
import android.view.View
import android.widget.TextView

/**
 * Optional, user-selected input method used only to inject authenticated remote keys
 * into the currently focused editor. It does not observe or collect typed text.
 */
class RemoteKeyboardInputMethodService : InputMethodService() {
    override fun onCreateInputView(): View = TextView(this).apply {
        text = "B-Link remote input is active"
        textSize = 1f
        alpha = 0.01f
        setPadding(0, 0, 0, 0)
    }

    // Keep the phone's software keyboard out of the mirrored screen. The IME remains
    // the selected input method and can use the active editor's InputConnection.
    override fun onEvaluateInputViewShown(): Boolean = false

    private fun sendRemoteKey(action: Int, keyCode: Int, metaState: Int): Boolean {
        val connection = currentInputConnection ?: return false
        val now = SystemClock.uptimeMillis()
        val event = KeyEvent(now, now, action, keyCode, 0, metaState,
            KeyCharacterMap.VIRTUAL_KEYBOARD, 0, KeyEvent.FLAG_FROM_SYSTEM)
        return runCatching { connection.sendKeyEvent(event) }.getOrDefault(false)
    }

    private fun sendRemoteText(text: String): Boolean {
        val connection = currentInputConnection ?: return false
        return runCatching { connection.commitText(text, 1) }.getOrDefault(false)
    }

    companion object {
        @Volatile private var active: RemoteKeyboardInputMethodService? = null

        fun dispatchRemoteKey(action: Int, keyCode: Int, metaState: Int): Boolean =
            active?.sendRemoteKey(action, keyCode, metaState) ?: false

        fun dispatchRemoteText(text: String): Boolean = active?.sendRemoteText(text) ?: false
    }

    override fun onStartInput(attribute: android.view.inputmethod.EditorInfo?, restarting: Boolean) {
        super.onStartInput(attribute, restarting)
        active = this
    }

    override fun onFinishInput() {
        if (active === this) active = null
        super.onFinishInput()
    }

    override fun onDestroy() {
        if (active === this) active = null
        super.onDestroy()
    }
}
