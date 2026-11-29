// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/setter_test_helpers.dart';

/// The files next to a local file. mpv's sub-auto, on by default, made
/// mpv list the folder of every local file and take a `.lrc` or `.srt`
/// there as a track; the player turns it off, and an app turns it on again
/// with setRawProperty.
void main() {
  final fixture = defaultFixturePath();

  runtimeSuite(fixturePath: fixture, () {
    late Directory dir;
    late String song;
    late Player player;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('mak_sidecar');
      final ext = fixture.substring(fixture.lastIndexOf('.'));
      song = '${dir.path}/song$ext';
      File(fixture).copySync(song);
      File(
        '${dir.path}/song.lrc',
      ).writeAsStringSync('[00:00.00]a line\n[00:01.00]another\n');
      player = await buildPlayer();
    });

    tearDown(() async {
      await player.dispose();
      await dir.delete(recursive: true);
    });

    Future<void> load() async {
      final loaded = player.stream.seekCompleted.first.timeout(
        const Duration(seconds: 10),
      );
      await player.open(Media(song), play: false);
      await loaded;
    }

    test('a .lrc next to the file is no track by default', () async {
      expect(await player.getRawProperty('sub-auto'), 'no');
      await load();
      await player.rescanExternalFiles();
      expect(await player.getRawProperty('track-list/count'), '1');
      expect(player.state.file.tracks.where((t) => t.type == 'sub'), isEmpty);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('with sub-auto on again, the rescan finds it', () async {
      await load();
      await player.setRawProperty('sub-auto', 'exact');
      await player.rescanExternalFiles();
      expect(await player.getRawProperty('track-list/count'), '2');
    }, timeout: const Timeout(Duration(seconds: 30)));
  });
}
