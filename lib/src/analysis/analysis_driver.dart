// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:math' as math;

import 'package:meta/meta.dart';

import '../events/player_exception.dart';
import '../models/loudness_scan.dart';
import '../types/state/loudness_scan_state.dart';
import 'native_track.dart';
import 'player_analysis.dart';
import 'track_analysis.dart';
import 'track_samples.dart';

/// The tracks an app can hold open at once: with one that is watched and one
/// that is analysed, as many readers as the core keeps (MAK_READERS).
const _kOpenTracks = 2;

/// The results kept, for an entry that plays after it was measured.
const _kKept = 16;

const _kEnergyInterval = Duration(milliseconds: 100);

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
  final Map<int, ({TrackKey key, TrackAnalysis result})> _kept = {};
  late final _Watch _watch = _Watch(this);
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
      final reader = await NativeTrack.open(_host, asked, job, exact: exact);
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
        (job) => NativeTrack.open(_host, entry, job, exact: exact),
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

  // [measure], begun again when the entry stops playing meanwhile: the core
  // closes the readers of a file that ends, and the entry is still there.
  Future<TrackAnalysis> _measureEntry(
    AnalysedEntry entry,
    AnalysisRequest request,
    AnalysisJob job,
    void Function(TrackAnalysis) onProgress,
  ) async {
    for (var again = 2; ; again--) {
      try {
        return await measure(entry, request, job, onProgress);
      } on SamplesUnavailableException catch (e) {
        final ended = e.reason == SamplesUnavailableReason.trackGone;
        if (!ended || again == 0 || _left(entry.id)) rethrow;
        job.check();
      }
    }
  }

  /// Measures [entry] for [job], telling [onProgress] on the way. A result
  /// kept for the same track is given at once.
  Future<TrackAnalysis> measure(
    AnalysedEntry entry,
    AnalysisRequest request,
    AnalysisJob job,
    void Function(TrackAnalysis) onProgress,
  ) async {
    final track = await NativeTrack.open(_host, entry, job);
    try {
      final kept = _kept[track.entry];
      if (kept != null &&
          kept.key == track.key &&
          (!request.loudness || kept.result.loudness != null)) {
        return resultFor(kept.result, request);
      }
      while (true) {
        await job.turn();
        final map = await track.ask(job, 'mak-track-measure', [
          // The largest sample there is: to the end.
          '9223372036854775807',
          request.loudness ? 'yes' : 'no',
        ]);
        final samples = map['samples'] as int? ?? 0;
        if (map['end'] == true) {
          final whole = _result(track, map, samples, request);
          _keep(track, whole);
          return resultFor(whole, request);
        }
        final progress = _progress(track, samples);
        onProgress(
          TrackAnalysis(
            progress: progress,
            loudness: request.loudness
                ? LoudnessScan(
                    state: LoudnessScanState.scanning,
                    progress: progress,
                  )
                : null,
          ),
        );
      }
    } finally {
      track.close();
    }
  }

  double? _progress(NativeTrack track, int samples) {
    final length = track.duration;
    if (length == null) return null;
    final done = samples / track.key.rate * 1e6 / length.inMicroseconds;
    // An estimate can be short of the real length.
    return done.clamp(0.0, 0.99);
  }

  TrackAnalysis _result(
    NativeTrack track,
    Map<Object?, Object?> map,
    int samples,
    AnalysisRequest request,
  ) {
    final bounds = int64sOf(map['silences']);
    return TrackAnalysis(
      complete: true,
      progress: 1,
      duration: track.positionOf(samples) - track.positionOf(0),
      loudness: request.loudness ? _loudness(map) : null,
      silences: List.unmodifiable([
        for (var i = 0; i + 1 < bounds.length; i += 2)
          SilentRange(
            track.positionOf(bounds[i]),
            track.positionOf(bounds[i + 1]),
          ),
      ]),
      energy: EnergyCurve(
        values: floatsOf(map['energy']).asUnmodifiableView(),
        interval: _kEnergyInterval,
        start: track.positionOf(0),
      ),
    );
  }

  LoudnessScan _loudness(Map<Object?, Object?> map) {
    final integrated = map['integrated_lufs'];
    if (integrated is! num) {
      return LoudnessScan(
        state: map['loudness'] == 'unavailable'
            ? LoudnessScanState.unavailable
            : LoudnessScanState.failed,
      );
    }
    double of(String name) => (map[name] as num? ?? 0).toDouble();
    return LoudnessScan(
      state: LoudnessScanState.ready,
      integrated: integrated.toDouble(),
      range: of('lra_lu'),
      samplePeak: of('sample_peak'),
      truePeak: of('true_peak'),
      gatedBlockCount: map['gated_block_count'] as int? ?? 0,
      progress: 1,
    );
  }

  void _keep(NativeTrack track, TrackAnalysis result) {
    _kept.remove(track.entry);
    if (_kept.length >= _kKept) _kept.remove(_kept.keys.first);
    _kept[track.entry] = (key: track.key, result: result);
  }

  // ── What happens to the player ──────────────────────────────────────

  /// A file loaded, or the audio track that plays changed.
  void onTrack() => _watch.restart();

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
    _kept.removeWhere((id, _) => !ids.contains(id));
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

