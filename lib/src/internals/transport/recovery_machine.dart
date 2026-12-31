// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// The recovery of an entry from a network error as a pure state machine.
// The core does not move on from such an error (patch network_hold of
// libmpv-scripts): it holds the entry where the reading stopped, or keeps
// the playlist where it is when the entry fails to open. This machine
// decides when to try again and what the state shows; each input returns
// the effects the player then carries out, so the rules run without a core
// (recovery_machine_test).

import 'dart:async';
import 'dart:math';

import 'package:meta/meta.dart';

import '../../types/state/network_wait.dart';

/// Starts the timer of an attempt: [fire] runs after [delay], unless the
/// returned callback cancelled it first.
@internal
typedef RecoveryTimer =
    void Function() Function(Duration delay, void Function() fire);

/// The timer of the attempts: [Timer].
@internal
void Function() defaultRecoveryTimer(Duration delay, void Function() fire) =>
    Timer(delay, fire).cancel;

/// The timer the players start their attempts with; a test replaces it to
/// fire them by hand.
@internal
RecoveryTimer recoveryTimer = defaultRecoveryTimer;

/// What [RecoveryMachine] asks of the player.
@internal
sealed class RecoveryEffect {
  const RecoveryEffect();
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
final class TryRead extends RecoveryEffect {
  const TryRead._();

  /// The effect.
  static const effect = TryRead._();

  @override
  String toString() => 'TryRead';
}

/// Read the held entry again (`network-held`): from the end of its cache,
/// or by a seek to where it waits when the core cannot.
@internal
final class TryHeld extends RecoveryEffect {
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
final class AskAddress extends RecoveryEffect {
  const AskAddress._();

  /// The effect.
  static const effect = AskAddress._();

  @override
  String toString() => 'AskAddress';
}

/// Leave out the segment the held entry cannot get, and read on from the
/// next one (`demuxer-read-skip`). The player answers
/// [RecoveryMachine.unskippable] when the core refuses.
@internal
final class SkipSegment extends RecoveryEffect {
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
final class TryOpen extends RecoveryEffect {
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

/// How an entry waits: [read] while the cache still plays, [held] where
/// the reading stopped, [open] when it failed to open.
@internal
enum RecoveryMode { read, held, open }

/// Where the recovery of an entry whose source is gone stands: see
/// [RecoveryMachine.gone].
enum _Gone {
  /// The next attempt opens the entry again.
  reopen,

  /// The source opened again reads.
  reopened,

  /// It lacks the same place: the next attempt leaves out one segment.
  skip,

  /// The segment was left out, and the source reads on.
  skipped,
}

/// What is known of a source at another address: see [RecoveryMachine.moved].
enum _Move {
  /// The app told it: the attempt at the old one comes first.
  told,

  /// The old one failed since: the next attempt opens the entry there.
  due,
}

/// How often the app was asked for the address, and when last.
typedef _Asked = ({int times, DateTime at});

final class _Episode {
  _Episode(this.entryId, this.mode, this.cause, this.since, this.resumeAt)
    : cachedTo = resumeAt,
      farthest = resumeAt;

  final int entryId;
  RecoveryMode mode;
  NetworkCause cause;

  /// When the budget started: the error, or the last play() or retry().
  /// What the cache still plays is no wait: the budget starts where the
  /// playback stops.
  DateTime since;

  /// Playback past this position is the way out: the entry plays again.
  Duration resumeAt;

  /// How far the entry ever played, or was read to when it stopped. Only
  /// the playback past it gives the budget back: one that opens again a bit
  /// before, or from its start, plays again what it had played.
  Duration farthest;

  /// The held source cannot seek and was given up: the next attempt opens
  /// it from its start.
  bool fromStart = false;

  /// The end of the cache before the core read again: past it, the read
  /// goes on ([RecoveryMachine.cached]).
  Duration cachedTo;

  /// The cache grew since the attempt in course went out.
  bool grew = false;

  /// The budget was found spent long after its end, and got a last stretch
  /// ([RecoveryMachine._spent]).
  bool extended = false;

  int attempt = 0;

  /// The attempts made before the server gave the answer that stops the
  /// entry now: those of an outage are no refusals.
  int before = 0;

  /// The attempts made since that answer.
  int get refused => attempt - before;

  /// The last position [RecoveryMachine.progress] saw.
  Duration? playedTo;
  bool paused = false;
  bool givenUp = false;

  /// An attempt went out and its answer has not come.
  bool inFlight = false;

  /// The core answered that it reads again: the machine waits for the
  /// playback to pass [resumeAt], and tries nothing meanwhile.
  bool confirming = false;

  /// The entry opened again in this episode.
  bool reopened = false;

  /// The server refused the URL the entry reads from, or no longer has what
  /// it gives: to read on would fail again, the entry opens again from a
  /// fresh one.
  bool renews = false;

  /// Set once its source is at another address.
  _Move? move;

  /// The questions for the address so far, null for none.
  _Asked? asked;

  /// Set once the source of the entry is gone, null when the reading stopped
  /// for another reason.
  _Gone? gone;

  /// The playback stopped at the farthest point, so the budget runs: a new
  /// open that stops there again does not start it anew.
  bool stopped = false;

  /// The cache ran out while the read was tried again
  /// ([RecoveryMachine.starved]): the entry waits, as when it is held.
  bool starved = false;

  /// When the playback last moved on: the budget of a read that the core
  /// answered counts from there while the cache plays.
  DateTime? movedAt;

  int? token;

  /// When the next attempt may go out, also past the end of the budget;
  /// null when none waits.
  DateTime? attemptAt;
  DateTime? nextAt;

  /// The Retry-After the server asked for with the last failure: the next
  /// attempt waits at least that long.
  Duration retryAfter = Duration.zero;

