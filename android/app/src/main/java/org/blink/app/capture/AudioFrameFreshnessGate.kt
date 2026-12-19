package org.blink.app.capture

/**
 * Keeps receiver audio latency bounded when the decoder or AudioTrack falls behind.
 * Network callbacks may enqueue quickly while the playback worker is blocked; when
 * it resumes, packets older than the live edge are discarded instead of played late.
 */
class AudioFrameFreshnessGate(private val maxLatenessUs: Long = 80_000L) {
    private var newestPtsUs: Long = -1L
    private var streamGeneration: Long = 0L

    init { require(maxLatenessUs in 0L..2_000_000L) }

    @Synchronized
    fun currentGeneration(): Long = streamGeneration

    /** Starts a new timestamp domain. Old queued callbacks cannot affect the new stream. */
    @Synchronized
    fun reset(): Long {
        streamGeneration++
        newestPtsUs = -1L
        return streamGeneration
    }

    @Synchronized
    fun observe(ptsUs: Long): Boolean = observe(ptsUs, streamGeneration)

    @Synchronized
    fun observe(ptsUs: Long, expectedGeneration: Long): Boolean {
        if (expectedGeneration != streamGeneration || ptsUs < 0L) return false
        if (ptsUs > newestPtsUs) newestPtsUs = ptsUs
        return true
    }

    @Synchronized
    fun isFresh(ptsUs: Long): Boolean = isFresh(ptsUs, streamGeneration)

    @Synchronized
    fun isFresh(ptsUs: Long, expectedGeneration: Long): Boolean {
        if (expectedGeneration != streamGeneration || ptsUs < 0L || newestPtsUs < 0L || ptsUs > newestPtsUs) return false
        return newestPtsUs - ptsUs <= maxLatenessUs
    }
}
