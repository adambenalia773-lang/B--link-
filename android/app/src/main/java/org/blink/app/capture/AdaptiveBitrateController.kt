package org.blink.app.capture

/** Snapshot of sender-side queue and encrypted UDP submission counters. */
data class VideoTransportSnapshot(
    val queueDepth: Int,
    val queueCapacity: Int,
    val droppedFrames: Long,
    val sendFailures: Long,
    val sentFrames: Long,
    val lastSuccessfulSendElapsedMs: Long,
    val reconnectCount: Int = 0
)

data class BitrateDecision(
    val bitrate: Int,
    val changed: Boolean,
    val requestKeyFrame: Boolean,
    val reason: String
)

/**
 * Conservative AIMD-style bitrate controller.
 * It reacts to measured local queue pressure and sender drops, and only raises
 * bitrate after several clean windows. It never changes resolution or FPS.
 */
internal class AdaptiveBitrateController(
    initialBitrate: Int,
    private val ceilingBitrate: Int,
    private val floorBitrate: Int = 400_000
) {
    private var currentBitrate = initialBitrate.coerceIn(floorBitrate, ceilingBitrate)
    private var previousDrops = 0L
    private var previousFailures = 0L
    private var cleanWindows = 0

    init {
        require(floorBitrate > 0)
        require(ceilingBitrate >= floorBitrate)
    }

    @Synchronized
    fun update(snapshot: VideoTransportSnapshot, nowElapsedMs: Long): BitrateDecision {
        val dropDelta = (snapshot.droppedFrames - previousDrops).coerceAtLeast(0L)
        val failureDelta = (snapshot.sendFailures - previousFailures).coerceAtLeast(0L)
        previousDrops = snapshot.droppedFrames
        previousFailures = snapshot.sendFailures

        val capacity = snapshot.queueCapacity.coerceAtLeast(1)
        val queueRatio = snapshot.queueDepth.coerceAtLeast(0).toDouble() / capacity.toDouble()
        val sendStalled = snapshot.sentFrames >= 10L &&
            snapshot.lastSuccessfulSendElapsedMs > 0L &&
            nowElapsedMs - snapshot.lastSuccessfulSendElapsedMs >= 1_800L

        val pressure = dropDelta > 0L || failureDelta > 0L || queueRatio >= 0.60 || sendStalled
        val oldBitrate = currentBitrate
        var requestKeyFrame = false
        var reason = "stable"

        if (pressure) {
            cleanWindows = 0
            val multiplier = if (dropDelta > 0L || failureDelta > 0L || queueRatio >= 0.90) 0.78 else 0.88
            currentBitrate = (currentBitrate * multiplier).toInt().coerceAtLeast(floorBitrate)
            requestKeyFrame = dropDelta > 0L || failureDelta > 0L
            reason = when {
                dropDelta > 0L -> "sender drops"
                failureDelta > 0L -> "transport send failures"
                else -> "sender queue pressure"
            }
        } else if (queueRatio <= 0.15) {
            cleanWindows++
            if (cleanWindows >= 3) {
                currentBitrate = (currentBitrate * 1.05).toInt().coerceAtMost(ceilingBitrate)
                cleanWindows = 0
                reason = "three clean windows"
            }
        } else {
            cleanWindows = 0
            reason = "moderate queue use"
        }

        return BitrateDecision(
            bitrate = currentBitrate,
            changed = currentBitrate != oldBitrate,
            requestKeyFrame = requestKeyFrame,
            reason = reason
        )
    }

    /** Roll back controller state when MediaCodec rejects a requested update. */
    @Synchronized
    fun onApplyFailed(requestedBitrate: Int, previousBitrate: Int) {
        if (currentBitrate == requestedBitrate) currentBitrate = previousBitrate
        cleanWindows = 0
    }

    @Synchronized
    fun currentBitrate(): Int = currentBitrate
}
