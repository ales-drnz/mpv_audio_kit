// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// Renders audio through a chain of effects with ao=pcm into a float WAV,
// without real time, for the tests that compare the output sample by
// sample: the convolution and headphone stages.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/effects/impulse_response.dart';

import 'wav_builder.dart';

/// A deterministic noise of [frames] at full scale [level].
List<double> noise(int frames, {double level = 0.3, int seed = 7}) {
  final r = math.Random(seed);
  return [for (var i = 0; i < frames; i++) level * (2 * r.nextDouble() - 1)];
}

/// A sine of [hz] at [rate] for [frames], of amplitude [level].
List<double> sine(int frames, int rate, double hz, {double level = 0.5}) => [
  for (var i = 0; i < frames; i++)
    level * math.sin(2 * math.pi * hz * i / rate),
];

/// A response of [length] samples, zero but [gain] at [at].
List<double> dirac(int length, {int at = 0, double gain = 1}) =>
    List<double>.filled(length, 0)..[at] = gain;

/// The RMS of [s] from [from] to [to].
double rms(List<double> s, [int from = 0, int? to]) {
  final end = to ?? s.length;
  var sum = 0.0;
  for (var i = from; i < end; i++) {
    sum += s[i] * s[i];
  }
  return math.sqrt(sum / (end - from));
}

/// [ratio] in dB.
double db(double ratio) => 20 * math.log(ratio) / math.ln10;

/// The largest difference between [out] and [want] times [gain], over
/// the length of [want].
double worstError(List<double> out, List<double> want, {double gain = 1}) {
  var worst = 0.0;
  for (var i = 0; i < want.length; i++) {
    worst = math.max(worst, (out[i] - gain * want[i]).abs());
  }
  return worst;
}

/// A player and a temporary folder to render through.
final class PcmRig {
  /// A rig of [player] writing into [dir].
  PcmRig(this.player, this.dir);

  /// The player that renders.
  final Player player;

  /// The folder of the inputs, the responses and the output.
  final Directory dir;

  /// Writes [bytes] to [name] in [dir].
  File write(String name, Uint8List bytes) =>
      File('${dir.path}/$name')..writeAsBytesSync(bytes);

  /// Loads a response of [channels] written as a float WAV.
  Future<ImpulseResponse> irOf(
    List<List<double>> channels, {
    int rate = 48000,
    String name = 'ir.wav',
    int? mask,
  }) => ImpulseResponse.load(
    write(name, wav(channels, rate: rate, mask: mask)).path,
  );

  /// Plays [input] (one list per channel, at [rate]) through [effects]
  /// and returns what ao=pcm wrote: its rate and channels.
  Future<({int rate, List<Float64List> channels})> render(
    List<List<double>> input,
    List<AudioEffect> effects, {
    int rate = 48000,
  }) async {
    final src = write('in.wav', wav(input, rate: rate));
    await player.setAudioEffects(effects);
    return play(src.path);
  }

  /// Plays the file at [path] and returns what ao=pcm wrote. [paused] runs
  /// once the file is loaded, before it plays.
  Future<({int rate, List<Float64List> channels})> play(
    String path, {
    Future<void> Function()? paused,
  }) async {
    final out = '${dir.path}/out.wav';
    await player.setRawProperty('ao', 'pcm');
    await player.setRawProperty('ao-pcm-file', out);
    await player.setRawProperty('ao-pcm-waveheader', 'yes');
    await player.setRawProperty('audio-format', 'float');
    final done = player.stream.completed
        .firstWhere((c) => c)
        .timeout(const Duration(seconds: 20));
    if (paused == null) {
      await player.open(Media(path), play: true);
    } else {
      final loaded = player.stream.seekCompleted.first;
      await player.open(Media(path), play: false);
      await loaded.timeout(const Duration(seconds: 10));
      await paused();
      await player.play();
    }
    await done;
    // The file is whole once the output closes.
    await player.stop();
    await player.setRawProperty('ao', 'null');
    final bytes = File(out).readAsBytesSync();
    final h = parseImpulseResponseHeader(out, bytes);
    return (rate: h.sampleRate, channels: wavChannels(bytes, h));
  }
}