  /// When the timer of [token] is due, also for a deadline that shows no
  /// next attempt ([nextAt] null): a timer that fires much later tells
  /// that the app slept.
  DateTime? dueAt;
}

/// What an entry that plays again still owes its budget: see
/// [RecoveryMachine._debt].
final class _Debt {
  _Debt(_Episode e, this.last)
    : entryId = e.entryId,
      farthest = e.farthest,
      since = e.since,
      cause = e.cause,
      attempt = e.attempt,
      before = e.before,
      gone = e.gone,
      asked = e.asked;

  final int entryId;
  final Duration farthest;
  final DateTime since;
  final NetworkCause cause;
  final int attempt;
  final int before;
  final _Gone? gone;
  final _Asked? asked;

  /// The last position, and how long it played since it opened.
  Duration last;
  Duration played = Duration.zero;
}

/// The recovery of an entry from a network error: see the inputs.
///
/// An error starts an episode for its entry. The first attempt comes
/// after [backoff] first delay, each next one after the next delay, the
/// last delay repeating. An attempt that fails reports a failure (the
/// error itself does not, so a blip that the first attempt mends stays
/// silent). The episode ends when the playback of its entry passes the
/// point it stopped at, which also gives back the budget; it is given up
/// once [giveUpAfter] passed since it started, or since the last play()
/// or retry(). A pause stops the attempts; play() and retry() try at once
/// with a new budget. A call that moves away from the entry (a stop, an
/// open, a jump) ends it with [reset].
///
/// The time of the budget comes from a clock of the wall ([now]), which
/// goes on while the device sleeps; the timers belong to the player.
@internal
final class RecoveryMachine {
  /// A machine whose budget reads the time from [now].
  RecoveryMachine({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  /// How much two stops at the same place differ (a packet, a read ahead).
  static const _slack = Duration(milliseconds: 500);

  /// The delays before each attempt; the last one repeats. The network
  /// that comes back is found by the next attempt, so the last delay is
  /// also the longest the user waits for it once back: 5 s, as ExoPlayer.
  static const backoff = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 5),
  ];

  /// How long an episode lasts before the machine gives up; `null` never.
  Duration? giveUpAfter = const Duration(minutes: 5);

  /// How long after each question for the address ([AskAddress]) the next one
  /// may come; the last repeats. An answer can cost the app a request.
  static const askAgain = [
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(seconds: 60),
  ];

  /// The least time left to try in: of a budget found spent at least this long
  /// after its end (the app slept, or the clock jumped, and nothing was tried
  /// meanwhile), and for the first fresh source to start playing.
  static const _grace = Duration(seconds: 30);

  /// Whether the app has a source resolver, which can give an entry a fresh
  /// URL and tell its address again.
  bool hasResolver = false;

  _Episode? _e;

  /// The budget of an entry that opened again and plays, short of the
  /// farthest it had played to: its wait is over in the state, but one that
  /// stops again there goes on with the same budget.
  _Debt? _debt;
  int _tokens = 0;
  NetworkWait _published = NetworkWait.none;

  /// The recovery state the machine last published.
  NetworkWait get wait => _published;

  /// The entry an episode is about, `null` without one.
  int? get entryId => _e?.entryId;

  /// Whether the machine follows the playback of entry [entryId]: it waits,
  /// or its budget still counts.
  bool follows(int entryId) =>
      _e?.entryId == entryId || _debt?.entryId == entryId;

  /// Where the playback of the entry goes on, zero without an episode.
  Duration get resumeAt => _e?.resumeAt ?? Duration.zero;

  /// How the entry of the episode waits, `null` without one.
  RecoveryMode? get mode => _e?.mode;

  /// Whether entry [entryId] waits because its server refused the URL it
  /// had, or no longer has what it gives: it needs a fresh one.
  bool renews(int? entryId) {
    final e = _e;
    return e != null && e.entryId == entryId && e.renews;
  }

  /// The delays after [refusals] attempts, for an entry its server refuses
  /// or no longer has: each open can start new work on the server.
  static const refusedBackoff = [
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(seconds: 60),
  ];

  static Duration _delay(int attempt) =>
      backoff[attempt < backoff.length ? attempt : backoff.length - 1];

  /// The reading of entry [entryId] stopped on an error while its cache
  /// plays (`demuxer-read-error`). [resumeAt] is the end of the cache.
  /// [cause] and [retryAfter] are those the core tells
  /// (`demuxer-read-cause`, `demuxer-retry-after`).
  List<RecoveryEffect> readError(
    int entryId, {
    required Duration resumeAt,
    bool paused = false,
    NetworkCause cause = NetworkCause.network,
    Duration retryAfter = Duration.zero,
  }) =>
      _failure(entryId, RecoveryMode.read, cause, resumeAt, paused, retryAfter);

  /// The reading of entry [entryId] stopped because its source is gone,
  /// while the cache plays up to [resumeAt]. The core asked a few times
  /// before it said so: nothing is tried until it holds the entry ([gone]).
  List<RecoveryEffect> readGone(
    int entryId, {
    required Duration resumeAt,
    bool paused = false,
  }) {
    // Held, or opened again: the hold tells, with it or after it.
    if (_e?.entryId == entryId && _e?.mode != RecoveryMode.read) {
      return const [];
    }
    final (e, effects) = _lose(entryId, RecoveryMode.read, resumeAt, paused);
    e.inFlight = e.confirming = false;
    return _publish(effects..addAll(_cancel(e)));
  }

