// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// The event logic the native and the web pumps share, without libmpv: a
// fake reader answers from a map, synchronously (as the native pump's
// blocking reads resolve) or later (as the web pump's replies come), and
// the events the logic sends are compared.

import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/src/internals/event_loop/core_events.dart';
import 'package:mpv_audio_kit/src/internals/event_loop/event_logic.dart';
import 'package:mpv_audio_kit/src/internals/event_loop/event_sequencer.dart';
import 'package:mpv_audio_kit/src/mpv_constants.dart';

/// Answers reads from [values]; with [later], each answer comes on a later
/// turn of the event loop instead of at once.
final class _Reader implements CoreReader {
  _Reader(this.values, {this.later = false});

  final Map<String, Object?> values;
  final bool later;
  final List<String> reads = [];

  Future<T?> _read<T>(String name) {
    reads.add(name);
    final value = values[name] as T?;
    if (!later) return Future.value(value);
    return Future<T?>.delayed(Duration.zero, () => value);
  }

  @override
  Future<String?> string(String name) => _read(name);
  @override
  Future<double?> float(String name) => _read(name);
  @override
  Future<int?> int64(String name) => _read(name);
  @override
  Future<int?> flag(String name) => _read(name);
  @override
  Future<Object?> node(String name) => _read(name);
}

/// The events a logic sends, as short lines.
String _describe(MpvIsolateEvent e) => switch (e) {
  MpvEventStartFile(:final entryId) => 'start $entryId',
  MpvEventFileLoaded(:final path, :final timePos, :final coverMime) =>
    'loaded $path $timePos ${coverMime ?? '-'}',
  MpvEventEndFile(:final entryId, :final reason, :final lastEntry) =>
    'end $entryId $reason last=$lastEntry',
  MpvEventEndOfContent(:final eof, :final parked, :final lastEntry) =>
    'eoc eof=$eof parked=$parked last=$lastEntry',
  MpvEventPlaybackRestart(:final timePos) => 'restart $timePos',
  MpvEventPropertyDouble(:final name, :final value) => '$name=$value',
  MpvEventPropertyInt(:final name, :final value) => '$name=$value',
  MpvEventPropertyString(:final name, :final value) => '$name=$value',
  MpvEventPropertyNode(:final name, :final value) => '$name=$value',
  MpvEventPropertyUnavailable(:final name) => '$name=none',
  MpvEventPropertyGroup(:final events) =>
    'group ${events.map(_describe).join(', ')}',
  MpvEventReply(:final userdata) => 'reply $userdata',
  _ => e.runtimeType.toString(),
};

/// The core's answers while entry 7 is the first of two and has played to
/// its end, parked by keep-open.
Map<String, Object?> _parkedFirstOfTwo() => {
  'path': '/a.flac',
  'playlist': [
    {'filename': '/a.flac', 'id': 7},
    {'filename': '/b.flac', 'id': 8},
  ],
  'time-pos': 1.0,
  'chapter': -1,
  'chapter-list': <Object?>[],
  'embedded-cover-art-data': Uint8List.fromList([1, 2, 3]),
  'embedded-cover-art-mime': 'image/png',
  'playlist-pos': 0,
  'playlist/0/id': 7,
  'eof-reached': 1,
  'pause': 1,
  'keep-open-parked': 1,
  'playlist/0/filename': '/a.flac',
  'playlist-count': 2,
  'playlist/1/id': 8,
  'duration': 1.0,
};

/// Sends the held audio params group, as the pump does once its window
/// has closed.
Future<void> _closeGroupWindow(EventLogic logic) async {
  await Future<void>.delayed(const Duration(milliseconds: 40));
  await logic.idle();
}

/// Lets the read of the end of content that is due run, as the pump does
/// once its wait is over.
Future<void> _readAgain(EventLogic logic) async {
  await Future<void>.delayed(const Duration(milliseconds: 60));
  await logic.idle();
}

/// A script of decoded events, each a dispatch or a property change.
typedef _Step = Future<void>? Function(EventLogic logic);

final List<_Step> _script = [
  (l) => l.property('duration', MpvFormat.mpvFormatDouble, 1.0),
  (l) => l.dispatch(MpvEventStartFile(7)),
  (l) => l.property('duration', MpvFormat.mpvFormatNone, kPropertyUnavailable),
  (l) => l.dispatch(MpvEventFileLoaded()),
  (l) => l.dispatch(MpvEventReply(41, 0)),
  (l) => l.dispatch(MpvEventPlaybackRestart()),
  (l) => l.property('eof-reached', MpvFormat.mpvFormatFlag, 1),
  (l) => l.property('pause', MpvFormat.mpvFormatFlag, 1),
  (l) =>
      l.dispatch(MpvEventEndFile(7, MpvEndFileReason.mpvEndFileReasonEof, 0)),
  (l) => l.dispatch(MpvEventStartFile(8)),
];

/// Runs [_script] the way the native pump does: each dispatch's reads
/// resolve before the next event is taken.
Future<List<String>> _runNative(Map<String, Object?> values) async {
  final out = <String>[];
  final logic = EventLogic(_Reader(values), (e) => out.add(_describe(e)))
    ..observe('duration', MpvFormat.mpvFormatDouble);
  for (final step in _script) {
    final reads = step(logic);
    if (reads != null) await reads;
  }
  return out;
}

/// Runs [_script] the way the web pump does: through the sequencer, with
/// reads answered later, and the rest of the script arriving while they are
/// in flight.
Future<List<String>> _runWeb(Map<String, Object?> values) async {
  final out = <String>[];
  final logic = EventLogic(
    _Reader(values, later: true),
    (e) => out.add(_describe(e)),
  )..observe('duration', MpvFormat.mpvFormatDouble);
  final queue = Queue<_Step>();
  final sequencer = EventSequencer(
    take: () {
      if (queue.isEmpty) return (false, null, false);
      return (true, queue.removeFirst()(logic), false);
    },
    idle: logic.idle,
    waitSeconds: () => null,
    onError: (e, _) => out.add('error $e'),
  );
  for (final step in _script) {
    queue.add(step);
    sequencer.pump();
  }
  while (queue.isNotEmpty || sequencer.stepping) {
    await Future<void>.delayed(Duration.zero);
    sequencer.pump();
  }
  return out;
}

