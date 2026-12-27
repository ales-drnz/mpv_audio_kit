// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The filter tap's active list and poll against a fake mpv, with no libmpv
// loaded.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/src/dsp/filter_tap_pipeline.dart';
import 'package:mpv_audio_kit/src/dsp/poll_loop.dart';

import '../../_helpers/wait_until.dart';

void main() {
  test('analyzer-taps follows the listened labels', () async {
    final sets = <String>[];
    final p = FilterTapPipeline(
      asyncGet: (name, format) async => (-10, null),
      asyncSet: (name, value) async {
        sets.add('$name=$value');
        return 0;
      },
      pollInterval: const Duration(milliseconds: 5),
    );
    final pre = p.tapPre('aek_equalizer_0').listen((_) {});
    final pre2 = p.tapPre('aek_equalizer_0').listen((_) {});
    final post = p.tapPost('aek_equalizer_0').listen((_) {});
    final other = p.tapPost('aek_volume_0').listen((_) {});
    expect(sets, [
      'analyzer-taps=aek_equalizer_0',
      'analyzer-taps=aek_equalizer_0,aek_volume_0',
    ]);
    sets.clear();
    await pre.cancel();
    expect(sets, isEmpty, reason: 'a second pre listener is left');
    await pre2.cancel();
    await other.cancel();
    expect(sets, ['analyzer-taps=aek_equalizer_0']);
    await post.cancel();
    expect(sets.last, 'analyzer-taps=');
    await p.dispose();
  });

  test('dispose finishes with a paused listener', () async {
    final p = FilterTapPipeline(
      asyncGet: (name, format) async => (-10, null),
      asyncSet: (name, value) async => 0,
      pollInterval: const Duration(milliseconds: 5),
    );
    final done = Completer<void>();
    final sub = p
        .tapPost('aek_equalizer_0')
        .listen((_) {}, onDone: done.complete);
    sub.pause();
    // A paused listener takes the done only when it resumes: waiting for
    // it would hold the player's dispose, and its quit, forever.
    await p.dispose().timeout(const Duration(seconds: 1));
    expect(done.isCompleted, isFalse);
    sub.resume();
    await done.future.timeout(const Duration(seconds: 1));
    await sub.cancel();
  });

  test('a slice the playback position moved is emitted', () async {
    // The chain writes the ring once per decoded frame (about 104 ms with
    // a FLAC), while the slice follows the playback position: `seq` stays
    // the same over several polls whose `pts_ns` moved on.
    var ptsNs = 1000000000;
    Map<String, Object?> node() => {
      'aek_equalizer_0': {
        'post': {
          'seq': 7,
          'pts_ns': ptsNs,
          'sample_rate': 48000,
          'channels': 2,
          'samples': Uint8List(64),
        },
      },
    };
    final p = FilterTapPipeline(
      asyncGet: (name, format) async => (0, node()),
      asyncSet: (name, value) async => 0,
      pollInterval: const Duration(milliseconds: 5),
    );
    final got = <Duration>[];
    final sub = p
        .tapPost('aek_equalizer_0')
        .listen((f) => got.add(f.timestamp));
    Future<void> polls() =>
        Future<void>.delayed(const Duration(milliseconds: 40));
    await polls();
    expect(got, hasLength(1), reason: 'an unchanged slice is emitted once');
    for (var i = 0; i < 2; i++) {
      ptsNs += 33000000;
      await polls();
    }
    expect(got, [
      const Duration(microseconds: 1000000),
      const Duration(microseconds: 1033000),
      const Duration(microseconds: 1066000),
    ]);
    await sub.cancel();
    await p.dispose();
  });

  testWidgets('no read while the core is idle, the poll comes back after', (
    tester,
  ) async {
    // On the clock of the test: on a loaded machine the reads that count
    // here came at any time.
    // Paused or stopped, the ring and the playback position stand
    // still. A new listener still gets one read, the slice held now.
    var gets = 0;
    final p = FilterTapPipeline(
      asyncGet: (name, format) async {
        gets++;
        return (-10, null);
      },
      asyncSet: (name, value) async => 0,
      pollInterval: const Duration(milliseconds: 5),
    )..setIdle(true);
    final sub = p.tapPost('aek_idle_0').listen((_) {});
    // The labels are a static of the isolate: a failure must not leave
    // this one to the tests that follow.
    addTearDown(() async {
      await sub.cancel();
      await p.dispose();
    });
    await tester.pump(const Duration(milliseconds: 60));
    expect(gets, 1, reason: 'one read for the new listener, then none');
    p.setIdle(false);
    await tester.pump(const Duration(milliseconds: 60));
    expect(gets, greaterThan(3), reason: 'it polls again');
    // It rests: the reads of restAfter that find nothing new are the last.
    gets = 0;
    p.setIdle(true);
    await tester.pump(PollLoop.restAfter * 2);
    expect(gets, PollLoop.restAfter.inMilliseconds ~/ 5);
    gets = 0;
    await tester.pump(const Duration(milliseconds: 60));
    expect(gets, 0, reason: 'idle, it read $gets times');
  });

  test('idle, it reads on while the end of the track plays', () async {
    // With gapless audio the core is idle once the last track is decoded:
    // the position still walks to its end.
    var end = 0;
    final p = FilterTapPipeline(
      asyncGet: (name, format) async => (
        0,
        {
          'aek_tail_0': {
            'pre': {
              'seq': 7,
              'pts_ns': (end < 60 ? ++end : end) * 10000000,
              'sample_rate': 48000,
              'channels': 1,
              'samples': Uint8List(64),
            },
          },
        },
      ),
      asyncSet: (name, value) async => 0,
      pollInterval: const Duration(milliseconds: 5),
    );
    final got = <Duration>[];
    final sub = p.tapPre('aek_tail_0').listen((f) => got.add(f.timestamp));
    addTearDown(() async {
      await sub.cancel();
      await p.dispose();
    });
    await waitUntil(() => got.length > 2, reason: 'it polls while playing');
    p.setIdle(true);
    await waitUntil(() => end == 60, reason: 'the end was never read');
    await pumpEventQueue();
    expect(got.last, const Duration(milliseconds: 600));
  });

  group('the poll keeps up with the rate of the stage', () {
    // A read returns the latest 4096 samples per channel, 21 ms at
    // 192 kHz: what plays between two reads further apart than that is
    // never seen. The timers are the test's own: each tick lets the period
    // the pipeline asked for go by, and the slice ends at that time.
    var now = Duration.zero;
    var period = Duration.zero;
    void Function()? tick;
    var rates = <String, int>{};
    var speed = 1.0;
    late List<Duration> stamps;
    late FilterTapPipeline pipeline;

    Future<void> settle() => pumpEventQueue();

    Future<void> listening(Future<void> Function() body) async {
      now = const Duration(seconds: 1);
      tick = null;
      addTearDown(() => speed = 1.0);
      stamps = [];
      await runZoned(
        () async {
          final p = FilterTapPipeline(
            asyncGet: (name, format) async => (
              0,
              {
                for (final MapEntry(key: label, value: rate) in rates.entries)
                  label: {
                    'pre': {
                      'seq': 7,
                      'pts_ns': now.inMicroseconds * 1000,
                      'sample_rate': rate,
                      'channels': 2,
                      'samples': Uint8List(64),
                    },
                  },
              },
            ),
            asyncSet: (name, value) async => 0,
          );
          pipeline = p..setSpeed(speed);
          final subs = [
            for (final label in ['aek_equalizer_0', 'aek_volume_0'])
              p
                  .tapPre(label)
                  .listen(
                    label == 'aek_equalizer_0'
                        ? (f) => stamps.add(f.timestamp)
                        : (_) {},
                  ),
          ];
          // The labels are a static of the isolate: a failure must not
          // leave these to the tests that follow.
          addTearDown(() async {
            for (final sub in subs) {
              await sub.cancel();
            }
            await p.dispose();
          });
          await settle();
          await body();
          for (final sub in subs) {
            await sub.cancel();
          }
          expect(tick, isNull, reason: 'the timer outlives its listeners');
        },
        zoneSpecification: ZoneSpecification(
          createPeriodicTimer: (self, parent, zone, every, f) {
            period = every;
            final timer = _HandTimer(() => tick = null);
            tick = () => f(timer);
            return timer;
          },
        ),
      );
    }

    Future<void> ticks(int n) async {
      for (var i = 0; i < n; i++) {
        // The position moves by the speed, the timer does not.
        now += period * speed;
        tick!();
        await settle();
      }
    }

    for (final rate in [44100, 96000, 176400, 192000, 352800, 384000]) {
      test('$rate Hz: each slice meets the one before', () async {
        rates = {'aek_equalizer_0': rate};
        await listening(() => ticks(20));
        expect(stamps, hasLength(21));
        final slice = Duration(microseconds: 4096 * 1000000 ~/ rate);
        for (var i = 1; i < stamps.length; i++) {
          expect(stamps[i] - stamps[i - 1], lessThan(slice), reason: '$i');
        }
        // And no more reads than that takes.
        expect(period, greaterThan(slice * (rate <= 48000 ? 0.3 : 0.6)));
      });
    }

    for (final (rate, times) in [
      (44100, 4.0),
      (48000, 3.0),
      (96000, 2.0),
      (192000, 2.0),
    ]) {
      test('$rate Hz at ${times}x: each slice meets the one before', () async {
        rates = {'aek_equalizer_0': rate};
        speed = times;
        await listening(() => ticks(20));
        expect(stamps, hasLength(21));
        final slice = Duration(microseconds: 4096 * 1000000 ~/ rate);
        for (var i = 1; i < stamps.length; i++) {
          expect(stamps[i] - stamps[i - 1], lessThan(slice), reason: '$i');
        }
        expect(period * times, greaterThan(slice * 0.6));
      });
    }

    test('a speed set while it plays counts at once', () async {
      rates = {'aek_equalizer_0': 96000};
      await listening(() async {
        await ticks(3);
        expect(period, const Duration(milliseconds: 32));
        pipeline.setSpeed(2);
        expect(period, const Duration(milliseconds: 16));
        pipeline.setSpeed(0.5);
        expect(period, const Duration(milliseconds: 33));
      });
    });

    test('the highest rate of the tapped stages counts', () async {
      rates = {'aek_equalizer_0': 192000, 'aek_volume_0': 48000};
      await listening(() => ticks(3));
      expect(period, const Duration(milliseconds: 16));
    });

    test('a lower rate slows the reads down again', () async {
      rates = {'aek_equalizer_0': 192000};
      await listening(() async {
        await ticks(3);
        expect(period, const Duration(milliseconds: 16));
        rates = {'aek_equalizer_0': 44100};
        await ticks(3);
        expect(period, const Duration(milliseconds: 33));
      });
    });

    test('a rate out of any sense does not poll without a pause', () async {
      rates = {'aek_equalizer_0': 100000000};
      await listening(() => ticks(3));
      expect(period, const Duration(milliseconds: 8));
    });
  });

  group('two players', () {
    // analyzer-taps is a static of the libmpv process: each player writes
    // it through its own core, and a write replaces the whole list.
    final sets = <String>[];
    FilterTapPipeline player(String who, {Future<int>? reply}) =>
        FilterTapPipeline(
          asyncGet: (name, format) async => (-10, null),
          asyncSet: (name, value) {
            sets.add('$who $value');
            return reply ?? Future.value(0);
          },
          pollInterval: const Duration(milliseconds: 5),
        );
    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 5));

    setUp(sets.clear);

    test('one player keeps its taps when another taps or goes', () async {
      final a = player('A');
      final b = player('B');
      final eq = a.tapPre('aek_equalizer_0').listen((_) {});
      await settle();
      final bass = b.tapPost('aek_bass_0').listen((_) {});
      await settle();
      expect(sets.last, 'B aek_equalizer_0,aek_bass_0');
      // B goes with its listener still attached.
      await b.dispose();
      await settle();
      expect(sets.last, 'B aek_equalizer_0');
      await bass.cancel();
      await eq.cancel();
      await settle();
      expect(sets.last, 'A ');
      await a.dispose();
      await settle();
      expect(sets.last, 'A ', reason: 'nothing left to write');
    });

    for (final (how, failure) in [
      ('mpv refuses', () => Future.value(-1)),
      (
        'the core closes on',
        () => Future<int>.error(StateError('the player is disposed')),
      ),
    ]) {
      test('a write $how is not taken as written', () async {
        // A's write of the list fails: the process still has the list from
        // before. B then listens to the same label, and must write it.
        final a = FilterTapPipeline(
          asyncGet: (name, format) async => (-10, null),
          asyncSet: (name, value) {
            sets.add('A $value');
            return failure();
          },
          pollInterval: const Duration(milliseconds: 5),
        );
        final b = player('B');
        final eq = a.tapPre('aek_equalizer_0').listen((_) {});
        await settle();
        expect(sets, ['A aek_equalizer_0']);
        final same = b.tapPost('aek_equalizer_0').listen((_) {});
        await settle();
        expect(sets.last, 'B aek_equalizer_0');
        await eq.cancel();
        await same.cancel();
        await settle();
        expect(sets.last, 'B ');
        await a.dispose();
        await b.dispose();
        await settle();
        expect(sets.last, 'B ', reason: 'nothing left to write');
      });
    }

    test('a write joins the core already writing', () async {
      // A's core is busy (an audio output opening): B's list must not
      // land before A's.
      final reply = Completer<int>();
      final a = player('A', reply: reply.future);
      final b = player('B');
      final eq = a.tapPre('aek_equalizer_0').listen((_) {});
      final bass = b.tapPost('aek_bass_0').listen((_) {});
      expect(sets, ['A aek_equalizer_0', 'A aek_equalizer_0,aek_bass_0']);
      reply.complete(0);
      await settle();
      await bass.cancel();
      expect(sets.last, 'B aek_equalizer_0');
      await eq.cancel();
      await a.dispose();
      await b.dispose();
      await settle();
      expect(sets.last, 'A ');
    });
  });
}

/// A periodic timer the test ticks by hand.
class _HandTimer implements Timer {
  _HandTimer(this._onCancel);

  final void Function() _onCancel;

  @override
  bool isActive = true;

  @override
  int get tick => 0;

  @override
  void cancel() {
    if (isActive) _onCancel();
    isActive = false;
  }
}
