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

import 'package:meta/meta.dart';

import '../types/state/network_wait.dart';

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

/// Open the entry [entryId] again, which failed to open, or which the
/// server refused to read on (a signed URL that expired): then [at] is
/// where it stopped, and the player seeks there once it opened.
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

final class _Episode {
  _Episode(this.entryId, this.mode, this.cause, this.since, this.resumeAt)
    : cachedTo = resumeAt;

  final int entryId;
  RecoveryMode mode;
  NetworkCause cause;

  /// When the budget started: the error, or the last play() or retry().
  /// What the cache still plays is no wait: the budget starts where the
  /// playback stops.
  DateTime since;

  /// Playback past this position is the way out: the entry plays again.
  Duration resumeAt;

  /// The end of the cache before the core read again: past it, the read
  /// goes on ([RecoveryMachine.cached]).
  Duration cachedTo;

  /// The cache grew since the attempt in course went out.
  bool grew = false;

  int attempt = 0;

  /// The last position [RecoveryMachine.progress] saw.
  Duration? playedTo;
  bool paused = false;
  bool givenUp = false;

  /// An attempt went out and its answer has not come.
  bool inFlight = false;

  /// The core answered that it reads again: the machine waits for the
  /// playback to pass [resumeAt], and tries nothing meanwhile.
  bool confirming = false;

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

  _Episode? _e;
  int _tokens = 0;
  NetworkWait _published = NetworkWait.none;

  /// The recovery state the machine last published.
  NetworkWait get wait => _published;

  /// The entry an episode is about, `null` without one.
  int? get entryId => _e?.entryId;

  /// Where the playback of the entry goes on, zero without an episode.
  Duration get resumeAt => _e?.resumeAt ?? Duration.zero;

