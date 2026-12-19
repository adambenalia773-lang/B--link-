package org.blink.app.capture

fun main() {
    check(AudioStreamProfile.ECONOMY.bitrate == 48_000)
    check(AudioStreamProfile.LOW.bitrate == 64_000)
    check(AudioStreamProfile.BALANCED.bitrate == 128_000)
    check(AudioStreamProfile.HIGH.bitrate == 192_000)
    check(AudioStreamProfile.STUDIO.bitrate == 256_000)
    check(AudioStreamProfile.values().map { it.bitrate }.zipWithNext().all { it.first < it.second })
    check(AudioStreamProfile.fromName("STUDIO") == AudioStreamProfile.STUDIO)
    check(AudioStreamProfile.fromName("unknown") == AudioStreamProfile.BALANCED)
    println("AUDIO_STREAM_PROFILE: PASS (48/64/128/192/256 kbps AAC-LC profiles and safe fallback)")
}
