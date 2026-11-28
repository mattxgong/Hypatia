import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/models/hypatia_class.dart';
import 'package:frontend/models/task_status.dart';
import 'package:frontend/providers/capture_provider.dart';
import 'package:frontend/providers/class_provider.dart';
import 'package:frontend/providers/task_provider.dart';
import 'package:frontend/providers/upload_provider.dart';
import 'package:frontend/services/api_client.dart';
import 'package:frontend/services/media_proxy.dart';
import 'package:frontend/services/mobile_uploads.dart';
import 'package:frontend/widgets/capture/share_dialog.dart';
import 'package:frontend/widgets/common/activity_status.dart';

/// Records what the Android service would have been told.
class _KeepAlive extends UploadKeepAlive {
  final calls = <String>[];

  @override
  Future<void> start(String text) async => calls.add('start $text');

  @override
  Future<void> update(String text, double progress) async =>
      calls.add('update $text ${(progress * 100).round()}');

  @override
  Future<void> stop() async => calls.add('stop');
}

class _Api extends ApiClient {
  _Api({this.fail = false}) : super(baseUrl: 'http://test');

  final bool fail;

  @override
  Future<List<Map<String, dynamic>>> uploadFiles(
    String classId,
    List<String> filePaths, {
    void Function(int sent, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    // Several callbacks per percent, as Dio sends them.
    for (final sent in [10, 12, 50, 51, 100]) {
      onProgress?.call(sent, 100);
    }
    if (fail) throw ApiException(statusCode: 500, detail: 'Disk full');
    return [];
  }
}

/// Records uploads instead of sending them.
class _Uploads extends UploadProgressNotifier {
  final calls = <(List<String>, String?)>[];

  @override
  Future<void> uploadFiles(List<String> paths, {String? classId}) async =>
      calls.add((paths, classId));

  void show(UploadState upload) => state = upload;
}

class _Classes extends ClassListNotifier {
  @override
  Future<List<HypatiaClass>> build() async => [
    HypatiaClass(
      id: 'c1',
      name: 'Biology',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    ),
  ];
}

class _NoTasks extends TaskListNotifier {
  @override
  TaskListState build() => const TaskListState(tasks: <TaskStatus>[]);

  @override
  Future<void> fetchTasks() async {}
}

String _tempFile(String name, {int size = 1}) {
  final dir = Directory.systemTemp.createTempSync('mobile-uploads');
  addTearDown(() => dir.deleteSync(recursive: true));
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  // Sparse, so a large file costs nothing to make.
  file.openSync(mode: FileMode.write)
    ..truncateSync(size)
    ..closeSync();
  return file.path;
}

void main() {
  group('keeping an upload alive', () {
    Future<_KeepAlive> upload({required bool fail}) async {
      final keepAlive = _KeepAlive();
      final container = ProviderContainer(
        overrides: [
          apiClientProvider.overrideWithValue(_Api(fail: fail)),
          uploadKeepAliveProvider.overrideWithValue(keepAlive),
        ],
      );
      addTearDown(container.dispose);
      await container.read(uploadProgressProvider.notifier).uploadFiles([
        _tempFile('Lecture 3.mp4'),
      ], classId: 'c1');
      return keepAlive;
    }

    test('the service starts, shows whole percents, and stops', () async {
      final keepAlive = await upload(fail: false);
      expect(keepAlive.calls, [
        'start Lecture 3.mp4',
        'update Lecture 3.mp4 10',
        'update Lecture 3.mp4 12',
        'update Lecture 3.mp4 50',
        'update Lecture 3.mp4 51',
        'update Lecture 3.mp4 100',
        'stop',
      ]);
    });

    test('it stops when the upload fails too', () async {
      final keepAlive = await upload(fail: true);
      expect(keepAlive.calls.last, 'stop');
    });
  });

  test('sizes read the way people say them', () {
    expect(formatBytes(320 * 1000 * 1000), '320 MB');
    expect(formatBytes(1400 * 1000 * 1000), '1.4 GB');
    expect(formatBytes(1500), '2 KB');
  });

  testWidgets('a large upload on mobile data asks first', (tester) async {
    final uploads = _Uploads();
    var onMobileData = true;
    final container = ProviderContainer(
      overrides: [
        uploadProgressProvider.overrideWith(() => uploads),
        classListProvider.overrideWith(_Classes.new),
        onMobileDataProvider.overrideWithValue(() async => onMobileData),
      ],
    );
    addTearDown(container.dispose);
    container.read(currentClassIdProvider.notifier).state = 'c1';
    final video = _tempFile('Lecture 3.mp4', size: 320 * 1000 * 1000);
    final notes = _tempFile('notes.pdf');

    Future<void> share(List<String> paths) async {
      await tester.tap(find.text('share'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
    }

    late List<String> shared;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showShareDialog(context, [
                for (final path in shared) SharedItem.file(path),
              ]),
              child: const Text('share'),
            ),
          ),
        ),
      ),
    );

    // Saying no leaves the share dialog open, with nothing sent.
    shared = [video];
    await share(shared);
    expect(find.text('Upload over mobile data?'), findsOneWidget);
    expect(find.textContaining('320 MB'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(uploads.calls, isEmpty);
    expect(find.text('Add to Hypatia'), findsOneWidget);

    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Upload'));
    await tester.pumpAndSettle();
    expect(uploads.calls.single.$1, [video]);
    expect(find.text('Add to Hypatia'), findsNothing);

    // Small files, or Wi-Fi, don't ask.
    shared = [notes];
    await share(shared);
    onMobileData = false;
    shared = [video];
    await share(shared);
    expect(find.text('Upload over mobile data?'), findsNothing);
    expect(uploads.calls, hasLength(3));
  });

  testWidgets('the top bar shows an upload under way', (tester) async {
    final uploads = _Uploads();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          uploadProgressProvider.overrideWith(() => uploads),
          taskListProvider.overrideWith(_NoTasks.new),
        ],
        child: const MaterialApp(
          home: Scaffold(body: ActivityStatus(showIdleTitle: false)),
        ),
      ),
    );
    uploads.show(
      const UploadState(
        status: UploadStatus.uploading,
        currentFileName: 'Lecture 3.mp4',
        progress: 0.42,
        filesTotal: 1,
      ),
    );
    await tester.pump();
    expect(find.text('Uploading Lecture 3.mp4 · 42%'), findsOneWidget);
  });

  group('the media proxy', () {
    late HttpServer computer;
    late MediaProxy proxy;
    late HttpClient client;
    final seen = <HttpHeaders>[];
    const body = 'pretend video bytes';

    HttpOverrides? testOverrides;

    setUp(() async {
      // The test binding answers every HttpClient with 400; these need real
      // loopback sockets.
      testOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      seen.clear();
      computer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      computer.listen((request) async {
        seen.add(request.headers);
        final range = request.headers.value(HttpHeaders.rangeHeader);
        final response = request.response
          ..headers.contentType = ContentType('video', 'mp4');
        if (range == 'bytes=8-12') {
          response
            ..statusCode = HttpStatus.partialContent
            ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 8-12/19')
            ..write(body.substring(8, 13));
        } else {
          response.write(body);
        }
        await response.close();
      });
      final origin = 'http://127.0.0.1:${computer.port}';
      proxy = await MediaProxy.start(
        target: () => origin,
        headers: () => {'Authorization': 'Bearer device-token'},
      );
      client = HttpClient();
    });

    tearDown(() async {
      HttpOverrides.global = testOverrides;
      client.close(force: true);
      await proxy.close();
      await computer.close(force: true);
    });

    String remote(String path) => 'http://127.0.0.1:${computer.port}$path';

    Future<HttpClientResponse> get(String url, {String? range}) async {
      final request = await client.getUrl(Uri.parse(url));
      if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
      return request.close();
    }

    test('forwards with the device token, and passes ranges through', () async {
      final url = proxy.localUrl(remote('/api/classes/c1/files/f1/raw?x=1'));
      expect(url, startsWith('http://127.0.0.1:'));
      expect(url, isNot(contains('${computer.port}')));

      final whole = await get(url);
      expect(whole.statusCode, 200);
      expect(await whole.transform(utf8.decoder).join(), body);
      expect(seen.last.value('authorization'), 'Bearer device-token');

      final part = await get(url, range: 'bytes=8-12');
      expect(part.statusCode, 206);
      expect(
        part.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 8-12/19',
      );
      expect(part.headers.contentType?.mimeType, 'video/mp4');
      expect(await part.transform(utf8.decoder).join(), 'video');
    });

    test('refuses requests without its token', () async {
      final url = proxy.localUrl(remote('/api/classes/c1/files/f1/raw'));
      final port = Uri.parse(url).port;
      final response = await get('http://127.0.0.1:$port/api/classes/c1');
      expect(response.statusCode, 404);
      await response.drain<void>();
      expect(seen, isEmpty);
    });

    test('says so when the computer is unreachable', () async {
      final url = proxy.localUrl(remote('/api/classes/c1/files/f1/raw'));
      await computer.close(force: true);
      final response = await get(url);
      expect(response.statusCode, 502);
      await response.drain<void>();
    });
  });
}
