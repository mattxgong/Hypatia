import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../config/theme.dart';
import '../../models/study.dart';
import '../../providers/chat_provider.dart';
import '../../providers/class_provider.dart';
import '../../providers/study_provider.dart';
import '../../providers/study_sync_provider.dart';
import '../../services/api_client.dart';
import '../../services/offline_store.dart';
import '../../utils/window_size.dart';
import '../common/error_card.dart';
import '../common/wiki_markdown.dart';
import 'flashcard_review.dart' show studyMarkdownStyle;
import 'session_summary.dart';

/// Center-panel practice quiz: answer every question, submit, review results.
class QuizView extends ConsumerStatefulWidget {
  const QuizView({super.key, required this.quizId});

  final String quizId;

  @override
  ConsumerState<QuizView> createState() => _QuizViewState();
}

/// Asks before Back leaves a quiz with answers not yet submitted. They're
/// kept either way; this catches a Back made by accident.
Future<bool> confirmLeaveQuiz(BuildContext context) async {
  final leave = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Leave this quiz?'),
      content: const Text(
        "Your answers are kept, so you can carry on when you open it again. "
        "It isn't submitted yet.",
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Keep answering'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Leave'),
        ),
      ],
    ),
  );
  return leave ?? false;
}

/// Answers typed into each quiz, kept when the user opens a wiki page
/// mid-quiz and comes back (they were lost with the widget before). They're
/// also saved to [offlineStoreProvider], so on a phone they survive the app
/// closing.
final _quizDraftsProvider =
    Provider.family<Map<String, Map<String, dynamic>>, String>((ref, quizId) {
      ref.keepAlive();
      return {};
    });

class _QuizViewState extends ConsumerState<QuizView> {
  late final Map<String, Map<String, dynamic>> _answers = ref.read(
    _quizDraftsProvider(widget.quizId),
  );
  QuizAttempt? _attempt;
  bool _submitting = false;
  String? _grading;

  /// The question the arrow and number keys act on.
  int _current = 0;
  final _focusNode = FocusNode();
  final _cardKeys = <String, GlobalKey>{};

  /// Answers saved earlier are read before the questions are built, since
  /// a text answer takes its starting text only once.
  bool _draftLoaded = false;
  Timer? _saveDraft;

  String get _draftKey => 'quiz-draft:${widget.quizId}';

  @override
  void initState() {
    super.initState();
    _loadDraft();
  }

  Future<void> _loadDraft() async {
    if (_answers.isEmpty) {
      final saved = await ref.read(offlineStoreProvider).read(_draftKey);
      if (saved is Map<String, dynamic>) {
        for (final MapEntry(:key, :value) in saved.entries) {
          if (value is Map<String, dynamic>) _answers[key] = value;
        }
      }
    }
    if (!mounted) return;
    setState(() => _draftLoaded = true);
    _syncProgress();
  }

  /// Saves the answers a moment after the last change (typing changes them
  /// on every key), or clears the saved copy once there are none.
  void _scheduleDraftSave() {
    _saveDraft?.cancel();
    _saveDraft = Timer(const Duration(milliseconds: 400), _writeDraft);
  }

  void _writeDraft() {
    _saveDraft?.cancel();
    _saveDraft = null;
    unawaited(
      ref
          .read(offlineStoreProvider)
          .write(_draftKey, _answers.isEmpty ? null : Map.of(_answers)),
    );
  }

  void _syncProgress() {
    final inProgress =
        _attempt == null && _answers.values.any((r) => _isAnswered(r));
    if (ref.read(quizInProgressProvider) != inProgress) {
      ref.read(quizInProgressProvider.notifier).state = inProgress;
    }
  }

