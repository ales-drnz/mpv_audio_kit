// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// A network error keeps the player on its entry (issue #14). Up to 0.8.3
// mpv moved to the next entry on any error: a server that went away in the
// middle of a track ended it as a read error and the queue went on, and a
// host that did not answer at the open failed the entry and the next one
// started. The player now stays on the entry, tries it again, and resumes
// it from where it stopped once the network is back. An error of the
// content (a 404, a missing file) still moves to the next entry.
//
// FFmpeg's own retries are turned off here (reconnect 0,
// reconnect_on_network_error 0): the error reaches mpv at once, and the
// tests watch what the player does with it, not how long FFmpeg tries.

@TestOn('mac-os || linux || windows')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '../../_helpers/range_http_server.dart';
import '../../_helpers/setter_test_helpers.dart';

void main() {
  final dir = '${Directory.current.path}/test/fixtures';
  final flacPath = '$dir/sine_5s.flac';
  final shortPath = '$dir/sine_440hz_1s.wav';
  const noRetry = {'reconnect': '0', 'reconnect_on_network_error': '0'};

  runtimeSuite(fixturePath: flacPath, extraFixtures: [shortPath], () {
    late Uint8List flac;
    late RangeHttpServer server;
    late RangeHttpServer other;
    late Player player;
    late List<String> log;
    late List<int> indexes;
    late List<int> waitingIndexes;
    late List<MpvFileEndedEvent> ended;
    late List<PlayerError> errors;
    late List<NetworkWait> waits;

    String describe() =>
        'server a:\n${server.describeTimeline()}\n'
        'server b:\n${other.describeTimeline()}\n'
        'indexes: $indexes\nwhile waiting: $waitingIndexes\n'
        'waits: $waits\nerrors: $errors\n'
        'ended: $ended\nlog:\n  ${log.join('\n  ')}\n'
        'state: index ${player.state.playback.playlist.index}, position '
        '${player.state.playback.position}';

    setUpAll(() => flac = File(flacPath).readAsBytesSync());

    setUp(() async {
      server = await RangeHttpServer.start({'a.flac': flac});
      other = await RangeHttpServer.start({'b.flac': flac});
      player = await buildPlayer(configuration: const PlayerConfiguration());
      // The tests wait on the network, not on playback: decode at once.
      await player.setAudioNullUntimed(true);
      log = [];
      indexes = [];
      waitingIndexes = [];
      ended = [];
      errors = [];
      waits = [];
      final subs = [
        player.stream.log.listen(
          (e) => log.add('${e.level.name} [${e.prefix}] ${e.text.trim()}'),
        ),
        player.stream.playlist.listen((p) {
          if (indexes.isEmpty || indexes.last != p.index) indexes.add(p.index);
          if (player.state.network.wait.phase != NetworkWaitPhase.none) {
            waitingIndexes.add(p.index);
          }
        }),
        player.stream.error.listen((e) {
          if (e is! LogError) errors.add(e);
        }),
        player.stream.networkWait.listen(waits.add),
        player.stream.endFile.listen(ended.add),
      ];
      addTearDown(() async {
        for (final sub in subs) {
          await sub.cancel();
        }
        await player.dispose();
        await server.close();
        await other.close();
      });
    });

    group('a server that goes away in the middle of a track', () {
      test('keeps the entry, opens nothing ahead, and resumes it from the '
          'cut when the server is back', () async {
        final cut = flac.length ~/ 2;
        server.dropAfterBytes = cut;
        server.outageAfterDrop = true;
        await player.openAll([
          Media(server.url('a.flac'), streamLavfOptions: noRetry),
          Media(other.url('b.flac')),
        ], play: true);
        await waitUntil(
          () => server.refused > 0 || ended.isNotEmpty,
          timeout: const Duration(seconds: 15),
          reason: describe(),
        );
        // Longer than the read and the drain of what was buffered.
        await Future<void>.delayed(const Duration(seconds: 3));
        expect(
          player.state.playback.playlist.index,
          0,
          reason: 'the entry is kept while the server is down\n${describe()}',
        );
        expect(
          other.gets('/b.flac'),
          isEmpty,
          reason: 'nothing opens the next entry\n${describe()}',
        );
        server.comeBack();
        await waitUntil(
          () => server
              .gets('/a.flac')
              .any((r) => r.start > 0 && r.start <= cut && r.completed),
          timeout: const Duration(seconds: 30),
          reason: 'the entry is read again from about the cut\n${describe()}',
        );
        await waitUntil(
          () => player.state.playback.playlist.index == 1,
          timeout: const Duration(seconds: 30),
          reason: describe(),
        );
        final first = ended.firstWhere(
          (e) => e.media?.uri == server.url('a.flac'),
        );
        expect(first.reason, MpvEndFileReason.eof, reason: describe());
        expect(first.readError, isFalse, reason: describe());
        expect(
          first.position,
          greaterThan(const Duration(milliseconds: 4500)),
          reason: 'the entry played to its end\n${describe()}',
        );
      }, timeout: const Timeout(Duration(seconds: 90)));
    });

    group('a host that does not answer at the open', () {
      test('keeps the entry and plays it once the host answers', () async {
        final held = Completer<void>();
        server.hold = held.future;
        await player.setNetworkTimeout(const Duration(seconds: 2));
        await player.openAll([
          Media(server.url('a.flac'), streamLavfOptions: noRetry),
          Media(shortPath),
        ], play: true);
        await waitUntil(
          () => server.gets('/a.flac').isNotEmpty,
          reason: describe(),
        );
        // Past the network timeout of the first open.
        await Future<void>.delayed(const Duration(seconds: 4));
        expect(
          player.state.playback.playlist.index,
          0,
          reason: 'the entry is kept while the host is silent\n${describe()}',
        );
        server.hold = null;
        held.complete();
        final completed = player.stream.completed
            .firstWhere((c) => c)
            .timeout(const Duration(seconds: 40));
        await completed;
        expect(indexes.last, 1, reason: describe());
        expect(
          waitingIndexes.where((i) => i != 0),
          isEmpty,
          reason: 'the entry stays the current one\n${describe()}',
        );
        expect(
          waits.map((w) => w.phase),
          containsAllInOrder([NetworkWaitPhase.waiting, NetworkWaitPhase.none]),
          reason: describe(),
        );
        // The open that failed ends with END_FILE as before, and is no error
        // of the entry.
        expect(errors.whereType<EndFileError>(), isEmpty, reason: describe());
        expect(
          server.gets('/a.flac').where((r) => r.completed),
          isNotEmpty,
          reason: describe(),
        );
      }, timeout: const Timeout(Duration(seconds: 90)));
    });

    group('an error of the content moves to the next entry, as before', () {
      Future<void> skips(String url) async {
        final completed = player.stream.completed
            .firstWhere((c) => c)
            .timeout(const Duration(seconds: 20));
        await player.openAll([
          Media(url, streamLavfOptions: noRetry),
          Media(shortPath),
        ], play: true);
        await completed;
        expect(indexes.last, 1, reason: describe());
        expect(ended.first.reason, MpvEndFileReason.error, reason: describe());
      }

      test('a 404', () => skips(server.url('missing.flac')));

      test('a missing file', () => skips('$dir/does_not_exist.flac'));

      test('a file that is not audio', () => skips('$dir/../../pubspec.yaml'));
    });
  });
}