  /// The core holds entry [entryId] at [at] because its source is gone: a
  /// session the server dropped, a file moved away. It opens again from a
  /// fresh URL and goes on from there, as a blocked one does, and at once:
  /// the server answered, there is nothing to wait for.
  ///
  /// A fresh source that stops at the same place, by the end of its cache
  /// ([cachedTo]), has a hole there: that segment is left out ([SkipSegment]).
  /// When the next one does not come either, or the source stops short of the
  /// place, it failed too. After [refusals] of them, or one when no resolver
  /// gives another URL, the entry after this one plays, with [canSkip];
  /// without it the entry waits.
  List<RecoveryEffect> gone(
    int entryId, {
    required Duration at,
    Duration cachedTo = Duration.zero,
    bool paused = false,
    bool canSkip = false,
  }) {
    final (e, effects) = _lose(entryId, RecoveryMode.held, at, paused);
    final place = _place(e, at);
    // Not where the output was: how far behind it is, is a matter of chance.
    final stop = cachedTo > place ? cachedTo : place;
    if (e.gone == _Gone.reopen) e.farthest = stop;
    _stops(e);
    e
      ..mode = RecoveryMode.held
      ..resumeAt = place
      ..starved = false
      ..renews = true;
    if (e.givenUp) return _publish(effects);
    switch (e.gone!) {
      case _Gone.reopened when stop >= e.farthest - _slack:
        e.gone = _Gone.skip;
      case _Gone.reopened || _Gone.skipped:
        return [...effects, ..._sourceFailed(e, canSkip: canSkip)];
      case _Gone.reopen || _Gone.skip:
        break;
    }
    e.inFlight = e.confirming = false;
    return e.paused
        ? _publish(effects..addAll(_cancel(e)))
        : [...effects, ..._attempt(e)];
  }

  // The source of entry [entryId] is gone: its episode, and what ends with
  // the one in course, whose attempt failed.
  (_Episode, List<RecoveryEffect>) _lose(
    int entryId,
    RecoveryMode mode,
    Duration at,
    bool paused,
  ) {
    var e = _e;
    var effects = <RecoveryEffect>[];
    if (e == null || e.entryId != entryId) {
      e = _episode(entryId, mode, NetworkCause.blocked, at);
      effects = _replace(e, paused);
    }
    final stops = e.gone == null;
    if (stops) {
      if (e.mode != RecoveryMode.open && (e.inFlight || e.confirming)) {
        effects.add(ReportFailure(NetworkCause.blocked, e.attempt));
      }
      e.gone = _Gone.reopen;
    }
    _tell(e, NetworkCause.blocked, anew: stops && !e.renews);
    return (e, effects);
  }

  // The server's answer to entry [e], or that there is none. The refusals
  // count from the first answer after an outage, whichever way it waits, and
  // [anew] when what failed until now was another way to read.
  void _tell(_Episode e, NetworkCause cause, {bool anew = false}) {
    final answers =
        e.cause == NetworkCause.network && cause != NetworkCause.network;
    if (anew || answers) e.before = e.attempt;
    e.cause = cause;
  }

  // Where entry [e] stopped when the core tells [at]. Opened again, it goes on
  // from the point: until it plays the core may tell a position before it, or
  // none, which reads as zero.
  Duration _place(_Episode e, Duration at) =>
      e.mode == RecoveryMode.open && at < e.resumeAt ? e.resumeAt : at;

  /// The source of entry [entryId], which waits for its server, is at
  /// another address. Once an attempt at the old one fails after this, and the
  /// cache has played out, the entry opens there from where it stopped: a
  /// short cut goes on in place, with what the cache holds.
  void moved(int entryId) {
    final e = _e;
    if (e?.entryId == entryId && e?.mode != RecoveryMode.open) {
      e!.move = _Move.told;
    }
  }

  /// The core refused [SkipSegment]: the source has no segments, and one
  /// more would lack the same. The entry after it plays, with [canSkip];
  /// without it the entry waits.
  List<RecoveryEffect> unskippable({bool canSkip = false}) {
    final e = _e;
    if (e == null || !e.inFlight || e.gone != _Gone.skipped) return const [];
    return canSkip && !e.paused ? _leave(e) : _sourceFailed(e);
  }

  // The source opened again failed as the one before it.
  List<RecoveryEffect> _sourceFailed(_Episode e, {bool canSkip = false}) {
    e.gone = _Gone.reopen;
    return canSkip && _refusedForGood(e) ? _leave(e) : _fail(e);
  }

  // The entry failed: the one after it plays.
  List<RecoveryEffect> _leave(_Episode e) => [
    ReportFailure(e.cause, e.attempt),
    ...reset(),
    SkipEntry(e.entryId),
  ];

  /// The reading of entry [entryId] goes on again (`demuxer-read-error`
  /// false).
  List<RecoveryEffect> readResumed(int entryId) =>
      _answered(entryId, RecoveryMode.read);

  /// The core holds entry [entryId] at [at], where its reading stopped
  /// (`network-held`), for [cause]. Blocked (a 401 or 403: a signed URL
  /// that expired), reading on is refused again: the entry opens again
  /// from its URL, and the player seeks to [at].
  List<RecoveryEffect> held(
    int entryId, {
    required Duration at,
    bool paused = false,
    NetworkCause cause = NetworkCause.network,
    Duration retryAfter = Duration.zero,
  }) => _failure(entryId, RecoveryMode.held, cause, at, paused, retryAfter);