  /// How the entry of the episode waits, `null` without one.
  RecoveryMode? get mode => _e?.mode;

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
    if (end <= e.cachedTo) return const [];
    if (e.confirming) return reset();
    // Before an attempt it is a value told late, of what was read before
    // the error. During one it is the read that goes on, told ahead of the
    // answer.
    e.cachedTo = end;
    e.grew = e.inFlight;
    return const [];
  }

  /// The hold of entry [entryId] ended: a seek reads it again.
  List<RecoveryEffect> released(int entryId) =>
      _answered(entryId, RecoveryMode.held);

  /// Entry [entryId] failed to open for [cause], and the core kept the
  /// playlist where it is.
  List<RecoveryEffect> openFailed(
    int entryId,
    NetworkCause cause, {
    bool paused = false,
    Duration retryAfter = Duration.zero,
  }) => _failure(
    entryId,
    RecoveryMode.open,
    cause,
    Duration.zero,
    paused,
    retryAfter,
  );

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
    if (e == null || e.entryId != entryId) return const [];
    if (e.mode != RecoveryMode.read && !e.confirming) {
      return _drained(e, position);
    }
    final last = e.playedTo ?? position;
    e.playedTo = position;
    if (position > last) e.since = _now();
    if (position > e.resumeAt) return reset();
    const near = Duration(seconds: 2);
    final looped = last >= e.resumeAt - near && position < last - near;
    return looped ? reset() : const [];
  }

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
    if (!e.inFlight && position > e.resumeAt) e.resumeAt = position;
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
    if (e.inFlight) return _fail(e, next: e.paused ? null : _attempt);
    if (e.paused) return _publish(const []);
    return _attempt(e);
  }

  /// The player paused: the attempts stop until play() or retry(). Paused
  /// after the core answered, nothing would play past the point the entry
  /// stopped at: the answer ends the wait. An attempt in course keeps its
  /// deadline, so one the core never answers still fails.
  List<RecoveryEffect> pause() {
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

  /// The user seeks the entry to [to]: the seek is an attempt (it reads
  /// again from there), and the playback has to pass [to]. An entry that
  /// waits to open has no file to seek in: it opens at once from [to],
  /// paused or not; one that opens now opens there.
  List<RecoveryEffect> seek(Duration to) {
    final e = _e;
    if (e == null) return const [];
    if (e.mode == RecoveryMode.open) {
      e.resumeAt = to;
      e.playedTo = null;
      if (e.inFlight) return const [];
      e.givenUp = false;
      e.since = _now();
      return _attempt(e, force: true);
    }
    e.resumeAt = to;
    e.playedTo = null;
    e.givenUp = false;
    e.since = _now();
    e.attempt++;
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
    if (!canReopen) return _giveUp(e);
    e.mode = RecoveryMode.open;
    e.resumeAt = Duration.zero;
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
    return _publish([
      ..._cancel(e),
      if (!e.paused) ..._schedule(e, _delay(e.attempt)),
    ]);
  }

  /// The player moved away from the entry, or the recovery was turned
  /// off: no episode.
  List<RecoveryEffect> reset() {
    final e = _e;
    _e = null;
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
      return _begin(
        _Episode(entryId, mode, cause, _now(), resumeAt)
          ..retryAfter = retryAfter,
        paused,
      );
    }
    e.retryAfter = retryAfter;
    // The cache ran dry while the read was tried again: the core holds the
    // entry now. Not the other way: the core reports the read error with
    // the hold, or after it, and a read again from the end of the cache
    // would not wake a decoder that reached its end; a seek does.
    if (mode != e.mode &&
        !(e.mode == RecoveryMode.held && mode == RecoveryMode.read)) {
      if (e.mode == RecoveryMode.read) e.since = _now();
      e.mode = mode;
      e.resumeAt = resumeAt;
    }
    e.cause = cause;
    if (e.givenUp) return _publish(const []);
    if (e.inFlight || e.confirming) return _fail(e);
    // Held now, the budget runs: it may end before the attempt that waits.
    return rebudget();
  }

  // A new episode [next], in place of the one in course: its first attempt
  // after the first delay, or at play() or retry() when [paused].
  List<RecoveryEffect> _begin(_Episode next, bool paused) {
    final e = _e;
    final effects = e == null ? <RecoveryEffect>[] : _cancel(e);
    _e = next..paused = paused;
    if (!paused) effects.addAll(_scheduleNext(next));
    return _publish(effects);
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
    if (e.paused || (e.mode == RecoveryMode.read && e.grew)) return reset();
    e.inFlight = false;
    e.confirming = true;
    final effects = _cancel(e);
    final token = e.token = ++_tokens;
    e.dueAt = _now().add(_delay(e.attempt));
    return _publish([...effects, ScheduleAttempt(_delay(e.attempt), token)]);
  }

  // The core answered, and the read goes on in the protocol, which tries
  // again on its own (FFmpeg's reconnect) for as long as its timeout says,
  // with none for some (smb2 with no network-timeout). A new attempt would
  // cut that short: the deadline only checks the budget, so a read that
  // never goes on still gives up.
  bool _slept(_Episode e, DateTime? due) =>
      due != null && !e.paused && _now().isAfter(due.add(_delay(e.attempt)));

  List<RecoveryEffect> _watch(_Episode e) {
    if (_spent(e)) return _giveUp(e);
    final token = e.token = ++_tokens;
    e.dueAt = _now().add(_delay(e.attempt));
    return _publish([ScheduleAttempt(_delay(e.attempt), token)]);
  }

  List<RecoveryEffect> _again(_Episode e) {
    e.givenUp = false;
    e.since = _now();
    if (e.inFlight || e.confirming) return _publish(const []);
    return _attempt(e);
  }

  List<RecoveryEffect> _attempt(_Episode e, {bool force = false}) {
    if (!force && _spent(e)) return _giveUp(e);
    e.attempt++;
    e.inFlight = true;
    e.grew = false;
    final effects = _cancel(e);
    switch (e.mode) {
      case RecoveryMode.read:
        effects.add(TryRead.effect);
      case RecoveryMode.held when e.cause == NetworkCause.blocked:
        // The server refuses to read on: the entry opens again from its
        // URL (a new redirect, the source resolver), at where it stopped.
        e.mode = RecoveryMode.open;
        effects.add(TryOpen(e.entryId, at: e.resumeAt));
      case RecoveryMode.held:
        effects.add(TryHeld.effect);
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

  // The attempt in course failed: reported, then [next] at once when its
  // deadline passed (the deadline was the delay before it), else the next
  // attempt after the next delay.
  List<RecoveryEffect> _fail(
    _Episode e, {
    List<RecoveryEffect> Function(_Episode e)? next,
  }) {
    e.inFlight = false;
    e.confirming = false;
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

  // When the budget of [e] ends, null for never. What the cache plays is
  // no wait: the give-up would pause it, and the hold comes where it ends.
  // Once the core answered no hold may come (a read that hangs, with no
  // timeout of its protocol): the budget then runs from the last position
  // played ([progress]).
  DateTime? _ends(_Episode e) {
    final budget = giveUpAfter;
    if (budget == null || (e.mode == RecoveryMode.read && !e.confirming)) {
      return null;
    }
    return e.since.add(budget);
  }

  bool _spent(_Episode e) {
    final ends = _ends(e);
    return ends != null && !_now().isBefore(ends);
  }

  // The next attempt after its delay, or after the Retry-After of the last
  // failure when it is longer.
  List<RecoveryEffect> _scheduleNext(_Episode e) {
    final now = _now();
    final delay = _delay(e.attempt);
    e.attemptAt = now.add(e.retryAfter > delay ? e.retryAfter : delay);
    return _arm(e, now);
  }

  // The timer of the attempt that waits. One due past the end of the budget
  // leaves no attempt to make: the give-up comes when the budget ends.
  List<RecoveryEffect> _arm(_Episode e, DateTime now) {
    final at = e.attemptAt!;
    final ends = _ends(e);
    final capped = ends != null && ends.isBefore(at);
    final due = capped ? ends : at;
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
    e.nextAt = e.dueAt = _now().add(delay);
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
      phase: e.mode == RecoveryMode.read
          ? NetworkWaitPhase.reading
          : NetworkWaitPhase.waiting,
      attempt: e.attempt,
      nextRetryAt: e.nextAt,
      cause: e.cause,
    );
  }
}
