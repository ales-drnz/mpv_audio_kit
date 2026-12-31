// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import '../events/player_exception.dart';
import 'track_analysis.dart';
import 'track_samples.dart';

/// The samples and the measures of the tracks of a [Player], those that do
/// not play yet included: [Player.analysis].
///
/// It decodes a track apart from playback, which never waits for it. The
/// track that plays is read from what the player downloads, and a stream as
/// it comes: [TrackSamples.growth] tells how much is there. A track that does
/// not play yet goes through the resolver of [Player.setSourceResolver], but
/// not through the hooks of [Player.registerHook].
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
  /// at once too, and the values may differ slightly.
  ///
  /// While the file of the track loads, it waits for that.
  ///
  /// Up to two tracks can be open at a time. Close each with
  /// [TrackSamples.close]. It also closes when the file of the track ends
  /// and when the entry leaves the playlist.
  ///
  /// A track on the network is read from what the player downloads: the one
  /// that plays, and the next one once [Player.setPrefetchPlaylist] has
  /// opened it. A stream that cannot be opened twice, as HLS and DASH, can
  /// be read only then.
  ///
  /// A live stream that plays has no start: sample 0 is the first one the
  /// player still keeps. It is read up to where a part is missing or the
  /// format changes. [TrackSamples.growth] stops growing there, and a new
  /// [openTrack] begins after that. With [exact], a look at the newest
  /// samples of AAC decodes all that is kept before them; without it, AAC and
  /// AC-3 are read at once.
  ///
  /// Throws [SamplesUnavailableException] when the track cannot be read, as
  /// a live stream that does not play yet, and [RangeError] for an [index]
  /// outside the playlist.
  Future<TrackSamples> openTrack({int? index, bool exact = true}) =>
      throw UnsupportedError('openTrack');

  /// Measures the track that plays, and then each one that follows, while
  /// the stream has a listener. Over the network it reads what the player
  /// downloads. [analyze] measures one entry alone.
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
