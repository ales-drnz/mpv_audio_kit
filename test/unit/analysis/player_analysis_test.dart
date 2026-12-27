// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// player.analysis on a core in memory, which answers the commands of the
// track reader: what the player asks, in which order, and what it does when
// a listener leaves, a track goes or the player is disposed.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/internals/core_events.dart';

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

  /// Held answers of the measure, while it is set.
  Completer<void>? gate;

  List<Map<String, Object?>> playlist = [
    {'id': 11, 'filename': '/a.flac', 'current': true, 'playing': true},
    {'id': 12, 'filename': '/b.flac'},
    {'id': 13, 'filename': '/c.flac'},
  ];

  final Map<int, int> measured = {};
  final Set<int> open = {};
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
    if (args.first == 'mak-track-open') return (0, _opened(args));
    final id = int.parse(args[1]);
    if (args.first == 'mak-track-close') {
      open.remove(id);
      return (0, null);
    }
    await gate?.future;
    if (!open.contains(id)) return (0, {'status': 'closed'});
    return (
      0,
      switch (args.first) {
        'mak-track-read' => _read(int.parse(args[2]), int.parse(args[3])),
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
    final entry = int.parse(args[2]);
    open.add(++_last);
    return {
      'status': 'ok',
      'id': _last,
      'entry': entry == 0 ? 11 : entry,
      'stream': 0,
      'rate': 1000,
      'channels': 1,
      'offset': offset,
      'duration': length / 1000,
      'seeks': seeks,
    };
  }

  Map<String, Object?> _read(int first, int count) {
    final n = (length - first).clamp(0, count);
    return {
      'status': 'ok',
      'count': n,
      'silent': 0,
      'end': n < count,
      'data': _floats([for (var i = 0; i < n; i++) (first + i).toDouble()]),
    };
  }

  Map<String, Object?> _bins(List<int> a) {
    final [first, perBin, bins] = a;
    final got = [
      for (var i = 0; i < bins; i++)
        if (first + i * perBin < length) (first + i * perBin).toDouble(),
    ];
    return {
      'status': 'ok',
      'min': _floats(got),
      'max': _floats(got),
      'rms': _floats(got),
    };
  }

  Map<String, Object?> _measure(int id, BigInt until, String loudness) {
    final at = measured[id] = ((measured[id] ?? 0) + step).clamp(0, length);
    final end = at == length;
    return {
      'status': 'ok',
      'samples': at,
      'base': 256,
      'end': end,
      if (end) 'silences': _int64s([0, 200, 900, 1000]),
      if (end) 'energy': _floats([0, 0.5]),
      if (end && loudness == 'yes') ...{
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
    session
      ..startFile(id)
      ..emit(MpvEventFileLoaded(path: '/$id.flac'));
  }

  group('openTrack', () {
    test('reads the track that plays, sample by sample', () async {
      readers.offset = 500;
      final track = await player.analysis.openTrack();
      expect(readers.commands('mak-track-open'), ['yes 0 ']);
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
      expect(readers.commands('mak-track-open'), ['no 13 ']);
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
        'yes 12 https://example.com/1',
        'yes 12 https://example.com/1',
        'yes 12 https://example.com/2',
      ]);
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
