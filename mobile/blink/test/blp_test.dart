// Logic tests only. Loopback proves protocol logic, NOT wireless behavior.
import 'dart:async';
import 'dart:io' show InternetAddress, ServerSocket, Socket;
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:blink/blp/controller.dart';
import 'package:blink/blp/crypto.dart';
import 'package:blink/blp/discovery.dart';
import 'package:blink/blp/input.dart';
import 'package:blink/blp/media.dart';
import 'package:blink/blp/quality.dart';
import 'package:blink/blp/framing.dart';
import 'package:blink/blp/listener.dart';
import 'package:blink/blp/session.dart';
import 'package:blink/blp/stats.dart';
import 'package:blink/blp/trust.dart';
import 'package:blink/blp/udp_video.dart';
import 'package:blink/connection_info.dart';

Future<BlpListener> startListener(String code) async {
  final kp = await newKeyPair();
  final l = BlpListener(keyPair: kp, code: code, port: 0);
  await l.start();
  expect(l.state.value, ListenerState.listening);
  return l;
}

Future<ConnectionInfo> infoFor(BlpListener l, String code, {bool pinned = true}) async {
  final pk = await publicBytes(l.keyPair);
  return ConnectionInfo('127.0.0.1', l.boundPort, code, pinned ? pk : null);
}


/// Both users press "the numbers match".
Future<void> verifyBoth(SessionController a, SessionController b) async {
  await a.confirmSas();
  await b.confirmSas();
  await waitFor(() => a.verified.value && b.verified.value);
}

