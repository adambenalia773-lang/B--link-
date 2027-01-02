import 'dart:math';
import 'dart:typed_data';

// ------------------------------------------------------------------ link (ping series)

class PingReport {
  final int sent;
  final int lost;
  final double minMs;
  final double avgMs;
  final double p95Ms;
  final double maxMs;
  final double jitterMs;
  const PingReport(this.sent, this.lost, this.minMs, this.avgMs, this.p95Ms, this.maxMs, this.jitterMs);
  double get lossPct => sent == 0 ? 0 : lost * 100.0 / sent;
}

/// [samples] in send order; null = no answer in time (lost).
/// Jitter = mean absolute difference between consecutive answered pings.
PingReport summarizeRtts(List<Duration?> samples) {
  final seq = <double>[for (final s in samples) if (s != null) s.inMicroseconds / 1000.0];
  final sent = samples.length;
  final lost = sent - seq.length;
  if (seq.isEmpty) return PingReport(sent, lost, 0, 0, 0, 0, 0);
  final sorted = [...seq]..sort();
  final avg = seq.reduce((a, b) => a + b) / seq.length;
  final p95 = sorted[min(sorted.length - 1, (sorted.length * 0.95).ceil() - 1)];
  var j = 0.0;
  for (var i = 1; i < seq.length; i++) {
    j += (seq[i] - seq[i - 1]).abs();
  }
  final jitter = seq.length > 1 ? j / (seq.length - 1) : 0.0;
  return PingReport(sent, lost, sorted.first, avg, p95, sorted.last, jitter);
}

// ------------------------------------------------------------------ link (throughput)

class ThroughputReport {
  final int bytes;
  final int elapsedUs;
  const ThroughputReport(this.bytes, this.elapsedUs);

  /// bits per microsecond == megabits per second.
  double get mbps => elapsedUs <= 0 ? 0 : bytes * 8 / elapsedUs;

  Uint8List encode() {
    final b = Uint8List(12);
    final bd = ByteData.sublistView(b);
    bd.setUint32(0, bytes);
    bd.setUint64(4, elapsedUs);
    return b;
  }

  static ThroughputReport? decode(Uint8List b) {
    if (b.length < 12) return null;
    final bd = ByteData.sublistView(b);
    return ThroughputReport(bd.getUint32(0), bd.getUint64(4));
  }
}

enum Support { ok, marginal, no }

/// Can a link of [mbps] carry a stream of [kbps]? Headroom is needed because
/// real throughput fluctuates: >= 2x is comfortable, >= 1.25x is marginal.
Support supportFor(double mbps, int kbps) {
  final need = kbps / 1000.0;
  if (mbps >= need * 2) return Support.ok;
  if (mbps >= need * 1.25) return Support.marginal;
  return Support.no;
}

// ------------------------------------------------------------------ picture

class StreamSnapshot {
  final double fps;
  final double kbps;
  final int keyFrames;
  final int rejected;
  final int discarded;
  final double feedMs;
  const StreamSnapshot(this.fps, this.kbps, this.keyFrames, this.rejected, this.discarded, this.feedMs);
}

/// Viewer side counters, read once per second.
class StreamStatsCounter {
  int _frames = 0;
  int _bytes = 0;
  int keyFrames = 0;
  int rejected = 0;
  int discarded = 0;
  double feedMs = 0;
  DateTime? _last;

  void onFrame(int bytes, bool key) {
    _frames++;
    _bytes += bytes;
    if (key) keyFrames++;
  }

  void onRejected() => rejected++;
  void onDiscarded() => discarded++;

  void onFeed(Duration d) {
    final ms = d.inMicroseconds / 1000.0;
    feedMs = feedMs == 0 ? ms : feedMs * 0.9 + ms * 0.1;
  }

  StreamSnapshot take(DateTime now) {
    final last = _last;
    _last = now;
    final secs = last == null ? 1.0 : max(0.001, now.difference(last).inMicroseconds / 1e6);
    final s = StreamSnapshot(_frames / secs, _bytes * 8 / 1000 / secs, keyFrames, rejected, discarded, feedMs);
    _frames = 0;
    _bytes = 0;
    return s;
  }
}

class SenderSnapshot {
  final double fps;
  final double kbps;
  final int dropped;
  final double flushMs;
  const SenderSnapshot(this.fps, this.kbps, this.dropped, this.flushMs);
}

/// Percent difference between the encoded picture's aspect ratio and the real screen's.
double aspectErrorPercent(int screenW, int screenH, int encW, int encH) {
  if (screenW == 0 || screenH == 0 || encW == 0 || encH == 0) return 0;
  return ((encW / encH) / (screenW / screenH) - 1).abs() * 100;
}

// ------------------------------------------------------------------ control accuracy

/// A pointer event recorded on the shared phone, in PHYSICAL pixels.
class PtrEv {
  final int kind; // 0 down, 1 move, 2 up
  final double x;
  final double y;
  final int tMs;
  const PtrEv(this.kind, this.x, this.y, this.tMs);
}

