import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/connection_provider.dart';
import 'api_client.dart';

/// Lets the phone's video player, PDF viewer and image loader open the
/// computer's files.
///
/// They can't reach the computer themselves: libmpv does its own TLS and
/// rejects the self-signed certificate, and Flutter's image loader keeps one
/// `HttpClient`, so it would keep an old pin after pairing again. Instead
/// they ask this server on 127.0.0.1, which forwards each request over a
/// pinned client with the device token. Range requests pass through, so
/// video still streams and seeks. A random token in the path keeps other
/// apps on the phone out.
class MediaProxy {
  MediaProxy._(this._server, this._token, this._target, this._headers) {
    _server.listen(_handle);
  }

  static Future<MediaProxy> start({
    required String Function() target,
    required Map<String, String> Function() headers,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final random = Random.secure();
    final token = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return MediaProxy._(server, token, target, headers);
  }

  final HttpServer _server;
  final String _token;

  /// The computer's current base URL; it can change between requests.
  final String Function() _target;
  final Map<String, String> Function() _headers;

  HttpClient? _client;
  HttpOverrides? _clientOverrides;

  /// The loopback URL for [remoteUrl], one of the computer's URLs.
  String localUrl(String remoteUrl) {
    final base = _target();
    assert(remoteUrl.startsWith(base), '$remoteUrl is not on $base');
    return 'http://127.0.0.1:${_server.port}/$_token'
        '${remoteUrl.substring(base.length)}';
  }

  /// A client with the pin in force now; after pairing again, a new one.
  HttpClient get _pinnedClient {
    final overrides = HttpOverrides.current;
    if (_client == null || !identical(overrides, _clientOverrides)) {
      _client?.close();
      _client = HttpClient();
      _clientOverrides = overrides;
    }
    return _client!;
  }

  static const _forwardedRequestHeaders = [
    HttpHeaders.rangeHeader,
    HttpHeaders.ifRangeHeader,
    HttpHeaders.acceptHeader,
  ];

  static const _forwardedResponseHeaders = [
    HttpHeaders.contentTypeHeader,
    HttpHeaders.contentLengthHeader,
    HttpHeaders.contentRangeHeader,
    HttpHeaders.acceptRangesHeader,
    HttpHeaders.lastModifiedHeader,
    HttpHeaders.etagHeader,
    'content-disposition',
  ];

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    final prefix = '/$_token/';
    final path = request.uri.path;
    if (!path.startsWith(prefix) ||
        (request.method != 'GET' && request.method != 'HEAD')) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    final target = Uri.parse(
      '${_target()}/${path.substring(prefix.length)}',
    ).replace(query: request.uri.hasQuery ? request.uri.query : null);

    HttpClientResponse upstream;
    try {
      final forward = await _pinnedClient.openUrl(request.method, target);
      _headers().forEach(forward.headers.set);
      for (final name in _forwardedRequestHeaders) {
        final value = request.headers.value(name);
        if (value != null) forward.headers.set(name, value);
      }
      upstream = await forward.close();
    } catch (e) {
      debugPrint('Media proxy: $target failed: $e');
      response.statusCode = HttpStatus.badGateway;
      await response.close();
      return;
    }

    response.statusCode = upstream.statusCode;
    for (final name in _forwardedResponseHeaders) {
      final value = upstream.headers.value(name);
      if (value != null) response.headers.set(name, value);
    }
    // The body already has its length; don't let dart:io re-chunk it.
    response.contentLength = upstream.contentLength;
    try {
      await upstream.pipe(response);
    } catch (_) {
      // The player hung up (a seek, or the viewer closed): nothing to do.
    }
  }

  Future<void> close() async {
    _client?.close(force: true);
    await _server.close(force: true);
  }
}

/// The proxy on a phone; null on the desktop, which reaches its own backend.
final mediaProxyProvider = FutureProvider<MediaProxy?>((ref) async {
  if (!ref.watch(remoteClientProvider)) return null;
  final proxy = await MediaProxy.start(
    target: () => ref.read(backendBaseUrlProvider),
    headers: () => ref.read(apiClientProvider).authHeaders,
  );
  ref.onDispose(proxy.close);
  return proxy;
});
