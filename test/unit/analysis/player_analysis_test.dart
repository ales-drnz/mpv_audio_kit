// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// player.analysis on a core in memory, which answers the commands of the
// track reader: what the player asks, in which order, and what it does when
// a listener leaves, a track goes or the player is disposed.

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/internals/event_loop/core_events.dart';

import '../../_helpers/fake_mpv.dart';
import '../../_helpers/wait_until.dart';

/// The bytes of [values], as mpv sends a silence list.
Uint8List _int64s(List<int> values) {
  final data = ByteData(values.length * 8);
  for (final (i, v) in values.indexed) {
    data.setInt64(i * 8, v, Endian.little);
  }
  return data.buffer.asUint8List();
}

Uint8List _floats(List<double> values) =>
    Float32List.fromList(values).buffer.asUint8List();

/// The readers of a core: tracks of [length] samples at 1000 Hz, mono, whose
/// sample N has the value N, measured [step] samples at a time.
final class _Readers {
  _Readers(this.session) {
    session.queryReply = _answer;
    session.reads['playlist'] = (0, playlist);
  }

  final FakeMpvSession session;
  int length = 1000;
  int step = 400;
  int offset = 0;
  bool seeks = true;

  /// Answers an open with this status instead, while it lasts.
  final List<String> openStatus = [];

  /// The entry that plays, which goes by 0 too, and the audio track of it.
  int playing = 11;
  int stream = 0;

  /// The entry whose file loads: it has no track yet.
  int? loading;

  /// The entries whose file does not open under its own name.
  final Set<int> unresolved = {};

  /// Why a track has no loudness.
  String? noLoudness;

  /// The readers whose measure was aborted: they measure no more.
  final Set<int> spent = {};

  /// How much of a stream is downloaded, `null` for a file. No more comes
  /// once [growing] is false.
  int? there;
  bool growing = true;

  /// A radio: it opens for who asks for one alone.
  bool live = false;

  /// The readers the cache left behind: what they want next went.
  final Set<int> behind = {};

  /// How much more is there after each read.
  int arrives = 0;

  /// How many samples are there to read or to measure, and what an answer
  /// says when they are too few.
  int get _until => there ?? length;
  String get _short => growing ? 'pending' : 'not_kept';

  /// Held answers of the open, while it is set.
  Completer<void>? openGate;

  /// Held answers of the measure, while it is set.
  Completer<void>? gate;

  List<Map<String, Object?>> playlist = [
    {'id': 11, 'filename': '/a.flac', 'current': true, 'playing': true},
    {'id': 12, 'filename': '/b.flac'},
    {'id': 13, 'filename': '/c.flac'},
  ];

  final Map<int, int> measured = {};

  /// Where the frame of 10 samples begins that the decoder of each reader
  /// holds, and how often one had to begin again to go further back.
  final Map<int, int> decoded = {};
  int restarts = 0;

  void _decode(int id, int first, int until) {
    if (first < (decoded[id] ?? 0)) restarts++;
    decoded[id] = math.max(until - 1, 0) ~/ 10 * 10;
  }

  final Set<int> open = {};
  final Map<int, int> entries = {};

  /// The file of the entry that plays ends, and [next] plays: the core
  /// closes the readers of the first.
  void plays(int next) {
    final last = playing;
    open.removeWhere((id) => entries[id] == last);
    playing = next;
    session
      ..endFile(last, reason: 0)
      ..startFile(next)
      ..emit(MpvEventFileLoaded(path: '/$next.flac'));
  }

  int _last = 0;

  List<String> commands(String name) => [
    for (final q in session.queries)
      if (q.first == name) q.skip(1).join(' '),
  ];

  /// Tells the player the playlist holds [entries] now.
  void told(List<Map<String, Object?>> entries) {
    playlist = entries;
    session.reads['playlist'] = (0, playlist);
    session.emit(MpvEventPropertyNode('playlist', playlist));
  }

  Future<(int, Object?)> _answer(List<String> args) async {
    if (args.first == 'mak-track-open') {
      final opened = _opened(args);
      await openGate?.future;
      return (0, opened);
    }
    final id = int.parse(args[1]);
    if (args.first == 'mak-track-close') {
      open.remove(id);
      return (0, null);
    }
    final index = session.queries.length - 1;
    await gate?.future;
    if (!open.contains(id)) return (0, {'status': 'closed'});
    if (args.first == 'mak-track-measure') {
      if (behind.contains(id)) return (0, {'status': 'not_kept'});
      if (spent.contains(id)) return (0, {'status': 'failed'});
      if (session.aborted.contains(index)) {
        spent.add(id);
        return (0, {'status': 'cancelled'});
      }
    }
    if (args.first == 'mak-track-read') {
      final first = int.parse(args[2]);
      final read = _read(first, int.parse(args[3]));
      _decode(id, first, (first + int.parse(args[3])).clamp(0, _until));
      if (there case final now?) there = math.min(now + arrives, length);
      return (0, read);
    } else if (args.first == 'mak-track-bins' && !measured.containsKey(id)) {
      final [first, perBin, bins] = [
        for (final a in args.skip(2)) int.parse(a),
      ];
      _decode(id, first, (first + perBin * bins).clamp(0, _until));
    }
    return (
      0,
      switch (args.first) {
        'mak-track-growth' => {'status': 'ok', ..._growth()},
        'mak-track-bins' => _bins([for (final a in args.skip(2)) int.parse(a)]),
        _ => _measure(
          id,
          BigInt.parse(args[2]),
          args.length > 3 ? args[3] : '',
        ),
      },
    );
  }

