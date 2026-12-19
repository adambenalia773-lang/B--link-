package org.blink.app

import android.animation.ObjectAnimator
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.animation.DecelerateInterpolator

/** Small, dependency-free UI helpers shared by the sender and receiver screens. */
internal object UiKit {
    /**
     * Keeps content clear of the system bars. Android 15 (targetSdk 35) draws apps edge-to-edge,
     * so without this the first controls sit under the status bar and the last under the nav bar.
     */
    @Suppress("DEPRECATION")
    fun applyInsets(content: View, host: View, left: Int, top: Int, right: Int, bottom: Int) {
        host.setOnApplyWindowInsetsListener { _, insets ->
            content.setPadding(
                left + insets.systemWindowInsetLeft,
                top + insets.systemWindowInsetTop,
                right + insets.systemWindowInsetRight,
                bottom + insets.systemWindowInsetBottom
            )
            insets
        }
        host.requestApplyInsets()
    }

    /** Slight scale-down (and optional haptic tick) while a view is pressed. Never consumes the touch. */
    fun pressable(view: View, haptic: Boolean = false) {
        view.setOnTouchListener { v, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    v.animate().setStartDelay(0).scaleX(0.97f).scaleY(0.97f).setDuration(90).start()
                    if (haptic) v.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL ->
                    v.animate().setStartDelay(0).scaleX(1f).scaleY(1f).setDuration(140).start()
            }
            false
        }
    }

    /** Staggered fade-and-rise for the visible children of a screen. */
    fun enterChildren(root: ViewGroup, step: Long = 60L) {
        val density = root.resources.displayMetrics.density
        var index = 0
        for (i in 0 until root.childCount) {
            val child = root.getChildAt(i)
            if (child.visibility == View.GONE) continue
            child.alpha = 0f
            child.translationY = 18f * density
            child.animate().setStartDelay(index * step).alpha(1f).translationY(0f)
                .setDuration(300).setInterpolator(DecelerateInterpolator()).start()
            index++
        }
    }

    /** Short fade-in used when switching between settings sections. */
    fun fadeIn(view: View) {
        val density = view.resources.displayMetrics.density
        view.alpha = 0f
        view.translationY = 10f * density
        view.animate().setStartDelay(0).alpha(1f).translationY(0f).setDuration(220).start()
    }

    /** Gentle breathing animation for "live" indicators. */
    fun pulse(view: View): ObjectAnimator =
        ObjectAnimator.ofFloat(view, View.ALPHA, 1f, 0.25f).apply {
            duration = 700
            repeatCount = ObjectAnimator.INFINITE
            repeatMode = ObjectAnimator.REVERSE
            start()
        }
}
