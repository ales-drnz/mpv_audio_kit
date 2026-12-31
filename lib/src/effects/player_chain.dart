// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import '../generated/audio_effects_settings.dart';

/// The `af` chain the player writes for [effects]: their stages, computed
/// in floating point. Many filters of FFmpeg work in the sample format of
/// the source, and on 16 bits an equalizer rounds and clips its own
/// output. mpv's `format` converts the audio once, and passes on what is
/// float already, as every lossy codec decodes to.
///
/// HDCD reads its codes from the bits of the source, so the conversion
/// comes after it.
String playerEffectsChain(List<AudioEffect> effects) {
  final after =
      effects.lastIndexWhere((e) => e.enabled && e.filterName == 'hdcd') + 1;
  final rest = effects.sublist(after);
  if (audioEffectsChain(rest).isEmpty) return audioEffectsChain(effects);
  return audioEffectsChain([
    ...effects.take(after),
    const RawAudioEffect('format=floatp'),
    ...rest,
  ]);
}
