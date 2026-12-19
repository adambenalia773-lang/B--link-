#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/android/net" "$TMP/android/graphics" "$TMP/com/google/zxing/qrcode/decoder" "$TMP/com/google/zxing"
cat > "$TMP/android/net/Uri.kt" <<'KOTLIN'
package android.net
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder
import java.nio.charset.StandardCharsets
class Uri private constructor(private val parsed: URI) {
    val scheme: String? get() = parsed.scheme
    val host: String? get() = parsed.host
    val port: Int get() = parsed.port
    val path: String? get() = parsed.path
    val fragment: String? get() = parsed.rawFragment
    val isHierarchical: Boolean get() = !parsed.isOpaque
    val queryParameterNames: Set<String> get() = queryPairs().map { it.first }.toSet()
    fun getQueryParameter(name: String): String? = getQueryParameters(name).firstOrNull()
    fun getQueryParameters(name: String): List<String> = queryPairs().filter { it.first == name }.map { it.second }
    private fun queryPairs(): List<Pair<String, String>> = parsed.rawQuery?.split('&')?.filter { it.isNotEmpty() }?.map {
        val bits = it.split('=', limit = 2)
        URLDecoder.decode(bits[0], StandardCharsets.UTF_8) to URLDecoder.decode(bits.getOrElse(1) { "" }, StandardCharsets.UTF_8)
    } ?: emptyList()
    override fun toString(): String = parsed.toString()
    class Builder {
        private var scheme = ""
        private var authority = ""
        private val query = ArrayList<Pair<String, String>>()
        fun scheme(value: String) = apply { scheme = value }
        fun authority(value: String) = apply { authority = value }
        fun appendQueryParameter(key: String, value: String) = apply { query += key to value }
        fun build(): Uri {
            val q = query.joinToString("&") { (k, v) -> enc(k) + "=" + enc(v) }
            return Uri(URI("$scheme://$authority?$q"))
        }
        private fun enc(s: String) = URLEncoder.encode(s, StandardCharsets.UTF_8)
    }
    companion object { fun parse(value: String) = Uri(URI(value)) }
}
KOTLIN
cat > "$TMP/android/graphics/Graphics.kt" <<'KOTLIN'
package android.graphics
class Bitmap {
    enum class Config { ARGB_8888 }
    companion object { fun createBitmap(pixels: IntArray, width: Int, height: Int, config: Config) = Bitmap() }
}
object Color { const val BLACK = 0xff000000.toInt(); const val WHITE = -1 }
KOTLIN
cat > "$TMP/com/google/zxing/Zxing.kt" <<'KOTLIN'
package com.google.zxing
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
enum class BarcodeFormat { QR_CODE }
enum class EncodeHintType { MARGIN, CHARACTER_SET, ERROR_CORRECTION }
class BitMatrix { operator fun get(x: Int, y: Int) = (x + y) % 2 == 0 }
class MultiFormatWriter { fun encode(value: String, format: BarcodeFormat, width: Int, height: Int, hints: Map<EncodeHintType, *>): BitMatrix = BitMatrix() }
KOTLIN
cat > "$TMP/com/google/zxing/qrcode/decoder/ErrorCorrectionLevel.kt" <<'KOTLIN'
package com.google.zxing.qrcode.decoder
object ErrorCorrectionLevel { val M = Any() }
KOTLIN
cat > "$TMP/PairingQrCodecTest.kt" <<'KOTLIN'
package org.blink.app
fun main() {
    val now = 1_800_000_000_000L
    val payload = PairingQrCodec.encode("192.168.1.44", 47000, "0123456789abcdef0123", now + 600_000L)
    val decoded = PairingQrCodec.decode(payload, now)
    check(decoded.host == "192.168.1.44" && decoded.port == 47000 && decoded.code == "0123456789abcdef0123")
    PairingQrCodec.createBitmap(payload, 480)
    val rejected = listOf(
        PairingQrCodec.encode("10.0.0.2", 47000, "0123456789abcdef0123", now + 600_000L).replace("v=1", "v=2"),
        payload.replace("192.168.1.44", "8.8.8.8"),
        payload.replace("exp=${now + 600_000L}", "exp=${now - 61_000L}"),
        payload + "&host=192.168.1.55",
        payload.replace("blink://pair", "https://pair")
    )
    for (bad in rejected) check(runCatching { PairingQrCodec.decode(bad, now) }.isFailure) { "Expected QR payload rejection: $bad" }
    println("PAIRING_QR_CODEC: PASS (version, expiry, RFC1918 endpoint, uniqueness, format and bitmap path)")
}
KOTLIN
kotlinc "$TMP/android/net/Uri.kt" "$TMP/android/graphics/Graphics.kt" "$TMP/com/google/zxing/Zxing.kt" "$TMP/com/google/zxing/qrcode/decoder/ErrorCorrectionLevel.kt" "$ROOT/android/app/src/main/java/org/blink/app/PairingQrCodec.kt" "$TMP/PairingQrCodecTest.kt" -include-runtime -d "$TMP/pairing-qr-test.jar" >/dev/null
java -jar "$TMP/pairing-qr-test.jar"
