// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

part of 'event_logic.dart';

// The observed properties on their way to the player ([_PropertyForwarder]):
// the event pump's cache of them ([_PropertyCache]), the dedup, the throttle of the clock
// values, the group of the audio parameters, and the re-read of the values
// mpv reported unavailable.

/// Throttle window for the playback-clock properties. mpv emits one update
/// per playloop iteration whose cadence is the audio output's buffer tick:
/// measured ~11 Hz on macOS coreaudio (mpv 0.41), but AO-dependent and not
/// guaranteed across platforms. ~33ms ≈ 30Hz is comfortably inside
/// human-perception territory for a progress bar update and keeps the
/// message bus uncluttered on outputs that tick faster. A value that falls
/// inside the window is held and sent when it closes, so the last one
/// before mpv goes quiet (a pause) is never lost.
const int _kClockThrottleMs = 33;

/// The properties the throttle applies to: every member is a pure function
/// of the playback clock, so all of them change on EVERY playloop tick and
/// would otherwise cross the isolate (and rebuild PlayerState) at the full
/// AO rate together.
const Set<String> _kClockThrottledProps = {
  'time-pos',
  'time-remaining',
  'playtime-remaining',
  'percent-pos',
  'audio-pts',
};

/// The properties behind the one `audioParams` cell. mpv reports them one
/// at a time, between other events, and the re-reads at FILE_LOADED and
/// AUDIO_RECONFIG add more, so forwarded one by one a track change emitted
/// up to six partial values. They are held together instead and cross as
/// one [MpvEventPropertyGroup]: as soon as all of them changed (a file
/// unloaded or loaded), before PLAYBACK_RESTART, or [_kGroupWindowMs] after
/// the first one, for a change that touches only some of them.
const Set<String> _kGroupedProps = {
  'audio-params',
  'audio-codec',
  'audio-codec-name',
};

/// The observed properties a typed setter of the player writes. The setter
/// puts its value in the state once mpv took the write, without waiting for
/// the echo. mpv keeps one value per observed property: when it takes the
/// value back before the pump read the echo (the A-B points at a change of
/// file), the change it sends equals the last one forwarded. So their
/// changes always go to the player, whose own cells drop the equal ones.
/// `setter_wire_test.dart` checks that no property a setter writes is
/// missing.
@visibleForTesting
const Set<String> kWrittenProps = {
  'ab-loop-a',
  'ab-loop-b',
  'ab-loop-count',
  'ao',
  'ao-mute',
  'ao-null-untimed',
  'ao-volume',
  'audio-buffer',
  'audio-channels',
  'audio-client-name',
  'audio-delay',
  'audio-device',
  'audio-exclusive',
  'audio-format',
  'audio-pitch-correction',
  'audio-samplerate',
  'audio-set-media-role',
  'audio-spdif',
  'audio-stream-silence',
  'cache',
  'cache-on-disk',
  'cache-pause',
  'cache-pause-initial',
  'cache-pause-wait',
  'cache-secs',
  'chapter',
  'chapter-list',
  'cookies',
  'cover-art-auto',
  'demuxer-max-back-bytes',
  'demuxer-max-bytes',
  'demuxer-readahead-secs',
  'gapless-audio',
  'hls-bitrate',
  'http-proxy',
  'loop-file',
  'loop-playlist',
  'mute',
  'network-timeout',
  'pitch',
  'prefetch-playlist',
  'replaygain',
  'replaygain-clip',
  'replaygain-fallback',
  'replaygain-preamp',
  'shuffle',
  'speed',
  'tls-verify',
  'volume',
  'volume-gain',
  'volume-gain-max',
  'volume-gain-min',
  'volume-max',
};

/// What mpv unloads with the file, at times just before it says that the
/// entry ended. The player would show the position 0 of an entry that plays:
/// the loss of them waits for the END_FILE.
const Set<String> _kUnloadedProps = {'time-pos', 'duration'};

/// What tells which file is loaded and what it is. The first file a player
/// loads comes with them, as the later ones do. Nothing else is read for it:
/// the cache, the clocks and the output tell their changes themselves, and
/// each read waits for the core, which can be busy with the output.
const Set<String> _kFileProps = {
  'duration',
  'duration-estimated',
  'metadata',
  'current-tracks/audio',
  'audio-params',
  'audio-codec',
  'audio-codec-name',
  'file-format',
  'file-size',
  'current-demuxer',
  'seekable',
  'partially-seekable',
  'source-live',
  'demuxer-via-network',
};

