package org.blink.app.capture

import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets

/**
 * Bounded keyboard/navigation messages inside an already authenticated BLP session.
 * Version 3 is deliberately distinct from the version-2 multitouch message.
 */
object RemoteKeyboardProtocol {
    const val VERSION = 3
    const val TYPE_KEY = 1
    const val TYPE_TEXT = 2
    const val TYPE_SYSTEM = 3
    const val ACTION_DOWN = 0
    const val ACTION_UP = 1
    const val SYSTEM_BACK = 1
    const val SYSTEM_HOME = 2
    const val SYSTEM_RECENTS = 3
    const val SYSTEM_NOTIFICATIONS = 4
    const val SYSTEM_QUICK_SETTINGS = 5
    const val MAX_TEXT_BYTES = 256
    const val MAX_MESSAGE_SIZE = 320
    private const val HEADER_SIZE = 8

    sealed interface Command {
        val sequence: Int
        data class Key(override val sequence: Int, val action: Int, val keyCode: Int, val metaState: Int) : Command
        data class Text(override val sequence: Int, val text: String) : Command
        data class System(override val sequence: Int, val action: Int) : Command
    }

    fun encode(command: Command): ByteArray {
        require(command.sequence != 0) { "Sequence zero is reserved" }
        val body = when (command) {
            is Command.Key -> {
                require(command.action in ACTION_DOWN..ACTION_UP)
                require(command.keyCode in 0..288)
                require(command.metaState and ALLOWED_META_MASK == command.metaState)
                ByteBuffer.allocate(7).order(ByteOrder.BIG_ENDIAN)
                    .put(command.action.toByte()).putShort(command.keyCode.toShort()).putInt(command.metaState).array()
            }
            is Command.Text -> {
                val bytes = command.text.toByteArray(StandardCharsets.UTF_8)
                require(bytes.isNotEmpty() && bytes.size <= MAX_TEXT_BYTES)
                require(command.text.none { it == '\u0000' })
                bytes
            }
            is Command.System -> {
                require(command.action in SYSTEM_BACK..SYSTEM_QUICK_SETTINGS)
                byteArrayOf(command.action.toByte())
            }
        }
        val result = ByteBuffer.allocate(HEADER_SIZE + body.size).order(ByteOrder.BIG_ENDIAN)
            .put(VERSION.toByte())
            .put((when (command) {
                is Command.Key -> TYPE_KEY
                is Command.Text -> TYPE_TEXT
                is Command.System -> TYPE_SYSTEM
            }).toByte())
            .putInt(command.sequence)
            .putShort(body.size.toShort())
            .put(body)
            .array()
        require(result.size <= MAX_MESSAGE_SIZE)
        return result
    }

    fun decode(bytes: ByteArray): Command? {
        if (bytes.size !in (HEADER_SIZE + 1)..MAX_MESSAGE_SIZE) return null
        return runCatching {
            val input = ByteBuffer.wrap(bytes).order(ByteOrder.BIG_ENDIAN)
            if ((input.get().toInt() and 0xff) != VERSION) return null
            val type = input.get().toInt() and 0xff
            val sequence = input.int
            val length = input.short.toInt() and 0xffff
            if (sequence == 0 || length != input.remaining()) return null
            when (type) {
                TYPE_KEY -> {
                    if (length != 7) return null
                    val action = input.get().toInt() and 0xff
                    val keyCode = input.short.toInt() and 0xffff
                    val meta = input.int
                    if (action !in ACTION_DOWN..ACTION_UP || keyCode !in 0..288 ||
                        meta and ALLOWED_META_MASK != meta) return null
                    Command.Key(sequence, action, keyCode, meta)
                }
                TYPE_TEXT -> {
                    if (length !in 1..MAX_TEXT_BYTES) return null
                    val data = ByteArray(length)
                    input.get(data)
                    val decoder = StandardCharsets.UTF_8.newDecoder()
                        .onMalformedInput(CodingErrorAction.REPORT)
                        .onUnmappableCharacter(CodingErrorAction.REPORT)
                    val text = decoder.decode(ByteBuffer.wrap(data)).toString()
                    if (text.isEmpty() || text.any { it == '\u0000' }) return null
                    Command.Text(sequence, text)
                }
                TYPE_SYSTEM -> {
                    if (length != 1) return null
                    val action = input.get().toInt() and 0xff
                    if (action !in SYSTEM_BACK..SYSTEM_QUICK_SETTINGS) return null
                    Command.System(sequence, action)
                }
                else -> null
            }
        }.getOrNull()
    }

    class SequenceGate {
        private var last: Int? = null
        @Synchronized fun accept(value: Int): Boolean {
            if (value == 0) return false
            val previous = last
            if (previous != null && value - previous <= 0) return false
            last = value
            return true
        }
        @Synchronized fun reset() { last = null }
    }

    private const val ALLOWED_META_MASK = 0x0007_107f
}
