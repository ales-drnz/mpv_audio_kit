// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// Network lab, the matrix: each fault, at the open or in the middle of a
// track, with what the user does while the entry waits. Every case checks
// the same rules: a network fault never moves the queue, the first error is
// not reported and the attempts count from 1, the wait ends within one
// delay of the server coming back, and the entry then plays to its end.
// Runs only with MAK_NETLAB set to the folder of the long fixtures
// (tool/netlab/fixtures.sh).

@Tags(['alone'])
// Two failed attempts take 14 s, the give-up and the loop longer.
@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '../_helpers/range_http_server.dart';
import '../_helpers/setter_test_helpers.dart';

final _lab = Platform.environment['MAK_NETLAB'];

/// One case: two entries, a.flac on [a] (the faulty server) and b.flac on
/// [b], and everything the player said.
class _Lab {
  _Lab(this.a, this.b, this.player);

  final RangeHttpServer a;
  final RangeHttpServer b;
  final Player player;
  final Stopwatch clock = Stopwatch()..start();
  final List<String> log = [];
  final List<PlayerError> errors = [];
  final List<NetworkWait> waits = [];
  final List<MpvFileEndedEvent> ended = [];

  /// Indexes the queue moved to while a wait was on.
  final List<int> movedWhileWaiting = [];
  final List<StreamSubscription<Object?>> _subs = [];

  List<NetworkError> get netErrors => errors.whereType<NetworkError>().toList();
  NetworkWait get wait => player.state.network.wait;
  int get index => player.state.playback.playlist.index;

  void _note(String s) => log.add('${clock.elapsedMilliseconds} ms  $s');

  void listen() {
    var lastIndex = -1;
    _subs.addAll([
      player.stream.playlist.listen((p) {
        if (p.index != lastIndex) {
          _note('index ${p.index}');
          if (lastIndex >= 0 &&
              player.state.network.wait.phase != NetworkWaitPhase.none) {
            movedWhileWaiting.add(p.index);
          }
          lastIndex = p.index;
        }
      }),
      player.stream.error.listen((e) {
        if (e is LogError) return;
        errors.add(e);
        _note('error $e');
      }),
      player.stream.networkWait.listen((w) {
        waits.add(w);
        _note(
          'wait ${w.phase.name} attempt ${w.attempt} cause ${w.cause?.name}',
        );
      }),
      player.stream.endFile.listen((e) {
        ended.add(e);
        _note('end-file ${e.reason.name} ${e.error}');
      }),
    ]);
  }

  String describe() =>
      'log:\n  ${log.join('\n  ')}\nserver a:\n${a.describeTimeline()}\n'
      'server b:\n${b.describeTimeline()}\nstate: index $index, wait $wait, '
      'playWhenReady ${player.state.playback.playWhenReady}, position '
      '${player.state.playback.position}';

  Future<void> until(bool Function() ok, String what, {int seconds = 60}) =>
      waitUntil(
        ok,
        timeout: Duration(seconds: seconds),
        reason: () => 'waiting for $what\n${describe()}',
      );

  /// The rules every case keeps while a network fault lasts.
  void expectHeld({int entry = 0}) {
    expect(index, entry, reason: 'the entry is kept\n${describe()}');
    expect(
      movedWhileWaiting,
      isEmpty,
      reason: 'no move while waiting\n${describe()}',
    );
    final attempts = netErrors.map((e) => e.attempt).toList();
    if (attempts.isNotEmpty) {
      expect(
        attempts.first,
        1,
        reason: 'the first error is not reported\n${describe()}',
      );
    }
    expect(
      errors.whereType<EndFileError>(),
      isEmpty,
      reason: 'a network fault is no EndFileError\n${describe()}',
    );
  }

