import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart' show SecretKey, SimpleKeyPair;
import '../connection_info.dart';
import 'crypto.dart';
import 'framing.dart';

const int msgHello = 0x01; // plaintext: SHA-256 commitment to the sender key
const int msgReply = 0x02; // plaintext: receiver public key + fresh nonce
const int msgReveal = 0x03; // plaintext: sender public key
const int msgPing = 0x10; // encrypted
const int msgPong = 0x11; // encrypted

class BlpException implements Exception {
  final String message;
  BlpException(this.message);
  @override
  String toString() => 'BlpException: $message';
}

/// One encrypted BLP connection. Directional keys + implicit counter nonces:
/// replayed, dropped or reordered frames fail authentication.
class BlpSession {
  BlpSession._(this._sock, this._it, this._keys, this.isSender);

  final bool isSender;
  Uint8List get binding => _keys.binding;
  SecretKey get udpKey => _keys.udpKey;
  InternetAddress get peerAddress => _sock.remoteAddress;

  final Socket _sock;
  final StreamIterator<Uint8List> _it;
  final SessionKeys _keys;
  int _sendCtr = 0;
  int _recvCtr = 0;
  final Queue<_Out> _hi = Queue();
  final Queue<_Out> _lo = Queue();
  final Queue<_Out> _fq = Queue(); // files: only when nothing else waits
  final Queue<_Out> _au = Queue(); // audio goes ahead of video frames
  bool _pumping = false;
  Future<void> _pumpDone = Future.value();
  FrameLimit? _limit;

  String get sas => _keys.sas;

  static const _timeout = Duration(seconds: 10);

  /// Without a cap the OS can queue many seconds of video on a slow link, so
  /// flush() never reports congestion in time and the heartbeat starves.
  static void _limitSendBuffer(Socket s) {
    final linux = Platform.isLinux || Platform.isAndroid;
    try {
      s.setRawOption(RawSocketOption.fromInt(
          linux ? 1 : 0xffff, linux ? 7 : 0x1001, linux ? 48 * 1024 : 96 * 1024)); // Linux doubles it
    } catch (_) {} // the default buffer still works
  }

  /// Sender side. If [info] carries a key (QR), the receiver must present it.
  static Future<BlpSession> connect(ConnectionInfo info) async {
    final sock = await Socket.connect(info.host, info.port, timeout: _timeout);
    sock.setOption(SocketOption.tcpNoDelay, true);
    _limitSendBuffer(sock);
    final limit = FrameLimit();
    final it = StreamIterator(readFrames(sock, limit: limit));
    try {
      final kp = await newKeyPair();
      final pubS = await publicBytes(kp);
      // Commit to our key before seeing anything from the peer, reveal it after.
      // Without this a man in the middle could search for keys that make both
      // 6-digit numbers match.
      sock.add(frame([msgHello, ...await commitment(pubS)]));
      if (!await it.moveNext().timeout(_timeout)) throw BlpException('closed during handshake');
      final reply = it.current;
      if (reply.length != 49 || reply[0] != msgReply) throw BlpException('bad reply');
      final pubR = Uint8List.fromList(reply.sublist(1, 33));
      final nonceR = Uint8List.fromList(reply.sublist(33));
      if (info.pk != null && !bytesEqual(info.pk!, pubR)) {
        throw BlpException('receiver key does not match QR');
      }
      sock.add(frame([msgReveal, ...pubS]));
      final keys = await deriveKeys(
        mine: kp, theirPub: pubR, senderPub: pubS, receiverPub: pubR,
        code: info.code, isSender: true, nonce: nonceR,
      );
      return BlpSession._(sock, it, keys, true).._limit = limit;
    } catch (_) {
      sock.destroy();
      rethrow;
    }
  }

  /// Receiver side. Success of the code check is only known after the first
  /// encrypted frame decrypts (see [receive]).
  static Future<BlpSession> accept(Socket sock, SimpleKeyPair kp, String code) async {
    sock.setOption(SocketOption.tcpNoDelay, true);
    _limitSendBuffer(sock);
    final limit = FrameLimit();
    final it = StreamIterator(readFrames(sock, limit: limit));
    try {
      if (!await it.moveNext().timeout(_timeout)) throw BlpException('closed during handshake');
      final hello = it.current;
      if (hello.length != 33 || hello[0] != msgHello) throw BlpException('bad hello');
      final commit = Uint8List.fromList(hello.sublist(1));
      final pubR = await publicBytes(kp);
      // Fresh per connection (the key itself is fixed while the QR is shown).
      final nonceR = randomBytes(16);
      sock.add(frame([msgReply, ...pubR, ...nonceR]));
      if (!await it.moveNext().timeout(_timeout)) throw BlpException('closed during handshake');
      final reveal = it.current;
      if (reveal.length != 33 || reveal[0] != msgReveal) throw BlpException('bad reveal');
      final pubS = Uint8List.fromList(reveal.sublist(1));
      if (!bytesEqual(commit, await commitment(pubS))) throw BlpException('commitment mismatch');
      final keys = await deriveKeys(
        mine: kp, theirPub: pubS, senderPub: pubS, receiverPub: pubR,
        code: code, isSender: false, nonce: nonceR,
      );
      return BlpSession._(sock, it, keys, false).._limit = limit;
    } catch (_) {
      sock.destroy();
      rethrow;
    }
  }

