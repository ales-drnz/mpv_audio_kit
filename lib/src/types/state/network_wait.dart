// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

/// Why the network kept an entry from playing on.
///
/// {@category Errors and logs}
enum NetworkCause {
  /// The connection failed: a host that does not answer, a name that does
  /// not resolve, a connection that dropped or was refused, a timeout, a
  /// server that asked to slow down (HTTP 429).
  network,

  /// The request was refused: HTTP 401 or 403, a certificate the system
  /// does not trust, a page in place of the media (a captive portal), or
  /// a request the browser blocked (web). Also a source that ends in the
  /// middle of a track, because its server no longer has it: a stream it
  /// converted and dropped, or a file that moved (HTTP 404).
  blocked,

  /// The server cannot send the media now: any HTTP 5xx, 408 or 425.
  server,
}

/// Where the player stands in its recovery from a network error.
///
/// {@category Errors and logs}
enum NetworkWaitPhase {
  /// No network error is being recovered.
  none,

  /// The reading stopped on an error while the cache still plays: the
  /// player tries the read again in the background, and playback goes on.
  reading,

  /// The entry waits for the network: playback holds where it stopped, or
  /// the entry did not open, and the player tries it again with a growing
  /// delay.
  waiting,

  /// The player gave up after `NetworkRecovery.giveUpAfter`: the entry is
  /// still the current one, paused. `Player.retry()` or `Player.play()`
  /// tries again.
  givenUp,
}

/// The recovery of the current entry from a network error.
///
/// The `wait` of [NetworkState]: read it from `player.state.network.wait`,
/// or follow it through `player.stream.networkWait`.
///
/// {@category Errors and logs}
final class NetworkWait {
  /// Where the recovery stands.
  final NetworkWaitPhase phase;

  /// The attempts made so far for this error, `0` before the first one.
  final int attempt;

  /// When the next attempt is due, `null` when none is scheduled: in
  /// [NetworkWaitPhase.none] and [NetworkWaitPhase.givenUp], while the
  /// player is paused, and while an attempt is in flight.
  final DateTime? nextRetryAt;

  /// Why the entry waits, `null` in [NetworkWaitPhase.none].
  final NetworkCause? cause;

  /// Creates a recovery state; the default is [none].
  const NetworkWait({
    this.phase = NetworkWaitPhase.none,
    this.attempt = 0,
    this.nextRetryAt,
    this.cause,
  });

  /// No network error is being recovered.
  static const none = NetworkWait();

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is NetworkWait &&
          other.phase == phase &&
          other.attempt == attempt &&
          other.nextRetryAt == nextRetryAt &&
          other.cause == cause);

  @override
  int get hashCode => Object.hash(phase, attempt, nextRetryAt, cause);

  @override
  String toString() =>
      'NetworkWait(phase: ${phase.name}, attempt: $attempt, '
      'nextRetryAt: $nextRetryAt, cause: ${cause?.name})';
}