  /// `demuxer-cache-time`: entry [entryId] is cached up to [end]. Further
  /// than when the read stopped, once the core answered, the read goes on:
  /// the episode ends, however much of the cache is still to play.
  List<RecoveryEffect> cached(int entryId, Duration end) {
    final e = _e;
    if (e == null || e.entryId != entryId || e.mode != RecoveryMode.read) {
      return const [];
    }
    // A seek out of the cache started another one, which grows from there.
    if (end < e.cachedTo - _slack) {
      e.cachedTo = end;
      return const [];
    }
    if (end <= e.cachedTo) return const [];
    if (e.confirming) return _goesOn(e);
    // Before an attempt it is a value told late, of what was read before
    // the error. During one it is the read that goes on, told ahead of the
    // answer.
    e.cachedTo = end;
    e.grew = e.inFlight;
    return const [];
  }

  /// The cache of entry [entryId] ran out, or plays again
  /// (`paused-for-cache`). An attempt to read again can last as long as the
  /// timeout of the network, and the core holds the entry only once it
  /// failed: the entry waits from here, and so does its budget.
  List<RecoveryEffect> starved(int entryId, bool starved) {
    final e = _e;
    if (e == null || e.entryId != entryId || e.mode != RecoveryMode.read) {
      return const [];
    }
    if (e.starved == starved) return const [];
    e.starved = starved;
    if (starved) _stops(e);
    return e.attemptAt == null ? _publish(const []) : rebudget();
  }

  // The playback stopped: the budget runs from here, but only the first
  // time it stops at this place.
  void _stops(_Episode e) {
    if (e.stopped) return;
    e
      ..stopped = true
      ..since = _now();
  }

  /// The hold of entry [entryId] ended: a seek reads it again.
  List<RecoveryEffect> released(int entryId) =>
      _answered(entryId, RecoveryMode.held);

  /// Entry [entryId] failed to open for [cause], and the core kept the
  /// playlist where it is. With [canSkip] an entry that never played and
  /// that its server keeps refusing is left for the next one ([SkipEntry])
  /// after [refusals] attempts.
  List<RecoveryEffect> openFailed(
    int entryId,
    NetworkCause cause, {
    bool paused = false,
    Duration retryAfter = Duration.zero,
    Duration resumeAt = Duration.zero,
    bool canSkip = false,
  }) {
    final e = _e;
    if (e != null && e.entryId == entryId && e.inFlight) {
      _tell(e, cause);
      if (canSkip &&
          e.farthest == Duration.zero &&
          retryAfter == Duration.zero &&
          _refusedForGood(e)) {
        return _leave(e);
      }
    }
    return _failure(
      entryId,
      RecoveryMode.open,
      cause,
      resumeAt,
      paused,
      retryAfter,
    );
  }

  // Refused at the last attempt it gets when another entry can play. A source
  // that is gone, and that no resolver replaces, gets one.
  bool _refusedForGood(_Episode e) =>
      !e.paused &&
      e.cause != NetworkCause.network &&
      e.refused >= (e.gone == null || hasResolver ? refusals : 1);

  /// How many attempts an entry that its server refuses to open
  /// ([openFailed]) or no longer has ([gone]) gets, when another one comes
  /// after it.
  static const refusals = 3;

  /// Entry [entryId] opened (MPV_EVENT_FILE_LOADED).
  List<RecoveryEffect> opened(int entryId) =>
      _answered(entryId, RecoveryMode.open);

  /// The playback of entry [entryId] is at [position]: past the point the
  /// episode stopped at, the episode ends. A held entry only once the core
  /// released it: until then the output plays out what the decoder had
  /// when the core held it, past the point of the hold.
  ///
  /// The playback that starts over from near the point, with no seek of
  /// the user (the loop of the file, an A-B loop), went through what
  /// stopped: the last position reported before the end can be short of
  /// the point, and the next ones are all before it.
  List<RecoveryEffect> progress(int entryId, Duration position) {
    final e = _e;
    if (e == null || e.entryId != entryId) {
      _repay(entryId, position);
      return const [];
    }
    if (e.mode != RecoveryMode.read && !e.confirming) {
      return _drained(e, position);
    }
    final last = e.playedTo ?? position;
    e.playedTo = position;
    final point = _point(e);
    _moved(e, last, position, point);
    if (position > point) return _plays(e);
    return _looped(e, last, position) ? reset() : const [];
  }

  // The position past which the entry plays what it waited for. The core
  // tells the end of the cache a bit short of the last position it plays:
  // only past it by more is it what it read since.
  Duration _point(_Episode e) => e.mode != RecoveryMode.read
      ? e.resumeAt
      : (e.cachedTo > e.resumeAt ? e.cachedTo : e.resumeAt) + _slack;

  // The playback moved from [last] to [position]: while the cache plays the
  // budget has not started, it does where the playback stops.
  void _moved(_Episode e, Duration last, Duration position, Duration point) {
    if (position > last) {
      e.movedAt = _now();
      if (position > e.farthest || !e.stopped) e.since = _now();
    }
    if (position <= e.farthest) return;
    if (e.mode == RecoveryMode.read && position <= point) return;
    e.farthest = position;
    e.stopped = false;
  }

  // Whether the playback started over with a loop. Opened again, the
  // position starts over with none.
  bool _looped(_Episode e, Duration last, Duration position) {
    const near = Duration(seconds: 2);
    return e.confirming &&
        !e.reopened &&
        last >= e.resumeAt - near &&
        position < last - near;
  }

  /// Entry [entryId], opened again to go on from [resumeAt], cannot seek
  /// there: it plays from its start, and its playback ends the wait. The
  /// budget goes on short of the farthest it had played to.
  void startsOver(int entryId) {
    final e = _e;
    if (e == null || e.entryId != entryId || !e.reopened) return;
    e.resumeAt = Duration.zero;
    e.playedTo = null;
  }

  // The entry plays: no wait to show. Short of the farthest it had played
  // to, the budget goes on counting.
  List<RecoveryEffect> _plays(_Episode e) {
    final effects = reset();
    final at = e.playedTo ?? Duration.zero;
    if (at <= e.farthest + _slack) {
      _debt = _Debt(e, at);
    }
    return effects;
  }

