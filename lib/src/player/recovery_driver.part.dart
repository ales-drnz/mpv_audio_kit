// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
part of 'player.dart';

/// The recovery of an entry from a network error ([Player.setNetworkRecovery]).
///
/// The core does not move on from a network error (patch network_hold of
/// libmpv-scripts, `network-hold`): the reading of the entry waits where it
/// stopped, the decoder untouched, and the player waits for the cache once
/// it played out (`network-held`), or, when the entry failed to open, the
/// core goes idle and keeps the playlist where it is. This driver hands
/// those signals to [RecoveryMachine], which decides when to try again, and
/// carries out what it asks: a read again from the end of the cache (also
/// of a held entry, so the decoder goes on sample for sample), a seek to
/// where the entry is held when the core cannot read in place, a new open
/// of the entry, an error, the give-up, and the state.
///
/// An entry that failed to open is kept as after a stop that keeps the
/// playlist ([KeptStop]): the state shows it current, a next or previous
/// moves from it, and a play starts it again. Meanwhile the idle core does
/// not spend the play intent ([_Transport.onIdle]).
///
/// A command goes out only while the episode that asked for it lasts: a
/// stop, a load, a jump or [reset] ends it, and an attempt whose answer
/// comes after that does nothing.
final class _RecoveryDriver {
  _RecoveryDriver(this._player) {
    _lifecycle = _listenResume(_onResume);
  }

  final _PlayerBase _player;

  /// The app back in the foreground ([_onResume]); none without a Flutter
  /// binding.
  AppLifecycleListener? _lifecycle;
  final RecoveryMachine _machine = RecoveryMachine();

  bool _enabled = true;
  void Function()? _cancelTimer;

  /// The entry mpv started last (START_FILE): the signals of the core are
  /// about it.
  int? _current;

  /// The entry that failed to open and that the idle core keeps.
  int? _idleKept;

  /// The entry the driver opens again ([_tryOpen]): its START_FILE is the
  /// attempt, not a new start of the user.
  int? _opening;

  /// The last values of the core's flags, so a repeat does nothing.
  bool _held = false;
  bool _readError = false;
  bool _starved = false;

  /// Why the reading stopped (`demuxer-read-cause`: network, server,
  /// blocked, content, gone), null when the core does not tell (the network),
  /// and the Retry-After of the server (`demuxer-retry-after`). mpv sends
  /// them before the flags.
  String? _readCause;
  Duration _retryAfter = Duration.zero;

  /// Where the entry the driver opens again goes on once it opened: the
  /// point a server refused to read on from ([TryOpen.at]).
  Duration? _reopenAt;

  /// Whether the entry opens again to go on from a point and has not played:
  /// the state shows that point ([hides]), not what the core tells meanwhile.
  bool _resuming = false;

  /// What the core told of these meanwhile, null for unavailable, and
  /// nothing else since.
  final Map<String, Object?> _hidden = {};

  /// What the app may have set on the file that closes for an open of the
  /// driver's, which mpv forgets with it: the chapters, the audio files added
  /// and the track that plays. The A-B points stay in the state ([hides]).
  ({List<Chapter> chapters, List<String> files, int? track})? _fileSettings;

  /// The segments the current entry left out before the driver opened it
  /// again.
  int _skippedBefore = 0;

  /// The segments missing at the start of the entry that the open in course
  /// left out on its way to where it goes on: an open before it had them
  /// behind it. Null until known ([_countOpen]).
  int? _skippedOpening = 0;

  /// The last seek accepted while the entry that starts now opens, with no
  /// wait in course: an open that then fails goes on from there.
  Duration? _openingSeek;

  /// Whether the current entry started and has not opened yet.
  bool _loading = false;

  /// The ids of the playlist, in its order.
  List<int> _playlist = const [];

  /// Whether the driver left the last entry it could not open for the next
  /// one ([_skip]), and nothing played since: the next one refused waits.
  /// One entry its server refuses costs the playlist that entry only; a
  /// server down, or a captive portal, does not run through it.
  bool _skipped = false;

  /// The entry [_skip] asked the core to leave, until its START_FILE.
  int? _leaving;

  /// The last entry, which [_skip] lets end as its source is gone: with
  /// `network-hold` off until then ([_holdsAgain]) the core stops at the end
  /// of what it read, as at the end of any last entry, and a play, a seek or
  /// a jump goes on from there as ever.
  int? _ending;

  // A position before this one is of a loop, and not on the way to that end.
  Duration _endingFrom = Duration.zero;

  /// The entry [_skip] leaves while the core holds it, which waits for
  /// nothing more: its end is a failure
  /// ([takeFailed]), where the core only tells that it was stopped.
  int? _failed;

  /// The address the app gave for the entry that waits, for the open that
  /// follows ([_askAddress]).
  String? _address;

  /// Whether the app was asked for one and has not answered.
  bool _asking = false;

  /// Counts the questions: a newer one takes the place of the answer before.
  int _questions = 0;

  /// The most an output keeps to play, with room for a slow device.
  static const Duration _outputHas = Duration(seconds: 2);

  /// Counts the seeks of the user: an answer that comes after one is late.
  int _seeks = 0;

  /// [_seeks] when the core last held the entry.
  int _heldSeeks = 0;

  /// Whether the driver shows the entry buffering ([_publish]).
  bool _buffering = false;

