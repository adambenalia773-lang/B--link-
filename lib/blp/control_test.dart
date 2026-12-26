import 'dart:async';
import 'controller.dart';
import 'input.dart';
import 'session.dart';
import 'stats.dart';

/// Viewer side of the control-accuracy test. It injects a scripted sequence
/// through the SAME path real control uses (msgInput -> sender approval check ->
/// accessibility gestures): 9 taps on a grid, then one horizontal drag.
/// The shared phone's calibration screen records where each touch really
/// landed and sends back a report.
Future<void> runControlTest(SessionController ctl, {void Function(int step, int total)? onStep}) async {
  Future<void> send(InputKind k, (double, double) p) => ctl.sendFlushed(
        msgInput,
        encodeInput([InputEvent(k, 0, (p.$1 * 65535).round(), (p.$2 * 65535).round())]),
      );
  Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

  final total = calGrid.length + 1;
  var step = 0;
  await wait(600);
  for (final p in calGrid) {
    await send(InputKind.down, p);
    await wait(80);
    await send(InputKind.up, p);
    await wait(500);
    onStep?.call(++step, total);
  }
  await send(InputKind.down, calDragStart);
  await wait(120);
  const steps = 12;
  for (var i = 1; i <= steps; i++) {
    final t = i / steps;
    await send(InputKind.move, (
      calDragStart.$1 + (calDragEnd.$1 - calDragStart.$1) * t,
      calDragStart.$2 + (calDragEnd.$2 - calDragStart.$2) * t,
    ));
    await wait(40);
  }
  await send(InputKind.up, calDragEnd);
  await wait(400);
  onStep?.call(++step, total);
  await ctl.sendCal(msgCalEnd);
}
