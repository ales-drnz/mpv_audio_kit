// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// What a step of the seek cost bench asked of the server, and the rule that
// compares it with the table of the repository.

import 'dart:math' as math;

/// The requests a step made and the KiB it downloaded.
typedef NetworkCost = ({int requests, int kib});

/// The least of [rounds], each number by itself: a slow machine can only add
/// to them.
NetworkCost leastOf(List<NetworkCost> rounds) => (
  requests: rounds.map((r) => r.requests).reduce(math.min),
  kib: rounds.map((r) => r.kib).reduce(math.min),
);

/// Why [measured] is worse than [expected], or `null` when it is not: one
/// request more, or over one and a half times the bytes. The bytes of a step
/// that needs few of them move by a socket buffer or two, so 32 KiB more
/// never count.
String? worseThan(NetworkCost expected, NetworkCost measured) {
  if (measured.requests > expected.requests) {
    return '${measured.requests} requests, ${expected.requests} expected';
  }
  final limit = math.max(expected.kib * 3 ~/ 2, expected.kib + 32);
  if (measured.kib > limit) {
    return '${measured.kib} KiB, ${expected.kib} expected and $limit allowed';
  }
  return null;
}