/// What of [all] was asked for with [request].
@internal
TrackAnalysis resultFor(TrackAnalysis all, AnalysisRequest request) =>
    TrackAnalysis(
      complete: all.complete,
      progress: all.progress,
      unavailable: all.unavailable,
      duration: all.duration,
      loudness: request.loudness ? all.loudness : null,
      silences: request.silences ? all.silences : null,
      energy: request.energy ? all.energy : null,
    );

/// The analysis of the track that plays, shared by its listeners.
final class _Watch {
  _Watch(this._driver);

  final AnalysisDriver _driver;
  final Map<StreamController<TrackAnalysis?>, AnalysisRequest> _listeners = {};
  AnalysisJob? _job;
  // Whether the analysis under way, or done, has the loudness.
  bool _loudness = false;
  TrackAnalysis? _latest;
  bool _disposed = false;
  // Ends with the last run, which closes its reader then.
  Future<void> _running = Future.value();

  Stream<TrackAnalysis?> listen(AnalysisRequest request) {
    late final StreamController<TrackAnalysis?> out;
    out = StreamController<TrackAnalysis?>(
      onListen: () {
        if (_disposed) {
          unawaited(out.close());
          return;
        }
        _listeners[out] = request;
        final latest = _latest;
        out.add(latest == null ? null : resultFor(latest, request));
        if (_job == null || (request.loudness && !_loudness)) _start();
      },
      onCancel: () {
        _listeners.remove(out);
        if (_listeners.isEmpty) _stop();
      },
    );
    return out.stream;
  }

  void _emit(TrackAnalysis? value) {
    _latest = value;
    for (final MapEntry(key: out, value: request)
        in _listeners.entries.toList()) {
      out.add(value == null ? null : resultFor(value, request));
    }
  }

  void _stop() {
    _job?.stop(const AnalysisCancelled());
    _job = null;
    _latest = null;
  }

  void clear() {
    final told = _latest != null;
    _stop();
    if (told) _emit(null);
  }

  void restart() {
    clear();
    if (_listeners.isNotEmpty) _start();
  }

  void _start() {
    _job?.stop(const AnalysisCancelled());
    final job = _job = AnalysisJob();
    _loudness = _listeners.values.any((r) => r.loudness);
    final request = AnalysisRequest(loudness: _loudness);
    _running = _running.then((_) => _run(job, request));
  }

  Future<void> _run(AnalysisJob job, AnalysisRequest request) async {
    void tell(TrackAnalysis value) {
      if (!job.stopped) _emit(value);
    }

    try {
      job.check();
      final entry = await _driver._host.entryAt(null);
      job.check();
      tell(await _driver.measure(entry, request, job, tell));
    } on SamplesUnavailableException catch (e) {
      // Without a track there is nothing to say, and the end of the file
      // is told by [clear].
      if (e.reason != SamplesUnavailableReason.noTrack &&
          e.reason != SamplesUnavailableReason.trackGone) {
        tell(TrackAnalysis(unavailable: e.reason));
      }
    } on AnalysisCancelled {
      // Another one took its place, or nobody listens.
    } on PlayerException {
      // The player went: [dispose] ends the streams.
    }
  }

  void dispose() {
    _disposed = true;
    _stop();
    for (final out in _listeners.keys.toList()) {
      unawaited(out.close());
    }
    _listeners.clear();
  }
}
