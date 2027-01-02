import 'dart:async';
Future<Object?> Function(String, Object?)? nativeHandler;
final sinks = <String, StreamController<Object?>>{};
class MethodChannel {
  const MethodChannel(this.name); final String name;
  Future<T?> invokeMethod<T>(String m, [Object? a]) async => (await nativeHandler!(m, a)) as T?;
}
class EventChannel {
  const EventChannel(this.name); final String name;
  Stream<Object?> receiveBroadcastStream() => (sinks[name] ??= StreamController<Object?>.broadcast()).stream;
}
