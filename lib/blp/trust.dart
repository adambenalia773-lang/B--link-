import 'dart:typed_data';

/// Who this device is, and which peers it has already verified.
abstract class TrustStore {
  Uint8List get deviceId; // 16 random bytes, created once
  String get deviceName;

  /// Token shared with [peerId], if it was verified before (memory or disk).
  Uint8List? tokenFor(String peerId);

  /// [persist] false = keep in memory only, for quick reconnects (10 minutes).
  Future<void> remember(String peerId, String name, Uint8List token, {required bool persist});
}

class MemoryTrustStore implements TrustStore {
  MemoryTrustStore(this.deviceName, int seed) : deviceId = Uint8List.fromList(List.filled(16, seed));

  @override
  final Uint8List deviceId;
  @override
  final String deviceName;
  final Map<String, Uint8List> tokens = {};
  final Set<String> persisted = {};

  @override
  Uint8List? tokenFor(String peerId) => tokens[peerId];

  @override
  Future<void> remember(String peerId, String name, Uint8List token, {required bool persist}) async {
    tokens[peerId] = token;
    if (persist) persisted.add(peerId);
  }
}
