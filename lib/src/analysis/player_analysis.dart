// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:typed_data';

import '../events/player_exception.dart';
import '../models/media.dart';
import 'track_analysis.dart';

/// The samples and the measures of the tracks of a [Player], those that do
/// not play yet included: [Player.analysis].
///
/// It decodes a track apart from playback, which never waits for it. Over
/// the network that is another download of the track. A track that does not
/// play yet goes through the resolver of [Player.setSourceResolver], but not
/// through the hooks of [Player.registerHook].
///
/// To replace it in a test, extend it: a member a later version adds then
/// throws [UnsupportedError] instead of breaking the test.
///
/// {@category Visualizer and analysis}
abstract base class PlayerAnalysis {
  /// The constructor of the player, and of a fake.
  const PlayerAnalysis();

  /// Opens the samples of the entry at [index] of the playlist, or of the
  /// track that plays without one.
  ///
  /// With [exact], sample N has the value a decode of the whole file from
  /// its start gives it. PCM, FLAC, ALAC, WavPack, TTA and MP3 in a file of
  /// their own are read at once anywhere. Most others decode from the start
  /// up to the samples wanted, so a read late in a long track takes longer:
  /// [TrackSamples.seeks] tells. Without [exact] AAC in an MP4 file is read
  /// at once too, and the values may differ slightly. In a file joined from
  /// several without encoding it again, the position may differ as well.
  ///
  /// While the file of the track loads, it waits for that.
  ///
  /// Up to two tracks can be open at a time. Close each with
  /// [TrackSamples.close]. It also closes when the file of the track ends
  /// and when the entry leaves the playlist.
  ///
  /// Throws [SamplesUnavailableException] when the track cannot be read
  /// again, as a live stream, and [RangeError] for an [index] outside the
  /// playlist.
  Future<TrackSamples> openTrack({int? index, bool exact = true}) =>
      throw UnsupportedError('openTrack');

  /// Measures the track that plays, and then each one that follows, while
  /// the stream has a listener. Each of them is read once more for it, also
  /// from the network. [analyze] measures one entry alone.
  ///
  /// It gives `null` when a track starts and when none is loaded, then the
  /// [TrackAnalysis] as it goes on, the last one [TrackAnalysis.complete].
  /// A track [analyze] measured before it played is complete at once: the
  /// last 16 results are kept. It never throws: a track that cannot be
  /// measured has a [TrackAnalysis.unavailable].
  Stream<TrackAnalysis?> watch({
    AnalysisRequest request = const AnalysisRequest(),
  }) => throw UnsupportedError('watch');

  /// Measures the entry at [index] of the playlist, before it plays or
  /// while it does.
  ///
  /// It stays with that entry when the playlist changes. The stream gives
  /// the [TrackAnalysis] as it goes on and ends after the one that is
  /// [TrackAnalysis.complete], so `await analyze(index).last` is the
  /// result. When the entry stops playing meanwhile, the measure begins
  /// again. To stop it, stop listening. One entry is measured at a time:
  /// another call waits for its turn, also for one whose listener paused.
  ///
  /// The stream ends with a [SamplesUnavailableException] when the track
  /// cannot be measured or leaves the playlist, and with a [RangeError] for
  /// an [index] outside the playlist.
  Stream<TrackAnalysis> analyze(
    int index, {
    AnalysisRequest request = const AnalysisRequest(),
  }) => throw UnsupportedError('analyze');
}

/// The samples of a track, from [PlayerAnalysis.openTrack].
///
/// A sample is counted per channel: sample 48000 of a track at 48 kHz is
/// where its second second begins, in every channel. Sample 0 is the first
/// one heard, without the delay the encoder added.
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
  /// other, and one after the last is the fastest.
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
