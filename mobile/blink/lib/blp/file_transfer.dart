import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:cryptography/cryptography.dart';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'controller.dart';

const maxFileSize = 4 * 1024 * 1024 * 1024; // 4 GB
const _chunk = 32 * 1024; // small, so audio never waits long behind a file
// Unconfirmed data in flight. It grows while acknowledgements come back quickly
// and shrinks when they queue up, so a fast link is filled and video stays live.
const _minWindow = 96 * 1024, _maxWindow = 4 * 1024 * 1024;

class Transfer {
  Transfer(this.id, this.name, this.size, this.outgoing);
  final int id;
  int size;
  final String name;
  final bool outgoing;
  int done = 0, acked = 0, resumed = 0; // resumed: bytes the receiver already had
  String status = 'f_waiting'; // f_waiting, f_active, f_done, f_failed, f_rejected, f_cancelled
  String? path;
  final watch = Stopwatch();
  double get speed => watch.elapsedMicroseconds == 0 ? 0 : (done - resumed) * 1e6 / watch.elapsedMicroseconds;
  bool get open => status == 'f_waiting' || status == 'f_active';
}

/// A name from the other device can never leave the save folder.
String safeName(String n) {
  var s = n.split(RegExp(r'[/\\]')).last.replaceAll(RegExp(r'[<>:"|?*\x00-\x1f]'), '_');
  s = s.replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
  if (s.runes.length > 180) s = String.fromCharCodes(s.runes.skip(s.runes.length - 180));
  while (utf8.encode(s).length > 180) {
    s = String.fromCharCodes(s.runes.skip(1));
  }
  if (RegExp(r'^(con|prn|aux|nul|com\d|lpt\d)(\.|$)', caseSensitive: false).hasMatch(s)) s = '_$s';
  return s.isEmpty ? 'file' : s;
}

/// A relative folder path, every part made safe; '..' can never appear.
String safePath(String n) {
  final parts = n.split(RegExp(r'[/\\]')).where((p) => p.isNotEmpty && p != '.' && p != '..').map(safeName).toList();
  return parts.isEmpty ? 'file' : parts.skip(max(0, parts.length - 8)).join('/');
}

Future<List<int>> _hashStart(String path, int length) async {
  final sink = Sha256().newHashSink();
  await for (final part in File(path).openRead(0, length)) {
    sink.add(part);
  }
  sink.close();
  return (await sink.hash()).bytes;
}

Directory defaultSaveDir() {
  if (Platform.isAndroid) return Directory('/storage/emulated/0/Download/B-Link');
  final home = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? Directory.systemTemp.path;
  return Directory('$home/Downloads/B-Link');
}

/// msgFile payload: [kind, id, body]. 1 offer, 2 accept, 3 refuse, 4 data,
/// 5 end, 10 start offset, 6 result, 7 sender cancels, 8 receiver cancels,
/// 9 bytes received so far.
class FileTransfer extends ChangeNotifier {
  FileTransfer(this.ctl, this.saveDir) {
    ctl.onFile = (d) => _tail = _tail.then((_) => _on(d)).catchError((_) => _dropIncoming('f_failed', tell: true, keep: true));
    ctl.done.then((_) {
      _gone.complete();
      for (final t in items.where((t) => t.open).toList()) {
        _replies.remove(t.id)?.complete(false);
        t.status = 'f_failed';
      }
      _dropIncoming('f_failed', keep: true); // send it again to continue
      notifyListeners();
    });
  }
  final SessionController ctl;
  final Directory saveDir;
  Future<bool> Function(String name, int size)? ask;
  final items = <Transfer>[];
  final _replies = <int, Completer<bool>>{};
  var _next = 0;
  final _gone = Completer<void>(); // the link closed
  Duration offerTimeout = const Duration(seconds: 60);
  Completer<void>? _acked;
  var _window = _minWindow;
  int? _quickest; // shortest acknowledgement time seen, in microseconds
  final _marks = Queue<(int, int)>(); // (bytes sent, time)
  final _have = <int, Uint8List>{}; // what the receiver already holds
  final _clock = Stopwatch()..start();

  void _tune(int acked) {
    int? took;
    while (_marks.isNotEmpty && _marks.first.$1 <= acked) {
      took = _clock.elapsedMicroseconds - _marks.removeFirst().$2;
    }
    if (took == null) return;
    final best = _quickest = min(_quickest ?? took, took);
    if (took - best < 40000) {
      _window = min(_window + _chunk, _maxWindow);
    } else if (took - best > 70000) {
      _window = max(_window * 7 ~/ 8, _minWindow);
    }
  }
  Future<void> _queue = Future.value(), _tail = Future.value();
  Transfer? _in;
  RandomAccessFile? _out;
  final _ui = Stopwatch()..start();