  /// Whether the give-up paused a player that played: [retry] then plays.
  bool _pausedByGiveUp = false;

  /// Counts the episodes and their ends: a command that awaited checks it
  /// is still in the one that asked for it.
  int _epoch = 0;

  /// A source resolver was installed, or removed.
  set hasResolver(bool has) => _machine.hasResolver = has;

  /// Whether entry [entryId] opens again because its server refused the URL
  /// it had, or no longer has what it gives.
  bool renews(int? entryId) => _machine.renews(entryId);

  /// Whether an entry waits for the network.
  bool get active => _machine.entryId != null;

  /// Whether the core is idle on an entry that failed to open and waits.
  bool get holdsOpen => _idleKept != null;

  /// The entry that failed to open and waits, while the core is idle on it.
  int? get idleKept => _idleKept;

  /// Whether an attempt asked the core to open the entry again and its
  /// START_FILE has not come.
  bool get opening => _opening != null;

  /// The entry an attempt opens again now, from the command of the attempt
  /// to the end of its open.
  int? get attempting =>
      _opening ??
      (_loading && _idleKept == null && _machine.mode == RecoveryMode.open
          ? _machine.entryId
          : null);

  /// Whether entry [id], which waited, no longer does because the driver
  /// left it for the next one: that one starts, or did.
  bool left(int id) => _leaving == id || _current != id;

  /// Whether [Player.retry] plays: the entry was given up while it played,
  /// and the pause is the give-up's, not the user's.
  bool get resumesOnRetry =>
      _pausedByGiveUp && _machine.wait.phase == NetworkWaitPhase.givenUp;

  /// Applies [recovery]. Turned off, a wait in course ends: an entry that
  /// failed to open stays as after a kept stop, the intent spent.
  void configure(NetworkRecovery recovery) {
    _enabled = recovery.enabled;
    _machine.giveUpAfter = recovery.giveUpAfter;
    if (_enabled) {
      _run(_machine.rebudget());
      return;
    }
    final idle = holdsOpen;
    reset();
    if (idle) _player._transport.onIdle(true);
  }

  // ── The core ──────────────────────────────────────────────────────────

  /// mpv started entry [entryId]: an episode ends, but for the start of
  /// its own entry that the driver asked for. The user who starts the
  /// waiting entry again (a jump to it) starts it anew.
  void onStartFile(int entryId) {
    final own = _opening == entryId;
    _opening = null;
    _leaving = null;
    _holdsAgain();
    _failed = null;
    // The point an own open goes on from: the core keeps a seek sent while
    // the file opens for the start of its playback (patch
    // seek_while_loading), so no sample of its start plays first.
    final at = own ? _reopenAt : null;
    _reopenAt = null;
    _skippedOpening = at == null ? 0 : null;
    if (own) {
      _putBack();
    } else {
      _skippedBefore = 0;
      _fileSettings = null;
      _shows();
    }
    if (at != null) {
      unawaited(
        _player._calls.command([
          'seek',
          durationToSeconds(at).toStringAsFixed(6),
          'absolute',
        ]),
      );
    }
    _current = entryId;
    _idleKept = null;
    _held = false;
    _readError = false;
    _loading = true;
    _openingSeek = null;
    if (_machine.entryId != entryId || !own) {
      _run(_machine.reset());
    }
  }

  // Sets on the file that starts what the app had set on the one before it.
  // mpv has saved by now what it puts back when the file ends, and selects
  // the tracks only once it is open.
  void _putBack() {
    final playback = _player._state.playback;
    _putPoint('ab-loop-a', playback.abLoopA);
    _putPoint('ab-loop-b', playback.abLoopB);
    // With no file added, mpv selects the same track on its own.
    if (_fileSettings case (
      chapters: _,
      :final files,
      :final track,
    ) when files.isNotEmpty) {
      unawaited(_player._calls.setAudioFiles(files, track: track));
    }
  }

  void _putPoint(String name, Duration? at) {
    if (at == null) return;
    unawaited(
      _player._calls.propRc(name, durationToSeconds(at).toStringAsFixed(6)),
    );
  }

  /// The chapters of the file that opened are in the state: an entry that
  /// opened again gets back the ones it had.
  void onChapters() {
    final chapters = _fileSettings?.chapters;
    _fileSettings = null;
    if (chapters == null) return;
    if (listEquals(chapters, _player._state.file.chapters)) return;
    unawaited(_player._calls.setChapterList(chapters));
  }

  /// The current entry opened.
  void onFileLoaded() {
    _loading = false;
    _openingSeek = null;
    final id = _current;
    if (id == null) return;
    if (_machine.mode == RecoveryMode.open &&
        _machine.resumeAt > Duration.zero) {
      unawaited(_checkSeekable(id, _epoch));
    }
    _run(_machine.opened(id));
  }

  /// Whether the entry that opened again to go on from a point can seek
  /// there: a live stream or a server with no ranges plays from its start.
  Future<void> _checkSeekable(int id, int epoch) async {
    var seekable = await _player._readString('seekable') == 'yes';
    if (seekable) {
      seekable = await _player._readString('partially-seekable') != 'yes';
    }
    if (seekable || epoch != _epoch || _player._disposed) return;
    if (_current != id) return;
    _machine.startsOver(id);
    _shows();
  }

