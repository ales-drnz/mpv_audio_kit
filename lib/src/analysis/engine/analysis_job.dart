// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:async';

import 'package:meta/meta.dart';

import '../../internals/core/mpv_requests.dart';

/// A piece of work that a listener can stop, pause and resume.
@internal
final class AnalysisJob {
  Object? _stopped;
  void Function()? _abort;
  bool _finishes = false;
  final Completer<void> _end = Completer<void>();
  Completer<void>? _paused;

  /// Whether [stop] was called.
  bool get stopped => _stopped != null;

  /// Ends the work, which throws [why] from its next step, and aborts the
  /// command in flight, unless a listener left one that is to finish.
  void stop(Object why) {
    if (stopped) return;
    _stopped = why;
    if (!_finishes || why is! AnalysisCancelled) _abort?.call();
    _end.complete();
    resume();
  }

  /// Holds the work before its next step.
  void pause() => _paused ??= Completer<void>();

  /// Lets it go on.
  void resume() {
    _paused?.complete();
    _paused = null;
  }

  /// Completes when the work may take its next step.
  Future<void> turn() async {
    while (_paused != null) {
      await _paused!.future;
    }
    check();
  }

  /// Throws when the work was stopped.
  void check() {
    final why = _stopped;
    if (why != null) throw why;
  }

  /// Waits for [other], which nothing can abort, or for [stop].
  Future<T> wait<T>(Future<T> other) async {
    check();
    await Future.any<void>([other, _end.future]);
    check();
    return other;
  }

  /// Waits for [time], or for [stop].
  Future<void> sleep(Duration time) async {
    check();
    final over = Completer<void>();
    final timer = Timer(time, over.complete);
    await Future.any<void>([over.future, _end.future]);
    timer.cancel();
    check();
  }

  /// Runs [query] so that [stop] aborts it. With [finishes] a listener that
  /// leaves does not.
  Future<(int, Object?)> run(MpvQuery query, {bool finishes = false}) async {
    _abort = query.abort;
    _finishes = finishes;
    try {
      return await query.reply;
    } finally {
      _abort = null;
      check();
    }
  }
}

/// A listener left: what [AnalysisJob.stop] throws in work nobody waits for.
@internal
final class AnalysisCancelled implements Exception {
  /// Creates it.
  const AnalysisCancelled();
}

/// A stream of what [work] emits, which starts with its listener, pauses
/// with it, and stops when it leaves.
@internal
Stream<T> jobStream<T>(
  Future<void> Function(AnalysisJob job, void Function(T) emit) work, {
  void Function(AnalysisJob job)? onStart,
  void Function(AnalysisJob job)? onDone,
}) {
  final job = AnalysisJob();
  late final StreamController<T> out;
  Future<void> run() async {
    onStart?.call(job);
    try {
      await work(job, (value) {
        if (!job.stopped) out.add(value);
      });
    } on AnalysisCancelled {
      // The listener left.
    } catch (e, st) {
      if (out.hasListener) out.addError(e, st);
    }
    onDone?.call(job);
    unawaited(out.close());
  }

  out = StreamController<T>(
    onListen: () => unawaited(run()),
    onPause: job.pause,
    onResume: job.resume,
    onCancel: () => job.stop(const AnalysisCancelled()),
  );
  return out.stream;
}