  /// The server is back: the wait ends within the delay that was due, and
  /// the entry plays to its end.
  Future<void> expectRecovers({
    required void Function() back,
    int entry = 0,
  }) async {
    final due = wait.nextRetryAt;
    final at = DateTime.now();
    back();
    _note(
      'server back, next attempt due ${due?.difference(at).inMilliseconds} ms',
    );
    final allowed =
        (due == null ? Duration.zero : due.difference(at)) +
        const Duration(milliseconds: 2500);
    if (Platform.environment['LATE'] case final l?) {
      while (wait.phase != NetworkWaitPhase.none) { await Future<void>.delayed(const Duration(milliseconds: 1)); }
      await Future<void>.delayed(Duration(milliseconds: int.parse(l)));
    }
    await until(
      () => wait.phase == NetworkWaitPhase.none,
      'the end of the wait',
      seconds: allowed.inSeconds + 2,
    );
    final took = DateTime.now().difference(at);
    _note('wait over after ${took.inMilliseconds} ms');
    expect(
      took,
      lessThanOrEqualTo(allowed),
      reason: 'resumed late\n${describe()}',
    );
    await until(
      () => index != entry || player.state.playback.completed,
      'the entry played to its end',
    );
    expect(movedWhileWaiting, isEmpty, reason: describe());
  }

  Future<void> close() async {
    for (final s in _subs) {
      await s.cancel();
    }
    await player.dispose();
    await a.close();
    await b.close();
  }
}