/// How long a held [_kGroupedProps] change waits for the rest of its group.
const int _kGroupWindowMs = 33;

/// Monotonic clock for the property throttle.
final Stopwatch _throttleClock = Stopwatch()..start();

/// The event pump's view of the observed properties: the observe
/// format of each, the last value forwarded (for dedup), the last forward
/// time of the throttled ones, and the properties mpv last reported
/// unavailable.
class _PropertyCache {
  final formats = <String, int>{};
  final lastValues = <String, dynamic>{};
  final lastTimestamps = <String, int>{};
  final unavailable = <String>{};

  /// The [_kFileProps] mpv has reported only as unavailable so far. They are
  /// read when a file is loaded and when it starts, and not at each seek:
  /// some of them never have a value.
  final neverHad = <String>{};

  /// The properties whose value the pump read while mpv had last reported them
  /// unavailable. Once the file is gone they are unavailable again, which is
  /// no change for mpv: it does not tell.
  final readBack = <String>{};

  /// The [_kUnloadedProps] mpv lost of the entry that plays, told after its
  /// END_FILE.
  final lost = <String>{};

  /// Whether the file mpv plays is past its PLAYBACK_RESTART, the last of
  /// the points that read the [unavailable] properties again, until the
  /// next START_FILE or END_FILE.
  bool restarted = false;

  /// The newest value of each throttled property held back inside its
  /// window, sent when the window closes.
  final trailing = <String, double>{};

  /// The held changes of [_kGroupedProps], the newest one per property.
  final group = <String, MpvIsolateEvent>{};

  /// When the first change in [group] was held.
  int groupSince = 0;

  /// The entry of the last START_FILE forwarded to the player:
  /// [_EndOfContent.send] reads count only for it, and its END_FILE carries
  /// what mpv last reported of it.
  _StartedEntry? started;

  /// The properties the pump read itself after the last change mpv sent
  /// for them: the next change of each is read again
  /// ([_PropertyForwarder.forwardFresh]).
  final readByPump = <String>{};

  /// The last value mpv sent for `pause`: it sends the next change only
  /// for a value that differs from it.
  int? sentPause;

  /// The last value mpv sent for `eof-reached`, likewise.
  int? sentEof;

  /// The last value mpv sent for `keep-open-parked`, likewise.
  int? sentParked;

  /// When the end of content is read again with no notification to start
  /// it ([_EndOfContent.send]), on [_throttleClock]; `null` when no read is
  /// due.
  int? endOfContentAgainAt;
}

/// The entry of a START_FILE, with the last `time-pos` and `duration` mpv
/// reported for it, in seconds. The unavailable notifications of its
/// unload leave them, so they still describe it when its END_FILE goes
/// out, after the unload.
class _StartedEntry {
  _StartedEntry(this.id);

  /// The `playlist_entry_id` the START_FILE named.
  final int id;

  double? position;
  double? duration;

  /// Keeps [value] of [name] when it is one of the two.
  void note(String name, double value) {
    switch (name) {
      case 'time-pos':
        position = value;
      case 'duration':
        duration = value;
    }
  }
}

/// The observed properties on their way to the player, with their cache:
/// the dedup, the throttle of the clock values, the group of the audio
/// parameters, and the re-read of the values mpv reported unavailable,
/// through [_reader]. The changes go out through [_send].
final class _PropertyForwarder {
  _PropertyForwarder(this._reader, this._send);

  final CoreReader _reader;
  final _Send _send;

  /// The pump's view of the observed properties.
  final _PropertyCache cache = _PropertyCache();

  /// How long the pump may wait for the next event: [cap], shortened to the
  /// end of the earliest throttle window while a value is held back, and to
  /// the read of the end of content that is due.
  double waitSeconds(double cap) {
    final again = cache.endOfContentAgainAt;
    if (cache.trailing.isEmpty && cache.group.isEmpty && again == null) {
      return cap;
    }
    final now = _throttleClock.elapsedMilliseconds;
    var remaining = _kClockThrottleMs;
    if (cache.group.isNotEmpty) {
      remaining = cache.groupSince + _kGroupWindowMs - now;
    }
    if (again != null && again - now < remaining) remaining = again - now;
    for (final name in cache.trailing.keys) {
      final last = cache.lastTimestamps[name] ?? -_kClockThrottleMs;
      final left = last + _kClockThrottleMs - now;
      if (left < remaining) remaining = left;
    }
    if (remaining <= 0) return 0;
    final seconds = remaining / 1000;
    return seconds < cap ? seconds : cap;
  }

