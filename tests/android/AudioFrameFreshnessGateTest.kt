package org.blink.app.capture

fun main() {
    val gate = AudioFrameFreshnessGate(80_000L)
    check(!gate.observe(-1L))
    check(gate.observe(1_000_000L))
    check(gate.isFresh(1_000_000L))
    check(gate.observe(1_080_000L))
    check(gate.isFresh(1_000_000L)) // Exactly inside the 80 ms window.
    check(gate.observe(1_080_001L))
    check(!gate.isFresh(1_000_000L)) // Audio older than 80 ms is discarded at playback time.
    check(gate.isFresh(1_080_000L))
    check(gate.observe(1_050_000L)) // Reordered packet does not move the live edge backwards.
    check(gate.isFresh(1_050_000L))
    check(gate.observe(1_240_002L))
    check(!gate.isFresh(1_080_000L))
    check(gate.isFresh(1_160_002L))
    val oldGeneration = gate.currentGeneration()
    gate.reset()
    check(!gate.isFresh(1_160_002L))
    check(!gate.observe(2_000_000L, oldGeneration)) { "old stream callbacks must be rejected" }
    val newGeneration = gate.currentGeneration()
    check(newGeneration > oldGeneration)
    check(gate.observe(10_000L, newGeneration)) { "new stream may restart its PTS domain" }
    check(gate.observe(20_000L, newGeneration))
    check(gate.isFresh(10_000L, newGeneration))
    check(!gate.isFresh(20_000L, oldGeneration)) { "old generation must never be considered fresh" }
    check(gate.observe(42L) && gate.isFresh(42L))

    val invalid = runCatching { AudioFrameFreshnessGate(-1L) }.isFailure
    check(invalid)
    println("AUDIO_FRAME_FRESHNESS: PASS (80 ms live-edge bound, reordering, invalid PTS, reset and reconnect generation)")
}
