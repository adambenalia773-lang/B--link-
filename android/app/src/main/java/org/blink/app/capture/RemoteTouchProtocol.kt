package org.blink.app.capture

import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Bounded multi-pointer messages sent only inside an authenticated BLP session. */
object RemoteTouchProtocol {
    const val ACTION_DOWN = 0
    const val ACTION_POINTER_DOWN = 1
    const val ACTION_MOVE = 2
    const val ACTION_POINTER_UP = 3
    const val ACTION_UP = 4
    const val ACTION_CANCEL = 5

    const val MAX_POINTERS = 5
    const val MAX_GESTURE_DURATION_MS = 5_000
    const val ACTION_POINTER_NONE = 0xff

    private const val VERSION = 2
    private const val HEADER_SIZE = 12
    private const val POINTER_SIZE = 9
    const val MAX_MESSAGE_SIZE = 57

    data class Pointer(val id: Int, val x: Float, val y: Float)
    data class TouchEvent(
        val action: Int,
        val actionPointerId: Int,
        val sequence: Int,
        val elapsedMs: Int,
        val pointers: List<Pointer>
    )

    fun encode(event: TouchEvent): ByteArray {
        validate(event)
        val buffer = ByteBuffer.allocate(HEADER_SIZE + event.pointers.size * POINTER_SIZE)
            .order(ByteOrder.BIG_ENDIAN)
        buffer.put(VERSION.toByte())
            .put(event.action.toByte())
            .put(event.actionPointerId.toByte())
            .put(event.pointers.size.toByte())
            .putInt(event.sequence)
            .putInt(event.elapsedMs)
        event.pointers.forEach { pointer ->
            buffer.put(pointer.id.toByte()).putFloat(pointer.x).putFloat(pointer.y)
        }
        return buffer.array()
    }

    fun decode(bytes: ByteArray): TouchEvent? {
        if (bytes.size !in HEADER_SIZE..MAX_MESSAGE_SIZE) return null
        return runCatching {
            val buffer = ByteBuffer.wrap(bytes).order(ByteOrder.BIG_ENDIAN)
            if ((buffer.get().toInt() and 0xff) != VERSION) return null
            val action = buffer.get().toInt() and 0xff
            val actionPointerId = buffer.get().toInt() and 0xff
            val count = buffer.get().toInt() and 0xff
            val sequence = buffer.int
            val elapsed = buffer.int
            if (count > MAX_POINTERS || bytes.size != HEADER_SIZE + count * POINTER_SIZE) return null
            val pointers = ArrayList<Pointer>(count)
            repeat(count) {
                val id = buffer.get().toInt() and 0xff
                val x = buffer.float
                val y = buffer.float
                pointers += Pointer(id, x, y)
            }
            TouchEvent(action, actionPointerId, sequence, elapsed, pointers).also(::validate)
        }.getOrNull()
    }

    private fun validate(event: TouchEvent) {
        require(event.action in ACTION_DOWN..ACTION_CANCEL) { "Unknown touch action" }
        require(event.sequence != 0) { "Touch sequence zero is reserved" }
        require(event.elapsedMs in 0..MAX_GESTURE_DURATION_MS) { "Touch duration is outside the allowed range" }
        require(event.pointers.size <= MAX_POINTERS) { "Too many simultaneous pointers" }
        require(event.pointers.map { it.id }.distinct().size == event.pointers.size) { "Duplicate pointer id" }
        event.pointers.forEach {
            require(it.id in 0..31) { "Invalid pointer id" }
            require(it.x.isFinite() && it.y.isFinite() && it.x in 0f..1f && it.y in 0f..1f) {
                "Touch coordinates must be finite and normalized"
            }
        }
        when (event.action) {
            ACTION_DOWN, ACTION_UP -> {
                require(event.pointers.size == 1 && event.actionPointerId == event.pointers.single().id)
            }
            ACTION_POINTER_DOWN, ACTION_POINTER_UP -> {
                require(event.pointers.size in 2..MAX_POINTERS && event.pointers.any { it.id == event.actionPointerId })
            }
            ACTION_MOVE -> require(event.pointers.isNotEmpty() && event.actionPointerId == ACTION_POINTER_NONE)
            ACTION_CANCEL -> require(event.pointers.isEmpty() && event.actionPointerId == ACTION_POINTER_NONE)
        }
    }

    /** Wrap-safe gate: accepts only strictly newer 32-bit sequence values. */
    class SequenceGate {
        private var last: Int? = null

        @Synchronized
        fun accept(sequence: Int): Boolean {
            if (sequence == 0) return false
            val previous = last
            if (previous != null && sequence - previous <= 0) return false
            last = sequence
            return true
        }

        @Synchronized
        fun reset() { last = null }
    }
}
