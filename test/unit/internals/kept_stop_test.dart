// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:mpv_audio_kit/src/internals/transport/kept_stop.dart';
import 'package:test/test.dart';

void main() {
  late KeptStop kept;
  setUp(() => kept = KeptStop());

  group('the entry a kept stop holds', () {
    test('keep, then take gives it once', () {
      kept.keep(7);
      expect(kept.stopped, 7);
      expect(kept.take(), 7);
      expect(kept.stopped, isNull);
      expect(kept.take(), isNull);
    });

    test('a next or previous moves it', () {
      kept
        ..keep(7)
        ..keep(9);
      expect(kept.stopped, 9);
    });

    test('a file start and a drop end it', () {
      kept
        ..keep(7)
        ..onStartFile();
      expect(kept.stopped, isNull);
      kept
        ..keep(7)
        ..drop();
      expect(kept.stopped, isNull);
    });
  });

  group('the entry openAll keeps after its jump', () {
    test('mpv indices from the hidden entry on are one more', () {
      expect(kept.toCore(0), 0);
      expect(kept.fromCoreCount(3), 3);
      kept.hide(0);
      expect(kept.toCore(0), 1);
      expect(kept.toCore(1), 2);
      expect(kept.fromCoreCount(3), 2);
      expect(kept.fromCoreCount(0), 0);
      kept.hide(2);
      expect(kept.toCore(1), 1);
      expect(kept.toCore(2), 3);
    });

    test('retain returns the id and release of it shows it again', () {
      expect(kept.retain(4), 4);
      kept.hide(0);
      kept.release(4);
      expect(kept.retained, isNull);
      expect(kept.hiddenAt, isNull);
      expect(kept.toCore(0), 0);
    });

    test("a release of another call's entry keeps this one hidden", () {
      kept
        ..retain(4)
        ..hide(1)
        ..release(5)
        ..release(null);
      expect(kept.retained, 4);
      expect(kept.hiddenAt, 1);
    });
  });
}
