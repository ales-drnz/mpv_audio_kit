// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:async';

import 'package:mpv_audio_kit/src/backend/mpv_session.dart';
import 'package:mpv_audio_kit/src/internals/core/mpv_requests.dart';
import 'package:mpv_audio_kit/src/internals/event_loop/core_events.dart';
import 'package:mpv_audio_kit/src/mpv_bindings.dart' show MpvError;

/// [MpvRequests] in memory, without libmpv: the writes land in
/// [properties] and [nodes], the commands in [commands], and the reads
/// answer from [reads]. Every request goes into [requests] in the order it
/// was sent, so a test can check the order without a core.
base class FakeMpv implements MpvRequests {
  /// Property values: every accepted [setProperty] writes here.
  final Map<String, String> properties = {};

  /// Node values: every accepted [setNodeProperty] writes here.
  final Map<String, Object?> nodes = {};

  /// The commands sent, accepted or not.
  final List<List<String>> commands = [];

  /// The answers of [getProperty], by name. A missing name reads as
  /// [MpvError.mpvErrorPropertyUnavailable].
  final Map<String, (int, Object?)> reads = {};

  /// Every request as `kind name-or-args`, in the order sent.
  final List<String> requests = [];

  /// The ids [hookContinue] was called with.
  final List<int> continued = [];

  /// The levels [requestLogMessages] was called with.
  final List<String> logLevels = [];

  /// The rc of a write: success unless the test says otherwise. A refused
  /// write leaves [properties] or [nodes] as they were.
  int Function(String name, Object? value) writeRc = (_, _) =>
      MpvError.mpvErrorSuccess;

  /// The reply of a command: success with no result unless the test says
  /// otherwise.
  (int, Object?) Function(List<String> args) commandReply = (_) =>
      (MpvError.mpvErrorSuccess, null);

  /// Messages of [errorString], by code; `error <code>` otherwise.
  final Map<int, String> errorMessages = {};

  final List<Completer<void>> _held = [];
  bool _holding = false;

  /// From now on the replies wait until [release]; [settleWrites] waits
  /// for them too.
  void hold() => _holding = true;

  /// Delivers the held replies, in the order the requests went out.
  void release() {
    _holding = false;
    final held = List.of(_held);
    _held.clear();
    for (final c in held) {
      c.complete();
    }
  }

  /// Delivers the first held reply; the others still wait. Nothing when
  /// none is held.
  void releaseNext() {
    if (_held.isNotEmpty) _held.removeAt(0).complete();
  }

  Future<T> _reply<T>(T value) async {
    if (_holding) {
      final c = Completer<void>();
      _held.add(c);
      await c.future;
    }
    return value;
  }

  @override
  Future<int> setProperty(String name, String value) {
    requests.add('set $name');
    final rc = writeRc(name, value);
    if (rc >= 0) properties[name] = value;
    return _reply(rc);
  }

  @override
  Future<int> setNodeProperty(String name, Object? value) {
    requests.add('node $name');
    final rc = writeRc(name, value);
    if (rc >= 0) nodes[name] = value;
    return _reply(rc);
  }

  @override
  Future<(int, Object?)> command(List<String> args) {
    requests.add('command ${args.join(' ')}');
    commands.add(args);
    return _reply(commandReply(args));
  }

  /// The queries sent, answered by [queryReply], and which were aborted.
  final List<List<String>> queries = [];

  /// The indices in [queries] of those stopped.
  final List<int> aborted = [];

  /// The reply of a query: refused unless the test says otherwise.
  FutureOr<(int, Object?)> Function(List<String> args) queryReply = (_) =>
      (MpvError.mpvErrorInvalidParameter, null);

  @override
  MpvQuery query(List<String> args) {
    requests.add('query ${args.join(' ')}');
    final index = queries.length;
    queries.add(args);
    return (
      reply: Future.sync(() => queryReply(args)),
      abort: () => aborted.add(index),
    );
  }

  /// What the reply of a read of this name waits for, null for nothing.
  Future<void>? Function(String name)? beforeRead;

  @override
  Future<(int, Object?)> getProperty(String name, int format) async {
    requests.add('get $name');
    if (beforeRead?.call(name) case final wait?) await wait;
    return _reply(reads[name] ?? (MpvError.mpvErrorPropertyUnavailable, null));
  }

  @override
  Future<void> settleWrites() => Future.wait([for (final c in _held) c.future]);

  @override
  String errorString(int code) => errorMessages[code] ?? 'error $code';

  @override
  void hookContinue(int id) {
    requests.add('continue $id');
    continued.add(id);
  }

  @override
  void requestLogMessages(String level) {
    requests.add('log $level');
    logLevels.add(level);
  }
}

