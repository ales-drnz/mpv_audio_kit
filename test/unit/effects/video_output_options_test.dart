// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// ignore_for_file: deprecated_member_use_from_same_package

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

/// Three options give their filter a video output, which mpv refuses with
/// the whole chain. They are deprecated and never sent.
void main() {
  for (final (effect, wire) in [
    (const AiirEffect(response: true), 'lavfi-aiir'),
    (const AnequalizerEffect(curves: true), 'lavfi-anequalizer'),
    (const Ebur128Effect(video: true), 'lavfi-ebur128'),
  ]) {
    test('${effect.filterName} is sent without its video output', () {
      expect(effect.toFilterString(), wire);
    });
  }
}
