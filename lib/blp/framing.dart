import 'dart:typed_data';

const int maxFrame = 16 * 1024 * 1024;

/// Frame = 4-byte big-endian length + payload.
Uint8List frame(List<int> payload) {
  final out = Uint8List(4 + payload.length);
  ByteData.sublistView(out).setUint32(0, payload.length);
  out.setRange(4, out.length, payload);
  return out;
}

/// Frame size allowed right now: small until the peer has authenticated.
class FrameLimit {
  int max = 1024;
}

/// Splits a byte stream into frames, whatever the chunk boundaries are.
Stream<Uint8List> readFrames(Stream<Uint8List> input, {FrameLimit? limit}) async* {
  var buf = Uint8List(0);
  await for (final chunk in input) {
    if (buf.isEmpty) {
      buf = chunk;
    } else {
      final merged = Uint8List(buf.length + chunk.length)
        ..setRange(0, buf.length, buf)
        ..setRange(buf.length, buf.length + chunk.length, chunk);
      buf = merged;
    }
    while (buf.length >= 4) {
      final len = ByteData.sublistView(buf).getUint32(0);
      if (len > (limit?.max ?? maxFrame)) throw const FormatException('frame too large');
      if (buf.length < 4 + len) break;
      yield Uint8List.fromList(buf.sublist(4, 4 + len));
      buf = Uint8List.fromList(buf.sublist(4 + len));
    }
  }
}
