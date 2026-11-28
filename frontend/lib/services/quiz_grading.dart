import '../models/study.dart';

// Grades a quiz on the phone while the desktop is out of reach. It follows
// backend/app/services/study/grading.py; when the attempt is sent, the
// desktop grades it again and its result is the one kept.

final _articles = RegExp(r'^(?:the|a|an)\s+');
// A signed or decimal number stays one token, so "-273" != "273".
final _tokens = RegExp(
  r'(?<![\p{L}\p{N}_])-?\p{N}+(?:\.\p{N}+)*|[\p{L}\p{N}_]+',
  unicode: true,
);

// Dart has no Unicode decomposition, so accents are folded from a table of
// the Latin letters that carry them. Others are compared as typed.
const _accented = {
  'a': 'àáâãäåāăą',
  'c': 'çćĉċč',
  'd': 'ďđ',
  'e': 'èéêëēĕėęě',
  'g': 'ĝğġģ',
  'h': 'ĥħ',
  'i': 'ìíîïĩīĭįı',
  'j': 'ĵ',
  'k': 'ķ',
  'l': 'ĺļľŀł',
  'n': 'ñńņňŉ',
  'o': 'òóôõöøōŏő',
  'r': 'ŕŗř',
  's': 'śŝşš',
  't': 'ţťŧ',
  'u': 'ùúûüũūŭůűų',
  'w': 'ŵ',
  'y': 'ýÿŷ',
  'z': 'źżž',
  'α': 'ά',
  'ε': 'έ',
  'η': 'ή',
  'ι': 'ίϊΐ',
  'ο': 'ό',
  'υ': 'ύϋΰ',
  'ω': 'ώ',
};
final _fold = {
  for (final MapEntry(key: plain, value: marked) in _accented.entries)
    for (final rune in marked.runes) rune: plain,
};

/// Case, accent, punctuation, article and plural-insensitive form of a typed
/// answer. An answer with no letters or digits is compared as typed.
String normalizeAnswer(String text) {
  final folded = StringBuffer();
  for (final rune in text.replaceAll('−', '-').toLowerCase().runes) {
    folded.write(_fold[rune] ?? String.fromCharCode(rune));
  }
  final lower = folded.toString();
  final words = [for (final m in _tokens.allMatches(lower)) m[0]!];
  if (words.isEmpty) return lower.trim();
  var normalized = words.join(' ').replaceFirst(_articles, '');
  if (normalized.endsWith('s') && !normalized.endsWith('ss')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized;
}

/// One question's result, as the desktop would grade it without AI: short
/// answers wait for the student's own verdict, or for the desktop.
QuestionResult gradeQuestion(
  QuizQuestion question,
  Map<String, dynamic>? response,
) {
  final answer = question.answer ?? const <String, dynamic>{};
  QuestionResult result(
    double score,
    bool? correct,
    String status, {
    String? grader,
  }) => QuestionResult(
    questionId: question.id,
    score: score,
    points: question.points,
    correct: correct,
    status: status,
    response: response,
    expected: answer,
    explanation: question.explanation,
    grader: grader,
  );
  QuestionResult marked(bool correct, {String? grader}) =>
      result(correct ? 1 : 0, correct, 'graded', grader: grader);
  final unanswered = result(0, false, 'unanswered');

  if (response == null || response.isEmpty) return unanswered;
  switch (question.type) {
    case QuestionType.mcq:
      return marked(response['choice'] == answer['choice']);
    case QuestionType.trueFalse:
      final value = response['value'];
      return marked(value is bool && value == answer['value']);
    case QuestionType.fill:
      final text = response['text'];
      if (text is! String || text.trim().isEmpty) return unanswered;
      final accepted = {
        for (final a in (answer['accepted'] as List<dynamic>? ?? const []))
          normalizeAnswer('$a'),
      };
      return marked(accepted.contains(normalizeAnswer(text)));
    case QuestionType.matching:
      final expected = answer['pairs'] as List<dynamic>? ?? const [];
      final given = response['pairs'];
      if (given is! List || expected.isEmpty) return unanswered;
      var hits = 0;
      for (var i = 0; i < expected.length; i++) {
        if (i < given.length && given[i] == expected[i]) hits++;
      }
      return result(hits / expected.length, hits == expected.length, 'graded');
    case QuestionType.short:
      final selfGrade = response['self_grade'];
      if (selfGrade is bool) return marked(selfGrade, grader: 'self');
      final text = response['text'];
      if (text is! String || text.trim().isEmpty) return unanswered;
      return result(0, null, 'needs_self_review');
  }
}

/// The whole attempt, graded here and marked [QuizAttempt.pending].
QuizAttempt gradeAttempt(
  Quiz quiz,
  Map<String, Map<String, dynamic>> answers, {
  required String id,
  required DateTime submittedAt,
}) {
  final results = [
    for (final q in quiz.questions) gradeQuestion(q, answers[q.id]),
  ];
  return QuizAttempt(
    id: id,
    score: results.fold(0.0, (sum, r) => sum + r.score * r.points),
    maxScore: quiz.questions.fold(0.0, (sum, q) => sum + q.points),
    results: results,
    createdAt: submittedAt,
    pending: true,
  );
}