  // The read goes on while the cache plays: the same, once the budget runs.
  List<RecoveryEffect> _goesOn(_Episode e) => e.stopped ? _plays(e) : reset();

  // The playback of an entry whose budget still counts. Past the farthest,
  // the budget is given back; so is it after [healthy] of playback, for a
  // live stream, which starts over from zero each time it opens.
  void _repay(int entryId, Duration position) {
    final d = _debt;
    if (d == null || d.entryId != entryId) return;
    final step = position - d.last;
    d.last = position;
    if (step > Duration.zero && step < const Duration(seconds: 2)) {
      d.played += step;
    }
    if (position > d.farthest + _slack || d.played >= healthy) _debt = null;
  }

  /// How long an entry that opened again has to play before its next stop
  /// starts a new budget, though it did not pass the farthest it had played
  /// to.
  static const healthy = Duration(seconds: 30);

  // A position of an entry that does not play. While it opens the core has
  // none, which reads as zero: no loop, and no place it played to. Held, the
  // output plays out what the decoder had: an entry that opens again goes on
  // from there, or that would play twice.
  List<RecoveryEffect> _drained(_Episode e, Duration position) {
    if (e.mode == RecoveryMode.open) {
      e.playedTo = null;
      return const [];
    }
    e.playedTo = position;
    if (!e.inFlight) {
      // Back from the point with no seek of the user: a loop, whose seek to
      // its start failed. The core stands there, and goes on from there.
      if (position < e.resumeAt) e.farthest = position;
      e.resumeAt = position;
    }
    if (position > e.farthest) e.farthest = position;
    return const [];
  }

  /// [giveUpAfter] changed: an attempt that waits comes at its time, or the
  /// give-up in its place when the budget ends first.
  List<RecoveryEffect> rebudget() {
    final e = _e;
    if (e == null || e.attemptAt == null) return const [];
    return _publish(_arm(e, _now()));
  }

  /// The timer [token] fired.
  List<RecoveryEffect> timer(int token) {
    final e = _e;
    if (e == null || e.token != token) return const [];
    final due = e.dueAt;
    e.token = null;
    e.attemptAt = null;
    e.nextAt = null;
    e.dueAt = null;
    if (e.givenUp) return _publish(const []);
    // Fired later than one more delay past its time: the app slept (a
    // phone in the background, Doze), and the network may be back. One
    // attempt goes out whatever the budget says, and the attempt the
    // sleep cut short counts as no failure. The give-up, if it is due,
    // comes at its answer.
    if (_slept(e, due)) {
      e.inFlight = false;
      e.confirming = false;
      return _attempt(e, force: true);
    }
    if (e.confirming) return _watch(e);
    // No answer to an attempt by its deadline, which is the next delay: it
    // failed, and the next one goes out now, unless the player paused.
    if (e.inFlight) {
      return e.gone == _Gone.skipped
          ? _sourceFailed(e)
          : _fail(e, next: e.paused ? null : _attempt);
    }
    if (e.paused) return _publish(const []);
    return _attempt(e);
  }

  /// The player paused: the attempts stop until play() or retry(). Paused
  /// after the core answered, nothing would play past the point the entry
  /// stopped at: the answer ends the wait. An attempt in course keeps its
  /// deadline, so one the core never answers still fails.
  List<RecoveryEffect> pause() {
    _debt = null;
    final e = _e;
    if (e == null || e.paused) return const [];
    if (e.confirming) return reset();
    e.paused = true;
    return _publish(e.inFlight ? [] : _cancel(e));
  }

  /// The player plays: an attempt at once, with a new budget.
  List<RecoveryEffect> play() {
    final e = _e;
    if (e == null) return const [];
    e.paused = false;
    return _again(e);
  }

  /// `Player.retry()`: an attempt at once, with a new budget, paused or
  /// not.
  List<RecoveryEffect> retry() {
    final e = _e;
    if (e == null) return const [];
    return _again(e);
  }

  /// The app is back in the foreground: the network may be back with it. An
  /// attempt at once, on the same budget; none while the player is paused,
  /// given up, or while the server asked to wait.
  List<RecoveryEffect> wake() {
    final e = _e;
    if (e == null || e.paused || e.givenUp || e.inFlight || e.confirming) {
      return const [];
    }
    e.extended = false;
    final at = e.attemptAt;
    if (e.retryAfter > Duration.zero && at != null && _now().isBefore(at)) {
      return const [];
    }
    return _attempt(e, force: true);
  }

  /// The user seeks the entry to [to]: the seek is an attempt (it reads
  /// again from there), and the playback has to pass [to]. An entry that
  /// waits to open has no file to seek in: it opens at once from [to],
  /// paused or not; one that opens now opens there.
  List<RecoveryEffect> seek(Duration to) {
    _debt = null;
    final e = _e;
    if (e == null) return const [];
    e.farthest = to;
    e.stopped = false;
    e.extended = false;
    e.gone = null;
    if (e.mode == RecoveryMode.open) {
      e.resumeAt = to;
      e.playedTo = null;
      if (e.inFlight) return const [];
      // Opened, it has a file to seek in: the core makes the seek.
      if (e.confirming) {
        e.since = _now();
        return const [];
      }
      e.givenUp = false;
      e.since = _now();
      return _attempt(e, force: true);
    }
    e.resumeAt = to;
    e.playedTo = null;
    e.givenUp = false;
    e.since = _now();
    e.attempt++;
    e.before = e.attempt;
    e.confirming = false;
    e.inFlight = true;
    // Its deadline also while paused: a seek the core never answers fails.
    return _publish([..._cancel(e), ..._schedule(e, _delay(e.attempt))]);
  }

