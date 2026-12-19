package org.blink.app.capture

/** AAC-LC stereo presets. 48 kHz remains the shared capture clock. */
enum class AudioStreamProfile(val title: String, val bitrate: Int) {
    ECONOMY("توفير · أقل استهلاكاً", 48_000),
    LOW("خفيفة", 64_000),
    BALANCED("متوازنة · موصى بها", 128_000),
    HIGH("عالية", 192_000),
    STUDIO("أعلى جودة", 256_000);

    companion object {
        fun fromName(value: String?): AudioStreamProfile =
            values().firstOrNull { it.name == value } ?: BALANCED
    }
}
