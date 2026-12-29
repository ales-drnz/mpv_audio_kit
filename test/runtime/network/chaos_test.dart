// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// Chaos of the network recovery: random user calls (play, pause, seek,
// next, previous, jump, stop, open, retry, clearPlaylist, add, remove,
// setLoop, setNetworkRecovery) mixed with random faults of the server
// (cuts, down times, a black hole, a 503), from a seed, on a playlist of
// four network entries. After each step it checks:
// - a network fault never ends an entry (an end with a read error) nor
//   moves the playlist, while the recovery is on;
// - a player with no entry has no wait;
// - the player raises nothing unhandled;
// and every few steps it heals the network and plays: the wait ends and
// the playback goes on. After dispose no timer of the recovery is left.
//
// Runs only with MAK_CHAOS (seconds, 3600 for the hour of the plan) and
// MAK_NETLAB (the fixtures of tool/netlab/fixtures.sh). MAK_CHAOS_SEED
// repeats a run; the seed is printed. MAK_NETLAB_LOG writes the steps,
// the waits and the events of the server of a failure to <prefix>-chaos.log.

@TestOn('linux')
library;

import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/internals/transport/recovery_machine.dart';

import '../../_helpers/range_http_server.dart';
import '../../_helpers/setter_test_helpers.dart';

final _lab = Platform.environment['MAK_NETLAB'];
final _chaos = Platform.environment['MAK_CHAOS'];

const _files = ['n.flac', 'n.mp3', 'n.opus', 'n.m4a'];
const _on = NetworkRecovery(giveUpAfter: Duration(seconds: 40));