Future<void> waitFor(bool Function() cond, {int ms = 3000}) async {
  for (var t = 0; t < ms ~/ 20 && !cond(); t++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(cond(), isTrue, reason: 'condition not reached in time');
}

void controlTests() {
  test('permissions need approval, can be revoked; quality syncs; link drops', () async {
    final kp = await newKeyPair();
    final l = BlpListener(keyPair: kp, code: '123456', port: 0);
    await l.start();
    final session = await BlpSession.connect(await infoFor(l, '123456'));
    // Sender side approves control, denies audio.
    final sender = SessionController(session, onRequest: (k) async => k == PermKind.control);
    unawaited(sender.run());
    await waitFor(() => l.controller.value != null);
    final viewer = l.controller.value!;
    await verifyBoth(sender, viewer);

    expect(await viewer.request(PermKind.control), isTrue);
    expect(await viewer.request(PermKind.audio), isFalse);
    expect(viewer.granted.value, {PermKind.control});
    await waitFor(() => sender.allowed.value.contains(PermKind.control));
    expect(sender.allowed.value.contains(PermKind.audio), isFalse);

    await viewer.setQuality(QualityMode.high);
    await waitFor(() => sender.quality.value == QualityMode.high);
    expect(sender.effective.value, QualityMode.high);

    final rtt = await viewer.pingOnce();
    expect(rtt.inMilliseconds < 1000, isTrue);

    await sender.end(PermKind.control);
    await waitFor(() => viewer.granted.value.isEmpty);

    await viewer.close();
    await waitFor(() => sender.link.value == LinkState.down);
    await l.stop();
  });

  test('AutoQuality: fast down, slow up, no flapping in the middle zone', () {
    final a = AutoQuality();
    const bad = Duration(milliseconds: 120);
    const good = Duration(milliseconds: 5);
    const mid = Duration(milliseconds: 50);
    expect(a.current, QualityMode.mid);
    a.update(bad);
    a.update(bad);
    expect(a.update(bad), QualityMode.low);
    a.update(bad);
    a.update(bad);
    expect(a.update(bad), QualityMode.low); // floor
    for (var i = 0; i < 9; i++) {
      a.update(good);
    }
    expect(a.current, QualityMode.low);
    expect(a.update(good), QualityMode.mid);
    for (var i = 0; i < 50; i++) {
      a.update(mid);
    }
    expect(a.current, QualityMode.mid);
    expect(profileFor(QualityMode.auto).fps, profileFor(QualityMode.mid).fps);
  });
}

class FakeOut implements MediaOut {
  final List<Completer<void>> pending = [];
  int calls = 0;
  @override
  Future<void> sendFlushed(int type, List<int> data) {
    calls++;
    final c = Completer<void>();
    pending.add(c);
    return c.future;
  }
}

void mediaTests() {
  test('video/audio packets roundtrip', () {
    final v = VideoPacket(true, 7, 123456789, Uint8List.fromList([1, 2, 3]));
    final v2 = VideoPacket.decode(v.encode())!;
    expect([v2.key, v2.seq, v2.ptsUs, v2.data.toList()], [true, 7, 123456789, [1, 2, 3]]);
    final a2 = AudioPacket.decode(AudioPacket(9, 55, Uint8List.fromList([4, 5])).encode())!;
    expect([a2.seq, a2.ptsUs, a2.data.toList()], [9, 55, [4, 5]]);
    expect(VideoPacket.decode(Uint8List(3)), isNull);
  });

  test('VideoSender drops while behind and resumes only on a key frame', () async {
    final out = FakeOut();
    final sender = VideoSender(out, maxPending: 0);
    var congestion = 0;
    sender.onCongestion = () => congestion++;
    final d = Uint8List(10);

    expect(await sender.offer(d, key: false, ptsUs: 0), isFalse); // must start with key
    final k1 = sender.offer(d, key: true, ptsUs: 1); // in flight
    expect(await sender.offer(d, key: false, ptsUs: 2), isFalse); // dropped: behind
    expect(congestion, 1);
    expect(sender.wantsKeyFrame, isTrue);
    out.pending[0].complete();
    expect(await k1, isTrue);
    expect(await sender.offer(d, key: false, ptsUs: 3), isFalse); // still waiting for key
    final k2 = sender.offer(d, key: true, ptsUs: 4);
    out.pending[1].complete();
    expect(await k2, isTrue);
    expect(sender.wantsKeyFrame, isFalse);
    final p = sender.offer(d, key: false, ptsUs: 5);
    out.pending[2].complete();
    expect(await p, isTrue);
    expect(sender.sent, 3);
  });

  test('VideoReceiver: gap or backlog => discard until key, ask at most every 500ms', () {
    var now = DateTime(2026);
    var asks = 0;
    final r = VideoReceiver(requestKey: () => asks++, maxBacklog: 2, now: () => now);
    VideoPacket pk(int seq, bool key) => VideoPacket(key, seq, 0, Uint8List(1));

    expect(r.accept(pk(0, false)), isNull); // no key yet
    expect(asks, 1);
    expect(r.accept(pk(1, false)), isNull);
    expect(asks, 1); // rate limited
    now = now.add(const Duration(milliseconds: 600));
    expect(r.accept(pk(2, true)), isNotNull);
    expect(r.accept(pk(3, false)), isNotNull);
    expect(r.accept(pk(4, false)), isNull); // backlog full (2)
    r.decoded();
    r.decoded();
    expect(r.accept(pk(5, false)), isNull); // still waiting for a key
    expect(r.accept(pk(6, true)), isNotNull);
    expect(r.accept(pk(9, false)), isNull); // gap
  });

  test('AudioJitterBuffer: prebuffer, bounded latency, underrun', () {
    final b = AudioJitterBuffer(targetPackets: 2, maxPackets: 5);
    AudioPacket p(int i) => AudioPacket(i, 0, Uint8List(1));
    b.push(p(0));
    expect(b.pop(), isNull); // prebuffering
    b.push(p(1));
    expect(b.pop()!.seq, 0);
    expect(b.pop()!.seq, 1);
    expect(b.pop(), isNull); // underrun
    expect(b.underruns, 1);
    for (var i = 10; i < 17; i++) {
      b.push(p(i));
    }
    expect(b.length, 3); // overflow trimmed to target (2), then one more arrived
    expect(b.dropped, 4);
    expect(b.pop()!.seq, 14);
  });

  test('input codec, coalescer keeps order, letterbox mapping', () {
    final evs = [
      const InputEvent(InputKind.down, 1, 100, 200),
      const InputEvent(InputKind.scroll, 0, 5, 6, -120),
    ];
    expect(decodeInput(encodeInput(evs)), evs);
    expect(decodeInput(Uint8List.fromList([5, 1])), isEmpty); // truncated

    final c = MoveCoalescer();
    c.add(const InputEvent(InputKind.move, 1, 1, 1));
    c.add(const InputEvent(InputKind.move, 1, 2, 2));
    c.add(const InputEvent(InputKind.move, 2, 9, 9));
    c.add(const InputEvent(InputKind.up, 1, 2, 2));
    c.add(const InputEvent(InputKind.move, 1, 3, 3));
    final out = c.drain();
    expect(out.map((e) => '${e.kind.name}${e.pointer}:${e.x}'),
        ['move1:2', 'move2:9', 'up1:2', 'move1:3']);

    // 1000x500 view showing a 1080x2400 portrait screen: bars left and right.
    final mid = mapToNormalized(lx: 500, ly: 250, viewW: 1000, viewH: 500, contentW: 1080, contentH: 2400)!;
    expect((mid.x - 32768).abs() <= 1 && (mid.y - 32768).abs() <= 1, isTrue);
    expect(mapToNormalized(lx: 10, ly: 250, viewW: 1000, viewH: 500, contentW: 1080, contentH: 2400), isNull);
  });

  test('StreamAdapter: drops step down fast and veto stepping up', () {
    var t = DateTime(2026);
    final a = StreamAdapter(now: () => t);
    expect(a.onDrop(), QualityMode.mid); // one drop alone: no change
    t = t.add(const Duration(milliseconds: 500));
    expect(a.onDrop(), QualityMode.low); // second within 2 s
    const good = Duration(milliseconds: 5);
    for (var i = 0; i < 12; i++) {
      a.onRtt(good); // good RTT, but a drop was recent
    }
    expect(a.current, QualityMode.low);
    t = t.add(const Duration(seconds: 11));
    for (var i = 0; i < 10; i++) {
      a.onRtt(good);
    }
    expect(a.current, QualityMode.mid);
  });

  test('over the encrypted link: video flows, input and audio are permission-gated', () async {
    final kp = await newKeyPair();
    final l = BlpListener(keyPair: kp, code: '123456', port: 0);
    await l.start();
    final session = await BlpSession.connect(await infoFor(l, '123456'));
    final sender = SessionController(session, onRequest: (k) async => k == PermKind.control);
    final gotInput = <InputEvent>[];
    var keyReqs = 0;
    sender.onInput = (b) => gotInput.addAll(decodeInput(b));
    sender.onKeyRequest = () => keyReqs++;
    unawaited(sender.run());
    await waitFor(() => l.controller.value != null);
    final viewer = l.controller.value!;
    await verifyBoth(sender, viewer);
    final frames = <VideoPacket>[];
    final audio = <AudioPacket>[];
    viewer.onVideo = (b) => frames.add(VideoPacket.decode(b)!);
    viewer.onAudio = (b) => audio.add(AudioPacket.decode(b)!);

    // Video: sender -> viewer, byte-exact.
    final vs = VideoSender(sender);
    final payload = Uint8List.fromList(List.generate(50000, (i) => i % 251));
    expect(await vs.offer(payload, key: true, ptsUs: 42), isTrue);
    await waitFor(() => frames.isNotEmpty);
    expect(frames.first.data, payload);
    expect(frames.first.key, isTrue);

    // Key frame request: viewer -> sender.
    await viewer.requestKeyFrame();
    await waitFor(() => keyReqs == 1);

    // Input before permission is ignored; after approval it arrives.
    await viewer.sendFlushed(msgInput, encodeInput([const InputEvent(InputKind.down, 0, 1, 2)]));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(gotInput, isEmpty);
    expect(await viewer.request(PermKind.control), isTrue);
    await viewer.sendFlushed(msgInput, encodeInput([const InputEvent(InputKind.down, 0, 1, 2)]));
    await waitFor(() => gotInput.length == 1);

    // Audio is dropped on the viewer unless the viewer holds audio permission.
    await sender.sendFlushed(msgAudio, AudioPacket(0, 0, Uint8List(3)).encode());
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(audio, isEmpty);

    await viewer.close();
    await l.stop();
  });
}

void nativeTests() {
  test('StreamInfo roundtrip and validation', () {
    final info = StreamInfo(1080, 2400, 48000, 2, Uint8List.fromList([0x11, 0x90]));
    final back = StreamInfo.decode(info.encode())!;
    expect([back.width, back.height, back.sampleRate, back.channels, back.audioConfig.toList()],
        [1080, 2400, 48000, 2, [0x11, 0x90]]);
    expect(StreamInfo.decode(Uint8List(5)), isNull);
    expect(StreamInfo.decode(StreamInfo(0, 0, 1, 1, Uint8List(0)).encode()), isNull);
    final trunc = info.encode().sublist(0, 11); // config cut short
    expect(StreamInfo.decode(Uint8List.fromList(trunc)), isNull);
  });

  test('VideoReceiver.reset and decoderRejected force a key frame', () {
    var now = DateTime(2026);
    var asks = 0;
    final r = VideoReceiver(requestKey: () => asks++, now: () => now);
    VideoPacket pk(int seq, bool key) => VideoPacket(key, seq, 0, Uint8List(1));
    expect(r.accept(pk(0, true)), isNotNull);
    r.decoded();
    expect(r.accept(pk(1, false)), isNotNull);
    r.decoded();
    now = now.add(const Duration(seconds: 1));
    r.decoderRejected();
    expect(asks, 1);
    expect(r.accept(pk(2, false)), isNull);
    expect(r.accept(pk(3, true)), isNotNull);
    now = now.add(const Duration(seconds: 1));
    r.reset();
    expect(r.accept(pk(4, false)), isNull);
    expect(r.accept(pk(0, true)), isNotNull); // new stream, new numbering
  });
}

void uiLogicTests() {
  test('validators and loose paste parsing', () {
    expect(ConnectionInfo.validHost('192.168.43.1'), isTrue);
    expect(ConnectionInfo.validHost('192.168.43.256'), isFalse);
    expect(ConnectionInfo.validHost('abc'), isFalse);
    expect(ConnectionInfo.validPort('48620'), isTrue);
    expect(ConnectionInfo.validPort('0'), isFalse);
    expect(ConnectionInfo.validCode('123456'), isTrue);
    expect(ConnectionInfo.validCode('12345'), isFalse);

    final link = ConnectionInfo.parseLoose('blink://10.0.0.5:48620?code=654321')!;
    expect([link.host, link.port, link.code], ['10.0.0.5', '48620', '654321']);
    final plain = ConnectionInfo.parseLoose('connect to 192.168.1.7:48620 please')!;
    expect([plain.host, plain.port, plain.code], ['192.168.1.7', '48620', null]);
    expect(ConnectionInfo.parseLoose('hello world'), isNull);
  });
}

List<PtrEv> scriptedTouches(double w, double h, {double dx = 0, double dy = 0, int skip = -1, bool stray = false}) {
  final ev = <PtrEv>[];
  var t = 0;
  for (var i = 0; i < calGrid.length; i++) {
    if (i == skip) continue;
    final x = calGrid[i].$1 * (w - 1) + dx;
    final y = calGrid[i].$2 * (h - 1) + dy;
    ev..add(PtrEv(0, x, y, t))..add(PtrEv(2, x, y, t + 80));
    t += 580;
  }
  if (stray) ev.add(PtrEv(0, w * 0.5, h * 0.35, t)); // touch far from any target
  final ax = calDragStart.$1 * (w - 1), ay = calDragStart.$2 * (h - 1) + dy;
  final bx = calDragEnd.$1 * (w - 1), by = calDragEnd.$2 * (h - 1) + dy;
  ev.add(PtrEv(0, ax + dx, ay, t));
  for (var i = 1; i <= 12; i++) {
    ev.add(PtrEv(1, ax + (bx - ax) * i / 12 + dx, ay, t + i * 40));
  }
  ev.add(PtrEv(2, bx + dx, by, t + 600));
  return ev;
}

void measureTests() {
  test('summarizeRtts: min/avg/p95/max, loss, jitter', () {
    final r = summarizeRtts([
      const Duration(milliseconds: 10), const Duration(milliseconds: 20),
      const Duration(milliseconds: 30), null, const Duration(milliseconds: 40),
    ]);
    expect([r.sent, r.lost], [5, 1]);
    expect([r.minMs, r.avgMs, r.p95Ms, r.maxMs], [10, 25, 40, 40]);
    expect(r.jitterMs, closeTo(10, 1e-9));
    expect(r.lossPct, closeTo(20, 1e-9));
    expect(summarizeRtts(const [null, null]).avgMs, 0);
  });

  test('supportFor headroom rules and ThroughputReport math', () {
    expect(supportFor(8, 4000), Support.ok);
    expect(supportFor(5, 4000), Support.marginal);
    expect(supportFor(3, 4000), Support.no);
    final t = ThroughputReport(1000000, 1000000); // 1 MB in 1 s = 8 Mbps
    expect(t.mbps, closeTo(8, 1e-9));
    final back = ThroughputReport.decode(t.encode())!;
    expect([back.bytes, back.elapsedUs], [1000000, 1000000]);
  });

  test('aspectErrorPercent and StreamStatsCounter', () {
    expect(aspectErrorPercent(1080, 2400, 1080, 2400), 0);
    expect(aspectErrorPercent(1080, 2400, 572, 1280), closeTo(0.69, 0.01));
    final c = StreamStatsCounter();
    final t0 = DateTime(2026);
    c.take(t0);
    for (var i = 0; i < 30; i++) {
      c.onFrame(1000, i == 0);
    }
    c.onRejected();
    final s = c.take(t0.add(const Duration(seconds: 1)));
    expect([s.fps, s.kbps, s.keyFrames, s.rejected], [30, 240, 1, 1]);
  });

  test('evaluateControl: perfect, offset, lost tap, stray touch', () {
    const w = 1080.0, h = 2400.0;
    final ok = evaluateControl(scriptedTouches(w, h), w, h);
    expect(ok.taps, 9);
    expect(ok.meanPx, lessThan(0.001));
    expect(ok.dragSeen, isTrue);
    expect(ok.dragMoves, 12);
    expect(ok.dragEndPx, lessThan(0.001));

    final off = evaluateControl(scriptedTouches(w, h, dx: 6), w, h);
    expect(off.meanPx, closeTo(6, 0.01));
    expect(off.biasX, closeTo(6, 0.01));
    expect(off.biasY.abs(), lessThan(0.01));

    final lost = evaluateControl(scriptedTouches(w, h, skip: 4), w, h);
    expect(lost.taps, 8); // one tap missing does not shift the others
    expect(lost.meanPx, lessThan(0.001));

    final stray = evaluateControl(scriptedTouches(w, h, stray: true), w, h);
    expect(stray.taps, 9); // a touch far from every target is ignored
    expect(CalReport.fromJson(ok.toJson())!.taps, 9);
  });

  test('over the link: ping series, throughput both directions', () async {
    final kp = await newKeyPair();
    final l = BlpListener(keyPair: kp, code: '123456', port: 0);
    await l.start();
    final session = await BlpSession.connect(await infoFor(l, '123456'));
    final sender = SessionController(session);
    unawaited(sender.run());
    await waitFor(() => l.controller.value != null);
    final viewer = l.controller.value!;
    await verifyBoth(sender, viewer);

    final ping = await sender.pingSeries(count: 10, interval: const Duration(milliseconds: 5));
    expect([ping.sent, ping.lost], [10, 0]);

    // sender -> viewer; the viewer measures. First chunk is not counted: 31 of 32.
    final rep = await sender.throughputTest(totalBytes: 1024 * 1024);
    expect(rep.bytes, 31 * 32 * 1024);
    expect(rep.mbps, greaterThan(0));
    expect(viewer.incomingTest.value, isNotNull);

    // viewer asks; the sender runs the test towards the viewer.
    final before = viewer.incomingTest.value;
    await viewer.askPeerToTest();
    await waitFor(() => !identical(viewer.incomingTest.value, before), ms: 15000);
    await viewer.close();
    await l.stop();
  });
}

void discoveryTests() {
  test('beacon codec and directed broadcast', () {
    final b = decodeBeacon(encodeBeacon('Ahmed | PC', 48620))!;
    expect(b.name, 'Ahmed   PC'); // the separator is neutralised, not trusted
    expect(b.port, 48620);
    expect(decodeBeacon('BLINK1|x|99999'), isNull);
    expect(decodeBeacon('HELLO|x|1000'), isNull);
    expect(decodeBeacon('BLINK1||1000'), isNull);
    expect(decodeBeacon('BLINK1|${'a' * 60}|1000'), isNull);
    expect(directedBroadcast('192.168.43.17'), '192.168.43.255');
    expect(directedBroadcast('not-an-ip'), isNull);
  });

  test('scanner sees an advertiser on this machine (loopback broadcast may be blocked: soft check)', () async {
    final adv = DiscoveryAdvertiser();
    final sc = DiscoveryScanner();
    await sc.start();
    await adv.start('test-device', 48620);
    for (var i = 0; i < 30 && sc.devices.value.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    adv.stop();
    sc.stop();
    // Some CI sandboxes block UDP broadcast; this test only verifies that nothing throws.
  });
}

void trustTests() {
  Future<(BlpListener, SessionController, SessionController)> link(TrustStore a, TrustStore b) async {
    final kp = await newKeyPair();
    final l = BlpListener(keyPair: kp, code: '123456', port: 0, trust: b);
    await l.start();
    final session = await BlpSession.connect(await infoFor(l, '123456'));
    final sender = SessionController(session, trust: a, onRequest: (k) async => true);
    unawaited(sender.run());
    await waitFor(() => l.controller.value != null);
    final viewer = l.controller.value!;
    await waitFor(() => sender.peerName.value != null && viewer.peerName.value != null);
    return (l, sender, viewer);
  }

  test('nothing is granted before both users confirm', () async {
    final (l, sender, viewer) = await link(MemoryTrustStore('phone', 1), MemoryTrustStore('pc', 2));
    expect(await viewer.request(PermKind.control), isFalse);
    await viewer.confirmSas(); // only one side
    expect(await viewer.request(PermKind.control), isFalse);
    await sender.confirmSas();
    await waitFor(() => viewer.verified.value && sender.verified.value);
    expect(await viewer.request(PermKind.control), isTrue);
    await viewer.close();
    await l.stop();
  });

  test('a remembered device is verified automatically; a stranger is not', () async {
    final a = MemoryTrustStore('phone', 1), b = MemoryTrustStore('pc', 2);
    var (l, sender, viewer) = await link(a, b);
    await sender.confirmSas(remember: true);
    await viewer.confirmSas(remember: true);
    await waitFor(() => a.tokens.isNotEmpty && b.tokens.isNotEmpty);
    expect(a.persisted, isNotEmpty);
    expect(b.persisted, isNotEmpty);
    await viewer.close();
    await l.stop();

    (l, sender, viewer) = await link(a, b); // same devices again
    await waitFor(() => sender.verified.value && viewer.verified.value);
    expect(viewer.trustedPeer.value, isTrue);
    await viewer.close();
    await l.stop();

    // A different device claiming the same id has no token: stays unverified.
    final impostor = MemoryTrustStore('phone', 1);
    impostor.tokens.clear();
    (l, sender, viewer) = await link(impostor, b);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(viewer.verified.value, isFalse);
    expect(viewer.trustedPeer.value, isFalse);
    await viewer.close();
    await l.stop();
  });
}

void udpTests() {
  Uint8List sample(int n) => Uint8List.fromList(List.generate(n, (i) => (i * 7) % 251));

  test('UDP frames rebuild out of order, and FEC repairs one loss per group', () {
    final frame = sample(udpChunk * 10 + 37);
    final packets = packetize(0, frame);
    expect(packets.length, 11 + 2); // 11 data + 2 parity
    Uint8List? out;
    final a = FrameAssembler();
    for (final p in packets.reversed) {
      out ??= a.add(p);
    }
    expect(out, frame);

    final b = FrameAssembler();
    Uint8List? repaired;
    for (var i = 0; i < packets.length; i++) {
      if (i == 3 || i == packets.length - 2) continue; // one data packet in each group
      repaired ??= b.add(packets[i]);
    }
    expect(repaired, frame);
    expect(b.recovered, 2);
  });

  test('two losses in a group abandon the frame; replayed counters are refused', () {
    final a = FrameAssembler();
    final first = packetize(0, sample(udpChunk * 4));
    for (var i = 2; i < first.length; i++) {
      expect(a.add(first[i]), isNull);
    }
    Uint8List? next;
    for (final p in packetize(1, sample(500))) {
      next ??= a.add(p);
    }
    expect(next, sample(500));
    expect(a.lost, 1);
    final w = ReplayWindow();
    expect(w.accept(5), isTrue);
    expect(w.accept(5), isFalse);
    expect(w.accept(3), isTrue);
    expect(w.accept(10000), isTrue);
    expect(w.accept(4), isFalse);
  });

  test('video switches to UDP after verification (loopback)', () async {
    final kp = await newKeyPair();
    final l = BlpListener(keyPair: kp, code: '123456', port: 0);
    await l.start();
    final session = await BlpSession.connect(await infoFor(l, '123456'));
    final sender = SessionController(session);
    unawaited(sender.run());
    await waitFor(() => l.controller.value != null);
    final viewer = l.controller.value!;
    await verifyBoth(sender, viewer);
    final got = <Uint8List>[];
    viewer.onVideo = got.add;
    await viewer.enableUdp();
    await waitFor(() => sender.udp.value && viewer.udp.value);
    await sender.sendFlushed(msgVideo, sample(20000));
    await waitFor(() => got.isNotEmpty);
    expect(got.first, sample(20000));
    await viewer.close();
    await l.stop();
  });
}

void regressionTests() {
  Future<(BlpListener, SessionController, SessionController)> pair() async {
    final kp = await newKeyPair();
    final l = BlpListener(keyPair: kp, code: '123456', port: 0);
    await l.start();
    final session = await BlpSession.connect(await infoFor(l, '123456'));
    final sender = SessionController(session);
    unawaited(sender.run());
    await waitFor(() => l.controller.value != null);
    final viewer = l.controller.value!;
    await verifyBoth(sender, viewer);
    return (l, sender, viewer);
  }

  test('many flushed sends mixed with plain sends keep the link alive', () async {
    final (l, sender, viewer) = await pair();
    var frames = 0;
    viewer.onVideo = (_) => frames++;
    await Future.wait([
      for (var i = 0; i < 50; i++) sender.sendFlushed(msgVideo, Uint8List(60000)),
      for (var i = 0; i < 20; i++) sender.pingOnce(),
    ]);
    await waitFor(() => frames == 50);
    expect(sender.link.value, LinkState.up);
    await viewer.close();
    await l.stop();
  });

  test('deliberate endings are distinguishable from drops', () async {
    var (l, sender, viewer) = await pair();
    await viewer.reject();
    await waitFor(() => sender.link.value == LinkState.down);
    expect(sender.rejected, isTrue);
    await l.stop();

    (l, sender, viewer) = await pair();
    await l.stop();
    await waitFor(() => sender.link.value == LinkState.down);
    expect(sender.peerLeft, isTrue);
    expect(l.state.value == ListenerState.listening, isFalse);
  });

  test('stray connections do not lock the receiver', () async {
    final l = BlpListener(keyPair: await newKeyPair(), code: '123456', port: 0);
    await l.start();
    for (var i = 0; i < 8; i++) {
      final s = await Socket.connect('127.0.0.1', l.boundPort);
      s.destroy();
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }
    expect(l.failures, 0);
    expect(l.state.value, ListenerState.listening);
    await l.stop();
  });

  test('Arabic digits are accepted', () {
    expect(toAsciiDigits('١٩٢.١٦٨.۴۳.١'), '192.168.43.1');
    expect(ConnectionInfo.parseLoose('١٠.٠.٠.٥:٤٨٦٢٠')!.host, '10.0.0.5');
  });
}

void deeperTests() {
  test('a sender that reveals a different key than it committed to is rejected', () async {
    final kp = await newKeyPair();
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = Completer<Object?>();
    server.listen((s) async {
      try {
        await BlpSession.accept(s, kp, '123456');
        accepted.complete(null);
      } catch (e) {
        accepted.complete(e);
      }
    });
    final sock = await Socket.connect('127.0.0.1', server.port);
    final honest = await publicBytes(await newKeyPair());
    final other = await publicBytes(await newKeyPair());
    sock.add(frame([msgHello, ...await commitment(honest)]));
    await sock.first; // reply
    sock.add(frame([msgReveal, ...other]));
    expect(await accepted.future, isA<BlpException>());
    sock.destroy();
    await server.close();
  });

  test('every connection gets a different verification number', () async {
    final l = BlpListener(keyPair: await newKeyPair(), code: '123456', port: 0);
    await l.start();
    final seen = <String>{};
    for (var i = 0; i < 3; i++) {
      final s = await BlpSession.connect(await infoFor(l, '123456'));
      await s.ping();
      expect(s.sas, l.sas);
      seen.add(s.sas);
      await s.close();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(seen.length, greaterThan(1));
    await l.stop();
  });

  test('held buttons are released when a drag is interrupted', () {
    final t = PressedTracker();
    t.observe(const [InputEvent(InputKind.down, 0, 1, 1), InputEvent(InputKind.move, 0, 9, 9)]);
    expect(t.releaseAll(), const [InputEvent(InputKind.up, 0, 9, 9)]);
    expect(t.releaseAll(), isEmpty);
    t.observe(const [InputEvent(InputKind.down, 1, 2, 2), InputEvent(InputKind.up, 1, 2, 2)]);
    expect(t.releaseAll(), isEmpty);
  });
}

void main() {
  deeperTests();
  regressionTests();
  udpTests();
  trustTests();
  discoveryTests();
  measureTests();
  uiLogicTests();
  nativeTests();
  controlTests();
  mediaTests();
  test('framing survives 1-byte chunks and merged frames', () async {
    final a = frame([1, 2, 3]);
    final b = frame([9, 8]);
    final all = [...a, ...b];
    final single = Stream.fromIterable(all.map((x) => Uint8List.fromList([x])));
    expect((await readFrames(single).toList()).map((f) => f.toList()), [[1, 2, 3], [9, 8]]);
    final merged = Stream.value(Uint8List.fromList(all));
    expect((await readFrames(merged).toList()).length, 2);
  });

  test('seal/open roundtrip, tamper and wrong counter fail', () async {
    final kp1 = await newKeyPair();
    final kp2 = await newKeyPair();
    final p1 = await publicBytes(kp1);
    final p2 = await publicBytes(kp2);
    final k1 = await deriveKeys(mine: kp1, theirPub: p2, senderPub: p1, receiverPub: p2, code: '123456', isSender: true);
    final k2 = await deriveKeys(mine: kp2, theirPub: p1, senderPub: p1, receiverPub: p2, code: '123456', isSender: false);
    expect(k1.sas, k2.sas);
    final msg = Uint8List.fromList([1, 2, 3, 4]);
    final sealed = await seal(k1.sendKey, 0, msg);
    expect(await open(k2.recvKey, 0, sealed), msg);
    await expectLater(open(k2.recvKey, 1, sealed), throwsA(anything));
    final bad = Uint8List.fromList(sealed)..[0] ^= 1;
    await expectLater(open(k2.recvKey, 0, bad), throwsA(anything));
  });

  test('wrong code gives different keys and SAS', () async {
    final kp1 = await newKeyPair();
    final kp2 = await newKeyPair();
    final p1 = await publicBytes(kp1);
    final p2 = await publicBytes(kp2);
    final a = await deriveKeys(mine: kp1, theirPub: p2, senderPub: p1, receiverPub: p2, code: '111111', isSender: true);
    final b = await deriveKeys(mine: kp2, theirPub: p1, senderPub: p1, receiverPub: p2, code: '222222', isSender: false);
    expect(a.sas == b.sas, isFalse);
  });

  test('loopback: encrypted ping works, QR-pinned and manual', () async {
    final l = await startListener('123456');
    for (final pinned in [true, false]) {
      final s = await BlpSession.connect(await infoFor(l, '123456', pinned: pinned));
      await s.ping();
      expect(s.sas, l.sas);
      await s.close();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await l.stop();
  });

  test('wrong pinned key is rejected by the sender', () async {
    final l = await startListener('123456');
    final info = ConnectionInfo('127.0.0.1', l.boundPort, '123456', Uint8List(32));
    await expectLater(BlpSession.connect(info), throwsA(isA<BlpException>()));
    await l.stop();
  });

  test('wrong code fails, and 5 failures lock the listener', () async {
    final l = await startListener('123456');
    for (var i = 0; i < ListenerLockHelper.attempts; i++) {
      final s = await BlpSession.connect(await infoFor(l, '000000', pinned: false));
      await expectLater(s.ping(), throwsA(anything));
      await s.close();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    for (var i = 0; i < 20 && l.state.value != ListenerState.locked; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(l.state.value, ListenerState.locked);
  });

  test('ConnectionInfo QR roundtrip and validation', () {
    final pk = Uint8List.fromList(List.generate(32, (i) => i));
    final enc = ConnectionInfo('192.168.1.5', 48620, '123456', pk).encode();
    final back = ConnectionInfo.parse(enc)!;
    expect(back.host, '192.168.1.5');
    expect(back.pk, pk);
    expect(ConnectionInfo.parse('https://example.com'), isNull);
    expect(ConnectionInfo.fromParts('999.1.1.1', '48620', '123456'), isNull);
    expect(ConnectionInfo.fromParts('1.1.1.1', '70000', '123456'), isNull);
    expect(ConnectionInfo.fromParts('1.1.1.1', '48620', '12345'), isNull);
  });
}

class ListenerLockHelper {
  static const attempts = BlpListener.maxFailures;
}
