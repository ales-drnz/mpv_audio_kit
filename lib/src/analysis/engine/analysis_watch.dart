// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:async';

import 'package:meta/meta.dart';

import '../../events/player_exception.dart';
import '../track_analysis.dart';
import 'analysis_host.dart';
import 'analysis_job.dart';
import 'track_measure.dart';

/// The analysis of the track that plays, shared by its listeners.
@internal
final class AnalysisWatch {
  /// The entry that plays in [_host], measured by [_measure].
  AnalysisWatch(this._host, this._measure);

  final AnalysisHost _host;
  final TrackMeasure _measure;
  final Map<StreamController<TrackAnalysis?>, AnalysisRequest> _listeners = {};
  AnalysisJob? _job;
  // Whether the analysis under way, or done, has the loudness.
  bool _loudness = false;
  TrackAnalysis? _latest;
  bool _disposed = false;
  // Ends with the last run, which closes its reader then.
  Future<void> _running = Future.value();

  /// A stream of the analysis, with what [request] asks for.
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

  /// The file ended: there is nothing to tell any more.
  void clear() {
    final told = _latest != null;
    _stop();
    if (told) _emit(null);
  }

  /// Begins again, for the track that plays now.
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
      final entry = await _host.entryAt(null);
      job.check();
      tell(await _measure.measure(entry, request, job, tell));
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

  /// Ends every stream.
  void dispose() {
    _disposed = true;
    _stop();
    for (final out in _listeners.keys.toList()) {
      unawaited(out.close());
    }
    _listeners.clear();
  }
}
