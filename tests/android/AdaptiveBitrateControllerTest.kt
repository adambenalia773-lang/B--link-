package org.blink.app.capture

fun main() {
    val controller = AdaptiveBitrateController(initialBitrate = 2_000_000, ceilingBitrate = 2_000_000)
    var now = 10_000L
    var snapshot = VideoTransportSnapshot(9, 12, 0, 0, 100, now)
    val queuePressure = controller.update(snapshot, now)
    check(queuePressure.changed && queuePressure.bitrate < 2_000_000) {
        "Queue pressure must reduce bitrate"
    }
    check(!queuePressure.requestKeyFrame) { "Queue-only pressure does not require an IDR" }

    snapshot = snapshot.copy(queueDepth = 0, droppedFrames = 2)
    now += 2_000L
    val dropRecovery = controller.update(snapshot, now)
    check(dropRecovery.requestKeyFrame) { "Observed sender drops must request a keyframe" }
    check(dropRecovery.bitrate <= queuePressure.bitrate) { "A loss window must not raise bitrate" }

    val reduced = controller.currentBitrate()
    repeat(3) {
        now += 2_000L
        controller.update(snapshot.copy(droppedFrames = 2, sendFailures = 0, lastSuccessfulSendElapsedMs = now), now)
    }
    check(controller.currentBitrate() >= reduced) { "Three clean windows should permit a cautious increase" }
    check(controller.currentBitrate() <= 2_000_000) { "Bitrate must not exceed the configured ceiling" }

    val beforeRollback = controller.currentBitrate()
    controller.onApplyFailed(requestedBitrate = 400_000, previousBitrate = beforeRollback)
    check(controller.currentBitrate() == beforeRollback) { "Rejected MediaCodec changes must roll back" }

    val floorController = AdaptiveBitrateController(500_000, 500_000)
    repeat(10) {
        val current = floorController.currentBitrate()
        floorController.update(VideoTransportSnapshot(12, 12, (it + 1).toLong(), 0, 100, now), now + it)
        check(floorController.currentBitrate() >= 400_000) { "Bitrate fell below the safety floor" }
        check(floorController.currentBitrate() <= current) { "Sustained pressure unexpectedly raised bitrate" }
    }

    val gate = VideoRecoveryGate()
    check(gate.shouldQueue(keyFrame = false)) { "Normal frames should queue before recovery" }
    // Simulate a P-frame queued before an earlier frame fails on the send worker.
    check(gate.onSendResult(keyFrame = false, success = false)) {
        "A newly failed dependent frame must announce the recovery transition"
    }
    check(!gate.enterRecovery()) { "Repeated recovery entry must not spam keyframe requests" }
    check(!gate.shouldSend(keyFrame = false)) { "Queued dependent frames must be blocked after a send failure" }
    check(gate.shouldQueue(keyFrame = true) && gate.shouldSend(keyFrame = true)) { "A keyframe must remain admissible during recovery" }
    check(!gate.shouldQueue(keyFrame = false)) { "Dependent frames must remain blocked until the keyframe is sent" }
    check(!gate.onSendResult(keyFrame = true, success = false)) {
        "A failed keyframe during recovery must not create a duplicate transition"
    }
    check(gate.requiresKeyFrame()) { "A failed keyframe must not clear recovery state" }
    check(!gate.shouldSend(keyFrame = false)) { "A failed keyframe must keep dependent frames blocked" }
    check(!gate.onSendResult(keyFrame = true, success = true))
    check(!gate.requiresKeyFrame() && gate.shouldSend(keyFrame = false)) { "Only a successfully sent keyframe may reopen the stream" }
    check(gate.enterRecovery()) { "A new overflow must enter recovery exactly once" }
    check(!gate.enterRecovery()) { "Already-active recovery must remain a single transition" }
    check(!gate.shouldQueue(keyFrame = false)) { "Explicit overflow recovery must block dependent pictures" }

    println("ADAPTIVE_BITRATE_AND_RECOVERY: PASS (pressure, ramp-up, rollback, bounds, serialized keyframe recovery)")
}