  /// Sends the held-back values whose throttle window has closed, so the
  /// last clock value before mpv goes quiet (a pause) still arrives, and
  /// the held group once its window has closed.
  void flushTrailing() {
    if (cache.trailing.isEmpty && cache.group.isEmpty) return;
    final now = _throttleClock.elapsedMilliseconds;
    if (cache.group.isNotEmpty && now - cache.groupSince >= _kGroupWindowMs) {
      flushGroup();
    }
    for (final name in cache.trailing.keys.toList(growable: false)) {
      final last = cache.lastTimestamps[name] ?? -_kClockThrottleMs;
      if (now - last < _kClockThrottleMs) continue;
      final value = cache.trailing.remove(name)!;
      _forwardValue(name, mpv.MpvFormat.mpvFormatDouble, value);
    }
  }

  /// A property change of [name] in [format], whose [value] the transport
  /// decoded ([kPropertyUnavailable] when mpv sent no data,
  /// [kPropertyUnobserved] for a format the player does not observe).
  void dispatch(String name, int format, Object? value) {
    cache.readBack.remove(name);
    if (identical(value, kPropertyUnavailable)) {
      _forwardUnavailable(name);
      return;
    }
    // An unobserved format (OSD_STRING, top-level BYTE_ARRAY): drop it.
    if (identical(value, kPropertyUnobserved)) return;
    // Every value mpv reports, ahead of the throttle and the dedup.
    if (value is double) cache.started?.note(name, value);
    _forwardValue(name, format, value, always: kWrittenProps.contains(name));
  }

  /// Forwards [value] of property [name] to the main isolate unless it equals
  /// the last one forwarded and [always] is off, or it is a clock-driven
  /// property inside its throttle window.
  void _forwardValue(
    String name,
    int format,
    dynamic value, {
    bool always = false,
  }) {
    cache.unavailable.remove(name);
    cache.neverHad.remove(name);
    cache.lost.remove(name);
    final lastValues = cache.lastValues;

    if (format == mpv.MpvFormat.mpvFormatDouble &&
        _kClockThrottledProps.contains(name) &&
        _heldByThrottle(name, value as double)) {
      return;
    }

    if (always) {
      // mpv sent a change: whatever it equals, the player gets it.
    } else if (format == mpv.MpvFormat.mpvFormatNode) {
      // Dedup by structural equality against the previously decoded tree:
      // early-out on the first difference, no per-event string allocation.
      // High-churn nodes (`demuxer-cache-state` during streaming) differ on
      // nearly every emission, so the compare usually exits within a few
      // scalar checks.
      final prev = lastValues[name];
      if (prev != null && _deepNodeEquals(prev, value)) {
        return;
      }
    } else if (lastValues[name] == value) {
      return;
    }
    lastValues[name] = value;

    _sendProperty(name, switch (format) {
      mpv.MpvFormat.mpvFormatDouble => MpvEventPropertyDouble(
        name,
        value as double,
      ),
      mpv.MpvFormat.mpvFormatString => MpvEventPropertyString(
        name,
        value as String,
      ),
      mpv.MpvFormat.mpvFormatNode => MpvEventPropertyNode(name, value),
      _ => MpvEventPropertyInt(name, value as int),
    });
  }

  /// Whether [value] of a clock comes too soon after the last one sent. It
  /// is held, not dropped: mpv may send nothing more (a pause), so the
  /// newest value goes out when the window closes ([flushTrailing]).
  bool _heldByThrottle(String name, double value) {
    // Monotonic clock: a wall-clock jump (NTP sync, manual change) would
    // freeze or double-fire a DateTime-based throttle.
    final now = _throttleClock.elapsedMilliseconds;
    final last = cache.lastTimestamps[name] ?? -_kClockThrottleMs;
    if (now - last < _kClockThrottleMs) {
      cache.trailing[name] = value;
      return true;
    }
    cache.lastTimestamps[name] = now;
    cache.trailing.remove(name);
    return false;
  }

