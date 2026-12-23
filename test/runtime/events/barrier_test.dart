// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// barrier() of test/_helpers/wait_until.dart: once it returns, the change
// of a property set before it has reached the state and the stream.

@TestOn('mac-os || linux || windows')
library;

import 'dart:async';

import 'package:test/test.dart';

import '../../_helpers/setter_test_helpers.dart';

void main() {
  runtimeSuite(() {
    test(
      'a property set before the barrier is in the state after it',
      () async {
        final player = await buildPlayer();
        addTearDown(player.dispose);
        final seen = <double>[];
        final sub = player.stream.volume.listen(seen.add);
        addTearDown(sub.cancel);
        final client = player.state.settings.audioClientName;
        // Many rounds: a barrier that returns before the change does so in
        // a part of them only. The write is not awaited, so mpv takes it
        // and the first call of the barrier in one turn, as on a loaded
        // machine.
        for (var round = 0; round < 500; round++) {
          final v = 5.0 + round % 90;
          unawaited(player.setRawProperty('volume', '$v'));
          await barrier(player);
          expect(player.state.settings.volume, v, reason: 'round $round');
          expect(seen.last, v, reason: 'the stream, round $round');
        }
        expect(player.state.settings.audioClientName, client);
      },
    );
  });
}
