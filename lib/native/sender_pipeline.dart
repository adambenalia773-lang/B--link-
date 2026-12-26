import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show ValueNotifier;
import '../blp/controller.dart';
import '../blp/input.dart';
import '../blp/media.dart';
import '../blp/quality.dart';
import '../blp/session.dart';
import '../blp/stats.dart';
import 'bridge.dart';

/// Sender side. The native capture lives as long as the screen share; the
/// network side ([bind]) is re-attached to every new controller, so a
/// reconnect just resumes the same capture with a fresh key frame.
class SenderPipeline {
  SenderPipeline(this.native);

  final NativeBridge native;
  SessionController? _ctl;
  VideoSender? _vs;
  StreamSubscription<EncodedFrame>? _v;
  StreamSubscription<AudioFrame>? _a;
  StreamSubscription<Map<dynamic, dynamic>>? _e;
  VoidCallback0? _qListener;
  VoidCallback0? _aListener;

  int _w = 0;
  int _h = 0;
  int screenW = 0;
  int screenH = 0;
  int get encW => _w;
  int get encH => _h;

  /// Updated once per second while a link is bound.
  final ValueNotifier<SenderSnapshot?> stats = ValueNotifier(null);
  Timer? _statsTimer;
  int _lastSent = 0;
  int _lastBytes = 0;
  Uint8List _audioCfg = Uint8List(0);
  int _aseq = 0;
  bool _audioBusy = false;
  bool capturing = false;
  QualityMode? _appliedMode;
  final PressedTracker _pressed = PressedTracker();
  DateTime _lastKey = DateTime.fromMillisecondsSinceEpoch(0);

  void Function()? onStopped;
  void Function(String)? onError;

  Future<bool> startCapture(QualityMode mode) async {
    final p = profileFor(mode);
    _listenNative();
    _appliedMode = mode == QualityMode.auto ? QualityMode.mid : mode;
    capturing = await native.startCapture(maxSide: p.maxSide, fps: p.fps, kbps: p.kbps, audio: true);
    if (!capturing) _unlistenNative();
    return capturing;
  }

  Future<void> stopCapture() async {
    capturing = false;
    unbind();
    _unlistenNative();
    await native.stopCapture();
  }

  void _listenNative() {
    _v ??= native.videoFrames.listen(_onFrame);
    _a ??= native.audioFrames.listen(_onAudio);
    _e ??= native.events.listen(_onEvent);
  }

  void _unlistenNative() {
    _v?.cancel();
    _a?.cancel();
    _e?.cancel();
    _v = _a = _e = null;
  }

  /// Attach to a (new) authenticated link.
  void bind(SessionController ctl) {
    unbind();
    _ctl = ctl;
    final vs = VideoSender(ctl);
    _vs = vs;
    vs.onCongestion = () {
      ctl.reportDrop();
      _askKey(force: true);
    };
    ctl.onKeyRequest = () => _askKey(force: true);
    ctl.onInput = (b) {
      final events = decodeInput(b);
      _pressed.observe(events);
      native.injectInput(events);
    };
    _qListener = () => _applyQuality(ctl);
    _aListener = () {
      native.setAudio(ctl.allowed.value.contains(PermKind.audio));
      if (!ctl.allowed.value.contains(PermKind.control)) _releaseInput();
    };
    ctl.effective.addListener(_qListener!);
    ctl.allowed.addListener(_aListener!);
    _sendInfo();
    _askKey(force: true);
    _lastSent = 0;
    _lastBytes = 0;
    _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final v = _vs;
      if (v == null) return;
      stats.value = SenderSnapshot(
        (v.sent - _lastSent).toDouble(),
        (v.bytesSent - _lastBytes) * 8 / 1000,
        v.dropped,
        v.flushMsAvg,
      );
      _lastSent = v.sent;
      _lastBytes = v.bytesSent;
    });
  }

  void unbind() {
    _statsTimer?.cancel();
    _statsTimer = null;
    _releaseInput();
    final c = _ctl;
    if (c != null) {
      if (_qListener != null) c.effective.removeListener(_qListener!);
      if (_aListener != null) c.allowed.removeListener(_aListener!);
      c.onKeyRequest = null;
      c.onInput = null;
      if (capturing) native.setAudio(false);
    }
    _ctl = null;
    _vs = null;
  }

  void _releaseInput() {
    final ups = _pressed.releaseAll();
    if (ups.isNotEmpty) native.injectInput(ups);
  }

  void _askKey({bool force = false}) {
    final now = DateTime.now();
    if (!force && now.difference(_lastKey) < const Duration(milliseconds: 300)) return;
    if (now.difference(_lastKey) < const Duration(milliseconds: 100)) return;
    _lastKey = now;
    native.requestKeyFrame();
  }

  Future<void> _onFrame(EncodedFrame f) async {
    final vs = _vs;
    if (vs == null) return;
    final ok = await vs.offer(f.data, key: f.key, ptsUs: f.ptsUs);
    if (!ok && vs.wantsKeyFrame) _askKey();
  }

  void _onAudio(AudioFrame f) {
    final c = _ctl;
    if (c == null || _audioBusy || !c.allowed.value.contains(PermKind.audio)) return;
    _audioBusy = true; // never queue audio behind a slow link
    final pkt = AudioPacket(_aseq++ & 0xFFFFFFFF, f.ptsUs, f.data).encode();
    c.sendFlushed(msgAudio, pkt).then((_) => _audioBusy = false, onError: (_) => _audioBusy = false);
  }

  void _onEvent(Map<dynamic, dynamic> e) {
    switch (e['type']) {
      case 'format':
        _w = e['w'] as int;
        _h = e['h'] as int;
        screenW = (e['sw'] as int?) ?? 0;
        screenH = (e['sh'] as int?) ?? 0;
        _sendInfo();
        _askKey(force: true);
      case 'audioConfig':
        _audioCfg = Uint8List.fromList((e['csd'] as List).cast<int>());
        _sendInfo();
      case 'stopped':
        capturing = false;
        onStopped?.call();
      case 'error' || 'info':
        onError?.call('${e['msg']}'); // shown in Diagnostics
    }
  }

  void _sendInfo() {
    final c = _ctl;
    if (c == null || _w == 0) return;
    final info = StreamInfo(_w, _h, 48000, 2, _audioCfg);
    c.sendFlushed(msgStreamInfo, info.encode()).then((_) {}, onError: (_) {});
  }

  void _applyQuality(SessionController ctl) {
    final m = ctl.effective.value;
    if (m == _appliedMode || !capturing) return;
    _appliedMode = m;
    final p = profileFor(m);
    native.reconfigure(p.maxSide, p.fps, p.kbps);
  }
}

typedef VoidCallback0 = void Function();