  /// The property became unavailable (`MPV_FORMAT_NONE`, `data == nullptr`):
  /// the file was unloaded, or the new one lacks the value. Forget the cached
  /// value and tell the main isolate once, if it had seen a value or a setter
  /// may have put one in the state ([kWrittenProps]). mpv does
  /// not always notify when such a property comes back (a change notified
  /// while it was still unavailable is not repeated), so it is also marked
  /// for [rereadUnavailable].
  void _forwardUnavailable(String name) {
    cache.lastTimestamps.remove(name);
    cache.trailing.remove(name);
    if (cache.restarted && _kUnloadedProps.contains(name)) {
      cache.lost.add(name);
      cache.unavailable.add(name);
      return;
    }
    if (cache.lastValues.containsKey(name)) {
      cache.lastValues.remove(name);
      cache.unavailable.add(name);
    } else {
      if (_kFileProps.contains(name) && !cache.unavailable.contains(name)) {
        cache.neverHad.add(name);
      }
      if (!kWrittenProps.contains(name)) return;
    }
    _sendProperty(name, MpvEventPropertyUnavailable(name));
  }

  /// Tells what mpv lost of the entry that has ended now.
  void forwardLost() {
    cache.lost
      ..forEach(_forwardUnavailable)
      ..clear();
  }

  /// Sends a property change, or holds it in the group when [name] is one of
  /// [_kGroupedProps].
  void _sendProperty(String name, MpvIsolateEvent event) {
    if (!_kGroupedProps.contains(name)) {
      _send(event);
      return;
    }
    if (cache.group.isEmpty) {
      cache.groupSince = _throttleClock.elapsedMilliseconds;
    }
    // Re-inserted, so the group keeps the order of the newest changes.
    cache.group
      ..remove(name)
      ..[name] = event;
    if (cache.group.length == _kGroupedProps.length) flushGroup();
  }

  /// Sends the held group changes as one [MpvEventPropertyGroup].
  void flushGroup() {
    if (cache.group.isEmpty) return;
    _send(MpvEventPropertyGroup(cache.group.values.toList(growable: false)));
    cache.group.clear();
  }

  /// Reads again every property mpv last reported unavailable, and forwards
  /// those that are back. Runs at the points where a
  /// new file's values settle (file loaded, audio reconfigured, playback
  /// restarted), since mpv may not send them itself.
  Future<void> rereadUnavailable() async {
    if (cache.unavailable.isEmpty) return;
    for (final name in cache.unavailable.toList(growable: false)) {
      await _reread(name);
    }
  }

  /// Reads the [_PropertyCache.neverHad] of a file that loads or starts.
  Future<void> readFirst() async {
    if (cache.restarted) return;
    for (final name in cache.neverHad.toList(growable: false)) {
      await _reread(name);
    }
  }

  /// Forwards where the cache ends now, ahead of the stop of the reading it is
  /// the place of. The last value told can be as old as the throttle window:
  /// two places where the reading stopped would pass for one. After a seek out
  /// of the cache it can be that of before, where nothing is read yet.
  Future<void> forwardCacheEnd() async {
    const name = 'demuxer-cache-time';
    if (!cache.formats.containsKey(name)) return;
    final end = await _reader.float(name);
    if (end == null) {
      _forwardUnavailable(name);
      return;
    }
    cache.trailing.remove(name);
    cache.lastTimestamps.remove(name);
    _forwardValue(name, mpv.MpvFormat.mpvFormatDouble, end);
  }

  /// The core is idle: what the pump read back of the last file is gone.
  Future<void> forgetReadBack() async {
    for (final name in cache.readBack.toList(growable: false)) {
      cache.readBack.remove(name);
      if (await _readAs(name, cache.formats[name]!) == null) {
        _forwardUnavailable(name);
      }
    }
  }

  /// Reads the tracks of the file that loaded. mpv reports them as an empty
  /// list between two files, not as unavailable, and the new ones only after
  /// the events of the load.
  Future<void> readTracks() => _reread('track-list');

  /// Reads [name] again when mpv reported it unavailable after the restart
  /// of the file it plays: mpv hands its queued events out before the
  /// property changes it sampled, so a change sampled while the files
  /// switched can come after every point that reads it again, and mpv does
  /// not report the value of the new file after it. Returns the read, or
  /// `null` when there is none to make.
  Future<void>? rereadLate(String name) {
    if (!cache.restarted || !cache.unavailable.contains(name)) return null;
    return _reread(name);
  }

  /// Reads [name] again and forwards it when it is back.
  Future<void> _reread(String name) async {
    final format = cache.formats[name];
    if (format == null) return;
    // One property that fails to read or decode must not cost the others,
    // or the event (FILE_LOADED, AUDIO_RECONFIG) the caller sends next.
    try {
      // One await on a future picked first, not one per arm of a switch
      // expression (see the WebAssembly note in _EndOfContent.send).
      final value = await _readAs(name, format);
      cache.readByPump.add(name);
      if (value != null) {
        cache.readBack.add(name);
        _forwardValue(name, format, value);
      }
    } catch (e) {
      _send(MpvEventInternalLog('warn', 're-reading $name failed: $e'));
    }
  }

