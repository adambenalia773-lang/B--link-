import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'dart:ui' show Offset, Size;
import '../blp/controller.dart';
import '../blp/input.dart';
import '../blp/media.dart';
import '../blp/session.dart';
import '../blp/stats.dart';
import 'bridge.dart';

/// Viewer side: feeds video/audio to the native decoders, and turns pointer
/// input on the picture into control events (only while control is granted).
class ViewerPipeline {
  ViewerPipeline(this.native, this.ctl) {
    _receiver = VideoReceiver(requestKey: () => ctl.requestKeyFrame());
  }

  final NativeBridge native;
  final SessionController ctl;
  late final VideoReceiver _receiver;

  /// Size of the shared screen once the stream is configured.
  final ValueNotifier<(int, int)?> size = ValueNotifier(null);

  /// Updated once per second while streaming.
  final ValueNotifier<StreamSnapshot?> stats = ValueNotifier(null);
  final StreamStatsCounter _stats = StreamStatsCounter();
  Timer? _statsTimer;

  bool _ready = false;
  int _feeding = 0;
  int _audioCfgHash = 0;
  Timer? _timer;
  final MoveCoalescer _co = MoveCoalescer();
  Offset? _lastPos;
  int _downBtn = 0;

  void attach() {
    ctl.onVideo = _onVideo;
    ctl.onAudio = _onAudio;
    ctl.onStreamInfo = _onInfo;
    _timer = Timer.periodic(const Duration(milliseconds: 8), (_) => _flush());
    _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) => stats.value = _stats.take(DateTime.now()));
  }

  void detach() {
    ctl.onVideo = null;
    ctl.onAudio = null;
    ctl.onStreamInfo = null;
    _timer?.cancel();
    _timer = null;
    _statsTimer?.cancel();
    _statsTimer = null;
  }

  Future<void> _onInfo(Uint8List b) async {
    final info = StreamInfo.decode(b);
    if (info == null) return;
    final cur = size.value;
    if (cur == null || cur.$1 != info.width || cur.$2 != info.height) {
      _ready = false;
      await native.configureVideo(info.width, info.height);
      _receiver.reset();
      _ready = true;
      size.value = (info.width, info.height);
    }
    if (info.audioConfig.isNotEmpty) {
      final h = Object.hashAll(info.audioConfig);
      if (h != _audioCfgHash) {
        _audioCfgHash = h;
        await native.configureAudio(info.sampleRate, info.channels, info.audioConfig);
      }
    }
  }

  Future<void> _onVideo(Uint8List b) async {
    if (!_ready) return;
    final pkt = VideoPacket.decode(b);
    if (pkt == null) return;
    _stats.onFrame(b.length, pkt.key);
    final ok = _receiver.accept(pkt);
    if (ok == null) {
      _stats.onDiscarded();
      return;
    }
    if (_feeding >= 3) {
      _stats.onRejected();
      _receiver.decoderRejected(); // native is behind: resync
      return;
    }
    _feeding++;
    final sw = Stopwatch()..start();
    try {
      final accepted = await native.feedVideo(ok.data, ok.ptsUs);
      _stats.onFeed(sw.elapsed);
      if (accepted) {
        _receiver.decoded();
      } else {
        _stats.onRejected();
        _receiver.decoderRejected();
      }
    } catch (_) {
      _receiver.decoderRejected();
    } finally {
      _feeding--;
    }
  }

  void _onAudio(Uint8List b) {
    final p = AudioPacket.decode(b);
    if (p != null) native.feedAudio(p.data);
  }

  // ---- control ----

  bool get canControl => ctl.granted.value.contains(PermKind.control);

  /// [button]: 0 left / touch, 1 right, 2 middle (only meaningful for kind == down;
  /// up reuses the button that went down). On a phone, right click = Back.
  void pointer(InputKind kind, Offset local, Size view, {int button = 0}) {
    if (!canControl) return;
    final sz = size.value;
    if (sz == null) return;
    var n = mapToNormalized(
      lx: local.dx, ly: local.dy, viewW: view.width, viewH: view.height,
      contentW: sz.$1.toDouble(), contentH: sz.$2.toDouble(),
    );
    if (n == null) {
      // Finger left the picture: end the gesture at the last point inside it.
      if (kind == InputKind.up && _lastPos != null) {
        n = mapToNormalized(
          lx: _lastPos!.dx, ly: _lastPos!.dy, viewW: view.width, viewH: view.height,
          contentW: sz.$1.toDouble(), contentH: sz.$2.toDouble(),
        );
      }
      if (n == null) return;
    } else {
      _lastPos = local;
    }
    if (kind == InputKind.down) _downBtn = button;
    final b = kind == InputKind.move ? 0 : (kind == InputKind.up ? _downBtn : button);
    _co.add(InputEvent(kind, b, n.x, n.y));
    if (kind != InputKind.move) _flush();
  }

  void scroll(Offset local, double dy, Size view) {
    if (!canControl) return;
    final sz = size.value;
    if (sz == null) return;
    final n = mapToNormalized(
      lx: local.dx, ly: local.dy, viewW: view.width, viewH: view.height,
      contentW: sz.$1.toDouble(), contentH: sz.$2.toDouble(),
    );
    if (n == null) return;
    _co.add(InputEvent(InputKind.scroll, 0, n.x, n.y, dy.round()));
    _flush();
  }

  /// Back / home / recents buttons on the overlay (1, 2, 3).
  void systemKey(int code) {
    if (!canControl) return;
    _co.add(InputEvent(InputKind.key, 0, 0, 0, code));
    _flush();
  }

  /// Game mode: touches produced by the key mapper.
  void inject(List<InputEvent> events) {
    if (!canControl || events.isEmpty) return;
    for (final e in events) {
      _co.add(e);
    }
    // pure mouse movement waits for the 8 ms timer
    if (events.any((e) => e.kind != InputKind.move)) _flush();
  }

  void _flush() {
    final evs = _co.drain();
    if (evs.isEmpty || !canControl) return;
    ctl.sendFlushed(msgInput, encodeInput(evs)).then((_) {}, onError: (_) {});
  }
}
