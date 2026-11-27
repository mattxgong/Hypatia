import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/study_reminders_provider.dart';

/// On a phone: the daily reminder when flashcards are due, and its time.
Future<void> showStudyRemindersDialog(BuildContext context) => showDialog<void>(
  context: context,
  builder: (context) => const _StudyRemindersDialog(),
);

class _StudyRemindersDialog extends ConsumerStatefulWidget {
  const _StudyRemindersDialog();

  @override
  ConsumerState<_StudyRemindersDialog> createState() =>
      _StudyRemindersDialogState();
}

class _StudyRemindersDialogState extends ConsumerState<_StudyRemindersDialog> {
  bool _busy = false;
  bool _refused = false;

  Future<void> _setEnabled(bool enabled) async {
    setState(() {
      _busy = true;
      _refused = false;
    });
    final ok = await ref
        .read(studyRemindersProvider.notifier)
        .setEnabled(enabled);
    if (mounted) {
      setState(() {
        _busy = false;
        _refused = !ok;
      });
    }
  }

  Future<void> _pickTime(int minutes) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60),
    );
    if (picked == null) return;
    await ref
        .read(studyRemindersProvider.notifier)
        .setTime(picked.hour * 60 + picked.minute);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final settings = ref.watch(studyRemindersProvider);
    final time = TimeOfDay(
      hour: settings.minutes ~/ 60,
      minute: settings.minutes % 60,
    );
    return AlertDialog(
      title: const Text('Study reminders'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Remind me when cards are due'),
              subtitle: const Text(
                'Once a day, with how many cards are due in each class. '
                'Works offline, from the cards on this phone.',
              ),
              value: settings.enabled,
              onChanged: _busy ? null : _setEnabled,
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              enabled: settings.enabled,
              leading: const Icon(Icons.schedule),
              title: const Text('Time'),
              trailing: Text(time.format(context)),
              onTap: settings.enabled
                  ? () => _pickTime(settings.minutes)
                  : null,
            ),
            if (_refused)
              Text(
                "Notifications are off for Hypatia. Allow them in this phone's "
                'settings, then try again.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Done'),
        ),
      ],
    );
  }
}
