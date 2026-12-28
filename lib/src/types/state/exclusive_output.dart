// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import '../enums/mpv_value.dart';

/// Whether the player has the audio device for itself, reported by the
/// `audio-exclusive-state` mpv property.
///
/// [Player.setAudioExclusive] asks for it. The music goes on whatever the
/// answer is: without the exclusive mode it goes through the mixer of the
/// system, as it does by default.
enum ExclusiveOutput {
  /// Not asked for, or no output is open.
  off('off'),

  /// The player has the device for itself.
  active('active'),

  /// Another app, or another player of this one, has the device. Once it is
  /// free, [Player.reloadAudio] asks for it again.
  inUse('in-use'),

  /// The player had the device, and something in this app released it.
  /// [Player.reloadAudio] asks for it again.
  lost('lost'),

  /// The device or the system does not allow it. On Windows the user can turn
  /// it off for each device, in its advanced properties.
  refused('refused'),

  /// The driver has no such mode, as `audiotrack` on Android, `pulse` and
  /// `alsa` on Linux and `audiounit` on iOS.
  unsupported('unsupported');

  const ExclusiveOutput(this.mpvValue);

  /// The wire-level string mpv expects.
  final String mpvValue;

  /// Maps a raw mpv-side value back to the enum. Unknown → [off].
  static ExclusiveOutput fromMpv(String raw) =>
      byMpvValue(values, raw, (v) => v.mpvValue) ?? off;
}
