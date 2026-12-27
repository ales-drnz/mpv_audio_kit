// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// Two players side by side: each one's analysis is of its own sound. They
// play tones apart in pitch, level and length, so a value says whose it is.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/setter_test_helpers.dart';
import '../../_helpers/wav_builder.dart';

/// The tone one player has.
typedef _Tone = ({double pitch, double peak, int seconds});

const _Tone _low = (pitch: 440, peak: 0.8, seconds: 12);
const _Tone _high = (pitch: 3000, peak: 0.2, seconds: 8);

/// The pitch of [frame], from its zero crossings.
double _pitch(PcmFrame frame) {
  final s = frame.samples, n = frame.channels;
  var crossings = 0;
  for (var i = n; i < s.length; i += n) {
    if ((s[i - n] < 0) != (s[i] < 0)) crossings++;
  }
  return crossings / 2 * frame.sampleRate / (s.length / n);
}

void main() {
  runtimeSuite(() {
    late Directory dir;

    String file(_Tone tone) => '${dir.path}/${tone.pitch.round()}.wav';

    setUpAll(() {
      dir = Directory.systemTemp.createTempSync('two_players');
      for (final tone in [_low, _high]) {
        File(file(tone)).writeAsBytesSync(
          wav([
            [
              for (var i = 0; i < 48000 * tone.seconds; i++)
                tone.peak * math.sin(2 * math.pi * tone.pitch * i / 48000),
            ],
          ]),
        );
      }
    });
    tearDownAll(() => dir.deleteSync(recursive: true));

    late Player a;
    late Player b;

    setUp(() async {
      a = await buildPlayer();
      b = await buildPlayer();
    });
    tearDown(() async {
      await a.dispose();
      await b.dispose();
    });

    // Runs [check] on both, each with its tone.
    Future<void> both(Future<void> Function(Player, _Tone) check) =>
        Future.wait([check(a, _low), check(b, _high)]);

    Future<void> openBoth() =>
        both((p, tone) => p.open(Media(file(tone)), play: true));

    test('pcm has the samples of its own player', () async {
      await openBoth();
      await both((p, tone) async {
        final frames = await p.stream.pcm.take(40).toList();
        final wrong = [
          for (final f in frames)
            if ((_pitch(f) - tone.pitch).abs() > tone.pitch / 5) _pitch(f),
        ];
        expect(wrong, isEmpty, reason: 'pitches heard on ${tone.pitch} Hz');
      });
    });

    test('a tap has the samples of its own player', () async {
      await both((p, _) => p.setAudioEffects(const [EqualizerEffect()]));
      await openBoth();
      await both((p, tone) async {
        final frames = await p.stream
            .tap(AudioFilter.equalizer, side: TapSide.post)
            .take(40)
            .toList();
        final wrong = [
          for (final f in frames)
            if ((_pitch(f) - tone.pitch).abs() > tone.pitch / 5) _pitch(f),
        ];
        expect(wrong, isEmpty, reason: 'pitches heard on ${tone.pitch} Hz');
      });
    });

    test('waveform and loudnessScan are of the file of their player', () async {
      await both((p, tone) async {
        final waves = <WaveformData>[];
        final sub = p.stream.waveform.listen((w) {
          if (w != null) waves.add(w);
        });
        final scan = p.stream.loudnessScan.firstWhere(
          (s) => s?.state == LoudnessScanState.ready,
        );
        await p.open(Media(file(tone)), play: true);
        final ready = await scan.timeout(const Duration(seconds: 10));
        await waitUntil(
          () => waves.isNotEmpty && waves.last.filled.every((f) => f != 0),
        );
        expect(ready!.samplePeak, closeTo(tone.peak, 0.01));
        expect(waves.last.max.reduce(math.max), closeTo(tone.peak, 0.01));
        for (final w in waves) {
          // The first ones have little of the file yet, or nothing.
          final peak = w.max.reduce(math.max);
          expect(peak, anyOf(0, closeTo(tone.peak, 0.01)));
          expect(w.duration.inMilliseconds, closeTo(tone.seconds * 1000, 100));
        }
        await sub.cancel();
      });
    });

    test('a player that closes its file leaves the analysis of the other '
        'one alone', () async {
      final scan = a.stream.loudnessScan.firstWhere(
        (s) => s?.state == LoudnessScanState.ready,
      );
      final opened = a.open(Media(file(_low)), play: true);
      for (var i = 0; i < 10; i++) {
        await b.open(Media(file(_high)));
        await b.stop();
      }
      await opened;
      final ready = await scan.timeout(const Duration(seconds: 10));
      expect(ready!.samplePeak, closeTo(_low.peak, 0.01));
    });
  });
}
