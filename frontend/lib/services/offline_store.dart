import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// JSON kept on the phone for when its desktop is out of reach: the last
/// response to each study and wiki read, and the reviews and quiz attempts
/// waiting to be sent.
abstract class OfflineStore {
  Future<Object?> read(String key);
  Future<void> write(String key, Object? value);
}

/// In memory: the desktop app (its backend is always there) and tests.
class MemoryOfflineStore implements OfflineStore {
  final entries = <String, Object?>{};

  @override
  Future<Object?> read(String key) async => entries[key];

  @override
  Future<void> write(String key, Object? value) async => entries[key] = value;
}

/// One file per key under [directory] (the app's support directory, which
/// the OS doesn't clear the way it may clear caches).
class FileOfflineStore implements OfflineStore {
  FileOfflineStore(this.directory);

  final Directory directory;

  File _file(String key) => File(
    '${directory.path}${Platform.pathSeparator}'
    '${sha1.convert(utf8.encode(key))}.json',
  );

  @override
  Future<Object?> read(String key) async {
    final file = _file(key);
    if (!await file.exists()) return null;
    try {
      return jsonDecode(await file.readAsString());
    } on FormatException {
      return null; // Cut short by a crash mid-write; the next write replaces it.
    }
  }

  @override
  Future<void> write(String key, Object? value) async {
    await directory.create(recursive: true);
    final file = _file(key);
    // Written aside, then renamed over: a crash never leaves half a queue.
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(jsonEncode(value), flush: true);
    await temp.rename(file.path);
  }
}

/// Replaced in `main()` on a phone with a [FileOfflineStore].
final offlineStoreProvider = Provider<OfflineStore>(
  (ref) => MemoryOfflineStore(),
);

/// The cache key of a GET: its path and query, whatever address it went to.
String offlineCacheKey(Uri uri) =>
    'GET ${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}';

final _cacheable = RegExp(
  r'^/api/classes(/[^/]+(/(files|wiki/tree|wiki/index|wiki/pages/.+|'
  r'chat/history|decks|decks/[^/]+/cards|quizzes|quizzes/[^/]+))?)?$',
);

/// Whether a GET of [path] is kept for offline use: the class list, and each
/// class's files, wiki, chat history, decks, cards and quizzes. Due cards
/// aren't: offline they're worked out from the cards, which stay current as
/// time passes (see `dueCardsOffline`).
bool isOfflineCacheable(String path) => _cacheable.hasMatch(path);
