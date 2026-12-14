// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// --score of mutation.dart: a mutant that hangs the tests past the timeout
// was caught, though mutation_test counts it among the undetected.

import 'package:test/test.dart';

import '../bin/mutation.dart';

void main() {
  test('a timeout counts as detected', () {
    // event_isolate.dart in Mutation 49348569034.
    const log = '''
Total tests: 36
Undetected Mutations: 24 (66.67%)
Timeouts: 14
Not covered by tests: 0
''';
    expect(score(log), (
      total: 36,
      detected: 26,
      hung: 14,
      lived: 10,
      notCovered: 0,
    ));
  });

  test('a mutant no test reaches did not live', () {
    // player_dispatch.part.dart in the Sunday run before 56369462.
    const log = '''
Total tests: 18
Undetected Mutations: 14 (77.78%)
Timeouts: 0
Not covered by tests: 13
''';
    expect(score(log), (
      total: 18,
      detected: 4,
      hung: 0,
      lived: 1,
      notCovered: 13,
    ));
  });

  test('a log without the lines has no score', () {
    expect(score('no report here'), isNull);
  });
}