  /// Whether the state keeps what it shows of property [name], for which the
  /// core tells [raw] (null for unavailable): an entry that opens again has no
  /// position and no duration for a while, but the app sees where it goes on;
  /// its A-B points are off until it starts.
  bool hides(String name, Object? raw) {
    if (!_resuming || !_hides.contains(name)) return false;
    final none = raw == null || raw == 'no';
    none ? _hidden[name] = raw : _hidden.remove(name);
    return none || name == 'time-pos';
  }

  static const _hides = {
    'time-pos',
    'duration',
    'duration-estimated',
    'ab-loop-a',
    'ab-loop-b',
  };

  // The state shows what the core tells again.
  void _shows() {
    if (!_resuming) return;
    _resuming = false;
    final hidden = _hidden.entries.toList();
    _hidden.clear();
    final registry = _player._registry;
    final commit = _player._commitState;
    for (final MapEntry(key: name, value: raw) in hidden) {
      raw == null
          ? registry.dispatchUnavailable(name, _player._state, commit: commit)
          : registry.dispatch(name, raw, _player._state, commit: commit);
    }
  }

  /// The current entry plays from a position the core tells with it.
  void onRestart() {
    unawaited(_countOpen());
    _hidden.remove('time-pos');
    _shows();
  }

  // Reads what the open in course left out so far: once it plays or is held, or
  // before the driver leaves out a segment itself. The core counts on.
  Future<void> _countOpen() async {
    if (_skippedOpening != null) return;
    final skipped = await _player._readString('demuxer-skipped-segments');
    _skippedOpening ??= int.tryParse(skipped ?? '');
  }

  // The segments the open in course lost of the [skipped] ones it left out.
  // Until the core told which were missing at its start, none: it just opened.
  int _lost(int skipped) => max(0, skipped - (_skippedOpening ?? skipped));

  /// The segments left out of the current entry, with the [skipped] ones of
  /// its last open.
  int? skippedSegments(int? skipped) =>
      skipped == null ? null : _skippedBefore + _lost(skipped);

  /// `demuxer-read-cause`: why the reading of the current entry stopped,
  /// null when the core has none. An attempt can fail for another reason than
  /// the one before it (a server that is back, and refuses) with the flags as
  /// they were: the change of the cause tells it alone.
  void onReadCause(Object? cause) {
    if (cause == _readCause) return;
    _readCause = cause as String?;
    final id = _current;
    if (cause == null || id == null || !_enabled) return;
    if (_held) {
      _onHold(id);
    } else if (_readError) {
      _onReadStop(id);
    }
  }

  /// The cause of the read error the core tells; null for the content (data
  /// it could not parse), which no attempt mends: the core ends the entry as
  /// before.
  NetworkCause? get _readErrorCause => switch (_readCause) {
    'content' => null,
    'server' => NetworkCause.server,
    'blocked' || 'gone' => NetworkCause.blocked,
    _ => NetworkCause.network,
  };

  /// Whether the source of the entry no longer has what comes next: the core
  /// asked for a segment four times before it said so.
  bool get _sourceGone => _readCause == 'gone';

  /// `demuxer-retry-after`: the seconds the server asked to wait, null
  /// when the core has none.
  void onRetryAfter(Object? value) {
    final seconds = (value as num?)?.toDouble() ?? 0;
    _retryAfter = seconds > 0 ? secondsToDuration(seconds) : Duration.zero;
    // It can come after the flags it explains.
    final id = _current;
    if (id == null || !(_held || _readError) || _retryAfter == Duration.zero) {
      return;
    }
    _run(_machine.asksToWait(id, _retryAfter));
  }

  /// Entry [entryId] ended. Returns whether the recovery takes it: it
  /// failed to open on the network ([openCause] of patch open_error), so
  /// the core keeps it and the end is no error of the entry. An end that
  /// is not that ends the wait of the entry; the stop that the driver's
  /// own new open of it caused leaves the wait to the open. [retryAfter]
  /// is what the server that refused the open asked to wait, zero for
  /// nothing, [skipped] the segments this open of the entry left out, and
  /// [position] where the core closed it.
  bool onEndFile(
    int entryId, {
    required MpvEndFileReason reason,
    required int? openCause,
    int? openError,
    int? skipped,
    Duration? position,
    Duration retryAfter = Duration.zero,
  }) {
    if (_opening == entryId && position != null) _takePlace(entryId, position);
    // An open that failed played nothing, so it lost nothing.
    final lost = _loading ? 0 : _lost(skipped ?? 0);
    final waits = _onEndFile(entryId, reason, openCause, openError, retryAfter);
    if (waits || _opening == entryId) {
      _skippedBefore += max(0, lost - _machine.takeRetakes());
    } else if (_current == entryId) {
      _shows();
    }
    return waits;
  }

