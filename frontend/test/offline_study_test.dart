import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/models/hypatia_class.dart';
import 'package:frontend/models/paired_desktop.dart';
import 'package:frontend/models/study.dart';
import 'package:frontend/providers/connection_provider.dart';
import 'package:frontend/providers/study_sync_provider.dart';
import 'package:frontend/services/api_client.dart';
import 'package:frontend/services/connection_store.dart';
import 'package:frontend/services/offline_store.dart';
import 'package:frontend/services/quiz_grading.dart';
import 'package:frontend/widgets/remote/connection_gate.dart';

const _classId = 'class-1';
const _deckId = 'deck-1';
final _now = DateTime(2026, 11, 3, 12);

Flashcard _card(
  String id, {
  DateTime? due,
  DateTime? reviewed,
  String created = '2026-10-01T00:00:00Z',
}) => Flashcard.fromJson({
  'id': id,
  'deck_id': _deckId,
  'card_type': 'basic',
  'front': 'Front $id',
  'back': 'Back $id',
  'origin': 'heuristic',
  'page_paths': <String>[],
  'stale': false,
  'repetitions': reviewed == null ? 0 : 1,
  'interval_days': 1,
  'due_at': (due ?? _now).toUtc().toIso8601String(),
  'last_reviewed_at': reviewed?.toUtc().toIso8601String(),
  'created_at': created,
});

QuizQuestion _question(
  String id,
  QuestionType type,
  Map<String, dynamic> answer, {
  int points = 1,
}) => QuizQuestion(
  id: id,
  position: 0,
  type: type,
  prompt: 'Q $id',
  points: points,
  pagePaths: const [],
  stale: false,
  answer: answer,
  explanation: 'Because.',
);

Quiz _quiz() => Quiz(
  summary: QuizSummary.fromJson({
    'id': 'quiz-1',
    'class_id': _classId,
    'name': 'Quiz',
    'question_count': 3,
    'stale_count': 0,
    'attempt_count': 0,
    'created_at': '2026-10-01T00:00:00Z',
  }),
  questions: [
    _question('tf', QuestionType.trueFalse, {'value': true}),
    _question('match', QuestionType.matching, {
      'pairs': [0, 1, 2, 3],
    }, points: 2),
    _question('short', QuestionType.short, {'reference': 'It decodes.'}),
  ],
);

/// A desktop that can drop off the network. Records what reaches it.
class _Desktop extends ApiClient {
  _Desktop() : super(baseUrl: 'https://desk');

  bool online = true;
  final reviews = <Map<String, Object?>>[];
  final attempts = <Map<String, Object?>>[];
  final undos = <String>[];

  /// Card IDs the desktop no longer has.
  final deleted = <String>{};
  List<Flashcard> cards = [];

  void _reach() {
    if (!online) throw ApiException(detail: 'Network error');
  }

  @override
  Future<Flashcard> reviewCard(
    String classId,
    String deckId,
    String cardId,
    ReviewRating rating, {
    String? clientReviewId,
    DateTime? reviewedAt,
  }) async {
    _reach();
    if (deleted.contains(cardId)) {
      throw ApiException(detail: 'Flashcard not found', statusCode: 404);
    }
    reviews.add({
      'card': cardId,
      'rating': rating,
      'id': clientReviewId,
      'at': reviewedAt,
    });
    return _card(cardId);
  }

  @override
  Future<Flashcard> undoReview(
    String classId,
    String deckId,
    String cardId,
  ) async {
    _reach();
    undos.add(cardId);
    return _card(cardId);
  }

  @override
  Future<List<Flashcard>> listDueCards(
    String classId,
    String deckId, {
    int limit = 20,
  }) async {
    _reach();
    return cards;
  }

