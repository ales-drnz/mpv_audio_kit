// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// expectStays, the window where a value must not change.

import 'package:test/test.dart';

import '../../_helpers/wait_until.dart';

void main() {
  test('a value that holds through the window passes, after the window', () {
    final watch = Stopwatch()..start();
    return expectStays(
      () => 0,
      equals(0),
      window: const Duration(milliseconds: 100),
    ).then((_) => expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(100)));
  });

  test(
    'a change fails as soon as it shows, with the reason and the value',
    () async {
      var value = 0;
      final watch = Stopwatch()..start();
      Future<void>.delayed(const Duration(milliseconds: 60), () => value = 3);
      await expectLater(
        expectStays(
          () => value,
          equals(0),
          window: const Duration(seconds: 5),
          reason: 'frames while paused',
        ),
        throwsA(
          isA<TestFailure>().having(
            (e) => e.message,
            'message',
            allOf(contains('frames while paused'), contains(': 3 ')),
          ),
        ),
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    },
    tags: 'alone',
  );

  test('a value wrong from the start fails at once', () async {
    await expectLater(
      expectStays(() => Future.value([1]), isEmpty),
      throwsA(isA<TestFailure>()),
    );
  });
}
