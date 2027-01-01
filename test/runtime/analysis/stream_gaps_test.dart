// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// What a stream gives to the analysis when a part of it does not come, or
// comes a second time, on the real engine: no sample is numbered over a hole,
// and no read waits for what will not arrive. The segments are raw AAC, whose
// clock steps over nothing, so only the demuxer knows that one was lost.

@TestOn('linux || mac-os || windows')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/pcm_render.dart';
import '../../_helpers/range_http_server.dart';
import '../../_helpers/setter_test_helpers.dart';

final _fixtures = '${Directory.current.path}/test/fixtures/codec';

const _segments = 8;

/// A playlist of [_segments], one that ends or, with [event], one that grows.
Uint8List _playlist({bool event = false}) => utf8.encode(
  [
    '#EXTM3U',
    '#EXT-X-VERSION:3',
    '#EXT-X-TARGETDURATION:2',
    '#EXT-X-MEDIA-SEQUENCE:0',
    '#EXT-X-PLAYLIST-TYPE:${event ? 'EVENT' : 'VOD'}',
    for (var i = 0; i < _segments; i++) ...['#EXTINF:2.0,', 'seg$i.aac'],
    if (!event) '#EXT-X-ENDLIST',
    '',
  ].join('\n'),
);

void main() {
  runtimeSuite(() {
    libmpvReleaseGroup(37, 'a stream with a part missing', () {
      late Uint8List segment;
      late Player player;
      late RangeHttpServer server;

      setUpAll(() async {
        segment = await File('$_fixtures/aac_adts_44100.aac').readAsBytes();
      });

      Future<void> serve({
        Set<int> missing = const {},
        bool event = false,
        ServeMode mode = ServeMode.ranges,
      }) async {
        server = await RangeHttpServer.start({
          'a.m3u8': _playlist(event: event),
          'long.aac': Uint8List.fromList([
            for (var i = 0; i < _segments * 4; i++) ...segment,
          ]),
          for (var i = 0; i < _segments; i++)
            if (!missing.contains(i)) 'seg$i.aac': segment,
        }, mode: mode);
        player = await buildPlayer();
      }

      tearDown(() async {
        await player.dispose();
        await server.close();
      });

      /// The samples up to the end, or up to where the reads stop and why.
      Future<(List<double>, SamplesUnavailableReason?)> readAll(
        TrackSamples track,
      ) async {
        final samples = <double>[];
        try {
          for (var first = 0; ;) {
            final range = await track
                .read(first: first, count: 20000)
                .timeout(const Duration(seconds: 20));
            samples.addAll(range.samples);
            first += range.count;
            if (range.isLast) return (samples, null);
          }
        } on SamplesUnavailableException catch (e) {
          return (samples, e.reason);
        }
      }

      /// The samples of a stream with nothing missing.
      Future<List<double>> whole() async {
        await serve();
        await player.open(Media(server.url('a.m3u8')), play: false);
        final (samples, reason) = await readAll(
          await player.analysis.openTrack(),
        );
        expect(reason, isNull);
        await player.dispose();
        await server.close();
        return samples;
      }

      test('it is read up to the segment that was lost', () async {
        final reference = await whole();
        await serve(missing: {3});
        await player.open(Media(server.url('a.m3u8')), play: false);
        final track = await player.analysis.openTrack();
        final (samples, reason) = await readAll(track);
        expect(reason, SamplesUnavailableReason.notKept);
        expect(samples.length, greaterThan(reference.length * 2 ~/ _segments));
        expect(
          samples.length,
          lessThanOrEqualTo(reference.length * 3 ~/ _segments + 4096),
        );
        expect(samples, reference.sublist(0, samples.length));
        await waitUntil(
          () => !track.growth.growing,
          reason: 'its growth to end',
        );
        await expectLater(
          player.analysis.analyze(0).last,
          throwsA(
            isA<SamplesUnavailableException>().having(
              (e) => e.reason,
              'reason',
              SamplesUnavailableReason.notKept,
            ),
          ),
        );
      });

      test('nothing of it is, without its first segment', () async {
        await serve(missing: {0});
        await player.open(Media(server.url('a.m3u8')), play: false);
        Future<SamplesUnavailableReason?> open() async {
          try {
            return (await readAll(await player.analysis.openTrack())).$2;
          } on SamplesUnavailableException catch (e) {
            return e.reason;
          }
        }

        expect(await open(), SamplesUnavailableReason.notKept);
      });

      test('its end is no end of the track when the last is lost', () async {
        await serve(missing: {_segments - 1});
        await player.open(Media(server.url('a.m3u8')), play: false);
        final (_, reason) = await readAll(await player.analysis.openTrack());
        expect(reason, SamplesUnavailableReason.notKept);
      });

      test('segments asked for again are not joined to the first', () async {
        final reference = await whole();
        await serve();
        server.bytesPerSecond = 40000;
        await player.setNetworkTimeout(const Duration(seconds: 2));
        await player.open(Media(server.url('a.m3u8')), play: false);
        final track = await player.analysis.openTrack();
        await waitUntil(
          () => server.gets('/seg3.aac').isNotEmpty,
          reason: 'the fourth segment',
        );
        // The cut falls inside the segment: FFmpeg tries it again for 11 s,
        // then mpv says that it waits. The server closes each connection as
        // it comes. Refused ones take Windows 2 s each: no fixed time was
        // long enough there.
        var waits = false;
        player.setLogLevel(LogLevel.debug);
        final log = player.stream.log.listen(
          (e) => waits |= e.text.contains('waiting to read again'),
        );
        addTearDown(log.cancel);
        server.goDown(const Duration(minutes: 5));
        await server.closeOpenConnections();
        await waitUntil(
          () => waits,
          timeout: const Duration(seconds: 60),
          reason: 'mpv to wait for the network',
        );
        int asked() => [
          for (var i = 0; i < _segments; i++) server.gets('/seg$i.aac').length,
        ].reduce((a, b) => a + b);
        final before = asked();
        server.bytesPerSecond = null;
        server.comeBack();
        // The player hears of the wait after the log does, and a retry()
        // before that does nothing.
        await waitUntil(() async {
          await player.retry();
          return asked() > before;
        }, reason: 'the download to go on');
        final (samples, reason) = await readAll(track);
        expect(samples, reference.sublist(0, samples.length));
        expect(reason, SamplesUnavailableReason.notKept);
      }, timeout: const Timeout(Duration(seconds: 90)));

      test('a read fails when the player gives the download up', () async {
        await serve(mode: ServeMode.noRanges);
        server.bytesPerSecond = 80000;
        await player.setNetworkRecovery(NetworkRecovery.off);
        await player.open(Media(server.url('long.aac')), play: false);
        final track = await player.analysis.openTrack();
        await track.read(first: 0, count: 1000);
        await server.stopListening();
        await server.closeOpenConnections();
        final (samples, reason) = await readAll(track);
        expect(reason, isNotNull);
        expect(samples, isNotEmpty);
        await waitUntil(
          () => !track.growth.growing,
          reason: 'its growth to end',
        );
      });

      test('a cache on the disk is not read', () async {
        await serve(mode: ServeMode.noRanges);
        await player.setCache(const CacheSettings(onDisk: true));
        await player.open(Media(server.url('long.aac')), play: false);
        await expectLater(
          player.analysis.openTrack(),
          throwsA(isA<SamplesUnavailableException>()),
        );
        expect(server.gets('/long.aac'), hasLength(1));
      });

      for (final next in [false, true]) {
        test('a playlist that grows plays and is read from its start'
            '${next ? ', prefetched too' : ''}', () async {
          await serve(event: true);
          final first = '$_fixtures/flac_44100_16bit.flac';
          await player.setPrefetchPlaylist(next);
          await player.openAll([
            if (next) Media(first),
            Media(
              server.url('a.m3u8'),
              waveformDurationHint: const Duration(seconds: 16),
            ),
          ], play: false);
          if (next) {
            await waitUntil(
              () => server.gets('/seg0.aac').isNotEmpty,
              reason: 'the prefetch',
            );
            await player.jump(1);
          }
          await waitUntil(
            () =>
                player.state.playback.playlist.index == (next ? 1 : 0) &&
                server.gets('/seg${_segments - 1}.aac').isNotEmpty,
            reason: 'the download',
          );
          expect(player.state.playback.position, lessThan(_early));
          final track = await player.analysis.openTrack();
          expect((await track.read(first: 0, count: 1000)).count, 1000);
          expect(server.gets('/seg0.aac'), hasLength(1));
        });
      }
    });

    libmpvReleaseGroup(37, 'an M4A file', () {
      test('is heard from its first sample', () async {
        final dir = await Directory.systemTemp.createTemp('mak_m4a');
        final player = await buildPlayer();
        addTearDown(() => dir.delete(recursive: true));
        addTearDown(player.dispose);
        final path = '$_fixtures/aac_lc_44100.m4a';
        final heard = await PcmRig(player, dir).play(path);
        await player.open(Media(path), play: false);
        final track = await player.analysis.openTrack();
        final range = await track.read(first: 0, count: 20000);
        for (var c = 0; c < track.channels; c++) {
          expect(
            worstError(heard.channels[c], [
              for (var i = 0; i < range.count; i++)
                range.samples[i * track.channels + c],
            ]),
            lessThan(1e-4),
          );
        }
      });
    });
  });
}

const _early = Duration(milliseconds: 500);
