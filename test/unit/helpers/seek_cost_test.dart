// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The rule of the seek cost bench (test/runtime/network/seek_cost_test.dart).

import 'package:flutter_test/flutter_test.dart';

import '../../_helpers/seek_cost.dart';

void main() {
  const row = (requests: 2, kib: 200);

  test('the same cost, and a lower one, pass', () {
    expect(worseThan(row, row), isNull);
    expect(worseThan(row, (requests: 1, kib: 20)), isNull);
  });

  test('one request more fails', () {
    expect(worseThan(row, (requests: 3, kib: 200)), contains('3 requests'));
  });

  test('the bytes fail past one and a half times', () {
    expect(worseThan(row, (requests: 2, kib: 300)), isNull);
    expect(worseThan(row, (requests: 2, kib: 301)), contains('301 KiB'));
  });

  test('a few buffers more than a small number pass', () {
    const small = (requests: 1, kib: 16);
    expect(worseThan(small, (requests: 1, kib: 48)), isNull);
    expect(worseThan(small, (requests: 1, kib: 49)), isNotNull);
  });

  test('the least of the rounds takes each number by itself', () {
    expect(leastOf([(requests: 3, kib: 80), (requests: 2, kib: 96)]), (
      requests: 2,
      kib: 80,
    ));
  });
}
