import 'package:flutter/foundation.dart';

/// In-app log. Errors and key events land here so that a failure on a real
/// device can be copied from the Diagnostics screen and sent for fixing.
class Diag {
  static final ValueNotifier<List<String>> entries = ValueNotifier(const []);
  static const int _cap = 400;

  static void log(String msg) {
    final t = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final line = '${two(t.hour)}:${two(t.minute)}:${two(t.second)}  $msg';
    final next = [...entries.value, line];
    entries.value = next.length > _cap ? next.sublist(next.length - _cap) : next;
    debugPrint('[blink] $msg');
  }

  static String dump() => entries.value.join('\n');
  static void clear() => entries.value = const [];
}
