// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// The fixed waits of a test file: the Future.delayed calls it makes.

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:mak_metrics/fixed_waits.dart';
import 'package:test/test.dart';

int count(String source) => fixedWaits(parseString(content: source).unit);

void main() {
  test('Future.delayed counts, with type arguments or without', () {
    expect(
      count('''
Future<void> f() async {
  await Future.delayed(const Duration(milliseconds: 300));
  await Future<void>.delayed(Duration.zero);
  await Future<int>.delayed(const Duration(seconds: 1), () => 1);
}
'''),
      3,
    );
  });

  test('a comment, a string and another delayed do not', () {
    expect(
      count('''
// await Future.delayed(const Duration(milliseconds: 300));
final s = 'Future.delayed(x)';
Future<void> f(Clock c) async {
  await c.delayed(const Duration(seconds: 1));
  await Stream<int>.empty().first;
}
'''),
      0,
    );
  });
}
