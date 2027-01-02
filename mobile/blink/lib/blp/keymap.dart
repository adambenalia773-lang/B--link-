import 'dart:async';
import 'dart:math';
import 'input.dart';

/// Physical key codes (USB HID), so WASD stays in place on AZERTY/Arabic layouts.
const stickKeys = [0x0007001A, 0x00070004, 0x00070016, 0x00070007]; // W A S D
const maxBinds = 7; // + joystick, camera, fire = Android's 10 fingers

class Bind {
  Bind(this.code, this.label, this.x, this.y, [this.swipe = 0]);
  int swipe; // 0 tap/hold, 1 up, 2 down, 3 left, 4 right
  final int code;
  final String label;
  double x, y; // 0..1 of the shared screen
}

class KeyMap {
  double? aimX, aimY, fireX, fireY;
  double sens = 1, scale = 1, alpha = 1;
  KeyMap({this.stickX, this.stickY, List<Bind>? binds}) : binds = binds ?? [];
  double? stickX, stickY;
  final List<Bind> binds;
  bool uses(int c) => (stickX != null && stickKeys.contains(c)) || binds.any((b) => b.code == c);
  Map<String, dynamic> toJson() => {
        'sx': stickX, 'sy': stickY,
        'aim': [aimX, aimY, fireX, fireY], 'sens': sens, 'sc': scale, 'al': alpha,
        'k': [for (final b in binds) [b.code, b.label, b.x, b.y, b.swipe]],
      };
  static KeyMap fromJson(Map<String, dynamic> j) {
    final a = (j['aim'] as List?) ?? const [null, null, null, null];
    double? n(Object? v) => (v as num?)?.toDouble();
    return _fromJson(j)
      ..aimX = n(a[0])
      ..aimY = n(a[1])
      ..fireX = n(a[2])
      ..fireY = n(a[3])
      ..sens = n(j['sens']) ?? 1
      ..scale = n(j['sc']) ?? 1
      ..alpha = n(j['al']) ?? 1;
  }

  static KeyMap _fromJson(Map<String, dynamic> j) => KeyMap(
        stickX: (j['sx'] as num?)?.toDouble(),
        stickY: (j['sy'] as num?)?.toDouble(),
        binds: [for (final k in j['k'] as List) Bind(k[0] as int, k[1] as String, (k[2] as num).toDouble(), (k[3] as num).toDouble(), (k as List).length > 4 ? k[4] as int : 0)],
      );
}

/// Turns key presses into touches. Pointer 10 is the joystick, 11+ the keys.
class KeyMapper {
  KeyMapper(this.map, this.aspect);
  final KeyMap Function() map;
  final double Function() aspect; // screen width / height
  static const radius = 0.08; // joystick travel, fraction of width
  final _dirs = <int>{};
  final _held = <int, InputEvent>{};
  final _swiping = <int, Object>{};
  void Function(List<InputEvent>)? later; // receives the rest of a swipe

  InputEvent _ev(InputKind k, int p, double x, double y) =>
      InputEvent(k, p, (x.clamp(0.0, 1.0) * 65535).round(), (y.clamp(0.0, 1.0) * 65535).round());
  InputEvent _lift(InputEvent e) => InputEvent(InputKind.up, e.pointer, e.x, e.y);

  List<InputEvent> key(int code, bool down) {
    final m = map();
    final d = stickKeys.indexOf(code);
    if (d >= 0 && m.stickX != null) {
      down ? _dirs.add(d) : _dirs.remove(d);
      if (_dirs.isEmpty) {
        final last = _held.remove(10);
        return last == null ? [] : [_lift(last)];
      }
      var dx = (_dirs.contains(3) ? 1.0 : 0.0) - (_dirs.contains(1) ? 1.0 : 0.0);
      var dy = (_dirs.contains(2) ? 1.0 : 0.0) - (_dirs.contains(0) ? 1.0 : 0.0);
      final len = max(1.0, sqrt(dx * dx + dy * dy));
      final to = _ev(InputKind.move, 10, m.stickX! + dx / len * radius, m.stickY! + dy / len * radius * aspect());
      final out = [if (!_held.containsKey(10)) _ev(InputKind.down, 10, m.stickX!, m.stickY!), to];
      _held[10] = to;
      return out;
    }
    final i = m.binds.indexWhere((b) => b.code == code);
    if (i < 0 || i >= maxBinds) return [];
    final bind = m.binds[i];
    if (bind.swipe != 0) return down ? _swipe(11 + i, bind) : [];
    if (down == _held.containsKey(11 + i)) return [];
    if (!down) return [_lift(_held.remove(11 + i)!)];
    return [_held[11 + i] = _ev(InputKind.down, 11 + i, m.binds[i].x, m.binds[i].y)];
  }

  /// A flick of about 100 ms, in steps so the phone sees a moving finger.
  List<InputEvent> _swipe(int p, Bind b) {
    if (_held.containsKey(p) || later == null) return [];
    final dx = const [0.0, 0.0, 0.0, -0.25, 0.25][b.swipe], dy = const [0.0, -0.25, 0.25, 0.0, 0.0][b.swipe];
    final token = _swiping[p] = Object();
    for (var s = 1; s <= 4; s++) {
      Timer(Duration(milliseconds: 25 * s), () {
        if (_swiping[p] != token || !_held.containsKey(p)) return; // released meanwhile
        final at = _held[p] = _ev(InputKind.move, p, b.x + dx * s / 4, b.y + dy * s / 4 * aspect());
        later!([at, if (s == 4) _lift(_held.remove(p)!)]);
      });
    }
    return [_held[p] = _ev(InputKind.down, p, b.x, b.y)];
  }

  static const lookRange = 0.18; // camera finger travel before it is re-placed
  var _cam = 30; // alternates 30 / 31 so the old lift and new press never clash
  double _cx = 0, _cy = 0;

  /// Mouse movement, in fractions of the screen width, drags the camera.
  List<InputEvent> look(double dx, double dy) {
    final m = map();
    final ax = m.aimX, ay = m.aimY;
    if (ax == null || ay == null || (dx == 0 && dy == 0)) return [];
    final out = <InputEvent>[];
    void press() {
      _cx = ax;
      _cy = ay;
      out.add(_held[_cam] = _ev(InputKind.down, _cam, ax, ay));
    }

    final mx = (dx * m.sens).clamp(-lookRange, lookRange);
    final my = (dy * m.sens).clamp(-lookRange, lookRange) * aspect();
    if (!_held.containsKey(_cam)) press();
    if ((_cx + mx - ax).abs() > lookRange || (_cy + my - ay).abs() > lookRange * aspect()) {
      out.add(_lift(_held.remove(_cam)!));
      _cam = _cam == 30 ? 31 : 30;
      press();
    }
    _cx += mx;
    _cy += my;
    out.add(_held[_cam] = _ev(InputKind.move, _cam, _cx, _cy));
    return out;
  }

  List<InputEvent> fire(bool down) {
    final m = map();
    if (down == _held.containsKey(29)) return [];
    if (!down) return [_lift(_held.remove(29)!)];
    if (m.fireX == null) return [];
    return [_held[29] = _ev(InputKind.down, 29, m.fireX!, m.fireY!)];
  }

  List<InputEvent> releaseAim() => [
        for (final p in [29, _cam])
          if (_held.containsKey(p)) _lift(_held.remove(p)!)
      ];

  List<InputEvent> releaseAll() {
    final out = [for (final e in _held.values) _lift(e)];
    _held.clear();
    _dirs.clear();
    return out;
  }
}
