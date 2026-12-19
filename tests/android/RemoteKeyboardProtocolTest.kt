package org.blink.app.capture

fun main() {
    val keyDown = RemoteKeyboardProtocol.Command.Key(1, RemoteKeyboardProtocol.ACTION_DOWN, 29, 0x1000)
    check(RemoteKeyboardProtocol.decode(RemoteKeyboardProtocol.encode(keyDown)) == keyDown)

    val text = RemoteKeyboardProtocol.Command.Text(2, "مرحبا B-Link 🙂")
    check(RemoteKeyboardProtocol.decode(RemoteKeyboardProtocol.encode(text)) == text)

    val actions = listOf(
        RemoteKeyboardProtocol.SYSTEM_BACK,
        RemoteKeyboardProtocol.SYSTEM_HOME,
        RemoteKeyboardProtocol.SYSTEM_RECENTS,
        RemoteKeyboardProtocol.SYSTEM_NOTIFICATIONS,
        RemoteKeyboardProtocol.SYSTEM_QUICK_SETTINGS
    )
    actions.forEachIndexed { index, action ->
        val command = RemoteKeyboardProtocol.Command.System(index + 3, action)
        check(RemoteKeyboardProtocol.decode(RemoteKeyboardProtocol.encode(command)) == command)
    }

    check(RemoteKeyboardProtocol.decode(byteArrayOf(3, 1, 0, 0, 0, 1, 0, 7)) == null)
    check(RemoteKeyboardProtocol.decode(ByteArray(321)) == null)
    val tooLarge = RemoteKeyboardProtocol.Command.Text(99, "x".repeat(257))
    check(runCatching { RemoteKeyboardProtocol.encode(tooLarge) }.isFailure)
    check(!RemoteKeyboardProtocol.SequenceGate().accept(0))
    val gate = RemoteKeyboardProtocol.SequenceGate()
    check(gate.accept(1) && !gate.accept(1) && gate.accept(2))
    println("REMOTE_KEYBOARD_PROTOCOL: PASS (key down/up framing, UTF-8 text, system actions, bounds, replay gate)")
}
