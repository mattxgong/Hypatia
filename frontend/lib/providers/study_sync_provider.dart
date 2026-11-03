import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/study.dart';
import '../services/api_client.dart';
import '../services/offline_store.dart';
import '../services/quiz_grading.dart';
import 'connection_provider.dart';
import 'study_provider.dart';

/// A phone whose desktop is out of reach right now: study results are kept
/// here until it's back.
final studyOfflineProvider = Provider<bool>(
  (ref) =>
      ref.watch(remoteClientProvider) &&
      ref.watch(connectionProvider).status != ConnectionStatus.connected,
);

/// A card rating not yet saved on the computer.
class PendingReview {
  const PendingReview({
    required this.id,
    required this.classId,
    required this.deckId,
    required this.cardId,
    required this.rating,
    required this.reviewedAt,
  });

  factory PendingReview.fromJson(Map<String, dynamic> json) => PendingReview(
    id: json['id'] as String,
    classId: json['class_id'] as String,
    deckId: json['deck_id'] as String,
    cardId: json['card_id'] as String,
    rating: ReviewRating.values.byName(json['rating'] as String),
    reviewedAt: DateTime.parse(json['reviewed_at'] as String).toLocal(),
  );

  /// The client review ID: the desktop applies each one once.
  final String id;
  final String classId;
  final String deckId;
  final String cardId;
  final ReviewRating rating;
  final DateTime reviewedAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'class_id': classId,
    'deck_id': deckId,
    'card_id': cardId,
    'rating': rating.name,
    'reviewed_at': reviewedAt.toUtc().toIso8601String(),
  };
}

/// A quiz attempt graded on the phone, not yet saved on the computer.
class PendingAttempt {
  const PendingAttempt({
    required this.id,
    required this.classId,
    required this.quizId,
    required this.answers,
    required this.submittedAt,
  });

  factory PendingAttempt.fromJson(Map<String, dynamic> json) => PendingAttempt(
    id: json['id'] as String,
    classId: json['class_id'] as String,
    quizId: json['quiz_id'] as String,
    answers: {
      for (final MapEntry(:key, :value)
          in (json['answers'] as Map<String, dynamic>).entries)
        key: Map<String, dynamic>.of(value as Map<String, dynamic>),
    },
    submittedAt: DateTime.parse(json['submitted_at'] as String).toLocal(),
  );

  /// The client attempt ID: the desktop saves each one once.
  final String id;
  final String classId;
  final String quizId;
  final Map<String, Map<String, dynamic>> answers;
  final DateTime submittedAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'class_id': classId,
    'quiz_id': quizId,
    'answers': answers,
    'submitted_at': submittedAt.toUtc().toIso8601String(),
  };
}

class StudyQueue {
  const StudyQueue({this.reviews = const [], this.attempts = const []});

  final List<PendingReview> reviews;
  final List<PendingAttempt> attempts;

  bool get isEmpty => reviews.isEmpty && attempts.isEmpty;
  int get length => reviews.length + attempts.length;

  /// Cards in [deckId] rated here and not yet saved on the computer.
  Set<String> pendingCards(String deckId) => {
    for (final r in reviews)
      if (r.deckId == deckId) r.cardId,
  };

  /// The deck's due count without the cards rated here and not yet sent,
  /// which the count the computer gave still includes.
  int dueNow(Deck deck) => max(deck.dueCount - pendingCards(deck.id).length, 0);
}

/// Unseen cards introduced per day, as the desktop's default
/// (`study_new_cards_per_day`). Offline the phone can't ask, so it uses this.
const offlineNewCardsPerDay = 20;

/// The cards to study now, worked out from a deck's cards as the desktop
/// does: every started card that is due, then unseen ones up to the day's
/// allowance. Cards in [pending] were rated here already.
List<Flashcard> dueCardsOffline(
  List<Flashcard> cards,
  DateTime now, {
  Set<String> pending = const {},
  int limit = 100,
}) {
  final open = [
    for (final c in cards)
      if (!pending.contains(c.id)) c,
  ];
  final started = [
    for (final c in open)
      if (!c.unseen && !(c.dueAt?.isAfter(now) ?? false)) c,
  ]..sort((a, b) => (a.dueAt ?? now).compareTo(b.dueAt ?? now));
  final startedToday = cards
      .where((c) => pending.contains(c.id) && c.unseen)
      .length;
  final allowance = max(offlineNewCardsPerDay - startedToday, 0);
  return [
    ...started,
    ...open.where((c) => c.unseen).take(allowance),
  ].take(limit).toList();
}

