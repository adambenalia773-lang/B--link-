import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart' show SecretKey;
import 'crypto.dart';

/// Optional UDP path for video only (control stays on TCP). A lost packet costs
/// at most one frame instead of stalling the stream. Every datagram is
/// [counter:8][ChaCha20-Poly1305(header+data)] under a key used only here.
const int udpChunk = 1100;
const int fecGroup = 8; // one XOR parity packet per 8 data packets
const int _header = 13; // frameId u32, index u16, count u16, frameLen u32, flags u8
const int flagData = 0, flagParity = 1, flagProbe = 2;
const int maxUdpFrame = 4 * 1024 * 1024;

Uint8List _packet(int frameId, int index, int count, int len, int flags, List<int> body) {
  final b = Uint8List(_header + body.length);
  final d = ByteData.sublistView(b);
  d.setUint32(0, frameId);
  d.setUint16(4, index);
  d.setUint16(6, count);
  d.setUint32(8, len);
  b[12] = flags;
  b.setRange(_header, b.length, body);
  return b;
}

/// Data packets plus one parity packet per group.
List<Uint8List> packetize(int frameId, Uint8List frame) {
  if (frame.isEmpty || frame.length > maxUdpFrame) return const [];
  final count = (frame.length + udpChunk - 1) ~/ udpChunk;
  final out = <Uint8List>[];
  for (var g = 0; g * fecGroup < count; g++) {
    final parity = Uint8List(udpChunk);
    for (var i = g * fecGroup; i < min(count, (g + 1) * fecGroup); i++) {
      final chunk = Uint8List.sublistView(frame, i * udpChunk, min(frame.length, (i + 1) * udpChunk));
      out.add(_packet(frameId, i, count, frame.length, flagData, chunk));
      for (var k = 0; k < chunk.length; k++) {
        parity[k] ^= chunk[k];
      }
    }
    out.add(_packet(frameId, g, count, frame.length, flagParity, parity));
  }
  return out;
}

class _Partial {
  _Partial(this.count, this.len) : chunks = List<Uint8List?>.filled(count, null);
  final int count;
  final int len;
  final List<Uint8List?> chunks;
  final Map<int, Uint8List> parity = {};
}

/// Rebuilds frames in order; repairs one lost packet per group; a frame that is
/// overtaken by a newer complete one is abandoned (and counted in [lost]).
class FrameAssembler {
  final Map<int, _Partial> _parts = {};
  int _last = -1;
  int lost = 0;
  int recovered = 0;

  Uint8List? add(Uint8List p) {
    if (p.length < _header) return null;
    final d = ByteData.sublistView(p);
    final id = d.getUint32(0), index = d.getUint16(4), count = d.getUint16(6), len = d.getUint32(8);
    final flags = p[12];
    if (id <= _last || len == 0 || len > maxUdpFrame || count != (len + udpChunk - 1) ~/ udpChunk) return null;
    final part = _parts.putIfAbsent(id, () => _Partial(count, len));
    if (part.len != len) return null;
    final body = Uint8List.fromList(p.sublist(_header));
    final int group;
    if (flags == flagData && index < count) {
      if (body.length != min(udpChunk, len - index * udpChunk)) return null;
      part.chunks[index] = body;
      group = index ~/ fecGroup;
    } else if (flags == flagParity && index * fecGroup < count && body.length == udpChunk) {
      part.parity[index] = body;
      group = index;
    } else {
      return null;
    }
    _repair(part, group);
    if (part.chunks.any((c) => c == null)) {
      while (_parts.length > 4) {
        _parts.remove(_parts.keys.reduce(min));
      }
      return null;
    }
    final out = Uint8List(len);
    for (var i = 0; i < count; i++) {
      out.setRange(i * udpChunk, i * udpChunk + part.chunks[i]!.length, part.chunks[i]!);
    }
    lost += id - _last - 1;
    _last = id;
    _parts.removeWhere((k, _) => k <= id);
    return out;
  }