void main() {
  if (_lab == null) {
    test(
      'network lab matrix',
      () {},
      skip: 'set MAK_NETLAB to the fixtures folder',
    );
    return;
  }
  runtimeSuite(() {
    late Uint8List flac;
    setUpAll(() => flac = File('$_lab/n.flac').readAsBytesSync());

    Future<_Lab> start({
      ServeMode mode = ServeMode.ranges,
      bool untimed = true,
      NetworkRecovery? recovery,
      void Function(RangeHttpServer a)? fault,
    }) async {
      final a = await RangeHttpServer.start({'a.flac': flac}, mode: mode);
      final b = await RangeHttpServer.start({'b.flac': flac});
      final player = await buildPlayer(
        configuration: const PlayerConfiguration(),
      );
      await player.setAudioNullUntimed(untimed);
      if (recovery != null) await player.setNetworkRecovery(recovery);
      final lab = _Lab(a, b, player)..listen();
      addTearDown(lab.close);
      fault?.call(a);
      return lab;
    }

    Future<void> openBoth(_Lab lab, {int index = 0}) => lab.player.openAll(
      [Media(lab.a.url('a.flac')), Media(lab.b.url('b.flac'))],
      play: true,
      index: index,
    );

    /// Cut a.flac at 40 % and keep the server down.
    void cut(RangeHttpServer a) {
      a.dropAfterBytes = (flac.length * 0.4).round();
      a.outageAfterDrop = true;
    }

    Future<void> twoAttempts(_Lab lab) =>
        lab.until(() => lab.netErrors.length >= 2, 'two failed attempts');

    group('in the middle of a track', () {
      test('two entries: held, then resumed and played on', () async {
        final lab = await start(fault: cut);
        await openBoth(lab);
        await twoAttempts(lab);
        lab.expectHeld();
        expect(
          lab.b.gets('/b.flac'),
          isEmpty,
          reason: 'nothing opened ahead\n${lab.describe()}',
        );
        await lab.expectRecovers(back: lab.a.comeBack);
        await lab.until(() => lab.index == 1, 'the next entry');
      });

      test('a single entry', () async {
        final lab = await start(fault: cut);
        await lab.player.open(Media(lab.a.url('a.flac')), play: true);
        await twoAttempts(lab);
        lab.expectHeld();
        await lab.expectRecovers(back: lab.a.comeBack);
      });

      test('the last entry', () async {
        final lab = await start();
        cut(lab.a);
        await lab.player.openAll(
          [Media(lab.b.url('b.flac')), Media(lab.a.url('a.flac'))],
          play: true,
          index: 1,
        );
        await twoAttempts(lab);
        lab.expectHeld(entry: 1);
        await lab.expectRecovers(back: lab.a.comeBack, entry: 1);
      });

      test(
        'loop file: held with no seek to the start, loops once back',
        () async {
          final lab = await start(fault: cut);
          await lab.player.setLoop(Loop.file);
          await lab.player.open(Media(lab.a.url('a.flac')), play: true);
          await twoAttempts(lab);
          lab.expectHeld();
          final fromStart = lab.a
              .gets('/a.flac')
              .where((r) => r.start == 0 && r.range != null);
          expect(
            fromStart.length,
            lessThanOrEqualTo(1),
            reason: lab.describe(),
          );
          lab.a.comeBack();
          await lab.until(
            () => lab.wait.phase == NetworkWaitPhase.none,
            'the end of the wait',
            seconds: 40,
          );
          var last = lab.player.state.playback.position;
          var wrapped = false;
          await lab.until(() {
            final now = lab.player.state.playback.position;
            if (now < last - const Duration(seconds: 5)) wrapped = true;
            last = now;
            return wrapped;
          }, 'the loop back to the start');
          expect(lab.index, 0, reason: lab.describe());
        },
      );

      test(
        'prefetch on: the next entry is not opened ahead while held',
        () async {
          final lab = await start(fault: cut);
          await lab.player.setPrefetchPlaylist(true);
          await openBoth(lab);
          await twoAttempts(lab);
          lab.expectHeld();
          expect(lab.b.gets('/b.flac'), isEmpty, reason: lab.describe());
          await lab.expectRecovers(back: lab.a.comeBack);
        },
      );

      test('HTTP 403 after the cut: opened again, it goes on from where it '
          'stopped', () async {
        final lab = await start(
          fault: (a) => a
            ..dropAfterBytes = (flac.length * 0.4).round()
            ..statusAfterDrop = 403,
        );
        await openBoth(lab);
        await twoAttempts(lab);
        lab.expectHeld();
        expect(lab.netErrors.map((e) => e.cause).toSet(), {
          NetworkCause.blocked,
        }, reason: lab.describe());
        final stopped = lab.player.state.playback.position;
        final before = lab.a.gets('/a.flac').length;
        // Those of this entry alone: the next one starts from 0, and its
        // index can come after that.
        var lowest = stopped;
        final seen = lab.player.stream.position.listen((p) => lab._note('pos $p index ${lab.index} ${lab.wait.phase.name}')); addTearDown(seen.cancel);
        addTearDown(() => print(lab.log.skip(lab.log.length > 40 ? lab.log.length - 40 : 0).join('\n')));
        final sub = lab.player.stream.position.listen((p) {
          if (!lab.ended.any((e) => e.reason == MpvEndFileReason.eof) &&
              p < lowest) {
            lowest = p;
          }
        });
        addTearDown(sub.cancel);
        await lab.expectRecovers(back: lab.a.comeBack);
        final after = lab.a.gets('/a.flac').skip(before).toList();
        expect(
          after.first.start,
          0,
          reason: 'a new open of the URL\n${lab.describe()}',
        );
        // The rest plays at once, often with no position told: what it read
        // says where it went on.
        expect(
          after.last.start,
          greaterThan(flac.length * 0.3),
          reason: 'read from where it stopped\n${lab.describe()}',
        );
        expect(
          lowest,
          greaterThan(stopped - const Duration(seconds: 2)),
          reason:
              'it went on from ${stopped.inMilliseconds} ms, not from '
              'the start\n${lab.describe()}',
        );
      });

      test('HTTP 404 after the cut: the next entry, with no wait', () async {
        final lab = await start(
          fault: (a) => a
            ..dropAfterBytes = (flac.length * 0.4).round()
            ..statusAfterDrop = 404,
        );
        await openBoth(lab);
        await lab.until(() => lab.index == 1, 'the next entry');
        expect(lab.netErrors, isEmpty, reason: lab.describe());
        expect(
          lab.waits.where((w) => w.phase == NetworkWaitPhase.waiting),
          isEmpty,
          reason: lab.describe(),
        );
      });

      test(
        'HTTP 503 with Retry-After 9 after the cut: no attempt sooner',
        () async {
          final lab = await start(
            fault: (a) => a
              ..dropAfterBytes = (flac.length * 0.4).round()
              ..statusAfterDrop = 503
              ..retryAfter = '9',
          );
          await openBoth(lab);
          await lab.until(
            () => lab.wait.phase == NetworkWaitPhase.waiting,
            'the wait',
          );
          final requests = lab.a.gets('/a.flac').length;
          final at = DateTime.now();
          await lab.until(
            () => lab.a.gets('/a.flac').length > requests,
            'the next attempt',
            seconds: 20,
          );
          final took = DateTime.now().difference(at);
          expect(lab.wait.cause, NetworkCause.server, reason: lab.describe());
          expect(
            took,
            greaterThan(const Duration(milliseconds: 8000)),
            reason:
                'the attempt came after ${took.inMilliseconds} ms\n'
                '${lab.describe()}',
          );
          lab.expectHeld();
          await lab.expectRecovers(back: lab.a.comeBack);
        },
      );

      test('a pause stops the attempts; play() tries at once', () async {
        final lab = await start(fault: cut);
        await openBoth(lab);
        await lab.until(
          () => lab.wait.phase == NetworkWaitPhase.waiting,
          'the wait',
        );
        await lab.player.pause();
        final before = lab.a.refused;
        await expectStays(
          () => lab.a.refused,
          equals(before),
          window: const Duration(seconds: 5),
          reason: 'no attempt while paused\n${lab.describe()}',
        );
        lab.a.comeBack();
        final at = DateTime.now();
        await lab.player.play();
        await lab.until(
          () => lab.wait.phase == NetworkWaitPhase.none,
          'the end of the wait',
          seconds: 5,
        );
        expect(
          DateTime.now().difference(at),
          lessThan(const Duration(seconds: 2)),
          reason: lab.describe(),
        );
      });

      test('next() during the wait plays the next entry', () async {
        final lab = await start(fault: cut);
        await openBoth(lab);
        await twoAttempts(lab);
        await lab.player.next();
        await lab.until(
          () => lab.index == 1 && lab.wait.phase == NetworkWaitPhase.none,
          'entry 1',
        );
        await lab.until(() => lab.b.gets('/b.flac').isNotEmpty, 'b opened');
      });

      test('a seek during the wait reads from the target once back', () async {
        final lab = await start(fault: cut);
        await openBoth(lab);
        await twoAttempts(lab);
        lab.expectHeld();
        lab.a.comeBack();
        await lab.player.seek(const Duration(seconds: 10));
        await lab.until(
          () => lab.a.gets('/a.flac').length >= 2,
          'the read from the target',
          seconds: 10,
        );
        expect(
          lab.a.gets('/a.flac')[1].start,
          lessThan((flac.length * 0.4).round()),
          reason: 'read from the target\n${lab.describe()}',
        );
        expect(lab.movedWhileWaiting, isEmpty, reason: lab.describe());
      });

      test('give-up: paused on the entry, retry() plays it', () async {
        final lab = await start(
          fault: cut,
          recovery: const NetworkRecovery(giveUpAfter: Duration(seconds: 8)),
        );
        await openBoth(lab);
        await lab.until(
          () => lab.wait.phase == NetworkWaitPhase.givenUp,
          'the give-up',
          seconds: 30,
        );
        lab.expectHeld();
        expect(
          lab.player.state.playback.playWhenReady,
          isFalse,
          reason: lab.describe(),
        );
        expect(lab.netErrors.last.givenUp, isTrue, reason: lab.describe());
        lab.a.comeBack();
        await lab.player.retry();
        await lab.until(
          () => lab.wait.phase == NetworkWaitPhase.none,
          'the end of the wait',
          seconds: 5,
        );
        // As documented, retry() keeps the play intent, which the give-up
        // dropped: play() goes on.
        await lab.player.play();
        await lab.until(
          () => lab.index == 1 || lab.player.state.playback.completed,
          'the end of a.flac',
        );
      });

      test('recovery off: the queue moves on, as up to 0.8', () async {
        final lab = await start(fault: cut, recovery: NetworkRecovery.off);
        await openBoth(lab);
        // FFmpeg tries each of its four resumes four more times, 55 s in all.
        await lab.until(() => lab.index == 1, 'the next entry', seconds: 100);
        expect(lab.netErrors, isEmpty, reason: lab.describe());
      });

      test('a host that drops the packets after the cut', () async {
        final lab = await start(
          fault: (a) {
            a.dropAfterBytes = (flac.length * 0.4).round();
            a.blackholeAfterDrop = true;
          },
        );
        await lab.player.setRawProperty('network-timeout', '3');
        await openBoth(lab);
        await twoAttempts(lab);
        lab.expectHeld();
        await lab.expectRecovers(back: lab.a.comeBack);
      });

      for (final mode in [ServeMode.noRanges, ServeMode.chunked]) {
        test(
          '${mode.name} server: gives up at once, it cannot resume',
          () async {
            final lab = await start(mode: mode, fault: cut);
            await openBoth(lab);
            await lab.until(
              () =>
                  lab.wait.phase == NetworkWaitPhase.givenUp || lab.index == 1,
              'the give-up',
              seconds: 30,
            );
            lab.expectHeld();
            expect(
              lab.wait.phase,
              NetworkWaitPhase.givenUp,
              reason: lab.describe(),
            );
          },
        );
      }

      test(
        'timed play: a short outage inside the cache never stalls',
        () async {
          // About 4x real time, so the cache runs ahead; down for 3 s.
          final lab = await start(untimed: false);
          lab.a.bytesPerSecond = flac.length ~/ 15;
          await openBoth(lab);
          await lab.until(
            () =>
                lab.player.state.playback.position > const Duration(seconds: 5),
            '5 s played',
          );
          final stalls = <bool>[];
          final sub = lab.player.stream.buffering.listen(stalls.add);
          addTearDown(sub.cancel);
          lab.a.goDown(const Duration(seconds: 3));
          await lab.a.closeOpenConnections();
          await expectStays(
            () => stalls.where((b) => b),
            isEmpty,
            window: const Duration(seconds: 8),
            reason: 'stalled\n${lab.describe()}',
          );
          lab.expectHeld();
          expect(
            lab.netErrors,
            isEmpty,
            reason: 'a blip stays silent\n${lab.describe()}',
          );
        },
      );
    });

    // A seek past what was read is a new request. Some demuxers make it in
    // the seek, MP4 in its next read, some read on to the place: whichever
    // it is, the entry is kept, and plays from there once the server is
    // back. The old connection closes with the network, or looks alive, as
    // on a phone: then the request fails at once.
    group('a seek past what was read, with the server away', () {
      const target = Duration(seconds: 45);

      Future<void> seekAway(String name, {required bool alive}) async {
        final bytes = File('$_lab/$name').readAsBytesSync();
        final a = await RangeHttpServer.start({
          name: bytes,
        }, bytesPerSecond: bytes.length ~/ 10);
        final b = await RangeHttpServer.start({'b.flac': flac});
        final player = await buildPlayer(
          configuration: const PlayerConfiguration(),
        );
        final lab = _Lab(a, b, player)..listen();
        try {
          await player.setAudioNullUntimed(false);
          await player.openAll([
            Media(a.url(name)),
            Media(b.url('b.flac')),
          ], play: true);
          await lab.until(
            () => player.state.playback.position > const Duration(seconds: 1),
            '$name plays',
          );
          a.goDown(const Duration(hours: 1));
          if (!alive) await a.closeOpenConnections();
          await player.seek(target);
          // Past FFmpeg's own tries (1, 3 and 7 s) and into the player's,
          // unless the old connection carries the track to the place.
          bool played() =>
              player.state.playback.position >
              target + const Duration(seconds: 1);
          await lab.until(
            () => lab.netErrors.isNotEmpty || lab.index != 0 || played(),
            '$name: a failed attempt, or the seek played',
            seconds: 30,
          );
          lab.expectHeld();
          a.comeBack();
          await lab.until(
            () => lab.wait.phase == NetworkWaitPhase.none && played(),
            '$name plays from the seek',
            seconds: 30,
          );
          lab.expectHeld();
        } finally {
          await lab.close();
        }
      }

      const names = [
        'n.aac',
        'n.flac',
        'n.m4a',
        'n_frag.m4a',
        'n.mka',
        'n.mp3',
        'n.ogg',
        'n.opus',
        'n.wav',
        'n.webm',
      ];
      for (final alive in [false, true]) {
        test('the old connection ${alive ? 'looks alive' : 'closed'}, '
            'each format', () async {
          // At the same time: they wait most of it.
          final failed = <String>[];
          await Future.wait([
            for (final name in names)
              seekAway(name, alive: alive).catchError((Object e) {
                failed.add('$name: $e');
              }),
          ]);
          expect(failed, isEmpty);
        }, timeout: const Timeout(Duration(minutes: 2)));
      }
    });

    group('at the open', () {
      Future<void> heldThenBack(
        _Lab lab,
        FutureOr<void> Function() back, {
        NetworkCause cause = NetworkCause.network,
      }) async {
        await openBoth(lab);
        await twoAttempts(lab);
        lab.expectHeld();
        expect(lab.wait.cause, cause, reason: lab.describe());
        expect(
          lab.b.gets('/b.flac'),
          isEmpty,
          reason: 'nothing opened next\n${lab.describe()}',
        );
        await lab.expectRecovers(back: () => back());
      }

      test('connection refused', () async {
        final lab = await start();
        await lab.a.stopListening();
        await heldThenBack(lab, lab.a.listenAgain);
      });

      test('connection closed at once', () async {
        final lab = await start(
          fault: (a) => a.goDown(const Duration(hours: 1)),
        );
        await heldThenBack(lab, lab.a.comeBack);
      });

      test('a connection closed before the answer', () async {
        final lab = await start(fault: (a) => a.blackhole = true);
        // The request is in, unanswered, and the connection closes: as a
        // proxy or a network that goes away while the server thinks.
        var closing = true;
        unawaited(() async {
          while (closing) {
            await Future<void>.delayed(const Duration(milliseconds: 700));
            await lab.a.closeOpenConnections();
          }
        }());
        addTearDown(() => closing = false);
        await heldThenBack(lab, () {
          closing = false;
          lab.a.comeBack();
        });
      });

      test('a cut while the file is probed', () async {
        final lab = await start(
          fault: (a) => a
            ..cutAtOffset = 3000
            ..outageAfterDrop = true,
        );
        await heldThenBack(lab, lab.a.comeBack);
      });

      /// The lowest position past 0 the playback of a.flac reports from now
      /// on: the next entry, which plays from its start, does not count.
      Duration Function() lowestFromNow(_Lab lab) {
        Duration? lowest;
        final sub = lab.player.stream.position.listen((p) {
          if (lab.index != 0) return;
          if (p > Duration.zero && (lowest == null || p < lowest!)) {
            lowest = p;
          }
        });
        addTearDown(sub.cancel);
        return () => lowest ?? Duration.zero;
      }

      test(
        'a seek while it waits to open plays from there once back',
        () async {
          final lab = await start(
            fault: (a) => a.goDown(const Duration(hours: 1)),
          );
          await openBoth(lab);
          await twoAttempts(lab);
          lab.expectHeld();
          final lowest = lowestFromNow(lab);
          // Nothing is loaded: the seek is the wait's, and opens from there.
          await lab.player.seek(const Duration(seconds: 30));
          await lab.expectRecovers(back: lab.a.comeBack);
          expect(
            lowest(),
            greaterThan(const Duration(milliseconds: 29500)),
            reason: 'it played from the seek, not the start\n${lab.describe()}',
          );
        },
      );

      test('a seek while the file opens plays from there', () async {
        final answer = Completer<void>();
        final lab = await start(fault: (a) => a.hold = answer.future);
        await openBoth(lab);
        await lab.until(() => lab.a.gets('/a.flac').isNotEmpty, 'the GET');
        final lowest = lowestFromNow(lab);
        // The file opens: the core keeps the seek for the start of its
        // playback instead of refusing it.
        await lab.player.seek(const Duration(seconds: 30));
        lab.a.hold = null;
        answer.complete();
        await lab.until(
          () => lab.index == 1 || lab.player.state.playback.completed,
          'the entry played to its end',
        );
        expect(
          lowest(),
          greaterThan(const Duration(milliseconds: 29500)),
          reason: 'it played from the seek, not the start\n${lab.describe()}',
        );
      });

      test('a host that drops the packets', () async {
        final lab = await start(fault: (a) => a.blackhole = true);
        await lab.player.setRawProperty('network-timeout', '3');
        await heldThenBack(lab, lab.a.comeBack);
      });

      for (final (status, cause) in [
        (429, NetworkCause.network),
        (500, NetworkCause.server),
        (502, NetworkCause.server),
        (503, NetworkCause.server),
        (401, NetworkCause.blocked),
        (403, NetworkCause.blocked),
      ]) {
        test('HTTP $status', () async {
          final lab = await start(
            fault: (a) =>
                a.statuses['a.flac'] = List.filled(50, status, growable: true),
          );
          await heldThenBack(lab, () => lab.a.statuses.clear(), cause: cause);
        });
      }

      test('HTTP 503 with Retry-After, three times', () async {
        final lab = await start(
          fault: (a) {
            a.statuses['a.flac'] = [503, 503, 503];
            a.retryAfter = '1';
          },
        );
        await openBoth(lab);
        await lab.until(
          () => lab.a.gets('/a.flac').length >= 4,
          'the fourth GET',
        );
        final fourth = lab.a.gets('/a.flac')[3].at;
        final b = lab.b.gets('/b.flac');
        expect(
          b.isEmpty || b.first.at.isAfter(fourth),
          isTrue,
          reason: lab.describe(),
        );
        expect(lab.movedWhileWaiting, isEmpty, reason: lab.describe());
      });

      test('HTTP 503 with Retry-After 9: no request sooner', () async {
        final lab = await start(
          fault: (a) => a
            ..statuses['a.flac'] = [503]
            ..retryAfter = '9',
        );
        await openBoth(lab);
        await lab.until(
          () => lab.a.gets('/a.flac').length >= 2,
          'the second GET',
          seconds: 20,
        );
        final gets = lab.a.gets('/a.flac');
        final gap = gets[1].at.difference(gets[0].at);
        expect(
          gap,
          greaterThan(const Duration(milliseconds: 8000)),
          reason:
              'the second GET came after ${gap.inMilliseconds} ms\n'
              '${lab.describe()}',
        );
        lab.expectHeld();
      });

      test('a captive portal', () async {
        final lab = await start(fault: (a) => a.captive.add('a.flac'));
        await heldThenBack(
          lab,
          () => lab.a.captive.clear(),
          cause: NetworkCause.blocked,
        );
      });

      test('a name that does not resolve', () async {
        final lab = await start(
          recovery: const NetworkRecovery(giveUpAfter: Duration(seconds: 6)),
        );
        await lab.player.openAll([
          const Media('http://netlab.invalid/a.flac'),
          Media(lab.b.url('b.flac')),
        ], play: true);
        await lab.until(
          () => lab.wait.phase == NetworkWaitPhase.givenUp,
          'the give-up',
          seconds: 30,
        );
        lab.expectHeld();
        expect(lab.wait.cause, NetworkCause.network, reason: lab.describe());
      });

      test('a 404 moves on at once, with no NetworkError', () async {
        final lab = await start();
        await lab.player.openAll([
          Media(lab.a.url('missing.flac')),
          Media(lab.b.url('b.flac')),
        ], play: true);
        await lab.until(() => lab.index == 1, 'the next entry', seconds: 10);
        expect(lab.netErrors, isEmpty, reason: lab.describe());
        expect(
          lab.errors.whereType<EndFileError>(),
          isNotEmpty,
          reason: lab.describe(),
        );
      });
    });
  });
}
