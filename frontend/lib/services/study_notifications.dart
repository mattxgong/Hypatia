import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:timezone/timezone.dart' as tz;

/// One reminder to show at [at].
class PlannedReminder {
  const PlannedReminder({
    required this.at,
    required this.title,
    required this.body,
  });

  final DateTime at;
  final String title;
  final String body;

  @override
  String toString() => '$at: $title ($body)';
}

/// Shows study reminders: the platform's local notifications on a phone,
/// nothing on the desktop app or in tests.
class StudyNotifications {
  const StudyNotifications();

  /// Asks to show notifications (Android 13+, iOS). Whether it may.
  Future<bool> requestPermission() async => false;

  /// Replaces every scheduled reminder with [reminders].
  Future<void> replaceAll(List<PlannedReminder> reminders) async {}
}

final studyNotificationsProvider = Provider<StudyNotifications>(
  (ref) => const StudyNotifications(),
);

/// Set when a reminder is tapped; the home screen opens the Study tab.
final openStudyRequestedProvider = StateProvider<bool>((ref) => false);

/// flutter_local_notifications. Reminders are one-off notifications at fixed
/// instants (re-planned whenever the cards change), so they need no time zone
/// database: an instant in UTC is the same moment everywhere.
class LocalStudyNotifications extends StudyNotifications {
  LocalStudyNotifications();

  final _plugin = FlutterLocalNotificationsPlugin();

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      'study_reminders',
      'Study reminders',
      channelDescription: 'A daily reminder when flashcards are due',
    ),
    iOS: DarwinNotificationDetails(),
  );

  /// Sets up the plugin; [onTap] runs when a reminder is tapped, including
  /// one that launched the app.
  Future<void> initialize({required void Function() onTap}) async {
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        // Permission is asked when reminders are turned on, not at launch.
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      ),
      onDidReceiveNotificationResponse: (_) => onTap(),
    );
    final launch = await _plugin.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp ?? false) onTap();
  }

  @override
  Future<bool> requestPermission() async {
    final android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android != null) {
      return await android.requestNotificationsPermission() ?? false;
    }
    final ios = _plugin
        .resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin
        >();
    return await ios?.requestPermissions(
          alert: true,
          badge: false,
          sound: true,
        ) ??
        false;
  }

  @override
  Future<void> replaceAll(List<PlannedReminder> reminders) async {
    await _plugin.cancelAll();
    for (final (i, reminder) in reminders.indexed) {
      await _plugin.zonedSchedule(
        id: i + 1,
        title: reminder.title,
        body: reminder.body,
        scheduledDate: tz.TZDateTime.from(reminder.at, tz.UTC),
        notificationDetails: _details,
        // Exact alarms need a permission Android restricts; a reminder a few
        // minutes late is fine.
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        payload: 'study',
      );
    }
  }
}
