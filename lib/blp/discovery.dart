import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../diag.dart';

/// UDP broadcast "I am here" beacons so a sender can pick a nearby receiver
/// from a list instead of typing an IP. A beacon carries only the device name
/// and port: it is NOT authenticated, so the 6-digit code and the verification
/// number on both screens still decide who you are really talking to.
const int discoveryPort = 48621;

String encodeBeacon(String name, int port) => 'BLINK1|${name.replaceAll('|', ' ')}|$port';

({String name, int port})? decodeBeacon(String s) {
  final p = s.split('|');
  if (p.length != 3 || p[0] != 'BLINK1') return null;
  final port = int.tryParse(p[2]);
  if (port == null || port < 1 || port > 65535) return null;
  final name = p[1].trim();
  if (name.isEmpty || name.length > 48) return null;
  return (name: name, port: port);
}

/// a.b.c.d -> a.b.c.255 (directed broadcast, assuming a /24 like phone hotspots and home Wi-Fi).
String? directedBroadcast(String ip) {
  final m = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.\d{1,3}$').firstMatch(ip);
  return m == null ? null : '${m.group(1)}.${m.group(2)}.${m.group(3)}.255';
}

class FoundDevice {
  final String name;
  final String host;
  final int port;
  final DateTime seen;
  const FoundDevice(this.name, this.host, this.port, this.seen);
}

class DiscoveryAdvertiser {
  RawDatagramSocket? _sock;
  Timer? _timer;

  Future<void> start(String name, int port) async {
    stop();
    try {
      final s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      s.broadcastEnabled = true;
      _sock = s;
      final data = utf8.encode(encodeBeacon(name, port));
      Future<void> beat() async {
        final targets = <String>{'255.255.255.255'};
        try {
          for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
            for (final a in i.addresses) {
              final b = directedBroadcast(a.address);
              if (b != null && !a.isLoopback) targets.add(b);
            }
          }
        } catch (_) {}
        for (final t in targets) {
          try {
            _sock?.send(data, InternetAddress(t), discoveryPort);
          } catch (_) {}
        }
      }

      await beat();
      _timer = Timer.periodic(const Duration(seconds: 1), (_) => beat());
    } catch (e) {
      Diag.log('discovery advertise failed: $e');
    }
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _sock?.close();
    _sock = null;
  }
}

class DiscoveryScanner {
  final ValueNotifier<List<FoundDevice>> devices = ValueNotifier(const []);
  final Map<String, FoundDevice> _found = {};
  RawDatagramSocket? _sock;
  Timer? _prune;

  Future<void> start() async {
    stop();
    try {
      final s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, discoveryPort, reuseAddress: true, reusePort: false);
      _sock = s;
      s.listen((e) {
        if (e != RawSocketEvent.read) return;
        final dg = s.receive();
        if (dg == null) return;
        final b = decodeBeacon(utf8.decode(dg.data, allowMalformed: true));
        if (b == null) return;
        _found[dg.address.address] = FoundDevice(b.name, dg.address.address, b.port, DateTime.now());
        _publish();
      });
      _prune = Timer.periodic(const Duration(seconds: 1), (_) {
        final now = DateTime.now();
        final before = _found.length;
        _found.removeWhere((_, d) => now.difference(d.seen) > const Duration(seconds: 4));
        if (_found.length != before) _publish();
      });
    } catch (e) {
      Diag.log('discovery scan failed: $e');
    }
  }

  void _publish() => devices.value = _found.values.toList()..sort((a, b) => a.name.compareTo(b.name));

  void stop() {
    _prune?.cancel();
    _prune = null;
    _sock?.close();
    _sock = null;
    _found.clear();
    devices.value = const [];
  }
}
