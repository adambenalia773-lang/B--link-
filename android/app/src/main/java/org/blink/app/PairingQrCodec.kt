package org.blink.app

import android.graphics.Bitmap
import android.graphics.Color
import android.net.Uri
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.MultiFormatWriter
import java.util.EnumMap

/** Versioned, short-lived local pairing QR. It contains no long-term device secret. */
internal object PairingQrCodec {
    data class Pairing(val host: String, val port: Int, val code: String, val expiresAtEpochMs: Long)

    fun encode(host: String, port: Int, code: String, expiresAtEpochMs: Long): String {
        require(isIpv4(host)) { "Receiver must have a local IPv4 address" }
        require(port in 1..65535)
        require(isPairingCode(code))
        val uri = Uri.Builder()
            .scheme("blink")
            .authority("pair")
            .appendQueryParameter("v", "1")
            .appendQueryParameter("host", host)
            .appendQueryParameter("port", port.toString())
            .appendQueryParameter("code", code.lowercase())
            .appendQueryParameter("exp", expiresAtEpochMs.toString())
            .build()
            .toString()
        require(uri.length <= MAX_PAYLOAD_CHARS) { "Pairing QR data is too large" }
        return uri
    }

    fun decode(contents: String, nowEpochMs: Long = System.currentTimeMillis()): Pairing {
        require(contents.length <= MAX_PAYLOAD_CHARS) { "QR payload is too large" }
        val uri = Uri.parse(contents)
        require(uri.isHierarchical && uri.scheme == "blink" && uri.host == "pair" &&
            uri.port == -1 && uri.path.isNullOrEmpty() && uri.fragment == null) {
            "This QR code is not a B-Link pairing code"
        }
        val requiredParameters = setOf("v", "host", "port", "code", "exp")
        require(uri.queryParameterNames == requiredParameters &&
            requiredParameters.all { uri.getQueryParameters(it).size == 1 }) {
            "The B-Link QR fields are incomplete or duplicated"
        }
        require(uri.getQueryParameter("v") == "1") { "Unsupported B-Link QR version" }
        val host = uri.getQueryParameter("host")?.trim().orEmpty()
        val port = uri.getQueryParameter("port")?.toIntOrNull()
            ?: throw IllegalArgumentException("Missing or invalid port")
        val code = uri.getQueryParameter("code")?.lowercase().orEmpty()
        val expiresAt = uri.getQueryParameter("exp")?.toLongOrNull()
            ?: throw IllegalArgumentException("Missing QR expiry")
        require(isIpv4(host)) { "The QR code does not contain a valid IPv4 address" }
        require(port in 1..65535) { "Invalid UDP port" }
        require(isPairingCode(code)) { "Invalid pairing secret in QR code" }
        // Allow modest wall-clock skew, while never accepting a QR with a long lifetime.
        require(expiresAt >= nowEpochMs - CLOCK_SKEW_TOLERANCE_MS) { "This pairing QR has expired" }
        require(expiresAt <= nowEpochMs + MAX_FUTURE_MS) { "The QR expiry is not plausible" }
        return Pairing(host, port, code, expiresAt)
    }

    fun createBitmap(contents: String, sizePx: Int): Bitmap {
        require(sizePx in 160..1024)
        val hints = EnumMap<EncodeHintType, Any>(EncodeHintType::class.java).apply {
            put(EncodeHintType.MARGIN, 4)
            put(EncodeHintType.CHARACTER_SET, "UTF-8")
            put(EncodeHintType.ERROR_CORRECTION, com.google.zxing.qrcode.decoder.ErrorCorrectionLevel.M)
        }
        val matrix = MultiFormatWriter().encode(contents, BarcodeFormat.QR_CODE, sizePx, sizePx, hints)
        val pixels = IntArray(sizePx * sizePx)
        for (y in 0 until sizePx) {
            val row = y * sizePx
            for (x in 0 until sizePx) pixels[row + x] = if (matrix[x, y]) Color.BLACK else Color.WHITE
        }
        return Bitmap.createBitmap(pixels, sizePx, sizePx, Bitmap.Config.ARGB_8888)
    }

    private fun isPairingCode(value: String): Boolean =
        value.length == 20 && value.all { it in '0'..'9' || it in 'a'..'f' }

    private fun isIpv4(value: String): Boolean {
        val octets = value.split('.')
        if (octets.size != 4 || !octets.all { part ->
                val number = part.toIntOrNull()
                part.isNotEmpty() && part.length <= 3 &&
                    !(part.length > 1 && part.startsWith('0')) &&
                    part.all { it in '0'..'9' } && number != null && number in 0..255
            }) return false
        val first = octets[0].toInt()
        val second = octets[1].toInt()
        // B-Link QR pairing is local-network only: accept RFC1918 endpoints,
        // reject public, loopback, multicast and link-local destinations.
        return first == 10 || (first == 172 && second in 16..31) || (first == 192 && second == 168)
    }

    private const val MAX_PAYLOAD_CHARS = 512
    private const val CLOCK_SKEW_TOLERANCE_MS = 60_000L
    private const val MAX_FUTURE_MS = 11 * 60 * 1000L
}
