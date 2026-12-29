// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../events/player_exception.dart';
import '../internals/core/mpv_requests.dart';
import '../models/media.dart';

/// A [SamplesUnavailableException] for a track that is no longer there.
@internal
const trackGone = SamplesUnavailableException(
  SamplesUnavailableReason.trackGone,
);

/// An entry of the playlist, or the track that plays ([id] 0).
@internal
typedef AnalysedEntry = ({int id, Media? media, String uri});

/// What the analysis needs of the player.
@internal
abstract interface class AnalysisHost {
  /// Whether the player was disposed.
  bool get disposed;

  /// Runs a command of the track reader (patch track_reader of
  /// libmpv-scripts).
  MpvQuery query(List<String> args);

  /// Waits for the core, and names the entry at [index], or the track that
  /// plays for `null`. Throws [RangeError] outside the playlist.
  Future<AnalysedEntry> entryAt(int? index);

  /// Whether entry [id] plays or loads now, as far as the player was told:
  /// always for the 0 of the one that plays.
  bool plays(int id);

  /// What the entry [id] was loaded with, `null` when it is not known.
  Media? mediaOf(int id);

  /// How many files loaded or ended so far.
  int get filesSettled;

  /// Completes once a file loaded or ended after the first [settled].
  Future<void> fileSettled(int settled);

  /// The address to open for [entry], which does not play yet: `null` for
  /// its own. With [retry] the last one did not open.
  Future<String?> addressOf(AnalysedEntry entry, {required bool retry});
}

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

/// Which track a reader reads: what is the same when an entry measured
/// before it plays is the one that plays.
@internal
typedef TrackKey = ({
  int stream,
  int rate,
  int channels,
  int offset,
  int durationMicros,
});

/// A reader of the core, opened by `mak-track-open`.
@internal
final class NativeTrack {
  NativeTrack._(this._host, this._id, this.entry, this.key, this.seeks);

  final AnalysisHost _host;
  final int _id;

  /// The entry it reads, by the id of mpv.
  final int entry;

  /// The track and its format.
  final TrackKey key;

  /// Whether it reaches any sample without a decode from the start.
  final bool seeks;

  bool _closed = false;

  /// How long the file says it is.
  Duration? get duration => key.durationMicros > 0
      ? Duration(microseconds: key.durationMicros)
      : null;

  /// Opens [entry] for [job]. One that does not play goes through the
  /// source resolver, asked once more when the address did not open.
  static Future<NativeTrack> open(
    AnalysisHost host,
    AnalysedEntry entry,
    AnalysisJob job, {
    bool exact = true,
  }) async {
    if (host.plays(entry.id)) {
      try {
        return await _openAt(host, entry, null, job, exact);
      } on SamplesUnavailableException catch (e) {
        // It stopped playing before the core got the command, which then
        // opened the name of the entry.
        final left =
            e.reason == SamplesUnavailableReason.unreadable &&
            !host.plays(entry.id);
        if (!left) rethrow;
      }
    }
    final url = await job.wait(host.addressOf(entry, retry: false));
    try {
      return await _openAt(host, entry, url, job, exact);
    } on SamplesUnavailableException catch (e) {
      final again =
          url != null && e.reason == SamplesUnavailableReason.unreadable;
      if (!again) rethrow;
    }
    final fresh = await job.wait(host.addressOf(entry, retry: true));
    return _openAt(host, entry, fresh, job, exact);
  }

  static Future<NativeTrack> _openAt(
    AnalysisHost host,
    AnalysedEntry entry,
    String? url,
    AnalysisJob job,
    bool exact,
  ) async {
    while (true) {
      final settled = host.filesSettled;
      final map = await _tryOpen(host, entry, url, job, exact);
      if (map != null) return NativeTrack._of(host, map);
      // Its file loads: it has a track once that is done.
      await job.wait(host.fileSettled(settled));
    }
  }

