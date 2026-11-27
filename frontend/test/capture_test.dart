import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/models/hypatia_class.dart';
import 'package:frontend/providers/capture_provider.dart';
import 'package:frontend/providers/class_provider.dart';
import 'package:frontend/providers/layout_provider.dart';
import 'package:frontend/providers/upload_provider.dart';
import 'package:frontend/services/capture.dart';
import 'package:frontend/widgets/capture/share_dialog.dart';
import 'package:frontend/widgets/sidebar/add_file_button.dart';

/// Records uploads instead of sending them.
class _Uploads extends UploadProgressNotifier {
  final calls = <(List<String>, String?)>[];

  @override
  Future<void> uploadFiles(List<String> paths, {String? classId}) async =>
      calls.add((paths, classId));
}

class _Capture extends MediaCapture {
  _Capture(this.photos, this.camera);

  final List<String> photos;
  final String? camera;

  @override
  Future<List<String>> pickPhotos() async => photos;

  @override
  Future<String?> takePhoto() async => camera;
}

class _Recorder implements LectureRecorder {
  _Recorder(this.output, {this.allowed = true});

  final String output;
  final bool allowed;
  final levelsOut = StreamController<double>.broadcast();
  final calls = <String>[];

  @override
  Future<bool> hasPermission() async => allowed;

  @override
  Future<void> start(String path) async => calls.add('start');

  @override
  Future<void> pause() async => calls.add('pause');

  @override
  Future<void> resume() async => calls.add('resume');

  @override
  Future<String?> stop() async {
    calls.add('stop');
    return output;
  }

  @override
  Future<void> cancel() async => calls.add('cancel');

  @override
  Stream<double> levels() => levelsOut.stream;

  @override
  Future<void> dispose() => levelsOut.close();
}

class _Classes extends ClassListNotifier {
  @override
  Future<List<HypatiaClass>> build() async => [
    for (final (id, name) in [('c1', 'Biology'), ('c2', 'History')])
      HypatiaClass(
        id: id,
        name: name,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      ),
  ];
}

String _tempFile(String name, [String content = 'x']) {
  final dir = Directory.systemTemp.createTempSync('capture-test');
  addTearDown(() => dir.deleteSync(recursive: true));
  final file = File('${dir.path}${Platform.pathSeparator}$name')
    ..writeAsStringSync(content);
  return file.path;
}

String _name(String path) => path.split(RegExp(r'[/\\]')).last;

