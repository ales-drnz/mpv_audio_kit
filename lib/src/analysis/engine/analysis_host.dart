// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:meta/meta.dart';

import '../../events/player_exception.dart';
import '../../internals/core/mpv_requests.dart';
import '../../models/loudness_scan.dart';
import '../../models/media.dart';

/// A [SamplesUnavailableException] for a track that is no longer there.
@internal
const trackGone = SamplesUnavailableException(
  SamplesUnavailableReason.trackGone,
);

/// An entry of the playlist, or the track that plays ([id] 0).
@internal
typedef AnalysedEntry = ({int id, Media? media, String uri});

/// What the analysis needs of the player.
@internal
abstract interface class AnalysisHost {
  /// Whether the player was disposed.
  bool get disposed;

  /// Runs a command of the track reader (patch track_reader of
  /// libmpv-scripts).
  MpvQuery query(List<String> args);

  /// Waits for the core, and names the entry at [index], or the track that
  /// plays for `null`. Throws [RangeError] outside the playlist.
  Future<AnalysedEntry> entryAt(int? index);

  /// Whether entry [id] plays or loads now, as far as the player was told:
  /// always for the 0 of the one that plays.
  bool plays(int id);

  /// What the entry [id] was loaded with, `null` when it is not known.
  Media? mediaOf(int id);

  /// The audio track that plays, `null` until it is told.
  int? get audioTrack;

  /// Whether a listener of [PlayerStream.loudnessScan] waits for the
  /// loudness of the track that plays.
  bool get wantsLoudness;

  /// Gives those listeners [loudness], measured on the track that plays.
  void giveLoudness(LoudnessScan loudness);

  /// Lets the scan begin that waits, after the same file loaded again, for
  /// what the analysis knows of it.
  void scanLoudness();

  /// How many files loaded or ended so far.
  int get filesSettled;

  /// Completes once a file loaded or ended after the first [settled].
  Future<void> fileSettled(int settled);

  /// The address to open for [entry], which does not play yet: `null` for
  /// its own. With [retry] the last one did not open.
  Future<String?> addressOf(AnalysedEntry entry, {required bool retry});
}
