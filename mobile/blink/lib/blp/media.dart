import 'dart:collection';
import 'dart:typed_data';
import 'session.dart';

/// Anything that can push a message and tell when the OS accepted it.
abstract class MediaOut {
  Future<void> sendFlushed(int type, List<int> data);
}

// ---------------------------------------------------------------- video

class VideoPacket {
  final bool key;
  final int seq;
  final int ptsUs;
  final Uint8List data;
  const VideoPacket(this.key, this.seq, this.ptsUs, this.data);

  static const int header = 13;

  Uint8List encode() {
    final b = Uint8List(header + data.length);
    final bd = ByteData.sublistView(b);
    b[0] = key ? 1 : 0;
    bd.setUint32(1, seq);
    bd.setUint64(5, ptsUs);
    b.setRange(header, b.length, data);
    return b;
  }

  static VideoPacket? decode(Uint8List b) {
    if (b.length < header) return null;
    final bd = ByteData.sublistView(b);
    return VideoPacket((b[0] & 1) == 1, bd.getUint32(1), bd.getUint64(5), Uint8List.sublistView(b, header));
  }
}

/// Latency-first sending: never queue behind a slow link.
/// While a frame is still being flushed, new frames are dropped; after any
/// drop only a key frame may resume the stream (P-frames would not decode).
class VideoSender {
  VideoSender(this._out, {this.maxPending = 2});

  /// Frames that may still be on their way out before new ones are dropped.
  /// Dropping forces a large key frame, so dropping too eagerly snowballs.
  final int maxPending;

  final MediaOut _out;
  int _pending = 0;
  bool _needKey = true;
  int _seq = 0;
  int sent = 0;
  int dropped = 0;
  int bytesSent = 0;
  /// Smoothed time for the OS to accept one frame; grows when the link is slow.
  double flushMsAvg = 0;

  /// Called when a frame was dropped because the link was behind.
  void Function()? onCongestion;

  /// The encoder should produce a sync frame as soon as possible.
  bool get wantsKeyFrame => _needKey;
  void requestKey() => _needKey = true;

  /// Returns true if the frame was sent.
  Future<bool> offer(Uint8List data, {required bool key, required int ptsUs}) async {
    if (_pending > maxPending) {
      dropped++;
      _needKey = true;
      onCongestion?.call();
      return false;
    }
    if (_needKey && !key) {
      dropped++;
      return false;
    }
    if (key) _needKey = false;
    _pending++;
    final pkt = VideoPacket(key, _seq, ptsUs, data);
    _seq = (_seq + 1) & 0xFFFFFFFF;
    final sw = Stopwatch()..start();
    try {
      await _out.sendFlushed(msgVideo, pkt.encode());
      final ms = sw.elapsedMicroseconds / 1000.0;
      flushMsAvg = flushMsAvg == 0 ? ms : flushMsAvg * 0.9 + ms * 0.1;
      sent++;
      bytesSent += data.length;
      return true;
    } catch (_) {
      _needKey = true;
      return false;
    } finally {
      _pending--;
    }
  }
}

