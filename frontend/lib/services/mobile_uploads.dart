import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../utils/platform.dart';

/// Keeps an upload going while Hypatia is in the background or the screen is
/// off. On Android that's `UploadService`: a foreground service with an
/// "Uploading" notification and a wake lock. The upload stays in Dart, on the
/// connection that pins the computer's certificate. Elsewhere it does nothing.
class UploadKeepAlive {
  const UploadKeepAlive();

  Future<void> start(String text) async {}

  /// [progress] is 0 to 1.
  Future<void> update(String text, double progress) async {}

  Future<void> stop() async {}
}

class _AndroidUploadKeepAlive extends UploadKeepAlive {
  static const _channel = MethodChannel('hypatia/upload_service');

  Future<void> _call(String method, Map<String, Object> args) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on PlatformException catch (e) {
      // Without it the upload still runs, just not reliably in the background.
      debugPrint('Upload keep-alive $method failed: $e');
    }
  }

  @override
  Future<void> start(String text) => _call('start', {'text': text});

  @override
  Future<void> update(String text, double progress) =>
      _call('update', {'text': text, 'progress': (progress * 100).round()});

  @override
  Future<void> stop() => _call('stop', {});
}

final uploadKeepAliveProvider = Provider<UploadKeepAlive>(
  (ref) => !kIsWeb && Platform.isAndroid
      ? _AndroidUploadKeepAlive()
      : const UploadKeepAlive(),
);

/// Whether the phone is on mobile data (and not also on Wi-Fi or a wired
/// connection). A VPN such as Tailscale shows up alongside the real network.
final onMobileDataProvider = Provider<Future<bool> Function()>((ref) {
  if (isDesktop || kIsWeb) return () async => false;
  return () async {
    try {
      final kinds = await Connectivity().checkConnectivity();
      return kinds.contains(ConnectivityResult.mobile) &&
          !kinds.contains(ConnectivityResult.wifi) &&
          !kinds.contains(ConnectivityResult.ethernet);
    } on MissingPluginException {
      return false;
    }
  };
});

/// Uploads at least this large ask first on mobile data.
const mobileDataWarningBytes = 50 * 1000 * 1000;

/// "320 MB", "1.4 GB".
String formatBytes(int bytes) {
  if (bytes >= 1000 * 1000 * 1000) {
    return '${(bytes / 1e9).toStringAsFixed(1)} GB';
  }
  if (bytes >= 1000 * 1000) return '${(bytes / 1e6).round()} MB';
  return '${(bytes / 1000).ceil()} KB';
}