  /// One writer at a time (a dart:io socket throws if add() runs during a
  /// flush). Video, audio and test filler wait in a second queue, so control,
  /// input and pings never sit behind a backlog of frames.
  Future<void> send(int type, [List<int> data = const []]) => _enqueue(type, data, false);

  /// Like [send], but completes only when the OS has accepted the bytes.
  /// A slow peer stalls this future: that is the congestion signal for video.
  Future<void> sendFlushed(int type, List<int> data) => _enqueue(type, data, true);

  Future<void> _enqueue(int type, List<int> data, bool flush) {
    final o = _Out(type, data, flush);
    final bulk = type == msgVideo || type == msgTestData || type == msgTestEnd;
    (type == msgAudio ? _au : type == msgFile ? _fq : bulk ? _lo : _hi).add(o);
    if (!_pumping) _pumpDone = _pump();
    return o.done.future;
  }

  Future<void> _pump() async {
    _pumping = true;
    while (_hi.isNotEmpty || _au.isNotEmpty || _lo.isNotEmpty || _fq.isNotEmpty) {
      final o = _hi.isNotEmpty
          ? _hi.removeFirst()
          : _au.isNotEmpty ? _au.removeFirst() : _lo.isNotEmpty ? _lo.removeFirst() : _fq.removeFirst();
      try {
        final sealed = await seal(_keys.sendKey, _sendCtr++, Uint8List(1 + o.data.length)
          ..[0] = o.type
          ..setRange(1, 1 + o.data.length, o.data));
        _sock.add(frame(sealed));
        if (o.flush) await _sock.flush();
        o.done.complete();
      } catch (e, st) {
        o.done.completeError(e, st);
      }
    }
    _pumping = false;
  }

  /// Next message, or null if the peer closed. Throws if authentication fails.
  Future<(int, Uint8List)?> receive() async {
    if (!await _it.moveNext()) return null;
    final plain = await open(_keys.recvKey, _recvCtr++, _it.current);
    _limit?.max = maxFrame; // authenticated: allow video-sized frames
    if (plain.isEmpty) throw BlpException('empty message');
    return (plain[0], Uint8List.sublistView(plain, 1));
  }

  /// Round trip of an encrypted ping; returns the elapsed time.
  Future<Duration> ping() async {
    final r = Random.secure();
    final payload = Uint8List.fromList(List.generate(8, (_) => r.nextInt(256)));
    final sw = Stopwatch()..start();
    await send(msgPing, payload);
    var res = await receive().timeout(const Duration(seconds: 5));
    while (res != null && res.$1 != msgPong) {
      res = await receive().timeout(const Duration(seconds: 5));
    }
    if (res == null || res.$1 != msgPong || !bytesEqual(res.$2, payload)) {
      throw BlpException('bad pong');
    }
    return sw.elapsed;
  }

  Future<void> close() async {
    try {
      // Let queued messages (e.g. "bye") leave, but never hang on a dead peer.
      await _pumpDone.then((_) => _sock.flush()).timeout(const Duration(seconds: 1));
    } catch (_) {}
    _sock.destroy();
  }
}

// Control-plane messages (all encrypted).
const int msgReq = 0x20; // [reqId, permKind]
const int msgResp = 0x21; // [reqId, 1 = approved / 0 = denied]
const int msgRevoke = 0x22; // [permKind] permission no longer in effect
const int msgQuality = 0x23; // [qualityMode]
const int msgBye = 0x3F;

// Media + input (encrypted).
const int msgVideo = 0x40; // VideoPacket
const int msgAudio = 0x41; // AudioPacket
const int msgKeyReq = 0x42; // viewer asks for a key frame
const int msgStreamInfo = 0x43; // StreamInfo (size, audio config); sent on every (re)bind
const int msgInput = 0x50; // batch of InputEvent
const int msgFile = 0x90; // see file_transfer.dart

// Self-test plumbing (encrypted like everything else).
const int msgTestData = 0x60; // filler bytes for the throughput test
const int msgTestEnd = 0x61; // [u32 total bytes sent]
const int msgTestReport = 0x62; // ThroughputReport measured by the receiver
const int msgTestAsk = 0x63; // "please run the throughput test towards me"
const int msgCalReady = 0x64; // sender opened the calibration screen
const int msgCalEnd = 0x65; // viewer finished its scripted taps
const int msgCalReport = 0x66; // utf8 JSON of CalReport, from the sender

// Verification and device trust.
const int msgIdentity = 0x70; // [16-byte device id][utf8 name]
const int msgSasOk = 0x71; // [1 = please remember me] the user confirmed the number
const int msgTrustProof = 0x72; // HMAC of this session's binding with a stored token
const int msgReject = 0x74; // the user says the numbers differ
const int msgTrustToken = 0x73; // new token, sent only after BOTH users confirmed

// Optional UDP video path (negotiated over this encrypted TCP link).
const int msgUdpOffer = 0x80; // viewer: [u16 udp port]
const int msgUdpOk = 0x81; // viewer: the probe arrived, switch video to UDP
const int msgUdpOff = 0x82; // viewer: datagrams stopped, go back to TCP
const int msgUdpLoss = 0x83; // viewer: frames were lost

class _Out {
  _Out(this.type, this.data, this.flush);
  final int type;
  final List<int> data;
  final bool flush;
  final Completer<void> done = Completer<void>();
}
