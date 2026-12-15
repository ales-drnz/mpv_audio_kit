// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// Player.withSession runs the whole player on a session in memory: the
// bring-up, a typed write, an event from the core and the teardown, with
// no libmpv.

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/internals/core_events.dart';

import '../../_helpers/fake_mpv.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the bring-up starts the session with the recipe and tracks it',
      () async {
    final session = FakeMpvSession();
    final player = Player.withSession(session);
    await player.initialized;
    final recipe = session.recipe!;
    expect(recipe.preInitOptions['vid'], 'no');
    expect(recipe.observes, isNotEmpty);
    expect(session.lifecycle, ['start', 'track']);
    await player.dispose();
  });

  test('a typed setter writes through the session and the state follows',
      () async {
    final session = FakeMpvSession();
    final player = Player.withSession(session);
    await player.initialized;
    await player.setVolume(42);
    expect(session.properties['options/volume'], '42.0');
    expect(player.state.settings.volume, 42);
    await player.dispose();
  });

  test('a refused write throws and leaves the state', () async {
    final session = FakeMpvSession()
      ..writeRc = (_, _) => -5; // MPV_ERROR_OPTION_ERROR
    final player = Player.withSession(session);
    await player.initialized;
    final before = player.state.settings.volume;
    await expectLater(player.setVolume(42), throwsA(isA<MpvCommandException>()));
    expect(player.state.settings.volume, before);
    await player.dispose();
  });

  test('a property event of the core reaches the state', () async {
    final session = FakeMpvSession();
    final player = Player.withSession(session);
    await player.initialized;
    session.emit(MpvEventPropertyDouble('volume', 37));
    expect(player.state.settings.volume, 37);
    await player.dispose();
  });

  test('dispose stops the pump, then destroys the core', () async {
    final session = FakeMpvSession();
    final player = Player.withSession(session);
    await player.initialized;
    session.lifecycle.clear();
    await player.dispose();
    expect(session.lifecycle, containsAllInOrder(['stop', 'terminateDestroy']));
    expect(session.lifecycle, contains('untrack'));
  });

  test('a pump that does not confirm its stop leaves the core alive',
      () async {
    final session = FakeMpvSession()..stopConfirms = false;
    final player = Player.withSession(session);
    await player.initialized;
    await player.dispose();
    expect(session.lifecycle, isNot(contains('terminateDestroy')));
  });

  test('a core that cannot start fails initialized', () async {
    final session = FakeMpvSession()
      ..startError = const PlayerInitException('no core');
    final player = Player.withSession(session);
    await expectLater(player.initialized, throwsA(isA<PlayerInitException>()));
    expect(session.lifecycle, ['start']);
  });
}
