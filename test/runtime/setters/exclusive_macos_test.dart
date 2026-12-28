// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
//
// Exclusive mode on a real CoreAudio device, with two players. The device is
// the virtual one of the macOS runners of GitHub: on another Mac the test
// skips, so it never takes the speakers from whoever runs it.
@TestOn('mac-os')
library;

import 'dart:io';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/setter_test_helpers.dart';

const _runnerDevice = 'Apple Virtual Sound Device';

void main() {
  runtimeSuite(() {
    libmpvReleaseGroup(36, 'exclusive mode on macOS', () {
      test(
        'a player has the device, another plays shared until it is free',
        () async {
          final errors = <Player, List<PlayerError>>{};
          Future<Player?> exclusivePlayer() async {
            final player = await buildPlayer();
            addTearDown(player.dispose);
            final sub = player.stream.error.listen((errors[player] = []).add);
            addTearDown(sub.cancel);
            // The list comes with the first event of mpv.
            await waitUntil(
              () => player.state.output.audioDevices.length > 1,
              timeout: const Duration(seconds: 10),
            );
            final device = player.state.output.audioDevices
                .where((d) => d.description.contains(_runnerDevice))
                .firstOrNull;
            if (device == null) {
              final seen = player.state.output.audioDevices;
              if (Platform.environment['CI'] == 'true') {
                fail('the runner has no $_runnerDevice: $seen');
              }
              markTestSkipped('needs $_runnerDevice, here: $seen');
              return null;
            }
            await player.setAudioDevice(device);
            await player.setAudioDriver('coreaudio');
            await player.setAudioExclusive(true);
            await player.setLoop(Loop.file);
            await openAndWaitForLoad(player, defaultFixturePath());
            await player.play();
            return player;
          }

          Future<void> becomes(Player player, ExclusiveOutput want) =>
              waitUntil(
                () => player.state.output.exclusive == want,
                timeout: const Duration(seconds: 10),
              );

          final first = await exclusivePlayer();
          if (first == null) return;
          await becomes(first, ExclusiveOutput.active);
          expect(errors[first], isEmpty);

          final second = (await exclusivePlayer())!;
          await becomes(second, ExclusiveOutput.inUse);
          expect(errors[second]!.whereType<LogError>(), hasLength(1));
          expect(first.state.output.exclusive, ExclusiveOutput.active);

          await first.stop();
          await becomes(first, ExclusiveOutput.off);
          await second.reloadAudio();
          await becomes(second, ExclusiveOutput.active);

          await second.setAudioExclusive(false);
          await becomes(second, ExclusiveOutput.off);
          expect(errors[second]!.whereType<LogError>(), hasLength(1));
        },
        timeout: const Timeout(Duration(seconds: 60)),
      );
    });
  });
}
