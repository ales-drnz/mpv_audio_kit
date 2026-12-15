// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// Impulse responses in the browser: the web module has no file system
// for amovie to open, so ImpulseResponse.load refuses every source with
// its reason instead of failing inside the graph.

@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

void main() {
  test('every source is refused as unsupported on the web', () async {
    for (final source in [
      'asset://assets/room.wav',
      'https://example.com/room.wav',
      '/irs/room.wav',
    ]) {
      await expectLater(
        ImpulseResponse.load(source),
        throwsA(
          isA<ImpulseResponseException>()
              .having(
                (e) => e.reason,
                'reason',
                ImpulseResponseError.unsupportedSource,
              )
              .having((e) => e.source, 'source', source),
        ),
        reason: source,
      );
    }
  });
}