  bool _onEndFile(
    int entryId,
    MpvEndFileReason reason,
    int? openCause,
    int? openError,
    Duration retryAfter,
  ) {
    final waiting = _machine.entryId == entryId;
    final from = _current == entryId ? _openingSeek : null;
    if (_current == entryId) {
      _loading = false;
      _openingSeek = null;
    }
    final failed = reason == MpvEndFileReason.error;
    final cause = failed && _enabled ? _openCause(entryId, openCause) : null;
    if (cause != null) {
      _idleKept = entryId;
      _player._kept.keep(entryId);
      _run(
        _machine.openFailed(
          entryId,
          cause,
          canSkip: _canSkip(entryId),
          inTheWay: !const [_http401, _http403].contains(openError),
          paused: _paused,
          retryAfter: retryAfter,
          resumeAt: from ?? Duration.zero,
        ),
      );
      // Left for the next one, it failed as content does.
      return active;
    }
    if (waiting && (failed || _opening != entryId)) _run(_machine.reset());
    // Opened again the server had nothing of it, and nothing plays after it:
    // the next play() asks once more.
    if (waiting && failed && _enabled && _isLast(entryId)) {
      _player._kept.keep(entryId);
    }
    return false;
  }

  /// Whether entry [entryId], which failed to open, may be left for the one
  /// after it ([_skip]).
  bool _canSkip(int entryId) {
    final at = _playlist.indexOf(entryId);
    return !_skipped && at >= 0 && _after(at, _playlist.length) != null;
  }

  // Whether nothing plays after entry [entryId].
  bool _isLast(int entryId) {
    final at = _playlist.indexOf(entryId);
    return at >= 0 &&
        _player._state.playback.loop == Loop.off &&
        _after(at, _playlist.length) == null;
  }

  /// Whether an entry whose source is gone may fail: what it lacks will not
  /// come, so the last one ends too. Not right after another one that failed
  /// with nothing heard in between, as of a server that lost them all.
  bool get _mayFail => !_skipped;

  // The index after [at] of [length] entries, which played with a repeat on.
  int _repeats(int at, int length) =>
      _player._state.playback.loop == Loop.file ? at : (at + 1) % length;

  // The index after [at] of [length] entries, as the repeat has it.
  int? _after(int at, int length) {
    if (at + 1 < length) return at + 1;
    final rounds = _player._state.playback.loop == Loop.playlist;
    return rounds && length > 1 ? 0 : null;
  }

  /// Whether entry [entryId], which just ended, is the one [_skip] left
  /// while the core held it. One that was the last may have got another after
  /// it since: it ends as played ([eof]).
  bool takeFailed(int entryId, {required bool eof}) {
    if (eof && _ending == entryId) {
      _holdsAgain();
      return true;
    }
    if (_failed != entryId) return false;
    _failed = null;
    return true;
  }

  /// Whether the player is paused: the attempts wait for play().
  bool get _paused => !_player._state.playback.playWhenReady;

  /// Why entry [entryId] failed to open. The core tells the network for one
  /// whose URL the source resolver could not give; when it failed for
  /// another reason than the network, the entry is refused.
  NetworkCause? _openCause(int entryId, int? openCause) {
    final cause = _networkCause(openCause);
    return cause == NetworkCause.network && _player._resolver.refused(entryId)
        ? NetworkCause.server
        : cause;
  }

  // AVERROR_HTTP_UNAUTHORIZED and AVERROR_HTTP_FORBIDDEN of FFmpeg, the same
  // on every platform: the tag 0xF8 and the three digits, negated.
  static const _http401 = -0x313034F8;
  static const _http403 = -0x333034F8;

  static NetworkCause? _networkCause(int? openCause) => switch (openCause) {
    1 => NetworkCause.network,
    3 => NetworkCause.blocked,
    4 => NetworkCause.server,
    _ => null,
  };

  /// `network-held`: the core holds the current entry where its reading
  /// stopped, or it reads again.
  void onHeld(bool held) {
    if (held == _held) return;
    _held = held;
    final id = _current;
    if (id == null || !_enabled) return;
    if (held) unawaited(_countOpen());
    held ? _onHold(id) : _run(_machine.released(id));
  }

  void _onHold(int id) {
    if (_machine.opens(id) || _failed == id) return;
    // The cause can come just after: taken for the network, a source gone as
    // the ones before it would count as the first.
    if (_readCause == null && _machine.isGone(id)) return;
    final cause = _readErrorCause;
    if (cause == null) return;
    final at = _player._state.playback.position;
    _heldSeeks = _seeks;
    _run(
      _sourceGone
          ? _machine.gone(
              id,
              at: at,
              cachedTo: _player._state.network.buffer,
              paused: _paused,
              canSkip: _mayFail,
            )
          : _machine.held(
              id,
              at: at,
              paused: _paused,
              cause: cause,
              retryAfter: _retryAfter,
            ),
    );
  }

  /// `demuxer-read-error`: the reading of the current entry stopped on an
  /// error, while its cache still plays, or it reads again.
  void onReadError(bool error) {
    if (error == _readError) return;
    _readError = error;
    final id = _current;
    if (id == null || !_enabled) return;
    error ? _onReadStop(id) : _run(_machine.readResumed(id));
  }

  void _onReadStop(int id) {
    if (_machine.opens(id) || _failed == id) return;
    // The core reads the two one after the other, so the cause can come just
    // after the error: an entry that waits already waits for it too.
    if (_readCause == null && _machine.entryId == id) return;
    final cause = _readErrorCause;
    if (cause == null) return;
    final position = _player._state.playback.position;
    final cached = _player._state.network.buffer;
    final resumeAt = cached > position ? cached : position;
    _run(
      _sourceGone
          ? _machine.readGone(id, resumeAt: resumeAt, paused: _paused)
          : _machine.readError(
              id,
              resumeAt: resumeAt,
              paused: _paused,
              cause: cause,
              retryAfter: _retryAfter,
            ),
    );
    // No attempt follows that would find a hold not told.
    if (_sourceGone) unawaited(_checkHeld(_epoch));
    if (_starved) _run(_machine.starved(id, true));
  }

