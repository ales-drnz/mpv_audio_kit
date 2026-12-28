// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:mpv_audio_kit/src/types/enums/cache.dart';
import 'package:mpv_audio_kit/src/types/enums/cover.dart';
import 'package:mpv_audio_kit/src/types/enums/format.dart';
import 'package:mpv_audio_kit/src/types/enums/gapless.dart';
import 'package:mpv_audio_kit/src/types/enums/hls_bitrate.dart';
import 'package:mpv_audio_kit/src/types/enums/hook.dart';
import 'package:mpv_audio_kit/src/types/enums/log_level.dart';
import 'package:mpv_audio_kit/src/types/enums/mpv_value.dart';
import 'package:mpv_audio_kit/src/types/enums/replay_gain.dart';
import 'package:mpv_audio_kit/src/types/enums/spdif.dart';
import 'package:mpv_audio_kit/src/types/state/audio_output_state.dart';
import 'package:mpv_audio_kit/src/types/state/exclusive_output.dart';
import 'package:mpv_audio_kit/src/types/state/loudness_scan_state.dart';
import 'package:mpv_audio_kit/src/types/state/prefetch_state.dart';
import 'package:test/test.dart';

/// Pairs every enum the wrapper exposes via `setX(...)` / `state.X` / mpv
/// property dispatch with its documented fallback variant. The fallback
/// is what the parser returns on an unknown wire value — load-bearing
/// because mpv may ship new option values in any release and we don't
/// want a property change to crash the app.
final _typed = <(List<dynamic>, dynamic Function(String), dynamic, String)>[
  (Gapless.values, Gapless.fromMpv, Gapless.weak, 'Gapless'),
  (ReplayGain.values, ReplayGain.fromMpv, ReplayGain.no, 'ReplayGain'),
  (Cover.values, Cover.fromMpv, Cover.no, 'Cover'),
  (Cache.values, Cache.fromMpv, Cache.auto, 'Cache'),
  (
    AudioOutputState.values,
    AudioOutputState.fromMpv,
    AudioOutputState.closed,
    'AudioOutputState',
  ),
  (
    ExclusiveOutput.values,
    ExclusiveOutput.fromMpv,
    ExclusiveOutput.off,
    'ExclusiveOutput',
  ),
  (HlsBitrate.values, HlsBitrate.fromMpv, HlsBitrate.max, 'HlsBitrate'),
  (Format.values, Format.fromMpv, Format.auto, 'Format'),
  (LogLevel.values, LogLevel.fromMpv, LogLevel.info, 'LogLevel'),
  (PrefetchState.values, PrefetchState.fromMpv, PrefetchState.idle, 'Prefetch'),
  (
    LoudnessScanState.values,
    LoudnessScanState.fromMpv,
    LoudnessScanState.idle,
    'LoudnessScanState',
  ),
  (Spdif.values, Spdif.fromMpv, null, 'Spdif'),
  (Hook.values, Hook.fromMpv, null, 'Hook'),
];

void main() {
  group('Enum wire-format contract', () {
    test('round-trip fromMpv ↔ mpvValue is identity for every variant', () {
      for (final (variants, fromMpv, _, name) in _typed) {
        for (final v in variants) {
          // Each enum has a `mpvValue` getter via its const constructor.
          final wire = (v as dynamic).mpvValue as String;
          expect(fromMpv(wire), v, reason: '$name: $v round-trip');
        }
      }
    });

    test('unknown values fall back to the documented default variant', () {
      for (final (_, fromMpv, fallback, name) in _typed) {
        expect(
          fromMpv('totally-bogus-${name.toLowerCase()}'),
          fallback,
          reason: '$name fallback',
        );
        expect(fromMpv(''), fallback, reason: '$name empty fallback');
      }
    });
  });

  group('byMpvValue', () {
    test('gives the value of a string, null for an unknown one', () {
      String wire(Cover v) => v.mpvValue;
      expect(byMpvValue(Cover.values, 'fuzzy', wire), Cover.fuzzy);
      expect(byMpvValue(Cover.values, 'Fuzzy', wire), isNull);
      expect(byMpvValue(const <Cover>[], 'fuzzy', wire), isNull);
    });

    test('no two values of an enum share a string', () {
      for (final (variants, _, _, name) in _typed) {
        final wires = [for (final v in variants) (v as dynamic).mpvValue];
        expect(wires.toSet(), hasLength(wires.length), reason: name);
      }
    });
  });

  group('Hook', () {
    test('fromMpv gives every hook from its mpv name, null for another', () {
      for (final hook in Hook.values) {
        expect(Hook.fromMpv(hook.mpvValue), hook);
      }
      // libmpv-r20 runs it before the early open of the next entry.
      expect(Hook.prefetch.mpvValue, 'on_prefetch');
      expect(Hook.fromMpv('on_a_future_phase'), isNull);
    });
  });
}
