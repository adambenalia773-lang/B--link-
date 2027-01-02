enum QualityMode { auto, low, mid, high }

/// Target encoder settings per quality mode. These are STARTING values,
/// to be tuned with real measurements from the video milestone.
class QualityProfile {
  final int maxSide; // longest screen side in pixels (aspect ratio is kept)
  final int fps;
  final int kbps;
  const QualityProfile(this.maxSide, this.fps, this.kbps);
}

const Map<QualityMode, QualityProfile> qualityProfiles = {
  QualityMode.low: QualityProfile(960, 24, 1500),
  QualityMode.mid: QualityProfile(1280, 30, 4000),
  QualityMode.high: QualityProfile(2400, 60, 14000),
};

/// A desktop (small text, wide picture) needs much more than a phone screen.
const Map<QualityMode, QualityProfile> desktopProfiles = {
  QualityMode.low: QualityProfile(1280, 30, 5000),
  QualityMode.mid: QualityProfile(1600, 30, 9000),
  QualityMode.high: QualityProfile(1920, 60, 16000),
};

QualityProfile profileFor(QualityMode m, {bool desktop = false}) =>
    (desktop ? desktopProfiles : qualityProfiles)[m == QualityMode.auto ? QualityMode.mid : m]!;

/// Steps quality down fast and up slowly (hysteresis, no flapping).
/// Input is control-channel RTT for now; the video milestone adds send-queue backlog.
class AutoQuality {
  static const double badMs = 80;
  static const double goodMs = 25;
  static const int badSamples = 3;
  static const int goodSamples = 10;
  static const _order = [QualityMode.low, QualityMode.mid, QualityMode.high];

  QualityMode current = QualityMode.mid;
  int _bad = 0;
  int _good = 0;

  void stepDown() {
    final i = _order.indexOf(current);
    current = _order[i > 0 ? i - 1 : 0];
    _bad = 0;
    _good = 0;
  }

  QualityMode update(Duration rtt) {
    final ms = rtt.inMicroseconds / 1000.0;
    if (ms > badMs) {
      _bad++;
      _good = 0;
    } else if (ms < goodMs) {
      _good++;
      _bad = 0;
    } else {
      _bad = 0;
      _good = 0;
    }
    final i = _order.indexOf(current);
    if (_bad >= badSamples) {
      current = _order[i > 0 ? i - 1 : 0];
      _bad = 0;
    }
    if (_good >= goodSamples) {
      current = _order[i < _order.length - 1 ? i + 1 : i];
      _good = 0;
    }
    return current;
  }
}

/// Combines RTT trend with dropped-frame reports from the video sender.
/// Two drops within 2 s step quality down at once; stepping up is vetoed
/// while any drop happened in the last 10 s.
class StreamAdapter {
  StreamAdapter({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  final AutoQuality _rtt = AutoQuality();
  final List<DateTime> _drops = [];

  QualityMode get current => _rtt.current;

  QualityMode onRtt(Duration d) {
    final before = _rtt.current;
    final after = _rtt.update(d);
    if (after.index > before.index && _dropsWithin(const Duration(seconds: 10)) > 0) {
      _rtt.current = before;
    }
    return _rtt.current;
  }

  QualityMode onDrop() {
    _drops.add(_now());
    if (_dropsWithin(const Duration(seconds: 2)) >= 2) {
      _rtt.stepDown();
      _drops.clear();
      _drops.add(_now()); // keeps the "recent drop" veto on stepping up
    }
    return _rtt.current;
  }

  int _dropsWithin(Duration w) {
    final t = _now();
    _drops.removeWhere((d) => t.difference(d) > const Duration(seconds: 10));
    return _drops.where((d) => t.difference(d) <= w).length;
  }
}
