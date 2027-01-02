import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'crypto.dart';
import 'media.dart';
import 'quality.dart';
import 'stats.dart';
import 'trust.dart';
import 'udp_video.dart';
import 'session.dart';

enum PermKind { control, audio }
enum LinkState { up, down }

/// Owns an authenticated [BlpSession]: heartbeat/RTT, permission requests
/// (each needs the other device's approval), quality preference, liveness.
/// Symmetric: either side may request; the other side's [onRequest] decides.
class SessionController implements MediaOut {
  SessionController(this._s, {Future<bool> Function(PermKind)? onRequest, this.trust})
      : _onRequest = onRequest ?? ((_) async => false);

  final BlpSession _s;
  final Future<bool> Function(PermKind) _onRequest;

  /// Device identity and remembered peers; null = always ask (tests).
  final TrustStore? trust;

  // ---- verification: nothing sensitive flows until BOTH sides confirmed.
  final ValueNotifier<bool> localOk = ValueNotifier(false);
  final ValueNotifier<bool> peerOk = ValueNotifier(false);
  final ValueNotifier<bool> verified = ValueNotifier(false);
  final ValueNotifier<bool> trustedPeer = ValueNotifier(false);
  final ValueNotifier<String?> peerName = ValueNotifier(null);
  String? _peerId;
  bool _remember = false;
  bool _peerRemember = false;
  bool _tokenDone = false;

  final ValueNotifier<LinkState> link = ValueNotifier(LinkState.up);
  final ValueNotifier<Duration?> rtt = ValueNotifier(null);
  /// Permissions the peer approved for me.
  final ValueNotifier<Set<PermKind>> granted = ValueNotifier({});
  /// Permissions I approved for the peer.
  final ValueNotifier<Set<PermKind>> allowed = ValueNotifier({});
  /// Quality chosen by the viewer (may be auto).
  final ValueNotifier<QualityMode> quality = ValueNotifier(QualityMode.auto);
  /// What the encoder should actually use right now (never auto).
  final ValueNotifier<QualityMode> effective = ValueNotifier(QualityMode.mid);

  final StreamAdapter _adapter = StreamAdapter();

  /// Media hooks. Video/key-request/input callbacks are set by whoever owns
  /// the decoder / encoder / input injector. Audio and input are only
  /// delivered while the matching permission is in effect.
  void Function(Uint8List)? onVideo;
  void Function(Uint8List)? onAudio;
  void Function()? onKeyRequest;
  void Function(Uint8List)? onInput;
  void Function(Uint8List)? onStreamInfo;

  // ---- self-test state ----
  /// Last throughput test received from the peer (measured on this side).
  final ValueNotifier<ThroughputReport?> incomingTest = ValueNotifier(null);
  /// Last control-accuracy report (JSON) sent by the shared phone.
  final ValueNotifier<String?> calReport = ValueNotifier(null);
  void Function()? onCalReady;
  void Function()? onCalEnd;
  int _testBytes = 0;
  Stopwatch? _testWatch;
  Completer<ThroughputReport>? _testDone;
  final Completer<void> _done = Completer<void>();
  final Map<int, Completer<bool>> _pendingReq = {};
  final Map<int, (Stopwatch, Completer<Duration>)> _pendingPing = {};
  int _reqId = 0;
  int _pingId = 0;
  Timer? _timer;
  DateTime _lastRx = DateTime.now();
  bool _closed = false;
  bool _shutting = false;

  String get sas => _s.sas;

  /// Set before [link] goes down: deliberate endings must not auto-reconnect.
  bool rejected = false;
  bool peerLeft = false;

  /// "The numbers differ": end the link on both sides.
  Future<void> reject() async {
    rejected = true;
    try {
      await _s.send(msgReject);
    } catch (_) {}
    await _shutdown();
  }

  // ---- optional UDP video
  /// True while video travels over UDP (on either side).
  final ValueNotifier<bool> udp = ValueNotifier(false);
  UdpVideoSender? _udpTx;
  UdpVideoReceiver? _udpRx;
  Timer? _udpWatch;
  int _lossSeen = 0;

