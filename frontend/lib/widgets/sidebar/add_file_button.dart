import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../config/theme.dart';
import '../../providers/capture_provider.dart';
import '../../providers/class_provider.dart';
import '../../providers/upload_provider.dart';
import '../../services/capture.dart';
import '../../services/mobile_uploads.dart';
import '../../utils/platform.dart';
import '../capture/record_screen.dart';
import '../common/action_menu.dart';

const allowedExtensions = [
  'pdf',
  'docx',
  'pptx',
  'xlsx',
  'csv',
  'txt',
  'md',
  'mp4',
  'avi',
  'mov',
  'mkv',
  'mp3',
  'wav',
  'm4a',
  'png',
  'jpg',
  'jpeg',
  'gif',
  'webp',
];

class AddFileButton extends ConsumerWidget {
  const AddFileButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final uploadState = ref.watch(uploadProgressProvider);

    ref.listen(uploadProgressProvider, (prev, next) {
      if (next.status == UploadStatus.complete) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${next.filesTotal} file(s) uploaded'),
            duration: const Duration(seconds: 2),
          ),
        );
        Future.delayed(const Duration(seconds: 1), () {
          ref.read(uploadProgressProvider.notifier).reset();
        });
      } else if (next.status == UploadStatus.error) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Upload failed: ${next.errorMessage}'),
            // A SnackBar with an action otherwise stays until dismissed,
            // holding up every notice after it.
            persist: false,
            duration: const Duration(seconds: 8),
            action: SnackBarAction(
              label: 'Retry',
              onPressed: () =>
                  ref.read(uploadProgressProvider.notifier).retry(),
            ),
          ),
        );
      }
    });

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (uploadState.status == UploadStatus.uploading)
          _UploadProgressIndicator(state: uploadState, ref: ref),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: uploadState.status == UploadStatus.uploading
                ? null
                : () => addSources(context, ref),
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Add Files'),
          ),
        ),
      ],
    );
  }
}

enum _Source { files, photos, camera, recording }

/// Adds sources to the open Class. The desktop picks files; a phone or tablet
/// can also add photos, take one, or record a lecture.
Future<void> addSources(BuildContext context, WidgetRef ref) async {
  if (isDesktop) return pickAndUploadFiles(context, ref);
  final box = context.findRenderObject() as RenderBox?;
  final source = await showActionMenu<_Source>(
    context,
    title: 'Add to this class',
    position: box == null
        ? Offset.zero
        : box.localToGlobal(box.size.center(Offset.zero)),
    items: const [
      ActionMenuItem(
        value: _Source.files,
        icon: Icons.attach_file,
        label: 'Choose files',
      ),
      ActionMenuItem(
        value: _Source.photos,
        icon: Icons.photo_library_outlined,
        label: 'Photos',
        detail: _photoHint,
      ),
      ActionMenuItem(
        value: _Source.camera,
        icon: Icons.photo_camera_outlined,
        label: 'Take a photo',
        detail: _photoHint,
      ),
      ActionMenuItem(
        value: _Source.recording,
        icon: Icons.mic_none,
        label: 'Record a lecture',
      ),
    ],
  );
  if (source == null || !context.mounted) return;
  final capture = ref.read(mediaCaptureProvider);
  final now = DateTime.now();
  switch (source) {
    case _Source.files:
      await pickAndUploadFiles(context, ref);
    case _Source.photos:
      final photos = await capture.pickPhotos();
      if (!context.mounted) return;
      await _uploadCaptured(context, ref, [
        for (final (i, path) in photos.indexed)
          (path, captureName('Photo', now, _extension(path), number: i + 1)),
      ]);
    case _Source.camera:
      final photo = await capture.takePhoto();
      if (photo != null && context.mounted) {
        await _uploadCaptured(context, ref, [
          (photo, captureName('Photo', now, _extension(photo))),
        ]);
      }
    case _Source.recording:
      final recording = await recordLecture(context);
      if (recording != null && context.mounted) {
        await _uploadCaptured(context, ref, [
          (recording, captureName('Recording', now, 'm4a')),
        ]);
      }
  }
}

/// Photos become sources through OCR on the computer.
const _photoHint =
    'Hypatia reads the text. Printed text and neat handwriting work best.';

String _extension(String path) => path.split('.').last.toLowerCase();

/// Renames captured files and uploads them; a format the desktop can't read
/// (HEIC, say) is reported instead.
Future<void> _uploadCaptured(
  BuildContext context,
  WidgetRef ref,
  List<(String path, String name)> files,
) async {
  final supported = [
    for (final f in files)
      if (allowedExtensions.contains(_extension(f.$2))) f,
  ];
  if (supported.length < files.length && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text("Skipped a photo in a format Hypatia can't read."),
      ),
    );
  }
  if (supported.isEmpty) return;
  final staged = [
    for (final (path, name) in supported) await stageForUpload(path, name),
  ];
  if (context.mounted) await startUpload(context, ref, staged);
}

/// Starts uploading [paths] to [classId] (the open Class by default). A large
/// upload on mobile data asks first. Returns false if the user said no.
Future<bool> startUpload(
  BuildContext context,
  WidgetRef ref,
  List<String> paths, {
  String? classId,
}) async {
  var total = 0;
  for (final path in paths) {
    try {
      total += File(path).lengthSync();
    } on FileSystemException {
      // The upload reports a file it can't read.
    }
  }
  if (total >= mobileDataWarningBytes &&
      await ref.read(onMobileDataProvider)()) {
    if (!context.mounted) return false;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Upload over mobile data?'),
        content: Text(
          "This is ${formatBytes(total)}, and the phone isn't on Wi-Fi.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Upload'),
          ),
        ],
      ),
    );
    if (go != true) return false;
  }
  unawaited(
    ref
        .read(uploadProgressProvider.notifier)
        .uploadFiles(paths, classId: classId),
  );
  return true;
}

Future<void> pickAndUploadFiles(BuildContext context, WidgetRef ref) async {
  final classId = ref.read(currentClassIdProvider);
  if (classId == null || !context.mounted) return;

  final files = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: allowedExtensions,
  );

  if (files.isEmpty || !context.mounted) return;

  final paths = files
      .where((PlatformFile file) => file.path != null)
      .map((PlatformFile file) => file.path!)
      .toList();

  if (paths.isEmpty || !context.mounted) return;
  await startUpload(context, ref, paths);
}

class _UploadProgressIndicator extends StatelessWidget {
  const _UploadProgressIndicator({required this.state, required this.ref});

  final UploadState state;
  final WidgetRef ref;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final percent = (state.progress * 100).toInt();

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  state.currentFileName,
                  style: theme.textTheme.labelSmall,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text('$percent%', style: theme.textTheme.labelSmall),
              const SizedBox(width: 4),
              IconButton(
                icon: const Icon(Icons.close, size: 16),
                onPressed: () =>
                    ref.read(uploadProgressProvider.notifier).cancel(),
                tooltip: 'Cancel upload',
                constraints: HypatiaTokens.iconButtonSize(context, 40),
              ),
            ],
          ),
          const SizedBox(height: 4),
          LinearProgressIndicator(value: state.progress),
          if (state.filesTotal > 1) ...[
            const SizedBox(height: 2),
            Text(
              '${state.filesDone} of ${state.filesTotal} files',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