void main() {
  test('captured files get readable names, numbered when several', () {
    final at = DateTime(2026, 11, 27, 14, 3, 5);
    expect(captureName('Photo', at, 'jpg'), 'Photo 2026-11-27 14.03.05.jpg');
    expect(
      captureName('Photo', at, 'jpg', number: 2),
      'Photo 2026-11-27 14.03.05 (2).jpg',
    );
    expect(captureName('Recording', at, 'm4a'), endsWith('.m4a'));
  });

  test('a file is staged under its new name; text becomes a note', () async {
    final source = _tempFile('scaled_3F2A.jpg', 'pixels');
    final staged = await stageForUpload(source, 'Photo 1.jpg');
    expect(_name(staged), 'Photo 1.jpg');
    expect(await File(staged).readAsString(), 'pixels');

    final note = await stageTextForUpload('https://example.com', 'n.md');
    expect(await File(note).readAsString(), 'https://example.com');
  });

  group('adding sources on a phone', () {
    late _Uploads uploads;

    Future<ProviderContainer> pump(
      WidgetTester tester, {
      MediaCapture capture = const MediaCapture(),
      LectureRecorder? recorder,
    }) async {
      uploads = _Uploads();
      final container = ProviderContainer(
        overrides: [
          uploadProgressProvider.overrideWith(() => uploads),
          mediaCaptureProvider.overrideWithValue(capture),
          if (recorder != null)
            lectureRecorderProvider.overrideWith((ref) => recorder),
        ],
      );
      addTearDown(container.dispose);
      container.read(currentClassIdProvider.notifier).state = 'c1';
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(body: Center(child: AddFileButton())),
          ),
        ),
      );
      return container;
    }

    /// Lets the file copies before an upload finish. The copies run on real
    /// I/O, and finish in the test's fake zone, so both have to move.
    Future<void> untilUploaded(WidgetTester tester) async {
      for (var i = 0; i < 100 && uploads.calls.isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
    }

    Future<void> choose(WidgetTester tester, String option) async {
      await tester.tap(find.text('Add Files'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(option));
      await tester.pumpAndSettle();
    }

    testWidgets('offers files, photos, the camera and recording', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(find.text('Add Files'));
      await tester.pumpAndSettle();
      for (final option in [
        'Choose files',
        'Photos',
        'Take a photo',
        'Record a lecture',
      ]) {
        expect(find.text(option), findsOneWidget);
      }
      // Photos are read by OCR, so the options say what reads well.
      expect(find.textContaining('neat handwriting'), findsNWidgets(2));
    });

    testWidgets('a photo taken is uploaded under a readable name', (
      tester,
    ) async {
      final shot = _tempFile('scaled_3F2A.jpg');
      await pump(tester, capture: _Capture(const [], shot));
      await choose(tester, 'Take a photo');
      await untilUploaded(tester);

      final (paths, _) = uploads.calls.single;
      expect(_name(paths.single), matches(r'^Photo \d{4}-\d\d-\d\d .*\.jpg$'));
    });

    testWidgets('several photos are numbered; a format Hypatia can\'t read is '
        'skipped and said', (tester) async {
      final photos = [
        _tempFile('a.jpg'),
        _tempFile('b.jpg'),
        _tempFile('c.heic'),
      ];
      await pump(tester, capture: _Capture(photos, null));
      await choose(tester, 'Photos');
      await untilUploaded(tester);
      await tester.pump();

      final (paths, _) = uploads.calls.single;
      expect(paths.map(_name), [
        matches(r'^Photo .*\d\.jpg$'),
        matches(r'^Photo .* \(2\)\.jpg$'),
      ]);
      expect(find.textContaining("can't read"), findsOneWidget);
    });

    testWidgets('a lecture is recorded, paused, and added when stopped', (
      tester,
    ) async {
      final recorder = _Recorder(_tempFile('recording.m4a'));
      await pump(tester, recorder: recorder);
      await choose(tester, 'Record a lecture');
      expect(find.text('Record a lecture'), findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(find.text('Start recording'));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(find.text('Recording'), findsOneWidget);

      await tester.tap(find.text('Pause'));
      await tester.pump();
      expect(find.text('Paused'), findsOneWidget);
      await tester.tap(find.text('Resume'));
      await tester.pump();

      await tester.tap(find.text('Stop and add'));
      await tester.pumpAndSettle();
      await untilUploaded(tester);
      expect(recorder.calls, ['start', 'pause', 'resume', 'stop']);
      final (paths, _) = uploads.calls.single;
      expect(_name(paths.single), matches(r'^Recording .*\.m4a$'));
    });

    testWidgets('leaving mid-recording asks, and discarding uploads nothing', (
      tester,
    ) async {
      final recorder = _Recorder('unused');
      await pump(tester, recorder: recorder);
      await choose(tester, 'Record a lecture');
      await tester.runAsync(() async {
        await tester.tap(find.text('Start recording'));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();

      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Discard this recording?'), findsOneWidget);
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();

      expect(recorder.calls, ['start', 'cancel']);
      expect(uploads.calls, isEmpty);
      expect(find.text('Start recording'), findsNothing);
    });

    testWidgets('without the microphone it explains, and records nothing', (
      tester,
    ) async {
      final recorder = _Recorder('unused', allowed: false);
      await pump(tester, recorder: recorder);
      await choose(tester, 'Record a lecture');
      expect(find.textContaining("can't use the microphone"), findsOneWidget);
      expect(find.text('Start recording'), findsNothing);
    });
  });

  testWidgets('shared files go to the class picked, text becomes a note, and '
      'unreadable files are named', (tester) async {
    final uploads = _Uploads();
    final container = ProviderContainer(
      overrides: [
        uploadProgressProvider.overrideWith(() => uploads),
        classListProvider.overrideWith(_Classes.new),
      ],
    );
    addTearDown(container.dispose);
    container.read(currentClassIdProvider.notifier).state = 'c1';
    final pdf = _tempFile('Lecture 3.pdf');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showShareDialog(context, [
                SharedItem.file(pdf),
                const SharedItem.file('/cache/archive.zip'),
                const SharedItem.text('https://example.com/notes'),
              ]),
              child: const Text('share'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('share'));
    await tester.pumpAndSettle();

    expect(find.text('Lecture 3.pdf'), findsOneWidget);
    expect(find.text('Saved as a note'), findsOneWidget);
    expect(find.textContaining("can't read archive.zip"), findsOneWidget);

    await tester.tap(find.text('Biology'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('History').last);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Add 2'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();

    final (paths, classId) = uploads.calls.single;
    expect(classId, 'c2');
    expect(paths.map(_name), [
      'Lecture 3.pdf',
      matches(r'^Shared note .*\.md$'),
    ]);
    expect(container.read(currentClassIdProvider), 'c2');
    expect(container.read(compactDestinationProvider), HomeDestination.sources);
  });
}
