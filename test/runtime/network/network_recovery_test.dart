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
  final aacPath = '$dir/codec/aac_adts_44100.aac';
  const noRetry = {'reconnect': '0', 'reconnect_on_network_error': '0'};

  runtimeSuite(fixturePath: flacPath, extraFixtures: [shortPath, aacPath], () {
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
          reason: () => describe(),
        );
        // What was buffered has played, and the entry waits.
        await waitUntil(
          () => player.state.network.wait.phase == NetworkWaitPhase.waiting,
          timeout: const Duration(seconds: 15),
          reason: () => describe(),
        );
        await Future<void>.delayed(const Duration(milliseconds: 500));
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
          reason: () =>
              'the entry is read again from about the cut\n${describe()}',
        );
        await waitUntil(
          () => player.state.playback.playlist.index == 1,
          timeout: const Duration(seconds: 30),
          reason: () => describe(),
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

      test('a pause stops the attempts, and play() once the server is back '
          'reads on from the cut', () async {
        final cut = flac.length ~/ 2;
        server.dropAfterBytes = cut;
        server.outageAfterDrop = true;
        await player.open(
          Media(server.url('a.flac'), streamLavfOptions: noRetry),
          play: true,
        );
        await waitUntil(
          () => player.state.network.wait.phase == NetworkWaitPhase.waiting,
          timeout: const Duration(seconds: 15),
          reason: () => describe(),
        );
        await player.pause();
        expect(player.state.network.wait.nextRetryAt, isNull);
        final refused = server.refused;
        final gets = server.gets('/a.flac').length;
        // Longer than the first two delays.
        await Future<void>.delayed(const Duration(seconds: 4));
        expect(server.refused, refused, reason: 'paused\n${describe()}');
        expect(server.gets('/a.flac'), hasLength(gets), reason: describe());
        expect(
          player.state.network.wait.phase,
          NetworkWaitPhase.waiting,
          reason: describe(),
        );

        server.comeBack();
        final completed = player.stream.completed
            .firstWhere((c) => c)
            .timeout(const Duration(seconds: 30));
        await player.play();
        await completed;
        expect(
          server
              .gets('/a.flac')
              .skip(gets)
              .any((r) => r.start > 0 && r.start <= cut && r.completed),
          isTrue,
          reason: 'read on from about the cut\n${describe()}',
        );
        // The last entry parks at its end: where it parked.
        expect(
          player.state.playback.position,
          greaterThan(const Duration(milliseconds: 4500)),
          reason: describe(),
        );
        expect(player.state.network.readError, isFalse, reason: describe());
        expect(player.state.network.wait, NetworkWait.none);
      }, timeout: const Timeout(Duration(seconds: 90)));
    });

    test('a server at another address takes over where the track '
        'stopped', () async {
      server.dropAfterBytes = flac.length ~/ 2;
      server.outageAfterDrop = true;
      final moved = await RangeHttpServer.start({'home/a.flac': flac});
      addTearDown(moved.close);
      final asked = <bool>[];
      final positions = <Duration>[];
      final sub = player.stream.position.listen((p) {
        // Once it ended the position starts over, before the index moves.
        final over = ended.any((e) => e.reason == MpvEndFileReason.eof);
        if (player.state.playback.playlist.index == 0 && !over) {
          positions.add(p);
        }
      });
      addTearDown(sub.cancel);
      var away = false;
      await player.setSourceResolver((r) {
        if (r.media.uri != 'track://1') return null;
        asked.add(r.isRetry);
        return away
            ? moved.url('home/a.flac?token=${asked.length}')
            : server.url('a.flac?token=${asked.length}');
      });
      await player.openAll([
        const Media('track://1', streamLavfOptions: noRetry),
        Media(shortPath),
      ], play: true);
      // Asked once, it gives the old address with another token: nothing
      // changes.
      await waitUntil(
        () => player.state.network.wait.attempt >= 3,
        timeout: const Duration(seconds: 30),
        reason: () => describe(),
      );
      expect(server.gets('/a.flac'), hasLength(1), reason: describe());
      expect(asked, [false, false], reason: describe());
      expect(moved.gets('/home/a.flac'), isEmpty);
      final stopped = player.state.playback.position;
      positions.clear();
      away = true;
      // The index can move before the end is told, and the stop is the player
      // that opens the entry again.
      await waitUntil(
        () =>
            player.state.playback.playlist.index == 1 &&
            ended.any((e) => e.reason != MpvEndFileReason.stop),
        timeout: const Duration(seconds: 30),
        reason: () => '${describe()}\n${moved.describe()}',
      );
      final first = ended.lastWhere((e) => e.media?.uri == 'track://1');
      expect(first.reason, MpvEndFileReason.eof, reason: describe());
      expect(first.readError, isFalse, reason: describe());
      expect(asked, everyElement(isFalse), reason: describe());
      expect(
        positions,
        everyElement(greaterThanOrEqualTo(stopped)),
        reason: 'from where it stopped, $stopped',
      );
      expect(errors.whereType<EndFileError>(), isEmpty, reason: describe());
    }, timeout: const Timeout(Duration(seconds: 90)));

    group('an HLS stream whose server goes away during a segment', () {
      // FFmpeg asks for the next segment while it reads one: whether that
      // request comes before the server goes is a matter of a millisecond, so
      // each order is a case of its own.
      for (final ahead in [true, false]) {
        test('is held on the segment and read on from it when the server is '
            'back, losing none, the next one ${ahead ? 'already' : 'not yet'} '
            'asked for', () async {
          // Eight packed AAC segments, each the same ADTS file: the HLS
          // demuxer reads them as one stream.
          const segments = 8;
          final aac = File(aacPath).readAsBytesSync();
          final playlist = StringBuffer(
            '#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:2\n'
            '#EXT-X-MEDIA-SEQUENCE:0\n',
          );
          for (var i = 0; i < segments; i++) {
            playlist.write('#EXTINF:1.044900,\ns$i.aac\n');
          }
          playlist.write('#EXT-X-ENDLIST\n');
          await server.close();
          server = await RangeHttpServer.start({
            'a.m3u8': Uint8List.fromList(playlist.toString().codeUnits),
            for (var i = 0; i < segments; i++) 's$i.aac': aac,
          });
          server.cutOnce['s5.aac'] = aac.length ~/ 2;
          server.outageAfterDrop = true;
          if (ahead) {
            server.cutAfterGet['s5.aac'] = 's6.aac';
          } else {
            await player.sendRawCommand([
              'change-list',
              'demuxer-lavf-o',
              'append',
              'http_multiple=0',
            ]);
          }
          await player.openAll([
            Media(server.url('a.m3u8')),
            Media(shortPath),
          ], play: true);
          await waitUntil(
            () => player.state.network.wait.phase == NetworkWaitPhase.waiting,
            timeout: const Duration(seconds: 30),
            reason: () => describe(),
          );
          expect(player.state.playback.playlist.index, 0, reason: describe());
          expect(
            server.gets('/s6.aac'),
            ahead ? hasLength(1) : isEmpty,
            reason: 'the segment after the cut\n${describe()}',
          );
          server.comeBack();
          await waitUntil(
            () => player.state.playback.playlist.index == 1,
            timeout: const Duration(seconds: 30),
            reason: () => describe(),
          );
          final first = ended.firstWhere(
            (e) => e.media?.uri == server.url('a.m3u8'),
          );
          expect(first.reason, MpvEndFileReason.eof, reason: describe());
          expect(first.readError, isFalse, reason: describe());
          expect(first.skippedSegments, 0, reason: describe());
          expect(
            server.gets('/s7.aac').where((r) => r.completed),
            isNotEmpty,
            reason: 'read to the last segment\n${describe()}',
          );
          // The cut segment is read again, before the reading goes further.
          final again = server.gets('/s5.aac').where((r) => r.completed);
          expect(again, hasLength(1), reason: describe());
          expect(
            server.gets('/s7.aac').first.at.isBefore(again.single.at),
            isFalse,
            reason: 'read past the cut\n${describe()}',
          );
          expect(errors.whereType<EndFileError>(), isEmpty, reason: describe());
        }, timeout: const Timeout(Duration(seconds: 90)));
      }
    });

    group('turned off while the core holds an entry', () {
      test('the entry ends as cut short and the next one plays, as up to '
          '0.8', () async {
        server.dropAfterBytes = flac.length ~/ 2;
        server.outageAfterDrop = true;
        await player.openAll([
          Media(server.url('a.flac'), streamLavfOptions: noRetry),
          Media(shortPath),
        ], play: true);
        await waitUntil(
          () => player.state.network.wait.phase == NetworkWaitPhase.waiting,
          timeout: const Duration(seconds: 15),
          reason: () => describe(),
        );
        final completed = player.stream.completed
            .firstWhere((c) => c)
            .timeout(const Duration(seconds: 20));
        await player.setNetworkRecovery(NetworkRecovery.off);
        await completed;
        expect(player.state.network.wait, NetworkWait.none);
        // The index and the end come on two streams.
        await waitUntil(
          () => indexes.isNotEmpty && indexes.last == 1,
          reason: () => describe(),
        );
        final first = ended.firstWhere(
          (e) => e.media?.uri == server.url('a.flac'),
        );
        expect(first.reason, MpvEndFileReason.eof, reason: describe());
        expect(first.readError, isTrue, reason: describe());
        expect(errors.whereType<NetworkError>(), isEmpty, reason: describe());
      }, timeout: const Timeout(Duration(seconds: 60)));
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
          reason: () => describe(),
        );
        // The first open has timed out, and the entry waits.
        await waitUntil(
          () => player.state.network.wait.phase == NetworkWaitPhase.waiting,
          timeout: const Duration(seconds: 15),
          reason: () => describe(),
        );
        await Future<void>.delayed(const Duration(milliseconds: 500));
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
        // The index and the end come on two streams.
        await waitUntil(
          () => indexes.isNotEmpty && indexes.last == 1,
          reason: () => describe(),
        );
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

    group('a server that answers with an error it may not give again', () {
      // The first GET is answered with [status], the next one with the file.
      Future<void> playsOnTheSecondTry(int status, NetworkCause cause) async {
        server.statusOnce['a.flac'] = status;
        final completed = player.stream.completed
            .firstWhere((c) => c)
            .timeout(const Duration(seconds: 30));
        await player.openAll([
          Media(server.url('a.flac'), streamLavfOptions: noRetry),
          Media(shortPath),
        ], play: true);
        await completed;
        // The index and the end come on two streams.
        await waitUntil(
          () => indexes.isNotEmpty && indexes.last == 1,
          reason: () => describe(),
        );
        expect(
          waits.where((w) => w.phase == NetworkWaitPhase.waiting).first.cause,
          cause,
          reason: describe(),
        );
        expect(server.gets('/a.flac'), hasLength(2), reason: describe());
        expect(
          server.gets('/a.flac').last.completed,
          isTrue,
          reason: 'the entry was read whole on the second try\n${describe()}',
        );
        expect(waitingIndexes.where((i) => i != 0), isEmpty);
        expect(errors, isEmpty, reason: 'the first attempt did not fail');
      }

      test(
        'a 503 waits as an error of the server',
        () => playsOnTheSecondTry(503, NetworkCause.server),
        timeout: const Timeout(Duration(seconds: 60)),
      );

      test(
        'a 408 waits as an error of the server',
        () => playsOnTheSecondTry(408, NetworkCause.server),
        timeout: const Timeout(Duration(seconds: 60)),
      );

      test(
        'a 403 waits as a refused request',
        () => playsOnTheSecondTry(403, NetworkCause.blocked),
        timeout: const Timeout(Duration(seconds: 60)),
      );
    });

    group('a server that stays down', () {
      setUp(() async {
        await player.setNetworkRecovery(
          const NetworkRecovery(giveUpAfter: Duration(seconds: 3)),
        );
      });

      test('each failed attempt is a NetworkError; past the budget the '
          'player gives up paused on the entry, and play() plays it once '
          'the server is back', () async {
        server.goDown(const Duration(minutes: 5));
        await player.openAll([
          Media(server.url('a.flac'), streamLavfOptions: noRetry),
          Media(shortPath),
        ], play: true);
        await waitUntil(
          () => player.state.network.wait.phase == NetworkWaitPhase.givenUp,
          timeout: const Duration(seconds: 20),
          reason: () => describe(),
        );
        final s = player.state;
        expect(s.playback.playWhenReady, isFalse, reason: describe());
        expect(s.network.buffering, isFalse, reason: describe());
        expect(s.playback.playlist.index, 0, reason: describe());
        expect(server.refused, greaterThanOrEqualTo(2), reason: describe());
        final failures = errors.whereType<NetworkError>().toList();
        expect(failures, isNotEmpty, reason: describe());
        expect(failures.last.givenUp, isTrue, reason: describe());
        expect(
          failures.where((e) => !e.givenUp).map((e) => e.attempt),
          orderedEquals([for (var n = 1; n < failures.length; n++) n]),
          reason: 'one error per failed attempt\n${describe()}',
        );
        expect(
          failures.every((e) => e.cause == NetworkCause.network),
          isTrue,
          reason: describe(),
        );
        expect(
          failures.first.media?.uri,
          server.url('a.flac'),
          reason: describe(),
        );
        expect(errors.whereType<EndFileError>(), isEmpty, reason: describe());
        // Given up, nothing is tried any more.
        final refused = server.refused;
        await Future<void>.delayed(const Duration(seconds: 3));
        expect(server.refused, refused, reason: describe());

        server.comeBack();
        final completed = player.stream.completed
            .firstWhere((c) => c)
            .timeout(const Duration(seconds: 30));
        await player.play();
        await completed;
        expect(
          server.gets('/a.flac').where((r) => r.completed),
          isNotEmpty,
          reason: describe(),
        );
        expect(indexes.last, 1, reason: describe());
        expect(player.state.network.wait, NetworkWait.none);
      }, timeout: const Timeout(Duration(seconds: 90)));

      test('retry() tries at once, given up', () async {
        server.goDown(const Duration(minutes: 5));
        await player.open(
          Media(server.url('a.flac'), streamLavfOptions: noRetry),
          play: true,
        );
        await waitUntil(
          () => player.state.network.wait.phase == NetworkWaitPhase.givenUp,
          timeout: const Duration(seconds: 20),
          reason: () => describe(),
        );
        server.comeBack();
        final before = server.gets('/a.flac').length;
        await player.retry();
        await waitUntil(
          () => server.gets('/a.flac').length > before,
          reason: () => 'retry() opened the entry again\n${describe()}',
        );
        await waitUntil(
          () => player.state.network.wait.phase == NetworkWaitPhase.none,
          timeout: const Duration(seconds: 10),
          reason: () => describe(),
        );
        expect(player.state.playback.playlist.index, 0);
      }, timeout: const Timeout(Duration(seconds: 60)));

      test('next() leaves the entry for the next one, which plays', () async {
        server.goDown(const Duration(minutes: 5));
        await player.openAll([
          Media(server.url('a.flac'), streamLavfOptions: noRetry),
          Media(shortPath),
        ], play: true);
        await waitUntil(
          () => player.state.network.wait.phase == NetworkWaitPhase.waiting,
          timeout: const Duration(seconds: 10),
          reason: () => describe(),
        );
        final completed = player.stream.completed
            .firstWhere((c) => c)
            .timeout(const Duration(seconds: 20));
        await player.next();
        await completed;
        // The index and the end come on two streams.
        await waitUntil(
          () => indexes.isNotEmpty && indexes.last == 1,
          reason: () => describe(),
        );
        expect(player.state.network.wait, NetworkWait.none);
        // The entry left is not tried again.
        final refused = server.refused;
        await Future<void>.delayed(const Duration(seconds: 2));
        expect(server.refused, refused, reason: describe());
      }, timeout: const Timeout(Duration(seconds: 60)));

      test(
        'off, the entry fails and the next one plays, as up to 0.8',
        () async {
          await player.setNetworkRecovery(NetworkRecovery.off);
          server.goDown(const Duration(minutes: 5));
          final completed = player.stream.completed
              .firstWhere((c) => c)
              .timeout(const Duration(seconds: 20));
          await player.openAll([
            Media(server.url('a.flac'), streamLavfOptions: noRetry),
            Media(shortPath),
          ], play: true);
          await completed;
          expect(indexes.last, 1, reason: describe());
          expect(errors.whereType<EndFileError>(), hasLength(1));
          expect(errors.whereType<NetworkError>(), isEmpty);
          expect(server.refused, 1, reason: describe());
        },
        timeout: const Timeout(Duration(seconds: 60)),
      );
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
        // The index and the end come on two streams.
        await waitUntil(
          () => indexes.isNotEmpty && indexes.last == 1,
          reason: () => describe(),
        );
        expect(ended.first.reason, MpvEndFileReason.error, reason: describe());
      }

      test('a 404', () => skips(server.url('missing.flac')));

      test('a missing file', () => skips('$dir/does_not_exist.flac'));

      test('a file that is not audio', () => skips('$dir/../../pubspec.yaml'));
    });
  });
}
