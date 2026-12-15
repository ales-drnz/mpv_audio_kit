// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// Cost of ConvolutionEffect and HeadphoneEffect on a device. A
// measurement, not a check: it only fails when a stage does not play. Run
// it in profile mode, where Dart is compiled ahead of time as in a
// release build:
//
//   flutter drive --profile -d <device> \
//     --driver=test_driver/integration_test.dart \
//     --target=integration_test/convolution_cost_test.dart
//
// It measures, on 20 s of stereo audio at 48 kHz written to a file with
// no real time (ao=pcm), the share of a core each stage takes: its wall
// time over 20 s, less the same without the stage. And the time from a
// seek to its landing while playing, with and without a response: amovie
// opens and decodes the response again at every seek.
//
// The numbers go to the console (lines starting with [conv_cost]) and to
// build/integration_response_data.json. On the API 29 x86_64 emulator of
// a Ryzen 7 5800X (KVM, so the host's CPU): 0.6% of a core for a 0.5 s
// stereo response, 0.8% for 3 s, 1.5% for 10 s or a true stereo 3 s with
// a mix, 1.2% for headphone in 5.1; a seek lands in 14 ms with a 3 s
// response against 3 ms without.

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:path_provider/path_provider.dart';

/// A float WAV of [channels] at [rate].
Uint8List _wav(List<Float32List> channels, int rate) {
  final frames = channels.first.length;
  final n = channels.length;
  final data = ByteData(frames * n * 4);
  for (var i = 0; i < frames; i++) {
    for (var c = 0; c < n; c++) {
      data.setFloat32((i * n + c) * 4, channels[c][i], Endian.little);
    }
  }
  final h = ByteData(44);
  void tag(int at, String s) {
    for (var i = 0; i < 4; i++) {
      h.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  h.setUint32(4, 36 + data.lengthInBytes, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  h
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 3, Endian.little)
    ..setUint16(22, n, Endian.little)
    ..setUint32(24, rate, Endian.little)
    ..setUint32(28, rate * n * 4, Endian.little)
    ..setUint16(32, n * 4, Endian.little)
    ..setUint16(34, 32, Endian.little);
  tag(36, 'data');
  h.setUint32(40, data.lengthInBytes, Endian.little);
  return Uint8List.fromList([
    ...h.buffer.asUint8List(),
    ...data.buffer.asUint8List(),
  ]);
}

/// [channels] of decaying noise, [seconds] long, as a room's response.
List<Float32List> _room(int channels, double seconds, {int seed = 1}) {
  final r = math.Random(seed);
  final n = (48000 * seconds).round();
  final tau = 48000 * seconds / 6;
  return [
    for (var c = 0; c < channels; c++)
      Float32List.fromList([
        for (var i = 0; i < n; i++)
          (r.nextDouble() - 0.5) * 0.05 * math.exp(-i / tau),
      ]),
  ];
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final report = <String, Object>{};

  setUpAll(() {
    MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
  });

  tearDownAll(() {
    binding.reportData = {'conv_cost': report};
  });

  late Directory dir;
  late String input;

  setUpAll(() async {
    dir = await (await getTemporaryDirectory()).createTemp('conv_cost');
    final r = math.Random(3);
    final tone = [
      for (var c = 0; c < 2; c++)
        Float32List.fromList([
          for (var i = 0; i < 48000 * 20; i++)
            0.3 * math.sin(2 * math.pi * (440 + 110 * c) * i / 48000) +
                0.02 * (r.nextDouble() - 0.5),
        ]),
    ];
    input = '${dir.path}/in.wav';
    File(input).writeAsBytesSync(_wav(tone, 48000));
  });

  tearDownAll(() => dir.deleteSync(recursive: true));

  Future<ImpulseResponse> ir(String name, List<Float32List> channels) {
    final f = File('${dir.path}/$name')
      ..writeAsBytesSync(_wav(channels, 48000));
    return ImpulseResponse.load(f.path);
  }

  /// The wall time of 20 s of [input] through [effects], with no real time.
  Future<Duration> render(List<AudioEffect> effects) async {
    final player = Player(
      configuration: const PlayerConfiguration(logLevel: LogLevel.off),
    );
    try {
      await player.setRawProperty('ao', 'pcm');
      await player.setRawProperty('ao-pcm-file', '${dir.path}/out.pcm');
      await player.setAudioEffects(effects);
      final done = player.stream.completed
          .firstWhere((c) => c)
          .timeout(const Duration(minutes: 5));
      final watch = Stopwatch()..start();
      await player.open(Media(input), play: true);
      await done;
      return watch.elapsed;
    } finally {
      await player.dispose();
    }
  }

  testWidgets('the share of a core each stage takes', (_) async {
    final base = await render(const []);
    debugPrint('[conv_cost] 20 s with no stage: ${base.inMilliseconds} ms');
    report['base_ms'] = base.inMilliseconds;
    final hrirs = [
      for (var s = 0; s < 6; s++)
        await ir('h$s.wav', _room(2, 0.01, seed: 10 + s)),
    ];
    final stages = <String, AudioEffect>{
      'conv_0.5s_stereo': ConvolutionEffect(await ir('a.wav', _room(2, 0.5))),
      'conv_3s_stereo': ConvolutionEffect(await ir('b.wav', _room(2, 3))),
      'conv_10s_stereo': ConvolutionEffect(await ir('c.wav', _room(2, 10))),
      'conv_3s_true_stereo_mix': ConvolutionEffect(
        await ir('d.wav', _room(4, 3)),
        mix: 0.5,
      ),
      'headphone_5.1': HeadphoneEffect(
        map: const [
          HeadphoneSpeaker.frontLeft,
          HeadphoneSpeaker.frontRight,
          HeadphoneSpeaker.frontCenter,
          HeadphoneSpeaker.lowFrequency,
          HeadphoneSpeaker.backLeft,
          HeadphoneSpeaker.backRight,
        ],
        hrirs: hrirs,
      ),
    };
    for (final MapEntry(:key, :value) in stages.entries) {
      final wall = await render([value]);
      final core = (wall - base).inMicroseconds / 20e6 * 100;
      debugPrint(
        '[conv_cost] $key: ${wall.inMilliseconds} ms for 20 s, '
        '${core.toStringAsFixed(2)}% of a core',
      );
      report[key] = {'wall_ms': wall.inMilliseconds, 'core_percent': core};
    }
  }, timeout: const Timeout(Duration(minutes: 20)));

  testWidgets('a seek with and without a response', (_) async {
    final stage = ConvolutionEffect(await ir('s.wav', _room(2, 3)));
    for (final (name, effects) in [
      ('seek_no_stage', const <AudioEffect>[]),
      ('seek_conv_3s', [stage]),
    ]) {
      final player = Player(
        configuration: const PlayerConfiguration(logLevel: LogLevel.off),
      );
      try {
        await player.setRawProperty('ao', 'null');
        await player.setAudioEffects(effects);
        await player.open(Media(input), play: true);
        await player.stream.position
            .firstWhere((p) => p.inMilliseconds > 200)
            .timeout(const Duration(seconds: 10));
        final times = <int>[];
        for (var i = 0; i < 10; i++) {
          final landed = player.stream.seekCompleted.first;
          final watch = Stopwatch()..start();
          await player.seek(Duration(seconds: 2 + i));
          // The landing is mpv's playback-restart: the chain rebuilt and
          // the first frame decoded after it.
          await landed.timeout(const Duration(seconds: 10));
          final took = watch.elapsedMicroseconds;
          // Some audio after each landing, so the next seek starts from
          // a running graph.
          await player.stream.position
              .firstWhere((p) => p.inMilliseconds > (2 + i) * 1000 + 100)
              .timeout(const Duration(seconds: 10));
          times.add(took);
        }
        times.sort();
        final median = times[times.length ~/ 2] / 1000;
        debugPrint(
          '[conv_cost] $name: median ${median.toStringAsFixed(1)} ms '
          '(min ${(times.first / 1000).toStringAsFixed(1)}, '
          'max ${(times.last / 1000).toStringAsFixed(1)})',
        );
        report[name] = {'median_ms': median, 'all_us': times};
      } finally {
        await player.dispose();
      }
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
