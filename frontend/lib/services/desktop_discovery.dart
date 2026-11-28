import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:multicast_dns/multicast_dns.dart';

/// The mDNS service the computer advertises while remote access is on
/// (`backend/app/services/discovery.py`).
const hypatiaServiceType = '_hypatia._tcp.local';

/// The computer puts this many hex characters of its certificate's SHA-256
/// in the TXT record, as `fp=...`.
const fingerprintIdLength = 16;

String fingerprintId(String certSha256) =>
    certSha256.toLowerCase().substring(0, fingerprintIdLength);

/// Looks on the local network for the computer with this certificate and
/// returns its HTTPS URLs, or none. Used when none of the stored addresses
/// answer: the laptop has probably moved to another network.
///
/// Only the fingerprint ID is checked here; the connection then pins the
/// whole certificate, so an advertiser copying the ID gets nowhere.
typedef DesktopDiscovery = Future<List<String>> Function(String certSha256);

final desktopDiscoveryProvider = Provider<DesktopDiscovery>(
  (ref) => !kIsWeb && (Platform.isAndroid || Platform.isIOS)
      ? discoverDesktop
      : (_) async => const [],
);

/// Android drops multicast packets unless an app holds a multicast lock.
const _multicast = MethodChannel('hypatia/multicast');

Future<void> _multicastLock(bool hold) async {
  if (kIsWeb || !Platform.isAndroid) return;
  try {
    await _multicast.invokeMethod<void>(hold ? 'acquire' : 'release');
  } on PlatformException catch (e) {
    debugPrint('Multicast lock: $e');
  }
}

Future<RawDatagramSocket> _bind(
  dynamic host,
  int port, {
  bool reuseAddress = true,
  bool reusePort = false,
  int ttl = 255,
}) => RawDatagramSocket.bind(
  host,
  port,
  reuseAddress: true,
  // Windows has no SO_REUSEPORT and throws if asked.
  reusePort: !Platform.isWindows && reusePort,
  ttl: ttl,
);

/// The interfaces that can join the mDNS group. One that can't (a VPN tunnel
/// such as Tailscale's, a virtual adapter) would make the whole start fail.
Future<Iterable<NetworkInterface>> _multicastInterfaces(
  InternetAddressType type,
) async {
  final usable = <NetworkInterface>[];
  for (final interface in await NetworkInterface.list(type: type)) {
    RawDatagramSocket? probe;
    try {
      probe = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      probe.joinMulticast(InternetAddress('224.0.0.251'), interface);
      usable.add(interface);
    } on SocketException {
      // Skip it.
    } finally {
      probe?.close();
    }
  }
  return usable;
}

Future<List<String>> discoverDesktop(
  String certSha256, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final wanted = 'fp=${fingerprintId(certSha256)}';
  final client = MDnsClient(rawDatagramSocketFactory: _bind);
  final urls = <String>{};
  await _multicastLock(true);
  try {
    await client.start(interfacesFactory: _multicastInterfaces);
    final services = await client
        .lookup<PtrResourceRecord>(
          ResourceRecordQuery.serverPointer(hypatiaServiceType),
          timeout: timeout,
        )
        .toList();
    for (final ptr in services.map((p) => p.domainName).toSet()) {
      final txt = await client
          .lookup<TxtResourceRecord>(
            ResourceRecordQuery.text(ptr),
            timeout: timeout,
          )
          .toList();
      if (!txt.any((t) => t.text.split('\n').contains(wanted))) continue;
      final targets = await client
          .lookup<SrvResourceRecord>(
            ResourceRecordQuery.service(ptr),
            timeout: timeout,
          )
          .toList();
      for (final srv in targets) {
        final ips = await client
            .lookup<IPAddressResourceRecord>(
              ResourceRecordQuery.addressIPv4(srv.target),
              timeout: timeout,
            )
            .toList();
        for (final ip in ips) {
          urls.add('https://${ip.address.address}:${srv.port}');
        }
      }
    }
  } on SocketException catch (e) {
    // No multicast here (no Wi-Fi, or a network that blocks it).
    debugPrint('mDNS discovery failed: $e');
  } finally {
    client.stop();
    await _multicastLock(false);
  }
  return urls.toList();
}
