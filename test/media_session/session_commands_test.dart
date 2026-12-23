// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// What each command of the OS media session does to the player: it comes in
// through the platform channel, as the native side sends it, and the writes
// to the core are read in a session in memory.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '../_helpers/fake_mpv.dart';

const _methodChannel = MethodChannel('mpv_audio_kit/media_session');
const _commandsName = 'mpv_audio_kit/media_session/commands';
const _commandsControl = MethodChannel(_commandsName);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late FakeMpvSession session;
  late Player player;
  late List<MediaSessionCommand> seen;

  setUp(() async {
    messenger
      ..setMockMethodCallHandler(_methodChannel, (_) async => null)
      ..setMockMethodCallHandler(_commandsControl, (_) async => null);
    session = FakeMpvSession();
    player = Player.withSession(session);
    await player.initialized;
    await player.setMediaSession(const MediaSession());
    seen = [];
    player.stream.mediaSessionCommands.listen(seen.add);
  });

  tearDown(() async {
    await player.dispose();
    messenger
      ..setMockMethodCallHandler(_methodChannel, null)
      ..setMockMethodCallHandler(_commandsControl, null);
  });

  /// Sends [event] as the native side does, and returns the writes.
  Future<Map<String, String>> send(Map<String, Object?> event) async {
    session.properties.clear();
    session.commands.clear();
    await messenger.handlePlatformMessage(
      _commandsName,
      const StandardMethodCodec().encodeSuccessEnvelope(event),
      (_) {},
    );
    await pumpEventQueue();
    return Map.of(session.properties);
  }

  test('play and pause write the pause', () async {
    expect(await send({'type': 'play'}), containsPair('pause', 'no'));
    expect(player.state.playback.playWhenReady, isTrue);
    expect(await send({'type': 'pause'}), containsPair('pause', 'yes'));
    expect(player.state.playback.playWhenReady, isFalse);
  });

  test('playPause goes the other way, from a pause and from a play', () async {
    expect(player.state.playback.playWhenReady, isFalse);
    expect(await send({'type': 'playPause'}), containsPair('pause', 'no'));
    expect(await send({'type': 'playPause'}), containsPair('pause', 'yes'));
  });

  test('the repeat modes write the two loops', () async {
    for (final (mode, file, list) in [
      ('file', 'inf', 'no'),
      ('playlist', 'no', 'inf'),
      ('off', 'no', 'no'),
    ]) {
      final wire = await send({'type': 'setRepeatMode', 'loop': mode});
      expect(wire['loop-file'], file, reason: mode);
      expect(wire['loop-playlist'], list, reason: mode);
    }
  });

  test('shuffle and rate reach the player', () async {
    expect(
      await send({'type': 'setShuffle', 'shuffle': true}),
      containsPair('shuffle', 'yes'),
    );
    expect(
      await send({'type': 'setPlaybackRate', 'rate': 1.5}),
      containsPair('speed', '1.5'),
    );
  });

  test('seekTo is absolute, seekBy relative', () async {
    await send({'type': 'seekTo', 'positionMs': 1500});
    expect(session.commands.single.take(3), ['seek', '1.500000', 'absolute']);
    await send({'type': 'seekBy', 'offsetMs': -15000});
    expect(session.commands.single.take(3), ['seek', '-15.000000', 'relative']);
  });

  test(
    'every command also goes out on the stream, a like alone there',
    () async {
      expect(await send({'type': 'like'}), isEmpty);
      expect(session.commands, isEmpty);
      expect(seen, [MediaSessionCommand.like]);
      await send({'type': 'pause'});
      expect(seen.last, MediaSessionCommand.pause);
    },
  );
}