  @override
  void deactivate() {
    if (_saveDraft != null) _writeDraft();
    super.deactivate();
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  static const _digits = [
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
    LogicalKeyboardKey.digit8,
    LogicalKeyboardKey.digit9,
  ];

  /// Left/right move between questions; 1-9 pick a choice (1 = true, 2 = false
  /// for true/false). Keys belong to a focused text field, and shortcuts with
  /// a modifier to the app, so both are left alone.
  KeyEventResult _onKey(Quiz quiz, KeyEvent event) {
    if (event is! KeyDownEvent || quiz.questions.isEmpty) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed ||
        keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused?.findAncestorStateOfType<EditableTextState>() != null) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowLeft) {
      final step = key == LogicalKeyboardKey.arrowRight ? 1 : -1;
      _goTo(quiz, (_current + step).clamp(0, quiz.questions.length - 1));
      return KeyEventResult.handled;
    }
    final digit = _digits.indexOf(key);
    if (digit < 0 || _attempt != null) return KeyEventResult.ignored;
    final question =
        quiz.questions[_current.clamp(0, quiz.questions.length - 1)];
    final response = switch (question.type) {
      QuestionType.mcq when digit < question.options.length => {
        'choice': digit,
      },
      QuestionType.trueFalse when digit < 2 => {'value': digit == 0},
      _ => null,
    };
    if (response == null) return KeyEventResult.ignored;
    _answer(question.id, response);
    return KeyEventResult.handled;
  }

  void _goTo(Quiz quiz, int index) {
    setState(() => _current = index);
    final card = _cardKeys[quiz.questions[index].id]?.currentContext;
    if (card != null) {
      Scrollable.ensureVisible(
        card,
        alignment: 0.1,
        duration: MediaQuery.of(context).disableAnimations
            ? Duration.zero
            : const Duration(milliseconds: 200),
      );
    }
  }

  Future<void> _submit(String classId, Quiz quiz) async {
    final unanswered = quiz.questions
        .where((q) => !_isAnswered(_answers[q.id]))
        .length;
    if (unanswered > 0 && !await _confirmSubmit(unanswered)) return;
    if (!mounted) return;
    setState(() => _submitting = true);
    try {
      final attempt = await ref
          .read(studySyncProvider.notifier)
          .submitAttempt(classId, quiz, Map.of(_answers));
      if (!mounted) return;
      setState(() => _attempt = attempt);
      _answers.clear(); // submitted: no draft to come back to
      _writeDraft();
      _syncProgress();
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Submit failed: ${e.detail}')));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<bool> _confirmSubmit(int unanswered) async {
    final submit = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          unanswered == 1
              ? '1 question is unanswered'
              : '$unanswered questions are unanswered',
        ),
        content: const Text('Unanswered questions score zero.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep answering'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Submit anyway'),
          ),
        ],
      ),
    );
    return submit ?? false;
  }

  void _retake() {
    setState(() {
      _answers.clear();
      _attempt = null;
      _current = 0;
    });
    _writeDraft();
    _syncProgress();
  }

  Future<void> _selfGrade(
    String classId,
    Quiz quiz,
    String questionId,
    bool correct,
  ) async {
    final attempt = _attempt;
    if (_grading != null) return;
    setState(() => _grading = questionId);
    if (attempt == null) return;
    try {
      final updated = attempt.pending
          ? await ref
                .read(studySyncProvider.notifier)
                .selfGradePending(quiz, attempt, questionId, correct)
          : await ref.read(apiClientProvider).selfGradeAttempt(
              classId,
              quiz.summary.id,
              attempt.id,
              {questionId: correct},
            );
      if (!mounted) return;
      setState(() => _attempt = updated);
      ref.invalidate(quizListProvider(classId));
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not save: ${e.detail}')));
      }
    } finally {
      if (mounted) setState(() => _grading = null);
    }
  }

  void _answer(String questionId, Map<String, dynamic> response) {
    if (_attempt != null) return;
    final wasAnswered = _isAnswered(_answers[questionId]);
    _answers[questionId] = response;
    _scheduleDraftSave();
    _syncProgress();
    // Typing only matters to the rest of the quiz when a question goes from
    // blank to answered or back; rebuilding every card per keystroke is waste.
    if (!response.containsKey('text') || wasAnswered != _isAnswered(response)) {
      setState(() {});
    }
  }

  static bool _isAnswered(Map<String, dynamic>? response) {
    if (response == null) return false;
    final text = response['text'];
    return text is! String || text.trim().isNotEmpty;
  }

  @override
  Widget build(BuildContext context) {
    final classId = ref.watch(currentClassIdProvider);
    if (classId == null) return const SizedBox.shrink();
    final key = (classId: classId, quizId: widget.quizId);
    final quizAsync = ref.watch(quizProvider(key));
    if (!_draftLoaded) return const Center(child: CircularProgressIndicator());

    return quizAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(
        child: SingleChildScrollView(
          child: ErrorCard(
            error: e,
            onRetry: () => ref.invalidate(quizProvider(key)),
          ),
        ),
      ),
      data: (quiz) => Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: (_, event) => _onKey(quiz, event),
        child: _buildQuiz(context, classId, quiz),
      ),
    );
  }

  /// Starts a tutoring chat about this attempt's mistakes and shows the chat.
  void _reviewMistakes(String classId, QuizAttempt attempt) {
    final sent = ref
        .read(chatMessagesProvider(classId).notifier)
        .sendMessage('/review-quiz ${attempt.id}');
    if (sent) ref.read(chatRevealRequestProvider.notifier).state++;
  }

  Widget _buildQuiz(BuildContext context, String classId, Quiz quiz) {
    final theme = Theme.of(context);
    final attempt = _attempt;
    final results = {
      for (final r in attempt?.results ?? const <QuestionResult>[])
        r.questionId: r,
    };
    final answered = quiz.questions
        .where((q) => _isAnswered(_answers[q.id]))
        .length;

    return LayoutBuilder(
      builder: (context, constraints) {
        // A phone-width pane: icon buttons in the header, less padding.
        final narrow = constraints.maxWidth < narrowPaneWidth;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: narrow ? 16 : 24,
                vertical: 12,
              ),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: theme.dividerColor)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.quiz_outlined, size: 20),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          quiz.summary.name,
                          style: theme.textTheme.titleMedium,
                        ),
                        Text(
                          attempt == null
                              ? '$answered of ${quiz.questions.length} answered'
                              : 'Score: ${formatScore(attempt.score)} / '
                                    '${formatScore(attempt.maxScore)}',
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  if (attempt == null)
                    FilledButton(
                      onPressed: _submitting || answered == 0
                          ? null
                          : () => _submit(classId, quiz),
                      child: _submitting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Submit'),
                    )
                  else if (narrow) ...[
                    if (!attempt.pending && attempt.results.any(isMistake))
                      IconButton.filledTonal(
                        onPressed: () => _reviewMistakes(classId, attempt),
                        icon: const Icon(Icons.school_outlined),
                        tooltip: 'Review my mistakes',
                      ),
                    IconButton.outlined(
                      onPressed: _retake,
                      icon: const Icon(Icons.replay),
                      tooltip: 'Retake',
                    ),
                  ] else ...[
                    if (!attempt.pending && attempt.results.any(isMistake)) ...[
                      FilledButton.tonalIcon(
                        onPressed: () => _reviewMistakes(classId, attempt),
                        icon: const Icon(Icons.school_outlined, size: 16),
                        label: const Text('Review my mistakes'),
                      ),
                      const SizedBox(width: 8),
                    ],
                    OutlinedButton.icon(
                      onPressed: _retake,
                      icon: const Icon(Icons.replay, size: 16),
                      label: const Text('Retake'),
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              child: ListView.builder(
                padding: EdgeInsets.all(narrow ? 12 : 24),
                itemCount: quiz.questions.length + (attempt == null ? 0 : 1),
                itemBuilder: (context, index) {
                  if (attempt != null) {
                    if (index == 0) {
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 24),
                        child: Column(
                          children: [
                            if (attempt.pending) const _PendingNotice(),
                            SessionSummary(
                              score: attempt.score,
                              maxScore: attempt.maxScore,
                              weak: weakPages(
                                quiz.questions
                                    .where(
                                      (q) => (results[q.id]?.score ?? 0) < 0.5,
                                    )
                                    .map((q) => q.pagePaths),
                              ),
                            ),
                          ],
                        ),
                      );
                    }
                    index--;
                  }
                  final question = quiz.questions[index];
                  return Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 760),
                      child: _QuestionCard(
                        key: _cardKeys.putIfAbsent(question.id, GlobalKey.new),
                        current: index == _current,
                        number: index + 1,
                        question: question,
                        response: _answers[question.id],
                        result: results[question.id],
                        onAnswer: (response) {
                          _current = index;
                          _answer(question.id, response);
                        },
                        grading: _grading == question.id,
                        onSelfGrade: (correct) =>
                            _selfGrade(classId, quiz, question.id, correct),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Over an attempt graded on the phone while the computer was out of reach.
class _PendingNotice extends StatelessWidget {
  const _PendingNotice();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      color: theme.colorScheme.tertiaryContainer,
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(
              Icons.cloud_off_outlined,
              color: theme.colorScheme.onTertiaryContainer,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Graded on this phone while your computer is out of reach. '
                "It's saved there when it's back, and short answers you "
                "haven't checked are graded then.",
                style: TextStyle(color: theme.colorScheme.onTertiaryContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuestionCard extends ConsumerWidget {
  const _QuestionCard({
    super.key,
    this.current = false,
    required this.number,
    required this.question,
    required this.response,
    required this.result,
    required this.onAnswer,
    required this.onSelfGrade,
    this.grading = false,
  });

  /// The question the keyboard acts on; outlined.
  final bool current;
  final int number;
  final QuizQuestion question;
  final Map<String, dynamic>? response;
  final QuestionResult? result;
  final ValueChanged<Map<String, dynamic>> onAnswer;
  final ValueChanged<bool> onSelfGrade;

  /// The self-grade is being saved; its buttons are disabled meanwhile.
  final bool grading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final style = studyMarkdownStyle(theme);
    final result = this.result;
    final graded = result != null;

    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      shape: RoundedRectangleBorder(
        borderRadius: HypatiaTokens.corners,
        side: current
            ? BorderSide(
                color: theme.colorScheme.primary.withValues(alpha: 0.6),
              )
            : BorderSide.none,
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // The result goes under the title when a phone has no room
            // beside it.
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                Text(
                  'Question $number · ${question.type.label} · '
                  '${question.points} ${question.points == 1 ? 'point' : 'points'}',
                  style: theme.textTheme.labelMedium,
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (question.stale)
                      Tooltip(
                        message:
                            'The wiki page behind this question has changed',
                        child: Icon(
                          Icons.update,
                          size: 16,
                          color: theme.colorScheme.tertiary,
                        ),
                      ),
                    if (result != null) _ResultBadge(result: result),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            WikiMarkdown(
              data: question.prompt,
              styleSheet: style,
              scrollable: false,
            ),
            const SizedBox(height: 12),
            _AnswerInput(
              question: question,
              response: response,
              expected: result?.expected,
              enabled: !graded,
              onAnswer: onAnswer,
            ),
            if (result?.feedback case final feedback?) ...[
              const SizedBox(height: 8),
              Text('Feedback', style: theme.textTheme.labelMedium),
              const SizedBox(height: 2),
              Text(feedback),
            ],
            if (result != null && result.needsSelfReview) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text('Compare with the model answer:'),
                  OutlinedButton.icon(
                    onPressed: grading ? null : () => onSelfGrade(true),
                    icon: const Icon(Icons.check, size: 16),
                    label: const Text('I got it right'),
                  ),
                  OutlinedButton.icon(
                    onPressed: grading ? null : () => onSelfGrade(false),
                    icon: const Icon(Icons.close, size: 16),
                    label: const Text('I got it wrong'),
                  ),
                  if (grading)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                ],
              ),
            ],
            if (result?.explanation case final explanation?) ...[
              const Divider(height: 24),
              Text('Explanation', style: theme.textTheme.labelMedium),
              const SizedBox(height: 4),
              WikiMarkdown(
                data: explanation,
                styleSheet: style,
                scrollable: false,
              ),
            ],
            if (graded && question.pagePaths.isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => openWikiPage(ref, question.pagePaths.first),
                  icon: const Icon(Icons.menu_book_outlined, size: 16),
                  label: const Text('Open source page'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ResultBadge extends StatelessWidget {
  const _ResultBadge({required this.result});

  final QuestionResult result;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (icon, color, label) = switch (result.status) {
      'unanswered' => (Icons.remove_circle_outline, scheme.outline, 'Skipped'),
      'needs_self_review' => (
        Icons.help_outline,
        scheme.tertiary,
        'Check yourself',
      ),
      _ when result.correct == true => (
        Icons.check_circle,
        HypatiaTokens.of(context).success,
        'Correct',
      ),
      _ when result.score > 0 => (
        Icons.timelapse,
        scheme.tertiary,
        '${(result.score * 100).round()}%',
      ),
      _ => (Icons.cancel, scheme.error, 'Incorrect'),
    };
    final graded = result.grader == 'ai' ? '$label (AI graded)' : label;
    // Partial credit in points, e.g. "1.5 / 3"; nothing until a short answer is checked.
    final earned = result.needsSelfReview
        ? ''
        : ' · ${formatScore(result.score * result.points)} / ${result.points}';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 4),
        Text('$graded$earned', style: TextStyle(color: color)),
      ],
    );
  }
}

class _AnswerInput extends StatelessWidget {
  const _AnswerInput({
    required this.question,
    required this.response,
    required this.expected,
    required this.enabled,
    required this.onAnswer,
  });

  final QuizQuestion question;
  final Map<String, dynamic>? response;
  final Map<String, dynamic>? expected;
  final bool enabled;
  final ValueChanged<Map<String, dynamic>> onAnswer;

  @override
  Widget build(BuildContext context) {
    switch (question.type) {
      case QuestionType.mcq:
        return _ChoiceList(
          options: question.options,
          selected: response?['choice'] as int?,
          correct: expected?['choice'] as int?,
          enabled: enabled,
          onSelect: (i) => onAnswer({'choice': i}),
        );
      case QuestionType.trueFalse:
        final value = response?['value'] as bool?;
        final correct = expected?['value'] as bool?;
        return Wrap(
          spacing: 8,
          children: [
            for (final option in const [true, false])
              ChoiceChip(
                label: Text(option ? 'True' : 'False'),
                selected: value == option,
                avatar: correct == option
                    ? const Icon(Icons.check, size: 16)
                    : null,
                onSelected: enabled ? (_) => onAnswer({'value': option}) : null,
              ),
          ],
        );
      case QuestionType.matching:
        return _MatchingInput(
          question: question,
          pairs: (response?['pairs'] as List<dynamic>?)?.cast<int?>(),
          expected: (expected?['pairs'] as List<dynamic>?)?.cast<int>(),
          enabled: enabled,
          onChanged: (pairs) => onAnswer({'pairs': pairs}),
        );
      case QuestionType.fill:
        return _TextAnswer(
          initial: response?['text'] as String? ?? '',
          answer: (expected?['accepted'] as List<dynamic>?)
              ?.cast<String>()
              .join(' / '),
          enabled: enabled,
          onChanged: (text) => onAnswer({'text': text}),
        );
      case QuestionType.short:
        return _TextAnswer(
          initial: response?['text'] as String? ?? '',
          answer: expected?['reference'] as String?,
          answerLabel: 'Model answer',
          multiline: true,
          enabled: enabled,
          onChanged: (text) => onAnswer({'text': text}),
        );
    }
  }
}

class _ChoiceList extends StatelessWidget {
  const _ChoiceList({
    required this.options,
    required this.selected,
    required this.correct,
    required this.enabled,
    required this.onSelect,
  });

  final List<String> options;
  final int? selected;
  final int? correct;
  final bool enabled;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      children: [
        for (var i = 0; i < options.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Material(
              shape: RoundedRectangleBorder(
                borderRadius: HypatiaTokens.corners,
                side: BorderSide(
                  color: correct == i
                      ? HypatiaTokens.of(context).success
                      : selected == i
                      ? theme.colorScheme.primary
                      : theme.dividerColor,
                  width: correct == i || selected == i ? 2 : 1,
                ),
              ),
              child: InkWell(
                borderRadius: HypatiaTokens.corners,
                onTap: enabled ? () => onSelect(i) : null,
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        selected == i
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        size: 18,
                        semanticLabel: 'Option ${String.fromCharCode(65 + i)}',
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        // Selection gestures would otherwise swallow the tap.
                        child: IgnorePointer(
                          child: WikiMarkdown(
                            data: options[i],
                            styleSheet: studyMarkdownStyle(theme),
                            scrollable: false,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _MatchingInput extends StatelessWidget {
  const _MatchingInput({
    required this.question,
    required this.pairs,
    required this.expected,
    required this.enabled,
    required this.onChanged,
  });

  final QuizQuestion question;
  final List<int?>? pairs;
  final List<int>? expected;
  final bool enabled;
  final ValueChanged<List<int?>> onChanged;

  static String _letter(int index) => String.fromCharCode(65 + index);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final current = List<int?>.generate(
      question.left.length,
      (i) => pairs != null && i < pairs!.length ? pairs![i] : null,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var j = 0; j < question.right.length; j++)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${_letter(j)}.', style: theme.textTheme.titleSmall),
                const SizedBox(width: 8),
                Expanded(
                  child: WikiMarkdown(
                    data: question.right[j],
                    styleSheet: studyMarkdownStyle(theme),
                    scrollable: false,
                  ),
                ),
              ],
            ),
          ),
        const Divider(),
        for (var i = 0; i < question.left.length; i++)
          Row(
            children: [
              Expanded(child: Text(question.left[i])),
              DropdownButton<int>(
                hint: const Text('Pick'),
                value: current[i],
                onChanged: enabled
                    ? (v) => onChanged([...current]..[i] = v)
                    : null,
                items: [
                  for (var j = 0; j < question.right.length; j++)
                    DropdownMenuItem(value: j, child: Text(_letter(j))),
                ],
              ),
              if (expected != null && i < expected!.length) ...[
                const SizedBox(width: 8),
                Text(
                  current[i] == expected![i]
                      ? '\u2713'
                      : '\u2192 ${_letter(expected![i])}',
                  style: TextStyle(
                    color: current[i] == expected![i]
                        ? HypatiaTokens.of(context).success
                        : theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
      ],
    );
  }
}

class _TextAnswer extends StatefulWidget {
  const _TextAnswer({
    required this.initial,
    required this.answer,
    required this.enabled,
    required this.onChanged,
    this.answerLabel = 'Answer',
    this.multiline = false,
  });

  final String initial;

  /// Shown once graded.
  final String? answer;
  final String answerLabel;
  final bool multiline;
  final bool enabled;
  final ValueChanged<String> onChanged;

  @override
  State<_TextAnswer> createState() => _TextAnswerState();
}

class _TextAnswerState extends State<_TextAnswer> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void didUpdateWidget(_TextAnswer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initial.isEmpty && _controller.text.isNotEmpty) {
      _controller.clear();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final answer = widget.answer;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _controller,
          enabled: widget.enabled,
          minLines: widget.multiline ? 2 : 1,
          maxLines: widget.multiline ? 6 : 1,
          decoration: const InputDecoration(labelText: 'Your answer'),
          onChanged: widget.onChanged,
        ),
        if (answer != null && answer.isNotEmpty) ...[
          const SizedBox(height: 6),
          WikiMarkdown(
            data: '**${widget.answerLabel}:** $answer',
            styleSheet: studyMarkdownStyle(Theme.of(context)),
            scrollable: false,
          ),
        ],
      ],
    );
  }
}