  /// Viewer: offer a UDP port. If nothing arrives, video simply stays on TCP.
  Future<void> enableUdp() async {
    if (_s.isSender || !verified.value || _udpRx != null || _closed) return;
    try {
      final rx = await UdpVideoReceiver.bind(
        _s.udpKey,
        _s.peerAddress,
        onFrame: (f) {
          if (verified.value) onVideo?.call(f);
        },
        onReady: () {
          udp.value = true;
          _s.send(msgUdpOk).then((_) {}, onError: (_) {});
        },
      );
      _udpRx = rx;
      final port = Uint8List(2)..buffer.asByteData().setUint16(0, rx.port);
      await _s.send(msgUdpOffer, port);
      _udpWatch = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!udp.value) return;
        if (rx.assembler.lost > _lossSeen) {
          _lossSeen = rx.assembler.lost;
          _s.send(msgUdpLoss).then((_) {}, onError: (_) {});
        }
        final last = rx.lastRx;
        // A static screen is still re-sent twice a second, so silence means blocked.
        if (last != null && DateTime.now().difference(last) > const Duration(seconds: 3)) {
          udp.value = false;
          _s.send(msgUdpOff).then((_) {}, onError: (_) {});
          _udpWatch?.cancel();
        }
      });
    } catch (_) {
      // UDP unavailable: stay on TCP
    }
  }

  Future<void> _startUdpSend(int port) async {
    final tx = _udpTx ??= await UdpVideoSender.bind(_s.udpKey);
    tx.host = _s.peerAddress;
    tx.port = port;
    for (var i = 0; i < 5 && !udp.value && !_closed; i++) {
      await tx.probe();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
  Future<void> get done => _done.future;

  static const _beat = Duration(seconds: 1);
  static const _deadAfter = Duration(seconds: 5);

  /// Runs until the link ends. [first] is a message already read during auth.
  Future<void> run({(int, Uint8List)? first}) async {
    _timer = Timer.periodic(_beat, (_) {
      if (DateTime.now().difference(_lastRx) > _deadAfter) {
        _shutdown();
        return;
      }
      pingOnce().then((_) {}, onError: (_) {});
    });
    // Immediate ping: also what lets the peer authenticate us.
    pingOnce().then((_) {}, onError: (_) {});
    final t = trust;
    if (t != null) {
      _s.send(msgIdentity, [...t.deviceId, ...utf8.encode(t.deviceName)]).then((_) {}, onError: (_) {});
    }
    try {
      if (first != null) await _handle(first.$1, first.$2);
      while (!_closed) {
        final m = await _s.receive();
        if (m == null) break;
        _lastRx = DateTime.now();
        await _handle(m.$1, m.$2);
      }
    } catch (_) {
      // authentication failure or socket error: end the link
    } finally {
      await _shutdown();
    }
  }

  Future<Duration> pingOnce({Duration timeout = const Duration(seconds: 5)}) {
    final id = _pingId++ & 0xFFFFFFFF;
    final c = Completer<Duration>();
    _pendingPing[id] = (Stopwatch()..start(), c);
    final data = Uint8List(4)..buffer.asByteData().setUint32(0, id);
    _s.send(msgPing, data).then((_) {}, onError: (_) {});
    return c.future.timeout(timeout, onTimeout: () {
      _pendingPing.remove(id);
      throw BlpException('ping timeout');
    });
  }

  /// [count] pings, one every [interval]; a ping unanswered for 500 ms counts as lost.
  Future<PingReport> pingSeries({int count = 100, Duration interval = const Duration(milliseconds: 20)}) async {
    final samples = <Duration?>[];
    for (var i = 0; i < count && !_closed; i++) {
      try {
        samples.add(await pingOnce(timeout: const Duration(milliseconds: 500)));
      } catch (_) {
        samples.add(null);
      }
      await Future<void>.delayed(interval);
    }
    return summarizeRtts(samples);
  }

  /// Pushes [totalBytes] of encrypted filler to the peer as fast as the link
  /// allows. The PEER measures the time (first chunk to end marker), so the
  /// result is the real delivered rate in this direction.
  Future<ThroughputReport> throughputTest({int totalBytes = 4 * 1024 * 1024}) async {
    final done = Completer<ThroughputReport>();
    _testDone = done;
    final chunk = Uint8List(32 * 1024);
    final sw = Stopwatch()..start();
    var sent = 0;
    while (sent < totalBytes && !_closed) {
      await sendFlushed(msgTestData, chunk);
      sent += chunk.length;
    }
    final end = Uint8List(4)..buffer.asByteData().setUint32(0, sent);
    await sendFlushed(msgTestEnd, end);
    return done.future.timeout(const Duration(seconds: 20),
        onTimeout: () => ThroughputReport(sent, sw.elapsedMicroseconds)); // sender-side fallback
  }

  /// Ask the peer to run [throughputTest] towards us (we measure on arrival).
  Future<void> askPeerToTest() async {
    try {
      await _s.send(msgTestAsk);
    } catch (_) {}
  }

  Future<void> sendCal(int type, [List<int> data = const []]) async {
    try {
      await _s.send(type, data);
    } catch (_) {}
  }

  /// The user says the numbers on both screens match.
  Future<void> confirmSas({bool remember = false}) async {
    if (localOk.value || _closed) return;
    _remember = remember;
    localOk.value = true;
    try {
      await _s.send(msgSasOk, [remember ? 1 : 0]);
    } catch (_) {}
    await _updateVerified();
  }

  Future<void> _updateVerified() async {
    verified.value = localOk.value && peerOk.value;
    final t = trust;
    final id = _peerId;
    // The sender issues a token once both confirmed. It is kept in memory for
    // quick reconnects, and on disk only if BOTH users asked to remember.
    if (!verified.value || !_s.isSender || _tokenDone || t == null || id == null || trustedPeer.value) return;
    _tokenDone = true;
    final r = Random.secure();
    final token = Uint8List.fromList(List.generate(32, (_) => r.nextInt(256)));
    final persist = _remember && _peerRemember;
    await t.remember(id, peerName.value ?? '?', token, persist: persist);
    try {
      await _s.send(msgTrustToken, [persist ? 1 : 0, ...token]);
    } catch (_) {}
  }

  Future<bool> request(PermKind k) async {
    if (!verified.value) return false;
    final id = _reqId++ & 0xFF;
    final c = Completer<bool>();
    _pendingReq[id] = c;
    try {
      await _s.send(msgReq, [id, k.index]);
    } catch (_) {
      _pendingReq.remove(id);
      return false;
    }
    final ok = await c.future.timeout(const Duration(seconds: 35), onTimeout: () => false);
    _pendingReq.remove(id);
    if (ok) granted.value = {...granted.value, k};
    return ok;
  }

  /// Ends a permission in either direction (I revoke it, or I give it up).
  Future<void> end(PermKind k) async {
    _dropPerm(k);
    try {
      await _s.send(msgRevoke, [k.index]);
    } catch (_) {}
  }

  Future<void> setQuality(QualityMode m) async {
    quality.value = m;
    _recomputeEffective();
    try {
      await _s.send(msgQuality, [m.index]);
    } catch (_) {}
  }

  @override
  Future<void> sendFlushed(int type, List<int> data) {
    if (_closed) return Future.error(BlpException('link closed'));
    final tx = _udpTx;
    if (type == msgVideo && udp.value && tx != null) {
      return tx.send(data is Uint8List ? data : Uint8List.fromList(data));
    }
    return _s.sendFlushed(type, data);
  }

  /// The video sender dropped a frame because the link was behind.
  void reportDrop() {
    _adapter.onDrop();
    _recomputeEffective();
  }

  Future<void> requestKeyFrame() async {
    try {
      await _s.send(msgKeyReq);
    } catch (_) {}
  }

  Future<void> close() async {
    try {
      await _s.send(msgBye);
    } catch (_) {}
    await _shutdown();
  }

  void _dropPerm(PermKind k) {
    granted.value = {...granted.value}..remove(k);
    allowed.value = {...allowed.value}..remove(k);
  }

  void _recomputeEffective() {
    effective.value = quality.value == QualityMode.auto ? _adapter.current : quality.value;
  }

  void Function(Uint8List)? onFile;
  Future<void> sendFile(Uint8List d) => _s.sendFlushed(msgFile, d);

  Future<void> _handle(int type, Uint8List d) async {
    switch (type) {
      case msgFile:
        if (verified.value) onFile?.call(d);
      case msgPing:
        await _s.send(msgPong, d);
      case msgPong:
        if (d.length != 4) return;
        final id = ByteData.sublistView(d).getUint32(0);
        final p = _pendingPing.remove(id);
        if (p == null) return;
        final elapsed = p.$1.elapsed;
        rtt.value = elapsed;
        _adapter.onRtt(elapsed);
        _recomputeEffective();
        if (!p.$2.isCompleted) p.$2.complete(elapsed);
      case msgReq:
        if (d.length < 2 || d[1] >= PermKind.values.length) return;
        unawaited(_answer(d[0], PermKind.values[d[1]]));
      case msgResp:
        if (d.length < 2) return;
        final c = _pendingReq[d[0]];
        if (c != null && !c.isCompleted) c.complete(d[1] == 1);
      case msgRevoke:
        if (d.isEmpty || d[0] >= PermKind.values.length) return;
        _dropPerm(PermKind.values[d[0]]);
      case msgQuality:
        if (d.isEmpty || d[0] >= QualityMode.values.length) return;
        quality.value = QualityMode.values[d[0]];
        _recomputeEffective();
      case msgVideo:
        if (verified.value) onVideo?.call(d);
      case msgAudio:
        if (verified.value && granted.value.contains(PermKind.audio)) onAudio?.call(d);
      case msgKeyReq:
        onKeyRequest?.call();
      case msgStreamInfo:
        if (verified.value) onStreamInfo?.call(d);
      case msgUdpOffer:
        if (!_s.isSender || !verified.value || d.length < 2) return;
        unawaited(_startUdpSend(ByteData.sublistView(d).getUint16(0)).then((_) {}, onError: (_) {}));
      case msgUdpOk:
        if (_udpTx != null) udp.value = true;
      case msgUdpOff:
        udp.value = false;
      case msgUdpLoss:
        if (_s.isSender) reportDrop();
      case msgIdentity:
        if (d.length < 16 || _peerId != null) return;
        _peerId = base64Url.encode(d.sublist(0, 16));
        final name = utf8.decode(d.sublist(16), allowMalformed: true);
        peerName.value = name.length > 48 ? name.substring(0, 48) : name;
        final stored = trust?.tokenFor(_peerId!);
        if (stored != null) {
          await _s.send(msgTrustProof, await trustProof(stored, _s.binding, sender: _s.isSender));
        }
      case msgSasOk:
        peerOk.value = true;
        _peerRemember = d.isNotEmpty && d[0] == 1;
        await _updateVerified();
      case msgTrustProof:
        final pid = _peerId;
        final stored = pid == null ? null : trust?.tokenFor(pid);
        if (stored == null) return;
        final expect = await trustProof(stored, _s.binding, sender: !_s.isSender);
        if (bytesEqual(expect, d)) {
          trustedPeer.value = true;
          await confirmSas();
        }
      case msgTrustToken:
        final pid = _peerId;
        // Only the viewer accepts a token, and only after its own user confirmed.
        if (_s.isSender || !verified.value || pid == null || d.length != 33) return;
        await trust?.remember(pid, peerName.value ?? '?', Uint8List.fromList(d.sublist(1)),
            persist: d[0] == 1 && _remember);
      case msgInput:
        if (allowed.value.contains(PermKind.control)) onInput?.call(d);
      case msgTestData:
        if (_testWatch == null) {
          _testWatch = Stopwatch()..start(); // timing starts at the first chunk, which is not counted
          _testBytes = 0;
        } else {
          _testBytes += d.length;
        }
      case msgTestEnd:
        final us = _testWatch?.elapsedMicroseconds ?? 1;
        final rep = ThroughputReport(_testBytes, us);
        _testBytes = 0;
        _testWatch = null;
        incomingTest.value = rep;
        await _s.send(msgTestReport, rep.encode());
      case msgTestReport:
        final r = ThroughputReport.decode(d);
        final t = _testDone;
        if (r != null && t != null && !t.isCompleted) t.complete(r);
      case msgTestAsk:
        unawaited(throughputTest().then((_) {}, onError: (_) {}));
      case msgCalReady:
        onCalReady?.call();
      case msgCalEnd:
        onCalEnd?.call();
      case msgCalReport:
        calReport.value = utf8.decode(d, allowMalformed: true);
      case msgBye:
        peerLeft = true;
        _closed = true;
      case msgReject:
        rejected = true;
        _closed = true;
    }
  }

  Future<void> _answer(int id, PermKind k) async {
    var ok = false;
    try {
      if (verified.value) ok = await _onRequest(k).timeout(const Duration(seconds: 30), onTimeout: () => false);
    } catch (_) {}
    if (_closed) return;
    if (ok) allowed.value = {...allowed.value, k};
    try {
      await _s.send(msgResp, [id, ok ? 1 : 0]);
    } catch (_) {}
  }

  Future<void> _shutdown() async {
    if (_shutting) return;
    _shutting = true;
    _closed = true;
    _timer?.cancel();
    _udpWatch?.cancel();
    _udpTx?.close();
    _udpRx?.close();
    udp.value = false;
    for (final c in _pendingReq.values) {
      if (!c.isCompleted) c.complete(false);
    }
    _pendingReq.clear();
    for (final p in _pendingPing.values) {
      if (!p.$2.isCompleted) p.$2.completeError(BlpException('closed'));
    }
    _pendingPing.clear();
    link.value = LinkState.down;
    granted.value = {};
    allowed.value = {};
    await _s.close();
    if (!_done.isCompleted) _done.complete();
  }
}
