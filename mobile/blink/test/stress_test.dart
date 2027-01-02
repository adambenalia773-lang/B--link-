import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:blink/blp/controller.dart';
import 'package:blink/blp/crypto.dart';
import 'package:blink/blp/file_transfer.dart';
import 'package:blink/blp/input.dart';
import 'package:blink/blp/keymap.dart';
import 'package:blink/blp/listener.dart';
import 'package:blink/blp/session.dart';
import 'package:blink/connection_info.dart';

Future<void> ms(int n) => Future<void>.delayed(Duration(milliseconds: n));

Future<(BlpSession, SessionController, SessionController)> pair() async {
  final kp = await newKeyPair();
  final l = BlpListener(keyPair: kp, code: '123456', port: 0);
  await l.start();
  final s = await BlpSession.connect(ConnectionInfo('127.0.0.1', l.boundPort, '123456', await publicBytes(kp)));
  final a = SessionController(s, onRequest: (_) async => true);
  a.run();
  while (l.controller.value == null) {
    await ms(10);
  }
  final b = l.controller.value!;
  await a.confirmSas();
  await b.confirmSas();
  while (!a.verified.value || !b.verified.value) {
    await ms(10);
  }
  return (s, a, b);
}

(FileTransfer, FileTransfer, Directory) files(SessionController a, SessionController b) {
  final d = Directory.systemTemp.createTempSync('stress');
  final x = FileTransfer(a, Directory('${d.path}/a')), y = FileTransfer(b, Directory('${d.path}/b'));
  x.ask = y.ask = (_, __) async => true;
  return (x, y, d);
}

File make(Directory d, String name, int size) =>
    File('${d.path}/$name')..writeAsBytesSync(Uint8List.fromList(List.generate(size, (i) => (i * 31 + size) & 255)));

void main() {
  test('stress: both sides send many files at once, all visible and identical', () async {
    final (_, a, b) = await pair();
    final (x, y, d) = files(a, b);
    final mine = [for (var i = 0; i < 4; i++) make(d, 'a$i.bin', 200000 + i)];
    final theirs = [for (var i = 0; i < 4; i++) make(d, 'b$i.bin', 300000 + i)];
    final all = [for (final f in mine) x.send(f.path), for (final f in theirs) y.send(f.path)];
    await ms(20);
    expect(x.items.where((t) => t.outgoing).length, 4); // queued files are listed
    await Future.wait(all);
    for (final f in mine) {
      expect(File('${d.path}/b/${f.uri.pathSegments.last}').readAsBytesSync(), f.readAsBytesSync());
    }
    for (final f in theirs) {
      expect(File('${d.path}/a/${f.uri.pathSegments.last}').readAsBytesSync(), f.readAsBytesSync());
    }
    await a.close();
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('stress: receiver cancels, long names arrive, link drops mid-file', () async {
    final (_, a, b) = await pair();
    final (x, y, d) = files(a, b);
    final big = make(d, 'big.bin', 3 << 20);
    var f = x.send(big.path);
    while (!y.items.any((t) => t.done > 0)) {
      await ms(1);
    }
    y.cancel(y.items.last);
    await f;
    expect(x.items.last.status, 'f_cancelled');
    for (final name in ['${'漢' * 80}.txt', '${'😀' * 55}.png']) {
      await x.send(make(d, name, 1000).path);
      expect(x.items.last.status, 'f_done');
    }
    // Windows allows names that are too long for Android: the receiver shortens them
    final short = safeName('${'漢' * 200}.txt');
    expect(short.runes.length <= 62 && short.endsWith('.txt'), true);
    f = x.send(big.path);
    final queued = x.send(big.path);
    while (y.items.last.done == 0 || y.items.last.status != 'f_active') {
      await ms(1);
    }
    await a.close();
    await Future.wait([f, queued]).timeout(const Duration(seconds: 5));
    await ms(200);
    expect(x.items.where((t) => t.open).length, 0);
    // the half-received file is kept, and sending it again continues from there
    expect(Directory('${d.path}/b').listSync().where((e) => e.path.endsWith('.part')).length, 1);
    final (_, a2, b2) = await pair();
    final x2 = FileTransfer(a2, Directory('${d.path}/a')), y2 = FileTransfer(b2, Directory('${d.path}/b'));
    y2.ask = (_, __) async => true;
    await x2.send(big.path);
    expect(x2.items.last.status, 'f_done');
    expect(x2.items.last.resumed, greaterThan(0));
    expect(File('${d.path}/b/big.bin').readAsBytesSync(), big.readAsBytesSync());
    // a different file of the same name and size must start over
    File('${d.path}/b/.${big.lengthSync()}-big.bin.part').writeAsBytesSync(List.filled(100000, 7));
    await x2.send(big.path);
    expect(x2.items.last.resumed, 0);
    expect(File('${d.path}/b/big (1).bin').readAsBytesSync(), big.readAsBytesSync());
    // folders keep their shape and cannot climb out
    Directory('${d.path}/trip/day1').createSync(recursive: true);
    make(Directory('${d.path}/trip/day1'), 'p.jpg', 500);
    await x2.sendFolder('${d.path}/trip');
    expect(File('${d.path}/b/trip/day1/p.jpg').lengthSync(), 500);
    expect(safePath('../../a/../b.txt'), 'a/b.txt');
    await a2.close();
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('stress: 3000 garbage messages do not crash anything', () async {
    final (s, a, b) = await pair();
    files(a, b);
    final r = Random(5);
    for (var i = 0; i < 3000; i++) {
      final data = Uint8List.fromList(List.generate(r.nextInt(60), (_) => r.nextInt(256)));
      final type = i < 2000 ? msgFile : r.nextInt(256);
      try {
        await s.sendFlushed(type, data).timeout(const Duration(seconds: 1));
      } catch (_) {
        break; // the peer may drop a link that sends nonsense
      }
    }
    await ms(300);
    await a.close();
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('stress: 100000 random game inputs never leave a finger stuck', () {
    final map = KeyMap(stickX: .5, stickY: .5, binds: [for (var i = 1; i <= 7; i++) Bind(i, '$i', .1 * i, .5)])
      ..aimX = .7
      ..aimY = .5
      ..fireX = .9
      ..fireY = .8;
    final m = KeyMapper(() => map, () => .5);
    final r = Random(9);
    final held = <int>{};
    var bad = 0;
    void feed(List<InputEvent> ev) {
      for (final e in ev) {
        if (e.kind == InputKind.down && !held.add(e.pointer)) bad++;
        if (e.kind == InputKind.up && !held.remove(e.pointer)) bad++;
        if (e.kind == InputKind.move && !held.contains(e.pointer)) bad++;
      }
    }

    final codes = [...stickKeys, 1, 2, 3, 4, 5, 6, 7, 99];
    for (var i = 0; i < 100000; i++) {
      final op = r.nextInt(10);
      if (op < 5) feed(m.key(codes[r.nextInt(codes.length)], r.nextBool()));
      if (op >= 5 && op < 8) feed(m.look(r.nextDouble() - .5, r.nextDouble() - .5));
      if (op == 8) feed(m.fire(r.nextBool()));
      if (op == 9 && r.nextInt(50) == 0) feed(m.releaseAll());
    }
    feed(m.releaseAll());
    expect(bad, 0);
    expect(held.length, 0);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