String _clientId() {
  final random = Random.secure();
  final hex = [
    for (var i = 0; i < 12; i++) random.nextInt(256).toRadixString(16),
  ].map((h) => h.padLeft(2, '0')).join();
  return 'phone:${DateTime.now().millisecondsSinceEpoch}:$hex';
}

/// Card ratings and quiz attempts go through here. Each is kept on the phone
/// until the computer has it, and sent in order, with an ID the desktop
/// applies once, so nothing is lost or doubled however the connection comes
/// and goes. On the desktop app the queue just empties at once.
class StudySyncNotifier extends Notifier<StudyQueue> {
  static const _storeKey = 'study-queue';

  late Future<void> _ready;
  Future<void>? _flushing;

  /// The review being sent right now, which Undo can no longer take back.
  String? _sending;

  /// Items the desktop refused (deleted card, say), by ID, with its reason.
  final _refused = <String, String>{};

  OfflineStore get _store => ref.read(offlineStoreProvider);
  ApiClient get _api => ref.read(apiClientProvider);

  @override
  StudyQueue build() {
    _ready = _load();
    return const StudyQueue();
  }

  Future<void> _load() async {
    final saved = await _store.read(_storeKey);
    if (saved is! Map<String, dynamic>) return;
    state = StudyQueue(
      reviews: [
        for (final r in saved['reviews'] as List<dynamic>? ?? const [])
          PendingReview.fromJson(r as Map<String, dynamic>),
      ],
      attempts: [
        for (final a in saved['attempts'] as List<dynamic>? ?? const [])
          PendingAttempt.fromJson(a as Map<String, dynamic>),
      ],
    );
  }

  Future<void> _save(StudyQueue queue) async {
    state = queue;
    await _store.write(_storeKey, {
      'reviews': [for (final r in queue.reviews) r.toJson()],
      'attempts': [for (final a in queue.attempts) a.toJson()],
    });
  }

  /// The cards to study in a deck now. Offline, worked out from the cached
  /// cards; either way without the ones rated here and not yet sent.
  Future<List<Flashcard>> dueCards(
    String classId,
    String deckId, {
    int limit = 100,
  }) async {
    await _ready;
    final pending = state.pendingCards(deckId);
    try {
      final due = await _api.listDueCards(classId, deckId, limit: limit);
      return [
        for (final c in due)
          if (!pending.contains(c.id)) c,
      ];
    } on ApiException catch (e) {
      if (!e.unreachable) rethrow;
      final cards = await _api.listCards(classId, deckId);
      return dueCardsOffline(
        cards,
        DateTime.now(),
        pending: pending,
        limit: limit,
      );
    }
  }

  /// Saves a rating: queued, then sent if the computer is there. Returns the
  /// desktop's reason if it refused this rating, else null.
  Future<String?> review(
    String classId,
    String deckId,
    String cardId,
    ReviewRating rating,
  ) async {
    await _ready;
    final item = PendingReview(
      id: _clientId(),
      classId: classId,
      deckId: deckId,
      cardId: cardId,
      rating: rating,
      reviewedAt: DateTime.now(),
    );
    await _save(
      StudyQueue(reviews: [...state.reviews, item], attempts: state.attempts),
    );
    await flush();
    return _refused.remove(item.id);
  }

  /// Takes back the card's latest rating: dropped from the queue if it hasn't
  /// gone yet, else undone on the computer. Throws [ApiException] if that
  /// fails.
  Future<void> undoReview(String classId, String deckId, String cardId) async {
    await _ready;
    final index = state.reviews.lastIndexWhere((r) => r.cardId == cardId);
    if (index >= 0 && state.reviews[index].id != _sending) {
      await _save(
        StudyQueue(
          reviews: [...state.reviews]..removeAt(index),
          attempts: state.attempts,
        ),
      );
      return;
    }
    await _flushing; // Let a rating on its way land before undoing it.
    await _api.undoReview(classId, deckId, cardId);
    ref.invalidate(deckListProvider(classId));
  }

  /// Grades and saves an attempt. Out of reach of the computer, a quiz with
  /// its answer keys is graded here and queued ([QuizAttempt.pending]).
  Future<QuizAttempt> submitAttempt(
    String classId,
    Quiz quiz,
    Map<String, Map<String, dynamic>> answers,
  ) async {
    await _ready;
    final id = _clientId();
    final submittedAt = DateTime.now();
    try {
      final attempt = await _api.submitQuizAttempt(
        classId,
        quiz.summary.id,
        answers,
        clientAttemptId: id,
        submittedAt: submittedAt,
      );
      ref.invalidate(quizListProvider(classId));
      return attempt;
    } on ApiException catch (e) {
      final keyed = quiz.questions.every((q) => q.answer != null);
      if (!e.unreachable || !keyed) rethrow;
    }
    final pending = PendingAttempt(
      id: id,
      classId: classId,
      quizId: quiz.summary.id,
      answers: {
        for (final MapEntry(:key, :value) in answers.entries)
          key: Map.of(value),
      },
      submittedAt: submittedAt,
    );
    await _save(
      StudyQueue(
        reviews: state.reviews,
        attempts: [...state.attempts, pending],
      ),
    );
    return gradeAttempt(
      quiz,
      pending.answers,
      id: id,
      submittedAt: submittedAt,
    );
  }

