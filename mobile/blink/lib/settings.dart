import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:shared_preferences/shared_preferences.dart';
import 'blp/trust.dart';
import 'diag.dart';

/// Saved language, device name and trusted devices.
/// Tokens are stored in the app's private preferences (not hardware-encrypted):
/// sandboxed on Android; readable by the same Windows user on a PC.
class AppSettings implements TrustStore {
  AppSettings._();
  static final AppSettings instance = AppSettings._();

  SharedPreferences? _p;
  Uint8List _id = Uint8List(16);
  String _name = 'B-Link';
  String? language;
  /// Experimental: receive video over UDP (viewer side). Off by default.
  bool useUdp = false;
  int colorLevel = 1;
  final Map<String, ({String name, Uint8List token})> _trusted = {};
  final Map<String, ({Uint8List token, DateTime at})> _recent = {};

  Future<void> load() async {
    try {
      _p = await SharedPreferences.getInstance();
    } catch (e) {
      Diag.log('settings unavailable: $e');
    }
    final saved = _p?.getString('deviceId');
    if (saved != null) {
      _id = base64.decode(saved);
    } else {
      final r = Random.secure();
      _id = Uint8List.fromList(List.generate(16, (_) => r.nextInt(256)));
      await _p?.setString('deviceId', base64.encode(_id));
    }
    _name = _p?.getString('deviceName') ?? Platform.localHostname;
    language = _p?.getString('language');
    useUdp = _p?.getBool('useUdp') ?? false;
    colorLevel = (_p?.getInt('colorLevel') ?? 1).clamp(0, 2).toInt();
    try {
      final raw = _p?.getString('trusted');
      if (raw != null) {
        (jsonDecode(raw) as Map<String, dynamic>).forEach((k, v) {
          _trusted[k] = (name: v['n'] as String, token: base64.decode(v['t'] as String));
        });
      }
    } catch (e) {
      Diag.log('trusted list unreadable: $e');
    }
  }

  @override
  Uint8List get deviceId => _id;
  @override
  String get deviceName => _name;

  Future<void> setDeviceName(String v) async {
    final t = v.trim();
    if (t.isEmpty) return;
    _name = t.length > 40 ? t.substring(0, 40) : t;
    await _p?.setString('deviceName', _name);
  }

  Future<void> setUseUdp(bool v) async {
    useUdp = v;
    await _p?.setBool('useUdp', v);
  }

  Future<void> setColorLevel(int v) async {
    colorLevel = v;
    await _p?.setInt('colorLevel', v);
  }

  Future<void> setLanguage(String code) async {
    language = code;
    await _p?.setString('language', code);
  }

  List<({String id, String name})> get trusted =>
      [for (final e in _trusted.entries) (id: e.key, name: e.value.name)];

  @override
  Uint8List? tokenFor(String peerId) {
    final recent = _recent[peerId];
    if (recent != null && DateTime.now().difference(recent.at) < const Duration(minutes: 10)) {
      return recent.token;
    }
    return _trusted[peerId]?.token;
  }

  @override
  Future<void> remember(String peerId, String name, Uint8List token, {required bool persist}) async {
    _recent[peerId] = (token: token, at: DateTime.now());
    if (persist) {
      _trusted[peerId] = (name: name, token: token);
      await _save();
    }
  }

  Future<void> forget(String peerId) async {
    _trusted.remove(peerId);
    _recent.remove(peerId);
    await _save();
  }

  Future<void> _save() async {
    await _p?.setString('trusted', jsonEncode({
      for (final e in _trusted.entries) e.key: {'n': e.value.name, 't': base64.encode(e.value.token)},
    }));
  }
}
