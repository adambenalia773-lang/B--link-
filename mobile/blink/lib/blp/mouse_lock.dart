import 'dart:async';
import 'dart:math';

/// Puts the cursor back after every movement, so the mouse never hits an edge.
class MouseLock {
  MouseLock(this.read, this.write, this.onDelta);
  final Point<int> Function() read;
  final void Function(Point<int>) write;
  final void Function(int dx, int dy) onDelta;
  Point<int>? _home;
  Timer? _timer;

  void start() {
    _home = read();
    _timer = Timer.periodic(const Duration(milliseconds: 8), (_) => poll());
  }

  void poll() {
    final h = _home;
    if (h == null) return;
    final p = read();
    if (p == h) return;
    write(h);
    onDelta(p.x - h.x, p.y - h.y);
  }

  void stop() {
    _timer?.cancel();
    _home = null;
  }
}