  /// `demuxer-cache-time`: the cache that grows again ends a read error.
  void onCached(Duration end) {
    final id = _current;
    if (id == null || _machine.entryId != id) return;
    _run(_machine.cached(id, end));
  }

  /// `paused-for-cache`: the cache of the entry ran out, or plays again.
  void onStarved(bool starved) {
    _starved = starved;
    final id = _current;
    if (id != null) _run(_machine.starved(id, starved));
  }

  /// `time-pos`: the playback past where the entry stopped ends the wait.
  void onPosition(Duration position) {
    if (position > Duration.zero) _skipped = false;
    // A loop inside the file left the end before the core stopped there. Not
    // told by a restart: that of the entry opened again can come late.
    if (position < _endingFrom) _holdsAgain();
    final id = _current;
    if (id == null || !_machine.follows(id)) return;
    final held = _machine.mode == RecoveryMode.held;
    _run(_machine.progress(id, position));
    if (held && !active) unawaited(_readPlaying(_epoch));
  }

  /// Reads whether the core plays after a hold. The driver wrote playing
  /// off, and a core that never went idle meanwhile (the cache pause off)
  /// reports no change to put it back.
  Future<void> _readPlaying(int epoch) async {
    if (_player._state.playback.playing) return;
    final idle = await _player._readString('core-idle');
    if (idle != 'no' || epoch != _epoch || _player._disposed) return;
    _player._updateLifecycle(playing: true);
  }

  /// Where a relative seek counts from: the position, or where the entry
  /// goes on once it opened, when it waits to open and has none.
  Duration get seekOrigin => _machine.mode == RecoveryMode.open
      ? _machine.resumeAt
      : _loading && !active
      ? _openingSeek ?? Duration.zero
      : _player._state.playback.position;

  /// Whether the entry at [index] of the core's playlist failed to open
  /// and waits.
  Future<bool> holdsOpenAt(int index) async {
    final id = _idleKept;
    if (id == null) return false;
    final node = await _player._readPlaylist();
    final entry = node?.elementAtOrNull(index);
    return entry is Map && entry['id'] == id && _idleKept == id;
  }

  /// Removes every entry but the one that failed to open and waits, which
  /// is no current entry of the core: its `playlist-clear` would remove it
  /// too. Returns whether there is one.
  Future<bool> clearOthers() async {
    final id = _idleKept;
    if (id == null) return false;
    final node = await _player._readPlaylist();
    if (node == null || _idleKept != id) return false;
    for (var i = node.length - 1; i >= 0; i--) {
      final entry = node[i];
      if (entry is Map && entry['id'] == id) continue;
      await _player._calls.command(['playlist-remove', '$i']);
    }
    return true;
  }

  /// The entry parked at its end: whatever it waited for is over.
  void onEndOfContent() {
    if (active) _run(_machine.reset());
    if (_ending == null) return;
    _holdsAgain();
    // The core tells of no failure there.
    const code = MpvError.mpvErrorLoadingFailed;
    _player._streams.errors.add(
      EndFileError(
        reason: MpvEndFileReason.error,
        code: code,
        message: _player._calls.errorString(code),
      ),
    );
  }

  // The last entry ended, or something else came first: the core holds on a
  // read error again.
  void _holdsAgain() {
    if (_ending == null) return;
    _ending = null;
    _endingFrom = Duration.zero;
    if (_enabled) unawaited(_player._calls.propRc('network-hold', 'yes'));
  }

  // ── The calls ─────────────────────────────────────────────────────────

  /// play() while an entry waits: an attempt at once with a new budget.
  void onPlay() {
    _pausedByGiveUp = false;
    _run(_machine.play());
  }

  /// pause(): the attempts stop. Given up, the pause becomes the user's.
  void onPause() {
    _pausedByGiveUp = false;
    _run(_machine.pause());
  }

  /// A seek of the user to [to]: the seek reads the entry again. Returns
  /// whether the core has no file to seek in for it, and the seek is the
  /// recovery's alone: an entry that waits to open opens from [to], and an
  /// open of the driver's that has not started goes on from [to].
  bool onSeek(Duration to) {
    _seeks++;
    _failed = null;
    _holdsAgain();
    if (_opening != null) {
      _reopenAt = to;
      _run(_machine.seek(to));
      _showsPlace();
      return true;
    }
    final idle = holdsOpen;
    _run(_machine.seek(to));
    return idle;
  }

  /// The core answered the seek to [to] that [onSeek] left to it. While the
  /// entry opens, it is lost if the open fails on the network: the entry
  /// then opens from there. Failed meanwhile, it opens from there now.
  void seekSent(Duration to) {
    if (holdsOpen) {
      _run(_machine.seek(to));
    } else if (_loading && !active) {
      _openingSeek = to;
    }
  }

  /// [Player.retry]: an attempt at once, paused or not.
  void retry() => _run(_machine.retry());

