import com.blink.blink.InputAccessibilityService

// 30000 random game inputs against the fake Android in stubs/.
fun main() {
    val s = InputAccessibilityService()
    val rnd = java.util.Random(1)
    val held = mutableSetOf<Int>()
    var pressed = 0
    var most = 0
    fun send(kind: Int, id: Int) = s.inject(intArrayOf(kind, id, rnd.nextInt(65536), rnd.nextInt(65536), 0))
    repeat(30000) {
        val id = intArrayOf(0, 10, 11, 29, 30, 31)[rnd.nextInt(6)]
        if (id !in held) { send(0, id); held.add(id); pressed++ }
        else if (rnd.nextBoolean()) send(1, id)
        else { send(2, id); held.remove(id) }
        if (rnd.nextBoolean()) s.complete()
        most = maxOf(most, s.down.size)
    }
    for (id in held) send(2, id)
    repeat(20) { s.complete() }
    println("presses $pressed delivered ${s.started} max-fingers $most stuck ${s.down.size} errors ${android.util.Log.errors}")
}