/// Where the viewer taps (fractions of the screen), in this order.
const List<(double, double)> calGrid = [
  (0.08, 0.08), (0.5, 0.08), (0.92, 0.08),
  (0.08, 0.5), (0.5, 0.5), (0.92, 0.5),
  (0.08, 0.92), (0.5, 0.92), (0.92, 0.92),
];
const (double, double) calDragStart = (0.2, 0.7);
const (double, double) calDragEnd = (0.8, 0.7);

class CalReport {
  final int tapsExpected;
  final int taps; // taps that landed near their target
  final double meanPx;
  final double maxPx;
  final double biasX; // average (actual - expected); systematic shift
  final double biasY;
  final double widthPx;
  final double heightPx;
  final bool dragSeen;
  final double dragStartPx;
  final double dragEndPx;
  final double dragOffLinePx;
  final int dragMoves;

  const CalReport({
    required this.tapsExpected,
    required this.taps,
    required this.meanPx,
    required this.maxPx,
    required this.biasX,
    required this.biasY,
    required this.widthPx,
    required this.heightPx,
    required this.dragSeen,
    required this.dragStartPx,
    required this.dragEndPx,
    required this.dragOffLinePx,
    required this.dragMoves,
  });

  double get meanPct => widthPx == 0 ? 0 : meanPx * 100 / widthPx;
  double get maxPct => widthPx == 0 ? 0 : maxPx * 100 / widthPx;

  Map<String, Object> toJson() => {
        'te': tapsExpected, 'tk': taps, 'mean': meanPx, 'max': maxPx, 'bx': biasX, 'by': biasY,
        'w': widthPx, 'h': heightPx, 'ds': dragSeen, 'dsp': dragStartPx, 'dep': dragEndPx,
        'dol': dragOffLinePx, 'dm': dragMoves,
      };

  static CalReport? fromJson(Map<String, dynamic> j) {
    try {
      double d(String k) => (j[k] as num).toDouble();
      return CalReport(
        tapsExpected: (j['te'] as num).toInt(), taps: (j['tk'] as num).toInt(),
        meanPx: d('mean'), maxPx: d('max'), biasX: d('bx'), biasY: d('by'),
        widthPx: d('w'), heightPx: d('h'), dragSeen: j['ds'] as bool,
        dragStartPx: d('dsp'), dragEndPx: d('dep'), dragOffLinePx: d('dol'), dragMoves: (j['dm'] as num).toInt(),
      );
    } catch (_) {
      return null;
    }
  }
}

double _dist(double ax, double ay, double bx, double by) => sqrt((ax - bx) * (ax - bx) + (ay - by) * (ay - by));

/// Compares what the shared phone actually received with what the viewer
/// asked for. Each "down" is matched to the nearest unused target, so one
/// lost tap cannot shift every later comparison. Expected position of a
/// fraction f is f * (size - 1), the same mapping the injector uses.
CalReport evaluateControl(List<PtrEv> ev, double w, double h) {
  final targets = <(double, double)>[...calGrid, calDragStart];
  final used = List<bool>.filled(targets.length, false);
  final near = 0.15 * max(w, h);
  final errs = <double>[];
  var bx = 0.0, by = 0.0;
  int? dragDownIdx;

  for (var i = 0; i < ev.length; i++) {
    final e = ev[i];
    if (e.kind != 0) continue;
    var best = -1;
    var bestD = double.infinity;
    for (var k = 0; k < targets.length; k++) {
      if (used[k]) continue;
      final d = _dist(e.x, e.y, targets[k].$1 * (w - 1), targets[k].$2 * (h - 1));
      if (d < bestD) {
        bestD = d;
        best = k;
      }
    }
    if (best < 0 || bestD > near) continue; // stray touch
    used[best] = true;
    if (best == targets.length - 1) {
      dragDownIdx = i;
    } else {
      errs.add(bestD);
      bx += e.x - targets[best].$1 * (w - 1);
      by += e.y - targets[best].$2 * (h - 1);
    }
  }

  var dragStartErr = 0.0, dragEndErr = 0.0, off = 0.0;
  var moves = 0;
  var dragSeen = false;
  final di = dragDownIdx;
  if (di != null) {
    dragSeen = true;
    final lineY = calDragStart.$2 * (h - 1);
    dragStartErr = _dist(ev[di].x, ev[di].y, calDragStart.$1 * (w - 1), lineY);
    PtrEv? last;
    for (var i = di + 1; i < ev.length; i++) {
      final e = ev[i];
      if (e.kind == 0) break;
      last = e;
      if (e.kind == 1) {
        moves++;
        off = max(off, (e.y - lineY).abs());
      }
      if (e.kind == 2) break;
    }
    if (last != null) dragEndErr = _dist(last.x, last.y, calDragEnd.$1 * (w - 1), calDragEnd.$2 * (h - 1));
  }

  final n = errs.length;
  return CalReport(
    tapsExpected: calGrid.length,
    taps: n,
    meanPx: n == 0 ? 0 : errs.reduce((a, b) => a + b) / n,
    maxPx: n == 0 ? 0 : errs.reduce(max),
    biasX: n == 0 ? 0 : bx / n,
    biasY: n == 0 ? 0 : by / n,
    widthPx: w,
    heightPx: h,
    dragSeen: dragSeen,
    dragStartPx: dragStartErr,
    dragEndPx: dragEndErr,
    dragOffLinePx: off,
    dragMoves: moves,
  );
}
