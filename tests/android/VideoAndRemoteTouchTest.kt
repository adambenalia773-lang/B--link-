package org.blink.app.capture

fun main() {
    val portrait = VideoQualityProfile.BALANCED.dimensions(1080, 2340)
    check(portrait.width == 886 && portrait.height == 1920) { "Balanced profile should cap long edge at 1920 and preserve portrait ratio" }
    val oversized = VideoQualityProfile.HIGH.dimensions(1440, 3200)
    check(oversized.width == 1152 && oversized.height == 2560) { "High profile should preserve portrait ratio at its 2560 long-edge cap" }
    val landscape = VideoQualityProfile.ECONOMY.dimensions(2560, 1440)
    check(landscape.width == 1280 && landscape.height == 720) { "Economy profile should cap landscape at 720p" }
    check(VideoQualityProfile.SMOOTH.supportedFrameRate { it <= 30 } == 30) { "60 FPS should fall back to 30 when unsupported" }
    check(VideoQualityProfile.HIGH.frameRateCandidates() == listOf(60, 30, 24, 15))
    check(VideoQualityProfile.ULTRA.dimensions(3840, 2160) == VideoQualityProfile.Dimensions(3840, 2160))
    check(VideoQualityProfile.ULTRA.frameRateCandidates() == listOf(30, 24, 15))
    val ultraPortrait = VideoQualityProfile.ULTRA.dimensions(1440, 3200)
    check(ultraPortrait.width == 1440 && ultraPortrait.height == 3200) {
        "4K preset must preserve a high-resolution portrait source without forcing landscape geometry"
    }
    check(VideoQualityProfile.ULTRA.resolutionCandidates(3840, 2160).first() == VideoQualityProfile.Dimensions(3840, 2160))
    check(VideoQualityProfile.BALANCED.initialBitrate(886, 1920, 30) in 650_000..6_000_000)
    val fallbackSizes = VideoQualityProfile.HIGH.resolutionCandidates(1080, 2400)
    check(fallbackSizes.first() == VideoQualityProfile.HIGH.dimensions(1080, 2400))
    check(fallbackSizes.zipWithNext().all { (a, b) -> a.width * a.height >= b.width * b.height })
    check(fallbackSizes.all { it.width % 2 == 0 && it.height % 2 == 0 })

    val one = RemoteTouchProtocol.Pointer(0, 0.25f, 0.75f)
    val down = RemoteTouchProtocol.TouchEvent(RemoteTouchProtocol.ACTION_DOWN, 0, 1, 0, listOf(one))
    check(RemoteTouchProtocol.decode(RemoteTouchProtocol.encode(down)) == down)
    val pointerDown = RemoteTouchProtocol.TouchEvent(
        RemoteTouchProtocol.ACTION_POINTER_DOWN, 1, 2, 120,
        listOf(one, RemoteTouchProtocol.Pointer(1, 0.75f, 0.75f))
    )
    check(RemoteTouchProtocol.decode(RemoteTouchProtocol.encode(pointerDown)) == pointerDown)
    val pinchMove = RemoteTouchProtocol.TouchEvent(
        RemoteTouchProtocol.ACTION_MOVE, RemoteTouchProtocol.ACTION_POINTER_NONE, 3, 220,
        listOf(RemoteTouchProtocol.Pointer(0, 0.18f, 0.75f), RemoteTouchProtocol.Pointer(1, 0.82f, 0.75f))
    )
    check(RemoteTouchProtocol.decode(RemoteTouchProtocol.encode(pinchMove)) == pinchMove)
    val pointerUp = pointerDown.copy(action = RemoteTouchProtocol.ACTION_POINTER_UP, sequence = 4, elapsedMs = 280)
    check(RemoteTouchProtocol.decode(RemoteTouchProtocol.encode(pointerUp)) == pointerUp)
    val up = down.copy(action = RemoteTouchProtocol.ACTION_UP, sequence = 5, elapsedMs = 330)
    check(RemoteTouchProtocol.decode(RemoteTouchProtocol.encode(up)) == up)
    val cancel = RemoteTouchProtocol.TouchEvent(
        RemoteTouchProtocol.ACTION_CANCEL, RemoteTouchProtocol.ACTION_POINTER_NONE, 6, 340, emptyList()
    )
    check(RemoteTouchProtocol.decode(RemoteTouchProtocol.encode(cancel)) == cancel)

    val fivePointers = (0 until RemoteTouchProtocol.MAX_POINTERS).map {
        RemoteTouchProtocol.Pointer(it, it / 5f, (4 - it) / 5f)
    }
    val fiveFingerMove = RemoteTouchProtocol.TouchEvent(
        RemoteTouchProtocol.ACTION_MOVE, RemoteTouchProtocol.ACTION_POINTER_NONE, 7, 500, fivePointers
    )
    val fiveBytes = RemoteTouchProtocol.encode(fiveFingerMove)
    check(fiveBytes.size == RemoteTouchProtocol.MAX_MESSAGE_SIZE && RemoteTouchProtocol.decode(fiveBytes) == fiveFingerMove)
    check(RemoteTouchProtocol.MAX_MESSAGE_SIZE == 57)

    check(runCatching { RemoteTouchProtocol.encode(down.copy(action = 99)) }.isFailure)
    check(runCatching { RemoteTouchProtocol.encode(down.copy(sequence = 0)) }.isFailure)
    check(runCatching { RemoteTouchProtocol.encode(down.copy(elapsedMs = 5001)) }.isFailure)
    check(runCatching { RemoteTouchProtocol.encode(down.copy(pointers = listOf(one, one))) }.isFailure)
    check(runCatching { RemoteTouchProtocol.encode(down.copy(pointers = listOf(one.copy(x = Float.NaN)))) }.isFailure)
    check(runCatching { RemoteTouchProtocol.encode(down.copy(pointers = listOf(one.copy(x = -0.01f)))) }.isFailure)
    check(runCatching { RemoteTouchProtocol.encode(pointerDown.copy(pointers = pointerDown.pointers + fivePointers)) }.isFailure)
    check(RemoteTouchProtocol.decode(byteArrayOf(2, 0)) == null)
    check(RemoteTouchProtocol.decode(fiveBytes + byteArrayOf(0)) == null)

    val sequence = RemoteTouchProtocol.SequenceGate()
    check(sequence.accept(Int.MAX_VALUE))
    check(!sequence.accept(Int.MAX_VALUE))
    check(sequence.accept(Int.MIN_VALUE)) { "Sequence gate must allow wrap-around" }
    check(!sequence.accept(Int.MAX_VALUE)) { "Reordered old touch messages must be rejected" }
    sequence.reset()
    check(sequence.accept(1))

    val center = RemoteTouchCoordinates.map(500f, 500f, 1000f, 1000f, 1920f, 1080f)
    check(center != null && kotlin.math.abs(center.x - 0.5f) < 0.001f && kotlin.math.abs(center.y - 0.5f) < 0.001f)
    check(RemoteTouchCoordinates.map(500f, 20f, 1000f, 1000f, 1920f, 1080f) == null) {
        "A touch inside the top letterbox must not map onto the video"
    }
    val terminal = RemoteTouchCoordinates.map(500f, -50f, 1000f, 1000f, 1920f, 1080f, clampToImage = true)
    check(terminal != null && terminal.y == 0f) { "Terminal UP should clamp to the nearest video edge" }
    check(RemoteTouchCoordinates.map(Float.NaN, 10f, 100f, 100f, 20f, 20f) == null)
    check(RemoteTouchCoordinates.map(10f, 10f, 0f, 100f, 20f, 20f) == null)

    println("VIDEO_QUALITY_AND_MULTI_TOUCH: PASS (five pointers, pinch traces, strict framing, wrap-safe sequence order, letterbox and edge mapping)")
}
