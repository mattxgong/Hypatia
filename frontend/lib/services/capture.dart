import 'dart:async';
import 'dart:io';

import 'package:image_picker/image_picker.dart';
import 'package:record/record.dart';

// Capturing sources on a phone: photos, the camera, and recorded audio. The
// files are uploaded like any picked file.

String _two(int n) => n.toString().padLeft(2, '0');

/// A name for a captured file, unique to the second, e.g.
/// "Photo 2026-11-27 14.32.05.jpg". Uploads need unique names per Class, and
/// the plugins' own names ("scaled_3F2A….jpg") mean nothing in Sources.
/// Several captured at once get a [number] (2 and up shown).
String captureName(
  String kind,
  DateTime at,
  String extension, {
  int number = 1,
}) =>
    '$kind ${at.year}-${_two(at.month)}-${_two(at.day)} '
    '${_two(at.hour)}.${_two(at.minute)}.${_two(at.second)}'
    '${number > 1 ? ' ($number)' : ''}.$extension';

/// A copy of [path] named [name], in a folder of its own in the temp
/// directory, since the upload takes its file name from the path.
Future<String> stageForUpload(String path, String name) async {
  final folder = await Directory.systemTemp.createTemp('hypatia-upload-');
  return (await File(
    path,
  ).copy('${folder.path}${Platform.pathSeparator}$name')).path;
}

/// Writes [text] (shared from another app) to a Markdown file named [name].
Future<String> stageTextForUpload(String text, String name) async {
  final folder = await Directory.systemTemp.createTemp('hypatia-upload-');
  final file = File('${folder.path}${Platform.pathSeparator}$name');
  await file.writeAsString(text);
  return file.path;
}

/// The photo library and the camera. Photos come back as JPEG, at most
/// 2500 px on the long edge, which is what OCR works on anyway.
class MediaCapture {
  const MediaCapture();

  static final _picker = ImagePicker();

  Future<List<String>> pickPhotos() async => [
    for (final photo in await _picker.pickMultiImage(
      maxWidth: 2500,
      maxHeight: 2500,
      imageQuality: 90,
    ))
      photo.path,
  ];

  Future<String?> takePhoto() async => (await _picker.pickImage(
    source: ImageSource.camera,
    maxWidth: 2500,
    maxHeight: 2500,
    imageQuality: 90,
  ))?.path;
}

/// Records a lecture to an AAC `.m4a` file, which the desktop transcribes.
abstract class LectureRecorder {
  factory LectureRecorder() = _DeviceRecorder;

  /// Asks for the microphone if needed; whether recording may start.
  Future<bool> hasPermission();

  Future<void> start(String path);

  Future<void> pause();

  Future<void> resume();

  /// The file's path once it's finished.
  Future<String?> stop();

  /// Drops the recording.
  Future<void> cancel();

  /// Loudness in dBFS (0 is the loudest), for a level meter.
  Stream<double> levels();

  Future<void> dispose();
}

/// The `record` plugin. Mono at 64 kbit/s: about 30 MB an hour, plenty for
/// speech.
class _DeviceRecorder implements LectureRecorder {
  final _recorder = AudioRecorder();

  @override
  Future<bool> hasPermission() => _recorder.hasPermission();

  @override
  Future<void> start(String path) => _recorder.start(
    const RecordConfig(bitRate: 64000, numChannels: 1),
    path: path,
  );

  @override
  Future<void> pause() => _recorder.pause();

  @override
  Future<void> resume() => _recorder.resume();

  @override
  Future<String?> stop() => _recorder.stop();

  @override
  Future<void> cancel() => _recorder.cancel();

  @override
  Stream<double> levels() => _recorder
      .onAmplitudeChanged(const Duration(milliseconds: 200))
      .map((a) => a.current);

  @override
  Future<void> dispose() => _recorder.dispose();
}
