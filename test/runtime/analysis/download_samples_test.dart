// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// The samples of a track that is still downloading, on the real engine: they
// are those of the file, and the server is asked once.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/setter_test_helpers.dart';
import '../../_helpers/wav_builder.dart';

const _rate = 48000;
const _perSecond = 2 << 20;

/// Serves [bytes] at [_perSecond] bytes a second, and counts the requests.
final class _SlowServer {
  _SlowServer(this.bytes, {required this.ranges});

  final Uint8List bytes;
  final bool ranges;
  final List<int> asked = [];
  late final HttpServer _server;

  String get url => 'http://127.0.0.1:${_server.port}/a.wav';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) => unawaited(_answer(request)));
  }

  Future<void> stop() => _server.close(force: true);

  Future<void> _answer(HttpRequest request) async {
    final range = !ranges
        ? null
        : RegExp(
            r'bytes=(\d+)-',
          ).firstMatch(request.headers.value('range') ?? '');
    final from = int.parse(range?.group(1) ?? '0');
    asked.add(from);
    final response = request.response
      ..bufferOutput = false
      ..statusCode = range == null ? 200 : 206
      ..contentLength = bytes.length - from;
    if (ranges) response.headers.set('accept-ranges', 'bytes');
    if (range != null) {
      response.headers.set(
        'content-range',
        'bytes $from-${bytes.length - 1}/${bytes.length}',
      );
    }
    const step = _perSecond ~/ 50;
    try {
      for (var at = from; at < bytes.length; at += step) {
        response.add(
          Uint8List.sublistView(bytes, at, math.min(at + step, bytes.length)),
        );
        await response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await response.close();
    } on Object {
      // The player hung up.
    }
  }
}

void main() {
  runtimeSuite(() {
    libmpvReleaseGroup(37, 'the samples of a download', () {
      late Float32List left, right;
      late Uint8List file;
      late Player player;
      late _SlowServer server;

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

      Future<void> open({required bool ranges}) async {
        server = _SlowServer(file, ranges: ranges);
        await server.start();
        player = await buildPlayer();
        await player.open(Media(server.url), play: false);
      }

      tearDown(() async {
        await player.dispose();
        await server.stop();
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
          expect(server.asked, [0]);
          final result = await player.analysis.analyze(0).last;
          expect(result.duration, const Duration(seconds: 20));
          expect(result.loudness?.state, LoudnessScanState.ready);
          expect(server.asked, [0]);
        });
      }

      test(
        'a read far ahead waits in a stream, and lets others pass',
        () async {
          await open(ranges: false);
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
          expect(server.asked, [0]);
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
          server = _SlowServer(file, ranges: ranges);
          await server.start();
          player = await buildPlayer();
          await player.setPrefetchPlaylist(true);
          await player.openAll([
            Media(first.path),
            Media(server.url),
          ], play: false);
          await waitUntil(
            () => server.asked.isNotEmpty,
            reason: 'the prefetch',
          );
          final result = await player.analysis.analyze(1).last;
          expect(result.duration, const Duration(seconds: 20));
          final track = await player.analysis.openTrack(index: 1);
          final (total, _) = await (readAll(track), player.jump(1)).wait;
          expect(total, left.length);
          expect(server.asked, [0]);
        });
      }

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
        expect(server.asked, [0]);
      });
    });
  });
}
