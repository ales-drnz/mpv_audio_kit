// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

@TestOn('mac-os || linux || windows')
library;

import 'dart:async';
import 'dart:io';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/setter_test_helpers.dart';

/// A-B points set while mpv changes file. mpv saves the points when a file
/// starts and puts them back when it ends (reset-on-next-file), and both
/// happen after the command that asked for the change has replied. A hook
/// holds mpv inside that window, which a loaded machine opens by itself
/// (Test (Flutter floor) of run 46174708820).
void main() {
  final fixture = '${Directory.current.path}/test/fixtures/with_chapters.mka';

  runtimeSuite(fixturePath: fixture, () {
    late Player player;
    final held = <Hook, Completer<int>>{};
    StreamSubscription<MpvHookEvent>? hooks;

    setUp(() async {
      player = await buildPlayerWithFixture(fixturePath: fixture);
      hooks = player.stream.hook.listen((e) {
        final waiting = held[e.hook];
        if (waiting != null && !waiting.isCompleted) {
          waiting.complete(e.id);
        } else {
          unawaited(player.continueHook(e.id));
        }
      });
    });

    tearDown(() async {
      await hooks?.cancel();
      held.clear();
      await player.dispose();
    });

    /// Loads [fixture] and waits for it to play from its start.
    Future<void> load() async {
      final loaded = player.stream.seekCompleted.first.timeout(
        const Duration(seconds: 10),
      );
      await player.open(Media(fixture), play: false);
      await loaded;
    }

    test(
      'a point set while a stop unloads the file applies to every file',
      () async {
        await player.registerHook(
          Hook.unload,
          timeout: const Duration(seconds: 5),
        );
        await load();
        held[Hook.unload] = Completer<int>();
        await player.stop();
        // mpv waits in on_unload: the file is still current.
        final id = await held[Hook.unload]!.future.timeout(
          const Duration(seconds: 5),
        );
        final set = player.setAbLoopA(const Duration(milliseconds: 200));
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await player.continueHook(id);
        await set;
        await waitUntil(
          () async => await player.getRawProperty('playlist-pos') == '-1',
        );
        expect(await player.getRawProperty('ab-loop-a'), startsWith('0.2'));
        await load();
        expect(
          await player.getRawProperty('ab-loop-a'),
          startsWith('0.2'),
          reason: 'set with no file loaded: every file has it',
        );
        expect(
          player.state.playback.abLoopA,
          const Duration(milliseconds: 200),
        );
      },
      timeout: const Timeout(Duration(seconds: 30)),
    );

    test('a point waiting for the boundary is dropped by a dispose', () async {
      await player.registerHook(
        Hook.unload,
        timeout: const Duration(seconds: 5),
      );
      await load();
      held[Hook.unload] = Completer<int>();
      await player.stop();
      await held[Hook.unload]!.future.timeout(const Duration(seconds: 5));
      final set = player.setAbLoopA(const Duration(milliseconds: 200));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await player.dispose();
      await expectLater(set, completes);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a point set before a file starts belongs to that file', () async {
      await player.registerHook(
        Hook.beforeStartFile,
        timeout: const Duration(seconds: 5),
      );
      await player.stop();
      await waitUntil(
        () async => await player.getRawProperty('playlist-pos') == '-1',
      );
      held[Hook.beforeStartFile] = Completer<int>();
      final loaded = player.stream.seekCompleted.first.timeout(
        const Duration(seconds: 10),
      );
      await player.open(Media(fixture), play: false);
      // mpv waits before the start: nothing saved yet.
      final id = await held[Hook.beforeStartFile]!.future.timeout(
        const Duration(seconds: 5),
      );
      final set = player.setAbLoopA(const Duration(milliseconds: 200));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await player.continueHook(id);
      await set;
      await loaded;
      expect(await player.getRawProperty('ab-loop-a'), startsWith('0.2'));
      await load();
      expect(
        await player.getRawProperty('ab-loop-a'),
        'no',
        reason: 'set for the file that started: the next has none',
      );
    }, timeout: const Timeout(Duration(seconds: 30)));
  });
}
