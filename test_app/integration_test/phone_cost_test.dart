// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// What playback, the spectrum and an analysis cost on a phone. A
// measurement, not a check. scripts/phone_cost.sh makes the tracks, sends
// them to the phone, runs this in profile mode and prints the result with
// the battery's share.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

/// The folder of the tracks, t.mp3, t.flac and t.m4a of ten minutes.
const _tracks = String.fromEnvironment('PHONE_COST_TRACKS');

/// How long each state is measured.
const _window = Duration(
  seconds: int.fromEnvironment('PHONE_COST_SECONDS', defaultValue: 60),
);

/// The CPU time of each thread of this process, in ms, by name.
Map<String, int> _threads() {
  final ms = <String, int>{};
  for (final task in Directory('/proc/self/task').listSync()) {
    try {
      final stat = File('${task.path}/stat').readAsStringSync();
      final name = stat.substring(stat.indexOf('(') + 1, stat.lastIndexOf(')'));
      if (name.startsWith('Dart Profiler')) continue; // Not in a release.
      final fields = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
      // USER_HZ is 100 on Android and Linux.
      final used = (int.parse(fields[11]) + int.parse(fields[12])) * 10;
      ms[name] = (ms[name] ?? 0) + used;
    } on FileSystemException {
      // The thread ended meanwhile.
    }
  }
  return ms;
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final report = <String, Object>{};

  void note(String what, String value) {
    report[what] = value;
    debugPrint('[phone_cost] $what: $value');
  }

  tearDownAll(() => binding.reportData = {'phone_cost': report});

  testWidgets(
    'playback, spectrum and analysis',
    (_) async {
      MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
      final player = Player(
        configuration: const PlayerConfiguration(logLevel: LogLevel.off),
      );

      /// The share of one core over [_window], with the busiest threads.
      Future<void> cost(String what) async {
        await Future<void>.delayed(const Duration(seconds: 2));
        final before = _threads();
        await Future<void>.delayed(_window);
        final share = {
          for (final MapEntry(:key, :value) in _threads().entries)
            key: (value - (before[key] ?? 0)) / _window.inMilliseconds * 100,
        };
        final all = share.values.fold(0.0, (a, b) => a + b);
        final top =
            (share.entries.toList()..sort((a, b) => b.value.compareTo(a.value)))
                .take(4)
                .map((e) => '${e.key} ${e.value.toStringAsFixed(1)}');
        note(what, '${all.toStringAsFixed(1)}% of a core (${top.join(', ')})');
      }

      try {
        await player.setLoop(Loop.file);
        await player.open(const Media('$_tracks/t.flac'), play: false);
        await cost('paused');
        for (final kind in ['flac', 'mp3', 'm4a']) {
          final started = player.stream.playing.firstWhere((p) => p);
          await player.open(Media('$_tracks/t.$kind'), play: true);
          await started;
          await cost('playing $kind');
        }
        note('output', player.state.output.currentAo);

        var frames = 0;
        final spectrum = player.stream.fft.listen((_) => frames++);
        final clock = Stopwatch()..start();
        await cost('playing m4a with the spectrum');
        final rate = frames / clock.elapsedMilliseconds * 1000;
        await spectrum.cancel();
        note('spectrum', '${rate.toStringAsFixed(1)} frames a second');
        expect(frames, greaterThan(0), reason: 'the spectrum emitted nothing');

        await player.stop();
        for (final kind in ['flac', 'mp3', 'm4a']) {
          await player.open(Media('$_tracks/t.$kind'), play: false);
          final before = _threads().values.fold(0, (a, b) => a + b);
          final watch = Stopwatch()..start();
          final result = await player.analysis.analyze(0).last;
          final cpu = _threads().values.fold(0, (a, b) => a + b) - before;
          expect(result.complete, isTrue);
          note(
            'analysis of 10 minutes of $kind',
            '${watch.elapsedMilliseconds} ms, at least $cpu ms of CPU',
          );
        }
      } finally {
        await player.dispose();
      }
    },
    skip: _tracks.isEmpty,
    timeout: const Timeout(Duration(minutes: 30)),
  );
}