  /// The player moved away from the entry: no wait.
  void reset() {
    _skipped = false;
    _idleKept = null;
    _opening = null;
    _failed = null;
    _holdsAgain();
    _reopenAt = null;
    _fileSettings = null;
    _run(_machine.reset());
    _shows();
  }

  /// The content was replaced, or the playlist cleared: mpv took it. The
  /// wait ends, and with no entry left to play an idle core spends the
  /// play intent ([idle]).
  void leave({bool idle = false}) => idle ? _gone() : reset();

  /// `playlist`: the entry that waits is no longer in it (removed,
  /// replaced, the playlist cleared). The wait ends at once, also paused
  /// or given up, when no attempt would come to find it gone.
  void onPlaylist(Object? node) {
    if (node is! List) return;
    _playlist = [
      for (final e in node)
        if (e case {'id': final int id}) id,
    ];
    final id = _machine.entryId;
    if (id != null && !_playlist.contains(id)) _gone();
  }

  // The entry that waited is gone: the wait ends, and one that failed to
  // open ends as a kept stop.
  void _gone() {
    final idle = holdsOpen;
    reset();
    if (idle) {
      _player._kept.drop();
      _player._transport.onIdle(true);
    }
  }

  /// The player is disposed: the scheduled attempt goes.
  void dispose() {
    _cancelTimer?.call();
    _cancelTimer = null;
    _lifecycle?.dispose();
    _lifecycle = null;
  }

  /// The app is back in the foreground: the network may be back with it,
  /// and the timer of the next attempt may have slept with the app. An
  /// entry that waits is tried at once; one given up waits for [retry].
  void _onResume() {
    if (_machine.wait.phase != NetworkWaitPhase.waiting) return;
    _run(_machine.wake());
  }

  /// Listens for the app back in the foreground, when there is a Flutter
  /// binding to tell it (a player made before it, or in a plain Dart
  /// test, has none).
  static AppLifecycleListener? _listenResume(void Function() onResume) {
    final WidgetsBinding binding;
    try {
      binding = WidgetsBinding.instance;
    } catch (_) {
      return null;
    }
    return AppLifecycleListener(binding: binding, onResume: onResume);
  }

  // ── The effects ───────────────────────────────────────────────────────

  void _run(List<RecoveryEffect> effects) {
    // An entry that fails is no longer the machine's.
    final failed = effects.whereType<SkipEntry>().firstOrNull?.entryId;
    for (final effect in effects) {
      switch (effect) {
        case ScheduleAttempt(:final delay, :final token):
          _cancelTimer?.call();
          _cancelTimer = recoveryTimer(delay, () {
            _cancelTimer = null;
            if (!_player._disposed) _run(_machine.timer(token));
          });
        case CancelAttempt():
          _cancelTimer?.call();
          _cancelTimer = null;
        case AttemptEffect():
          unawaited(_try(effect, _epoch));
        case ReportFailure(:final cause, :final attempt, :final givenUp):
          _player._streams.errors.add(
            NetworkError(
              cause: cause,
              attempt: attempt,
              givenUp: givenUp,
              media: _player._entries.mediaOf(failed ?? _machine.entryId),
            ),
          );
        case SkipEntry(:final entryId):
          unawaited(_skip(entryId));
        case GiveUp():
          _pausedByGiveUp = false;
          _pausesGivenUp();
        case PublishWait(:final wait):
          _publish(wait);
      }
    }
  }

  /// A load ended. One that failed left the entry it was to replace.
  void onLoadEnd() => _pausesGivenUp();

  // Pauses the player that plays an entry given up. Not while a load runs: it
  // owns the intent, and its content the pause.
  void _pausesGivenUp() {
    if (_machine.wait.phase != NetworkWaitPhase.givenUp) return;
    if (_player._transport.loadsInFlight > 0) return;
    if (!_player._state.playback.playWhenReady) return;
    _pausedByGiveUp = true;
    _player._transport.claimIntent(false);
    unawaited(_player._calls.prop('pause', 'yes'));
  }

  /// Carries out [effect] for the episode [epoch].
  Future<void> _try(AttemptEffect effect, int epoch) => switch (effect) {
    TryRead() => _tryRead(epoch),
    TryHeld() => _tryHeld(epoch),
    AskAddress() => _askAddress(epoch),
    SkipSegment() => _skipSegment(epoch),
    TryOpen(:final entryId) => _tryOpen(entryId, epoch),
  };

  void _publish(NetworkWait wait) {
    if (wait.phase == NetworkWaitPhase.none) {
      _epoch++;
      _address = null;
    }
    _player._updateField(
      (s) => s.copyWith(wait: wait),
      _player._reactives.networkWait,
      wait,
    );
    // The entry waits: buffering, as while the cache refills. The core
    // writes it at its own events only (start, load, end, idle), none of
    // which comes when the wait ends or is given up, so the driver takes
    // back what it wrote.
    final waiting = wait.phase == NetworkWaitPhase.waiting;
    if (waiting == _buffering) return;
    _buffering = waiting;
    _player._updateLifecycle(
      playing: waiting ? false : null,
      buffering: waiting,
    );
  }

  // The state shows where the entry that opens again goes on.
  void _showsPlace() {
    if (_resuming) _player._showPosition(_machine.resumeAt);
  }