  /// The held entry cannot seek, so a seek cannot read it again: it opens
  /// again from its start ([TryOpen]) when that loses nothing
  /// ([canReopen]: a live stream, or one held in its first second), and
  /// the machine gives up otherwise.
  List<RecoveryEffect> unseekable({required bool canReopen}) {
    final e = _e;
    if (e == null || e.mode != RecoveryMode.held) return const [];
    if (!canReopen) {
      // To wait mends nothing; play() and retry() open it from its start.
      e.fromStart = true;
      return _giveUp(e);
    }
    e.mode = RecoveryMode.open;
    e.resumeAt = Duration.zero;
    e.reopened = true;
    e.playedTo = null;
    // The open ends with END_FILE: no deadline, as for any open.
    return _publish([..._cancel(e), TryOpen(e.entryId)]);
  }

  /// The attempt in course was not made: the player is loading other
  /// content, which ends the episode once mpv has it. It may never have it
  /// (the load fails first), so the attempt comes again after its delay. It
  /// counts as none.
  List<RecoveryEffect> postponed() {
    final e = _e;
    if (e == null || !e.inFlight) return const [];
    e.inFlight = false;
    e.attempt--;
    return _publish([..._cancel(e), if (!e.paused) ..._scheduleNext(e)]);
  }

  /// The player moved away from the entry, or the recovery was turned
  /// off: no episode.
  List<RecoveryEffect> reset() {
    final e = _e;
    _e = null;
    _debt = null;
    return _publish(e == null ? [] : _cancel(e));
  }

  // An error of entryId: a new episode, or for the one in course, the
  // failure of its attempt. A new episode of a [paused] player waits for
  // play() or retry().
  List<RecoveryEffect> _failure(
    int entryId,
    RecoveryMode mode,
    NetworkCause cause,
    Duration resumeAt,
    bool paused,
    Duration retryAfter,
  ) {
    final e = _e;
    if (e == null || e.entryId != entryId) {
      final next = _episode(entryId, mode, cause, resumeAt)
        ..retryAfter = retryAfter
        ..renews = cause == NetworkCause.blocked
        ..gone = null;
      final effects = _replace(next, paused);
      if (!paused) effects.addAll(_scheduleNext(next));
      return _publish(effects);
    }
    _waitsAtLeast(e, retryAfter);
    final refused = cause == NetworkCause.blocked && !e.renews;
    // An open that fails leaves the entry without the fresh URL it needs; a
    // source that was read has one.
    if (mode != RecoveryMode.open) {
      e.renews = false;
      e.gone = null;
    }
    if (cause == NetworkCause.blocked) e.renews = true;
    // The cache ran dry while the read was tried again: the core holds the
    // entry now. Not the other way: the core reports the read error with
    // the hold, or after it, and a read again from the end of the cache
    // would not wake a decoder that reached its end; a seek does.
    final moves =
        mode != e.mode &&
        !(e.mode == RecoveryMode.held && mode == RecoveryMode.read);
    // The reads that failed while the cache played are no refusals.
    _tell(e, cause, anew: moves && !e.reopened);
    if (moves) {
      if (mode != RecoveryMode.read) _stops(e);
      final place = _place(e, resumeAt);
      e.mode = mode;
      e.starved = false;
      if (mode != RecoveryMode.open || resumeAt > Duration.zero) {
        e.resumeAt = place;
      }
    }
    if (e.givenUp) return _publish(const []);
    // Held and refused now, it waits for nothing: the server is there.
    final reopens =
        refused &&
        e.mode == RecoveryMode.held &&
        retryAfter == Duration.zero &&
        !e.paused;
    if (e.inFlight || e.confirming) {
      return _fail(e, next: reopens ? _attempt : null);
    }
    // The cache played out, and the old address failed before that.
    if (reopens || _leavesAddress(e)) return _attempt(e);
    // Nothing was due, as for a source that was gone: it is now.
    if (e.attemptAt == null) {
      return _publish(e.paused ? const [] : _scheduleNext(e));
    }
    // Held now, the budget runs: it may end before the attempt that waits.
    return rebudget();
  }

  // The server asked for a wait of [retryAfter]: an attempt that waits for
  // less comes after it. The core tells the same one again with the hold that
  // follows a read error.
  void _waitsAtLeast(_Episode e, Duration retryAfter) {
    if (retryAfter == e.retryAfter) return;
    e.retryAfter = retryAfter;
    final until = _now().add(retryAfter);
    if (e.attemptAt?.isBefore(until) ?? false) e.attemptAt = until;
  }

  // An episode of entry [entryId], with the budget it still owes when it
  // stopped again no farther than before.
  _Episode _episode(
    int entryId,
    RecoveryMode mode,
    NetworkCause cause,
    Duration resumeAt,
  ) {
    final next = _Episode(entryId, mode, cause, _now(), resumeAt);
    final debt = _debt;
    _debt = null;
    if (debt != null &&
        debt.entryId == entryId &&
        resumeAt <= debt.farthest + _slack) {
      next
        ..stopped = true
        ..reopened = true
        ..since = debt.since
        ..cause = debt.cause
        ..attempt = debt.attempt
        ..before = debt.before
        ..farthest = debt.farthest
        ..gone = debt.gone
        ..asked = debt.asked;
      _tell(next, cause);
    }
    return next;
  }

  // The episode [next] in place of the one in course. [paused], its first
  // attempt comes at play() or retry().
  List<RecoveryEffect> _replace(_Episode next, bool paused) {
    final e = _e;
    if (next.mode != RecoveryMode.read) next.stopped = true;
    _e = next..paused = paused;
    return e == null ? [] : _cancel(e);
  }

