import 'dart:math';
import 'dart:typed_data';

enum InputKind { down, move, up, scroll, key }

/// Coordinates are normalized to 0..65535 of the shared screen, so they stay
/// correct whatever size the viewer draws the picture at.
class InputEvent {
  final InputKind kind;
  final int pointer; // finger / button id
  final int x;
  final int y;
  final int a; // scroll delta (signed) or key code
  const InputEvent(this.kind, this.pointer, this.x, this.y, [this.a = 0]);

  @override
  bool operator ==(Object o) =>
      o is InputEvent && o.kind == kind && o.pointer == pointer && o.x == x && o.y == y && o.a == a;
  @override
  int get hashCode => Object.hash(kind, pointer, x, y, a);
}

const int _evSize = 8;
const int maxBatch = 64;

Uint8List encodeInput(List<InputEvent> events) {
  final n = min(events.length, maxBatch);
  final b = Uint8List(1 + n * _evSize);
  final bd = ByteData.sublistView(b);
  b[0] = n;
  for (var i = 0; i < n; i++) {
    final e = events[i];
    final o = 1 + i * _evSize;
    b[o] = e.kind.index;
    b[o + 1] = e.pointer & 0xFF;
    bd.setUint16(o + 2, e.x.clamp(0, 65535).toInt());
    bd.setUint16(o + 4, e.y.clamp(0, 65535).toInt());
    bd.setInt16(o + 6, e.a.clamp(-32768, 32767).toInt());
  }
  return b;
}

List<InputEvent> decodeInput(Uint8List b) {
  if (b.isEmpty) return const [];
  final n = b[0];
  if (n > maxBatch || b.length < 1 + n * _evSize) return const [];
  final bd = ByteData.sublistView(b);
  final out = <InputEvent>[];
  for (var i = 0; i < n; i++) {
    final o = 1 + i * _evSize;
    if (b[o] >= InputKind.values.length) continue;
    out.add(InputEvent(InputKind.values[b[o]], b[o + 1], bd.getUint16(o + 2), bd.getUint16(o + 4), bd.getInt16(o + 6)));
  }
  return out;
}

/// Touch/mouse moves arrive far faster than the link needs. Keeps only the
/// latest move per pointer; every other event keeps its order and flushes
/// the moves before it, so a tap is never reordered.
class MoveCoalescer {
  final List<InputEvent> _out = [];
  final Map<int, int> _moveIndex = {};

  void add(InputEvent e) {
    if (e.kind == InputKind.move) {
      final i = _moveIndex[e.pointer];
      if (i != null) {
        _out[i] = e;
      } else {
        _moveIndex[e.pointer] = _out.length;
        _out.add(e);
      }
      return;
    }
    _moveIndex.clear();
    _out.add(e);
  }

  List<InputEvent> drain() {
    final r = List<InputEvent>.of(_out);
    _out.clear();
    _moveIndex.clear();
    return r;
  }
}

/// Maps a point in the viewer's widget to the shared screen, accounting for
/// the letterbox bars when the picture is fitted. Null if outside the picture.
({int x, int y})? mapToNormalized({
  required double lx,
  required double ly,
  required double viewW,
  required double viewH,
  required double contentW,
  required double contentH,
}) {
  final scale = min(viewW / contentW, viewH / contentH);
  final w = contentW * scale;
  final h = contentH * scale;
  final ox = (viewW - w) / 2;
  final oy = (viewH - h) / 2;
  final nx = (lx - ox) / w;
  final ny = (ly - oy) / h;
  if (nx < 0 || nx > 1 || ny < 0 || ny > 1) return null;
  return (x: (nx * 65535).round(), y: (ny * 65535).round());
}

/// Remembers which buttons the remote side is holding, so they can be released
/// if the link drops or permission is withdrawn in the middle of a drag.
class PressedTracker {
  final Map<int, InputEvent> _down = {};

  void observe(List<InputEvent> events) {
    for (final e in events) {
      if (e.kind == InputKind.down) {
        _down[e.pointer] = e;
      } else if (e.kind == InputKind.move) {
        // moves carry pointer 0 even while another button is held
        for (final k in _down.keys.where((k) => e.pointer < 10 ? k < 10 : k == e.pointer).toList()) {
          _down[k] = InputEvent(InputKind.down, k, e.x, e.y);
        }
      } else if (e.kind == InputKind.up) {
        _down.remove(e.pointer);
      }
    }
  }

  /// "Up" events for everything still held; forgets them.
  List<InputEvent> releaseAll() {
    final out = [for (final e in _down.values) InputEvent(InputKind.up, e.pointer, e.x, e.y)];
    _down.clear();
    return out;
  }
}
