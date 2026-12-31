// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/effects/player_chain.dart';
import 'package:test/test.dart';

void main() {
  test('the stages run after one conversion to float', () {
    expect(
      playerEffectsChain(const [
        EqualizerEffect(enabled: false),
        EqualizerEffect(),
        RawAudioEffect('lavfi-pan=mono|c0=c0+c1'),
      ]),
      'format=floatp,@aek_equalizer_1:lavfi-equalizer,lavfi-pan=mono|c0=c0+c1',
    );
  });

  test('HDCD gets the bits of the source', () {
    expect(
      playerEffectsChain(const [HdcdEffect(), EqualizerEffect()]),
      '@aek_hdcd_0:lavfi-hdcd,format=floatp,@aek_equalizer_0:lavfi-equalizer',
    );
    expect(
      playerEffectsChain(const [RawAudioEffect('lavfi-hdcd')]),
      'lavfi-hdcd',
    );
  });

  test('no stage, no conversion', () {
    for (final effects in const <List<AudioEffect>>[
      [],
      [EqualizerEffect(enabled: false)],
      [RawAudioEffect(' ')],
    ]) {
      expect(playerEffectsChain(effects), '');
    }
  });
}