  /// The read of [name] in its observe [format], `null` for a format
  /// the pump does not read.
  Future<Object?>? _readAs(String name, int format) => switch (format) {
    mpv.MpvFormat.mpvFormatDouble => _reader.float(name),
    mpv.MpvFormat.mpvFormatFlag => _reader.flag(name),
    mpv.MpvFormat.mpvFormatInt64 => _reader.int64(name),
    mpv.MpvFormat.mpvFormatString => _reader.string(name),
    mpv.MpvFormat.mpvFormatNode => _reader.node(name),
    _ => null,
  };

  /// Reads `time-pos` for the pump's own use: the payloads of FILE_LOADED
  /// and PLAYBACK_RESTART, and the park. The next change mpv sends for it is
  /// read again ([forwardFresh]), and goes out whatever it is: the state has
  /// the position of the payload by then, not the last one forwarded, and a
  /// pause where the one before the seek was would leave it there.
  Future<double?> readTimePos() {
    cache.readByPump.add('time-pos');
    // Equal to no value.
    if (cache.lastValues.containsKey('time-pos')) {
      cache.lastValues['time-pos'] = double.nan;
    }
    return _reader.float('time-pos');
  }

  /// Forwards the change of [name] that follows a read of it by the pump
  /// ([readTimePos], [rereadUnavailable]) with a fresh read in place of
  /// mpv's value. mpv hands its queued events out before the changes it
  /// sampled, so that sample can be older than the pump's read: the
  /// `audio-params` of the previous file after the ones of the file that
  /// plays, until mpv samples again. For `time-pos` nothing may correct it:
  /// mpv samples it at a tick, at most every 50 ms and none while the core
  /// is parked, and an entry that loads, plays out and parks between two
  /// ticks gives the position of its start after the park read. mpv keeps
  /// one sample per property, so only this change can be older than the
  /// read; the ones after it are mpv's own.
  Future<void> forwardFresh(String name) async {
    cache.readByPump.remove(name);
    final format = cache.formats[name] ?? mpv.MpvFormat.mpvFormatDouble;
    final value = await _readAs(name, format);
    dispatch(name, format, value ?? kPropertyUnavailable);
    if (value != null) cache.readBack.add(name);
  }

  /// Reads `core-idle` and forwards it even when it equals the last value
  /// forwarded. Runs at PLAYBACK_RESTART, where mpv sets it for the file that
  /// starts. The player clears `playing` at every END_FILE and at idle, and
  /// only a `core-idle` value sets it again. mpv samples the observed
  /// properties once per playloop iteration, and the pump reads them when it
  /// gets to them: a file that starts in the iteration the previous one
  /// ended (a prefetched gapless advance), or while the pump is still on the
  /// previous file's events, leaves no idle value in between. The next
  /// value then equals the last one forwarded, and `playing` stayed false
  /// for the whole file.
  Future<void> forwardCoreIdle() async {
    final idle = await _reader.flag('core-idle');
    if (idle == null) return;
    cache.lastValues.remove('core-idle');
    _forwardValue('core-idle', mpv.MpvFormat.mpvFormatFlag, idle);
  }
}

/// Structural equality over decoded `mpv_node` trees
/// (`Map<String, dynamic>`, `List`, scalars or [Uint8List]).
bool _deepNodeEquals(dynamic a, dynamic b) {
  if (identical(a, b)) return true;
  if (a is Map) return _nodeMapEquals(a, b);
  if (a is List<int> && a is TypedData) return _nodeBytesEquals(a, b);
  if (a is List) return _nodeListEquals(a, b);
  return a == b;
}

/// [_deepNodeEquals] of the map [a].
bool _nodeMapEquals(Map<dynamic, dynamic> a, dynamic b) {
  if (b is! Map || a.length != b.length) return false;
  for (final entry in a.entries) {
    if (!b.containsKey(entry.key) ||
        !_deepNodeEquals(entry.value, b[entry.key])) {
      return false;
    }
  }
  return true;
}

/// [_deepNodeEquals] of the bytes [a], a [TypedData].
bool _nodeBytesEquals(List<int> a, dynamic b) {
  if (b is! List<int> || b is! TypedData || a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// [_deepNodeEquals] of the list [a].
bool _nodeListEquals(List<dynamic> a, dynamic b) {
  if (b is! List || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!_deepNodeEquals(a[i], b[i])) return false;
  }
  return true;
}