  // The entry that opens again goes on from where the machine says, or from
  // [playedTo] when the output played further, unless the user moved it since
  // it was held. The state shows that; at the start there is nothing to go on
  // from.
  void _takePlace(int entryId, Duration playedTo) {
    if (_machine.resumeAt == Duration.zero) {
      _reopenAt = null;
      return;
    }
    if (_heldSeeks == _seeks) _machine.closedAt(entryId, playedTo);
    final at = _machine.resumeAt;
    _reopenAt = at;
    _resuming = true;
    _showsPlace();
  }

  // Keeps what the app may have set on the file that closes. A file that
  // never opened has nothing, and leaves what the one before it had.
  void _keep() {
    final file = _player._state.file;
    if (file.tracks.isEmpty) return;
    _fileSettings = (
      chapters: file.chapters,
      files: [
        for (final track in file.tracks)
          // An Android descriptor is closed with its file: the number may
          // name another one by then.
          if ((track.type, track.externalFilename) case (
            'audio',
            final name?,
          ) when !isFdUri(name))
            name,
      ],
      track: [
        for (final track in file.tracks)
          if (track.type == 'audio' && track.selected) track.id,
      ].firstOrNull,
    );
  }

  /// Reads the held entry again from the end of its cache, with no seek:
  /// the decoder goes on where it stopped. When the core cannot (nothing
  /// was read yet), a seek to where the entry waits reads it again. One
  /// that cannot seek opens again from its start, if that loses nothing.
  Future<void> _tryHeld(int epoch) async {
    final position = _player._state.playback.position;
    // A seek of the user in between is an attempt of its own: this one
    // stops, or its seek would undo it.
    final attempt = _machine.wait.attempt;
    bool stale() =>
        epoch != _epoch ||
        _player._disposed ||
        _machine.wait.attempt != attempt ||
        _machine.mode != RecoveryMode.held;
    // force-seekable marks a stream that cannot seek as seekable within its
    // cache: the server still serves it from the start only.
    var seekable = await _player._readString('seekable') == 'yes';
    if (seekable) {
      seekable = await _player._readString('partially-seekable') != 'yes';
    }
    if (stale()) return;
    // A live HLS or DASH cannot seek, but its demuxer asks for the segment
    // that failed again: opened again, it would start over.
    var segments = false;
    if (!seekable) {
      final format = await _player._readString('file-format');
      if (stale()) return;
      segments = format == 'hls' || format == 'dash';
    }
    if (seekable || segments) {
      final retried = await _retryRead();
      if (retried || stale()) return;
    }
    if (!seekable) {
      // With no length known, mpv raises the duration to the end of what it
      // read. A file whose length it knows is held only when more than its
      // last second is missing.
      final live =
          _player._state.playback.duration <=
          _player._state.network.buffer + const Duration(seconds: 1);
      _run(
        _machine.unseekable(
          canReopen: live || position < const Duration(seconds: 1),
        ),
      );
      return;
    }
    // Nothing to resume from: a seek.
    await _player._calls.command([
      'seek',
      durationToSeconds(position).toStringAsFixed(6),
      'absolute',
    ]);
  }

  /// Asks the source resolver for the address of the held entry, beside the
  /// attempts, which go on.
  Future<void> _askAddress(int epoch) async {
    final id = _machine.entryId;
    if (_asking || id == null) return;
    _asking = true;
    final question = ++_questions;
    final seeks = _seeks;
    bool stale() =>
        epoch != _epoch ||
        seeks != _seeks ||
        question != _questions ||
        _player._disposed;
    final String? url;
    try {
      url = await _player._resolver.movedTo(id);
    } finally {
      _asking = false;
    }
    final proxy = _player._state.settings.httpProxy;
    bool gaveUp() => _machine.wait.phase == NetworkWaitPhase.givenUp;
    var tries = 0;
    while (url != null && !stale()) {
      // Once at least: past that, paused or given up, nothing would use the
      // answer.
      if (tries == 0 || !_paused && !gaveUp()) {
        tries++;
        if (await serverProbe(url, proxy: proxy)) {
          if (!stale() && _machine.moved(id)) _address = url;
          return;
        }
      }
      await Future<void>.delayed(RecoveryMachine.backoff.last);
    }
  }

  /// Leaves out the segment the entry cannot get. The core refuses it for a
  /// source without segments. The next one can be refused before the core
  /// tells that it reads on: the flags are then as they were, so they are read
  /// until one of the two is known.
  Future<void> _skipSegment(int epoch) async {
    bool stale() => epoch != _epoch || _player._disposed || !_machine.skips;
    await _countOpen();
    if (stale()) return;
    final id = _machine.entryId!;
    try {
      await _player._calls.prop('demuxer-read-skip', 'yes');
    } on MpvCommandException {
      final asks = await _asks();
      if (stale()) return;
      if (!asks) {
        _run(_machine.unskippable(canSkip: _mayFail));
        return;
      }
      _machine.skipsAlready();
    }
    await _skipRefused(id, stale);
  }

