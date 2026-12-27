// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:typed_data';

import '../events/player_exception.dart';
import '../models/loudness_scan.dart';

/// What an analysis measures, for [PlayerAnalysis.watch] and
/// [PlayerAnalysis.analyze]: everything unless told otherwise.
///
/// Later versions can add a measure, on by default like the others.
///
/// {@category Visualizer and analysis}
final class AnalysisRequest {
  /// Asks for the measures that are `true`.
  const AnalysisRequest({
    this.loudness = true,
    this.silences = true,
    this.energy = true,
  });

  /// Whether to measure [TrackAnalysis.loudness]. It is the one that costs
  /// time: without it an analysis is about five times faster.
  final bool loudness;

  /// Whether to give [TrackAnalysis.silences].
  final bool silences;

  /// Whether to give [TrackAnalysis.energy].
  final bool energy;

  @override
  bool operator ==(Object other) =>
      other is AnalysisRequest &&
      other.loudness == loudness &&
      other.silences == silences &&
      other.energy == energy;

  @override
  int get hashCode => Object.hash(loudness, silences, energy);

  @override
  String toString() =>
      'AnalysisRequest(loudness: $loudness, silences: $silences, '
      'energy: $energy)';
}

/// What an analysis knows of a track, so far or at its end.
///
/// A measure is `null` until the analysis is [complete], but for the
/// [loudness], which tells its progress meanwhile. It stays `null` when the
/// [AnalysisRequest] did not ask for it. All times are positions
/// in the track, as [PlayerStream.position] tells them. The analysis covers
/// the whole file, also where [Media.start] and [Media.end] cut it.
///
/// {@category Visualizer and analysis}
final class TrackAnalysis {
  /// Creates an analysis: the player does, and a test can.
  const TrackAnalysis({
    this.complete = false,
    this.progress,
    this.unavailable,
    this.duration,
    this.loudness,
    this.silences,
    this.energy,
  });

  /// Whether the whole track is measured.
  final bool complete;

  /// How much of the track is measured, from 0 to 1; `null` when the file
  /// does not say how long it is.
  final double? progress;

  /// Why the track cannot be measured; `null` when it can. Only
  /// [PlayerAnalysis.watch] gives one: [PlayerAnalysis.analyze] ends with a
  /// [SamplesUnavailableException] instead.
  final SamplesUnavailableReason? unavailable;

  /// How long the audio is, counted sample by sample: exact also where the
  /// file only estimates it.
  final Duration? duration;

  /// The loudness and the peaks (EBU R128).
  final LoudnessScan? loudness;

  /// Where every channel stays below -60 dBFS for a tenth of a second or
  /// more, in order. Empty when there is no such place.
  final List<SilentRange>? silences;

  /// How strong the track is as it goes.
  final EnergyCurve? energy;

  @override
  String toString() =>
      'TrackAnalysis(complete: $complete, progress: $progress, '
      'unavailable: $unavailable, duration: $duration, loudness: $loudness, '
      'silences: ${silences?.length}, energy: ${energy?.values.length})';
}

/// A silence of a track, see [TrackAnalysis.silences].
///
/// {@category Visualizer and analysis}
final class SilentRange {
  /// The silence from [start] to [end].
  const SilentRange(this.start, this.end);

  /// Where it begins.
  final Duration start;

  /// Where the sound comes back, or the track ends.
  final Duration end;

  @override
  bool operator ==(Object other) =>
      other is SilentRange && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'SilentRange($start, $end)';
}

/// How strong a track is as it goes, see [TrackAnalysis.energy].
///
/// {@category Visualizer and analysis}
final class EnergyCurve {
  /// The curve of [values], one every [interval] from [start].
  const EnergyCurve({
    required this.values,
    required this.interval,
    this.start = Duration.zero,
  });

  /// The RMS level of all channels together over each [interval], linear:
  /// 1 is a full-scale square wave. The list cannot be changed.
  final Float32List values;

  /// How much of the track each value covers.
  final Duration interval;

  /// The position of the first value.
  final Duration start;
}
