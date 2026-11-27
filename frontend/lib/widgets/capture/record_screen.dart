import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../config/theme.dart';
import '../../providers/capture_provider.dart';
import '../../services/capture.dart';

/// Records a lecture on the phone. Returns the finished file's path, or null
/// if nothing was kept. The desktop transcribes it like any uploaded audio.
Future<String?> recordLecture(BuildContext context) => Navigator.of(context)
    .push<String>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => const RecordScreen(),
      ),
    );

/// Keeps the screen on while recording. Missing (tests, desktop) is fine.
Future<void> _keepScreenOn(bool on) async {
  try {
    await WakelockPlus.toggle(enable: on);
  } catch (_) {}
}

enum _State { asking, denied, ready, recording, paused, finishing }

class RecordScreen extends ConsumerStatefulWidget {
  const RecordScreen({super.key});

  @override
  ConsumerState<RecordScreen> createState() => _RecordScreenState();
}

class _RecordScreenState extends ConsumerState<RecordScreen> {
  late final LectureRecorder _recorder = ref.read(lectureRecorderProvider);
  var _state = _State.asking;

  /// Time recorded, not counting pauses.
  final _clock = Stopwatch();
  Timer? _tick;
  StreamSubscription<double>? _levels;
  double _level = 0;

  bool get _started => _state == _State.recording || _state == _State.paused;

  @override
  void initState() {
    super.initState();
    _askPermission();
  }

  Future<void> _askPermission() async {
    final allowed = await _recorder.hasPermission();
    if (!mounted) return;
    setState(() => _state = allowed ? _State.ready : _State.denied);
  }

  @override
  void dispose() {
    _tick?.cancel();
    _levels?.cancel();
    if (_started) unawaited(_recorder.cancel());
    unawaited(_keepScreenOn(false));
    super.dispose();
  }

  Future<void> _start() async {
    final path =
        '${(await Directory.systemTemp.createTemp('hypatia-recording-')).path}'
        '${Platform.pathSeparator}recording.m4a';
    await _recorder.start(path);
    // Android stops a backgrounded app's microphone, so the screen stays on.
    await _keepScreenOn(true);
    _clock.start();
    _tick = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => setState(() {}),
    );
    _levels = _recorder.levels().listen(
      // -50 dBFS and quieter shows as silence.
      (db) => setState(() => _level = ((db + 50) / 50).clamp(0.0, 1.0)),
    );
    if (mounted) setState(() => _state = _State.recording);
  }

  Future<void> _pauseOrResume() async {
    if (_state == _State.recording) {
      await _recorder.pause();
      _clock.stop();
      setState(() {
        _state = _State.paused;
        _level = 0;
      });
    } else {
      await _recorder.resume();
      _clock.start();
      setState(() => _state = _State.recording);
    }
  }

  Future<void> _finish() async {
    setState(() => _state = _State.finishing);
    _clock.stop();
    _tick?.cancel();
    await _levels?.cancel();
    final path = await _recorder.stop();
    await _keepScreenOn(false);
    if (!mounted) return;
    Navigator.of(context).pop(path);
  }

  /// Leaving with a recording under way throws it away, so ask first.
  Future<void> _leave() async {
    if (!_started) {
      Navigator.of(context).pop();
      return;
    }
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard this recording?'),
        content: const Text("It hasn't been added to the class."),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep recording'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (discard ?? false) {
      setState(() => _state = _State.ready); // dispose() won't cancel twice
      await _recorder.cancel();
      if (mounted) Navigator.of(context).pop();
    }
  }

  static String _elapsed(Duration d) {
    String two(int n) => n.toString().padLeft(2, '0');
    final h = d.inHours;
    final m = two(d.inMinutes % 60);
    final s = two(d.inSeconds % 60);
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_started,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.close),
            tooltip: 'Close',
            onPressed: _state == _State.finishing ? null : _leave,
          ),
          title: const Text('Record a lecture'),
        ),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: switch (_state) {
                  _State.asking => const CircularProgressIndicator(),
                  _State.denied => Text(
                    "Hypatia can't use the microphone. Allow it in this "
                    "phone's settings to record.",
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyLarge,
                  ),
                  _ => _controls(theme),
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _controls(ThemeData theme) {
    final recording = _state == _State.recording;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          _elapsed(_clock.elapsed),
          style: theme.textTheme.displayMedium?.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 8),
        Text(switch (_state) {
          _State.recording => 'Recording',
          _State.paused => 'Paused',
          _State.finishing => 'Saving…',
          _ => 'Ready',
        }, style: theme.textTheme.titleMedium),
        const SizedBox(height: 16),
        Semantics(
          label: 'Input level',
          child: LinearProgressIndicator(
            value: recording ? _level : 0,
            minHeight: 8,
            borderRadius: HypatiaTokens.corners,
          ),
        ),
        const SizedBox(height: 32),
        if (!_started && _state != _State.finishing)
          FilledButton.icon(
            onPressed: _start,
            icon: const Icon(Icons.fiber_manual_record),
            label: const Text('Start recording'),
          )
        else
          Wrap(
            spacing: 12,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: _state == _State.finishing ? null : _pauseOrResume,
                icon: Icon(recording ? Icons.pause : Icons.play_arrow),
                label: Text(recording ? 'Pause' : 'Resume'),
              ),
              FilledButton.icon(
                onPressed: _state == _State.finishing ? null : _finish,
                icon: const Icon(Icons.stop),
                label: const Text('Stop and add'),
              ),
            ],
          ),
        const SizedBox(height: 24),
        Text(
          'Keep Hypatia open while recording: the screen stays on. When you '
          'stop, the recording is added to this class and transcribed on '
          'your computer.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }
}
