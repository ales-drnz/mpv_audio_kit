// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:math' as math;
import 'dart:typed_data';

import '../events/player_exception.dart';
import '../models/media.dart';
import 'player_analysis.dart';

/// The samples of a track, from [PlayerAnalysis.openTrack].
///
/// A sample is counted per channel: sample 48000 of a track at 48 kHz is
/// where its second second begins, in every channel. Sample 0 is the first
/// one heard, without the delay the encoder added. Of a live stream it is the
/// first one the player still kept when the track was opened: [positionOf]
/// tells its place on the clock of the stream.
///
/// To replace it in a test, extend it, as [PlayerAnalysis].
///
/// {@category Visualizer and analysis}
abstract base class TrackSamples {
  /// The constructor of the player, and of a fake.
  const TrackSamples();

  /// The [Media] of the entry; `null` when the player did not load it, as
  /// one of a playlist file.
  Media? get media => throw UnsupportedError('media');

  /// Samples per second of each channel, those of the file.
  int get sampleRate => throw UnsupportedError('sampleRate');

  /// The channels of the file.
  int get channels => throw UnsupportedError('channels');

  /// How long the file says it is; `null` when it does not. It can be an
  /// estimate: [SampleRange.isLast] tells the end.
  Duration? get duration => throw UnsupportedError('duration');

  /// Whether [read] reaches any sample at once. Otherwise it decodes the
  /// track from its start.
  bool get seeks => throw UnsupportedError('seeks');

  /// How much of the track is there to read. That of a file does not grow:
  /// it is the length the file declares, also while it downloads over HTTP,
  /// and 0 when it declares none.
  TrackGrowth get growth => TrackGrowth(
    samples: switch (duration) {
      final length? => math.max(0, sampleAt(length)),
      null => 0,
    },
    growing: false,
  );

  /// The most samples one [read] gives.
  int get maxCount => throw UnsupportedError('maxCount');

  /// The position in the track of sample [sample].
  Duration positionOf(int sample) => throw UnsupportedError('positionOf');

  /// The sample at [position] in the track. Before the first one it is
  /// negative.
  int sampleAt(Duration position) => throw UnsupportedError('sampleAt');

  /// Reads [count] samples of every channel from sample [first].
  ///
  /// Fewer come at the end of the track alone. Calls run one after the
  /// other, and one after the last is the fastest. What the player has not
  /// downloaded yet is waited for, also while it is paused, and a call that
  /// waits lets those pass whose part is there, one at a time in the order
  /// they were made. Where [seeks] is false, a read behind the last one
  /// decodes the track from its start again.
  ///
  /// Throws [RangeError] for a negative [first] or a [count] that is not
  /// from 1 to [maxCount], [SamplesUnavailableException] when the track
  /// ended or can no longer be read, and [StateError] after [close].
  Future<SampleRange> read({required int first, required int count}) =>
      throw UnsupportedError('read');

  /// The lowest, highest and RMS value of [bins] bins of [samplesPerBin]
  /// samples from sample [first], for a waveform at any zoom.
  ///
  /// The stream gives them in order, a slice as soon as it is decoded, and
  /// ends. Fewer bins come where the track ends. The first wide look
  /// decodes the track up to there; the player keeps a summary, and the
  /// next ones come at once when [first] and [samplesPerBin] are multiples
  /// of 256 (of 512 past about 25 minutes at 44.1 kHz, and so on). To stop
  /// it, stop listening.
  ///
  /// Throws as [read] does.
  Stream<WaveformSlice> waveform({
    required int first,
    required int bins,
    required int samplesPerBin,
  }) => throw UnsupportedError('waveform');

  /// Frees the decoder. Safe to call twice.
  Future<void> close() => throw UnsupportedError('close');
}

/// How much of a track is there to read, from [TrackSamples.growth].
///
/// {@category Visualizer and analysis}
final class TrackGrowth {
  /// Creates one: the player does, and a fake can.
  const TrackGrowth({required this.samples, required this.growing});

  /// How many samples, from the first, can be read without waiting. For a
  /// file it is the length it declares.
  final int samples;

  /// Whether more can come. It is false at the end of the track, and also
  /// where the player stopped following it: after a seek far ahead in a
  /// stream, and where a live one misses a part or changes its format.
  final bool growing;

  @override
  bool operator ==(Object other) =>
      other is TrackGrowth &&
      other.samples == samples &&
      other.growing == growing;

  @override
  int get hashCode => Object.hash(samples, growing);

  @override
  String toString() => 'TrackGrowth(samples: $samples, growing: $growing)';
}

/// Samples in a row, from [TrackSamples.read].
///
/// {@category Visualizer and analysis}
final class SampleRange {
  /// Creates a range: the player does, and a fake can.
  const SampleRange({
    required this.first,
    required this.samples,
    required this.channels,
    this.silent = 0,
    this.isLast = false,
  });

  /// The number of the first sample.
  final int first;

  /// The values, one of each channel at a time (`L, R, L, R`), nominally
  /// from -1 to 1.
  final Float32List samples;

  /// The channels [samples] go through.
  final int channels;

  /// How many samples are silence because the file is damaged there.
  final int silent;

  /// Whether the track ends with this range.
  final bool isLast;

  /// The samples of each channel.
  int get count => samples.length ~/ channels;
}

/// A piece of a waveform, from [TrackSamples.waveform].
///
/// {@category Visualizer and analysis}
final class WaveformSlice {
  /// Creates a slice: the player does, and a fake can.
  const WaveformSlice({
    required this.first,
    required this.samplesPerBin,
    required this.channels,
    required this.min,
    required this.max,
    required this.rms,
  });

  /// The number of the first sample of the first bin.
  final int first;

  /// How many samples each bin covers. The last of the track can be shorter.
  final int samplesPerBin;

  /// The channels of [min], [max] and [rms].
  final int channels;

  /// The lowest value of each bin, one of each channel at a time.
  final Float32List min;

  /// The highest value of each bin, as [min].
  final Float32List max;

  /// The RMS level of each bin, as [min].
  final Float32List rms;

  /// The bins of the slice.
  int get bins => min.length ~/ channels;
}
