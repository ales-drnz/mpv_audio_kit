// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// How a wait for the network ends, and what the user does meanwhile, on the
// real core and in real time: the order of its events is what these tests
// are about (the position it drops while an entry opens, the duration of a
// live stream it raises as it reads, the cache end it reports late).
//
// FFmpeg's own retries are off, as in network_recovery_test.dart.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '../../_helpers/range_http_server.dart';
import '../../_helpers/setter_test_helpers.dart';
import '../../_helpers/wav_builder.dart';

void main() {
  final dir = '${Directory.current.path}/test/fixtures';
  final flacPath = '$dir/sine_5s.flac';
  final aacPath = '$dir/codec/aac_adts_44100.aac';
  const noRetry = {'reconnect': '0', 'reconnect_on_network_error': '0'};
  const bytesPerSecond = 16000;

  runtimeSuite(fixturePath: flacPath, extraFixtures: [aacPath], () {
    late RangeHttpServer server;
    late Player player;
    late List<PlayerError> errors;

    setUp(() async {
      final adts = File(aacPath).readAsBytesSync();
      final live = BytesBuilder();
      for (var n = 0; n < 60; n++) {
        live.add(adts);
      }
      // Two minutes, 16000 bytes a second.
      final track = wav(
        [List.filled(120 * 8000, 0)],
        rate: 8000,
        bits: 16,
        isFloat: false,
      );
      server = await RangeHttpServer.start({
        'a.wav': track,
        'b.wav': track,
        'live.aac': live.takeBytes(),
      });
      player = await buildPlayer(configuration: const PlayerConfiguration());
      errors = [];
      final sub = player.stream.error.listen((e) {
        if (e is! LogError) errors.add(e);
      });
      addTearDown(() async {
        await sub.cancel();
        await player.dispose();
        await server.close();
      });
    });

    String describe() =>
        '${server.describeTimeline()}\nerrors: $errors\n'
        'wait: ${player.state.network.wait}\n'
        'position ${player.state.playback.position}, cache '
        '${player.state.network.buffer}, duration '
        '${player.state.playback.duration}, playing '
        '${player.state.playback.playing}, playWhenReady '
        '${player.state.playback.playWhenReady}';

    Future<void> until(bool Function() done, {int seconds = 20}) => waitUntil(
      done,
      timeout: Duration(seconds: seconds),
      reason: () => describe(),
    );

    Media media(String name) =>
        Media(server.url(name), streamLavfOptions: noRetry);

    bool waiting() =>
        player.state.network.wait.phase == NetworkWaitPhase.waiting;

    // Plays on past [position], or stops trying to: well past the budget.
    Future<void> playsPast(Duration position) => until(
      () =>
          player.state.playback.position > position ||
          !player.state.playback.playWhenReady,
    );

    test('a cut mended while the cache plays never pauses the track', () async {
      await player.setNetworkRecovery(
        const NetworkRecovery(giveUpAfter: Duration(seconds: 3)),
      );
      server.cutAtOffset = 60 * bytesPerSecond;
      await player.open(media('a.wav'), play: true);
      await until(
        () => player.state.network.wait.phase == NetworkWaitPhase.reading,
      );
      await playsPast(const Duration(seconds: 8));
      expect(player.state.playback.playWhenReady, isTrue, reason: describe());
      expect(player.state.playback.playing, isTrue, reason: describe());
      expect(player.state.network.wait, NetworkWait.none, reason: describe());
      expect(errors, isEmpty, reason: describe());
    });

    test('an outage the cache covers does not pause what it plays', () async {
      await player.setNetworkRecovery(
        const NetworkRecovery(giveUpAfter: Duration(seconds: 3)),
      );
      server
        ..cutAtOffset = 60 * bytesPerSecond
        ..outageAfterDrop = true;
      await player.open(media('a.wav'), play: true);
      await until(() => server.refused > 0);
      await playsPast(const Duration(seconds: 8));
      expect(player.state.playback.playWhenReady, isTrue, reason: describe());
      expect(player.state.playback.playing, isTrue, reason: describe());
    });

    test('the cache that runs out while the host does not answer an attempt '
        'is a wait, with its budget', () async {
      await player.setNetworkRecovery(
        const NetworkRecovery(giveUpAfter: Duration(seconds: 2)),
      );
      // The attempt of the first second hangs well past the end of the cache.
      await player.setNetworkTimeout(const Duration(seconds: 12));
      server
        ..cutAtOffset = 4 * bytesPerSecond
        ..outageAfterDrop = true;
      await player.open(media('a.wav'), play: true);
      await until(
        () => player.state.network.wait.phase == NetworkWaitPhase.reading,
      );
      server
        ..comeBack()
        ..blackhole = true;
      await until(() => player.state.network.pausedForCache);
      final dry = Stopwatch()..start();
      await until(waiting);
      expect(dry.elapsed, lessThan(const Duration(seconds: 1)));
      expect(player.state.network.buffering, isTrue, reason: describe());
      await until(
        () => player.state.network.wait.phase == NetworkWaitPhase.givenUp,
      );
      expect(dry.elapsed, lessThan(const Duration(seconds: 6)));
      expect(player.state.playback.playWhenReady, isFalse, reason: describe());
    }, tags: 'alone');

    // As the player is out of the box, on a server that tells the length and
    // takes no ranges.
    for (final (at, keeps) in [(0.5, true), (0.9, false)]) {
      test('a server without ranges, cut at ${(at * 100).round()} %: '
          '${keeps ? 'the player gives up on the entry at once' : 'in its '
                    'last second the entry ends'}', () async {
        final flac = File(flacPath).readAsBytesSync();
        await server.close();
        server = await RangeHttpServer.start({
          'a.flac': flac,
        }, mode: ServeMode.noRanges);
        server.dropAfterBytes = (flac.length * at).round();
        await player.openAll([
          Media(server.url('a.flac')),
          Media('$dir/sine_440hz_1s.wav'),
        ], play: true);
        await until(
          () => keeps
              ? player.state.network.wait.phase == NetworkWaitPhase.givenUp
              : player.state.playback.completed,
        );
        expect(
          player.state.playback.playlist.index,
          keeps ? 0 : 1,
          reason: describe(),
        );
        expect(
          player.state.playback.playWhenReady,
          isFalse,
          reason: describe(),
        );
        expect(
          errors.whereType<NetworkError>().where((e) => e.givenUp),
          hasLength(keeps ? 1 : 0),
          reason: describe(),
        );
      });
    }

    test('an entry whose source resolver has no server waits, and plays '
        'once it has', () async {
      var up = false;
      var asked = 0;
      await player.setSourceResolver((request) {
        asked++;
        if (!up) throw const SocketException('no server');
        return server.url('a.wav');
      });
      await player.openAll(const [
        Media('resolve://1'),
        Media('resolve://2'),
      ], play: true);
      await until(() => player.state.network.wait.attempt >= 1);
      expect(player.state.playback.playlist.index, 0, reason: describe());
      expect(player.state.network.wait.cause, NetworkCause.network);
      expect(errors.whereType<EndFileError>(), isEmpty, reason: describe());
      up = true;
      await until(
        () => player.state.playback.position > const Duration(seconds: 1),
      );
      expect(player.state.playback.playlist.index, 0, reason: describe());
      expect(player.state.network.wait, NetworkWait.none, reason: describe());
      expect(asked, greaterThan(1));
    });

    for (final failed in [1, 2]) {
      test(
        'a live HLS cut in a segment asks for it again, and does not start '
        'over, after $failed failed ${failed == 1 ? 'attempt' : 'attempts'}',
        () async {
          final live = StringBuffer(
            '#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:2\n'
            '#EXT-X-MEDIA-SEQUENCE:0\n',
          );
          for (var i = 0; i < 8; i++) {
            live.write('#EXTINF:1.044900,\ns$i.aac\n');
          }
          final adts = File(aacPath).readAsBytesSync();
          await server.close();
          server = await RangeHttpServer.start({
            'live.m3u8': Uint8List.fromList(live.toString().codeUnits),
            for (var i = 0; i < 8; i++) 's$i.aac': adts,
          });
          // A live playlist starts three segments before its end.
          server
            ..cutOnce['s6.aac'] = adts.length ~/ 2
            ..outageAfterDrop = true;
          await player.open(media('live.m3u8'), play: true);
          await until(waiting);
          await until(() => player.state.network.wait.attempt >= failed);
          final opened = server.gets('/s5.aac').length;
          server.comeBack();
          await until(
            () =>
                server.gets('/s7.aac').isNotEmpty &&
                player.state.playback.position > const Duration(seconds: 2),
          );
          expect(server.gets('/s5.aac'), hasLength(opened), reason: describe());
          expect(errors.whereType<EndFileError>(), isEmpty, reason: describe());
        },
      );
    }

    test('a refused entry whose open again fails too goes on from where it '
        'stopped, once the server takes it', () async {
      server
        ..bytesPerSecond = 2 * bytesPerSecond
        ..cutAtOffset = 3 * bytesPerSecond
        ..statusAfterDrop = 403;
      var furthest = Duration.zero;
      final before = player.stream.position.listen((p) {
        if (p > furthest) furthest = p;
      });
      addTearDown(before.cancel);
      // The attempts to read on can fail twice while the cache still plays:
      // only an open that fails ends the file with an error.
      var refusedOpens = 0;
      final ends = player.stream.endFile.listen((e) {
        if (e.reason == MpvEndFileReason.error) refusedOpens++;
      });
      addTearDown(ends.cancel);
      await player.open(media('a.wav'), play: true);
      await until(() => refusedOpens > 0 && errors.length >= 2);
      expect(waiting(), isTrue, reason: describe());
      final stopped = furthest;
      final played = <Duration>[];
      final sub = player.stream.position.listen((p) {
        if (p > Duration.zero) played.add(p);
      });
      addTearDown(sub.cancel);
      server.comeBack();
      await until(
        () => player.state.playback.position > const Duration(seconds: 3),
      );
      // Neither its start nor what the output played out after the hold
      // plays again.
      expect(
        played.reduce((a, b) => a < b ? a : b),
        greaterThan(stopped - const Duration(milliseconds: 200)),
        reason: describe(),
      );
      await until(() => player.state.network.wait == NetworkWait.none);
    });

    test('a refused entry that opens again keeps the A-B points, the chapters '
        'and the track the app gave it', () async {
      server
        ..bytesPerSecond = 2 * bytesPerSecond
        ..cutAtOffset = 3 * bytesPerSecond
        ..statusAfterDrop = 403;
      await player.open(media('a.wav'), play: true);
      await until(() => player.state.playback.position > Duration.zero);
      await player.setAbLoopA(const Duration(seconds: 2));
      await player.setAbLoopB(const Duration(seconds: 5));
      await player.setChapters(const [
        Chapter(time: Duration.zero, title: 'one'),
        Chapter(time: Duration(seconds: 4), title: 'two'),
      ]);
      await player.addAudioTrack(Media(flacPath), select: false);
      await until(() => player.state.file.tracks.length == 2);
      final file = player.state.file;
      await until(() => errors.length >= 2);
      server.comeBack();
      await until(
        () => player.state.playback.position > const Duration(seconds: 4),
      );
      expect(player.state.file.chapters, file.chapters, reason: describe());
      expect(
        [for (final t in player.state.file.tracks) (t.id, t.selected)],
        [for (final t in file.tracks) (t.id, t.selected)],
        reason: describe(),
      );
      // The loop goes back to A.
      await until(
        () => player.state.playback.position < const Duration(seconds: 3),
      );
      expect(player.state.playback.abLoopB, const Duration(seconds: 5));
    });

    for (final forced in [false, true]) {
      test('a live stream that drops opens again'
          '${forced ? ', also with force-seekable' : ''}', () async {
        if (forced) await player.setRawProperty('force-seekable', 'yes');
        server
          ..mode = ServeMode.chunked
          ..bytesPerSecond = 40000
          ..cutAtOffset = 80000
          ..outageAfterDrop = true;
        await player.open(media('live.aac'), play: true);
        await until(waiting);
        await until(() => errors.isNotEmpty);
        expect(waiting(), isTrue, reason: describe());
        server.comeBack();
        await until(() => server.gets('/live.aac').length >= 2);
        await until(() => player.state.network.wait == NetworkWait.none);
        expect(player.state.playback.playWhenReady, isTrue, reason: describe());
      });
    }

    test('a Retry-After told while the cache plays gives up giveUpAfter '
        'past the stop', () async {
      await player.setNetworkRecovery(
        const NetworkRecovery(giveUpAfter: Duration(seconds: 3)),
      );
      server
        ..bytesPerSecond = 2 * bytesPerSecond
        ..cutAtOffset = 3 * bytesPerSecond
        ..statusAfterDrop = 503
        ..retryAfter = '60';
      await player.open(media('a.wav'), play: true);
      await until(waiting);
      await until(
        () => player.state.network.wait.phase == NetworkWaitPhase.givenUp,
        seconds: 6,
      );
    });

    test(
      'playing is true again after a hold with the cache pause off',
      () async {
        await player.setCache(const CacheSettings(pause: false));
        server
          ..bytesPerSecond = 2 * bytesPerSecond
          ..cutAtOffset = 3 * bytesPerSecond
          ..outageAfterDrop = true;
        await player.open(media('a.wav'), play: true);
        await until(waiting);
        expect(player.state.playback.playing, isFalse, reason: describe());
        server.comeBack();
        await until(() => player.state.network.wait == NetworkWait.none);
        await until(() => player.state.playback.playing, seconds: 5);
      },
    );

    test(
      'replace() of an entry that waits to open plays the new one',
      () async {
        server.statuses['a.wav'] = List.filled(20, 503, growable: true);
        await player.openAll([media('a.wav'), media('live.aac')], play: true);
        await until(waiting);
        await player.replace(0, media('b.wav'));
        await until(
          () => player.state.playback.position > const Duration(seconds: 1),
        );
        expect(server.gets('/b.wav'), isNotEmpty, reason: describe());
        expect(player.state.playback.playlist.index, 0, reason: describe());
        expect(player.state.playback.playlist.items, hasLength(2));
        expect(player.state.playback.playWhenReady, isTrue, reason: describe());
        expect(player.state.network.wait, NetworkWait.none, reason: describe());
      },
    );

    // The loop goes back to a start that is no longer cached, and its seek
    // fails: the core stands at zero, and the last position the player had
    // is the end of the track.
    test('a loop whose way back fails waits, and the wait ends when the '
        'track plays from its start', () async {
      await player.setDemuxer(
        player.state.settings.demuxer.copyWith(
          maxBytes: 128 * 1024,
          maxBackBytes: 0,
        ),
      );
      await player.setLoop(Loop.file);
      await player.open(media('a.wav'), play: true);
      await until(() => player.state.playback.position > Duration.zero);
      await player.seek(const Duration(seconds: 117));
      await until(
        () => player.state.playback.position > const Duration(seconds: 118),
      );
      server.goDown(const Duration(hours: 1));
      await server.closeOpenConnections();
      await until(waiting);
      server.comeBack();
      await until(
        () => player.state.network.wait == NetworkWait.none,
        seconds: 8,
      );
      expect(
        player.state.playback.position,
        lessThan(const Duration(seconds: 10)),
        reason: describe(),
      );
      expect(player.state.playback.playing, isTrue, reason: describe());
    });

    test('a seek as the attempt starts is where the entry opens', () async {
      server.statuses['a.wav'] = [503];
      final attempt = player.stream.networkWait.firstWhere(
        (w) => w.attempt == 1,
      );
      await player.open(media('a.wav'), play: true);
      await attempt;
      await player.seek(const Duration(seconds: 90));
      await until(() => player.state.playback.position > Duration.zero);
      expect(
        player.state.playback.position,
        greaterThan(const Duration(seconds: 89)),
        reason: describe(),
      );
    });
  });
}
