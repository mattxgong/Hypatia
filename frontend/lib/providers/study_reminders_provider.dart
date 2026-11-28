import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/study.dart';
import '../services/offline_store.dart';
import '../services/study_notifications.dart';
import 'study_sync_provider.dart';
import 'theme_provider.dart';

const studyReminderEnabledKey = 'hypatia_study_reminder_enabled';
const studyReminderMinutesKey = 'hypatia_study_reminder_minutes';

/// 6 pm, until the user picks a time.
const defaultReminderMinutes = 18 * 60;

/// How many days of reminders are scheduled ahead, so they keep coming if
/// the app isn't opened (each open plans them again).
const reminderDaysAhead = 7;

class ReminderSettings {
  const ReminderSettings({
    this.enabled = false,
    this.minutes = defaultReminderMinutes,
  });

  final bool enabled;

  /// Time of day, in minutes after midnight.
  final int minutes;
}

/// One Class's cards, as kept on the phone for offline use.
class ClassCards {
  const ClassCards(this.name, this.cards);

  final String name;
  final List<Flashcard> cards;
}

/// Cards due in [cards] at [at], as the desktop counts them: started cards
/// due by then, plus unseen ones up to the daily allowance. Cards rated on
/// the phone and not yet sent ([pending]) are left out; their next date
/// isn't known here.
int dueAt(List<Flashcard> cards, DateTime at, Set<String> pending) {
  var started = 0;
  var unseen = 0;
  for (final c in cards) {
    if (pending.contains(c.id)) continue;
    if (c.unseen) {
      unseen++;
    } else if (!(c.dueAt?.isAfter(at) ?? false)) {
      started++;
    }
  }
  return started + min(unseen, offlineNewCardsPerDay);
}

/// A reminder at the chosen time on each of the next [days] days that has
/// cards due, saying how many and in which Classes. Later days count the
/// cards as they stand now, which is right if the app isn't opened
/// meanwhile, and the plan is redone each time it is.
List<PlannedReminder> planReminders({
  required DateTime now,
  required int minutes,
  required List<ClassCards> classes,
  Set<String> pending = const {},
  int days = reminderDaysAhead,
}) {
  final plan = <PlannedReminder>[];
  for (var day = 0; day <= days && plan.length < days; day++) {
    // From the wall-clock time, not midnight plus a duration, so the reminder
    // stays at 6 pm across a daylight-saving change.
    final at = DateTime(
      now.year,
      now.month,
      now.day + day,
      minutes ~/ 60,
      minutes % 60,
    );
    if (!at.isAfter(now)) continue;
    final counts = [
      for (final c in classes)
        if (dueAt(c.cards, at, pending) case final n when n > 0) (c.name, n),
    ];
    if (counts.isEmpty) continue;
    final total = counts.fold(0, (sum, c) => sum + c.$2);
    plan.add(
      PlannedReminder(
        at: at,
        title: total == 1 ? '1 card due' : '$total cards due',
        body: counts.length == 1
            ? 'In ${counts.single.$1}'
            : counts.map((c) => '${c.$1}: ${c.$2}').join(' · '),
      ),
    );
  }
  return plan;
}

/// The daily study reminder: whether it's on, its time, and keeping the
/// scheduled notifications in step with the cards kept on the phone.
class StudyRemindersNotifier extends Notifier<ReminderSettings> {
  @override
  ReminderSettings build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    return ReminderSettings(
      enabled: prefs.getBool(studyReminderEnabledKey) ?? false,
      minutes: prefs.getInt(studyReminderMinutesKey) ?? defaultReminderMinutes,
    );
  }

  /// Turns the reminder on or off. Turning it on asks for permission first;
  /// returns false (and stays off) if that's refused.
  Future<bool> setEnabled(bool enabled) async {
    if (enabled &&
        !await ref.read(studyNotificationsProvider).requestPermission()) {
      return false;
    }
    await ref
        .read(sharedPreferencesProvider)
        .setBool(studyReminderEnabledKey, enabled);
    state = ReminderSettings(enabled: enabled, minutes: state.minutes);
    await reschedule();
    return true;
  }

  Future<void> setTime(int minutes) async {
    await ref
        .read(sharedPreferencesProvider)
        .setInt(studyReminderMinutesKey, minutes);
    state = ReminderSettings(enabled: state.enabled, minutes: minutes);
    await reschedule();
  }

  /// Plans the reminders again from what the phone has kept.
  Future<void> reschedule({DateTime? now}) async {
    final notifications = ref.read(studyNotificationsProvider);
    if (!state.enabled) return notifications.replaceAll(const []);
    final queue = ref.read(studySyncProvider);
    await notifications.replaceAll(
      planReminders(
        now: now ?? DateTime.now(),
        minutes: state.minutes,
        classes: await _keptCards(),
        pending: {for (final r in queue.reviews) r.cardId},
      ),
    );
  }

  /// Each Class's cards from the offline store, fetched there at every sync.
  Future<List<ClassCards>> _keptCards() async {
    final store = ref.read(offlineStoreProvider);
    Future<List<dynamic>> list(String path) async =>
        await store.read(offlineCacheKey(Uri(path: path))) as List<dynamic>? ??
        const [];
    final classes = <ClassCards>[];
    for (final c in (await list('/api/classes')).cast<Map<String, dynamic>>()) {
      final id = c['id'] as String;
      final cards = <Flashcard>[];
      for (final d in (await list(
        '/api/classes/$id/decks',
      )).cast<Map<String, dynamic>>()) {
        cards.addAll([
          for (final card in await list(
            '/api/classes/$id/decks/${d['id']}/cards',
          ))
            Flashcard.fromJson(card as Map<String, dynamic>),
        ]);
      }
      classes.add(ClassCards(c['name'] as String, cards));
    }
    return classes;
  }
}

final studyRemindersProvider =
    NotifierProvider<StudyRemindersNotifier, ReminderSettings>(
      StudyRemindersNotifier.new,
    );
