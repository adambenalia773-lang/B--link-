import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:blink/blp/mouse_lock.dart';
import 'package:blink/blp/input.dart';
import 'package:blink/blp/keymap.dart';

void main() {
  test('joystick and a key are two independent fingers, all lifted', () {
    final map = KeyMap(stickX: .5, stickY: .5, binds: [Bind(1, 'J', .9, .9)]);
    final m = KeyMapper(() => map, () => .5);
    expect(m.key(stickKeys[0], true).map((e) => e.kind).toList(), [InputKind.down, InputKind.move]);
    expect(m.key(1, true).single.pointer, 11);
    expect(m.key(1, true).length, 0); // key repeat
    expect(m.releaseAll().map((e) => e.pointer).toSet(), {10, 11});
    expect(m.releaseAll().length, 0);
  });
  test('camera finger is re-placed at the edge and lifted at the end', () {
    final map = KeyMap()
      ..aimX = .5
      ..aimY = .5;
    final m = KeyMapper(() => map, () => .5);
    final ev = [for (var i = 0; i < 20; i++) ...m.look(.05, 0)];
    expect(ev.where((e) => e.kind == InputKind.down).length, greaterThan(3));
    expect(ev.every((e) => (e.x / 65535 - .5).abs() <= KeyMapper.lookRange + .001), true);
    expect(m.releaseAim().length, 1);
    expect(m.releaseAll().length, 0);
  });
  test('mouse lock reports the movement and puts the cursor back', () {
    var pos = const Point(100, 100);
    final got = <int>[];
    final lock = MouseLock(() => pos, (p) => pos = p, (dx, dy) => got.addAll([dx, dy]))..start();
    pos = const Point(130, 90);
    lock.poll();
    lock.poll();
    lock.stop();
    expect(got, [30, -10]);
    expect(pos, const Point(100, 100));
  });
  test('a dragged button touches its new place, also after reload', () {
    var map = KeyMap(binds: [Bind(1, 'J', .2, .2)]);
    map.binds.single.x = .6;
    map = KeyMap.fromJson(map.toJson());
    expect((KeyMapper(() => map, () => .5).key(1, true).single.x / 65535 - .6).abs() < .001, true);
  });
  test('a swipe key flicks and lifts by itself', () async {
    final map = KeyMap(binds: [Bind(1, 'J', .5, .5, 1)]);
    final seen = <InputEvent>[];
    final m = KeyMapper(() => map, () => .5)..later = seen.addAll;
    seen.addAll(m.key(1, true));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(seen.first.kind, InputKind.down);
    expect(seen.last.kind, InputKind.up);
    expect(seen.last.y < seen.first.y, true);
    expect(m.releaseAll().length, 0);
  });
  test('profile survives a save and load', () {
    final map = KeyMap(binds: [Bind(1, 'J', .25, .75)]);
    final back = KeyMap.fromJson(map.toJson());
    expect(back.binds.single.y, .75);
    expect(back.uses(stickKeys[0]), false);
  });
}