  Map<String, Object?> _opened(List<String> args) {
    if (openStatus.isNotEmpty) return {'status': openStatus.removeAt(0)};
    final asked = int.parse(args[2]);
    final entry = asked == 0 ? playing : asked;
    if (entry == loading) return {'status': 'loading'};
    if (entry != playing) {
      if (playlist.every((e) => e['id'] != entry)) return {'status': 'closed'};
      if (args[3].isEmpty && unresolved.contains(entry)) {
        return {'status': 'failed'};
      }
    }
    if (live && (args.length < 5 || args[4] != 'yes')) {
      return {'status': 'unseekable'};
    }
    open.add(++_last);
    entries[_last] = entry;
    return {
      'status': 'ok',
      'id': _last,
      'entry': entry,
      'stream': stream,
      'rate': 1000,
      'channels': 1,
      'offset': offset,
      'duration': length / 1000,
      'seeks': seeks,
      'stream_only': there != null,
      'live': live,
      ..._growth(),
    };
  }

  Map<String, Object?> _growth() => {
    'samples': _until,
    'growing': there != null && growing && _until < length,
  };

  Map<String, Object?> _read(int first, int count) {
    final n = (_until - first).clamp(0, count);
    return {
      'status': n < count && _until < length ? _short : 'ok',
      'count': n,
      'silent': 0,
      'end': n < count && _until == length,
      'data': _floats([for (var i = 0; i < n; i++) (first + i).toDouble()]),
    };
  }

  Map<String, Object?> _bins(List<int> a) {
    final [first, perBin, bins] = a;
    final got = [
      for (var i = 0; i < bins; i++)
        if (first + i * perBin < length &&
            (_until == length || first + (i + 1) * perBin <= _until))
          (first + i * perBin).toDouble(),
    ];
    return {
      'status': got.length < bins && _until < length ? _short : 'ok',
      'min': _floats(got),
      'max': _floats(got),
      'rms': _floats(got),
    };
  }

  Map<String, Object?> _measure(int id, BigInt until, String loudness) {
    final before = measured[id] ?? 0;
    final at = measured[id] = (before + step).clamp(0, _until);
    final end = at == length;
    return {
      // As the core: one answer has the last samples and says it is short.
      'status': at == _until && !end ? _short : 'ok',
      'samples': at,
      'base': 256,
      'end': end,
      if (end) 'silences': _int64s([0, 200, 900, 1000]),
      if (end) 'energy': _floats([0, 0.5]),
      if (end && loudness == 'yes' && noLoudness != null)
        'loudness': noLoudness
      else if (end && loudness == 'yes') ...{
        'integrated_lufs': -14.0,
        'lra_lu': 3.0,
        'sample_peak': 0.9,
        'true_peak': 1.1,
        'gated_block_count': 7,
      },
    };
  }
}