  void _progress() {
    if (_ui.elapsedMilliseconds < 100) return;
    _ui.reset();
    notifyListeners();
  }

  Future<void> _msg(int kind, int id, [List<int> body = const []]) =>
      Future.any([
        ctl.sendFile(Uint8List(2 + body.length)
          ..[0] = kind
          ..[1] = id
          ..setRange(2, 2 + body.length, body)),
        _gone.future,
      ]);

  Future<bool> _reply(int id, [Duration wait = const Duration(seconds: 60)]) =>
      (_replies[id] = Completer<bool>()).future.timeout(wait, onTimeout: () => false);

  Future<void> send(String path, {String? as}) {
    final t = Transfer(_next = (_next + 1) & 255, as ?? path.split(RegExp(r'[/\\]')).last, 0, true);
    items.add(t);
    notifyListeners();
    return _queue = _queue.then((_) => _send(File(path), t)).catchError((_) {});
  }

  /// Every file inside [folder], keeping its sub-folders.
  Future<void> sendFolder(String folder) {
    final root = Directory(folder).absolute.path.replaceAll(RegExp(r'[/\\]+$'), '');
    final top = root.split(RegExp(r'[/\\]')).last;
    final found = Directory(root).listSync(recursive: true, followLinks: false).whereType<File>().take(2000);
    return Future.wait([for (final f in found) send(f.path, as: '$top${f.path.substring(root.length)}'.replaceAll('\\', '/'))]);
  }

  Future<void> _send(File f, Transfer t) async {
    if (!t.open) return; // cancelled while queued
    void end(String s) {
      t.status = s;
      t.watch.stop();
      notifyListeners();
    }

    if (_gone.isCompleted || !ctl.verified.value) return end('f_failed');
    try {
      final size = t.size = await f.length();
      if (size > maxFileSize) return end('f_failed');
      final name = t.name;
      final accepted = _reply(t.id, offerTimeout);
      final head = ByteData(8)..setUint64(0, size);
      await _msg(1, t.id, [...head.buffer.asUint8List(), ...utf8.encode(name)]);
      if (!await accepted) {
        await _msg(7, t.id);
        return end(t.open ? 'f_rejected' : t.status);
      }
      t.status = 'f_active';
      t.watch.start();
      final src = await f.open();
      _window = _minWindow;
      _quickest = null;
      _marks.clear();
      try {
        // Resume only if what the receiver holds is exactly the start of this file.
        final have = _have.remove(t.id);
        var from = 0;
        if (have != null && have.length == 40) {
          final n = ByteData.sublistView(have).getUint64(0);
          if (n > 0 && n <= size && listEquals(await _hashStart(f.path, n), have.sublist(8))) from = n;
        }
        await src.setPosition(from);
        t.done = t.acked = t.resumed = from;
        await _msg(10, t.id, (ByteData(8)..setUint64(0, from)).buffer.asUint8List());
        while (t.status == 'f_active') {
          if (t.done - t.acked >= _window) {
            await (_acked = Completer<void>()).future.timeout(const Duration(seconds: 1), onTimeout: () {});
            continue;
          }
          final part = await src.read(_chunk);
          if (part.isEmpty) break;
          await _msg(4, t.id, part);
          t.done += part.length;
          _marks.add((t.done, _clock.elapsedMicroseconds));
          _progress();
        }
      } finally {
        await src.close();
      }
      if (t.status != 'f_active') return end(t.status);
      final result = _reply(t.id);
      await _msg(5, t.id);
      final ok = await result;
      end(ok ? 'f_done' : (t.status == 'f_active' ? 'f_failed' : t.status));
    } catch (_) {
      end('f_failed');
    }
  }

  Future<void> _offer(int id, Uint8List body) async {
    final size = ByteData.sublistView(body).getUint64(0);
    final name = safePath(utf8.decode(body.sublist(8), allowMalformed: true));
    if (_in != null || size < 0 || size > maxFileSize) return _msg(3, id);
    final t = _in = Transfer(id, name, size, false);
    items.add(t);
    notifyListeners();
    final ok = await ask?.call(name, size) ?? false;
    if (_in != t) return;
    if (!ok) {
      _in = null;
      t.status = 'f_rejected';
      notifyListeners();
      return _msg(3, id);
    }
    final slash = name.lastIndexOf('/');
    final sub = slash < 0 ? '' : '/${name.substring(0, slash)}';
    var dir = Directory('${saveDir.path}$sub');
    try {
      dir.createSync(recursive: true);
      _out = File(_part(dir.path, t)).openSync(mode: FileMode.append);
    } catch (_) {
      dir = Directory.systemTemp.createTempSync('blink'); // no access to Downloads
      _out = File(_part(dir.path, t)).openSync(mode: FileMode.append);
    }
    t.path = dir.path;
    var have = _out!.lengthSync();
    if (have >= size) have = 0;
    final reply = have == 0
        ? <int>[]
        : [...(ByteData(8)..setUint64(0, have)).buffer.asUint8List(), ...await _hashStart(_part(dir.path, t), have)];
    if (_in != t) return;
    t.status = 'f_active';
    t.watch.start();
    notifyListeners();
    await _msg(2, id, reply);
  }