/// [MpvSession] in memory, for `Player.withSession`: the requests are
/// those of [FakeMpv], the core is a [recipe] and an event sink. [emit]
/// hands an event to the player as the event pump would, in order.
/// [startError] makes [start] throw, as a core that cannot start does.
final class FakeMpvSession extends FakeMpv implements MpvSession {
  /// The recipe [start] got; `null` before.
  CoreRecipe? recipe;

  /// Thrown by [start] when set.
  Object? startError;

  /// What [stop] returns: whether the event pump confirmed its exit.
  bool stopConfirms = true;

  /// The lifecycle calls, in order: start, track, untrack, requestStop,
  /// stop, close, terminateDestroy, hookAdd `<name> <priority>`.
  final List<String> lifecycle = [];

  void Function(MpvIsolateEvent event)? _onEvent;
  final Completer<void> _started = Completer<void>();

  /// Completes once [start] ran.
  Future<void> get started => _started.future;

  /// Hands [event] to the player. A read of `idle-active` answers from then
  /// on what its event told.
  void emit(MpvIsolateEvent event) {
    final onEvent = _onEvent;
    if (onEvent == null) throw StateError('emit before start');
    if (event case MpvEventPropertyInt(name: 'idle-active', :final value)) {
      reads['idle-active'] = (0, value == 0 ? 'no' : 'yes');
    }
    if (event case MpvEventStartFile(:final entryId)) _playing = entryId;
    if (event is MpvEventEndFile) _playing = null;
    onEvent(event);
  }

  /// Whether a stop ends the file that plays, as mpv does some time after
  /// its answer: END_FILE, then the loss of the path and of the duration.
  /// Off, the test emits them.
  bool unloads = true;

  int? _playing;

  @override
  Future<(int, Object?)> command(List<String> args) async {
    final reply = await super.command(args);
    final id = _playing;
    if (unloads && args.first == 'stop' && reply.$1 >= 0 && id != null) {
      Timer.run(() {
        if (_playing != id) return;
        endFile(id, reason: 2);
        emit(MpvEventPropertyUnavailable('path'));
        emit(MpvEventPropertyUnavailable('duration'));
      });
    }
    return reply;
  }

  /// Emits the START_FILE of entry [entryId].
  void startFile(int entryId) => emit(MpvEventStartFile(entryId));

  /// Emits the END_FILE of entry [entryId] with mpv's [reason] code
  /// (`MPV_END_FILE_REASON_*`: 0 eof, 2 stop, 3 quit, 4 error, 5 redirect)
  /// and [error] code, for the last entry or not, with the position,
  /// duration and read error fields of patch read_error and the open cause
  /// and error of patch open_error.
  void endFile(
    int entryId, {
    required int reason,
    int error = 0,
    bool lastEntry = false,
    double? position,
    double? duration,
    bool readError = false,
    int skippedSegments = 0,
    int openCause = 0,
    int openError = 0,
    int openRetryAfter = 0,
  }) => emit(
    MpvEventEndFile(
      entryId,
      reason,
      error,
      lastEntry: lastEntry,
      position: position,
      duration: duration,
      readError: readError,
      skippedSegments: skippedSegments,
      openCause: openCause,
      openError: openError,
      openRetryAfter: openRetryAfter,
    ),
  );

  @override
  Future<void> start(
    CoreRecipe recipe,
    void Function(MpvIsolateEvent event) onEvent,
  ) async {
    lifecycle.add('start');
    this.recipe = recipe;
    final error = startError;
    if (error != null) throw error;
    _onEvent = onEvent;
    _started.complete();
  }

  @override
  void onReply(int id, int error, Object? result) {}

  @override
  void onGetReply(int id, int error, Object? value) {}

  @override
  Future<void> hookAdd(String name, int priority) async {
    lifecycle.add('hookAdd $name $priority');
  }

  @override
  Future<bool> settleHookAdds(Duration bound) async => true;

  @override
  void track() => lifecycle.add('track');

  @override
  void untrack() => lifecycle.add('untrack');

  @override
  void requestStop() => lifecycle.add('requestStop');

  @override
  Future<bool> stop() async {
    lifecycle.add('stop');
    return stopConfirms;
  }

  @override
  void close() => lifecycle.add('close');

  @override
  Future<void> terminateDestroy() async => lifecycle.add('terminateDestroy');
}
