// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// A player that starts, and one that goes, while every worker of the module
// is taken. A thread then waits for a new worker, which the browser starts
// only once the main thread returns to its event loop: a call that waited
// for that thread there froze the page for good.

@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '../_helpers/wav_builder.dart';
import 'web_module_helper.dart';

@JS('File')
extension type _File._(JSObject _) implements JSObject {
  external _File(JSArray<JSAny> parts, String name);
}

@JS('Function')
extension type _Function._(JSFunction _) implements JSFunction {
  external _Function(String delay, String asked, String body);
}

/// A worker made from now on starts [delay] late, as on a busy device, until
/// the end of the test. Completes when the module makes the first.
Future<void> _slowWorkers(Duration delay) {
  final asked = Completer<void>();
  final restore =
      _Function('delay', 'asked', '''
    const real = Worker.prototype.postMessage, waiting = new Map();
    Worker.prototype.postMessage = function (...message) {
      // The first message of the module to a worker, with its code.
      if (message[0]?.wasmModule) {
        asked();
        waiting.set(this, []);
        setTimeout(() => {
          const kept = waiting.get(this);
          waiting.delete(this);
          for (const m of kept) real.apply(this, m);
        }, delay);
      }
      const queue = waiting.get(this);
      if (queue) queue.push(message);
      else real.apply(this, message);
    };
    return () => { Worker.prototype.postMessage = real; };
  ''').callAsFunction(
            null,
            delay.inMilliseconds.toJS,
            (() {
              if (!asked.isCompleted) asked.complete();
            }).toJS,
          )!
          as JSFunction;
  addTearDown(() => restore.callAsFunction());
  return asked.future;
}

Future<Player> _player() async {
  final player = Player();
  await player.ready;
  await player.setRawProperty('ao', 'null');
  return player;
}

void main() {
  late Media media;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadTestModule();
    MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
    // A minute, read by all of them.
    final file = wav([Float32List(48000 * 60)]);
    media = Media.fromBlob(
      _File(<JSAny>[Uint8List.fromList(file).toJS].toJS, 'a.wav'),
    );
  });

  /// Two players that scan and read, four reads each: what the kit allows.
  /// The threads of the reads keep their workers for ten seconds.
  Future<List<Player>> busy() async {
    final players = [await _player(), await _player()];
    for (final player in players) {
      // A listener turns each scan on.
      addTearDown(player.stream.waveform.listen((_) {}).cancel);
      addTearDown(player.stream.loudnessScan.listen((_) {}).cancel);
      final loaded = player.stream.duration.firstWhere(
        (d) => d > Duration.zero,
      );
      await player.open(media);
      await loaded.timeout(const Duration(seconds: 10));
    }
    await [
      for (final player in players) ...[
        for (var i = 0; i < 2; i++) player.analysis.openTrack(),
        player.analysis.analyze(0).last,
        player.analysis.watch().firstWhere((a) => a?.complete ?? false),
      ],
    ].wait;
    return players;
  }

  test('a player starts while every worker is taken', () async {
    final players = await busy();
    for (var i = 0; i < 2; i++) {
      players.add(await _player().timeout(const Duration(seconds: 20)));
    }
    await [for (final player in players) player.dispose()].wait;
  });

  test('a player goes while a read waits for its worker', () async {
    // Each idle core keeps a worker: these keep most of the pool.
    final idle = [for (var i = 0; i < 12; i++) await _player()];
    final players = [for (var i = 0; i < 4; i++) await _player()];
    for (final player in players) {
      final loaded = player.stream.duration.firstWhere(
        (d) => d > Duration.zero,
      );
      await player.open(media);
      await loaded.timeout(const Duration(seconds: 10));
    }
    final asked = _slowWorkers(const Duration(milliseconds: 500));
    // The reads take the workers that are left, and ask for more while the
    // players go.
    for (final player in players) {
      player.analysis.openTrack().ignore();
      player.analysis.openTrack().ignore();
      player.analysis.analyze(0).listen((_) {}, onError: (Object _) {});
      player.analysis.watch().listen((_) {}, onError: (Object _) {});
    }
    await asked.timeout(const Duration(seconds: 10));
    await [
      for (final player in players) player.dispose(),
    ].wait.timeout(const Duration(seconds: 10));
    await [for (final player in idle) player.dispose()].wait;
  });
}