  /// The student's verdict on a short answer in an attempt still queued here;
  /// the desktop takes it as given when the attempt is sent. Returns the
  /// attempt graded again.
  Future<QuizAttempt> selfGradePending(
    Quiz quiz,
    QuizAttempt attempt,
    String questionId,
    bool correct,
  ) async {
    await _ready;
    final index = state.attempts.indexWhere((a) => a.id == attempt.id);
    if (index < 0) return attempt; // Sent meanwhile; the desktop graded it.
    final queued = state.attempts[index];
    final answers = {
      ...queued.answers,
      questionId: {...?queued.answers[questionId], 'self_grade': correct},
    };
    final updated = PendingAttempt(
      id: queued.id,
      classId: queued.classId,
      quizId: queued.quizId,
      answers: answers,
      submittedAt: queued.submittedAt,
    );
    await _save(
      StudyQueue(
        reviews: state.reviews,
        attempts: [...state.attempts]..[index] = updated,
      ),
    );
    return gradeAttempt(
      quiz,
      answers,
      id: queued.id,
      submittedAt: queued.submittedAt,
    );
  }

  /// Sends what's queued, oldest first. Stops at the first item the computer
  /// doesn't answer, to try again later; drops any it refuses.
  Future<void> flush() => _flushing ??= _flush().whenComplete(() {
    _flushing = null;
    _sending = null;
  });

  Future<void> _flush() async {
    await _ready;
    final touched = <String>{};
    try {
      while (state.reviews.isNotEmpty) {
        final r = state.reviews.first;
        _sending = r.id;
        if (!await _send(
          r.id,
          () => _api.reviewCard(
            r.classId,
            r.deckId,
            r.cardId,
            r.rating,
            clientReviewId: r.id,
            reviewedAt: r.reviewedAt,
          ),
        )) {
          return;
        }
        touched.add(r.classId);
        await _save(
          StudyQueue(
            reviews: state.reviews.where((x) => x.id != r.id).toList(),
            attempts: state.attempts,
          ),
        );
      }
      _sending = null;
      while (state.attempts.isNotEmpty) {
        final a = state.attempts.first;
        if (!await _send(
          a.id,
          () => _api.submitQuizAttempt(
            a.classId,
            a.quizId,
            a.answers,
            clientAttemptId: a.id,
            submittedAt: a.submittedAt,
          ),
        )) {
          return;
        }
        touched.add(a.classId);
        await _save(
          StudyQueue(
            reviews: state.reviews,
            attempts: state.attempts.where((x) => x.id != a.id).toList(),
          ),
        );
      }
    } finally {
      for (final classId in touched) {
        ref.invalidate(deckListProvider(classId));
        ref.invalidate(quizListProvider(classId));
      }
    }
  }

  /// Whether the item is done with: sent, or refused for good.
  Future<bool> _send(String id, Future<Object?> Function() call) async {
    try {
      await call();
      return true;
    } on ApiException catch (e) {
      final status = e.statusCode;
      if (status == null || status >= 500 || status == 401 || status == 429) {
        return false;
      }
      _refused[id] = e.detail;
      return true;
    }
  }

  /// Back in reach of the computer: send what's queued, then refresh the
  /// study material kept for offline use.
  Future<void> sync() async {
    await flush();
    if (!state.isEmpty) return; // Still unreachable; the next connect retries.
    try {
      final api = _api;
      for (final c in await api.listClasses()) {
        for (final deck in await api.listDecks(c.id)) {
          await api.listCards(c.id, deck.id);
        }
        for (final quiz in await api.listQuizzes(c.id)) {
          await api.getQuiz(c.id, quiz.id, includeAnswers: true);
        }
      }
    } on ApiException {
      // Dropped again partway; what was fetched is kept.
    }
    ref.invalidate(deckListProvider);
    ref.invalidate(quizListProvider);
  }
}

final studySyncProvider = NotifierProvider<StudySyncNotifier, StudyQueue>(
  StudySyncNotifier.new,
);
