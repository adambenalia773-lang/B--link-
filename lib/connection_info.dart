import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// Arabic-Indic and Persian digits (and the Arabic decimal mark) to ASCII.
/// Same length in and out, so text cursors stay valid.
String toAsciiDigits(String s) => String.fromCharCodes(s.codeUnits.map((c) {
      if (c >= 0x660 && c <= 0x669) return c - 0x660 + 0x30;
      if (c >= 0x6F0 && c <= 0x6F9) return c - 0x6F0 + 0x30;
      if (c == 0x66B) return 0x2E;
      return c;
    }));

/// What the receiver shows (QR) and the sender reads (QR or manual entry).
/// QR format: a blink URL with a host, port, six-digit code and optional
/// base64url X25519 public key.
/// Manual entry has no key (pk == null); the user then confirms the SAS.
class ConnectionInfo {
  final String host;
  final int port;
  final String code;
  final Uint8List? pk;
  const ConnectionInfo(this.host, this.port, this.code, [this.pk]);

  static const int defaultPort = 48620;

  String encode() {
    final k = pk == null ? '' : '&pk=${base64Url.encode(pk!).replaceAll('=', '')}';
    return 'blink://$host:$port?code=$code$k';
  }

  static ConnectionInfo? parse(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || uri.scheme != 'blink') return null;
    final code = uri.queryParameters['code'];
    if (uri.host.isEmpty || !uri.hasPort || code == null) return null;
    final base = fromParts(uri.host, uri.port.toString(), code);
    if (base == null) return null;
    final pkStr = uri.queryParameters['pk'];
    if (pkStr == null) return base;
    try {
      final padded = pkStr.padRight((pkStr.length + 3) ~/ 4 * 4, '=');
      final bytes = base64Url.decode(padded);
      if (bytes.length != 32) return null;
      return ConnectionInfo(base.host, base.port, base.code, Uint8List.fromList(bytes));
    } catch (_) {
      return null;
    }
  }

  static bool validHost(String h) {
    final m = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$').firstMatch(h.trim());
    if (m == null) return false;
    for (var i = 1; i <= 4; i++) {
      if (int.parse(m.group(i)!) > 255) return false;
    }
    return true;
  }

  static bool validPort(String p) {
    final n = int.tryParse(p.trim());
    return n != null && n >= 1 && n <= 65535;
  }

  static bool validCode(String c) => RegExp(r'^[0-9]{6}$').hasMatch(c.trim());

  /// Pasted text: a blink:// link, or "ip:port". Fields not found stay null.
  static ({String? host, String? port, String? code})? parseLoose(String raw) {
    raw = toAsciiDigits(raw);
    final full = parse(raw);
    if (full != null) return (host: full.host, port: '${full.port}', code: full.code);
    final m = RegExp(r'(\d{1,3}(?:\.\d{1,3}){3})\s*[: ]\s*(\d{1,5})').firstMatch(raw);
    if (m == null) return null;
    return (host: m.group(1), port: m.group(2), code: null);
  }

  /// Validates manual input. Returns null if anything is invalid.
  static ConnectionInfo? fromParts(String host, String port, String code) {
    final p = int.tryParse(port.trim());
    final h = host.trim();
    final c = code.trim();
    if (p == null || p < 1 || p > 65535) return null;
    if (!RegExp(r'^[0-9]{6}$').hasMatch(c)) return null;
    final m = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$').firstMatch(h);
    if (m == null) return null;
    for (var i = 1; i <= 4; i++) {
      if (int.parse(m.group(i)!) > 255) return null;
    }
    return ConnectionInfo(h, p, c);
  }

  static String randomCode() {
    final r = Random.secure();
    return List.generate(6, (_) => r.nextInt(10)).join();
  }
}