  /// Named by size and file name, so the same file offered again finds it.
  String _part(String dir, Transfer t) => '$dir/.${t.size}-${t.name.split('/').last}.part';

  Future<void> _on(Uint8List d) async {
    if (d.length < 2) return;
    final kind = d[0], id = d[1], body = Uint8List.sublistView(d, 2), t = _in;
    if (kind == 1 && body.length > 8) {
      unawaited(_offer(id, body).catchError((_) => _dropIncoming('f_failed', tell: true, keep: true)));
    } else if (kind == 2 || kind == 3) {
      if (kind == 2) _have[id] = Uint8List.fromList(body);
      _replies.remove(id)?.complete(kind == 2);
    } else if (kind == 6) {
      _replies.remove(id)?.complete(body.isNotEmpty && body[0] == 1);
    } else if (kind == 9 && body.length == 8) {
      for (final o in items.where((o) => o.outgoing && o.id == id && o.open)) {
        o.acked = ByteData.sublistView(body).getUint64(0);
        _tune(o.acked);
      }
      if (_acked?.isCompleted == false) _acked!.complete();
    } else if (kind == 8) {
      for (final o in items.where((o) => o.outgoing && o.id == id && o.open)) {
        o.status = 'f_cancelled';
      }
      _replies.remove(id)?.complete(false);
    } else if (t != null && t.id == id && kind == 10 && body.length == 8) {
      final from = ByteData.sublistView(body).getUint64(0);
      if (from < 0 || from > t.size || from > _out!.lengthSync()) return _dropIncoming('f_failed', tell: true);
      _out!.truncateSync(from);
      _out!.setPositionSync(from);
      t.done = t.acked = t.resumed = from;
    } else if (t != null && t.id == id && kind == 7) {
      _dropIncoming('f_cancelled');
    } else if (t != null && t.id == id && kind == 4) {
      if (t.done + body.length > t.size) return _dropIncoming('f_failed', tell: true);
      _out!.writeFromSync(body);
      t.done += body.length;
      _progress();
      if (t.done - t.acked >= _chunk) {
        t.acked = t.done;
        await _msg(9, id, (ByteData(8)..setUint64(0, t.done)).buffer.asUint8List());
      }
    } else if (t != null && t.id == id && kind == 5) {
      final ok = t.done == t.size;
      if (!ok) {
        _dropIncoming('f_failed');
      } else {
        _out!.closeSync();
        final base = t.name.split('/').last, dot = base.lastIndexOf('.');
        final stem = dot > 0 ? base.substring(0, dot) : base, ext = dot > 0 ? base.substring(dot) : '';
        var target = File('${t.path}/$base');
        for (var i = 1;; i++) {
          if (!target.existsSync()) {
            try {
              File(_part(t.path!, t)).renameSync(target.path);
              break;
            } on FileSystemException {
              if (i > 20) rethrow;
            }
          }
          target = File('${t.path}/$stem ($i)$ext');
        }
        t.path = target.path;
        t.status = 'f_done';
        t.watch.stop();
        _in = null;
        _out = null;
        notifyListeners();
      }
      await _msg(6, id, [ok ? 1 : 0]);
    }
  }

  void _dropIncoming(String status, {bool tell = false, bool keep = false}) {
    final t = _in;
    if (t == null) return;
    _in = null;
    try {
      _out?.closeSync();
      final part = File(_part(t.path!, t));
      if (!keep && part.existsSync()) part.deleteSync();
    } catch (_) {}
    _out = null;
    t.status = status;
    notifyListeners();
    if (tell) _msg(8, t.id).catchError((_) {});
  }

  void cancel(Transfer t) {
    if (!t.open) return;
    if (!t.outgoing) return _dropIncoming('f_cancelled', tell: true);
    t.status = 'f_cancelled';
    _replies.remove(t.id)?.complete(false);
    _msg(7, t.id).catchError((_) {});
    notifyListeners();
  }
}
