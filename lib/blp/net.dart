import 'dart:io';

/// Best guess of the address the other device should connect to.
/// Prefers Wi-Fi / hotspot interfaces over mobile data.
Future<String?> localIpv4() async {
  final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
  String? fallback;
  for (final i in ifaces) {
    final n = i.name.toLowerCase();
    if (n.contains('rmnet') || n.contains('ccmni') || n.contains('dummy') || n.contains('tun')) continue;
    for (final a in i.addresses) {
      if (a.isLoopback || a.isLinkLocal) continue;
      final wifiLike = n.contains('wlan') || n.contains('wi-fi') || n.contains('wifi') ||
          n.contains('ap') || n.contains('eth') || n.contains('en0');
      if (wifiLike) return a.address;
      fallback ??= a.address;
    }
  }
  return fallback;
}

/// Every usable IPv4 address with its interface name (Wi-Fi / hotspot first), so the
/// user can choose when a device has several networks.
Future<List<({String name, String ip})>> localIpv4All() async {
  final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
  final wifi = <({String name, String ip})>[];
  final other = <({String name, String ip})>[];
  for (final i in ifaces) {
    final n = i.name.toLowerCase();
    if (n.contains('rmnet') || n.contains('ccmni') || n.contains('dummy') || n.contains('tun') ||
        n.contains('vethernet') || n.contains('vmware') || n.contains('virtualbox') || n.contains('loopback')) {
      continue;
    }
    for (final a in i.addresses) {
      if (a.isLoopback || a.isLinkLocal) continue;
      final e = (name: i.name, ip: a.address);
      final wifiLike = n.contains('wlan') || n.contains('wi-fi') || n.contains('wifi') ||
          n.contains('ap') || n.contains('eth') || n.contains('en0');
      (wifiLike ? wifi : other).add(e);
    }
  }
  return [...wifi, ...other];
}
