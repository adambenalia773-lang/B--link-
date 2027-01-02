import 'dart:io';
import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:blink/blp/controller.dart';
import 'package:blink/blp/crypto.dart';
import 'package:blink/blp/file_transfer.dart';
import 'package:blink/blp/listener.dart';
import 'package:blink/blp/session.dart';
import 'package:blink/connection_info.dart';

void main() {
  test('files of any type arrive identical; names cannot escape; refusal and cancel', () async {
    final kp = await newKeyPair();
    final l = BlpListener(keyPair: kp, code: '123456', port: 0);
    await l.start();
    final s = await BlpSession.connect(ConnectionInfo('127.0.0.1', l.boundPort, '123456', await publicBytes(kp)));
    final a = SessionController(s, onRequest: (_) async => true);
    a.run();
    while (l.controller.value == null) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final b = l.controller.value!;
    await a.confirmSas();
    await b.confirmSas();
    while (!a.verified.value || !b.verified.value) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final dir = Directory.systemTemp.createTempSync('ft');
    final inbox = Directory('${dir.path}/in');
    final tx = FileTransfer(a, inbox), rx = FileTransfer(b, inbox);
    var allow = true;
    rx.ask = (_, __) async => allow;
    final rnd = Random(1);
    final files = {'empty.txt': 0, 'صورة.jpg': 300000, 'app.apk': 20 * 1024 * 1024, 'no_extension': 32768};
    for (final e in files.entries) {
      final f = File('${dir.path}/${e.key}')..writeAsBytesSync(List.generate(e.value, (_) => rnd.nextInt(256)));
      await tx.send(f.path);
      expect(tx.items.last.status, 'f_done');
      expect(File('${inbox.path}/${e.key}').readAsBytesSync(), f.readAsBytesSync());
    }
    print('speed for 20 MB on loopback: ${(tx.items[2].speed / (1 << 20)).toStringAsFixed(1)} MB/s');
    await tx.send('${dir.path}/empty.txt'); // same name again: not overwritten
    expect(File('${inbox.path}/empty (1).txt').existsSync(), true);
    expect(safeName('../../etc/passwd'), 'passwd');
    expect(safeName(r'..\CON.txt'), '_CON.txt');
    allow = false;
    await tx.send('${dir.path}/app.apk');
    expect(tx.items.last.status, 'f_rejected');
    allow = true;
    final sending = tx.send('${dir.path}/app.apk');
    while (tx.items.last.done == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    tx.cancel(tx.items.last);
    await sending;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(rx.items.last.status, 'f_cancelled');
    expect(inbox.listSync().where((f) => f.path.endsWith('.part')).length, 0);
    // an offer nobody answers in time must not block later files
    tx.offerTimeout = const Duration(milliseconds: 100);
    rx.ask = (_, __) => Future.delayed(const Duration(milliseconds: 400), () => true);
    await tx.send('${dir.path}/no_extension');
    expect(tx.items.last.status, 'f_rejected');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    tx.offerTimeout = const Duration(seconds: 10);
    rx.ask = (_, __) async => true;
    await tx.send('${dir.path}/no_extension');
    expect(tx.items.last.status, 'f_done');
    await a.close();
  }, timeout: const Timeout(Duration(minutes: 3)));
}