  // Tells the machine when the segment after the one left out is refused too.
  Future<void> _skipRefused(int id, bool Function() stale) async {
    while (!stale()) {
      // In this order: while the core asks, the cause is the one before.
      final asks = await _asks();
      final cause = await _player._readString('demuxer-read-cause');
      final end = await _player._readString('demuxer-cache-time');
      if (stale()) return;
      if (!asks && cause == 'gone') {
        _run(
          _machine.skipRefused(
            at: _player._state.playback.position,
            cachedTo: secondsToDuration(double.tryParse(end ?? '') ?? 0),
            canSkip: _mayFail,
          ),
        );
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// Tries the read again from the end of the cache, while it plays. The
  /// core refuses it when it cannot: the hold that follows reads it again,
  /// and the end of the entry ends the wait. Neither in time, the deadline
  /// of the attempt reports it failed.
  Future<void> _tryRead(int epoch) async {
    // Read on, an entry held already stays held, and its budget would never
    // run.
    await _checkHeld(epoch);
    if (epoch != _epoch || _player._disposed) return;
    if (_machine.mode == RecoveryMode.read) await _retryRead();
  }

  /// Reads whether the core holds the entry, which it may with no
  /// notification: held as the one before it, an entry that opened again and
  /// stopped at once reads as no change.
  Future<void> _checkHeld(int epoch) async {
    if (_held) return;
    final held = await _player._readString('network-held') == 'yes';
    if (held && epoch == _epoch && !_player._disposed) onHeld(true);
  }

  /// Asks the core to read on from the end of the cache. Returns whether it
  /// does, or still waits for the answer to the attempt before: it takes one
  /// at a time.
  Future<bool> _retryRead() async {
    try {
      await _player._calls.prop('demuxer-read-retry', 'yes');
      return true;
    } on MpvCommandException {
      return _asks();
    }
  }

  /// Whether the core still waits for the answer to an attempt.
  Future<bool> _asks() async =>
      await _player._readString('demuxer-read-retry') == 'yes';

  /// Leaves entry [entryId], which its server keeps refusing or no longer
  /// has, for the one after it. A core idle on it keeps the playlist, and
  /// [holdsOpen] the play intent, until that one starts; one that holds it
  /// ends it then.
  Future<void> _skip(int entryId) async {
    _skipped = true;
    final idle = _idleKept == entryId;
    if (!idle) _failed = entryId;
    final epoch = _epoch;
    bool stale() =>
        epoch != _epoch ||
        _player._disposed ||
        (idle ? _idleKept : _failed) != entryId;
    if (!idle) await _playsOut(stale);
    if (stale()) return;
    if (await _playAfter(entryId, stale) || stale()) return;
    if (idle) {
      _idleKept = null;
      _player._transport.onIdle(true);
      return;
    }
    // Still held, and none plays in its place: it waits.
    _failed = null;
    _held = false;
    onHeld(true);
  }

  /// Plays what comes after entry [entryId] as it does after one that ended:
  /// itself again with [Loop.file], and nothing after the last one, which
  /// ends where its reading did ([_ending]). Returns whether the core does.
  Future<bool> _playAfter(int entryId, bool Function() stale) async {
    final node = await _player._readPlaylist();
    final index = node?.indexWhere((e) => e is Map && e['id'] == entryId) ?? -1;
    if (stale() || index < 0) return false;
    final held = _failed == entryId;
    final next = held && _player._state.playback.loop != Loop.off
        ? _repeats(index, node!.length)
        : _after(index, node!.length);
    if (next == null) {
      if (!held) return false;
      _failed = null;
      _ending = entryId;
      _endingFrom =
          _player._state.playback.position - const Duration(milliseconds: 100);
      final rc = await _player._calls.propRc('network-hold', 'no');
      if (rc < 0) _ending = null;
      return rc >= 0;
    }
    _leaving = entryId;
    final rc = await _player._calls.command(['playlist-play-index', '$next']);
    if (rc < 0 && _leaving == entryId) _leaving = null;
    return rc >= 0;
  }

  /// Waits until the output played what the decoder had when the core held the
  /// entry: to leave it cuts that off. The position stands still then.
  Future<void> _playsOut(bool Function() stale) async {
    const step = Duration(milliseconds: 50);
    String? last;
    for (var waited = Duration.zero; waited < _outputHas; waited += step) {
      final at = await _player._readString('time-pos');
      if (stale() || at == null || at == last) return;
      last = at;
      await Future<void>.delayed(step);
    }
  }

  /// Opens entry [entryId] again, found by its id: the playlist may have
  /// moved since. Gone from it, the wait ends as a kept stop would.
  Future<void> _tryOpen(int entryId, int epoch) async {
    final node = await _player._readPlaylist();
    if (epoch != _epoch || _player._disposed) return;
    if (node == null || _player._transport.loadsInFlight != 0) {
      _run(_machine.postponed());
      return;
    }
    final index = node.indexWhere((e) => e is Map && e['id'] == entryId);
    if (index < 0) {
      _gone();
      return;
    }
    _opening = entryId;
    if ((_address, node[index]) case (
      final address?,
      {'filename': final String uri},
    )) {
      _address = null;
      _player._resolver.keep(entryId, uri, address);
    }
    // Now and not at the attempt: a seek of the user during the read of the
    // playlist moved it.
    _takePlace(entryId, _player._state.playback.position);
    _keep();
    final rc = await _player._calls.command(['playlist-play-index', '$index']);
    // Refused, no END_FILE comes to tell the attempt failed.
    if (rc >= 0 || epoch != _epoch || _player._disposed) return;
    _opening = null;
    _run(_machine.postponed());
  }
}
