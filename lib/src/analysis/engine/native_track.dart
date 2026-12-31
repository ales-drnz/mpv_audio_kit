// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../../events/player_exception.dart';
import '../track_samples.dart';
import 'analysis_host.dart';
import 'analysis_job.dart';

/// How long who waits for the download does so before it asks again.
const _kLook = Duration(milliseconds: 200);

/// Whether [map] answers with a part: the rest is not downloaded yet.
@internal
bool isPending(Map<Object?, Object?> map) => map['status'] == 'pending';

/// Whether [map] answers with a part, and the rest never comes.
@internal
bool isCutShort(Map<Object?, Object?> map) => map['status'] == 'not_kept';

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
  NativeTrack._(
    this._host,
    this._id,
    this.entry,
    this.key, {
    required this.seeks,
    required this.isStream,
    required this.isLive,
    required this.growth,
  });

  final AnalysisHost _host;
  final int _id;

  /// The entry it reads, by the id of mpv.
  final int entry;

  /// The track and its format.
  final TrackKey key;

  /// Whether it reaches any sample without a decode from the start.
  final bool seeks;

  /// Whether it is read from what the player downloads alone.
  final bool isStream;

  /// Whether it is a radio or a stream on the air: sample 0 is the first one
  /// the player still had, and another reader can have another one.
  final bool isLive;

  /// What could be read without waiting when it was last asked: of a file on
  /// the network too, before it is opened again.
  TrackGrowth growth;

  bool _closed = false;

  /// How long the file says it is.
  Duration? get duration => key.durationMicros > 0
      ? Duration(microseconds: key.durationMicros)
      : null;

  /// Opens [entry] for [job]. One that does not play goes through the
  /// source resolver, asked once more when the address did not open. Without
  /// [live] a stream that has no end is refused.
  static Future<NativeTrack> open(
    AnalysisHost host,
    AnalysedEntry entry,
    AnalysisJob job, {
    bool exact = true,
    bool live = false,
  }) async {
    if (host.plays(entry.id)) {
      try {
        return await _openAt(host, entry, null, job, exact, live);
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
      return await _openAt(host, entry, url, job, exact, live);
    } on SamplesUnavailableException catch (e) {
      final again =
          url != null && e.reason == SamplesUnavailableReason.unreadable;
      if (!again) rethrow;
    }
    final fresh = await job.wait(host.addressOf(entry, retry: true));
    return _openAt(host, entry, fresh, job, exact, live);
  }

  static Future<NativeTrack> _openAt(
    AnalysisHost host,
    AnalysedEntry entry,
    String? url,
    AnalysisJob job,
    bool exact,
    bool live,
  ) async {
    while (true) {
      final settled = host.filesSettled;
      final map = await _tryOpen(host, entry, url, job, exact, live);
      if (map != null) return NativeTrack._of(host, map);
      // Its file loads: it has a track once that is done. Nothing tells when
      // the prefetch has opened the one that comes next.
      await Future.any([
        job.wait(host.fileSettled(settled)),
        if (!host.plays(entry.id)) job.sleep(_kLook),
      ]);
    }
  }

  // The answer of the core, `null` while the file of the entry loads.
  static Future<Map<Object?, Object?>?> _tryOpen(
    AnalysisHost host,
    AnalysedEntry entry,
    String? url,
    AnalysisJob job,
    bool exact,
    bool live,
  ) async {
    job.check();
    final query = host.query([
      'mak-track-open',
      exact ? 'yes' : 'no',
      '${entry.id}',
      url ?? '',
      if (live) 'yes',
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
    return NativeTrack._(
      host,
      int64('id'),
      int64('entry'),
      (
        stream: int64('stream'),
        rate: int64('rate'),
        channels: int64('channels'),
        offset: int64('offset'),
        durationMicros: duration is double ? (duration * 1e6).round() : 0,
      ),
      seeks: map['seeks'] == true,
      isStream: map['stream_only'] == true,
      isLive: map['live'] == true,
      growth: _growth(map),
    );
  }

  static TrackGrowth _growth(Map<Object?, Object?> map) => TrackGrowth(
    samples: map['samples'] as int? ?? 0,
    growing: map['growing'] == true,
  );

  /// Asks for [growth] again, for [job] when there is one. The core answers
  /// at once, also while the reader works.
  Future<void> look([AnalysisJob? job]) async {
    if (_closed || _host.disposed) return;
    final query = _host.query(['mak-track-growth', '$_id']);
    final map = _map(await (job == null ? query.reply : job.run(query)));
    if (map['status'] == 'ok') growth = _growth(map);
  }

  /// Waits a moment, for what the player downloads meanwhile. Who waits asks
  /// again each time, also when what it wants is far ahead: the reader goes
  /// on through what came, before the cache drops it.
  Future<void> grown(AnalysisJob job) => job.sleep(_kLook);

  /// Runs command [name] on the reader for [job] and gives its answer. With
  /// [finishes] a listener that leaves does not abort it. With [part] an
  /// answer that [isCutShort] is given and not thrown.
  Future<Map<Object?, Object?>> ask(
    AnalysisJob job,
    String name,
    List<Object> args, {
    bool finishes = false,
    bool part = false,
  }) async {
    job.check();
    final reply = await job.run(
      _host.query([name, '$_id', for (final a in args) '$a']),
      finishes: finishes,
    );
    final map = _map(reply);
    if (part && isCutShort(map) && !_host.disposed) return map;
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
    if (rc >= 0 && _answers.contains(status)) return null;
    return SamplesUnavailableException(
      _reasons[status] ?? SamplesUnavailableReason.unreadable,
    );
  }

  // 'pending': with what there is, and the player has more to download.
  static const _answers = {'ok', 'not_measured', 'pending'};

  static const Map<Object, SamplesUnavailableReason> _reasons = {
    'no_track': SamplesUnavailableReason.noTrack,
    'external': SamplesUnavailableReason.externalAudio,
    'unseekable': SamplesUnavailableReason.notReopenable,
    'not_kept': SamplesUnavailableReason.notKept,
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