  void _repair(_Partial part, int g) {
    final parity = part.parity[g];
    if (parity == null) return;
    final end = min(part.count, (g + 1) * fecGroup);
    var missing = -1;
    for (var i = g * fecGroup; i < end; i++) {
      if (part.chunks[i] == null) {
        if (missing >= 0) return; // two losses: cannot repair
        missing = i;
      }
    }
    if (missing < 0) return;
    final fix = Uint8List.fromList(parity);
    for (var i = g * fecGroup; i < end; i++) {
      final c = part.chunks[i];
      if (c == null) continue;
      for (var k = 0; k < c.length; k++) {
        fix[k] ^= c[k];
      }
    }
    part.chunks[missing] = Uint8List.fromList(fix.sublist(0, min(udpChunk, part.len - missing * udpChunk)));
    recovered++;
  }
}

/// Rejects datagrams seen before (or too old to tell).
class ReplayWindow {
  static const int size = 4096;
  final Set<int> _seen = {};
  int _highest = -1;

  bool accept(int counter) {
    if (counter <= _highest - size || _seen.contains(counter)) return false;
    _seen.add(counter);
    if (counter > _highest) _highest = counter;
    if (_seen.length > size * 2) _seen.removeWhere((c) => c <= _highest - size);
    return true;
  }
}

class UdpVideoSender {
  UdpVideoSender._(this._sock, this._key);
  final RawDatagramSocket _sock;
  final SecretKey _key;
  InternetAddress? host;
  int port = 0;
  int _counter = 0; // never reset: a nonce is used once per key
  int _frameId = 0;

  static Future<UdpVideoSender> bind(SecretKey key) async =>
      UdpVideoSender._(await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0), key);

  Future<void> _emit(Uint8List plain) async {
    final h = host;
    if (h == null) return;
    final c = _counter++;
    final sealed = await seal(_key, c, plain);
    final d = Uint8List(8 + sealed.length);
    ByteData.sublistView(d).setUint64(0, c);
    d.setRange(8, d.length, sealed);
    _sock.send(d, h, port);
  }

  Future<void> probe() => _emit(_packet(0, 0, 0, 0, flagProbe, const []));

  Future<void> _tail = Future.value();

  /// Frames leave one after another, so their packets never interleave.
  Future<void> send(Uint8List frame) {
    final next = _tail.then((_) => _sendNow(frame));
    _tail = next.catchError((_) {});
    return next;
  }

  Future<void> _sendNow(Uint8List frame) async {
    var n = 0;
    for (final p in packetize(_frameId++, frame)) {
      await _emit(p);
      if (++n % 16 == 0) await Future<void>.delayed(const Duration(milliseconds: 1)); // pace bursts
    }
  }

  void close() => _sock.close();
}

class UdpVideoReceiver {
  UdpVideoReceiver._(this._sock, this._key, this._peer);
  final RawDatagramSocket _sock;
  final SecretKey _key;
  final InternetAddress _peer;
  final FrameAssembler assembler = FrameAssembler();
  final ReplayWindow _replay = ReplayWindow();
  Future<void> _chain = Future.value();
  DateTime? lastRx;

  int get port => _sock.port;

  static Future<UdpVideoReceiver> bind(
    SecretKey key,
    InternetAddress peer, {
    required void Function(Uint8List) onFrame,
    required void Function() onReady,
  }) async {
    final r = UdpVideoReceiver._(await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0), key, peer);
    var ready = false;
    r._sock.listen((e) {
      if (e != RawSocketEvent.read) return;
      Datagram? dg;
      while ((dg = r._sock.receive()) != null) {
        final data = dg!.data;
        if (dg.address.address != r._peer.address || data.length < 24) continue;
        r._chain = r._chain.then((_) async {
          try {
            final c = ByteData.sublistView(data).getUint64(0);
            final plain = await open(r._key, c, Uint8List.fromList(data.sublist(8)));
            if (!r._replay.accept(c)) return;
            r.lastRx = DateTime.now();
            if (plain.length >= _header && plain[12] == flagProbe) {
              if (!ready) {
                ready = true;
                onReady();
              }
              return;
            }
            final f = r.assembler.add(plain);
            if (f != null) onFrame(f);
          } catch (_) {
            // forged or damaged datagram: ignore
          }
        });
      }
    });
    return r;
  }

  void close() => _sock.close();
}