  // The core answered the attempt: it reads again, or opened. Only the
  // answer of the way the entry waits counts: a seek clears the read error
  // also when the core still holds the entry. Playing, the playback past
  // the point the entry stopped at ends the wait; paused (a retry() or a
  // seek of a paused player), the answer does.
  List<RecoveryEffect> _answered(int entryId, RecoveryMode mode) {
    final e = _e;
    if (e == null || e.entryId != entryId || e.confirming || e.mode != mode) {
      return const [];
    }
    if (e.paused) return reset();
    if (e.mode == RecoveryMode.read && e.grew) return _goesOn(e);
    e.inFlight = false;
    e.confirming = true;
    final effects = _cancel(e);
    final token = e.token = ++_tokens;
    e.dueAt = _now().add(_delay(e.attempt));
    return _publish([...effects, ScheduleAttempt(_delay(e.attempt), token)]);
  }

  // Whether the timer due at [due] fired so late that the app slept.
  bool _slept(_Episode e, DateTime? due) =>
      due != null && !e.paused && _now().isAfter(due.add(_delay(e.attempt)));

  // The core answered, and the read goes on in the protocol, which tries
  // again on its own (FFmpeg's reconnect) for as long as its timeout says,
  // with none for some (smb2 with no network-timeout). A new attempt would
  // cut that short: the deadline only checks the budget, so a read that
  // never goes on still gives up.
  List<RecoveryEffect> _watch(_Episode e) {
    if (_spent(e)) return _giveUp(e);
    final token = e.token = ++_tokens;
    e.dueAt = _now().add(_delay(e.attempt));
    return _publish([ScheduleAttempt(_delay(e.attempt), token)]);
  }

  List<RecoveryEffect> _again(_Episode e) {
    e.givenUp = false;
    e.extended = false;
    e.since = _now();
    if (e.inFlight || e.confirming) return _publish(const []);
    return _attempt(e);
  }

  List<RecoveryEffect> _attempt(_Episode e, {bool force = false}) {
    final gone = e.gone;
    // Part of the attempt that opened this source.
    if (gone == _Gone.skip) return _skipSegment(e);
    if (!force && _spent(e)) return _giveUp(e);
    // What a source that is gone left in the cache plays out first.
    if (gone != null && e.mode == RecoveryMode.read) return _publish(const []);
    e.attempt++;
    e.inFlight = true;
    e.grew = false;
    // Waited: it counts for this attempt only.
    e.retryAfter = Duration.zero;
    if (e.fromStart && e.mode == RecoveryMode.held) {
      e.fromStart = false;
      e.mode = RecoveryMode.open;
      e.resumeAt = Duration.zero;
    }
    final effects = _cancel(e);
    final reopens = e.renews || e.move == _Move.due;
    if (e.mode == RecoveryMode.open || reopens) {
      e.reopened = e.reopened || e.mode != RecoveryMode.read;
      if (e.mode != RecoveryMode.read) e.playedTo = null;
    }
    switch (e.mode) {
      case RecoveryMode.read:
        effects.add(TryRead.effect);
        if (_asks(e, after: 2)) effects.add(AskAddress.effect);
      case RecoveryMode.held when reopens:
        // The server refuses to read on, or is elsewhere: the entry opens
        // again from its URL (a new redirect, the source resolver), at where
        // it stopped.
        e
          ..mode = RecoveryMode.open
          ..move = null;
        if (gone != null) e.gone = _Gone.reopened;
        effects.add(TryOpen(e.entryId, at: e.resumeAt));
      case RecoveryMode.held:
        effects.add(TryHeld.effect);
        if (_asks(e, after: 1)) effects.add(AskAddress.effect);
      case RecoveryMode.open:
        effects.add(
          TryOpen(
            e.entryId,
            at: e.resumeAt > Duration.zero ? e.resumeAt : null,
          ),
        );
    }
    // An attempt that fails may not show. The read error can come back
    // before its end is seen; the hold that a seek ends and that the same
    // read starts again is one notification, or none, as mpv reports a
    // property once per playloop iteration. Without an answer by the next
    // delay, it failed. A failed open always ends with END_FILE.
    if (e.mode != RecoveryMode.open) {
      effects.addAll(_schedule(e, _delay(e.attempt)));
    }
    return _publish(effects);
  }

  // Whether to ask where the entry is, with this attempt: only [after] some
  // failed for another reason than a refused URL, and then ever more rarely.
  bool _asks(_Episode e, {required int after}) {
    if (!hasResolver || e.cause == NetworkCause.blocked || e.attempt <= after) {
      return false;
    }
    final now = _now();
    final (:times, :at) = e.asked ?? (times: 0, at: now);
    if (times > 0) {
      final gap = askAgain[min(times, askAgain.length) - 1];
      if (now.isBefore(at.add(gap))) return false;
    }
    e.asked = (times: times + 1, at: now);
    return true;
  }

  // Leaves out the segment that two sources lack. It belongs to the attempt
  // that opened the second one, and the core answers it as a read again.
  List<RecoveryEffect> _skipSegment(_Episode e) {
    e.gone = _Gone.skipped;
    e.inFlight = true;
    return _publish([
      ..._cancel(e),
      SkipSegment.effect,
      ..._schedule(e, _skipDeadline),
    ]);
  }

  /// How long the core has to read on: longer than it asks again for the
  /// segment after the one left out (about 3 s). Refused too, the hold that
  /// follows may be no change to tell.
  static const _skipDeadline = Duration(seconds: 5);

