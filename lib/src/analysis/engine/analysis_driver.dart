// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:math' as math;

import 'package:meta/meta.dart';

import '../../events/player_exception.dart';
import '../player_analysis.dart';
import '../track_analysis.dart';
import '../track_samples.dart';
import 'analysis_host.dart';
import 'analysis_job.dart';
import 'analysis_watch.dart';
import 'native_track.dart';
import 'reader_track.dart';
import 'track_measure.dart';

/// The tracks an app can hold open at once: with one that is watched and one
/// that is analysed, as many readers as the core keeps (MAK_READERS).
const _kOpenTracks = 2;

/// The [PlayerAnalysis] of a player, on the readers of the core.
@internal
final class AnalysisDriver extends PlayerAnalysis {
  /// The analysis of the player behind [_host]. [web] says how much one
  /// answer of the core holds.
  AnalysisDriver(this._host, {required bool web}) : _web = web;

  final AnalysisHost _host;
  final bool _web;

  int _opening = 0;
  final Set<PlayerTrackSamples> _open = {};
  // What is opened or analysed, by the entry once it is known.
  final Map<AnalysisJob, int> _analysing = {};
  Future<void> _turn = Future.value();
  late final TrackMeasure _measure = TrackMeasure(_host);
  late final AnalysisWatch _watch = AnalysisWatch(_host, _measure);
  // The playlist as last told, and the newest entry it ever held: a newer
  // one was not told yet.
  Set<int> _listed = const {};
  int _newest = -1;

  bool _left(int entry) => entry <= _newest && !_listed.contains(entry);

  @override
  Future<TrackSamples> openTrack({int? index, bool exact = true}) async {
    if (_open.length + _opening >= _kOpenTracks) {
      throw const SamplesUnavailableException(
        SamplesUnavailableReason.tooManyOpen,
      );
    }
    _opening++;
    final job = AnalysisJob();
    _analysing[job] = 0;
    try {
      final asked = await _host.entryAt(index);
      job.check();
      _analysing[job] = asked.id;
      Future<NativeTrack> open(AnalysedEntry entry, AnalysisJob job) =>
          NativeTrack.open(_host, entry, job, exact: exact, live: true);
      final reader = await open(asked, job);
      if (_left(reader.entry)) {
        reader.close();
        throw trackGone;
      }
      // The entry the core opened, which for the one that plays can be the
      // next one already.
      final media = _host.mediaOf(reader.entry);
      final entry = (id: reader.entry, media: media, uri: asked.uri);
      final track = PlayerTrackSamples(
        reader,
        media,
        (job) => open(entry, job),
        _open.remove,
        web: _web,
      );
      _open.add(track);
      return track;
    } finally {
      _analysing.remove(job);
      _opening--;
    }
  }

  @override
  Stream<TrackAnalysis?> watch({
    AnalysisRequest request = const AnalysisRequest(),
  }) => _watch.listen(request);

  @override
  Stream<TrackAnalysis> analyze(
    int index, {
    AnalysisRequest request = const AnalysisRequest(),
  }) {
    // The entry at the index now, whatever becomes of the playlist before
    // somebody listens.
    final found = _host.entryAt(index)..ignore();
    return jobStream(
      (job, emit) async {
        final before = _turn;
        final done = Completer<void>();
        _turn = done.future;
        try {
          final entry = await found;
          job.check();
          _analysing[job] = entry.id;
          await before;
          job.check();
          emit(await _measureEntry(entry, request, job, emit));
        } finally {
          done.complete();
        }
      },
      onStart: (job) => _analysing[job] = 0,
      onDone: _analysing.remove,
    );
  }

  // [TrackMeasure.measure], begun again when the entry stops playing meanwhile: the core
  // closes the readers of a file that ends, and the entry is still there.
  Future<TrackAnalysis> _measureEntry(
    AnalysedEntry entry,
    AnalysisRequest request,
    AnalysisJob job,
    void Function(TrackAnalysis) onProgress,
  ) async {
    for (var again = 2; ; again--) {
      try {
        return await _measure.measure(entry, request, job, onProgress);
      } on SamplesUnavailableException catch (e) {
        final ended = e.reason == SamplesUnavailableReason.trackGone;
        if (!ended || again == 0 || _left(entry.id)) rethrow;
        job.check();
      }
    }
  }

  // ── What happens to the player ──────────────────────────────────────

  /// A file loaded, or the audio track that plays changed.
  void onTrack() {
    _watch.restart();
    onLoudnessWanted();
  }

  /// A listener waits for the loudness of the track that plays, which may be
  /// measured already.
  void onLoudnessWanted() => unawaited(_measure.shareLoudness());

  /// The file of [entry] ended: the core closed its readers.
  void onEndFile(int entry) {
    _watch.clear();
    for (final track in _open.toList()) {
      if (track.entry == entry) track.closeFor(trackGone);
    }
  }

  /// The playlist holds the entries [ids] now.
  void onPlaylist(Set<int> ids) {
    _listed = ids;
    _newest = ids.fold(_newest, math.max);
    _measure.keepOnly(ids);
    for (final MapEntry(key: job, value: id) in _analysing.entries.toList()) {
      if (id != 0 && !ids.contains(id)) job.stop(trackGone);
    }
    for (final track in _open.toList()) {
      if (!ids.contains(track.entry)) track.closeFor(trackGone);
    }
  }

  /// The player goes: every stream ends and every call throws.
  void dispose() {
    const why = PlayerDisposedException();
    for (final job in _analysing.keys.toList()) {
      job.stop(why);
    }
    for (final track in _open.toList()) {
      track.closeFor(why);
    }
    _watch.dispose();
  }
}
