package org.blink.app.capture

/** Maps viewer pixels onto the fitted video rectangle, excluding letterbox bars. */
object RemoteTouchCoordinates {
    data class NormalizedPoint(val x: Float, val y: Float)

    fun map(
        touchX: Float,
        touchY: Float,
        viewWidth: Float,
        viewHeight: Float,
        videoWidth: Float,
        videoHeight: Float,
        clampToImage: Boolean = false
    ): NormalizedPoint? {
        if (!touchX.isFinite() || !touchY.isFinite() ||
            !viewWidth.isFinite() || !viewHeight.isFinite() ||
            !videoWidth.isFinite() || !videoHeight.isFinite() ||
            viewWidth <= 0f || viewHeight <= 0f || videoWidth <= 0f || videoHeight <= 0f) return null

        val scale = minOf(viewWidth / videoWidth, viewHeight / videoHeight)
        if (!scale.isFinite() || scale <= 0f) return null
        val renderedWidth = videoWidth * scale
        val renderedHeight = videoHeight * scale
        if (!renderedWidth.isFinite() || !renderedHeight.isFinite() ||
            renderedWidth <= 0f || renderedHeight <= 0f) return null

        val left = (viewWidth - renderedWidth) / 2f
        val top = (viewHeight - renderedHeight) / 2f
        val rawX = (touchX - left) / renderedWidth
        val rawY = (touchY - top) / renderedHeight
        if (!rawX.isFinite() || !rawY.isFinite()) return null
        if (!clampToImage && (rawX !in 0f..1f || rawY !in 0f..1f)) return null
        return NormalizedPoint(rawX.coerceIn(0f, 1f), rawY.coerceIn(0f, 1f))
    }
}
