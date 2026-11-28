import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/models/study.dart';
import 'package:frontend/providers/study_reminders_provider.dart';
import 'package:frontend/providers/study_sync_provider.dart';
import 'package:frontend/providers/theme_provider.dart';
import 'package:frontend/services/api_client.dart';
import 'package:frontend/services/offline_store.dart';
import 'package:frontend/services/study_notifications.dart';

final _now = DateTime(2026, 11, 27, 9); // a Friday morning

Map<String, Object?> _cardJson(String id, {DateTime? due, bool seen = true}) =>
    {
      'id': id,
      'deck_id': 'deck',
      'card_type': 'basic',
      'front': 'F',
      'back': 'B',
      'origin': 'heuristic',
      'page_paths': <String>[],
      'stale': false,
      'repetitions': seen ? 1 : 0,
      'interval_days': 1,
      'due_at': (due ?? _now).toUtc().toIso8601String(),
      'last_reviewed_at': seen
          ? _now.subtract(const Duration(days: 3)).toUtc().toIso8601String()
          : null,
    };

Flashcard _card(String id, {DateTime? due, bool seen = true}) =>
    Flashcard.fromJson(_cardJson(id, due: due, seen: seen));

class _Notifications extends StudyNotifications {
  bool allow = true;
  int asked = 0;
  List<PlannedReminder>? scheduled;

  @override
  Future<bool> requestPermission() async {
    asked++;
    return allow;
  }

  @override
  Future<void> replaceAll(List<PlannedReminder> reminders) async =>
      scheduled = reminders;
}

void main() {
  group('the plan', () {
    test('counts due started cards plus the day\'s new ones, per class', () {
      final plan = planReminders(
        now: _now,
        minutes: 18 * 60,
        classes: [
          ClassCards('Biology', [
            _card('b1', due: _now.subtract(const Duration(days: 1))),
            _card('b2', due: DateTime(2026, 11, 27, 17)),
            _card('b3', due: DateTime(2026, 11, 28, 12)),
          ]),
          ClassCards('Deep Learning', [
            for (var i = 0; i < 25; i++) _card('d$i', seen: false),
          ]),
          const ClassCards('Empty', []),
        ],
      );

      final today = plan.first;
      expect(today.at, DateTime(2026, 11, 27, 18));
      // b1 and b2 are due by 6 pm; new cards are capped at 20 a day.
      expect(today.title, '22 cards due');
      expect(today.body, 'Biology: 2 · Deep Learning: 20');
      // Tomorrow b3 is due too, if nothing is studied meanwhile.
      expect(plan[1].at, DateTime(2026, 11, 28, 18));
      expect(plan[1].title, '23 cards due');
      expect(plan, hasLength(reminderDaysAhead));
    });

    test('a time already past today starts tomorrow; days with nothing due '
        'are skipped', () {
      final plan = planReminders(
        now: _now,
        minutes: 8 * 60,
        classes: [
          ClassCards('Biology', [_card('b1', due: DateTime(2026, 11, 29, 7))]),
        ],
      );
      expect(plan.first.at, DateTime(2026, 11, 29, 8));
      expect(plan.first.title, '1 card due');
      expect(plan.first.body, 'In Biology');
    });

    test('cards rated on the phone and not yet sent are left out', () {
      final cards = [_card('b1'), _card('b2')];
      expect(dueAt(cards, _now, {'b1'}), 1);
      expect(
        planReminders(
          now: _now,
          minutes: 18 * 60,
          classes: [ClassCards('Biology', cards)],
          pending: {'b1', 'b2'},
        ),
        isEmpty,
      );
    });
  });

  group('the setting', () {
    late _Notifications notifications;
    late MemoryOfflineStore store;
    late SharedPreferences prefs;

    Future<ProviderContainer> makeContainer() async {
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          studyNotificationsProvider.overrideWithValue(notifications),
          offlineStoreProvider.overrideWithValue(store),
          apiClientProvider.overrideWithValue(ApiClient(baseUrl: 'http://x')),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      notifications = _Notifications();
      store = MemoryOfflineStore();
      Future<void> keep(String path, Object value) =>
          store.write(offlineCacheKey(Uri(path: path)), value);
      await keep('/api/classes', [
        {'id': 'c1', 'name': 'Biology'},
      ]);
      await keep('/api/classes/c1/decks', [
        {'id': 'd1'},
      ]);
      await keep('/api/classes/c1/decks/d1/cards', [
        _cardJson('b1', due: DateTime(2026, 11, 26)),
        _cardJson('b2', due: DateTime(2026, 11, 26)),
      ]);
    });

    test('off by default, at 6 pm', () async {
      final settings = (await makeContainer()).read(studyRemindersProvider);
      expect((settings.enabled, settings.minutes), (false, 18 * 60));
    });

    test(
      'turning it on asks for permission, and a refusal leaves it off',
      () async {
        final container = await makeContainer();
        final reminders = container.read(studyRemindersProvider.notifier);
        notifications.allow = false;

        expect(await reminders.setEnabled(true), isFalse);
        expect(container.read(studyRemindersProvider).enabled, isFalse);
        expect(notifications.scheduled, isNull);

        notifications.allow = true;
        expect(await reminders.setEnabled(true), isTrue);
        expect(prefs.getBool(studyReminderEnabledKey), isTrue);
        expect(notifications.asked, 2);
        // Planned from the cards kept on the phone.
        expect(notifications.scheduled!.first.body, 'In Biology');
        expect(notifications.scheduled!.first.title, '2 cards due');
      },
    );

    test('a new time is saved and the reminders move to it', () async {
      final container = await makeContainer();
      final reminders = container.read(studyRemindersProvider.notifier);
      await reminders.setEnabled(true);
      await reminders.setTime(7 * 60 + 30);

      expect(prefs.getInt(studyReminderMinutesKey), 7 * 60 + 30);
      expect(
        notifications.scheduled!.map((r) => (r.at.hour, r.at.minute)).toSet(),
        {(7, 30)},
      );
    });

    test('a rating queued on the phone lowers the count; turning it off '
        'clears every reminder', () async {
      await store.write('study-queue', {
        'reviews': [
          {
            'id': 'phone:1',
            'class_id': 'c1',
            'deck_id': 'd1',
            'card_id': 'b1',
            'rating': 'good',
            'reviewed_at': _now.toUtc().toIso8601String(),
          },
        ],
        'attempts': <Object>[],
      });
      final container = await makeContainer();
      // The queue loads from the store when first read.
      container.read(studySyncProvider);
      await Future<void>.delayed(Duration.zero);
      final reminders = container.read(studyRemindersProvider.notifier);
      await reminders.setEnabled(true);
      expect(notifications.scheduled!.first.title, '1 card due');

      await reminders.setEnabled(false);
      expect(notifications.scheduled, isEmpty);
      expect(notifications.asked, 1);
    });
  });
}
