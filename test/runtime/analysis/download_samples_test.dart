// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// The samples of a track that is still downloading, on the real engine: they
// are those of the file, and the server is asked once.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/range_http_server.dart';
import '../../_helpers/setter_test_helpers.dart';
import '../../_helpers/wav_builder.dart';

const _rate = 48000;

/// Bytes of the server a second: the 20 s take four.
const _perSecond = 2 << 20;

void main() {
  runtimeSuite(() {
    libmpvReleaseGroup(37, 'the samples of a download', () {
      late Float32List left, right;
      late Uint8List file;
      late Player player;
      late RangeHttpServer server;

      setUpAll(() {
        final random = math.Random(5);
        left = Float32List(_rate * 20);
        right = Float32List(_rate * 20);
        for (var i = 0; i < left.length; i++) {
          left[i] = random.nextDouble() - 0.5;
          right[i] = random.nextDouble() * 0.5;
        }
        file = wav([left, right]);
      });

      Future<void> serve({required bool ranges}) async {
        server = await RangeHttpServer.start({
          'a.wav': file,
        }, mode: ranges ? ServeMode.ranges : ServeMode.noRanges);
        server.bytesPerSecond = _perSecond;
        player = await buildPlayer();
      }

      Future<void> open({required bool ranges}) async {
        await serve(ranges: ranges);
        await player.open(Media(server.url('a.wav')), play: false);
      }

      /// Where in the file each request began.
      List<int> asked() => [for (final r in server.gets('/a.wav')) r.start];

      tearDown(() async {
        await player.dispose();
        await server.close();
      });

      void expectFile(SampleRange range) {
        for (var i = 0; i < range.count; i++) {
          if (range.samples[i * 2] != left[range.first + i] ||
              range.samples[i * 2 + 1] != right[range.first + i]) {
            fail('sample ${range.first + i} is another one');
          }
        }
      }

      Future<int> readAll(TrackSamples track) async {
        for (var first = 0; ;) {
          final range = await track.read(first: first, count: 70001);
          expectFile(range);
          first += range.count;
          if (range.isLast) return first;
        }
      }

      for (final ranges in [true, false]) {
        final from = ranges ? 'a file' : 'a stream that cannot seek';
        test('$from is read as it comes, in one download', () async {
          await open(ranges: ranges);
          final track = await player.analysis.openTrack();
          expect(track.growth.growing, !ranges);
          expect(await readAll(track), left.length);
          expect(track.growth.growing, isFalse);
          expect(track.growth.samples, left.length);
          expect(asked(), [0]);
          final result = await player.analysis.analyze(0).last;
          expect(result.duration, const Duration(seconds: 20));
          expect(result.loudness?.state, LoudnessScanState.ready);
          expect(asked(), [0]);
        });
      }

      test(
        'a read far ahead waits in a stream, and lets others pass',
        () async {
          await serve(ranges: false);
          server.bytesPerSecond = _perSecond ~/ 2;
          await player.open(Media(server.url('a.wav')), play: false);
          final track = await player.analysis.openTrack();
          var done = false;
          final far = track.read(first: left.length - 100, count: 100)
            ..then((_) => done = true).ignore();
          expectFile(await track.read(first: 0, count: 1000));
          expect(done, isFalse);
          final range = await far;
          expect(range.count, 100);
          expect(range.isLast, isTrue);
          expectFile(range);
          expect(asked(), [0]);
        },
      );

      for (final ranges in [true, false]) {
        final what = ranges ? 'file' : 'stream';
        test('the $what that comes next is measured as the prefetch '
            'downloads it, in one download', () async {
          final dir = await Directory.systemTemp.createTemp('mak_next');
          addTearDown(() => dir.delete(recursive: true));
          final first = File('${dir.path}/first.wav');
          await first.writeAsBytes(
            wav([left.sublist(0, _rate), right.sublist(0, _rate)]),
          );
          await serve(ranges: ranges);
          await player.setPrefetchPlaylist(true);
          await player.openAll([
            Media(first.path),
            Media(server.url('a.wav')),
          ], play: false);
          await waitUntil(() => asked().isNotEmpty, reason: 'the prefetch');
          final result = await player.analysis.analyze(1).last;
          expect(result.duration, const Duration(seconds: 20));
          final track = await player.analysis.openTrack(index: 1);
          final (total, _) = await (readAll(track), player.jump(1)).wait;
          expect(total, left.length);
          expect(asked(), [0]);
        });
      }

      test('growth is what can be read without waiting', () async {
        await open(ranges: false);
        final track = await player.analysis.openTrack();
        var last = 0;
        while (track.growth.growing) {
          final there = track.growth.samples;
          expect(there, greaterThanOrEqualTo(last));
          if (there > last) {
            // The download goes on for longer than a read of what is there.
            final count = math.min(there - last, track.maxCount);
            final watch = Stopwatch()..start();
            expectFile(await track.read(first: last, count: count));
            expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
            last += count;
          }
          await waitUntil(
            () => track.growth.samples > last || !track.growth.growing,
            reason: 'more of the download, past $last',
          );
        }
        expect(track.growth.samples, left.length);
        expect(asked(), [0]);
      }, tags: 'alone');

      test('stream.loudnessScan has what analyze measured', () async {
        await open(ranges: true);
        final result = await player.analysis.analyze(0).last;
        final scan = await player.stream.loudnessScan
            .firstWhere((s) => s?.state == LoudnessScanState.ready)
            .timeout(const Duration(seconds: 10));
        expect(scan?.integrated, result.loudness?.integrated);
        expect(scan?.truePeak, result.loudness?.truePeak);
        expect(asked(), [0]);
      });

      test('a paused player lets a stream be read to its end', () async {
        await open(ranges: false);
        final track = await player.analysis.openTrack();
        expect(await readAll(track), left.length);
        expect(player.state.playback.position, Duration.zero);
        // And again from its start: nothing was thrown away.
        expect(await readAll(track), left.length);
        expect(asked(), [0]);
      });

      test('two tracks open at once share the download', () async {
        await open(ranges: false);
        final one = await player.analysis.openTrack();
        final two = await player.analysis.openTrack();
        final totals = await Future.wait([readAll(one), readAll(two)]);
        expect(totals, [left.length, left.length]);
        expect(asked(), [0]);
      });

      test('the waveform of a stream is that of its samples', () async {
        await open(ranges: false);
        final track = await player.analysis.openTrack();
        final bins = await track
            .waveform(first: 0, bins: left.length ~/ 512, samplesPerBin: 512)
            .toList();
        expect(bins.fold<int>(0, (n, s) => n + s.bins), left.length ~/ 512);
        for (final slice in bins) {
          for (var b = 0; b < slice.bins; b += 7) {
            final at = slice.first + b * 512;
            final of = left.sublist(at, at + 512);
            expect(slice.min[b * 2], of.reduce(math.min));
            expect(slice.max[b * 2], of.reduce(math.max));
          }
        }
        expect(asked(), [0]);
      });
    });
  });
}