/// Viewer side: hands the decoder only frames it can decode, and asks the
/// sender for a key frame (at most every 500 ms) whenever it cannot.
class VideoReceiver {
  VideoReceiver({required this.requestKey, this.maxBacklog = 3, DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final void Function() requestKey;
  final int maxBacklog;
  final DateTime Function() _now;
  int _expected = -1;
  bool _waitKey = true;
  int _backlog = 0;
  DateTime _lastAsk = DateTime.fromMillisecondsSinceEpoch(0);
  int accepted = 0;
  int discarded = 0;

  VideoPacket? accept(VideoPacket p) {
    if (_expected != -1 && p.seq != _expected) _waitKey = true; // gap
    _expected = (p.seq + 1) & 0xFFFFFFFF;
    if (_backlog >= maxBacklog && !p.key) _waitKey = true; // decoder behind
    if (_waitKey) {
      if (!p.key) {
        discarded++;
        _ask();
        return null;
      }
      _waitKey = false;
    }
    _backlog++;
    accepted++;
    return p;
  }

  /// New decoder (size changed) or reconnect: forget the old stream.
  void reset() {
    _expected = -1;
    _waitKey = true;
    _backlog = 0;
    _ask();
  }

  /// The decoder had no room for this frame: resync on the next key frame.
  void decoderRejected() {
    decoded(); // the frame never entered the decoder: free its slot
    _waitKey = true;
    _ask();
  }

  /// Call when the decoder finished (or dropped) one frame.
  void decoded() {
    if (_backlog > 0) _backlog--;
  }

  void _ask() {
    final t = _now();
    if (t.difference(_lastAsk) >= const Duration(milliseconds: 500)) {
      _lastAsk = t;
      requestKey();
    }
  }
}

// ---------------------------------------------------------------- audio

class AudioPacket {
  final int seq;
  final int ptsUs;
  final Uint8List data; // one Opus frame (20 ms)
  const AudioPacket(this.seq, this.ptsUs, this.data);

  static const int header = 12;

  Uint8List encode() {
    final b = Uint8List(header + data.length);
    final bd = ByteData.sublistView(b);
    bd.setUint32(0, seq);
    bd.setUint64(4, ptsUs);
    b.setRange(header, b.length, data);
    return b;
  }

  static AudioPacket? decode(Uint8List b) {
    if (b.length < header) return null;
    final bd = ByteData.sublistView(b);
    return AudioPacket(bd.getUint32(0), bd.getUint64(4), Uint8List.sublistView(b, header));
  }
}

/// Keeps audio latency bounded: prebuffers [targetPackets], and if a burst
/// pushes the queue past [maxPackets] it discards the oldest down to target.
/// A null from [pop] means "play silence / conceal".
class AudioJitterBuffer {
  AudioJitterBuffer({this.targetPackets = 2, this.maxPackets = 5});

  final int targetPackets;
  final int maxPackets;
  final Queue<AudioPacket> _q = Queue();
  bool _playing = false;
  int dropped = 0;
  int underruns = 0;

  int get length => _q.length;

  void push(AudioPacket p) {
    _q.addLast(p);
    if (_q.length > maxPackets) {
      while (_q.length > targetPackets) {
        _q.removeFirst();
        dropped++;
      }
    }
  }

  AudioPacket? pop() {
    if (!_playing) {
      if (_q.length < targetPackets) return null;
      _playing = true;
    }
    if (_q.isEmpty) {
      underruns++;
      _playing = false;
      return null;
    }
    return _q.removeFirst();
  }
}

// ---------------------------------------------------------------- stream info

/// Describes the stream so the viewer can build its decoders.
/// Sent whenever the size changes, the audio config becomes known, or a
/// (re)connection happens.
class StreamInfo {
  final int width;
  final int height;
  final int sampleRate;
  final int channels;
  final Uint8List audioConfig; // AAC AudioSpecificConfig (empty = no audio yet)
  const StreamInfo(this.width, this.height, this.sampleRate, this.channels, this.audioConfig);

  Uint8List encode() {
    final cfg = audioConfig.length > 255 ? audioConfig.sublist(0, 255) : audioConfig;
    final b = Uint8List(10 + cfg.length);
    final bd = ByteData.sublistView(b);
    bd.setUint16(0, width);
    bd.setUint16(2, height);
    bd.setUint32(4, sampleRate);
    b[8] = channels;
    b[9] = cfg.length;
    b.setRange(10, b.length, cfg);
    return b;
  }

  static StreamInfo? decode(Uint8List b) {
    if (b.length < 10) return null;
    final bd = ByteData.sublistView(b);
    final n = b[9];
    if (b.length < 10 + n) return null;
    final w = bd.getUint16(0);
    final h = bd.getUint16(2);
    if (w == 0 || h == 0) return null;
    return StreamInfo(w, h, bd.getUint32(4), b[8], Uint8List.fromList(b.sublist(10, 10 + n)));
  }
}
