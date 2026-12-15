// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:meta/meta.dart';

/// A monotonic clock: the time elapsed since a fixed point. The player
/// reads its deadlines through one, so a change of the wall clock moves
/// none of them and a test drives them (`Player.withSession`).
@internal
typedef MonoClock = Duration Function();

/// The clock of a player: a [Stopwatch] started now.
@internal
MonoClock stopwatchClock() {
  final watch = Stopwatch()..start();
  return () => watch.elapsed;
}