  // The attempt in course failed: reported, then [next] at once when its
  // deadline passed (the deadline was the delay before it), else the next
  // attempt after the next delay.
  List<RecoveryEffect> _fail(
    _Episode e, {
    List<RecoveryEffect> Function(_Episode e)? next,
  }) {
    e.inFlight = false;
    e.confirming = false;
    if (e.move == _Move.told) e.move = _Move.due;
    if (_leavesAddress(e)) next = _attempt;
    final effects = <RecoveryEffect>[
      ..._cancel(e),
      ReportFailure(e.cause, e.attempt),
    ];
    if (_spent(e)) return [...effects, ..._giveUp(e)];
    // The server asked for a wait: it comes first.
    if (next != null && e.retryAfter == Duration.zero) {
      return [...effects, ...next(e)];
    }
    if (!e.paused) effects.addAll(_scheduleNext(e));
    return _publish(effects);
  }

  // Whether the entry goes to its new address now: held, with nothing left to
  // play, and the old one failed.
  bool _leavesAddress(_Episode e) =>
      e.move == _Move.due &&
      e.mode == RecoveryMode.held &&
      e.retryAfter == Duration.zero &&
      !e.paused;

  // When the budget of [e] ends, null for never. What the cache plays is
  // no wait: the give-up would pause it, and the hold comes where it ends.
  // Once the core answered no hold may come (a read that hangs, with no
  // timeout of its protocol): the budget then runs from the last position
  // played ([progress]).
  DateTime? _ends(_Episode e) {
    var budget = giveUpAfter;
    if (budget == null) return null;
    // The first fresh source of an entry that was refused is no waiting: the
    // server is there. It comes whatever the budget, with time to start.
    if (e.renews && !e.reopened && e.mode == RecoveryMode.held) return null;
    if (e.renews && e.confirming && e.refused == 1 && budget < _grace) {
      budget = _grace;
    }
    if (e.mode == RecoveryMode.read && !e.starved) {
      return e.confirming ? (e.movedAt ?? e.since).add(budget) : null;
    }
    return e.since.add(budget);
  }

  // Whether the budget of [e] is spent. Found so long after its end, the app
  // slept through it: the network can take seconds to come back after the
  // waking, so [_grace] of attempts is left, counted from now. Once
  // until the app is back in the foreground: an open that hangs as long, with
  // no sleep, would go on for ever.
  bool _spent(_Episode e) {
    final ends = _ends(e);
    if (ends == null) return false;
    final now = _now();
    if (now.isBefore(ends)) return false;
    if (e.extended || now.isBefore(ends.add(_grace))) return true;
    e
      ..extended = true
      ..since = now.subtract(giveUpAfter! - _grace);
    return false;
  }

  // The next attempt after its delay, or after the Retry-After of the last
  // failure when it is longer.
  List<RecoveryEffect> _scheduleNext(_Episode e) {
    final now = _now();
    final opens =
        e.cause == NetworkCause.blocked && e.mode != RecoveryMode.read;
    final rare = opens ? e.refused - refusals : -1;
    final delay = rare < 0
        ? _delay(e.refused)
        : refusedBackoff[min(rare, refusedBackoff.length - 1)];
    e.attemptAt = now.add(e.retryAfter > delay ? e.retryAfter : delay);
    return _arm(e, now);
  }

  // The timer of the attempt that waits. One due past the end of the budget
  // leaves no attempt to make: the give-up comes when the budget ends.
  List<RecoveryEffect> _arm(_Episode e, DateTime now) {
    final at = e.attemptAt!;
    final ends = _ends(e);
    final capped = ends != null && ends.isBefore(at);
    // A budget spent while the entry played again short of the farthest is
    // due now: in the past, the timer would read as one of an app that slept.
    final due = !capped
        ? at
        : ends.isBefore(now)
        ? now
        : ends;
    if (e.token != null && e.dueAt == due) return [];
    final cancel = _cancelTimer(e);
    final token = e.token = ++_tokens;
    e.dueAt = due;
    e.nextAt = capped ? null : at;
    final wait = due.difference(now);
    return [
      ...cancel,
      ScheduleAttempt(wait.isNegative ? Duration.zero : wait, token),
    ];
  }

  List<RecoveryEffect> _giveUp(_Episode e) {
    e.givenUp = true;
    // The player pauses on [GiveUp].
    e.paused = true;
    e.inFlight = false;
    e.confirming = false;
    return _publish([
      ..._cancel(e),
      ReportFailure(e.cause, e.attempt, givenUp: true),
      GiveUp.effect,
    ]);
  }

  List<RecoveryEffect> _schedule(_Episode e, Duration delay) {
    final token = e.token = ++_tokens;
    e.dueAt = _now().add(delay);
    return [ScheduleAttempt(delay, token)];
  }

  List<RecoveryEffect> _cancel(_Episode e) {
    e.attemptAt = null;
    return _cancelTimer(e);
  }

  List<RecoveryEffect> _cancelTimer(_Episode e) {
    if (e.token == null) return [];
    e.token = null;
    e.nextAt = e.dueAt = null;
    return [CancelAttempt.effect];
  }

  List<RecoveryEffect> _publish(List<RecoveryEffect> effects) {
    final wait = _current();
    if (wait == _published) return effects;
    _published = wait;
    return [...effects, PublishWait(wait)];
  }

  NetworkWait _current() {
    final e = _e;
    if (e == null) return NetworkWait.none;
    if (e.givenUp) {
      return NetworkWait(
        phase: NetworkWaitPhase.givenUp,
        attempt: e.attempt,
        cause: e.cause,
      );
    }
    return NetworkWait(
      phase: e.mode == RecoveryMode.read && !e.starved
          ? NetworkWaitPhase.reading
          : NetworkWaitPhase.waiting,
      attempt: e.attempt,
      nextRetryAt: e.nextAt,
      cause: e.cause,
    );
  }
}