Matcher _unavailable(SamplesUnavailableReason reason) =>
    isA<SamplesUnavailableException>().having(
      (e) => e.reason,
      'reason',
      reason,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeMpvSession session;
  late _Readers readers;
  late Player player;

  setUp(() async {
    session = FakeMpvSession();
    readers = _Readers(session);
    player = Player.withSession(session);
    await player.initialized;
  });
  tearDown(() => player.dispose());

  // The file of entry [id] loads.
  void load(int id) {
    readers.playing = id;
    session
      ..startFile(id)
      ..emit(MpvEventFileLoaded(path: '/$id.flac'));
  }

  group('openTrack', () {
    test('reads the track that plays, sample by sample', () async {
      readers.offset = 500;
      final track = await player.analysis.openTrack();
      expect(readers.commands('mak-track-open'), ['yes 0  yes']);
      expect((track.sampleRate, track.channels), (1000, 1));
      expect(track.duration, const Duration(seconds: 1));
      final range = await track.read(first: 3, count: 2);
      expect((range.first, range.isLast), (3, false));
      expect(range.samples, [3, 4]);
      expect(track.positionOf(1), const Duration(milliseconds: 501));
      expect(track.sampleAt(const Duration(milliseconds: 501)), 1);
      expect(track.sampleAt(Duration.zero), -500);
      expect((await track.read(first: 990, count: 20)).isLast, isTrue);
    });

    test('an entry of the queue goes by its id', () async {
      await player.analysis.openTrack(index: 2, exact: false);
      expect(readers.commands('mak-track-open'), ['no 13  yes']);
      await expectLater(player.analysis.openTrack(index: 3), throwsRangeError);
    });

    test('says why a track cannot be read', () async {
      const reasons = {
        'no_track': SamplesUnavailableReason.noTrack,
        'external': SamplesUnavailableReason.externalAudio,
        'unseekable': SamplesUnavailableReason.notReopenable,
        'busy': SamplesUnavailableReason.tooManyOpen,
        'failed': SamplesUnavailableReason.unreadable,
      };
      for (final MapEntry(key: status, value: reason) in reasons.entries) {
        readers.openStatus.add(status);
        await expectLater(
          player.analysis.openTrack(),
          throwsA(_unavailable(reason)),
        );
      }
    });

    test('two at a time, and one closed makes room', () async {
      final first = await player.analysis.openTrack();
      await player.analysis.openTrack();
      await expectLater(
        player.analysis.openTrack(),
        throwsA(_unavailable(SamplesUnavailableReason.tooManyOpen)),
      );
      await first.close();
      await player.analysis.openTrack();
      expect(readers.open, hasLength(2));
    });

    test('a read after close throws, and one in flight is aborted', () async {
      final track = await player.analysis.openTrack();
      final gate = readers.gate = Completer<void>();
      final reading = track.read(first: 0, count: 1);
      await pumpEventQueue();
      final refused = expectLater(reading, throwsStateError);
      await track.close();
      expect(session.aborted, hasLength(1));
      gate.complete();
      await refused;
      await expectLater(track.read(first: 0, count: 1), throwsStateError);
      await track.close();
      expect(readers.commands('mak-track-close'), ['1']);
    });

    test('refuses a range that is none', () async {
      final track = await player.analysis.openTrack();
      expect(() => track.read(first: -1, count: 1), throwsRangeError);
      expect(() => track.read(first: 0, count: 0), throwsRangeError);
      expect(
        () => track.read(first: 0, count: track.maxCount + 1),
        throwsRangeError,
      );
    });

    test('closes with its entry', () async {
      final track = await player.analysis.openTrack(index: 1);
      readers.told([readers.playlist.first]);
      await expectLater(
        track.read(first: 0, count: 1),
        throwsA(_unavailable(SamplesUnavailableReason.trackGone)),
      );
      expect(readers.open, isEmpty);
    });

    test('makes room once its file ended', () async {
      load(11);
      await player.analysis.openTrack();
      await player.analysis.openTrack();
      readers.plays(12);
      await pumpEventQueue();
      final track = await player.analysis.openTrack();
      expect(track.media, isNull);
      expect(readers.entries[3], 12);
    });

    test('waits for a file that loads', () async {
      readers.loading = 11;
      session.startFile(11);
      TrackSamples? track;
      final opening = player.analysis.openTrack().then((t) => track = t);
      await pumpEventQueue();
      expect(track, isNull);
      readers.loading = null;
      session.emit(MpvEventFileLoaded(path: '/a.flac'));
      expect((await opening).sampleRate, 1000);
    });

    test('says the track is gone when its entry left meanwhile', () async {
      final gate = readers.openGate = Completer<void>();
      final gone = expectLater(
        player.analysis.openTrack(index: 1),
        throwsA(_unavailable(SamplesUnavailableReason.trackGone)),
      );
      await waitUntil(
        () => readers.commands('mak-track-open').isNotEmpty,
        reason: 'the core opens it',
      );
      readers.told([readers.playlist.first]);
      gate.complete();
      await gone;
      await pumpEventQueue();
      expect(readers.open, isEmpty);
    });

    test('ends with the player while the resolver is asked', () async {
      await player.setSourceResolver((_) => Completer<String>().future);
      final opening = expectLater(
        player.analysis.openTrack(index: 1),
        throwsA(isA<PlayerDisposedException>()),
      );
      await pumpEventQueue();
      await player.dispose();
      await opening.timeout(const Duration(seconds: 5));
    });

    test('does not hold back a load', () async {
      final track = await player.analysis.openTrack();
      final gate = readers.gate = Completer<void>();
      final reading = track.read(first: 0, count: 1);
      await pumpEventQueue();
      expect(session.requests.last, startsWith('query mak-track-read'));
      await player.open(const Media('/d.flac'));
      expect(session.commands.any((c) => c.first == 'loadfile'), isTrue);
      gate.complete();
      await reading;
    });
  });

  group('a stream that downloads', () {
    setUp(() => readers.there = 300);

    test('a read waits for the rest of it', () async {
      final track = await player.analysis.openTrack();
      final read = track.read(first: 100, count: 400);
      await waitUntil(
        () => readers.commands('mak-track-read').isNotEmpty,
        reason: 'it asks for what is there',
      );
      expect(readers.commands('mak-track-read').first, '1 100 400');
      readers.there = 600;
      final range = await read;
      expect(range.first, 100);
      expect(range.samples, [for (var i = 100; i < 500; i++) i.toDouble()]);
      expect(range.isLast, isFalse);
      // Then the rest alone.
      expect(readers.commands('mak-track-read').skip(1).toSet(), {'1 300 200'});
    });

    test('and one that is ready goes before it', () async {
      final track = await player.analysis.openTrack();
      var done = false;
      final waits = track.read(first: 250, count: 100)
        ..then((_) => done = true).ignore();
      final ready = await track.read(first: 0, count: 10);
      expect(ready.count, 10);
      expect(done, isFalse);
      readers.there = 1000;
      expect((await waits).count, 100);
    });

    test('its growth follows the download to the end', () async {
      final track = await player.analysis.openTrack();
      expect(track.growth, const TrackGrowth(samples: 300, growing: true));
      readers.there = 700;
      await waitUntil(
        () => track.growth.samples == 700,
        reason: 'it is looked at',
      );
      expect(track.growth.growing, isTrue);
      readers.there = 1000;
      await waitUntil(() => !track.growth.growing, reason: 'it ended');
      expect(track.growth.samples, 1000);
      await expectStays(
        () => readers.commands('mak-track-growth').length,
        equals(readers.commands('mak-track-growth').length),
        window: const Duration(milliseconds: 600),
      );
    });

    test('says what it will never have', () async {
      final track = await player.analysis.openTrack();
      final waits = expectLater(
        track.read(first: 200, count: 300),
        throwsA(_unavailable(SamplesUnavailableReason.notKept)),
      );
      await waitUntil(
        () => readers.commands('mak-track-growth').isNotEmpty,
        reason: 'it waits',
      );
      readers.growing = false;
      await waits;
      expect((await track.read(first: 200, count: 100)).count, 100);
    });

    test('a live one is read, and never measured', () async {
      readers
        ..live = true
        ..offset = 5000;
      final track = await player.analysis.openTrack();
      expect(track.positionOf(0), const Duration(seconds: 5));
      expect((await track.read(first: 200, count: 100)).samples.first, 200);
      await expectLater(
        player.analysis.analyze(0),
        emitsError(_unavailable(SamplesUnavailableReason.notReopenable)),
      );
    });

    test('a live one goes on without a summary left behind', () async {
      readers
        ..live = true
        ..seeks = false
        ..there = 600
        ..behind.add(2);
      final track = await player.analysis.openTrack();
      final slices = await track
          .waveform(first: 0, bins: 2, samplesPerBin: 256)
          .toList();
      expect([for (final s in slices) ...s.min], [0, 256]);
      expect(readers.open, {1});
    });

    test('close and the end of its file stop a wait', () async {
      final track = await player.analysis.openTrack();
      final closed = expectLater(
        track.read(first: 200, count: 300),
        throwsStateError,
      );
      await waitUntil(
        () => readers.commands('mak-track-growth').isNotEmpty,
        reason: 'it waits',
      );
      await track.close();
      await closed;
      final next = await player.analysis.openTrack();
      final gone = expectLater(
        next.read(first: 200, count: 300),
        throwsA(_unavailable(SamplesUnavailableReason.trackGone)),
      );
      session.endFile(11, reason: 0);
      await gone;
    });

    test('its waveform comes as it does', () async {
      final track = await player.analysis.openTrack();
      final slices = <int>[];
      final all = track
          .waveform(first: 0, bins: 10, samplesPerBin: 100)
          .forEach((s) => slices.add(s.bins));
      await waitUntil(() => slices.isNotEmpty, reason: 'the first bins');
      expect(slices, [3]);
      readers.there = 1000;
      await all;
      expect(slices, [3, 7]);
    });

    test('a wide one comes from the summary, as it does', () async {
      readers
        ..length = 5120
        ..there = 1000
        ..seeks = false;
      final track = await player.analysis.openTrack();
      final firsts = <int>[];
      final all = track
          .waveform(first: 0, bins: 20, samplesPerBin: 256)
          .forEach((s) => firsts.addAll([s.first, s.bins]));
      await waitUntil(() => firsts.length >= 4, reason: 'the first bins');
      expect(firsts.take(4), [0, 1, 256, 2]);
      readers.there = 5120;
      await all;
      expect(
        firsts.indexed.fold<int>(0, (n, e) => e.$1.isOdd ? n + e.$2 : n),
        20,
      );
    });

    test('reads that wait do not send each other back', () async {
      readers
        ..seeks = false
        ..arrives = 60;
      final track = await player.analysis.openTrack();
      final reads = Future.wait([
        for (var i = 0; i < 10; i++) track.read(first: i * 100, count: 100),
      ]);
      expect(
        [for (final r in await reads) r.samples.first],
        [for (var i = 0; i < 10; i++) i * 100.0],
      );
      expect(readers.restarts, 0);
    });

    test('one that is closed lets the others wait on', () async {
      final track = await player.analysis.openTrack();
      final reads = [
        for (var i = 0; i < 3; i++) track.read(first: 200 + i, count: 300),
      ];
      final closed = [for (final r in reads) expectLater(r, throwsStateError)];
      await waitUntil(
        () => readers.commands('mak-track-read').isNotEmpty,
        reason: 'one asks',
      );
      await track.close();
      await Future.wait(closed);
    });

    test('nor do bins the download cuts in two', () async {
      readers.seeks = false;
      final track = await player.analysis.openTrack();
      final slices = <int>[];
      final all = track
          .waveform(first: 0, bins: 8, samplesPerBin: 125)
          .forEach((s) => slices.addAll([s.first, s.bins]));
      await waitUntil(() => slices.isNotEmpty, reason: 'the first bins');
      final looks = readers.commands('mak-track-growth').length;
      await waitUntil(
        () => readers.commands('mak-track-growth').length > looks + 1,
        reason: 'it looks again',
      );
      readers.there = 1000;
      await all;
      expect(slices, [0, 2, 250, 6]);
      expect(readers.restarts, 0);
    });

    test('a waveform gives what there is before the gap', () async {
      readers
        ..length = 5120
        ..there = 1000
        ..step = 5120
        ..growing = false
        ..seeks = false;
      final track = await player.analysis.openTrack();
      for (final (perBin, there) in [(256, 3), (100, 10), (256, 3)]) {
        var bins = 0;
        await expectLater(
          track
              .waveform(first: 0, bins: 5120 ~/ perBin, samplesPerBin: perBin)
              .forEach((s) => bins += s.bins),
          throwsA(_unavailable(SamplesUnavailableReason.notKept)),
        );
        expect(bins, there, reason: 'per $perBin');
      }
      expect(
        await track
            .waveform(first: 0, bins: 3, samplesPerBin: 256)
            .fold<int>(0, (n, s) => n + s.bins),
        3,
      );
    });

    test('its growth goes on after it had stopped', () async {
      readers.growing = false;
      final track = await player.analysis.openTrack();
      readers
        ..growing = true
        ..there = 600;
      await track.read(first: 200, count: 100);
      expect(track.growth, const TrackGrowth(samples: 600, growing: true));
      readers.there = 900;
      await waitUntil(
        () => track.growth.samples == 900,
        reason: 'it is looked at',
      );
      await track.close();
      expect(track.growth, const TrackGrowth(samples: 900, growing: false));
    });

    test('analyze measures it to its end, and tells each step once', () async {
      final steps = <TrackAnalysis>[];
      final done = player.analysis.analyze(0).forEach(steps.add);
      await waitUntil(
        () => readers.commands('mak-track-measure').length > 3,
        reason: 'it waits',
      );
      expect(steps.map((s) => s.progress), [0.3]);
      readers.there = 1000;
      await done;
      expect(steps.last.complete, isTrue);
    });
  });

  test('two growths are the same when both of their values are', () {
    const growth = TrackGrowth(samples: 300, growing: true);
    // Not const, which would be the same object.
    final same = TrackGrowth(samples: readers.length - 700, growing: true);
    expect(growth, same);
    expect(growth.hashCode, same.hashCode);
    expect(growth, isNot(const TrackGrowth(samples: 301, growing: true)));
    expect(growth, isNot(const TrackGrowth(samples: 300, growing: false)));
    expect('$growth', 'TrackGrowth(samples: 300, growing: true)');
  });

  test('a stream that stops short says so to who measures it', () async {
    readers
      ..there = 300
      ..growing = false;
    load(11);
    final seen = <TrackAnalysis?>[];
    player.analysis.watch().listen(seen.add);
    await waitUntil(
      () => seen.lastOrNull?.unavailable != null,
      reason: 'the reason',
    );
    expect(seen.last!.unavailable, SamplesUnavailableReason.notKept);
    expect(seen.last!.complete, isFalse);
    await expectLater(
      player.analysis.analyze(0).last,
      throwsA(_unavailable(SamplesUnavailableReason.notKept)),
    );
  });

  test('a file does not grow', () async {
    final track = await player.analysis.openTrack();
    expect(track.growth, const TrackGrowth(samples: 1000, growing: false));
  });

  group('waveform', () {
    test('fine bins come from the samples', () async {
      final track = await player.analysis.openTrack();
      final slices = await track
          .waveform(first: 10, bins: 5, samplesPerBin: 3)
          .toList();
      expect(slices.expand((s) => s.min), [10, 13, 16, 19, 22]);
      expect(readers.commands('mak-track-measure'), isEmpty);
    });

    test('wide bins come from a summary kept for the next look', () async {
      readers
        ..length = 2560000
        ..step = 600000;
      final track = await player.analysis.openTrack();
      Future<List<double>> look() async => [
        await for (final s in track.waveform(
          first: 0,
          bins: 1000,
          samplesPerBin: 2560,
        ))
          ...s.min,
      ];
      final wide = await look();
      expect(wide, [for (var i = 0; i < 1000; i++) i * 2560.0]);
      final measures = readers.commands('mak-track-measure').length;
      expect(measures, greaterThan(1));
      expect(await look(), wide);
      expect(readers.commands('mak-track-measure'), hasLength(measures));
      // The samples are still there beside it.
      expect((await track.read(first: 7, count: 1)).samples, [7]);
    });

    // A look at the whole of a long track, by its summary.
    Stream<WaveformSlice> whole(TrackSamples track) =>
        track.waveform(first: 0, bins: 1000, samplesPerBin: 2560);

    test('a wide look left in its middle does not spoil the next', () async {
      readers
        ..length = 2560000
        ..step = 600000;
      final track = await player.analysis.openTrack();
      final gate = readers.gate = Completer<void>();
      final leaving = whole(track).listen((_) {});
      await waitUntil(
        () => readers.commands('mak-track-measure').isNotEmpty,
        reason: 'the measure begins',
      );
      await leaving.cancel();
      readers.gate = null;
      gate.complete();
      final slices = await whole(track).toList();
      expect(slices.fold(0, (n, s) => n + s.bins), 1000);
    });

    test('a measure that fails is begun again by the next look', () async {
      readers
        ..length = 2560000
        ..step = 600000;
      final track = await player.analysis.openTrack();
      // It fails after the first slices.
      await whole(track)
          .forEach((_) => readers.spent.add(2))
          .then((_) {}, onError: (Object _) {});
      final slices = await whole(track).toList();
      expect(slices.fold(0, (n, s) => n + s.bins), 1000);
    });

    test('never of the track that plays after it', () async {
      readers.length = 2560000;
      load(11);
      final track = await player.analysis.openTrack();
      readers.plays(12);
      await expectLater(
        whole(track),
        emitsError(_unavailable(SamplesUnavailableReason.trackGone)),
      );
    });

    test('of its own audio track when another one plays now', () async {
      readers
        ..length = 2560000
        ..step = 600000;
      final track = await player.analysis.openTrack();
      readers.stream = 1;
      final slices = await whole(track).toList();
      expect(slices.fold(0, (n, s) => n + s.bins), 1000);
      // From the reader of the track, not from the one of the other.
      expect(
        readers.commands('mak-track-bins').every((c) => c.startsWith('1 ')),
        isTrue,
      );
    });

    test('ends where the track does', () async {
      final track = await player.analysis.openTrack();
      final slices = await track
          .waveform(first: 900, bins: 100, samplesPerBin: 50)
          .toList();
      expect(slices.expand((s) => s.max), [900, 950]);
    });

    test('its listener can read the samples', () async {
      readers.length = 3 << 20;
      final track = await player.analysis.openTrack();
      var slices = 0;
      await for (final slice in track.waveform(
        first: 1,
        bins: 3000,
        samplesPerBin: 1000,
      )) {
        await track.read(first: slice.first, count: 1);
        slices++;
      }
      expect(slices, greaterThan(1));
    });
  });

  group('analyze', () {
    test('tells how far it is, then the whole', () async {
      readers.offset = 100;
      final all = await player.analysis.analyze(1).toList();
      expect([for (final a in all) a.progress], [0.4, 0.8, 1]);
      expect([for (final a in all) a.complete], [false, false, true]);
      final last = all.last;
      expect(last.duration, const Duration(seconds: 1));
      expect(last.loudness!.integrated, -14);
      expect(last.silences, const [
        SilentRange(Duration(milliseconds: 100), Duration(milliseconds: 300)),
        SilentRange(Duration(seconds: 1), Duration(milliseconds: 1100)),
      ]);
      expect(last.energy!.values, [0, 0.5]);
      expect(last.energy!.start, const Duration(milliseconds: 100));
      expect(readers.open, isEmpty);
    });

    test('measures only what is asked', () async {
      final last = await player.analysis
          .analyze(
            1,
            request: const AnalysisRequest(loudness: false, energy: false),
          )
          .last;
      expect(last.silences, isNotNull);
      expect((last.loudness, last.energy), (null, null));
      expect(
        readers.commands('mak-track-measure').every((c) => c.endsWith('no')),
        isTrue,
      );
    });

    test('stops with its listener', () async {
      readers.gate = Completer<void>();
      final listening = player.analysis.analyze(1).listen((_) {});
      await waitUntil(
        () => readers.commands('mak-track-measure').isNotEmpty,
        reason: 'the measure begins',
      );
      await listening.cancel();
      expect(session.aborted, hasLength(1));
      readers.gate!.complete();
      await pumpEventQueue();
      expect(readers.commands('mak-track-measure'), hasLength(1));
      expect(readers.open, isEmpty);
    });

    test('waits while its listener is paused', () async {
      final seen = <TrackAnalysis>[];
      // Runs to its end.
      // ignore: cancel_subscriptions
      late final StreamSubscription<TrackAnalysis> listening;
      final done = Completer<void>();
      listening = player.analysis.analyze(1).listen((a) {
        seen.add(a);
        if (seen.length == 1) listening.pause();
      }, onDone: done.complete);
      await waitUntil(() => seen.isNotEmpty, reason: 'it begins');
      await pumpEventQueue();
      final before = readers.commands('mak-track-measure').length;
      await pumpEventQueue();
      expect(readers.commands('mak-track-measure'), hasLength(before));
      listening.resume();
      await done.future;
      expect(seen.last.complete, isTrue);
    });

    test('one after the other', () async {
      final both = await Future.wait([
        player.analysis.analyze(1).last,
        player.analysis.analyze(2).last,
      ]);
      expect(both.every((a) => a.complete), isTrue);
      final order = [
        for (final q in session.queries)
          if (q.first != 'mak-track-measure') q.first,
      ];
      expect(order, [
        'mak-track-open',
        'mak-track-close',
        'mak-track-open',
        'mak-track-close',
      ]);
    });

    test('ends when the entry leaves the playlist', () async {
      readers.gate = Completer<void>();
      final ended = expectLater(
        player.analysis.analyze(1),
        emitsInOrder([
          emitsError(_unavailable(SamplesUnavailableReason.trackGone)),
          emitsDone,
        ]),
      );
      await waitUntil(
        () => readers.commands('mak-track-measure').isNotEmpty,
        reason: 'the measure begins',
      );
      readers
        ..told([readers.playlist.first])
        ..gate!.complete();
      await ended;
    });

    test('waits for an entry that loads', () async {
      readers.loading = 11;
      session.startFile(11);
      final analysed = player.analysis.analyze(0).last;
      await pumpEventQueue();
      expect(readers.commands('mak-track-measure'), isEmpty);
      readers.loading = null;
      session.emit(MpvEventFileLoaded(path: '/a.flac'));
      expect((await analysed).complete, isTrue);
    });

    test('waits for an entry the prefetch is opening', () async {
      load(11);
      readers.openStatus.addAll(['loading', 'loading']);
      final last = await player.analysis
          .analyze(1)
          .last
          .timeout(const Duration(seconds: 5));
      expect(last.complete, isTrue);
      expect(readers.commands('mak-track-open'), hasLength(3));
    });

    test('goes on when its entry is skipped', () async {
      load(11);
      final gate = readers.gate = Completer<void>();
      final analysed = player.analysis.analyze(0).last;
      await waitUntil(
        () => readers.commands('mak-track-measure').isNotEmpty,
        reason: 'the measure begins',
      );
      readers.plays(12);
      readers.gate = null;
      gate.complete();
      expect((await analysed).complete, isTrue);
    });

    test('of an entry that played when it was asked, by its address '
        'now', () async {
      await player.setSourceResolver((_) => 'https://example.com/a');
      readers.unresolved.add(11);
      load(11);
      final gate = readers.gate = Completer<void>();
      final before = player.analysis.analyze(1).last;
      final analysed = player.analysis.analyze(0).last;
      await waitUntil(
        () => readers.commands('mak-track-measure').isNotEmpty,
        reason: 'the first measure begins',
      );
      readers.plays(13);
      readers.gate = null;
      gate.complete();
      await before;
      expect((await analysed).complete, isTrue);
      expect(
        readers.commands('mak-track-open').last,
        'yes 11 https://example.com/a',
      );
    });

    test('a resolver that does not answer holds nobody', () async {
      var asked = 0;
      await player.setSourceResolver(
        (_) => asked++ == 0 ? Completer<String>().future : 'https://b.com',
      );
      final leaving = player.analysis.analyze(1).listen((_) {});
      await waitUntil(() => asked == 1, reason: 'the resolver is asked');
      await leaving.cancel();
      final next = player.analysis.analyze(2).last;
      expect((await next.timeout(const Duration(seconds: 5))).complete, isTrue);
    });

    test('says when the loudness cannot be measured', () async {
      for (final (why, state) in [
        ('unavailable', LoudnessScanState.unavailable),
        ('failed', LoudnessScanState.failed),
      ]) {
        readers.noLoudness = why;
        // Another entry each time: the result of one is kept.
        final index = why == 'failed' ? 2 : 1;
        final last = await player.analysis.analyze(index).last;
        expect(last.loudness!.state, state);
      }
    });

    test('its curve is the listener\'s to read only', () async {
      final last = await player.analysis.analyze(1).last;
      expect(() => last.energy!.values[0] = 9, throwsUnsupportedError);
    });

    test('ends with the player', () async {
      readers.gate = Completer<void>();
      final ended = expectLater(
        player.analysis.analyze(1),
        emitsInOrder([emitsError(isA<PlayerDisposedException>()), emitsDone]),
      );
      await waitUntil(
        () => readers.commands('mak-track-measure').isNotEmpty,
        reason: 'the measure begins',
      );
      await player.dispose();
      readers.gate!.complete();
      await ended;
      expect(
        () => player.analysis.openTrack(),
        throwsA(isA<PlayerDisposedException>()),
      );
    });

    test('asks the resolver once, and again when it did not open', () async {
      final asked = <bool>[];
      await player.setSourceResolver((request) {
        asked.add(request.isRetry);
        return 'https://example.com/${asked.length}';
      });
      await player.analysis.analyze(1).last;
      await player.analysis.openTrack(index: 1);
      expect(asked, [false]);
      readers.openStatus.add('failed');
      await player.analysis.openTrack(index: 1);
      expect(asked, [false, true]);
      expect(readers.commands('mak-track-open'), [
        'yes 12 https://example.com/1',
        'yes 12 https://example.com/1 yes',
        'yes 12 https://example.com/1 yes',
        'yes 12 https://example.com/2 yes',
      ]);
    });
  });

  group('stream.loudnessScan', () {
    final ready = isA<LoudnessScan>()
        .having((s) => s.state, 'state', LoudnessScanState.ready)
        .having((s) => s.integrated, 'integrated', -14.0);
    late List<LoudnessScan?> seen;
    setUp(() => seen = []);

    test('takes the loudness analyze measured, and scans no more', () async {
      load(11);
      player.stream.loudnessScan.listen(seen.add);
      await pumpEventQueue();
      expect(session.properties['loudness-scan-enabled'], 'yes');
      await player.analysis.analyze(0).last;
      await pumpEventQueue();
      expect(seen.last, ready);
      expect(session.properties['loudness-scan-enabled'], 'no');
    });

    test('and that of a track measured before it plays', () async {
      await player.analysis.analyze(1).last;
      final measures = readers.commands('mak-track-measure').length;
      player.stream.loudnessScan.listen(seen.add);
      load(12);
      await waitUntil(() => seen.lastOrNull != null, reason: 'the loudness');
      expect(seen.last, ready);
      expect(readers.commands('mak-track-measure'), hasLength(measures));
    });

    test('also for a listener that comes later', () async {
      await player.analysis.analyze(1).last;
      load(12);
      await pumpEventQueue();
      player.stream.loudnessScan.listen(seen.add);
      await waitUntil(() => seen.lastOrNull != null, reason: 'the loudness');
      expect(seen.last, ready);
    });

    test('but not that of another track, or audio track', () async {
      load(11);
      player.stream.loudnessScan.listen(seen.add);
      await player.analysis.analyze(1).last;
      await pumpEventQueue();
      expect(seen.nonNulls, isEmpty);

      await player.analysis.analyze(0).last;
      await pumpEventQueue();
      expect(seen.last, ready);
      seen.clear();
      readers.stream = 1;
      load(11);
      await pumpEventQueue();
      expect(seen.nonNulls, isEmpty);
    });

    test('nor that of the track before it, changed while it opens', () async {
      load(11);
      session.emit(
        MpvEventPropertyNode('current-tracks/audio', {
          'id': 1,
          'type': 'audio',
        }),
      );
      await pumpEventQueue();
      player.stream.loudnessScan.listen(seen.add);
      final gate = readers.openGate = Completer<void>();
      final done = player.analysis.analyze(0).last;
      await pumpEventQueue();
      readers.stream = 1;
      session.emit(
        MpvEventPropertyNode('current-tracks/audio', {
          'id': 2,
          'type': 'audio',
        }),
      );
      await pumpEventQueue();
      readers.openGate = null;
      gate.complete();
      await done;
      await pumpEventQueue();
      expect(seen.nonNulls, isEmpty);
    });

    test('and keeps it when the file is loaded again', () async {
      load(11);
      player.stream.loudnessScan.listen(seen.add);
      await player.analysis.analyze(0).last;
      await pumpEventQueue();
      expect(seen.last, ready);
      seen.clear();
      session.properties['loudness-scan-enabled'] = 'untouched';
      for (var i = 0; i < 3; i++) {
        load(11);
        await pumpEventQueue();
      }
      expect(seen, isEmpty);
      expect(session.properties['loudness-scan-enabled'], 'untouched');

      // Another file under the same path.
      readers.length = 900;
      load(11);
      await pumpEventQueue();
      expect(session.properties['loudness-scan-enabled'], 'yes');
    });

    test('nor one that could not be measured', () async {
      readers.noLoudness = 'failed';
      load(11);
      player.stream.loudnessScan.listen(seen.add);
      await player.analysis.analyze(0).last;
      await pumpEventQueue();
      expect(seen.nonNulls, isEmpty);
      expect(session.properties['loudness-scan-enabled'], 'yes');
    });
  });

  group('watch', () {
    test('null at each track, then its analysis', () async {
      final seen = <TrackAnalysis?>[];
      player.analysis.watch().listen(seen.add);
      load(11);
      await waitUntil(
        () => seen.lastOrNull?.complete ?? false,
        reason: 'the first track',
      );
      expect(seen.first, isNull);
      final until = seen.length;
      load(12);
      await waitUntil(
        () => seen.length > until && (seen.last?.complete ?? false),
        reason: 'the second track',
      );
      expect(seen[until], isNull);
    });

    test('a track analysed before it plays is complete at once', () async {
      await player.analysis.analyze(0).last;
      final measures = readers.commands('mak-track-measure').length;
      final seen = <TrackAnalysis?>[];
      player.analysis.watch().listen(seen.add);
      load(11);
      await waitUntil(
        () => seen.lastOrNull?.complete ?? false,
        reason: 'the track',
      );
      expect(readers.commands('mak-track-measure'), hasLength(measures));
    });

    test('but not when another file plays in its place', () async {
      await player.analysis.analyze(0).last;
      readers.length = 1200;
      final measures = readers.commands('mak-track-measure').length;
      final seen = <TrackAnalysis?>[];
      player.analysis.watch().listen(seen.add);
      load(11);
      await waitUntil(
        () => seen.lastOrNull?.complete ?? false,
        reason: 'the track',
      );
      expect(
        readers.commands('mak-track-measure').length,
        greaterThan(measures),
      );
    });

    test('each listener gets what it asked for', () async {
      load(11);
      final quiet = <TrackAnalysis?>[], loud = <TrackAnalysis?>[];
      player.analysis
          .watch(request: const AnalysisRequest(loudness: false))
          .listen(quiet.add);
      await waitUntil(
        () => quiet.lastOrNull?.complete ?? false,
        reason: 'the first listener',
      );
      player.analysis.watch().listen(loud.add);
      await waitUntil(
        () => loud.lastOrNull?.loudness?.integrated != null,
        reason: 'the loudness, asked for later',
      );
      expect(quiet.every((a) => a?.loudness == null), isTrue);
    });

    test('says why a stream has none', () async {
      readers.openStatus.add('unseekable');
      final seen = <TrackAnalysis?>[];
      player.analysis.watch().listen(seen.add);
      load(11);
      await waitUntil(
        () => seen.lastOrNull?.unavailable != null,
        reason: 'the reason',
      );
      expect(seen.last!.unavailable, SamplesUnavailableReason.notReopenable);
    });

    test('ends with the player', () async {
      final seen = player.analysis.watch().toList();
      await pumpEventQueue();
      await player.dispose();
      expect((await seen).first, isNull);
      await expectLater(player.analysis.watch(), emitsDone);
    });
  });
}
