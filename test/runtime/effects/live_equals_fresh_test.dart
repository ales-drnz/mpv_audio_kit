// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// An effect changed while it plays sounds as one that starts with the new
// value: what ao=pcm gets from both, sample by sample, once the filters have
// settled.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/pcm_render.dart';
import '../../_helpers/release_gate.dart';
import '../../_helpers/setter_test_helpers.dart';
import '../../_helpers/wav_builder.dart';

void main() {
  runtimeSuite(() {
    late Directory dir;
    late Player player;
    late PcmRig rig;
    late String src;
    setUpAll(() async {
      dir = Directory.systemTemp.createTempSync('mak_live');
      player = await buildPlayer();
      rig = PcmRig(player, dir);
      final input = noise(48000 * 4);
      src = rig.write('in.wav', wav([input, input])).path;
    });
    tearDownAll(() async {
      await player.dispose();
      dir.deleteSync(recursive: true);
    });

    /// The largest difference of the last second between [to] from the start
    /// and [from] changed to it, and how much [from] itself differs.
    Future<(double, double)> compare(AudioEffect from, AudioEffect to) async {
      Future<List<double>> last(AudioEffect first, [AudioEffect? then]) async {
        await player.setAudioEffects([first]);
        final out = await rig.play(
          src,
          paused: then == null ? null : () => player.setAudioEffects([then]),
        );
        return out.channels.first.sublist(48000 * 3 - 4800, 48000 * 4 - 4800);
      }

      final fresh = await last(to);
      return (
        worstError(await last(from, to), fresh),
        worstError(await last(from), fresh),
      );
    }

    void same(String name, AudioEffect from, AudioEffect to) =>
        test(name, () async {
          final (live, old) = await compare(from, to);
          expect(live, lessThan(1e-4));
          expect(old, greaterThan(1e-3), reason: 'the change is heard');
        });

    same(
      'equalizer: gain',
      const EqualizerEffect(frequency: 1000, gain: 6),
      const EqualizerEffect(frequency: 1000, gain: -6),
    );
    same(
      'equalizer: frequency and width',
      const EqualizerEffect(frequency: 1000, gain: 6),
      const EqualizerEffect(frequency: 3000, gain: 6, width: 2),
    );
    same('bass', const BassEffect(gain: 6), const BassEffect(gain: -4));
    same('treble', const TrebleEffect(gain: 6), const TrebleEffect(gain: -4));
    same(
      'lowpass',
      const LowpassEffect(frequency: 4000),
      const LowpassEffect(frequency: 800),
    );
    same(
      'highpass',
      const HighpassEffect(frequency: 4000),
      const HighpassEffect(frequency: 800),
    );
    same(
      'adynamicequalizer: threshold',
      const AdynamicequalizerEffect(threshold: 1, ratio: 5, range: 20),
      const AdynamicequalizerEffect(threshold: 0, ratio: 5, range: 20),
    );
    same(
      'asoftclip: type',
      const AsoftclipEffect(threshold: 0.2, type: AsoftclipTypes.cubic),
      const AsoftclipEffect(threshold: 0.2, type: AsoftclipTypes.hard),
    );
    same(
      'stereowiden: a value given as text of a double',
      const StereowidenEffect(),
      const StereowidenEffect(drymix: 1 / 3),
    );

    libmpvReleaseGroup(38, 'from a frequency the track does not have', () {
      for (final hz in [0.0, 30000.0]) {
        same(
          'equalizer at $hz',
          EqualizerEffect(frequency: hz, gain: 6),
          const EqualizerEffect(frequency: 1000, gain: 6),
        );
        test('equalizer at $hz, and still there', () async {
          final from = EqualizerEffect(frequency: hz, gain: 6);
          final (live, old) = await compare(from, from.copyWith(gain: 3));
          expect(live, lessThan(1e-4));
          expect(old, lessThan(1e-4), reason: 'it does nothing there');
        });
      }
    });
  });
}
