// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
//
// The next and previous commands of the OS media session on a playlist,
// with MediaSession.autoApplyPlaylistNavigation on and off (PR #11): on,
// the player moves to the next entry; off, it stays and the app sees the
// command on stream.mediaSessionCommands. The native side is mocked at
// the platform channels, as in set_media_session_race_test; the Player
// is real.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '../_helpers/setter_test_helpers.dart';

const _methodChannel = MethodChannel('mpv_audio_kit/media_session');
const _commandsName = 'mpv_audio_kit/media_session/commands';
const _commandsControl = MethodChannel(_commandsName);

void main() {
  final fixture = defaultFixturePath();

  runtimeSuite(fixturePath: fixture, () {
    late TestDefaultBinaryMessenger messenger;

    setUp(() {
      messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_methodChannel, (_) async => null);
      messenger.setMockMethodCallHandler(_commandsControl, (_) async => null);
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(_methodChannel, null);
      messenger.setMockMethodCallHandler(_commandsControl, null);
    });

    /// A player on the first of two entries, paused, with [session] on.
    Future<Player> onFirstOfTwo(MediaSession session) async {
      final player = await buildPlayer();
      addTearDown(player.dispose);
      await player.setMediaSession(session);
      await player.openAll([Media(fixture), Media(fixture)], play: false);
      await waitUntil(
        () =>
            player.state.playback.playlist.items.length == 2 &&
            player.state.playback.playlist.index == 0,
      );
      return player;
    }

    Future<void> pressNext(Player player) async {
      final seen = player.stream.mediaSessionCommands
          .firstWhere((c) => c is MediaSessionCommandNext)
          .timeout(const Duration(seconds: 5));
      await messenger.handlePlatformMessage(
        _commandsName,
        const StandardMethodCodec().encodeSuccessEnvelope({'type': 'next'}),
        (_) {},
      );
      await seen;
    }

    test('on, the next command moves to the next entry', () async {
      final player = await onFirstOfTwo(const MediaSession());
      await pressNext(player);
      await waitUntil(() => player.state.playback.playlist.index == 1);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('off, the player stays and the app gets the command', () async {
      final player = await onFirstOfTwo(
        const MediaSession(autoApplyPlaylistNavigation: false),
      );
      await pressNext(player);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(player.state.playback.playlist.index, 0);
      expect(await player.getRawProperty('playlist-pos'), '0');
    }, timeout: const Timeout(Duration(seconds: 30)));
  });
}
