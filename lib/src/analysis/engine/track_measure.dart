// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../../dsp/dsp_async_io.dart';
import '../../dsp/loudness_scan_pipeline.dart';
import '../../events/player_exception.dart';
import '../../models/loudness_scan.dart';
import '../../types/state/loudness_scan_state.dart';
import '../track_analysis.dart';
import 'analysis_host.dart';
import 'analysis_job.dart';
import 'native_track.dart';

/// The results kept, for an entry that plays after it was measured.
const _kKept = 16;

const _kEnergyInterval = Duration(milliseconds: 100);

/// Measures the entries of the playlist, and keeps the last results.
@internal
final class TrackMeasure {
  /// The measures of the player behind [_host].
  TrackMeasure(this._host);

  final AnalysisHost _host;
  final Map<int, ({TrackKey key, TrackAnalysis result})> _kept = {};
  int _shares = 0;

  /// Measures [entry] for [job], telling [onProgress] on the way. A result
  /// kept for the same track is given at once.
  Future<TrackAnalysis> measure(
    AnalysedEntry entry,
    AnalysisRequest request,
    AnalysisJob job,
    void Function(TrackAnalysis) onProgress,
  ) async {
    // Before the open, during which another audio track can begin to play,
    // unless it waited for a file to load.
    final loaded = _host.filesSettled;
    var audio = _host.audioTrack;
    final track = await NativeTrack.open(_host, entry, job);
    final settled = _host.filesSettled;
    if (settled != loaded) audio = _host.audioTrack;
    final played = _host.plays(track.entry);
    // The one that plays, if it did all along: another audio track of it, or
    // the file loaded again, has a loudness of its own.
    TrackAnalysis shared(TrackAnalysis result) {
      if (played &&
          settled == _host.filesSettled &&
          audio == _host.audioTrack) {
        _give(result);
      }
      return resultFor(result, request);
    }

    try {
      final kept = _kept[track.entry];
      if (kept != null &&
          kept.key == track.key &&
          (!request.loudness || kept.result.loudness != null)) {
        return shared(kept.result);
      }
      final whole = await _decode(track, request, job, onProgress);
      _keep(track, whole);
      return shared(whole);
    } finally {
      track.close();
    }
  }

  /// Decodes [track] to its end.
  Future<TrackAnalysis> _decode(
    NativeTrack track,
    AnalysisRequest request,
    AnalysisJob job,
    void Function(TrackAnalysis) onProgress,
  ) async {
    var last = -1;
    while (true) {
      await job.turn();
      final map = await track.ask(job, 'mak-track-measure', [
        // The largest sample there is: to the end.
        '9223372036854775807',
        request.loudness ? 'yes' : 'no',
      ]);
      final samples = map['samples'] as int? ?? 0;
      if (map['end'] == true) return _result(track, map, samples, request);
      if (samples > last) {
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
      last = samples;
      if (isPending(map)) await track.grown(job);
    }
  }

  bool _give(TrackAnalysis result) {
    final loudness = result.loudness;
    if (loudness?.state != LoudnessScanState.ready || !_host.wantsLoudness) {
      return false;
    }
    _host.giveLoudness(loudness!);
    return true;
  }

  /// Gives [PlayerStream.loudnessScan] the loudness of the track that plays
  /// when it is one of the results kept.
  Future<void> shareLoudness() async {
    if (!_host.wantsLoudness) return;
    final share = ++_shares;
    if (!await _shareKept() && share == _shares) _host.scanLoudness();
  }

  // Whether one was given.
  Future<bool> _shareKept() async {
    for (final MapEntry(key: id, value: kept) in _kept.entries) {
      if (!_host.plays(id) || kept.result.loudness == null) continue;
      try {
        final entry = await _host.entryAt(null);
        final settled = _host.filesSettled, audio = _host.audioTrack;
        final track = await NativeTrack.open(_host, entry, AnalysisJob());
        track.close();
        if (track.entry == id &&
            track.key == kept.key &&
            settled == _host.filesSettled &&
            audio == _host.audioTrack) {
          return _give(kept.result);
        }
      } on PlayerException {
        // The scan of mpv tells it.
      }
      return false;
    }
    return false;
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
      loudness: request.loudness ? measuredLoudness(map) : null,
      silences: List.unmodifiable([
        for (var i = 0; i + 1 < bounds.length; i += 2)
          SilentRange(
            track.positionOf(bounds[i]),
            track.positionOf(bounds[i + 1]),
          ),
      ]),
      energy: EnergyCurve(
        values: (float32FromByteValue(map['energy']) ?? Float32List(0))
            .asUnmodifiableView(),
        interval: _kEnergyInterval,
        start: track.positionOf(0),
      ),
    );
  }

  void _keep(NativeTrack track, TrackAnalysis result) {
    _kept.remove(track.entry);
    if (_kept.length >= _kKept) _kept.remove(_kept.keys.first);
    _kept[track.entry] = (key: track.key, result: result);
  }

  /// Forgets the results of the entries that are not in [ids].
  void keepOnly(Set<int> ids) =>
      _kept.removeWhere((id, _) => !ids.contains(id));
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
