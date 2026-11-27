import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/capture.dart';

/// The photo library and camera; tests replace it, since they're plugins.
final mediaCaptureProvider = Provider<MediaCapture>(
  (ref) => const MediaCapture(),
);

/// A new recorder for each recording; tests replace it.
final lectureRecorderProvider = Provider.autoDispose<LectureRecorder>((ref) {
  final recorder = LectureRecorder();
  ref.onDispose(recorder.dispose);
  return recorder;
});

/// Something another app shared with Hypatia: a file (copied into the app's
/// cache), or text such as a link.
class SharedItem {
  const SharedItem.file(String this.path) : text = null;
  const SharedItem.text(String this.text) : path = null;

  final String? path;
  final String? text;
}

/// Shared items waiting for the user to pick a Class. Set from the share
/// intent in `main()`; the home screen asks where they go.
final pendingShareProvider = StateProvider<List<SharedItem>?>((ref) => null);
