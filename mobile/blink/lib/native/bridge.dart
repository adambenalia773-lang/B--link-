import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import '../blp/input.dart';

class EncodedFrame {
  final bool key;
  final int ptsUs;
  final Uint8List data;
  const EncodedFrame(this.key, this.ptsUs, this.data);
}

class AudioFrame {
  final int ptsUs;
  final Uint8List data;
  const AudioFrame(this.ptsUs, this.data);
}

/// Dart side of the Android native pipelines (see android_overlay/kotlin).
/// Android (Kotlin) and Windows (C++) implement the same channel API; elsewhere [available] is false.
class NativeBridge {
  NativeBridge._();
  static final NativeBridge instance = NativeBridge._();
  static bool get available => Platform.isAndroid || Platform.isWindows;

  static const _m = MethodChannel('blink/native');
  static const _video = EventChannel('blink/native/video');
  static const _audio = EventChannel('blink/native/audio');
  static const _events = EventChannel('blink/native/events');

  // ---- sender ----

  /// Shows the system consent dialog, then starts the capture service.
  /// Returns false if the user declined.
  Future<bool> startCapture({required int maxSide, required int fps, required int kbps, bool audio = true}) async =>
      (await _m.invokeMethod<bool>('startCapture', {'maxSide': maxSide, 'fps': fps, 'kbps': kbps, 'audio': audio})) ?? false;

  Future<void> stopCapture() => _m.invokeMethod('stopCapture');
  Future<void> askStorage() => _m.invokeMethod('askStorage');
  Future<void> setBitrate(int kbps) => _m.invokeMethod('setBitrate', kbps);
  Future<void> reconfigure(int maxSide, int fps, int kbps) =>
      _m.invokeMethod('reconfigure', {'maxSide': maxSide, 'fps': fps, 'kbps': kbps});
  Future<void> requestKeyFrame() => _m.invokeMethod('requestKeyFrame');
  Future<void> setAudio(bool on) => _m.invokeMethod('setAudio', on);

  Stream<EncodedFrame> get videoFrames => _video.receiveBroadcastStream().map((e) {
        final b = e as Uint8List;
        return EncodedFrame(b[0] == 1, ByteData.sublistView(b).getUint64(1), Uint8List.sublistView(b, 9));
      });

  Stream<AudioFrame> get audioFrames => _audio.receiveBroadcastStream().map((e) {
        final b = e as Uint8List;
        return AudioFrame(ByteData.sublistView(b).getUint64(0), Uint8List.sublistView(b, 8));
      });

  /// {type: format, w, h} | {type: audioConfig, csd} | {type: stopped} | {type: error, msg}
  Stream<Map<dynamic, dynamic>> get events =>
      _events.receiveBroadcastStream().map((e) => e as Map<dynamic, dynamic>);

  // ---- accessibility / input injection (on the shared phone) ----

  Future<bool> isAccessibilityEnabled() async =>
      (await _m.invokeMethod<bool>('isAccessibilityEnabled')) ?? false;
  Future<void> openAccessibilitySettings() => _m.invokeMethod('openAccessibilitySettings');

  Future<void> injectInput(List<InputEvent> events) {
    final flat = <int>[];
    for (final e in events) {
      flat..add(e.kind.index)..add(e.pointer)..add(e.x)..add(e.y)..add(e.a);
    }
    return _m.invokeMethod('injectInput', flat);
  }

  // ---- background reliability ----

  /// False if the phone's battery saver may stop a long screen share.
  Future<bool> isBatteryUnrestricted() async =>
      (await _m.invokeMethod<bool>('isBatteryUnrestricted')) ?? true;
  Future<void> openBatterySettings() => _m.invokeMethod('openBatterySettings');

  // ---- viewer ----

  /// Creates the texture the decoder draws into; returns its id for [Texture].
  Future<int> createDecoder() async => (await _m.invokeMethod<int>('createDecoder'))!;
  Future<void> configureVideo(int w, int h) => _m.invokeMethod('configureVideo', {'w': w, 'h': h});
  Future<bool> feedVideo(Uint8List data, int ptsUs) async =>
      (await _m.invokeMethod<bool>('feedVideo', {'data': data, 'pts': ptsUs})) ?? false;
  Future<void> configureAudio(int sampleRate, int channels, Uint8List csd) =>
      _m.invokeMethod('configureAudio', {'sampleRate': sampleRate, 'channels': channels, 'csd': csd});
  Future<void> feedAudio(Uint8List data) => _m.invokeMethod('feedAudio', data);
  Future<void> releaseDecoder() => _m.invokeMethod('releaseDecoder');
}
