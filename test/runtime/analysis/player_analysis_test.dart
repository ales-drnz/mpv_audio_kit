// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// player.analysis on the real engine: the samples of a file known value by
// value, its waveform, its measures, and entries that do not play yet.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/setter_test_helpers.dart';
import '../../_helpers/wav_builder.dart';

const _rate = 48000;
const _five = Duration(seconds: 5);

Matcher _unavailable(SamplesUnavailableReason reason) =>
    isA<SamplesUnavailableException>().having(
      (e) => e.reason,
      'reason',
      reason,
    );

void main() {
  runtimeSuite(() {
    libmpvReleaseGroup(35, 'player.analysis', () {
      late Directory dir;
      late List<double> left, right;
      late Player player;

      String file(String name) => '${dir.path}/$name';

      setUpAll(() {
        dir = Directory.systemTemp.createTempSync('player_analysis');
        // 30 s: noise, a second of silence at 10 s, a quiet tone from 20 s.
        final random = math.Random(3);
        left = Float32List(_rate * 30);
        right = Float32List(_rate * 30);
        for (var i = 0; i < left.length; i++) {
          final second = i / _rate;
          if (second >= 10 && second < 11) continue;
          final tone = 0.1 * math.sin(2 * math.pi * 440 * i / _rate);
          left[i] = second < 20 ? random.nextDouble() - 0.5 : tone;
          right[i] = second < 20 ? random.nextDouble() * 0.5 : -tone;
        }
        File(file('a.wav')).writeAsBytesSync(wav([left, right]));
        File(file('b.wav')).writeAsBytesSync(
          wav([
            [
              for (var i = 0; i < _rate * 5; i++)
                0.25 * math.sin(2 * math.pi * 1000 * i / _rate),
            ],
          ]),
        );
      });
      tearDownAll(() => dir.deleteSync(recursive: true));

      setUp(() async {
        player = await buildPlayer();
      });
      tearDown(() => player.dispose());

      Future<void> openBoth() async {
        final loaded = player.stream.duration.firstWhere(
          (d) => d > Duration.zero,
        );
        await player.openAll([Media(file('a.wav')), Media(file('b.wav'))]);
        await loaded;
      }

      test('a read gives the samples of the file, in any order', () async {
        await openBoth();
        final track = await player.analysis.openTrack();
        expect((track.sampleRate, track.channels), (_rate, 2));
        expect(track.duration, const Duration(seconds: 30));
        expect(track.seeks, isTrue);
        for (final first in [0, _rate * 25, 12345, _rate * 30 - 700]) {
          final range = await track.read(first: first, count: 700);
          expect(range.count, 700);
          for (var i = 0; i < 700; i++) {
            expect(range.samples[i * 2], left[first + i]);
            expect(range.samples[i * 2 + 1], right[first + i]);
          }
        }
        final end = await track.read(first: _rate * 30 - 10, count: 100);
        expect((end.count, end.isLast), (10, true));
        await track.close();
      });

      test('the waveform is that of the samples at any zoom', () async {
        await openBoth();
        final track = await player.analysis.openTrack();
        for (final (first, bins, perBin) in [
          (0, 1000, 1440),
          (0, 1125, 1280),
          (1234567, 50, 1),
          (_rate * 10, 4, 256),
        ]) {
          var bin = 0;
          await for (final slice in track.waveform(
            first: first,
            bins: bins,
            samplesPerBin: perBin,
          )) {
            for (var b = 0; b < slice.bins; b++, bin++) {
              var low = double.infinity, high = -double.infinity, sum = 0.0;
              for (var i = 0; i < perBin; i++) {
                final v = left[first + bin * perBin + i];
                low = math.min(low, v);
                high = math.max(high, v);
                sum += v * v;
              }
              expect((slice.min[b * 2], slice.max[b * 2]), (low, high));
              expect(slice.rms[b * 2], closeTo(math.sqrt(sum / perBin), 1e-5));
            }
          }
          expect(bin, bins, reason: '$perBin samples a bin');
        }
      });

      test('an analysis has the silences, the energy and the loudness of the '
          'scan', () async {
        final scan = player.stream.loudnessScan.firstWhere(
          (s) => s?.state == LoudnessScanState.ready,
        );
        await openBoth();
        final result = await player.analysis.analyze(0).last;
        expect(result.duration, const Duration(seconds: 30));
        final silence = result.silences!.single;
        expect(silence.start.inMilliseconds, closeTo(10000, 10));
        expect(silence.end.inMilliseconds, closeTo(11000, 10));
        final energy = result.energy!.values;
        expect(energy, hasLength(300));
        expect(energy[105], 0);
        expect(energy[250], closeTo(0.1 / math.sqrt2, 1e-3));
        final whole = await scan.timeout(const Duration(seconds: 10));
        final loudness = result.loudness!;
        expect(loudness.integrated, closeTo(whole!.integrated!, 0.05));
        expect(loudness.samplePeak, closeTo(whole.samplePeak!, 1e-6));
        expect(loudness.truePeak, closeTo(whole.truePeak!, 0.01));
      });

      test(
        'an entry analysed before it plays is complete when it does',
        () async {
          await openBoth();
          final next = await player.analysis.analyze(1).last;
          expect(next.duration, const Duration(seconds: 5));
          expect(next.loudness!.samplePeak, closeTo(0.25, 1e-3));
          final seen = <TrackAnalysis?>[];
          final jumped = Completer<void>();
          final track = await player.analysis.openTrack();
          final sub = player.analysis.watch().listen((a) {
            seen.add(a);
            if (a?.duration == next.duration && !jumped.isCompleted) {
              jumped.complete();
            }
          });
          await player.jump(1);
          await jumped.future.timeout(const Duration(seconds: 10));
          await sub.cancel();
          // Nothing on the way: the result was there.
          expect(seen.last!.complete, isTrue);
          expect(seen[seen.length - 2], isNull);
          await expectLater(
            track.read(first: 0, count: 1),
            throwsA(_unavailable(SamplesUnavailableReason.trackGone)),
          );
        },
      );

      test('a result kept from before is not measured again', () async {
        // Ten minutes, which take more than one answer to measure.
        final long = File(file('long.wav'));
        final bytes = wav([Float32List(_rate * 600)], bits: 8, isFloat: false);
        long.writeAsBytesSync(bytes);
        await player.openAll([Media(file('b.wav')), Media(long.path)]);
        await waitUntil(
          () => player.state.playback.duration > Duration.zero,
          reason: 'the first file is loaded',
        );
        var answers = 0;
        await player.analysis.analyze(1).forEach((_) => answers++);
        expect(answers, greaterThan(1));
        final first = player.analysis
            .watch()
            .firstWhere((a) => (a?.duration ?? Duration.zero) > _five)
            .timeout(const Duration(seconds: 10));
        await player.jump(1);
        expect((await first)!.complete, isTrue);
      });

      // The scan of the file that plays reads them with the same decoders:
      // the compression of AC-3 and E-AC-3 as the player applies it.
      for (final name in const [
        'codec/mp3_44100_stereo.mp3',
        'codec/aac_lc_44100.m4a',
        'codec/mka_flac.mka',
        'codec/ac3_48000_stereo.ac3',
        'codec/eac3_48000_stereo.eac3',
        'codec/vorbis_44100_stereo.ogg',
        'analysis/mp3_stereo_then_mono.mp3',
      ]) {
        test('the loudness is that of the scan: $name', () async {
          final scan = player.stream.loudnessScan.firstWhere(
            (s) =>
                s != null &&
                s.state != LoudnessScanState.idle &&
                s.state != LoudnessScanState.scanning,
          );
          await player.open(Media('test/fixtures/$name'));
          final whole = (await scan.timeout(const Duration(seconds: 10)))!;
          final own = (await player.analysis.analyze(0).last).loudness!;
          expect(own.state, whole.state);
          if (whole.state != LoudnessScanState.ready) return;
          expect(own.integrated, closeTo(whole.integrated!, 0.05));
          expect(own.samplePeak, closeTo(whole.samplePeak!, 1e-3));
        });
      }

      test('the loudness of a track measured before it plays is not '
          'measured again', () async {
        await player.openAll([
          Media(file('a.wav')),
          const Media('test/fixtures/codec/aac_lc_44100.m4a'),
        ], play: false);
        final own = (await player.analysis.analyze(1).last).loudness!;
        final scans = <LoudnessScan?>[];
        final sub = player.stream.loudnessScan.listen(scans.add);
        addTearDown(sub.cancel);
        await player.jump(1);
        await waitUntil(
          () => scans.lastOrNull == own,
          reason: 'the loudness of analyze',
        );
      });

      test('right after open() it waits for the file', () async {
        await player.openAll([Media(file('a.wav')), Media(file('b.wav'))]);
        final (track, result) = await (
          player.analysis.openTrack(),
          player.analysis.analyze(0).last,
        ).wait;
        expect(track.media?.uri, file('a.wav'));
        expect((await track.read(first: 12345, count: 1)).samples, [
          left[12345],
          right[12345],
        ]);
        expect(result.duration, const Duration(seconds: 30));
      });

      test('an entry skipped while it is measured is measured all the '
          'same', () async {
        await openBoth();
        TrackAnalysis? last;
        final done = Completer<void>();
        player.analysis.analyze(0).listen((a) {
          // Once, at the first progress.
          if (last == null && !a.complete) unawaited(player.jump(1));
          last = a;
        }, onDone: done.complete);
        await done.future.timeout(const Duration(seconds: 20));
        expect(last!.complete, isTrue);
        expect(last!.duration, const Duration(seconds: 30));
      });

      test('a wide waveform left in its middle does not spoil the '
          'next', () async {
        await openBoth();
        final track = await player.analysis.openTrack();
        Stream<WaveformSlice> whole() =>
            track.waveform(first: 0, bins: 1125, samplesPerBin: 1280);
        final leaving = whole().listen((_) {});
        // The summary is measured now.
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await leaving.cancel();
        var bins = 0;
        await for (final slice in whole()) {
          bins += slice.bins;
        }
        expect(bins, 1125);
      });

      test('the samples of a track are never those of the next', () async {
        await openBoth();
        final track = await player.analysis.openTrack();
        final jumped = player.stream.duration.firstWhere(
          (d) => d == const Duration(seconds: 5),
        );
        await player.jump(1);
        await jumped;
        await expectLater(
          track.waveform(first: 0, bins: 100, samplesPerBin: 12800),
          emitsError(_unavailable(SamplesUnavailableReason.trackGone)),
        );
      });

      test('a live source says why not', () async {
        final source = await player.openPcmStream(
          const PcmFormat(sampleRate: _rate, channels: 1),
          play: true,
        );
        source.add(Uint8List(_rate * 2));
        await waitUntil(
          () => player.state.file.currentAudioTrack != null,
          reason: 'the source plays',
        );
        await waitUntil(
          () => player.state.playback.live,
          reason: 'a source without an end is live',
        );
        await expectLater(
          player.analysis.openTrack(),
          throwsA(_unavailable(SamplesUnavailableReason.notReopenable)),
        );
        await source.close();
        await openBoth();
        await waitUntil(
          () => !player.state.playback.live,
          reason: 'a file is not',
        );
      });

      test('nothing loaded, nothing to read', () async {
        await expectLater(
          player.analysis.openTrack(),
          throwsA(_unavailable(SamplesUnavailableReason.noTrack)),
        );
      });

      test('an entry goes with its own headers', () async {
        final asked = <String, Set<String?>>{};
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((request) {
          final path = request.uri.path;
          (asked[path] ??= {}).add(request.headers.value('x-key'));
          unawaited(_serve(request, File(file(path.substring(1)))));
        });
        String url(String name) => 'http://127.0.0.1:${server.port}/$name';
        await player.openAll([
          Media(url('a.wav'), httpHeaders: const {'X-Key': 'first'}),
          Media(url('b.wav'), httpHeaders: const {'X-Key': 'second'}),
        ]);
        final result = await player.analysis.analyze(1).last;
        expect(result.duration, const Duration(seconds: 5));
        expect(asked['/b.wav'], {'second'});
        await player.stop();
        await server.close(force: true);
      });
    });
  });
}

/// Answers [request] with [file], or the part of it that is asked.
Future<void> _serve(HttpRequest request, File file) async {
  final bytes = file.readAsBytesSync();
  final range = RegExp(
    r'bytes=(\d+)-(\d*)',
  ).firstMatch(request.headers.value('range') ?? '');
  final from = int.parse(range?.group(1) ?? '0');
  final to = int.tryParse(range?.group(2) ?? '') ?? bytes.length - 1;
  final response = request.response
    ..statusCode = range == null ? 200 : 206
    ..headers.set('accept-ranges', 'bytes')
    ..contentLength = to + 1 - from;
  if (range != null) {
    response.headers.set('content-range', 'bytes $from-$to/${bytes.length}');
  }
  try {
    response.add(Uint8List.sublistView(bytes, from, to + 1));
    await response.close();
  } on IOException {
    // The player hung up.
  }
}
