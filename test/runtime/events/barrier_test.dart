// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// barrier() of test/_helpers/wait_until.dart: once it returns, the change
// of a property set before it has reached the state and the stream.

@TestOn('mac-os || linux || windows')
library;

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
        for (final v in [37.0, 64.0, 12.0]) {
          await player.setRawProperty('volume', '$v');
          await barrier(player);
          expect(player.state.settings.volume, v);
          expect(seen.last, v, reason: 'the stream saw it too');
        }
      },
    );
  });
}