  @override
  Future<QuizAttempt> submitQuizAttempt(
    String classId,
    String quizId,
    Map<String, Map<String, dynamic>> answers, {
    String? clientAttemptId,
    DateTime? submittedAt,
  }) async {
    _reach();
    attempts.add({
      'answers': answers,
      'id': clientAttemptId,
      'at': submittedAt,
    });
    return gradeAttempt(
      _quiz(),
      answers,
      id: 'server-1',
      submittedAt: submittedAt!,
    );
  }

  @override
  Future<List<HypatiaClass>> listClasses() async {
    _reach();
    return const [];
  }
}

/// The phone keeps the cards it fetched; offline, it gets them back.
class _OfflineCards extends _Desktop {
  @override
  Future<List<Flashcard>> listCards(String classId, String deckId) async =>
      cards;
}

void main() {
  group('grading on the phone', () {
    test('answers normalize as the desktop normalizes them', () {
      expect(
        normalizeAnswer('  The Viterbi Algorithms! '),
        'viterbi algorithm',
      );
      expect(normalizeAnswer('Café'), 'cafe');
      expect(normalizeAnswer('ÉCOLE'), 'ecole');
    });

    // The same cases as the desktop's grading tests.
    test('fill keeps non-Latin letters, signs and decimals', () {
      bool correct(String accepted, String text) =>
          gradeQuestion(
            _question('f', QuestionType.fill, {
              'accepted': [accepted],
            }),
            {'text': text},
          ).correct ==
          true;

      expect(correct('Viterbi algorithm', 'the viterbi algorithms'), isTrue);
      expect(correct('Viterbi algorithm', 'forward algorithm'), isFalse);
      expect(correct('光合作用', '光合作用'), isTrue);
      expect(correct('光合作用', '细胞'), isFalse);
      expect(correct('Δ', 'Ω'), isFalse);
      expect(correct('Ελλάδα', 'ελλαδα'), isTrue);
      expect(correct('-273', '273'), isFalse);
      expect(correct('-273', '−273'), isTrue);
      expect(correct('3.14', '3 14'), isFalse);
      expect(correct('x^2', 'x2'), isFalse);
      expect(correct('+', '-'), isFalse);
      expect(correct('+', ' + '), isTrue);
    });

    test('each question type, and the points-weighted total', () {
      final mcq = _question('m', QuestionType.mcq, {'choice': 2});
      expect(gradeQuestion(mcq, {'choice': 2}).correct, isTrue);
      expect(gradeQuestion(mcq, {'choice': 1}).score, 0);
      expect(gradeQuestion(mcq, null).status, 'unanswered');
      final tf = _question('t', QuestionType.trueFalse, {'value': false});
      expect(gradeQuestion(tf, {'value': 0}).correct, isFalse);

      final attempt = gradeAttempt(
        _quiz(),
        {
          'tf': {'value': true},
          'match': {
            'pairs': [0, 1, 3, 2],
          },
          'short': {'text': 'Finds the best path'},
        },
        id: 'local',
        submittedAt: _now,
      );
      final [tfResult, matchResult, shortResult] = attempt.results;
      expect(tfResult.correct, isTrue);
      expect((matchResult.score, matchResult.correct), (0.5, false));
      expect(shortResult.needsSelfReview, isTrue);
      expect(shortResult.expected, {'reference': 'It decodes.'});
      // 1 for true/false, half of 2 for matching, nothing yet for the short one.
      expect((attempt.score, attempt.maxScore), (2.0, 4.0));
      expect(attempt.pending, isTrue);

      final checked = gradeQuestion(_quiz().questions[2], {
        'text': 'x',
        'self_grade': true,
      });
      expect((checked.correct, checked.grader), (true, 'self'));
    });
  });

  group('due cards offline', () {
    test('started cards that are due, then new ones, minus those rated '
        'here', () {
      final yesterday = _now.subtract(const Duration(days: 1));
      final cards = [
        _card(
          'later',
          due: _now.add(const Duration(days: 2)),
          reviewed: yesterday,
        ),
        _card(
          'due2',
          due: _now.subtract(const Duration(hours: 1)),
          reviewed: yesterday,
        ),
        _card(
          'due1',
          due: _now.subtract(const Duration(hours: 3)),
          reviewed: yesterday,
        ),
        _card('new1'),
        _card('new2'),
        _card(
          'rated',
          due: _now.subtract(const Duration(hours: 5)),
          reviewed: yesterday,
        ),
      ];
      final due = dueCardsOffline(cards, _now, pending: {'rated'});
      expect([for (final c in due) c.id], ['due1', 'due2', 'new1', 'new2']);
    });

    test('new cards stop at the daily allowance', () {
      final cards = [for (var i = 0; i < 30; i++) _card('n$i')];
      expect(dueCardsOffline(cards, _now), hasLength(offlineNewCardsPerDay));
      // Two new cards were started here today already.
      expect(
        dueCardsOffline(cards, _now, pending: {'n0', 'n1'}),
        hasLength(offlineNewCardsPerDay - 2),
      );
    });
  });

  group('the queue', () {
    late _Desktop desktop;
    late MemoryOfflineStore store;

    ProviderContainer makeContainer() {
      final container = ProviderContainer(
        overrides: [
          apiClientProvider.overrideWithValue(desktop),
          offlineStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    setUp(() {
      desktop = _Desktop();
      store = MemoryOfflineStore();
    });

    test('online, a rating goes straight through with its IDs', () async {
      final sync = makeContainer().read(studySyncProvider.notifier);
      expect(
        await sync.review(_classId, _deckId, 'c1', ReviewRating.good),
        isNull,
      );
      expect(desktop.reviews.single['card'], 'c1');
      expect(desktop.reviews.single['id'], startsWith('phone:'));
      expect(desktop.reviews.single['at'], isNotNull);
      expect(sync.state.isEmpty, isTrue);
    });

    test('offline ratings wait, survive a restart, and are sent once, in '
        'order, with the time they were made', () async {
      desktop.online = false;
      final first = makeContainer();
      final sync = first.read(studySyncProvider.notifier);
      await sync.review(_classId, _deckId, 'c1', ReviewRating.again);
      await sync.review(_classId, _deckId, 'c2', ReviewRating.easy);
      await sync.review(_classId, _deckId, 'c1', ReviewRating.good);
      expect(desktop.reviews, isEmpty);
      expect(first.read(studySyncProvider).length, 3);
      final ratedAt = first.read(studySyncProvider).reviews.first.reviewedAt;

      // The app is closed and opened again later, still offline.
      final second = makeContainer();
      final reopened = second.read(studySyncProvider.notifier);
      await reopened.flush();
      expect(second.read(studySyncProvider).length, 3);

      desktop.online = true;
      await Future.wait([reopened.flush(), reopened.flush()]);
      expect(
        [for (final r in desktop.reviews) (r['card'], r['rating'])],
        [
          ('c1', ReviewRating.again),
          ('c2', ReviewRating.easy),
          ('c1', ReviewRating.good),
        ],
      );
      expect(desktop.reviews.first['at'], ratedAt);
      expect({for (final r in desktop.reviews) r['id']}, hasLength(3));
      expect(second.read(studySyncProvider).isEmpty, isTrue);
      await reopened.flush();
      expect(desktop.reviews, hasLength(3));
    });

    test('Undo takes back a rating still on the phone without asking the '
        'desktop', () async {
      desktop.online = false;
      final container = makeContainer();
      final sync = container.read(studySyncProvider.notifier);
      await sync.review(_classId, _deckId, 'c1', ReviewRating.hard);
      await sync.undoReview(_classId, _deckId, 'c1');
      expect(container.read(studySyncProvider).isEmpty, isTrue);
      expect(desktop.undos, isEmpty);

      // A rating the desktop has is undone there.
      desktop.online = true;
      await sync.review(_classId, _deckId, 'c2', ReviewRating.hard);
      await sync.undoReview(_classId, _deckId, 'c2');
      expect(desktop.undos, ['c2']);
    });

    test("a rating the desktop refuses is dropped and explained, and doesn't "
        'hold up the rest', () async {
      desktop.online = false;
      final container = makeContainer();
      final sync = container.read(studySyncProvider.notifier);
      await sync.review(_classId, _deckId, 'gone', ReviewRating.good);
      desktop.deleted.add('gone');
      desktop.online = true;
      expect(
        await sync.review(_classId, _deckId, 'c2', ReviewRating.good),
        isNull,
      );
      expect([for (final r in desktop.reviews) r['card']], ['c2']);
      expect(container.read(studySyncProvider).isEmpty, isTrue);

      desktop.deleted.add('c3');
      expect(
        await sync.review(_classId, _deckId, 'c3', ReviewRating.good),
        'Flashcard not found',
      );
    });

    test('offline, the due list comes from the cards kept on the phone, '
        'without those rated here', () async {
      desktop = _OfflineCards()
        ..online = false
        ..cards = [_card('new1'), _card('new2')];
      final sync = makeContainer().read(studySyncProvider.notifier);
      await sync.review(_classId, _deckId, 'new1', ReviewRating.good);
      final due = await sync.dueCards(_classId, _deckId);
      expect([for (final c in due) c.id], ['new2']);
    });

    test('an offline attempt is graded here, self-checked, and sent once '
        'when the desktop is back', () async {
      desktop.online = false;
      final container = makeContainer();
      final sync = container.read(studySyncProvider.notifier);
      final quiz = _quiz();
      final local = await sync.submitAttempt(_classId, quiz, {
        'tf': {'value': true},
        'short': {'text': 'Finds the best path'},
      });
      expect(local.pending, isTrue);
      expect(local.score, 1);
      expect(local.results.last.needsSelfReview, isTrue);

      final checked = await sync.selfGradePending(quiz, local, 'short', true);
      expect(checked.score, 2);

      desktop.online = true;
      await sync.flush();
      final sent = desktop.attempts.single;
      expect(sent['id'], local.id);
      expect(sent['at'], local.createdAt);
      expect((sent['answers']! as Map)['short'], {
        'text': 'Finds the best path',
        'self_grade': true,
      });
      expect(container.read(studySyncProvider).isEmpty, isTrue);
    });

    test('a quiz without answer keys still needs the desktop', () async {
      desktop.online = false;
      final sync = makeContainer().read(studySyncProvider.notifier);
      final unkeyed = Quiz(
        summary: _quiz().summary,
        questions: [
          const QuizQuestion(
            id: 'q',
            position: 0,
            type: QuestionType.mcq,
            prompt: 'Q',
            pagePaths: [],
            stale: false,
          ),
        ],
      );
      await expectLater(
        sync.submitAttempt(_classId, unkeyed, {
          'q': {'choice': 0},
        }),
        throwsA(isA<ApiException>()),
      );
    });
  });

  group('reads kept for offline use', () {
    test('the last answer to a study read is given back when the desktop '
        "can't be reached", () async {
      final adapter = _Adapter();
      final store = MemoryOfflineStore();
      final api = ApiClient(baseUrl: 'https://desk', offlineCache: store);
      api.debugDio.httpClientAdapter = adapter;

      final classes = await api.listClasses();
      expect(classes.single.name, 'Biology');
      adapter.online = false;
      expect((await api.listClasses()).single.name, 'Biology');

      // Due cards aren't kept (they're worked out from the cards), nor
      // anything never fetched.
      await expectLater(
        api.listDueCards(_classId, _deckId),
        throwsA(
          isA<ApiException>().having(
            (e) => e.unreachable,
            'unreachable',
            isTrue,
          ),
        ),
      );
      await expectLater(
        api.listQuizzes(_classId),
        throwsA(isA<ApiException>()),
      );
      expect(isOfflineCacheable('/api/classes/c/decks/d/due'), isFalse);
      expect(
        isOfflineCacheable('/api/classes/c/wiki/pages/pages/a.md'),
        isTrue,
      );
      expect(isOfflineCacheable('/api/tasks'), isFalse);
    });

    test('files on the phone survive a restart', () async {
      final dir = await Directory.systemTemp.createTemp('hypatia-offline');
      addTearDown(() => dir.delete(recursive: true));
      await FileOfflineStore(dir).write('k', {'a': 1});
      expect(await FileOfflineStore(dir).read('k'), {'a': 1});
      expect(await FileOfflineStore(dir).read('missing'), isNull);
    });
  });

  group('the gate', () {
    Future<void> flush(WidgetTester tester) async {
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
    }

    Future<(ProviderContainer, _Desktop)> pumpGate(
      WidgetTester tester, {
      required bool cached,
    }) async {
      final desktop = _Desktop()..online = false;
      final store = MemoryOfflineStore();
      if (cached) {
        await store.write(offlineCacheKey(Uri(path: '/api/classes')), []);
      }
      final adapter = _Adapter()..online = false;
      final container = ProviderContainer(
        overrides: [
          remoteClientProvider.overrideWithValue(true),
          connectionStoreProvider.overrideWithValue(_PairedStore()),
          connectionDioProvider.overrideWithValue(
            Dio()..httpClientAdapter = adapter,
          ),
          certificatePinProvider.overrideWithValue((_) {}),
          offlineStoreProvider.overrideWithValue(store),
          apiClientProvider.overrideWithValue(desktop),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: ConnectionGate(child: Text('the app')),
          ),
        ),
      );
      await flush(tester);
      return (container, desktop);
    }

    testWidgets('with nothing kept, an unreachable desktop blocks the app', (
      tester,
    ) async {
      final (container, _) = await pumpGate(tester, cached: false);
      expect(find.text("Can't reach your computer"), findsOneWidget);
      expect(find.text('the app'), findsNothing);
      await container.read(connectionProvider.notifier).forget();
    });

    testWidgets('with study material kept, the app opens offline, and '
        "what's queued is sent when the desktop is back", (tester) async {
      final (container, desktop) = await pumpGate(tester, cached: true);
      expect(find.text('the app'), findsOneWidget);
      expect(find.text("Can't reach your computer. Retrying."), findsOneWidget);

      unawaited(
        container
            .read(studySyncProvider.notifier)
            .review(_classId, _deckId, 'c1', ReviewRating.good),
      );
      await flush(tester);
      expect(
        find.text('1 study result is saved here until then.'),
        findsOneWidget,
      );

      desktop.online = true;
      container.read(connectionDioProvider).httpClientAdapter = _Adapter();
      unawaited(container.read(connectionProvider.notifier).probe());
      await flush(tester);
      expect(
        container.read(connectionProvider).status,
        ConnectionStatus.connected,
      );
      expect([for (final r in desktop.reviews) r['card']], ['c1']);
      expect(container.read(studySyncProvider).isEmpty, isTrue);
      expect(find.textContaining('saved here'), findsNothing);
    });
  });
}

/// The desktop's class list over HTTP, or no answer at all.
class _Adapter implements HttpClientAdapter {
  bool online = true;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (!online) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.connectionError,
      );
    }
    return ResponseBody.fromString(
      jsonEncode([
        {
          'id': _classId,
          'name': 'Biology',
          'description': null,
          'created_at': '2026-10-01T00:00:00Z',
          'updated_at': '2026-10-01T00:00:00Z',
        },
      ]),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _PairedStore implements ConnectionStore {
  @override
  Future<PairedDesktop?> load() async => const PairedDesktop(
    urls: ['https://192.168.1.20:8765'],
    token: 'good-token',
    certSha256: 'ab12',
    deviceId: 'd1',
    deviceName: 'Pixel 9',
  );

  @override
  Future<void> save(PairedDesktop desktop) async {}

  @override
  Future<void> clear() async {}
}