  // The answer of the core, `null` while the file of the entry loads.
  static Future<Map<Object?, Object?>?> _tryOpen(
    AnalysisHost host,
    AnalysedEntry entry,
    String? url,
    AnalysisJob job,
    bool exact,
  ) async {
    job.check();
    final query = host.query([
      'mak-track-open',
      exact ? 'yes' : 'no',
      '${entry.id}',
      url ?? '',
    ]);
    final (int, Object?) reply;
    try {
      reply = await job.run(query);
    } catch (_) {
      // A reader that opened all the same is not left behind.
      unawaited(
        query.reply.then((late) {
          final id = _map(late)['id'];
          if (id is int && !host.disposed) _close(host, id);
        }),
      );
      rethrow;
    }
    final map = _map(reply);
    if (map['status'] == 'loading') return null;
    final status = _status(host, reply.$1, map);
    if (status != null) throw status;
    return map;
  }

  factory NativeTrack._of(AnalysisHost host, Map<Object?, Object?> map) {
    int int64(String name) => switch (map[name]) {
      final int v => v,
      _ => 0,
    };
    final duration = map['duration'];
    return NativeTrack._(host, int64('id'), int64('entry'), (
      stream: int64('stream'),
      rate: int64('rate'),
      channels: int64('channels'),
      offset: int64('offset'),
      durationMicros: duration is double ? (duration * 1e6).round() : 0,
    ), map['seeks'] == true);
  }

  /// Runs command [name] on the reader for [job] and gives its answer. With
  /// [finishes] a listener that leaves does not abort it.
  Future<Map<Object?, Object?>> ask(
    AnalysisJob job,
    String name,
    List<Object> args, {
    bool finishes = false,
  }) async {
    job.check();
    final reply = await job.run(
      _host.query([name, '$_id', for (final a in args) '$a']),
      finishes: finishes,
    );
    final map = _map(reply);
    final status = _status(_host, reply.$1, map);
    if (status != null) throw status;
    return map;
  }

  /// Closes the reader. Nothing waits for it.
  void close() {
    if (_closed) return;
    _closed = true;
    if (!_host.disposed) _close(_host, _id);
  }

  static void _close(AnalysisHost host, int id) =>
      unawaited(host.query(['mak-track-close', '$id']).reply);

  static Map<Object?, Object?> _map((int, Object?) reply) =>
      reply.$1 >= 0 && reply.$2 is Map ? reply.$2! as Map : const {};

  // Why a command gave no result, `null` when it did.
  static Exception? _status(
    AnalysisHost host,
    int rc,
    Map<Object?, Object?> m,
  ) {
    if (host.disposed) return const PlayerDisposedException();
    final status = m['status'];
    if (rc >= 0 && (status == 'ok' || status == 'not_measured')) return null;
    return SamplesUnavailableException(
      _reasons[status] ?? SamplesUnavailableReason.unreadable,
    );
  }

  static const Map<Object, SamplesUnavailableReason> _reasons = {
    'no_track': SamplesUnavailableReason.noTrack,
    'external': SamplesUnavailableReason.externalAudio,
    'unseekable': SamplesUnavailableReason.notReopenable,
    'busy': SamplesUnavailableReason.tooManyOpen,
    'closed': SamplesUnavailableReason.trackGone,
    'cancelled': SamplesUnavailableReason.trackGone,
  };

  /// The position of [sample].
  Duration positionOf(int sample) =>
      Duration(microseconds: _scale(sample + key.offset, 1000000, key.rate));

  /// The sample at [position].
  int sampleAt(Duration position) =>
      _scale(position.inMicroseconds, key.rate, 1000000) - key.offset;

  // [value] * [by] / [per], rounded, without a product past the 53 bits an
  // int has on the web.
  static int _scale(int value, int by, int per) {
    final rest = value % per;
    return (value - rest) ~/ per * by + (rest * by / per).round();
  }
}

/// The Float32 values mpv sent as [bytes].
@internal
Float32List floatsOf(Object? bytes) {
  if (bytes is! Uint8List) return Float32List(0);
  final aligned = bytes.offsetInBytes % 4 == 0
      ? bytes
      : Uint8List.fromList(bytes);
  return aligned.buffer.asFloat32List(
    aligned.offsetInBytes,
    aligned.length ~/ 4,
  );
}

/// The Int64 values mpv sent as [bytes]. In two halves: the web has no
/// 64-bit list.
@internal
List<int> int64sOf(Object? bytes) {
  if (bytes is! Uint8List) return const [];
  final data = ByteData.sublistView(bytes);
  return [
    for (var i = 0; i + 8 <= data.lengthInBytes; i += 8)
      data.getInt32(i + 4, Endian.little) * 0x100000000 +
          data.getUint32(i, Endian.little),
  ];
}
