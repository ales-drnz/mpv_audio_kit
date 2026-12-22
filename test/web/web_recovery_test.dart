// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// The network recovery in the browser, where fetch() tells the module less
// than a socket does: an entry whose server does not answer waits and opens
// once it is back, one cut in the middle holds and plays to its end, and a
// request CORS refuses waits as blocked. The servers are those of
// net_server.dart (test/web/with_net_server.sh --platform chrome --wasm),
// without which the file skips.

@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '../_helpers/wait_until.dart';
import 'web_module_helper.dart';

const String _net = String.fromEnvironment('MAK_WEB_NET');
const String _fixture = 'sine_5s.flac';

@JS('fetch')
external JSPromise<_Reply> _fetch(JSString url);

extension type _Reply._(JSObject _) implements JSObject {
  external JSPromise<JSString> text();
}

/// Tells the server [name] to do [what], and returns the requests it got.
Future<int> _tell(String name, String what) async {
  final reply = await _fetch('$_net/lab/$name/$what'.toJS).toDart;
  return int.parse((await reply.text().toDart).toDart);
}

Future<void> _until(bool Function() condition, String what) =>
    waitUntil(condition, reason: what, timeout: const Duration(seconds: 30));

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadTestModule();
    MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
  });

  Future<Player> playing(String first) async {
    final player = Player();
    addTearDown(player.dispose);
    await player.ready;
    await player.setRawProperty('ao', 'null');
    await player.openAll([
      Media(first),
      Media(testUrl('fixtures/$_fixture')),
    ], play: true);
    return player;
  }

  NetworkWait wait(Player player) => player.state.network.wait;

  group('recovery', skip: _net.isEmpty ? 'needs with_net_server.sh' : null, () {
    test(
      'an entry whose server does not answer opens once it is back',
      () async {
        await _tell('open', 'down');
        final player = await playing('$_net/lab/open/$_fixture');
        await _until(() => wait(player).attempt >= 2, 'two attempts');
        expect(wait(player).phase, NetworkWaitPhase.waiting);
        expect(wait(player).cause, NetworkCause.network);
        expect(player.state.playback.playlist.index, 0);
        expect(player.state.playback.playWhenReady, isTrue);
        await _tell('open', 'up');
        await _until(
          () => player.state.playback.duration > Duration.zero,
          'the entry open',
        );
        expect(player.state.playback.playlist.index, 0);
        await _until(
          () => player.state.playback.playlist.index == 1,
          'the next entry',
        );
        expect(wait(player).phase, NetworkWaitPhase.none);
      },
    );

    test('an entry cut in the middle holds, and plays on to its end', () async {
      await _tell('cut', 'cut');
      final player = await playing('$_net/lab/cut/$_fixture');
      var last = Duration.zero;
      var back = false; // a position before the last one: played again
      final sub = player.stream.position.listen((p) {
        // The end of the entry resets the position before the index moves.
        if (player.state.playback.playlist.index != 0 || p == Duration.zero) {
          return;
        }
        if (p < last - const Duration(milliseconds: 500)) back = true;
        if (p > last) last = p;
      });
      addTearDown(sub.cancel);
      await _until(
        () => wait(player).phase == NetworkWaitPhase.waiting,
        'held at the cut',
      );
      final held = last;
      expect(held, greaterThan(const Duration(seconds: 1)));
      expect(held, lessThan(const Duration(milliseconds: 4500)));
      expect(player.state.playback.playlist.index, 0);
      await _tell('cut', 'up');
      await _until(
        () => player.state.playback.playlist.index == 1,
        'the next entry',
      );
      // The last position told is some 0.5 s before the end.
      expect(last, greaterThan(const Duration(seconds: 4)));
      expect(back, isFalse, reason: 'it went on from the cut');
      expect(wait(player).phase, NetworkWaitPhase.none);
    });

    test('a file with no Range cut in the middle gives up, and retry() '
        'plays it from its start', () async {
      await _tell('radio', 'live');
      await _tell('radio', 'cut');
      final player = await playing('$_net/lab/radio/$_fixture');
      await _until(
        () => wait(player).phase == NetworkWaitPhase.givenUp,
        'the give-up',
      );
      // The page still runs: a call of the player is answered.
      expect(await player.getRawProperty('seekable'), 'no');
      await _tell('radio', 'up');
      await player.retry();
      await _until(
        () => player.state.playback.playlist.index == 1,
        'the next entry',
      );
      expect(wait(player).phase, NetworkWaitPhase.none);
    });

    test('a request CORS refuses waits as blocked', () async {
      final player = await playing('$_net/nocors/$_fixture');
      await _until(
        () => wait(player).phase == NetworkWaitPhase.waiting,
        'a wait',
      );
      expect(wait(player).cause, NetworkCause.blocked);
      expect(player.state.playback.playlist.index, 0);
    });
  });
}
