// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// What RecoveryMachine (recovery_machine.dart) asks of the player. Each
// effect is a value: the player carries it out, and a test compares it.

/// @docImport 'recovery_machine.dart';
library;

import 'package:meta/meta.dart';

import '../../types/state/network_wait.dart';

/// What [RecoveryMachine] asks of the player.
@internal
sealed class RecoveryEffect {
  const RecoveryEffect();
}

/// What goes out to the core, or to the app, for an attempt: only while the
/// episode that asked for it lasts.
@internal
sealed class AttemptEffect extends RecoveryEffect {
  const AttemptEffect();
}

/// Call [RecoveryMachine.timer] with [token] after [delay]. A newer
/// schedule replaces the older one.
@internal
final class ScheduleAttempt extends RecoveryEffect {
  const ScheduleAttempt(this.delay, this.token);

  /// How long to wait.
  final Duration delay;

  /// The token to hand back.
  final int token;

  @override
  bool operator ==(Object other) =>
      other is ScheduleAttempt && other.delay == delay && other.token == token;

  @override
  int get hashCode => Object.hash(delay, token);

  @override
  String toString() => 'ScheduleAttempt($delay, $token)';
}

/// Cancel the scheduled call, if any.
@internal
final class CancelAttempt extends RecoveryEffect {
  const CancelAttempt._();

  /// The effect.
  static const effect = CancelAttempt._();

  @override
  String toString() => 'CancelAttempt';
}

/// Try the read again from the end of the cache, while the cache plays
/// (`demuxer-read-retry`).
@internal
final class TryRead extends AttemptEffect {
  const TryRead._();

  /// The effect.
  static const effect = TryRead._();

  @override
  String toString() => 'TryRead';
}

/// Read the held entry again (`network-held`): from the end of its cache,
/// or by a seek to where it waits when the core cannot.
@internal
final class TryHeld extends AttemptEffect {
  const TryHeld._();

  /// The effect.
  static const effect = TryHeld._();

  @override
  String toString() => 'TryHeld';
}

/// Ask the source resolver where the held entry is now, beside the attempt: a
/// server can be reached at another address meanwhile. The player answers
/// [RecoveryMachine.moved] when it is another one, and nothing otherwise.
@internal
final class AskAddress extends AttemptEffect {
  const AskAddress._();

  /// The effect.
  static const effect = AskAddress._();

  @override
  String toString() => 'AskAddress';
}

/// Leave out the segment the entry cannot get, and read on from the next one
/// (`demuxer-read-skip`). The player answers [RecoveryMachine.unskippable] when
/// the core refuses, and [RecoveryMachine.skipRefused] when the next one is
/// refused before the core tells that it reads on.
@internal
final class SkipSegment extends AttemptEffect {
  const SkipSegment._();

  /// The effect.
  static const effect = SkipSegment._();

  @override
  String toString() => 'SkipSegment';
}

/// Open the entry [entryId] again, which failed to open, or which the
/// server refused to read on (a signed URL that expired, a source that is
/// gone), or whose server is at another address: then [at] is where it
/// stopped, and the player seeks there once it opened.
@internal
final class TryOpen extends AttemptEffect {
  const TryOpen(this.entryId, {this.at});

  /// The `playlist_entry_id` of the entry.
  final int entryId;

  /// Where the playback goes on once the entry opened; null from its
  /// start.
  final Duration? at;

  @override
  bool operator ==(Object other) =>
      other is TryOpen && other.entryId == entryId && other.at == at;

  @override
  int get hashCode => Object.hash(entryId, at);

  @override
  String toString() =>
      at == null ? 'TryOpen($entryId)' : 'TryOpen($entryId, at: $at)';
}

/// An attempt failed, or the machine gave up ([givenUp]): the player emits
/// a network error.
@internal
final class ReportFailure extends RecoveryEffect {
  const ReportFailure(this.cause, this.attempt, {this.givenUp = false});

  /// Why the entry waits.
  final NetworkCause cause;

  /// The attempts made so far.
  final int attempt;

  /// Whether the machine gave up.
  final bool givenUp;

  @override
  bool operator ==(Object other) =>
      other is ReportFailure &&
      other.cause == cause &&
      other.attempt == attempt &&
      other.givenUp == givenUp;

  @override
  int get hashCode => Object.hash(cause, attempt, givenUp);

  @override
  String toString() => 'ReportFailure($cause, $attempt, givenUp: $givenUp)';
}

/// The machine gave up: the player writes the play intent off, and the
/// entry stays the current one.
@internal
final class GiveUp extends RecoveryEffect {
  const GiveUp._();

  /// The effect.
  static const effect = GiveUp._();

  @override
  String toString() => 'GiveUp';
}

/// Go on with the entry after [entryId], which its server keeps refusing or
/// no longer has, while the network works: the entry failed as content does.
@internal
final class SkipEntry extends RecoveryEffect {
  const SkipEntry(this.entryId);

  /// The `playlist_entry_id` of the refused entry.
  final int entryId;

  @override
  bool operator ==(Object other) =>
      other is SkipEntry && other.entryId == entryId;

  @override
  int get hashCode => entryId.hashCode;

  @override
  String toString() => 'SkipEntry($entryId)';
}

/// Write [wait] into the state.
@internal
final class PublishWait extends RecoveryEffect {
  const PublishWait(this.wait);

  /// The recovery state.
  final NetworkWait wait;

  @override
  bool operator ==(Object other) => other is PublishWait && other.wait == wait;

  @override
  int get hashCode => wait.hashCode;

  @override
  String toString() => 'PublishWait($wait)';
}