void main() {
  test(
    'FILE_LOADED reads its payload, re-reads, then the end of content',
    () async {
      final values = _parkedFirstOfTwo();
      final reader = _Reader(values);
      final out = <String>[];
      final logic = EventLogic(reader, (e) => out.add(_describe(e)))
        ..observe('duration', MpvFormat.mpvFormatDouble);
      await logic.property('duration', MpvFormat.mpvFormatDouble, 1.0);
      await logic.dispatch(MpvEventStartFile(7));
      await logic.property(
        'duration',
        MpvFormat.mpvFormatNone,
        kPropertyUnavailable,
      );
      reader.reads.clear();
      await logic.dispatch(MpvEventFileLoaded());
      expect(out, [
        'duration=1.0',
        'start 7',
        'duration=none',
        'duration=1.0',
        'loaded /a.flac 1.0 image/png',
        'eoc eof=true parked=true last=false',
      ]);
      expect(reader.reads, [
        'embedded-cover-art-data',
        'embedded-cover-art-mime',
        'path',
        'playlist',
        'time-pos',
        'chapter',
        'chapter-list',
        'duration',
        'playlist-pos',
        'playlist/0/id',
        'eof-reached',
        'pause',
        'keep-open-parked',
        'playlist/0/filename',
        'time-pos',
        'demuxer-read-error',
        'demuxer-skipped-segments',
        'playlist-count',
        'playlist-pos',
        'playlist/0/id',
      ]);
    },
  );

  test('the park reads how the entry ended, and END_FILE carries its '
      'fields through', () async {
    final values = _parkedFirstOfTwo()
      ..['demuxer-read-error'] = 1
      ..['demuxer-skipped-segments'] = 2;
    final out = <MpvIsolateEvent>[];
    final logic = EventLogic(_Reader(values), out.add);
    await logic.dispatch(MpvEventStartFile(7));
    await logic.property('pause', MpvFormat.mpvFormatFlag, 1);
    final parked = out.whereType<MpvEventEndOfContent>().single;
    expect(parked.readError, isTrue);
    expect(parked.skippedSegments, 2);
    await logic.dispatch(
      MpvEventEndFile(
        7,
        MpvEndFileReason.mpvEndFileReasonEof,
        0,
        readError: true,
        skippedSegments: 3,
      ),
    );
    await logic.dispatch(
      MpvEventEndFile(8, MpvEndFileReason.mpvEndFileReasonStop, 0),
    );
    final ends = out.whereType<MpvEventEndFile>().toList();
    expect(
      [for (final e in ends) (e.readError, e.skippedSegments)],
      [(true, 3), (null, null)],
    );
  });

  test('END_FILE carries why the file failed to open through', () async {
    final out = <MpvIsolateEvent>[];
    final logic = EventLogic(_Reader(_parkedFirstOfTwo()), out.add);
    await logic.dispatch(MpvEventStartFile(7));
    await logic.dispatch(
      MpvEventEndFile(
        7,
        MpvEndFileReason.mpvEndFileReasonError,
        -13,
        readError: false,
        skippedSegments: 0,
        openCause: 1,
        openError: -111,
        openRetryAfter: 9,
      ),
    );
    await logic.dispatch(
      MpvEventEndFile(8, MpvEndFileReason.mpvEndFileReasonStop, 0),
    );
    final ends = out.whereType<MpvEventEndFile>().toList();
    expect(
      [for (final e in ends) (e.openCause, e.openError, e.openRetryAfter)],
      [(1, -111, 9), (null, null, null)],
    );
  });

  test('a park on a libmpv without the properties reads nulls', () async {
    final out = <MpvIsolateEvent>[];
    final logic = EventLogic(_Reader(_parkedFirstOfTwo()), out.add);
    await logic.dispatch(MpvEventStartFile(7));
    await logic.property('pause', MpvFormat.mpvFormatFlag, 1);
    final parked = out.whereType<MpvEventEndOfContent>().single;
    expect(parked.readError, isNull);
    expect(parked.skippedSegments, isNull);
  });

  // play() at a seek that lands on the end at once: the read finds pause
  // 0, keep-open puts it back to the 1 mpv last sent, and mpv sends no
  // change. The pump reads again once the wait is over.
  test('a read at the end, unpaused after mpv sent pause 1, is done again '
      'shortly', () async {
    final values = _parkedFirstOfTwo()..['playlist-count'] = 1;
    final out = <String>[];
    final logic = EventLogic(_Reader(values), (e) => out.add(_describe(e)));
    await logic.dispatch(MpvEventStartFile(7));
    await logic.property('pause', MpvFormat.mpvFormatFlag, 1);
    // The unpause leaves the park.
    values['pause'] = 0;
    values['keep-open-parked'] = 0;
    await logic.dispatch(MpvEventPlaybackRestart());
    expect(out.last, 'eoc eof=true parked=false last=true');
    expect(logic.holdsValues, isTrue);
    expect(logic.waitSeconds(1), lessThanOrEqualTo(0.05));
    expect(logic.idle(), isNull, reason: 'not due yet');
    values['pause'] = 1;
    values['keep-open-parked'] = 1;
    await _readAgain(logic);
    expect(out.last, 'eoc eof=true parked=true last=true');
    expect(logic.holdsValues, isFalse);
    expect(logic.waitSeconds(1), 1);
  });

  // A seek at the park whose read fails again at once: eof-reached, pause
  // and keep-open-parked go to 0 and back to 1 between two samples of mpv,
  // which sends no change. The read of the restart found the core playing;
  // only a read after it sees the new park (Windows, read_error_test "a
  // seek at the park past the cut with the cache", CI 46257495310).
  test('a restart that leaves the park, read before the next park, is read '
      'again until mpv sends eof-reached', () async {
    final values = _parkedFirstOfTwo()..['playlist-count'] = 1;
    final out = <String>[];
    final logic = EventLogic(_Reader(values), (e) => out.add(_describe(e)));
    await logic.dispatch(MpvEventStartFile(7));
    await logic.property('eof-reached', MpvFormat.mpvFormatFlag, 1);
    await logic.property('pause', MpvFormat.mpvFormatFlag, 1);
    expect(out.last, 'eoc eof=true parked=true last=true');
    // The seek: playing at its target when the restart is read.
    values['eof-reached'] = 0;
    values['pause'] = 0;
    values['keep-open-parked'] = 0;
    await logic.dispatch(MpvEventPlaybackRestart());
    expect(out.last, 'eoc eof=false parked=false last=true');
    // Parked again, with no notification.
    values['eof-reached'] = 1;
    values['pause'] = 1;
    values['keep-open-parked'] = 1;
    expect(logic.waitSeconds(1), lessThanOrEqualTo(0.05));
    await _readAgain(logic);
    expect(out.last, 'eoc eof=true parked=true last=true');
    expect(logic.waitSeconds(1), 1, reason: 'parked: no read is due');
  });

  // play() at a park its seek lands on again: the read takes eof-reached and
  // pause while the core is still parked, and keep-open-parked after the
  // unpause. The core parks again before mpv samples any of the three, so
  // it sends no change (macOS and Flutter floor, read_error_test "a seek at
  // the park past the cut without the cache", CI 51186635710).
  test('a read that finds the pause of a park but not the park is done '
      'again shortly', () async {
    final values = _parkedFirstOfTwo()..['playlist-count'] = 1;
    final out = <String>[];
    final logic = EventLogic(_Reader(values), (e) => out.add(_describe(e)));
    await logic.dispatch(MpvEventStartFile(7));
    await logic.property('eof-reached', MpvFormat.mpvFormatFlag, 1);
    await logic.property('pause', MpvFormat.mpvFormatFlag, 1);
    await logic.property('keep-open-parked', MpvFormat.mpvFormatFlag, 1);
    expect(logic.waitSeconds(1), 1, reason: 'parked: no read is due');
    values['keep-open-parked'] = 0;
    await logic.dispatch(MpvEventPlaybackRestart());
    expect(out.last, 'eoc eof=true parked=false last=true');
    values['keep-open-parked'] = 1;
    expect(logic.waitSeconds(1), lessThanOrEqualTo(0.05));
    await _readAgain(logic);
    expect(out.last, 'eoc eof=true parked=true last=true');
    expect(logic.waitSeconds(1), 1, reason: 'parked again: no read is due');
  });

  // The same with a seek of the paused core: mpv sampled eof-reached 0 at
  // the restart, the end comes back with core-idle and pause as they were,
  // and only the park itself tells it.
  test('a read away from the end is done again until mpv sends that the '
      'park was left', () async {
    final values = _parkedFirstOfTwo()..['playlist-count'] = 1;
    final out = <String>[];
    final logic = EventLogic(_Reader(values), (e) => out.add(_describe(e)));
    await logic.dispatch(MpvEventStartFile(7));
    await logic.property('eof-reached', MpvFormat.mpvFormatFlag, 1);
    await logic.property('pause', MpvFormat.mpvFormatFlag, 1);
    await logic.property('keep-open-parked', MpvFormat.mpvFormatFlag, 1);
    values['eof-reached'] = 0;
    values['keep-open-parked'] = 0;
    await logic.dispatch(MpvEventPlaybackRestart());
    await logic.property('eof-reached', MpvFormat.mpvFormatFlag, 0);
    expect(out.last, 'eoc eof=false parked=false last=true');
    expect(logic.waitSeconds(1), lessThanOrEqualTo(0.05));
    await logic.property('keep-open-parked', MpvFormat.mpvFormatFlag, 0);
    expect(logic.waitSeconds(1), 1, reason: 'mpv sends the next park');
  });

  test('a restart that leaves the park stops reading again once mpv sends '
      'eof-reached 0', () async {
    final values = _parkedFirstOfTwo()..['playlist-count'] = 1;
    final out = <String>[];
    final logic = EventLogic(_Reader(values), (e) => out.add(_describe(e)));
    await logic.dispatch(MpvEventStartFile(7));
    await logic.property('eof-reached', MpvFormat.mpvFormatFlag, 1);
    values['eof-reached'] = 0;
    values['pause'] = 0;
    values['keep-open-parked'] = 0;
    await logic.dispatch(MpvEventPlaybackRestart());
    await logic.property('eof-reached', MpvFormat.mpvFormatFlag, 0);
    expect(logic.waitSeconds(1), 1, reason: 'no read is due');
  });

  // A pause of the client in the gapless tail: eof-reached and pause are
  // yes with the output still holding the tail, and keep-open has not
  // parked (libmpv-r22, keep-open-parked). No end of content.
  test('a pause in the tail at eof is no park', () async {
    final values = _parkedFirstOfTwo()..['keep-open-parked'] = 0;
    final out = <String>[];
    final logic = EventLogic(_Reader(values), (e) => out.add(_describe(e)));
    await logic.dispatch(MpvEventStartFile(7));
    await logic.property('pause', MpvFormat.mpvFormatFlag, 1);
    expect(out.last, 'eoc eof=true parked=false last=false');
  });

  test('a read at the end, unpaused as mpv sent, is not done again', () async {
    final values = _parkedFirstOfTwo()
      ..['pause'] = 0
      ..['keep-open-parked'] = 0;
    final out = <String>[];
    final logic = EventLogic(_Reader(values), (e) => out.add(_describe(e)));
    await logic.dispatch(MpvEventStartFile(7));
    await logic.property('pause', MpvFormat.mpvFormatFlag, 0);
    await logic.dispatch(MpvEventPlaybackRestart());
    expect(out.last, 'eoc eof=true parked=false last=false');
    expect(logic.holdsValues, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(logic.idle(), isNull);
  });

  test('the end of content of an entry not started yet is not sent', () async {
    final values = _parkedFirstOfTwo()..['playlist/0/id'] = 9;
    final out = <String>[];
    final logic = EventLogic(_Reader(values), (e) => out.add(_describe(e)));
    await logic.dispatch(MpvEventStartFile(7));
    await logic.property('eof-reached', MpvFormat.mpvFormatFlag, 1);
    expect(out, ['start 7', 'eof-reached=1']);
  });

  test(
    'pause takes an end-of-content read but never reaches the player',
    () async {
      final reader = _Reader(_parkedFirstOfTwo());
      final out = <String>[];
      final logic = EventLogic(reader, (e) => out.add(_describe(e)));
      await logic.dispatch(MpvEventStartFile(7));
      await logic.property('pause', MpvFormat.mpvFormatFlag, 1);
      expect(out, ['start 7', 'eoc eof=true parked=true last=false']);
    },
  );

  test('END_FILE reads the last entry for EOF only', () async {
    final reader = _Reader(_parkedFirstOfTwo());
    final out = <String>[];
    final logic = EventLogic(reader, (e) => out.add(_describe(e)));
    expect(
      logic.dispatch(
        MpvEventEndFile(8, MpvEndFileReason.mpvEndFileReasonStop, 0),
      ),
      isNull,
    );
    await logic.dispatch(
      MpvEventEndFile(8, MpvEndFileReason.mpvEndFileReasonEof, 0),
    );
    expect(out, ['end 8 2 last=false', 'end 8 0 last=true']);
    expect(reader.reads, ['playlist-count', 'playlist/1/id']);
  });

  test('END_FILE keeps the read error and the skipped segments', () async {
    final out = <MpvEventEndFile>[];
    final logic = EventLogic(_Reader(_parkedFirstOfTwo()), (e) {
      if (e is MpvEventEndFile) out.add(e);
    });
    await logic.dispatch(
      MpvEventEndFile(
        7,
        MpvEndFileReason.mpvEndFileReasonEof,
        0,
        readError: true,
        skippedSegments: 2,
      ),
    );
    // A stop takes no reads: sent at once.
    expect(
      logic.dispatch(
        MpvEventEndFile(
          8,
          MpvEndFileReason.mpvEndFileReasonStop,
          0,
          readError: false,
          skippedSegments: 0,
        ),
      ),
      isNull,
    );
    // A libmpv without the read_error patch: neither is known.
    expect(
      logic.dispatch(
        MpvEventEndFile(8, MpvEndFileReason.mpvEndFileReasonStop, 0),
      ),
      isNull,
    );
    expect(
      [for (final e in out) (e.entryId, e.readError, e.skippedSegments)],
      [(7, true, 2), (8, false, 0), (8, null, null)],
    );
  });

  // kit-core-2: mpv sends property changes only once its event queue is
  // empty, so an entry that loads and ends within one burst of events gets
  // none. Its END_FILE carries what the libmpv-r21 event carries, else
  // what mpv notified of the entry.
  group('the duration and position of the entry that ended', () {
    // An END_FILE without a position of its own ends where the park read
    // the entry, not at the last time-pos mpv notified before it.
    test(
      'an END_FILE without a position ends where the park read it',
      () async {
        final ends = <MpvEventEndFile>[];
        final logic = EventLogic(_Reader(_parkedFirstOfTwo()), (e) {
          if (e is MpvEventEndFile) ends.add(e);
        })..observe('duration', MpvFormat.mpvFormatDouble);
        await logic.dispatch(MpvEventStartFile(7));
        await logic.property('time-pos', MpvFormat.mpvFormatDouble, 0.4);
        await logic.property('eof-reached', MpvFormat.mpvFormatFlag, 1);
        await logic.dispatch(
          MpvEventEndFile(7, MpvEndFileReason.mpvEndFileReasonEof, 0),
        );
        expect(ends.single.position, 1.0);
      },
    );

    /// The core's answers while entry 8, the second of three, plays.
    Map<String, Object?> playingSecond() => {
      'path': '/b.flac',
      'time-pos': 0.0,
      'duration': 180.0,
      'playlist-pos': 1,
      'playlist-playing-pos': 1,
      'playlist/1/id': 8,
      'eof-reached': 0,
      'playlist-count': 3,
      'playlist/2/id': 9,
    };

    Future<List<MpvEventEndFile>> run(
      Map<String, Object?> values,
      Future<void> Function(EventLogic logic) steps,
    ) async {
      final ends = <MpvEventEndFile>[];
      final logic = EventLogic(_Reader(values), (e) {
        if (e is MpvEventEndFile) ends.add(e);
      })..observe('duration', MpvFormat.mpvFormatDouble);
      await steps(logic);
      return ends;
    }

    // Without the fields of libmpv-r21, END_FILE carries only what mpv
    // notified of the entry, as in 0.6.1: here nothing, and no read of the
    // pump stands in for it.
    test('an END_FILE without the fields and no notification carries '
        'neither', () async {
      final values = playingSecond();
      final reader = _Reader(values);
      final ends = <MpvEventEndFile>[];
      final logic = EventLogic(reader, (e) {
        if (e is MpvEventEndFile) ends.add(e);
      })..observe('duration', MpvFormat.mpvFormatDouble);
      await logic.dispatch(MpvEventStartFile(8));
      await logic.dispatch(MpvEventFileLoaded());
      await logic.dispatch(
        MpvEventEndFile(8, MpvEndFileReason.mpvEndFileReasonEof, 0),
      );
      expect(reader.reads, isNot(contains('duration')));
      expect(reader.reads, isNot(contains('playlist-playing-pos')));
      expect(ends.single.duration, isNull);
      expect(ends.single.position, isNull);
    });

    // The package needs libmpv-r21, whose END_FILE carries both: the pump
    // makes no read of its own for them.
    test('the pump reads neither the duration nor the playing entry for '
        'END_FILE', () async {
      final values = playingSecond();
      final reader = _Reader(values);
      final ends = <MpvEventEndFile>[];
      final logic = EventLogic(reader, (e) {
        if (e is MpvEventEndFile) ends.add(e);
      })..observe('duration', MpvFormat.mpvFormatDouble);
      await logic.dispatch(MpvEventStartFile(8));
      await logic.dispatch(MpvEventFileLoaded());
      await logic.dispatch(MpvEventPlaybackRestart());
      final atLoad = [...reader.reads];
      await logic.dispatch(
        MpvEventEndFile(
          8,
          MpvEndFileReason.mpvEndFileReasonEof,
          0,
          position: 0.05,
          duration: 0.05,
          readError: false,
          skippedSegments: 0,
        ),
      );
      expect(atLoad, isNot(contains('duration')));
      expect(atLoad, isNot(contains('playlist-playing-pos')));
      expect((ends.single.duration, ends.single.position), (0.05, 0.05));
    });

    test('the fields of a libmpv-r21 END_FILE win, and one mpv did not '
        'know keeps what it reported', () async {
      final ends = await run(playingSecond(), (logic) async {
        await logic.dispatch(MpvEventStartFile(8));
        await logic.property('duration', MpvFormat.mpvFormatDouble, 5.0);
        await logic.property('time-pos', MpvFormat.mpvFormatDouble, 1.0);
        await logic.dispatch(
          MpvEventEndFile(
            8,
            MpvEndFileReason.mpvEndFileReasonStop,
            0,
            position: 3.9,
            duration: 4.0,
            readError: false,
            skippedSegments: 0,
          ),
        );
        await logic.dispatch(MpvEventStartFile(9));
        await logic.property('duration', MpvFormat.mpvFormatDouble, 6.0);
        await logic.property('time-pos', MpvFormat.mpvFormatDouble, 2.0);
        await logic.dispatch(
          MpvEventEndFile(
            9,
            MpvEndFileReason.mpvEndFileReasonStop,
            0,
            readError: false,
            skippedSegments: 0,
          ),
        );
      });
      expect(
        [for (final e in ends) (e.duration, e.position)],
        [(4.0, 3.9), (6.0, 2.0)],
      );
    });
  });

  test(
    'PLAYBACK_RESTART drops a held time-pos and sends the landing',
    () async {
      final out = <String>[];
      final logic = EventLogic(
        _Reader(_parkedFirstOfTwo()..['time-pos'] = 0.5),
        (e) => out.add(_describe(e)),
      );
      await logic.property('time-pos', MpvFormat.mpvFormatDouble, 0.1);
      // Inside the throttle window: held, not sent.
      await logic.property('time-pos', MpvFormat.mpvFormatDouble, 0.2);
      expect(logic.holdsValues, isTrue);
      await logic.dispatch(MpvEventPlaybackRestart());
      await logic.idle();
      expect(out, ['time-pos=0.1', 'restart 0.5']);
    },
  );

  test(
    'PLAYBACK_RESTART forwards core-idle past the dedup, before itself',
    () async {
      final out = <String>[];
      final reader = _Reader(_parkedFirstOfTwo()..['core-idle'] = 0);
      final logic = EventLogic(reader, (e) => out.add(_describe(e)));
      await logic.property('core-idle', MpvFormat.mpvFormatFlag, 0);
      await logic.dispatch(MpvEventPlaybackRestart());
      expect(out, ['core-idle=0', 'core-idle=0', 'restart 1.0']);
      expect(reader.reads.take(2), ['core-idle', 'time-pos']);
    },
  );

  // mpv samples `time-pos` for its observers at a tick, and no tick comes
  // while the core is parked: a change sampled before the park read can
  // still be on its way after it.
  for (final later in [false, true]) {
    test('the time-pos change after a read of it is read again '
        '(answered ${later ? 'later' : 'at once'})', () async {
      final events = <MpvIsolateEvent>[];
      final reader = _Reader(_parkedFirstOfTwo(), later: later);
      final logic = EventLogic(reader, events.add);
      await logic.dispatch(MpvEventStartFile(7));
      await logic.property('pause', MpvFormat.mpvFormatFlag, 1);
      reader.reads.clear();
      await logic.property('time-pos', MpvFormat.mpvFormatDouble, 0.0);
      await logic.dispatch(
        MpvEventEndFile(7, MpvEndFileReason.mpvEndFileReasonStop, 0),
      );
      expect(events.map(_describe), [
        'start 7',
        'eoc eof=true parked=true last=false',
        'time-pos=1.0',
        'end 7 2 last=false',
      ]);
      expect((events.last as MpvEventEndFile).position, 1.0);
      expect(reader.reads, ['time-pos']);
      // Once: the change after it goes on as mpv sent it.
      await Future<void>.delayed(const Duration(milliseconds: 40));
      await logic.property('time-pos', MpvFormat.mpvFormatDouble, 0.9);
      expect(reader.reads, ['time-pos']);
      expect(_describe(events.last), 'time-pos=0.9');
    });
  }

  // The restart gives the state the position after a seek, and the change
  // that follows may hold the last one sent before it: a pause at the same
  // point of the track as the pause before.
  test('the position reached again after a seek goes out', () async {
    final out = <String>[];
    final values = <String, Object?>{'time-pos': 0.0};
    final logic = EventLogic(_Reader(values), (e) => out.add(_describe(e)))
      ..observe('time-pos', MpvFormat.mpvFormatDouble);
    await logic.property('time-pos', MpvFormat.mpvFormatDouble, 0.2);
    // Held, and dropped by the restart.
    await logic.property('time-pos', MpvFormat.mpvFormatDouble, 0.0);
    await logic.dispatch(MpvEventPlaybackRestart());
    await Future<void>.delayed(const Duration(milliseconds: 40));
    values['time-pos'] = 0.2;
    await logic.property('time-pos', MpvFormat.mpvFormatDouble, 0.2);
    expect(out, ['time-pos=0.2', 'restart 0.0', 'time-pos=0.2']);
  });

  test('the audio params group crosses once', () async {
    final out = <String>[];
    final logic = EventLogic(_Reader({}), (e) => out.add(_describe(e)));
    await logic.property('audio-params', MpvFormat.mpvFormatNode, {
      'channels': 2,
    });
    await logic.property('audio-codec', MpvFormat.mpvFormatString, 'flac');
    expect(out, isEmpty);
    await logic.property('audio-codec-name', MpvFormat.mpvFormatString, 'flac');
    expect(out, [
      'group audio-params={channels: 2}, audio-codec=flac, '
          'audio-codec-name=flac',
    ]);
  });

  test('a property mpv reports unavailable after the restart of its file is '
      'read again at once', () async {
    // The order of a paused open in CI: mpv hands its queued events out
    // before the property changes it sampled, so the change it sampled
    // between the two files came after PLAYBACK_RESTART, the last point
    // that read it again. mpv does not report the value of the new file
    // after that, and the state kept no audio params.
    final params = {'samplerate': 44100, 'channel-count': 2};
    final reader = _Reader({'audio-params': params, 'time-pos': 0.0});
    final out = <String>[];
    final logic = EventLogic(reader, (e) => out.add(_describe(e)))
      ..observe('audio-params', MpvFormat.mpvFormatNode);
    await logic.property('audio-params', MpvFormat.mpvFormatNode, {
      'samplerate': 48000,
    });
    await _closeGroupWindow(logic);
    await logic.dispatch(MpvEventStartFile(2));
    await logic.dispatch(MpvEventPlaybackRestart());
    out.clear();
    await logic.property(
      'audio-params',
      MpvFormat.mpvFormatNone,
      kPropertyUnavailable,
    );
    await _closeGroupWindow(logic);
    expect(out, ['group audio-params=$params']);
  });

  test('a change mpv sampled before the pump read the property again is read '
      'again', () async {
    // The order of a gapless advance: mpv hands its queued events out before
    // the property changes it sampled, so the params of the first file came
    // after the ones of the second, read again at its FILE_LOADED, and
    // stayed until mpv sampled once more, 400 ms later.
    final params = {'samplerate': 22050};
    final reader = _Reader({'audio-params': params, 'time-pos': 0.0});
    final out = <String>[];
    final logic = EventLogic(reader, (e) => out.add(_describe(e)))
      ..observe('audio-params', MpvFormat.mpvFormatNode);
    await logic.property('audio-params', MpvFormat.mpvFormatNode, {
      'samplerate': 48000,
    });
    await _closeGroupWindow(logic);
    await logic.dispatch(MpvEventStartFile(2));
    await logic.property(
      'audio-params',
      MpvFormat.mpvFormatNone,
      kPropertyUnavailable,
    );
    await logic.audioReconfig();
    await _closeGroupWindow(logic);
    out.clear();
    reader.reads.clear();
    await logic.property('audio-params', MpvFormat.mpvFormatNode, {
      'samplerate': 48000,
    });
    await _closeGroupWindow(logic);
    expect(out, isEmpty);
    expect(reader.reads, ['audio-params']);
    // Once: the change after it goes on as mpv sent it.
    await logic.property('audio-params', MpvFormat.mpvFormatNode, {
      'samplerate': 96000,
    });
    await _closeGroupWindow(logic);
    expect(out, ['group audio-params={samplerate: 96000}']);
    expect(reader.reads, ['audio-params']);
  });

  test('the first file a player loads comes with its values and its tracks, '
      'as the later ones do', () async {
    final core = <String, Object?>{};
    final out = <String>[];
    final logic = EventLogic(_Reader(core), (e) => out.add(_describe(e)))
      ..observe('duration', MpvFormat.mpvFormatDouble)
      ..observe('track-list', MpvFormat.mpvFormatNode);
    // What mpv tells of each property it starts to observe.
    await logic.property(
      'duration',
      MpvFormat.mpvFormatNone,
      kPropertyUnavailable,
    );
    await logic.property('track-list', MpvFormat.mpvFormatNode, <Object?>[]);
    for (final (id, duration) in [(1, 5.0), (2, 7.0)]) {
      out.clear();
      await logic.dispatch(MpvEventStartFile(id));
      core.addAll({
        'path': '/$id.flac',
        'duration': duration,
        'track-list': [
          {'id': id},
        ],
      });
      // mpv reports the changes only after the events of the load.
      await logic.dispatch(MpvEventFileLoaded());
      expect(out.takeWhile((e) => !e.startsWith('loaded')), [
        'start $id',
        'duration=$duration',
        'track-list=[{id: $id}]',
      ]);
      core.clear();
      await logic.property(
        'duration',
        MpvFormat.mpvFormatNone,
        kPropertyUnavailable,
      );
      await logic.property('track-list', MpvFormat.mpvFormatNode, <Object?>[]);
    }
  });

  test(
    'the first file reads what it is, and nothing mpv tells by itself',
    () async {
      final reader = _Reader(<String, Object?>{'duration': 5.0});
      final logic = EventLogic(reader, (_) {});
      for (final name in ['duration', 'demuxer-cache-time', 'ao-volume']) {
        logic.observe(name, MpvFormat.mpvFormatDouble);
        await logic.property(
          name,
          MpvFormat.mpvFormatNone,
          kPropertyUnavailable,
        );
      }
      // The output can be set up with no file there yet.
      await logic.audioReconfig();
      expect(reader.reads, isEmpty);
      await logic.dispatch(MpvEventStartFile(1));
      await logic.dispatch(MpvEventFileLoaded());
      await logic.dispatch(MpvEventPlaybackRestart());
      expect(reader.reads, contains('duration'));
      expect(reader.reads, isNot(contains('demuxer-cache-time')));
      expect(reader.reads, isNot(contains('ao-volume')));
    },
  );

  for (final (stop, format, value) in [
    ('network-held', MpvFormat.mpvFormatFlag, 1),
    ('demuxer-read-error', MpvFormat.mpvFormatFlag, 1),
    ('demuxer-read-cause', MpvFormat.mpvFormatString, 'gone'),
  ]) {
    test('$stop comes after where the cache ends now, not as of the last '
        'window', () async {
      final core = <String, Object?>{};
      final out = <String>[];
      final logic = EventLogic(_Reader(core), (e) => out.add(_describe(e)))
        ..observe('demuxer-cache-time', MpvFormat.mpvFormatDouble)
        ..observe(stop, format);
      Future<void> told(double at) async => logic.property(
        'demuxer-cache-time',
        MpvFormat.mpvFormatDouble,
        core['demuxer-cache-time'] = at,
      );
      await told(5);
      await told(6);
      core['demuxer-cache-time'] = 7.0;
      out.clear();
      await logic.property(stop, format, value);
      expect(out, [contains('7.0'), contains(stop)]);
    });

    test('$stop comes after the cache of before a seek is told gone', () async {
      final core = <String, Object?>{'demuxer-cache-time': 6.0};
      final out = <String>[];
      final logic = EventLogic(_Reader(core), (e) => out.add(_describe(e)))
        ..observe('demuxer-cache-time', MpvFormat.mpvFormatDouble)
        ..observe(stop, format);
      await logic.property(
        'demuxer-cache-time',
        MpvFormat.mpvFormatDouble,
        6.0,
      );
      // Nothing was read yet where the seek went.
      core.remove('demuxer-cache-time');
      out.clear();
      await logic.property(stop, format, value);
      expect(out, ['demuxer-cache-time=none', contains(stop)]);
    });
  }

  test('what the pump read back of the last file is told gone once the core is '
      'idle', () async {
    final params = {'samplerate': 48000};
    final core = <String, Object?>{'audio-params': params};
    final out = <String>[];
    final logic = EventLogic(_Reader(core), (e) => out.add(_describe(e)))
      ..observe('audio-params', MpvFormat.mpvFormatNode)
      ..observe('idle-active', MpvFormat.mpvFormatFlag);
    Future<void> told(Object? value) async => logic.property(
      'audio-params',
      value == null ? MpvFormat.mpvFormatNone : MpvFormat.mpvFormatNode,
      value ?? kPropertyUnavailable,
    );
    await told(params);
    await logic.dispatch(MpvEventStartFile(2));
    // Between two files of the same format: mpv tells the loss, and the value
    // of the second one is read.
    await told(null);
    await logic.dispatch(MpvEventFileLoaded());
    await _closeGroupWindow(logic);
    out.clear();
    // A stop: for mpv nothing changed, it told the loss already.
    core.clear();
    await logic.property('idle-active', MpvFormat.mpvFormatFlag, 1);
    await _closeGroupWindow(logic);
    expect(out.where((e) => e.contains('audio-params')), hasLength(1));
    out.clear();
    await logic.property('idle-active', MpvFormat.mpvFormatFlag, 1);
    expect(out.where((e) => e.contains('audio-params')), isEmpty);
  });

  group('the unload of a file mpv tells before its END_FILE', () {
    late Map<String, Object?> core;
    late List<String> out;
    late EventLogic logic;

    setUp(() async {
      core = {'time-pos': 9.0, 'duration': 10.0};
      out = [];
      logic = EventLogic(_Reader(core), (e) => out.add(_describe(e)))
        ..observe('time-pos', MpvFormat.mpvFormatDouble)
        ..observe('duration', MpvFormat.mpvFormatDouble);
      await logic.dispatch(MpvEventStartFile(2));
      await logic.property('duration', MpvFormat.mpvFormatDouble, 10.0);
      await logic.dispatch(MpvEventPlaybackRestart());
      await logic.property('time-pos', MpvFormat.mpvFormatDouble, 9.0);
      out.clear();
    });

    Future<void> unloads() async {
      for (final name in ['time-pos', 'duration']) {
        await logic.property(
          name,
          MpvFormat.mpvFormatNone,
          kPropertyUnavailable,
        );
      }
    }

    test('takes the position and the duration after it', () async {
      core.clear();
      await unloads();
      expect(out, isEmpty);
      await logic.dispatch(
        MpvEventEndFile(2, MpvEndFileReason.mpvEndFileReasonStop, 0),
      );
      expect(out, ['end 2 2 last=false', 'time-pos=none', 'duration=none']);
    });

    test('when the restart read the position as it went, too', () async {
      core.clear();
      await logic.dispatch(MpvEventPlaybackRestart());
      out.clear();
      await unloads();
      expect(out, isEmpty);
    });

    test('and never, when they are back', () async {
      core.clear();
      await unloads();
      core.addAll({'time-pos': 9.5, 'duration': 10.0});
      await logic.property('time-pos', MpvFormat.mpvFormatDouble, 9.5);
      await logic.property('duration', MpvFormat.mpvFormatDouble, 10.0);
      await logic.dispatch(
        MpvEventEndFile(2, MpvEndFileReason.mpvEndFileReasonStop, 0),
      );
      expect(out, ['time-pos=9.5', 'end 2 2 last=false']);
    });
  });

  test('a property unavailable between two files waits for the re-reads of '
      'the next one', () async {
    final reader = _Reader({'audio-params': null});
    final out = <String>[];
    final logic = EventLogic(reader, (e) => out.add(_describe(e)))
      ..observe('audio-params', MpvFormat.mpvFormatNode);
    await logic.property('audio-params', MpvFormat.mpvFormatNode, {
      'samplerate': 48000,
    });
    await logic.dispatch(MpvEventPlaybackRestart());
    await logic.dispatch(
      MpvEventEndFile(2, MpvEndFileReason.mpvEndFileReasonStop, 0),
    );
    reader.reads.clear();
    await logic.property(
      'audio-params',
      MpvFormat.mpvFormatNone,
      kPropertyUnavailable,
    );
    expect(reader.reads, isEmpty);
  });

  test(
    'a repeated value no setter writes is sent once, an unobserved format never',
    () async {
      final out = <String>[];
      final logic = EventLogic(_Reader({}), (e) => out.add(_describe(e)));
      await logic.property('audio-bitrate', MpvFormat.mpvFormatDouble, 50.0);
      await logic.property('audio-bitrate', MpvFormat.mpvFormatDouble, 50.0);
      await logic.property(
        'audio-bitrate',
        MpvFormat.mpvFormatOsdString,
        kPropertyUnobserved,
      );
      expect(out, ['audio-bitrate=50.0']);
    },
  );

  group('a node is sent again', () {
    Future<List<String>> send(Object? first, Object? second) async {
      final out = <String>[];
      final logic = EventLogic(_Reader({}), (e) => out.add(e.toString()));
      await logic.property('playlist', MpvFormat.mpvFormatNode, first);
      await logic.property('playlist', MpvFormat.mpvFormatNode, second);
      return out;
    }

    final bytes = Uint8List.fromList([1, 2]);
    for (final (what, first, second) in <(String, Object?, Object?)>[
      ('a value', {'a': 1}, {'a': 2}),
      ('a key', {'a': 1}, {'b': 1}),
      ('a null for no key', {'a': null}, {'b': null}),
      ('one more key', {'a': 1}, {'a': 1, 'b': 2}),
      ('one key less', {'a': 1, 'b': 2}, {'a': 1}),
      ('a map for a list', {'a': 1}, [1]),
      ('a list for a map', [1], {'a': 1}),
      ('an item', [1, 2], [1, 3]),
      ('one more item', [1], [1, 2]),
      ('one item less', [1, 2], [1]),
      (
        'an item deep inside',
        [
          {
            'a': [1],
          },
        ],
        [
          {
            'a': [2],
          },
        ],
      ),
      (
        'a byte',
        {'d': bytes},
        {
          'd': Uint8List.fromList([1, 3]),
        },
      ),
      (
        'one more byte',
        {'d': bytes},
        {
          'd': Uint8List.fromList([1, 2, 3]),
        },
      ),
      (
        'bytes for a list',
        {'d': bytes},
        {
          'd': [1, 2],
        },
      ),
    ]) {
      test('for $what', () async {
        expect(await send(first, second), hasLength(2));
      });
    }

    test('not for an equal tree', () async {
      Object? tree() => [
        {
          'a': 1,
          'n': null,
          'l': [1.5, 'x'],
          'd': Uint8List.fromList([1, 2]),
        },
      ];
      expect(await send(tree(), tree()), hasLength(1));
    });
  });

  group('the wait of the pump', () {
    EventLogic logic(List<String> out) =>
        EventLogic(_Reader({}), (e) => out.add(_describe(e)));

    test('is the cap with nothing held', () async {
      final l = logic([]);
      await l.property('volume', MpvFormat.mpvFormatDouble, 50.0);
      expect(l.waitSeconds(5), 5);
    });

    test('ends with the window of a held clock value, which then goes '
        'out', () async {
      final out = <String>[];
      final l = logic(out);
      await l.property('time-pos', MpvFormat.mpvFormatDouble, 1.0);
      await l.property('time-pos', MpvFormat.mpvFormatDouble, 1.1);
      expect(out, ['time-pos=1.0']);
      final wait = l.waitSeconds(5);
      expect(wait, inInclusiveRange(0, 0.033));
      expect(l.waitSeconds(0.0001), lessThanOrEqualTo(0.0001));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(l.waitSeconds(5), 0);
      await l.idle();
      expect(out, ['time-pos=1.0', 'time-pos=1.1']);
      expect(l.waitSeconds(5), 5);
    });

    test('ends with the window of a held group', () async {
      final out = <String>[];
      final l = logic(out);
      await l.property('audio-codec', MpvFormat.mpvFormatString, 'flac');
      expect(l.waitSeconds(5), inInclusiveRange(0, 0.033));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(l.waitSeconds(5), 0);
      await l.idle();
      expect(out, ['group audio-codec=flac']);
      expect(l.waitSeconds(5), 5);
    });
  });

  test(
    'reads answered later through the sequencer give the native order',
    () async {
      final native = await _runNative(_parkedFirstOfTwo());
      final web = await _runWeb(_parkedFirstOfTwo());
      expect(native, [
        'duration=1.0',
        'start 7',
        'duration=none',
        'duration=1.0',
        'loaded /a.flac 1.0 image/png',
        'eoc eof=true parked=true last=false',
        'reply 41',
        'restart 1.0',
        'eoc eof=true parked=true last=false',
        'eof-reached=1',
        'eoc eof=true parked=true last=false',
        'eoc eof=true parked=true last=false',
        'end 7 0 last=false',
        'start 8',
      ]);
      expect(web, native);
    },
  );

  group('the embedded cover', () {
    Map<String, Object?> loadedWith(Object? cover) => {
      'path': '/a.flac',
      'embedded-cover-art-data': cover,
      'embedded-cover-art-mime': 'image/png',
    };
    Future<MpvEventFileLoaded> load(Map<String, Object?> values) async {
      final loaded = <MpvEventFileLoaded>[];
      final logic = EventLogic(_Reader(values), (e) {
        if (e is MpvEventFileLoaded) loaded.add(e);
      });
      await logic.dispatch(MpvEventFileLoaded());
      return loaded.single;
    }

    test('bytes ride the event as they are', () async {
      final bytes = Uint8List.fromList([1, 2, 3]);
      final e = await load(loadedWith(bytes));
      expect(identical(e.coverData, bytes), isTrue);
      expect(e.coverMime, 'image/png');
      expect(e.coverTransfer, isNull);
    });

    test('the transfer form of a pump on its own isolate rides it '
        'untouched', () async {
      // The native reader answers with what crosses the isolates without
      // a copy: the logic must not read it, only carry it.
      final transfer = Object();
      final e = await load(loadedWith(TransferredBytes(transfer)));
      expect(identical(e.coverTransfer, transfer), isTrue);
      expect(e.coverData, isNull);
      expect(e.coverMime, 'image/png');
    });

    test('no cover, or an empty one, is no cover', () async {
      for (final none in [null, Uint8List(0), 'text']) {
        final values = loadedWith(none);
        final reader = _Reader(values);
        final loaded = <MpvEventFileLoaded>[];
        final logic = EventLogic(reader, (e) {
          if (e is MpvEventFileLoaded) loaded.add(e);
        });
        await logic.dispatch(MpvEventFileLoaded());
        expect(loaded.single.coverData, isNull);
        expect(loaded.single.coverTransfer, isNull);
        expect(loaded.single.coverMime, isNull);
        expect(reader.reads, isNot(contains('embedded-cover-art-mime')));
        expect(loaded.single.path, '/a.flac');
      }
    });
  });

  // mpv keeps one value per observed property: a write whose echo the pump
  // did not take yet, undone by mpv (the A-B points at a change of file),
  // leaves a change equal to the last one forwarded. The setter put the
  // written value in the state meanwhile.
  test('a change mpv sends goes out even when it equals the last one', () {
    final out = <String>[];
    final logic = EventLogic(_Reader({}), (e) => out.add(_describe(e)));
    void change(String name, int format, Object? value) =>
        logic.property(name, format, value);

    change('ab-loop-b', MpvFormat.mpvFormatString, 'no');
    change('ab-loop-b', MpvFormat.mpvFormatString, 'no');
    expect(out, ['ab-loop-b=no', 'ab-loop-b=no']);

    out.clear();
    change('chapter', MpvFormat.mpvFormatNone, kPropertyUnavailable);
    change('chapter', MpvFormat.mpvFormatNone, kPropertyUnavailable);
    expect(out, ['chapter=none', 'chapter=none']);

    out.clear();
    change('chapter-list', MpvFormat.mpvFormatNode, <Object?>[]);
    change('chapter-list', MpvFormat.mpvFormatNode, <Object?>[]);
    expect(out, ['chapter-list=[]', 'chapter-list=[]']);

    // The ones no setter writes stay quiet.
    out.clear();
    change('core-idle', MpvFormat.mpvFormatFlag, 0);
    change('core-idle', MpvFormat.mpvFormatFlag, 0);
    expect(out, ['core-idle=0']);
  });
}
