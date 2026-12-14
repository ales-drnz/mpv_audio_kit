// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The waits in place of a fixed delay: on a condition, on a value that
// must not change, on the core. A file of its own, so the unit tests take
// it without the libmpv helpers.

import 'dart:async';

import 'package:mpv_audio_kit/mpv_audio_kit.dart' show Player;
import 'package:test/test.dart' show Matcher, StringDescription, fail;

/// Polls [condition] every [interval] until it holds, and fails the test
/// with [reason] when it still does not after [timeout]. Use it in place
/// of a fixed delay before asserting a state that mpv reaches
/// asynchronously: it returns as soon as the state lands, and waits
/// longer under a loaded suite instead of flaking.
Future<void> waitUntil(
  FutureOr<bool> Function() condition, {
  Duration timeout = const Duration(seconds: 5),
  Duration interval = const Duration(milliseconds: 20),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!await condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail(reason ?? 'condition not met within $timeout');
    }
    await Future<void>.delayed(interval);
  }
}

/// Reads [read] every [interval] for [window] and fails the test with
/// [reason] at the first value [matcher] does not take. Use it where a
/// test shows that something does not happen (no event after dispose, no
/// frame while paused): the window is the time it waits, stated once,
/// and a change fails as soon as it shows.
Future<void> expectStays<T>(
  FutureOr<T> Function() read,
  Matcher matcher, {
  Duration window = const Duration(milliseconds: 300),
  Duration interval = const Duration(milliseconds: 20),
  String? reason,
}) async {
  final watch = Stopwatch()..start();
  while (true) {
    final value = await read();
    final state = <Object?, Object?>{};
    if (!matcher.matches(value, state)) {
      final description = StringDescription();
      matcher.describeMismatch(value, description, state, false);
      fail(
        '${reason ?? 'the value changed'} after '
        '${watch.elapsedMilliseconds} ms of $window: $value '
        '(${matcher.describe(StringDescription())}; $description)',
      );
    }
    if (watch.elapsed >= window) return;
    await Future<void>.delayed(interval);
  }
}

/// Returns once [player]'s core has run every call made before it, and
/// the events those calls produced have reached [Player.state].
///
/// The read of a property is answered by the core in order with its
/// other work, and the event isolate forwards the answer after the events
/// that came before it. The last turn of the event loop lets the
/// listeners of the streams see them. Use it in place of a fixed delay
/// after a call whose effect is synchronous in the core (a property, a
/// command); something that takes time (a file that loads, a track that
/// ends) is a waitUntil.
Future<void> barrier(Player player) async {
  await player.getRawProperty('pid');
  await Future<void>.delayed(Duration.zero);
}
