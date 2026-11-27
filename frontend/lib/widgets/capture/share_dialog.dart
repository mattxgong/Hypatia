import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/capture_provider.dart';
import '../../providers/class_provider.dart';
import '../../providers/layout_provider.dart';
import '../../services/capture.dart';
import '../sidebar/add_file_button.dart' show allowedExtensions, startUpload;

/// Asks which Class files shared from another app go to, then uploads them.
/// Text (a link, a passage) is saved as a Markdown note.
Future<void> showShareDialog(BuildContext context, List<SharedItem> items) =>
    showDialog<void>(
      context: context,
      builder: (context) => _ShareDialog(items: items),
    );

String _name(String path) => path.split(RegExp(r'[/\\]')).last;

bool _supported(String path) =>
    allowedExtensions.contains(_name(path).split('.').last.toLowerCase());

class _ShareDialog extends ConsumerStatefulWidget {
  const _ShareDialog({required this.items});

  final List<SharedItem> items;

  @override
  ConsumerState<_ShareDialog> createState() => _ShareDialogState();
}

class _ShareDialogState extends ConsumerState<_ShareDialog> {
  String? _classId;
  var _adding = false;

  List<String> get _files => [
    for (final item in widget.items)
      if (item.path case final path? when _supported(path)) path,
  ];

  List<String> get _unsupported => [
    for (final item in widget.items)
      if (item.path case final path? when !_supported(path)) _name(path),
  ];

  List<String> get _texts => [
    for (final item in widget.items)
      if (item.text case final text? when text.trim().isNotEmpty) text,
  ];

  Future<void> _add(String classId) async {
    setState(() => _adding = true);
    final now = DateTime.now();
    final texts = _texts;
    final paths = [
      ..._files,
      for (final (i, text) in texts.indexed)
        await stageTextForUpload(
          text,
          captureName('Shared note', now, 'md', number: i + 1),
        ),
    ];
    if (!mounted) return;
    if (!await startUpload(context, ref, paths, classId: classId)) {
      if (mounted) setState(() => _adding = false);
      return;
    }
    if (!mounted) return;
    // Show that Class's sources, where the upload's progress appears.
    ref.read(currentClassIdProvider.notifier).state = classId;
    showDestination(ref, HomeDestination.sources);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final classes = ref.watch(classListProvider).valueOrNull ?? const [];
    final classId =
        _classId ??
        ref.watch(currentClassIdProvider) ??
        classes.firstOrNull?.id;
    final count = _files.length + _texts.length;
    final canAdd = count > 0 && classId != null && !_adding;

    return AlertDialog(
      title: const Text('Add to Hypatia'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final path in _files)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  leading: const Icon(Icons.insert_drive_file_outlined),
                  title: Text(_name(path)),
                ),
              for (final text in _texts)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  leading: const Icon(Icons.notes),
                  title: Text(
                    text.trim(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: const Text('Saved as a note'),
                ),
              if (_unsupported.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    "Hypatia can't read ${_unsupported.join(', ')}, so "
                    "${_unsupported.length == 1 ? "it isn't" : "they aren't"} "
                    'added.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              const SizedBox(height: 12),
              if (classes.isEmpty)
                const Text('Create a class first, then share again.')
              else
                DropdownButtonFormField<String>(
                  initialValue: classId,
                  decoration: const InputDecoration(labelText: 'Class'),
                  items: [
                    for (final c in classes)
                      DropdownMenuItem(value: c.id, child: Text(c.name)),
                  ],
                  onChanged: _adding
                      ? null
                      : (id) => setState(() => _classId = id),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _adding ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: canAdd ? () => _add(classId) : null,
          child: Text(count == 1 ? 'Add' : 'Add $count'),
        ),
      ],
    );
  }
}
