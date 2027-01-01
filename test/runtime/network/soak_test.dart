// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// Soak of the network recovery: a track played in a loop, its connection
// cut and the server kept down until the player waits, then back, again
// and again (MAK_SOAK cycles, 1000 by default; FFmpeg's own reconnect
// runs first, so a cycle takes about 14 s). Once warmed up, the
// process must not grow (resident memory, open files, threads), and a
// long wait must cost almost no CPU. Runs only with MAK_SOAK set and
// MAK_NETLAB set to the folder of the long fixtures (tool/netlab/
// fixtures.sh).

@TestOn('linux')
@Tags(['alone'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '../../_helpers/range_http_server.dart';
import '../../_helpers/setter_test_helpers.dart';

final _lab = Platform.environment['MAK_NETLAB'];
final _soak = Platform.environment['MAK_SOAK'];

/// What the process holds now, from /proc/self.
class _Usage {
  _Usage.now()
    : rss = _status('VmRSS'),
      threads = _status('Threads'),
      files = Directory('/proc/self/fd').listSync().length,
      cpu = _cpu();

  final int rss; // kB
  final int threads;
  final int files;
  final Duration cpu;

  static int _status(String key) {
    final line = File(
      '/proc/self/status',
    ).readAsLinesSync().firstWhere((l) => l.startsWith('$key:'));
    return int.parse(RegExp(r'\d+').firstMatch(line)!.group(0)!);
  }

  /// User and system time, from the fields after the name in parentheses.
  static Duration _cpu() {
    final stat = File('/proc/self/stat').readAsStringSync();
    final fields = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
    // utime and stime are fields 14 and 15 of stat, 12 and 13 here, in
    // clock ticks of 10 ms.
    final ticks = int.parse(fields[11]) + int.parse(fields[12]);
    return Duration(milliseconds: ticks * 10);
  }

  @override
  String toString() =>
      'rss ${rss ~/ 1024} MiB, $threads threads, $files files, '
      'cpu ${cpu.inMilliseconds} ms';
}

void main() {
  if (_lab == null || _soak == null) {
    test(
      'network soak',
      () {},
      skip: 'set MAK_SOAK (cycles) and MAK_NETLAB (fixtures)',
    );
    return;
  }
  final cycles = int.tryParse(_soak!) ?? 1000;
  // The first cycles fill the caches and the pools of the process.
  final warmUp = cycles < 250 ? cycles ~/ 5 + 1 : 50;

  runtimeSuite(() {
    test(
      '$cycles outages: the process does not grow, a wait costs no CPU',
      () async {
        final flac = File('$_lab/n.flac').readAsBytesSync();
        // About one and a half times the pace of the playback: the cache
        // stays short, and a cut empties it within seconds.
        final server = await RangeHttpServer.start({
          'a.flac': flac,
        }, bytesPerSecond: flac.length ~/ 40);
        final player = await buildPlayer(
          configuration: const PlayerConfiguration(),
        );
        final errors = <PlayerError>[];
        final ended = <String>[];
        // The last events, for the report of a failure: the waits, and
        // with MAK_NETLAB_LOG the log of mpv too.
        final recent = <String>[];
        final clock = Stopwatch()..start();
        void note(String line) {
          recent.add('${clock.elapsedMilliseconds} $line');
          if (recent.length > 4000) recent.removeRange(0, 1000);
        }

        final subs = [
          player.stream.networkWait.listen((w) => note('wait $w')),
          if (Platform.environment['MAK_NETLAB_LOG'] != null)
            player.stream.log.listen(
              (e) => note('${e.prefix}: ${e.text.trim()}'),
            ),
          player.stream.error.listen((e) {
            if (e is! LogError) errors.add(e);
          }),
          player.stream.endFile.listen((e) => ended.add(e.reason.name)),
        ];
        addTearDown(() async {
          for (final s in subs) {
            await s.cancel();
          }
          await player.dispose();
          await server.close();
        });
        if (Platform.environment['MAK_NETLAB_LOG'] != null) {
          await player.setRawProperty('msg-level', 'all=v');
        }
        await player.setAudioNullUntimed(false);
        await player.setDemuxer(
          player.state.settings.demuxer.copyWith(
            maxBytes: 512 * 1024,
            maxBackBytes: 0,
          ),
        );
        await player.setLoop(Loop.file);
        await player.open(Media(server.url('a.flac')), play: true);
        await waitUntil(
          () => player.state.playback.position > Duration.zero,
          timeout: const Duration(seconds: 20),
        );

        NetworkWaitPhase phase() => player.state.network.wait.phase;
        String state() =>
            'wait ${player.state.network.wait}, errors ${errors.length} '
            '(${errors.isEmpty ? '' : errors.last}), ended $ended';

        // Fails with the state at the deadline, not at the start of the
        // wait, and writes the last events and those of the server to
        // MAK_NETLAB_LOG, if set.
        Future<void> until(bool Function() done, String what) async {
          try {
            await waitUntil(done, timeout: const Duration(seconds: 60));
          } on TestFailure {
            final dump = Platform.environment['MAK_NETLAB_LOG'];
            if (dump != null) {
              File('$dump-soak.log').writeAsStringSync(
                '${recent.join('\n')}\n\nserver:\n${server.timeline.reversed.take(200).toList().reversed.join('\n')}\n',
              );
            }
            fail('$what\n${state()}');
          }
        }

        Future<void> outage() async {
          server.goDown(const Duration(hours: 1));
          await server.closeOpenConnections();
          await until(
            () => phase() == NetworkWaitPhase.waiting,
            'the player waits',
          );
        }

        _Usage? warm;
        for (var i = 0; i < cycles; i++) {
          await outage();
          server.comeBack();
          await until(
            () => phase() == NetworkWaitPhase.none,
            'the wait ends, cycle $i',
          );
          if (i + 1 == warmUp) warm = _Usage.now();
          if ((i + 1) % 100 == 0) {
            // ignore: avoid_print
            print(
              'cycle ${i + 1}, ${clock.elapsed.inSeconds} s: '
              '${_Usage.now()}',
            );
          }
        }
        final end = _Usage.now();
        final givenUp = errors.whereType<NetworkError>().where(
          (e) => e.givenUp,
        );
        expect(givenUp, isEmpty, reason: state());
        expect(errors.whereType<EndFileError>(), isEmpty, reason: state());
        expect(ended, isEmpty, reason: 'the entry never ended\n${state()}');
        expect(player.state.playback.playlist.index, 0);

        // A long wait: the attempts after 1, 2, 4, 5, 5 ... seconds, and
        // nothing in between.
        await outage();
        final before = _Usage.now();
        // Read once a second: the reads cost the CPU they measure.
        await expectStays(
          phase,
          equals(NetworkWaitPhase.waiting),
          window: const Duration(seconds: 30),
          interval: const Duration(seconds: 1),
          reason: 'the server is down: the wait goes on',
        );
        final during = _Usage.now().cpu - before.cpu;
        server.comeBack();
        await until(
          () => phase() == NetworkWaitPhase.none,
          'the last wait ends',
        );

        final line =
            'after $warmUp cycles: $warm\nafter $cycles cycles: $end\n'
            'cpu during 30 s of wait: ${during.inMilliseconds} ms';
        // ignore: avoid_print
        print(line);
        final w = warm!;
        expect(end.files - w.files, lessThanOrEqualTo(8), reason: line);
        expect(end.threads - w.threads, lessThanOrEqualTo(4), reason: line);
        expect(end.rss - w.rss, lessThanOrEqualTo(48 * 1024), reason: line);
        expect(during, lessThan(const Duration(seconds: 1)), reason: line);
      },
      timeout: const Timeout(Duration(hours: 4)),
    );
  });
}
