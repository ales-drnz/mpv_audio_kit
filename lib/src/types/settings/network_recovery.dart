// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

/// How the player recovers an entry from a network error.
///
/// On by default. A connection that drops in the middle of an entry, or a
/// host that does not answer when the entry opens, keeps the entry: the
/// player holds it where it stopped and tries it again, after 1, 2, 4 and
/// then every 5 seconds, until it plays again or [giveUpAfter] passed. The state tells where it stands
/// ([NetworkState.wait], [PlayerStream.networkWait]), and each attempt that
/// fails comes on [PlayerStream.error] as a [NetworkError]. A content error
/// (a file that is not there, or not audio) moves to the next entry as
/// before. A source that its server drops while it plays opens again where
/// it stopped.
///
/// Apply with [Player.setNetworkRecovery]; read it from
/// [PlayerSettings.networkRecovery].
///
/// {@category Network and cache}
final class NetworkRecovery {
  /// The recovery, giving up after [giveUpAfter] (`null`: never).
  const NetworkRecovery({this.giveUpAfter = const Duration(minutes: 5)})
    : enabled = true;

  const NetworkRecovery._off() : enabled = false, giveUpAfter = null;

  /// No recovery: a network error ends the entry, and the player moves to
  /// the next one, as up to 0.8.
  static const off = NetworkRecovery._off();

  /// Whether the player recovers entries from network errors.
  final bool enabled;

  /// How long the player tries an entry again before it gives up, counted
  /// from where the playback stopped, or from the last [Player.play] or
  /// [Player.retry]. While the cache still plays, the player tries on and
  /// never gives up.
  /// `null` never gives up. Given up, the entry stays the current one,
  /// paused.
  ///
  /// [Duration.zero] is for an app that wants no waiting: given up as soon as
  /// the playback stops. An entry that its server refused, or no longer has,
  /// still opens again once from a fresh URL.
  final Duration? giveUpAfter;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is NetworkRecovery &&
          other.enabled == enabled &&
          other.giveUpAfter == giveUpAfter);

  @override
  int get hashCode => Object.hash(enabled, giveUpAfter);

  @override
  String toString() => enabled
      ? 'NetworkRecovery(giveUpAfter: $giveUpAfter)'
      : 'NetworkRecovery.off';
}