void main() {
  if (_lab == null || _chaos == null) {
    test(
      'network chaos',
      () {},
      skip: 'set MAK_CHAOS (seconds) and MAK_NETLAB (fixtures)',
    );
    return;
  }
  final seconds = int.tryParse(_chaos!) ?? 3600;
  final seed =
      int.tryParse(Platform.environment['MAK_CHAOS_SEED'] ?? '') ??
      DateTime.now().microsecondsSinceEpoch & 0x7fffffff;

  runtimeSuite(() {
    test('$seconds s of random calls and faults, seed $seed', () async {
      // ignore: avoid_print
      print('chaos seed $seed (MAK_CHAOS_SEED=$seed repeats it)');
      final rng = Random(seed);

      // The timers of the recovery that are alive.
      var live = 0;
      recoveryTimer = (delay, fire) {
        live++;
        var done = false;
        final cancel = defaultRecoveryTimer(delay, () {
          if (!done) live--;
          done = true;
          fire();
        });
        return () {
          if (!done) live--;
          done = true;
          cancel();
        };
      };
      addTearDown(() => recoveryTimer = defaultRecoveryTimer);

      final server = await RangeHttpServer.start({
        for (final f in _files) f: File('$_lab/$f').readAsBytesSync(),
      }, bytesPerSecond: 300 * 1024);
      final medias = [for (final f in _files) Media(server.url(f))];
      final player = await buildPlayer(
        configuration: const PlayerConfiguration(),
      );

      final clock = Stopwatch()..start();
      final recent = <String>[];
      void note(String line) {
        recent.add('${clock.elapsedMilliseconds} $line');
        if (recent.length > 3000) recent.removeRange(0, 1000);
      }

      final violations = <String>[];
      // What led to each violation: the events and the requests before it.
      final snapshots = <String>[];
      final refused = <String>[];
      var offSinceHeal = false;
      var lastMove = Duration.zero;
      int index() => player.state.playback.playlist.index;
      NetworkWait wait() => player.state.network.wait;
      String state() =>
          'index ${index()} of ${player.state.playback.playlist.items.length}'
          ', playing ${player.state.playback.playing}'
          ', position ${player.state.playback.position}, ${wait()}';
      void violation(String what) {
        final line = '${clock.elapsed}: $what; ${state()}';
        note('VIOLATION $line');
        violations.add(line);
        final served = server.timeline.reversed.take(120).toList().reversed;
        snapshots.add(
          '--- $line\n${recent.skip(max(0, recent.length - 400)).join('\n')}'
          '\nserver:\n${served.join('\n')}',
        );
      }

      final subs = [
        player.stream.networkWait.listen((w) => note('wait $w')),
        player.stream.error.listen((e) {
          if (e is! LogError) note('error $e');
        }),
        player.stream.endFile.listen((e) {
          note(
            'end ${e.reason.name} ${e.error} readError ${e.readError} '
            '${e.media?.uri.split('/').last}',
          );
          if (offSinceHeal) return;
          // A stop of the user (a jump, a move) of an entry held on a
          // read error reports the error too: only an end of its own
          // counts.
          if (e.readError == true && e.reason != MpvEndFileReason.stop) {
            violation('an entry ended on a read error');
          }
          if (e.reason == MpvEndFileReason.error) {
            final at = index();
            final since = clock.elapsed;
            Future<void>.delayed(const Duration(milliseconds: 1500), () {
              // A move of the user just before: the index read at the end
              // can be the one before it.
              final quiet = since - lastMove > const Duration(seconds: 3);
              if (quiet && !offSinceHeal && index() != at) {
                violation('a failed open moved the playlist from $at');
              }
            });
          }
        }),
      ];

      void dumpAndFail() {
        final dump = Platform.environment['MAK_NETLAB_LOG'];
        if (dump != null) {
          File('$dump-chaos.log').writeAsStringSync(
            'seed $seed\n${violations.join('\n')}\n\n'
            '${snapshots.join('\n\n')}\n',
          );
        }
        fail(
          'seed $seed, ${violations.length} violations:\n'
          '${violations.join('\n')}',
        );
      }

      Duration randomIn(Duration d) =>
          Duration(milliseconds: rng.nextInt(max(1, d.inMilliseconds)));

      // A user call, picked at random.
      Future<void> userStep() async {
        final n = player.state.playback.playlist.items.length;
        final roll = rng.nextInt(100);
        if (roll >= 15) lastMove = clock.elapsed;
        if (roll < 8) {
          note('play');
          await player.play();
        } else if (roll < 15) {
          note('pause');
          await player.pause();
        } else if (roll < 30) {
          final d = player.state.playback.duration;
          final to = randomIn(
            d > Duration.zero ? d : const Duration(seconds: 30),
          );
          note('seek $to');
          await player.seek(to);
        } else if (roll < 40) {
          note('next');
          await player.next();
        } else if (roll < 48) {
          note('previous');
          await player.previous();
        } else if (roll < 55 && n > 0) {
          final i = rng.nextInt(n);
          note('jump $i');
          await player.jump(i);
        } else if (roll < 60) {
          final keep = rng.nextBool();
          note('stop keepPlaylist: $keep');
          await player.stop(keepPlaylist: keep);
        } else if (roll < 68) {
          final i = rng.nextInt(medias.length);
          note('openAll index $i');
          await player.openAll(medias, index: i, play: rng.nextInt(4) > 0);
        } else if (roll < 76) {
          note('retry');
          await player.retry();
        } else if (roll < 80) {
          final keep = rng.nextBool();
          note('clearPlaylist keepCurrent: $keep');
          await player.clearPlaylist(keepCurrent: keep);
        } else if (roll < 86) {
          final m = medias[rng.nextInt(medias.length)];
          note('add ${m.uri.split('/').last}');
          await player.add(m);
        } else if (roll < 90 && n > 1) {
          final i = rng.nextInt(n);
          note('remove $i');
          await player.remove(i);
        } else if (roll < 95) {
          final loop = Loop.values[rng.nextInt(Loop.values.length)];
          note('setLoop $loop');
          await player.setLoop(loop);
        } else {
          final on = rng.nextInt(3) > 0;
          note('setNetworkRecovery ${on ? 'on' : 'off'}');
          if (!on) offSinceHeal = true;
          await player.setNetworkRecovery(on ? _on : NetworkRecovery.off);
        }
      }

      // A fault of the server, picked at random.
      Future<void> faultStep() async {
        final roll = rng.nextInt(100);
        if (roll < 35) {
          note('fault cut');
          await server.closeOpenConnections();
        } else if (roll < 60) {
          final t = Duration(seconds: 1 + rng.nextInt(20));
          note('fault down $t');
          server.goDown(t);
          await server.closeOpenConnections();
        } else if (roll < 72) {
          note('fault blackhole');
          server.blackhole = true;
          await server.closeOpenConnections();
        } else if (roll < 84) {
          final f = _files[rng.nextInt(_files.length)];
          note('fault 503 once $f');
          server.statusOnce[f] = 503;
        } else {
          note('fault back');
          server.comeBack();
        }
      }

      // Ends the faults, turns the recovery on and plays: the wait must
      // end and the playback go on.
      Future<void> heal() async {
        note('heal');
        server.comeBack();
        server.statusOnce.clear();
        await player.setNetworkRecovery(_on);
        // With the recovery off, the entries the faults stopped failed,
        // and play() starts no entry that failed (as documented): a jump
        // does, as the user would.
        final failed = offSinceHeal || player.state.playback.completed;
        offSinceHeal = false;
        lastMove = clock.elapsed;
        if (player.state.playback.playlist.items.isEmpty || index() < 0) {
          await player.openAll(medias, index: rng.nextInt(medias.length));
        }
        if (failed && index() >= 0) await player.jump(index());
        await player.play();
        final from = (index(), player.state.playback.position);
        try {
          await waitUntil(() async {
            if (wait().phase == NetworkWaitPhase.givenUp) await player.retry();
            final now = (index(), player.state.playback.position);
            return wait().phase == NetworkWaitPhase.none &&
                player.state.playback.playing &&
                (now.$1 != from.$1 ||
                    (now.$2 - from.$2).abs() > const Duration(seconds: 1));
          }, timeout: const Duration(seconds: 45));
        } on TestFailure {
          violation('after a heal the playback did not go on');
        }
      }

      var steps = 0;
      while (clock.elapsed < Duration(seconds: seconds) &&
          violations.length < 5) {
        steps++;
        if (steps % 15 == 0) {
          await heal();
          continue;
        }
        if (rng.nextInt(3) == 0) {
          await faultStep();
        } else {
          // A call mpv refuses in the state it is in (a seek with no file
          // loaded) throws: counted, with the state, for the report.
          try {
            await userStep();
          } on MpvCommandException catch (e) {
            final idle = await player.getRawProperty('idle-active');
            final before = recent.skip(max(0, recent.length - 3)).join(' | ');
            refused.add('${e.name} with ${state()}, idle $idle, after $before');
            note('refused $e');
          }
        }
        await Future<void>.delayed(randomIn(const Duration(seconds: 3)));
        // No entry, no wait.
        final empty =
            player.state.playback.playlist.items.isEmpty || index() < 0;
        if (empty) {
          try {
            await waitUntil(
              () =>
                  wait().phase == NetworkWaitPhase.none ||
                  (player.state.playback.playlist.items.isNotEmpty &&
                      index() >= 0),
              timeout: const Duration(seconds: 1),
            );
          } on TestFailure {
            violation('a wait with no entry');
          }
        }
      }
      await heal();
      note('steps $steps');
      // ignore: avoid_print
      print(
        'chaos: $steps steps in ${clock.elapsed.inSeconds} s, '
        '${refused.length} calls refused:\n${refused.take(40).join('\n')}',
      );

      for (final s in subs) {
        await s.cancel();
      }
      await player.dispose();
      try {
        await waitUntil(() => live == 0, timeout: const Duration(seconds: 2));
      } on TestFailure {
        violation('$live timers of the recovery after dispose');
      }
      await server.close();
      if (violations.isNotEmpty) dumpAndFail();
    }, timeout: const Timeout(Duration(hours: 3)));
  });
}
