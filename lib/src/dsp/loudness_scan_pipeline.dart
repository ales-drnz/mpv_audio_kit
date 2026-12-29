// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:meta/meta.dart';

import '../models/loudness_scan.dart';
import '../types/state/loudness_scan_state.dart';
import 'analysis_poll_pipeline.dart';

/// Offline loudness-scan pipeline: polls `loudness-scan-data` while
/// [PlayerStream.loudnessScan] has a listener (`loudness-scan-enabled`
/// on), see [AnalysisPollPipeline].
///
/// While the scan runs it emits `scanning` snapshots carrying a progress
/// fraction on each poll. As soon as it reaches a terminal state (`ready`,
/// `failed` or `unavailable`) the result is emitted via [stream] and the timer
/// stops until the next file load. On every file load the player calls
/// [reset]: the pipeline drops the current result, emits `null`, and
/// rearms the timer if still enabled.
@internal
class LoudnessScanPipeline extends AnalysisPollPipeline<LoudnessScan> {
  LoudnessScanPipeline({
    required super.asyncGet,
    required super.asyncSet,
    super.pollInterval,
  }) : super(
         enabledProperty: 'loudness-scan-enabled',
         dataProperty: 'loudness-scan-data',
       );

  // Last scanning fraction seen, to skip re-emitting unchanged progress.
  double? _lastScanProgress;

  @override
  void onDrop() => _lastScanProgress = null;

  // Only a ready scan: mpv keeps it for the same file, and decodes again
  // after a failed or unavailable one.
  @override
  bool keepsAcrossReload(LoudnessScan result) =>
      result.state == LoudnessScanState.ready;

  @override
  bool sameResult(LoudnessScan a, LoudnessScan b) => a == b;

  /// Whether a listener waits for the loudness of the file that plays.
  bool get wanted => waiting;

  /// Ends the scan with [scan], measured by another reader of the track that
  /// plays: mpv does not measure it twice.
  void give(LoudnessScan scan) {
    if (!wanted) return;
    finish(scan);
    rest();
  }

  /// Begins the scan [reset] held back, when [give] did not end it.
  void scan() => wake();

  @override
  void onData(Map<Object?, Object?> value) {
    final state = value['state'];
    if (state is! String) return;

    double? asFraction(Object? v) =>
        v is num ? v.toDouble().clamp(0.0, 1.0) : null;

    final parsed = LoudnessScanState.fromMpv(state);
    switch (parsed) {
      case LoudnessScanState.ready:
        finish(measuredLoudness(value));
      case LoudnessScanState.failed:
      case LoudnessScanState.unavailable:
        finish(LoudnessScan(state: parsed));
      case LoudnessScanState.scanning:
        // Non-terminal: surface a progress snapshot and keep polling until
        // a terminal state lands. De-dup on the fraction to avoid UI churn.
        final progress = asFraction(value['progress']);
        if (progress != _lastScanProgress) {
          _lastScanProgress = progress;
          final scan = LoudnessScan(
            state: LoudnessScanState.scanning,
            progress: progress,
          );
          emit(scan);
        }
        return;
      case LoudnessScanState.idle:
        return; // non-terminal, keep polling
    }
  }
}

/// The loudness in [map], an answer of mpv: the property of the scan and the
/// measure of a track name the same values. Without them the scan failed, or
/// cannot be made.
@internal
LoudnessScan measuredLoudness(Map<Object?, Object?> map) {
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
